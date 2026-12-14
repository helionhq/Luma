import Foundation
import Observation
import SwiftData
import os

/// Mutually exclusive state machine for the floating bottom AI Composer.
enum ComposerPhase: Equatable {
    case idle
    case typing
    case recording
    case working(status: String)
}

/// Coordinates voice dictation (AssemblyAI), receipt OCR (Vision), transaction parsing
/// (Nebius Token Factory GLM 5.3 Flash on high reasoning), SwiftData insertion, and
/// on-device-cached logo discovery.
@Observable
final class LumaAIOrchestrator {
    private static let logger = Logger(subsystem: "com.luma.finance", category: "AIOrchestrator")

    var phase: ComposerPhase = .idle
    var inputText: String = ""
    var newlyLoggedTransactionIDs: Set<UUID> = []
    var errorBanner: String?
    var needsAPIKeySetup: Bool = false

    let recorder = AudioRecorderService()

    private let assemblyAI = AssemblyAIService()
    private let nebius = NebiusLLMService()
    private let receiptOCR = ReceiptOCRService()

    private var activeTask: Task<Void, Never>?
    private var highlightClearTask: Task<Void, Never>?

    var isWorking: Bool {
        if case .working = phase { return true }
        return false
    }

    var isRecording: Bool {
        phase == .recording
    }

    // MARK: - Text Submission

    func submitText(
        accounts: [Account],
        in context: ModelContext,
        keyStore: APIKeyStore = .shared
    ) {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard keyStore.hasLLMKey else {
            errorBanner = NebiusLLMError.missingAPIKey.localizedDescription
            needsAPIKeySetup = true
            return
        }

        inputText = ""
        errorBanner = nil
        runLLMPipeline(
            userPrompt: trimmed,
            initialStatus: "Understanding your note…",
            accounts: accounts,
            in: context,
            keyStore: keyStore
        )
    }

    // MARK: - Receipt Photo Submission

    func submitReceiptImageData(
        _ imageData: Data,
        accounts: [Account],
        in context: ModelContext,
        keyStore: APIKeyStore = .shared
    ) {
        guard keyStore.hasLLMKey else {
            errorBanner = NebiusLLMError.missingAPIKey.localizedDescription
            needsAPIKeySetup = true
            return
        }

        cancelActiveWork()
        errorBanner = nil
        phase = .working(status: "Reading receipt…")

        let accountSnapshots = accounts.map {
            AccountContextItem(name: $0.name, kind: $0.kind.label, isDefault: $0.isDefault)
        }
        let llmKey = keyStore.value(for: .nebius)
        let model = keyStore.nebiusModelID
        let effort = keyStore.reasoningEffort
        let logoCreds = currentLogoCredentials(from: keyStore)

        activeTask = Task {
            do {
                let extractedText = try await receiptOCR.extractText(from: imageData)
                try Task.checkCancellation()

                phase = .working(status: "Logging receipt with Luma…")
                let result = try await nebius.parseTransactions(
                    from: "Receipt OCR text:\n\(extractedText)",
                    accounts: accountSnapshots,
                    apiKey: llmKey,
                    model: model,
                    reasoningEffort: effort
                )
                try Task.checkCancellation()
                await commitParsedResult(
                    result,
                    originalPrompt: "Receipt scan",
                    accounts: accounts,
                    in: context,
                    logoCredentials: logoCreds
                )
            } catch is CancellationError {
                phase = .idle
            } catch {
                Self.logger.error("Receipt logging failed: \(error.localizedDescription, privacy: .public)")
                errorBanner = error.localizedDescription
                phase = .idle
            }
        }
    }

    // MARK: - Voice Recording -> AssemblyAI -> GLM 5.3 Flash

    func toggleVoiceRecording(
        accounts: [Account],
        in context: ModelContext,
        keyStore: APIKeyStore = .shared
    ) {
        if isRecording {
            finishVoiceRecordingAndLog(accounts: accounts, in: context, keyStore: keyStore)
            return
        }

        guard keyStore.hasSTTKey else {
            errorBanner = AssemblyAIError.missingAPIKey.localizedDescription
            needsAPIKeySetup = true
            return
        }
        guard keyStore.hasLLMKey else {
            errorBanner = NebiusLLMError.missingAPIKey.localizedDescription
            needsAPIKeySetup = true
            return
        }

        cancelActiveWork()
        errorBanner = nil

        activeTask = Task {
            do {
                try await recorder.startRecording()
                phase = .recording
            } catch {
                errorBanner = error.localizedDescription
                phase = .idle
            }
        }
    }

    private func finishVoiceRecordingAndLog(
        accounts: [Account],
        in context: ModelContext,
        keyStore: APIKeyStore
    ) {
        let audioURL: URL
        do {
            audioURL = try recorder.stopRecording()
        } catch {
            errorBanner = error.localizedDescription
            phase = .idle
            return
        }

        phase = .working(status: "Transcribing voice note…")

        let sttKey = keyStore.value(for: .assemblyAI)
        let llmKey = keyStore.value(for: .nebius)
        let model = keyStore.nebiusModelID
        let effort = keyStore.reasoningEffort
        let logoCreds = currentLogoCredentials(from: keyStore)
        let accountSnapshots = accounts.map {
            AccountContextItem(name: $0.name, kind: $0.kind.label, isDefault: $0.isDefault)
        }

        activeTask = Task {
            do {
                let transcript = try await assemblyAI.transcribe(audioFileURL: audioURL, apiKey: sttKey)
                try Task.checkCancellation()

                phase = .working(status: "Logging “\(transcript.prefix(26))”…")
                let result = try await nebius.parseTransactions(
                    from: transcript,
                    accounts: accountSnapshots,
                    apiKey: llmKey,
                    model: model,
                    reasoningEffort: effort
                )
                try Task.checkCancellation()

                await commitParsedResult(
                    result,
                    originalPrompt: transcript,
                    accounts: accounts,
                    in: context,
                    logoCredentials: logoCreds
                )
            } catch is CancellationError {
                phase = .idle
            } catch {
                Self.logger.error("Voice logging failed: \(error.localizedDescription, privacy: .public)")
                errorBanner = error.localizedDescription
                phase = .idle
            }
        }
    }

    // MARK: - Cancel

    func cancelActiveWork() {
        activeTask?.cancel()
        activeTask = nil
        if recorder.isRecording {
            recorder.stopAndDiscard()
        }
        phase = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .typing
    }

    func dismissError() {
        errorBanner = nil
    }

    // MARK: - Shared Pipeline

    private func runLLMPipeline(
        userPrompt: String,
        initialStatus: String,
        accounts: [Account],
        in context: ModelContext,
        keyStore: APIKeyStore
    ) {
        cancelActiveWork()
        phase = .working(status: initialStatus)

        let accountSnapshots = accounts.map {
            AccountContextItem(name: $0.name, kind: $0.kind.label, isDefault: $0.isDefault)
        }
        let llmKey = keyStore.value(for: .nebius)
        let model = keyStore.nebiusModelID
        let effort = keyStore.reasoningEffort
        let logoCreds = currentLogoCredentials(from: keyStore)

        activeTask = Task {
            do {
                let result = try await nebius.parseTransactions(
                    from: userPrompt,
                    accounts: accountSnapshots,
                    apiKey: llmKey,
                    model: model,
                    reasoningEffort: effort
                )
                try Task.checkCancellation()

                await commitParsedResult(
                    result,
                    originalPrompt: userPrompt,
                    accounts: accounts,
                    in: context,
                    logoCredentials: logoCreds
                )
            } catch is CancellationError {
                phase = .idle
            } catch {
                Self.logger.error("Text logging failed: \(error.localizedDescription, privacy: .public)")
                errorBanner = error.localizedDescription
                phase = .idle
            }
        }
    }

    private func commitParsedResult(
        _ result: LumaParseResult,
        originalPrompt: String,
        accounts: [Account],
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async {
        // Show the crisp parsed summary in the glowing capsule (just like "Logging Rs 1,850 at KFC…")
        phase = .working(status: result.statusSummary)

        let defaultAccount = accounts.first(where: \.isDefault) ?? accounts.first
        var created: [(Transaction, ParsedTransactionDraft)] = []

        // Attempt a fast parallel logo lookup (bounded ~2.0s) so recognized brand logos land immediately with the row
        var prefetchedLogos: [Int: CachedLogo] = [:]
        await withTaskGroup(of: (Int, CachedLogo?).self) { group in
            for (index, draft) in result.transactions.enumerated() where draft.isRecognizedBrand {
                let title = draft.title
                let domain = draft.brandDomain
                group.addTask {
                    let found = await Self.boundedLogoLookup(
                        name: title,
                        domain: domain,
                        credentials: logoCredentials,
                        timeoutSeconds: 2.0
                    )
                    return (index, found)
                }
            }
            for await (index, logo) in group {
                if let logo {
                    prefetchedLogos[index] = logo
                }
            }
        }

        if Task.isCancelled {
            phase = .idle
            return
        }

        for (index, draft) in result.transactions.enumerated() {
            let matchedAccount = matchAccount(named: draft.accountName, in: accounts) ?? defaultAccount
            let destinationAccount = draft.kind == .transfer
                ? matchAccount(named: draft.destinationAccountName, in: accounts)
                : nil

            let logo = prefetchedLogos[index]
            let tx = LedgerOperations.createTransaction(
                in: context,
                title: draft.title,
                amount: draft.amount,
                kind: draft.kind,
                category: draft.category,
                date: draft.date,
                note: draft.note,
                account: matchedAccount,
                destinationAccount: destinationAccount,
                loggedWithLuma: true,
                originalPrompt: originalPrompt,
                logoSlug: logo?.slug,
                logoPlate: logo?.plate ?? .white
            )
            created.append((tx, draft))
        }

        let newIDs = Set(created.map(\.0.id))
        newlyLoggedTransactionIDs = newIDs
        phase = .idle

        // Keep the subtle mint-sky-blush arrival highlight visible for 4.5s, then gently settle
        highlightClearTask?.cancel()
        highlightClearTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            newlyLoggedTransactionIDs.subtract(newIDs)
        }

        // If a recognized brand didn't finish within the 2s window, finish fetching it in the background
        for (tx, draft) in created where draft.isRecognizedBrand && tx.logoSlug == nil {
            Task {
                if let logo = await LogoDiscoveryService.shared.resolveLogo(
                    for: draft.title,
                    domainHint: draft.brandDomain,
                    credentials: logoCredentials
                ) {
                    tx.logoSlug = logo.slug
                    tx.logoPlate = logo.plate
                    try? context.save()
                }
            }
        }
    }

    nonisolated private static func boundedLogoLookup(
        name: String,
        domain: String?,
        credentials: LogoSearchCredentials,
        timeoutSeconds: Double
    ) async -> CachedLogo? {
        await withTaskGroup(of: CachedLogo?.self) { group in
            group.addTask {
                await LogoDiscoveryService.shared.resolveLogo(
                    for: name,
                    domainHint: domain,
                    credentials: credentials
                )
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func matchAccount(named query: String?, in accounts: [Account]) -> Account? {
        guard let q = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !q.isEmpty else {
            return nil
        }
        if let exact = accounts.first(where: { $0.name.lowercased() == q }) {
            return exact
        }
        return accounts.first(where: {
            $0.name.lowercased().contains(q) || q.contains($0.name.lowercased())
        })
    }

    private func currentLogoCredentials(from store: APIKeyStore) -> LogoSearchCredentials {
        LogoSearchCredentials(
            firecrawlKey: store.value(for: .firecrawl),
            exaKey: store.value(for: .exa),
            contextDevKey: store.value(for: .contextDev)
        )
    }
}
