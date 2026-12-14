import Foundation
import Observation
import SwiftData
import os

/// Mutually exclusive state machine for the floating bottom AI Composer.
nonisolated enum ComposerPhase: Equatable, Sendable {
    case idle
    case typing
    case recording
    case working(status: String)
}

/// Coordinates voice dictation (AssemblyAI), receipt OCR (Vision), transaction parsing
/// (Nebius Token Factory GLM 5.3 Flash on high reasoning), atomic SwiftData commits, and
/// non-blocking on-device-cached logo discovery.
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

    /// Monotonic ownership identity for the currently active operation.
    /// Cancelled or superseded tasks can never overwrite phase, errors, or commit stale transactions.
    private var activeOperationID: UUID?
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

        let opID = beginNewOperation(initialPhase: .working(status: "Reading receipt…"))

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
                guard owns(opID) else { return }

                phase = .working(status: "Logging receipt with Luma…")
                let result = try await nebius.parseTransactions(
                    from: "Receipt OCR text:\n\(extractedText)",
                    accounts: accountSnapshots,
                    apiKey: llmKey,
                    model: model,
                    reasoningEffort: effort
                )
                try Task.checkCancellation()
                guard owns(opID) else { return }

                await commitParsedResult(
                    result,
                    operationID: opID,
                    originalPrompt: "Receipt scan",
                    in: context,
                    logoCredentials: logoCreds
                )
            } catch is CancellationError {
                finishIdleIfOwned(opID)
            } catch {
                guard owns(opID) else { return }
                Self.logger.error("Receipt logging failed: \(error.localizedDescription, privacy: .public)")
                errorBanner = error.localizedDescription
                finishIdleIfOwned(opID)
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

        let opID = beginNewOperation(initialPhase: .idle)

        activeTask = Task {
            do {
                try await recorder.startRecording()
                guard owns(opID), !Task.isCancelled else {
                    recorder.stopAndDiscard()
                    return
                }
                phase = .recording
            } catch is CancellationError {
                recorder.stopAndDiscard()
                finishIdleIfOwned(opID)
            } catch {
                guard owns(opID) else { return }
                errorBanner = error.localizedDescription
                finishIdleIfOwned(opID)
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
            activeOperationID = nil
            return
        }

        let opID = beginNewOperation(initialPhase: .working(status: "Transcribing voice note…"))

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
                guard owns(opID) else { return }

                phase = .working(status: "Logging “\(transcript.prefix(26))”…")
                let result = try await nebius.parseTransactions(
                    from: transcript,
                    accounts: accountSnapshots,
                    apiKey: llmKey,
                    model: model,
                    reasoningEffort: effort
                )
                try Task.checkCancellation()
                guard owns(opID) else { return }

                await commitParsedResult(
                    result,
                    operationID: opID,
                    originalPrompt: transcript,
                    in: context,
                    logoCredentials: logoCreds
                )
            } catch is CancellationError {
                finishIdleIfOwned(opID)
            } catch {
                guard owns(opID) else { return }
                Self.logger.error("Voice logging failed: \(error.localizedDescription, privacy: .public)")
                errorBanner = error.localizedDescription
                finishIdleIfOwned(opID)
            }
        }
    }

    // MARK: - Cancel & Reset

    func cancelActiveWork() {
        activeOperationID = nil
        activeTask?.cancel()
        activeTask = nil
        if recorder.isRecording {
            recorder.stopAndDiscard()
        }
        phase = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .typing
    }

    /// Stops any pending AI/voice work and clears arrival highlights before a ledger reset or demo reload.
    func invalidateForDataReset() {
        cancelActiveWork()
        highlightClearTask?.cancel()
        highlightClearTask = nil
        newlyLoggedTransactionIDs.removeAll()
        errorBanner = nil
    }

    func dismissError() {
        errorBanner = nil
    }

    // MARK: - Operation Ownership Helpers

    private func beginNewOperation(initialPhase: ComposerPhase) -> UUID {
        activeTask?.cancel()
        activeTask = nil
        if recorder.isRecording {
            recorder.stopAndDiscard()
        }
        errorBanner = nil
        let id = UUID()
        activeOperationID = id
        phase = initialPhase
        return id
    }

    private func owns(_ opID: UUID) -> Bool {
        activeOperationID == opID
    }

    private func finishIdleIfOwned(_ opID: UUID) {
        guard owns(opID) else { return }
        activeOperationID = nil
        phase = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .typing
    }

    // MARK: - Shared Pipeline

    private func runLLMPipeline(
        userPrompt: String,
        initialStatus: String,
        accounts: [Account],
        in context: ModelContext,
        keyStore: APIKeyStore
    ) {
        let opID = beginNewOperation(initialPhase: .working(status: initialStatus))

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
                guard owns(opID) else { return }

                await commitParsedResult(
                    result,
                    operationID: opID,
                    originalPrompt: userPrompt,
                    in: context,
                    logoCredentials: logoCreds
                )
            } catch is CancellationError {
                finishIdleIfOwned(opID)
            } catch {
                guard owns(opID) else { return }
                Self.logger.error("Text logging failed: \(error.localizedDescription, privacy: .public)")
                errorBanner = error.localizedDescription
                finishIdleIfOwned(opID)
            }
        }
    }

    private func commitParsedResult(
        _ result: LumaParseResult,
        operationID opID: UUID,
        originalPrompt: String,
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async {
        guard owns(opID), !Task.isCancelled else { return }
        phase = .working(status: result.statusSummary)

        // Non-blocking bounded logo prefetch (returns at 2.0s max even if network continues in background)
        var prefetchedLogos: [Int: CachedLogo] = [:]
        await withTaskGroup(of: (Int, CachedLogo?).self) { group in
            for (index, draft) in result.transactions.enumerated() where draft.isRecognizedBrand {
                let title = draft.title
                let domain = draft.brandDomain
                group.addTask {
                    let found = await LogoDiscoveryService.shared.resolveLogoWithinDeadline(
                        for: title,
                        domainHint: domain,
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

        guard owns(opID), !Task.isCancelled else { return }

        // Resolve accounts from the LIVE ModelContext so reset/deleted accounts are never targeted
        let liveDescriptor = FetchDescriptor<Account>(
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]
        )
        let liveAccounts = (try? context.fetch(liveDescriptor)) ?? []
        let defaultAccount = liveAccounts.first(where: \.isDefault) ?? liveAccounts.first

        var specs: [TransactionCreationSpec] = []
        specs.reserveCapacity(result.transactions.count)

        for (index, draft) in result.transactions.enumerated() {
            let matchedAccount: Account?
            let destinationAccount: Account?

            if draft.kind == .transfer {
                matchedAccount = matchAccount(named: draft.accountName, in: liveAccounts) ?? defaultAccount
                destinationAccount = matchAccount(named: draft.destinationAccountName, in: liveAccounts)
                guard let from = matchedAccount, let to = destinationAccount, from.id != to.id else {
                    errorBanner = "Couldn't log transfer “\(draft.title)”: specify two different existing accounts."
                    finishIdleIfOwned(opID)
                    return
                }
            } else {
                matchedAccount = matchAccount(named: draft.accountName, in: liveAccounts) ?? defaultAccount
                destinationAccount = nil
                guard matchedAccount != nil else {
                    errorBanner = LedgerError.missingAccount.localizedDescription
                    finishIdleIfOwned(opID)
                    return
                }
            }

            let logo = prefetchedLogos[index]
            specs.append(
                TransactionCreationSpec(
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
            )
        }

        let createdTransactions: [Transaction]
        do {
            createdTransactions = try LedgerOperations.createTransactionsBatch(specs, in: context)
        } catch {
            Self.logger.error("Atomic AI batch commit failed: \(error.localizedDescription, privacy: .public)")
            errorBanner = error.localizedDescription
            finishIdleIfOwned(opID)
            return
        }

        // Publish success highlight ONLY after SwiftData persistence succeeded
        let newIDs = Set(createdTransactions.map(\.id))
        newlyLoggedTransactionIDs = newIDs
        finishIdleIfOwned(opID)

        highlightClearTask?.cancel()
        highlightClearTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            newlyLoggedTransactionIDs.subtract(newIDs)
        }

        // Finish applying logos in background for any recognized brand whose lookup exceeded 2.0s
        for (tx, draft) in zip(createdTransactions, result.transactions)
        where draft.isRecognizedBrand && tx.logoSlug == nil {
            let txID = tx.id
            let title = draft.title
            let domain = draft.brandDomain
            Task {
                if let logo = await LogoDiscoveryService.shared.resolveLogo(
                    for: title,
                    domainHint: domain,
                    credentials: logoCredentials
                ) {
                    let fetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == txID })
                    if let liveTx = try? context.fetch(fetch).first {
                        liveTx.logoSlug = logo.slug
                        liveTx.logoPlate = logo.plate
                        try? context.save()
                    }
                }
            }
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
