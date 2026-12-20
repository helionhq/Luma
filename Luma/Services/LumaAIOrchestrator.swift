import Foundation
import Observation
import SwiftData
import SwiftUI
import os

/// Mutually exclusive state machine for the floating bottom AI Composer.
nonisolated enum ComposerPhase: Equatable, Sendable {
    case idle
    case typing
    case recording
    case working(status: String)
}

/// Coordinates voice dictation (AssemblyAI), native multimodal receipt/screenshot Vision,
/// and the multi-turn GLM 5.3 Flash agentic tool-calling loop with live SwiftData mutations,
/// atomic multi-entry batching, and parallel on-device-cached logo discovery.
@Observable
final class LumaAIOrchestrator {
    private static let logger = Logger(subsystem: "com.luma.finance", category: "AIOrchestrator")
    private static let maxAgentTurns = 8

    var phase: ComposerPhase = .idle
    var inputText: String = ""
    var newlyLoggedTransactionIDs: Set<UUID> = []
    /// Stagger display rank (0, 1, 2, …) for simultaneously newly logged transactions.
    var newlyLoggedRankByID: [UUID: Int] = [:]
    var statusToast: String?
    var errorBanner: String?
    var needsAPIKeySetup: Bool = false
    /// Incremented when dictation transcribes into `inputText` so the composer focuses the text field.
    var focusInputRequestCount: Int = 0
    /// Guards against rapid double-taps while AVAudioSession permission/setup is in flight.
    private(set) var isStartingRecording: Bool = false

    let recorder = AudioRecorderService()

    private let assemblyAI = AssemblyAIService()
    private let nebius = NebiusLLMService()

    private var activeOperationID: UUID?
    private var activeTask: Task<Void, Never>?
    private var highlightClearTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?

    init() {
        recorder.onUnexpectedInterruption = { [weak self] in
            guard let self else { return }
            self.activeOperationID = nil
            self.isStartingRecording = false
            self.phase = self.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .typing
            self.errorBanner = "Recording stopped because audio was interrupted."
        }
    }

    var isWorking: Bool {
        if case .working = phase { return true }
        return false
    }

    var isRecording: Bool {
        phase == .recording
    }

    func newlyLoggedRank(for id: UUID) -> Int {
        newlyLoggedRankByID[id] ?? 0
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
        runAgentLoop(
            initialUserMessage: .userText(trimmed),
            originalPrompt: trimmed,
            initialStatus: "Thinking…",
            in: context,
            keyStore: keyStore
        )
    }

    // MARK: - Receipt / Screenshot Vision Submission (Camera or Photo Library)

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

        activeTask = Task {
            let jpegData = await Task.detached(priority: .userInitiated) {
                NebiusLLMService.prepareVisionJPEGData(from: imageData)
            }.value

            guard owns(opID), !Task.isCancelled else {
                finishIdleIfOwned(opID)
                return
            }

            guard let jpegData else {
                errorBanner = "Couldn't read the selected image."
                finishIdleIfOwned(opID)
                return
            }

            let base64 = jpegData.base64EncodedString()
            await executeAgentTurns(
                initialUserMessage: .userImage(
                    prompt: "Read this receipt or bank transfer screenshot and log the transaction(s) accurately using your tools.",
                    jpegBase64: base64
                ),
                originalPrompt: "Receipt photo",
                operationID: opID,
                in: context,
                keyStore: keyStore
            )
        }
    }

    // MARK: - Voice Recording (ChatGPT-style: Start, Stop -> Text, Stop -> Send)

    func startVoiceRecording(keyStore: APIKeyStore = .shared) {
        guard !isRecording, !isStartingRecording else { return }

        guard keyStore.hasSTTKey else {
            errorBanner = AssemblyAIError.missingAPIKey.localizedDescription
            needsAPIKeySetup = true
            return
        }

        let opID = beginNewOperation(initialPhase: .idle)
        isStartingRecording = true

        activeTask = Task {
            defer { isStartingRecording = false }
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

    /// Stops recording, transcribes via AssemblyAI, and places the transcript into the text box
    /// so the user can review or edit before sending (ChatGPT Stop button behavior).
    func stopVoiceRecordingAndTranscribe(keyStore: APIKeyStore = .shared) {
        guard isRecording else { return }

        let audioURL: URL
        do {
            audioURL = try recorder.stopRecording()
        } catch {
            errorBanner = error.localizedDescription
            phase = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .typing
            activeOperationID = nil
            return
        }

        let opID = beginNewOperation(initialPhase: .working(status: "Transcribing…"))
        let sttKey = keyStore.value(for: .assemblyAI)

        activeTask = Task {
            do {
                let transcript = try await assemblyAI.transcribe(audioFileURL: audioURL, apiKey: sttKey)
                try Task.checkCancellation()
                guard owns(opID) else { return }

                let existing = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                inputText = existing.isEmpty ? transcript : "\(existing) \(transcript)"
                activeOperationID = nil
                phase = .typing
                focusInputRequestCount += 1
            } catch is CancellationError {
                finishIdleIfOwned(opID)
            } catch {
                guard owns(opID) else { return }
                Self.logger.error("Voice transcription failed: \(error.localizedDescription, privacy: .public)")
                errorBanner = error.localizedDescription
                finishIdleIfOwned(opID)
            }
        }
    }

    /// Stops recording, transcribes via AssemblyAI, and immediately runs the Luma agent
    /// (ChatGPT blue arrow Send button behavior).
    func stopVoiceRecordingAndSend(
        in context: ModelContext,
        keyStore: APIKeyStore = .shared
    ) {
        guard isRecording else { return }

        guard keyStore.hasLLMKey else {
            recorder.stopAndDiscard()
            errorBanner = NebiusLLMError.missingAPIKey.localizedDescription
            needsAPIKeySetup = true
            phase = .idle
            activeOperationID = nil
            return
        }

        let audioURL: URL
        do {
            audioURL = try recorder.stopRecording()
        } catch {
            errorBanner = error.localizedDescription
            phase = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .typing
            activeOperationID = nil
            return
        }

        let opID = beginNewOperation(initialPhase: .working(status: "Transcribing…"))
        let sttKey = keyStore.value(for: .assemblyAI)
        let prefixDraft = inputText.trimmingCharacters(in: .whitespacesAndNewlines)

        activeTask = Task {
            do {
                let transcript = try await assemblyAI.transcribe(audioFileURL: audioURL, apiKey: sttKey)
                try Task.checkCancellation()
                guard owns(opID) else { return }

                let combinedPrompt = prefixDraft.isEmpty ? transcript : "\(prefixDraft) \(transcript)"
                inputText = ""
                phase = .working(status: "Thinking…")
                await executeAgentTurns(
                    initialUserMessage: .userText(combinedPrompt),
                    originalPrompt: combinedPrompt,
                    operationID: opID,
                    in: context,
                    keyStore: keyStore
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
        isStartingRecording = false
        activeTask?.cancel()
        activeTask = nil
        if recorder.isRecording {
            recorder.stopAndDiscard()
        }
        phase = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .typing
    }

    func invalidateForDataReset() {
        cancelActiveWork()
        highlightClearTask?.cancel()
        highlightClearTask = nil
        toastClearTask?.cancel()
        toastClearTask = nil
        newlyLoggedTransactionIDs.removeAll()
        newlyLoggedRankByID.removeAll()
        statusToast = nil
        errorBanner = nil
    }

    func dismissError() {
        errorBanner = nil
    }

    func dismissStatusToast() {
        toastClearTask?.cancel()
        toastClearTask = nil
        statusToast = nil
    }

    // MARK: - Agentic Tool Loop

    private func runAgentLoop(
        initialUserMessage: AgentConversationMessage,
        originalPrompt: String,
        initialStatus: String,
        in context: ModelContext,
        keyStore: APIKeyStore
    ) {
        let opID = beginNewOperation(initialPhase: .working(status: initialStatus))

        activeTask = Task {
            await executeAgentTurns(
                initialUserMessage: initialUserMessage,
                originalPrompt: originalPrompt,
                operationID: opID,
                in: context,
                keyStore: keyStore
            )
        }
    }

    private func executeAgentTurns(
        initialUserMessage: AgentConversationMessage,
        originalPrompt: String,
        operationID opID: UUID,
        in context: ModelContext,
        keyStore: APIKeyStore
    ) async {
        let llmKey = keyStore.value(for: .nebius)
        let model = keyStore.nebiusModelID
        let effort = keyStore.reasoningEffort
        let logoCreds = currentLogoCredentials(from: keyStore)

        let liveAccounts = fetchLiveAccounts(in: context)
        let snapshots = liveAccounts.map {
            AccountContextItem(name: $0.name, kind: $0.kind.label, balance: $0.balance, isDefault: $0.isDefault)
        }

        var conversation: [AgentConversationMessage] = [
            .system(NebiusLLMService.buildAgentSystemPrompt(accounts: snapshots, referenceDate: .now)),
            initialUserMessage
        ]

        var highlightedIDsInOrder: [UUID] = []
        var mutatedCount = 0
        var finalAssistantReply = ""

        do {
            for turn in 0..<Self.maxAgentTurns {
                try Task.checkCancellation()
                guard owns(opID) else { return }

                let step = try await nebius.runAgentStep(
                    messages: conversation,
                    apiKey: llmKey,
                    model: model,
                    reasoningEffort: effort
                )
                try Task.checkCancellation()
                guard owns(opID) else { return }

                conversation.append(.assistant(content: step.assistantText, toolCalls: step.toolCalls))

                if step.toolCalls.isEmpty {
                    finalAssistantReply = step.assistantText
                    break
                }

                // Batch parallel `log_transaction` calls in this turn atomically so:
                // 1) brand logos resolve in parallel (1.8s total instead of N * 1.8s),
                // 2) every newly created entry enters SwiftData + newlyLoggedTransactionIDs TOGETHER
                //    so the multi-entry arrival animation fires cleanly for ALL rows!
                let isPureLogBatch = step.toolCalls.allSatisfy { $0.name == "log_transaction" }

                if isPureLogBatch {
                    let batchResult = await handleLogTransactionsBatch(
                        calls: step.toolCalls,
                        operationID: opID,
                        originalPrompt: originalPrompt,
                        in: context,
                        logoCredentials: logoCreds
                    )
                    guard owns(opID) else { return }

                    for (callID, json) in batchResult.toolResults {
                        conversation.append(.toolResult(toolCallID: callID, content: json))
                    }
                    highlightedIDsInOrder.append(contentsOf: batchResult.createdIDs)
                    mutatedCount += batchResult.createdIDs.count

                    if batchResult.allSucceeded && !batchResult.createdIDs.isEmpty && promptLooksLikePureLogging(originalPrompt) {
                        break
                    }
                } else {
                    for call in step.toolCalls {
                        try Task.checkCancellation()
                        guard owns(opID) else { return }

                        let outcome = await executeToolCall(
                            call,
                            operationID: opID,
                            originalPrompt: originalPrompt,
                            in: context,
                            logoCredentials: logoCreds
                        )
                        guard owns(opID) else { return }

                        if let txID = outcome.highlightedTransactionID {
                            highlightedIDsInOrder.append(txID)
                        }
                        if outcome.didMutate {
                            mutatedCount += 1
                        }
                        conversation.append(.toolResult(toolCallID: call.id, content: outcome.toolResultJSON))
                    }
                }

                if turn == Self.maxAgentTurns - 1 {
                    finalAssistantReply = step.assistantText
                }
            }

            guard owns(opID) else { return }

            if !highlightedIDsInOrder.isEmpty {
                triggerMultiEntryHighlight(idsInOrder: highlightedIDsInOrder)
                if !finalAssistantReply.isEmpty {
                    showTransientToast(finalAssistantReply)
                }
            } else if mutatedCount > 0 {
                LumaHaptics.success()
                showTransientToast(finalAssistantReply.isEmpty ? "Done." : finalAssistantReply)
            } else if !finalAssistantReply.isEmpty {
                showTransientToast(finalAssistantReply)
            } else {
                errorBanner = NebiusLLMError.noTransactionsParsed.localizedDescription
            }

            finishIdleIfOwned(opID)
        } catch is CancellationError {
            finishIdleIfOwned(opID)
        } catch {
            guard owns(opID) else { return }
            Self.logger.error("Agent execution failed: \(error.localizedDescription, privacy: .public)")
            errorBanner = error.localizedDescription
            finishIdleIfOwned(opID)
        }
    }

    /// Marks every newly logged transaction as highlighted in one synchronous update
    /// so all rows receive staggered arrival + luminous highlight simultaneously, then
    /// dissolves the glow smoothly after ~3.8 seconds.
    private func triggerMultiEntryHighlight(idsInOrder: [UUID]) {
        let uniqueOrdered = idsInOrder.reduce(into: [UUID]()) { result, id in
            if !result.contains(id) {
                result.append(id)
            }
        }
        let idSet = Set(uniqueOrdered)
        var ranks = newlyLoggedRankByID
        for (idx, id) in uniqueOrdered.enumerated() {
            ranks[id] = idx
        }
        newlyLoggedRankByID = ranks
        newlyLoggedTransactionIDs.formUnion(idSet)

        highlightClearTask?.cancel()
        let activeHighlightSnapshot = newlyLoggedTransactionIDs
        highlightClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.8))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.65)) {
                self.newlyLoggedTransactionIDs.subtract(activeHighlightSnapshot)
            }
            // Wait for the fade-out animation to settle before clearing rank metadata
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            for id in activeHighlightSnapshot where !self.newlyLoggedTransactionIDs.contains(id) {
                self.newlyLoggedRankByID.removeValue(forKey: id)
            }
        }
    }

    // MARK: - Atomic Multi-Entry Batch Logging

    private struct BatchLogResult {
        let toolResults: [(callID: String, json: String)]
        let createdIDs: [UUID]
        let allSucceeded: Bool
    }

    private func handleLogTransactionsBatch(
        calls: [AgentToolCall],
        operationID opID: UUID,
        originalPrompt: String,
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async -> BatchLogResult {
        struct ParsedEntry {
            let call: AgentToolCall
            let draft: ParsedTransactionDraft
        }

        var parsedEntries: [ParsedEntry] = []
        var failedResults: [String: String] = [:]

        for call in calls {
            do {
                let draft = try NebiusLLMService.decodeLogTransactionArguments(call.argumentsJSON, referenceDate: .now)
                parsedEntries.append(ParsedEntry(call: call, draft: draft))
            } catch {
                failedResults[call.id] = encodeJSON(["ok": false, "error": error.localizedDescription])
            }
        }

        if parsedEntries.isEmpty {
            let ordered = calls.map { ($0.id, failedResults[$0.id] ?? encodeJSON(["ok": false, "error": "Invalid arguments"])) }
            return BatchLogResult(toolResults: ordered, createdIDs: [], allSucceeded: false)
        }

        if parsedEntries.count == 1, let single = parsedEntries.first {
            phase = .working(status: "Logging Rs \(PKRFormatter.number(single.draft.amount)) at \(single.draft.title)…")
        } else {
            phase = .working(status: "Logging \(parsedEntries.count) transactions…")
        }

        // Resolve all brand logos concurrently within one shared 1.8s deadline
        let brandRequests: [(index: Int, title: String, domain: String?)] = parsedEntries.enumerated().compactMap { idx, entry in
            guard entry.draft.isRecognizedBrand else { return nil }
            return (idx, entry.draft.title, entry.draft.brandDomain)
        }

        var resolvedLogos: [Int: CachedLogo] = [:]
        if !brandRequests.isEmpty {
            resolvedLogos = await withTaskGroup(of: (Int, CachedLogo?).self) { group in
                for req in brandRequests {
                    group.addTask {
                        let logo = await LogoDiscoveryService.shared.resolveLogoWithinDeadline(
                            for: req.title,
                            domainHint: req.domain,
                            credentials: logoCredentials,
                            timeoutSeconds: 1.8
                        )
                        return (req.index, logo)
                    }
                }
                var map: [Int: CachedLogo] = [:]
                for await (idx, logo) in group {
                    if let logo {
                        map[idx] = logo
                    }
                }
                return map
            }
        }

        guard owns(opID), !Task.isCancelled else {
            let cancelled = calls.map { ($0.id, encodeJSON(["ok": false, "error": "Cancelled"])) }
            return BatchLogResult(toolResults: cancelled, createdIDs: [], allSucceeded: false)
        }

        let liveAccounts = fetchLiveAccounts(in: context)
        let defaultAccount = liveAccounts.first(where: \.isDefault) ?? liveAccounts.first
        let availableNames = liveAccounts.map(\.name)

        var validPairs: [(entry: ParsedEntry, spec: TransactionCreationSpec, accountWarning: String?)] = []

        for (idx, entry) in parsedEntries.enumerated() {
            let draft = entry.draft
            let matchedSource: Account?
            var warning: String?
            if let requestedName = draft.accountName, !requestedName.isEmpty {
                switch matchAccount(named: requestedName, in: liveAccounts) {
                case .matched(let matched):
                    matchedSource = matched
                case .ambiguous(let candidates):
                    failedResults[entry.call.id] = encodeJSON([
                        "ok": false,
                        "error": "Account '\(requestedName)' is ambiguous. Matching accounts: \(candidates.joined(separator: ", ")). Please specify the exact account name."
                    ])
                    continue
                case .notFound, .emptyQuery:
                    if draft.kind == .transfer {
                        failedResults[entry.call.id] = encodeJSON([
                            "ok": false,
                            "error": "Source account '\(requestedName)' not found. Available accounts: \(availableNames.joined(separator: ", "))."
                        ])
                        continue
                    } else {
                        matchedSource = defaultAccount
                        warning = "Account '\(requestedName)' was not found; used default account '\(defaultAccount?.name ?? "Cash")'."
                    }
                }
            } else {
                matchedSource = defaultAccount
            }

            var matchedDest: Account?
            if draft.kind == .transfer {
                guard let destName = draft.destinationAccountName, !destName.isEmpty else {
                    failedResults[entry.call.id] = encodeJSON([
                        "ok": false,
                        "error": "Transfer destination account is required. Available accounts: \(availableNames.joined(separator: ", "))."
                    ])
                    continue
                }
                let dest: Account
                switch matchAccount(named: destName, in: liveAccounts) {
                case .matched(let found):
                    dest = found
                case .ambiguous(let candidates):
                    failedResults[entry.call.id] = encodeJSON([
                        "ok": false,
                        "error": "Transfer destination account '\(destName)' is ambiguous. Matching accounts: \(candidates.joined(separator: ", "))."
                    ])
                    continue
                case .notFound, .emptyQuery:
                    failedResults[entry.call.id] = encodeJSON([
                        "ok": false,
                        "error": "Transfer destination account '\(destName)' not found. Available accounts: \(availableNames.joined(separator: ", "))."
                    ])
                    continue
                }
                if dest.id == matchedSource?.id {
                    failedResults[entry.call.id] = encodeJSON([
                        "ok": false,
                        "error": "Transfer source and destination accounts must be different."
                    ])
                    continue
                }
                matchedDest = dest
            }

            let resolvedTitle: String
            if draft.kind == .transfer,
               draft.title.lowercased() == "transfer",
               let fromName = matchedSource?.name,
               let toName = matchedDest?.name {
                resolvedTitle = "\(fromName) \u{2192} \(toName)"
            } else {
                resolvedTitle = draft.title
            }

            let logo = resolvedLogos[idx]
            let spec = TransactionCreationSpec(
                title: resolvedTitle,
                amount: draft.amount,
                kind: draft.kind,
                category: draft.kind == .transfer ? .transfer : draft.category,
                date: draft.date,
                note: draft.note,
                account: matchedSource,
                destinationAccount: matchedDest,
                loggedWithLuma: true,
                originalPrompt: originalPrompt,
                logoSlug: logo?.slug,
                logoPlate: logo?.plate ?? .white
            )
            validPairs.append((entry: entry, spec: spec, accountWarning: warning))
        }

        var resultByCallID = failedResults
        var createdIDs: [UUID] = []

        if !validPairs.isEmpty {
            do {
                let inserted = try LedgerOperations.createTransactionsBatch(
                    validPairs.map(\.spec),
                    in: context
                )
                createdIDs = inserted.map(\.id)

                // Immediately register newly logged IDs right after batch insert so SwiftUI
                // mounts ALL rows with `isNewlyLogged == true` on the very first frame!
                triggerMultiEntryHighlight(idsInOrder: createdIDs)

                for (pair, tx) in zip(validPairs, inserted) {
                    var payload: [String: Any] = [
                        "ok": true,
                        "transaction_id": tx.id.uuidString,
                        "title": tx.title,
                        "amount": tx.amount,
                        "kind": tx.kind.rawValue,
                        "account": tx.account?.name ?? "Cash",
                        "account_new_balance": tx.account?.balance ?? 0
                    ]
                    if let dest = tx.destinationAccount {
                        payload["destination_account"] = dest.name
                        payload["destination_new_balance"] = dest.balance
                    }
                    if let warning = pair.accountWarning {
                        payload["warning"] = warning
                    }
                    resultByCallID[pair.entry.call.id] = encodeJSON(payload)

                    if pair.entry.draft.isRecognizedBrand && tx.logoSlug == nil {
                        scheduleBackgroundLogoAttach(
                            txID: tx.id,
                            title: pair.entry.draft.title,
                            domain: pair.entry.draft.brandDomain,
                            credentials: logoCredentials,
                            in: context
                        )
                    }
                }
            } catch {
                for pair in validPairs {
                    resultByCallID[pair.entry.call.id] = encodeJSON(["ok": false, "error": error.localizedDescription])
                }
            }
        }

        let orderedResults = calls.map { call in
            (call.id, resultByCallID[call.id] ?? encodeJSON(["ok": false, "error": "Unknown error"]))
        }
        let allSucceeded = failedResults.isEmpty && createdIDs.count == calls.count
        return BatchLogResult(toolResults: orderedResults, createdIDs: createdIDs, allSucceeded: allSucceeded)
    }

    // MARK: - Single Tool Execution

    private struct ToolOutcome {
        let toolResultJSON: String
        let highlightedTransactionID: UUID?
        let didMutate: Bool
        let succeeded: Bool
    }

    private func executeToolCall(
        _ call: AgentToolCall,
        operationID opID: UUID,
        originalPrompt: String,
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async -> ToolOutcome {
        switch call.name {
        case "log_transaction":
            let batch = await handleLogTransactionsBatch(
                calls: [call],
                operationID: opID,
                originalPrompt: originalPrompt,
                in: context,
                logoCredentials: logoCredentials
            )
            let json = batch.toolResults.first?.json ?? encodeJSON(["ok": false])
            return ToolOutcome(
                toolResultJSON: json,
                highlightedTransactionID: batch.createdIDs.first,
                didMutate: !batch.createdIDs.isEmpty,
                succeeded: batch.allSucceeded
            )

        case "list_transactions", "list_recent_transactions":
            phase = .working(status: "Checking transactions…")
            return handleListTransactions(argumentsJSON: call.argumentsJSON, in: context)

        case "get_ledger_summary":
            phase = .working(status: "Calculating summary…")
            return handleGetLedgerSummary(argumentsJSON: call.argumentsJSON, in: context)

        case "edit_transaction":
            phase = .working(status: "Updating transaction…")
            return await handleEditTransaction(
                argumentsJSON: call.argumentsJSON,
                operationID: opID,
                in: context,
                logoCredentials: logoCredentials
            )

        case "delete_transaction":
            phase = .working(status: "Deleting transaction…")
            return handleDeleteTransaction(argumentsJSON: call.argumentsJSON, in: context)

        case "list_accounts":
            phase = .working(status: "Checking accounts…")
            return handleListAccounts(in: context)

        case "create_account":
            phase = .working(status: "Creating account…")
            return await handleCreateAccount(
                argumentsJSON: call.argumentsJSON,
                operationID: opID,
                in: context,
                logoCredentials: logoCredentials
            )

        case "update_account":
            phase = .working(status: "Updating account…")
            return await handleUpdateAccount(
                argumentsJSON: call.argumentsJSON,
                operationID: opID,
                in: context,
                logoCredentials: logoCredentials
            )

        case "delete_account":
            phase = .working(status: "Deleting account…")
            return handleDeleteAccount(argumentsJSON: call.argumentsJSON, in: context)

        default:
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Unknown tool '\(call.name)'"]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }
    }

    private func handleListTransactions(argumentsJSON: String, in context: ModelContext) -> ToolOutcome {
        struct ListArgs: Decodable {
            let limit: Int?
            let query: String?
            let category: String?
            let account_name: String?
            let kind: String?
            let start_date_iso: String?
            let end_date_iso: String?
        }

        let cleaned = NebiusLLMService.extractJSONObject(from: argumentsJSON)
        let args = try? JSONDecoder().decode(ListArgs.self, from: Data(cleaned.utf8))
        let maxCount = max(1, min(50, args?.limit ?? 15))

        let filtered: [Transaction]
        switch filterTransactions(
            in: context,
            query: args?.query,
            category: args?.category,
            accountName: args?.account_name,
            kind: args?.kind,
            startDateISO: args?.start_date_iso,
            endDateISO: args?.end_date_iso,
            period: nil
        ) {
        case .success(let items):
            filtered = items
        case .failure(let error):
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let rows: [[String: Any]] = filtered.prefix(maxCount).map { tx in
            [
                "transaction_id": tx.id.uuidString,
                "title": tx.title,
                "amount": tx.amount,
                "kind": tx.kind.rawValue,
                "account": tx.account?.name ?? "",
                "destination_account": tx.destinationAccount?.name ?? "",
                "category": tx.category.rawValue,
                "date_iso": NebiusLLMService.formatISODay(tx.date),
                "note": tx.note
            ]
        }
        return ToolOutcome(
            toolResultJSON: encodeJSON([
                "ok": true,
                "total_matched": filtered.count,
                "returned": rows.count,
                "transactions": rows
            ]),
            highlightedTransactionID: nil,
            didMutate: false,
            succeeded: true
        )
    }

    private func handleGetLedgerSummary(argumentsJSON: String, in context: ModelContext) -> ToolOutcome {
        struct SummaryArgs: Decodable {
            let period: String?
            let start_date_iso: String?
            let end_date_iso: String?
            let category: String?
            let account_name: String?
            let kind: String?
            let query: String?
        }

        let cleaned = NebiusLLMService.extractJSONObject(from: argumentsJSON)
        let args = try? JSONDecoder().decode(SummaryArgs.self, from: Data(cleaned.utf8))

        let effectivePeriod = (args?.start_date_iso == nil && args?.end_date_iso == nil)
            ? (args?.period ?? "this_month")
            : nil

        let matched: [Transaction]
        switch filterTransactions(
            in: context,
            query: args?.query,
            category: args?.category,
            accountName: args?.account_name,
            kind: args?.kind,
            startDateISO: args?.start_date_iso,
            endDateISO: args?.end_date_iso,
            period: effectivePeriod
        ) {
        case .success(let items):
            matched = items
        case .failure(let error):
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        var moneyIn = 0
        var moneyInCount = 0
        var moneyOut = 0
        var moneyOutCount = 0
        var transferTotal = 0
        var transferCount = 0
        var spendByCategory: [String: Int] = [:]
        var spendByMerchant: [String: Int] = [:]

        for tx in matched {
            switch tx.kind {
            case .income:
                moneyIn += tx.amount
                moneyInCount += 1
            case .expense:
                moneyOut += tx.amount
                moneyOutCount += 1
                spendByCategory[tx.category.rawValue, default: 0] += tx.amount
                spendByMerchant[tx.title, default: 0] += tx.amount
            case .transfer:
                transferTotal += tx.amount
                transferCount += 1
            }
        }

        let categoryBreakdown = spendByCategory
            .sorted { $0.value > $1.value }
            .map { ["category": $0.key, "amount": $0.value] as [String: Any] }

        let topMerchants = spendByMerchant
            .sorted { $0.value > $1.value }
            .prefix(8)
            .map { ["title": $0.key, "amount": $0.value] as [String: Any] }

        let liveAccounts = fetchLiveAccounts(in: context)
        let totalBalance = LedgerCalculator.totalBalance(accountBalances: liveAccounts.map(\.balance))
        let accountRows: [[String: Any]] = liveAccounts.map {
            [
                "name": $0.name,
                "kind": $0.kind.label,
                "balance": $0.balance,
                "is_default": $0.isDefault
            ]
        }

        let recentPreview: [[String: Any]] = matched.prefix(10).map { tx in
            [
                "transaction_id": tx.id.uuidString,
                "title": tx.title,
                "amount": tx.amount,
                "kind": tx.kind.rawValue,
                "category": tx.category.rawValue,
                "account": tx.account?.name ?? "",
                "date_iso": NebiusLLMService.formatISODay(tx.date)
            ]
        }

        return ToolOutcome(
            toolResultJSON: encodeJSON([
                "ok": true,
                "period": effectivePeriod ?? "custom",
                "matched_count": matched.count,
                "money_in": moneyIn,
                "money_in_count": moneyInCount,
                "money_out": moneyOut,
                "money_out_count": moneyOutCount,
                "net_change": moneyIn - moneyOut,
                "transfer_total": transferTotal,
                "transfer_count": transferCount,
                "expense_by_category": categoryBreakdown,
                "top_expense_merchants": topMerchants,
                "total_account_balance": totalBalance,
                "accounts": accountRows,
                "recent_matching_transactions": recentPreview
            ]),
            highlightedTransactionID: nil,
            didMutate: false,
            succeeded: true
        )
    }

    private func handleEditTransaction(
        argumentsJSON: String,
        operationID opID: UUID,
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async -> ToolOutcome {
        struct EditArgs: Decodable {
            let transaction_id: String
            let title: String?
            let amount: Double?
            let kind: String?
            let account_name: String?
            let destination_account_name: String?
            let category: String?
            let date_iso: String?
            let note: String?
            let is_recognized_brand: Bool?
            let brand_domain: String?
        }

        let cleaned = NebiusLLMService.extractJSONObject(from: argumentsJSON)
        guard let args = try? JSONDecoder().decode(EditArgs.self, from: Data(cleaned.utf8)),
              let uuid = UUID(uuidString: args.transaction_id) else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Invalid transaction_id. Call list_transactions first to get a valid UUID."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let fetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == uuid })
        guard let tx = try? context.fetch(fetch).first else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Transaction not found for that UUID."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let liveAccounts = fetchLiveAccounts(in: context)
        let availableNames = liveAccounts.map(\.name).joined(separator: ", ")

        let newAmount: Int?
        if let amt = args.amount, amt.isFinite {
            let rounded = amt.rounded()
            guard rounded >= 1, rounded <= NebiusLLMService.maxSupportedPKR, let valid = Int(exactly: rounded) else {
                return ToolOutcome(
                    toolResultJSON: encodeJSON(["ok": false, "error": "Amount must be a positive whole PKR value."]),
                    highlightedTransactionID: nil,
                    didMutate: false,
                    succeeded: false
                )
            }
            newAmount = valid
        } else {
            newAmount = nil
        }

        var newAccount: Account?? = nil
        if let reqAcc = args.account_name?.trimmingCharacters(in: .whitespacesAndNewlines), !reqAcc.isEmpty {
            switch matchAccount(named: reqAcc, in: liveAccounts) {
            case .matched(let matched):
                newAccount = .some(matched)
            case .ambiguous(let candidates):
                return ToolOutcome(
                    toolResultJSON: encodeJSON(["ok": false, "error": "Account '\(reqAcc)' is ambiguous. Matching accounts: \(candidates.joined(separator: ", ")). Please specify the exact account name."]),
                    highlightedTransactionID: nil,
                    didMutate: false,
                    succeeded: false
                )
            case .notFound, .emptyQuery:
                return ToolOutcome(
                    toolResultJSON: encodeJSON(["ok": false, "error": "Account '\(reqAcc)' not found. Available accounts: \(availableNames)."]),
                    highlightedTransactionID: nil,
                    didMutate: false,
                    succeeded: false
                )
            }
        }

        var newDest: Account?? = nil
        if let reqDest = args.destination_account_name?.trimmingCharacters(in: .whitespacesAndNewlines), !reqDest.isEmpty {
            switch matchAccount(named: reqDest, in: liveAccounts) {
            case .matched(let matched):
                newDest = .some(matched)
            case .ambiguous(let candidates):
                return ToolOutcome(
                    toolResultJSON: encodeJSON(["ok": false, "error": "Destination account '\(reqDest)' is ambiguous. Matching accounts: \(candidates.joined(separator: ", ")). Please specify the exact account name."]),
                    highlightedTransactionID: nil,
                    didMutate: false,
                    succeeded: false
                )
            case .notFound, .emptyQuery:
                return ToolOutcome(
                    toolResultJSON: encodeJSON(["ok": false, "error": "Destination account '\(reqDest)' not found. Available accounts: \(availableNames)."]),
                    highlightedTransactionID: nil,
                    didMutate: false,
                    succeeded: false
                )
            }
        }

        let newKind = args.kind.flatMap { TransactionKind(rawValue: $0.lowercased()) }
        let newCategory = args.category.map { TransactionCategory.fromLLM($0) }
        let newDate: Date?
        if let dateISO = args.date_iso?.trimmingCharacters(in: .whitespacesAndNewlines), !dateISO.isEmpty {
            guard let parsed = NebiusLLMService.parseStrictISODay(dateISO) else {
                return ToolOutcome(
                    toolResultJSON: encodeJSON(["ok": false, "error": "Invalid date_iso '\(dateISO)'. Expected valid Gregorian YYYY-MM-DD."]),
                    highlightedTransactionID: nil,
                    didMutate: false,
                    succeeded: false
                )
            }
            newDate = parsed
        } else {
            newDate = nil
        }

        do {
            try LedgerOperations.updateTransaction(
                tx,
                in: context,
                title: args.title,
                amount: newAmount,
                kind: newKind,
                category: newCategory,
                date: newDate,
                note: args.note,
                account: newAccount,
                destinationAccount: newDest
            )

            if args.is_recognized_brand == true {
                let updatedTitle = args.title ?? tx.title
                let domain = NebiusLLMService.sanitizeDomain(args.brand_domain)
                let resolvedLogo = await LogoDiscoveryService.shared.resolveLogoWithinDeadline(
                    for: updatedTitle,
                    domainHint: domain,
                    credentials: logoCredentials,
                    timeoutSeconds: 1.5
                )

                guard owns(opID), !Task.isCancelled else {
                    return ToolOutcome(
                        toolResultJSON: encodeJSON(["ok": false, "error": "Cancelled"]),
                        highlightedTransactionID: nil,
                        didMutate: false,
                        succeeded: false
                    )
                }

                // Re-fetch after suspension so we never touch a transaction deleted during a concurrent reset
                let refetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == uuid })
                guard let liveTx = try? context.fetch(refetch).first,
                      !liveTx.isDeleted,
                      liveTx.modelContext != nil else {
                    return ToolOutcome(
                        toolResultJSON: encodeJSON(["ok": false, "error": "Transaction no longer exists."]),
                        highlightedTransactionID: nil,
                        didMutate: false,
                        succeeded: false
                    )
                }

                if let logo = resolvedLogo {
                    liveTx.logoSlug = logo.slug
                    liveTx.logoPlate = logo.plate
                    try? context.save()
                }

                return ToolOutcome(
                    toolResultJSON: encodeJSON([
                        "ok": true,
                        "transaction_id": liveTx.id.uuidString,
                        "title": liveTx.title,
                        "amount": liveTx.amount,
                        "account": liveTx.account?.name ?? "Cash",
                        "account_new_balance": liveTx.account?.balance ?? 0
                    ]),
                    highlightedTransactionID: liveTx.id,
                    didMutate: true,
                    succeeded: true
                )
            } else if args.is_recognized_brand == false {
                tx.logoSlug = nil
                try? context.save()
            }

            return ToolOutcome(
                toolResultJSON: encodeJSON([
                    "ok": true,
                    "transaction_id": tx.id.uuidString,
                    "title": tx.title,
                    "amount": tx.amount,
                    "account": tx.account?.name ?? "Cash",
                    "account_new_balance": tx.account?.balance ?? 0
                ]),
                highlightedTransactionID: tx.id,
                didMutate: true,
                succeeded: true
            )
        } catch {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }
    }

    private func handleDeleteTransaction(argumentsJSON: String, in context: ModelContext) -> ToolOutcome {
        struct DeleteArgs: Decodable { let transaction_id: String }
        let cleaned = NebiusLLMService.extractJSONObject(from: argumentsJSON)
        guard let args = try? JSONDecoder().decode(DeleteArgs.self, from: Data(cleaned.utf8)),
              let uuid = UUID(uuidString: args.transaction_id) else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Invalid transaction_id. Call list_transactions first."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }
        let fetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == uuid })
        guard let tx = try? context.fetch(fetch).first else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Transaction not found."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }
        let title = tx.title
        let amount = tx.amount
        let account = tx.account
        do {
            try LedgerOperations.deleteTransaction(tx, in: context)
            return ToolOutcome(
                toolResultJSON: encodeJSON([
                    "ok": true,
                    "deleted": title,
                    "amount": amount,
                    "account": account?.name ?? "",
                    "account_new_balance": account?.balance ?? 0
                ]),
                highlightedTransactionID: nil,
                didMutate: true,
                succeeded: true
            )
        } catch {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }
    }

    private func handleListAccounts(in context: ModelContext) -> ToolOutcome {
        let all = fetchLiveAccounts(in: context)
        let total = LedgerCalculator.totalBalance(accountBalances: all.map(\.balance))
        let rows: [[String: Any]] = all.map { acc in
            [
                "name": acc.name,
                "kind": acc.kind.rawValue,
                "kind_label": acc.kind.label,
                "balance": acc.balance,
                "is_default": acc.isDefault
            ]
        }
        return ToolOutcome(
            toolResultJSON: encodeJSON([
                "ok": true,
                "total_balance": total,
                "accounts": rows
            ]),
            highlightedTransactionID: nil,
            didMutate: false,
            succeeded: true
        )
    }

    private func handleCreateAccount(
        argumentsJSON: String,
        operationID opID: UUID,
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async -> ToolOutcome {
        struct CreateAccArgs: Decodable {
            let name: String
            let kind: String?
            let balance: Double?
            let is_default: Bool?
        }
        let cleaned = NebiusLLMService.extractJSONObject(from: argumentsJSON)
        guard let args = try? JSONDecoder().decode(CreateAccArgs.self, from: Data(cleaned.utf8)) else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Invalid create_account arguments"]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let rawBalance = args.balance ?? 0
        guard rawBalance.isFinite,
              abs(rawBalance) <= NebiusLLMService.maxSupportedPKR,
              let balanceInt = Int(exactly: rawBalance.rounded()) else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Invalid account balance"]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let kind = AccountKind.fromLLM(args.kind)
        let cleanName = args.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Account name is required"]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let existing = fetchLiveAccounts(in: context)
        if let duplicate = existing.first(where: { $0.name.lowercased() == cleanName.lowercased() }) {
            return ToolOutcome(
                toolResultJSON: encodeJSON([
                    "ok": false,
                    "error": "Account '\(duplicate.name)' already exists (balance: \(duplicate.balance)). Use update_account to modify it."
                ]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        var logo: CachedLogo?
        if kind != .cash {
            logo = await LogoDiscoveryService.shared.resolveLogoWithinDeadline(
                for: cleanName,
                credentials: logoCredentials,
                timeoutSeconds: 1.8
            )
        }
        guard owns(opID), !Task.isCancelled else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Cancelled"]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let refreshedExisting = fetchLiveAccounts(in: context)
        do {
            let acc = try LedgerOperations.createAccount(
                in: context,
                existingAccounts: refreshedExisting,
                name: cleanName,
                kind: kind,
                balance: balanceInt,
                isDefault: args.is_default ?? false,
                logoSlug: logo?.slug,
                logoPlate: logo?.plate ?? .white
            )
            return ToolOutcome(
                toolResultJSON: encodeJSON([
                    "ok": true,
                    "account": acc.name,
                    "kind": acc.kind.label,
                    "balance": acc.balance,
                    "is_default": acc.isDefault
                ]),
                highlightedTransactionID: nil,
                didMutate: true,
                succeeded: true
            )
        } catch {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }
    }

    private func handleUpdateAccount(
        argumentsJSON: String,
        operationID opID: UUID,
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async -> ToolOutcome {
        struct UpdateAccArgs: Decodable {
            let account_name: String
            let new_name: String?
            let kind: String?
            let new_balance: Double?
            let is_default: Bool?
        }
        let cleaned = NebiusLLMService.extractJSONObject(from: argumentsJSON)
        guard let args = try? JSONDecoder().decode(UpdateAccArgs.self, from: Data(cleaned.utf8)) else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Invalid update_account arguments"]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let all = fetchLiveAccounts(in: context)
        let target: Account
        switch matchAccount(named: args.account_name, in: all) {
        case .matched(let found):
            target = found
        case .ambiguous(let candidates):
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Account '\(args.account_name)' is ambiguous. Matching accounts: \(candidates.joined(separator: ", ")). Please specify the exact account name."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        case .notFound, .emptyQuery:
            let names = all.map(\.name).joined(separator: ", ")
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Account '\(args.account_name)' not found. Available accounts: \(names)."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let balanceOverride: Int?
        if let bal = args.new_balance, bal.isFinite, abs(bal) <= NebiusLLMService.maxSupportedPKR {
            balanceOverride = Int(exactly: bal.rounded())
        } else {
            balanceOverride = nil
        }

        let nextName = args.new_name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (nextName?.isEmpty == false ? nextName : nil) ?? target.name
        let resolvedKind = args.kind.map { AccountKind.fromLLM($0) } ?? target.kind

        let targetID = target.id
        var nextLogoSlug = target.logoSlug
        var nextLogoPlate = target.logoPlate
        if resolvedKind == .cash {
            nextLogoSlug = nil
        } else if resolvedName.lowercased() != target.name.lowercased() {
            if let logo = await LogoDiscoveryService.shared.resolveLogoWithinDeadline(
                for: resolvedName,
                credentials: logoCredentials,
                timeoutSeconds: 1.5
            ), owns(opID), !Task.isCancelled {
                nextLogoSlug = logo.slug
                nextLogoPlate = logo.plate
            }
        }

        guard owns(opID), !Task.isCancelled else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Cancelled"]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let refreshedAll = fetchLiveAccounts(in: context)
        guard let liveTarget = refreshedAll.first(where: { $0.id == targetID }),
              !liveTarget.isDeleted,
              liveTarget.modelContext != nil else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Account no longer exists."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        do {
            try LedgerOperations.updateAccount(
                liveTarget,
                allAccounts: refreshedAll,
                in: context,
                name: resolvedName,
                kind: resolvedKind,
                balance: balanceOverride,
                isDefault: args.is_default ?? liveTarget.isDefault,
                logoSlug: nextLogoSlug,
                logoPlate: nextLogoPlate
            )
            return ToolOutcome(
                toolResultJSON: encodeJSON([
                    "ok": true,
                    "account": liveTarget.name,
                    "kind": liveTarget.kind.label,
                    "balance": liveTarget.balance,
                    "is_default": liveTarget.isDefault
                ]),
                highlightedTransactionID: nil,
                didMutate: true,
                succeeded: true
            )
        } catch {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }
    }

    private func handleDeleteAccount(argumentsJSON: String, in context: ModelContext) -> ToolOutcome {
        struct DeleteAccArgs: Decodable {
            let account_name: String
        }
        let cleaned = NebiusLLMService.extractJSONObject(from: argumentsJSON)
        guard let args = try? JSONDecoder().decode(DeleteAccArgs.self, from: Data(cleaned.utf8)) else {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Invalid delete_account arguments"]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let all = fetchLiveAccounts(in: context)
        let target: Account
        switch matchAccount(named: args.account_name, in: all) {
        case .matched(let found):
            target = found
        case .ambiguous(let candidates):
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Account '\(args.account_name)' is ambiguous. Matching accounts: \(candidates.joined(separator: ", ")). Please specify the exact account name."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        case .notFound, .emptyQuery:
            let names = all.map(\.name).joined(separator: ", ")
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Account '\(args.account_name)' not found. Available accounts: \(names)."]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }

        let deletedName = target.name
        do {
            try LedgerOperations.deleteAccount(target, allAccounts: all, in: context)
            let remaining = fetchLiveAccounts(in: context)
            let defaultName = remaining.first(where: \.isDefault)?.name ?? remaining.first?.name ?? ""
            return ToolOutcome(
                toolResultJSON: encodeJSON([
                    "ok": true,
                    "deleted_account": deletedName,
                    "default_account": defaultName,
                    "remaining_account_count": remaining.count
                ]),
                highlightedTransactionID: nil,
                didMutate: true,
                succeeded: true
            )
        } catch {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                highlightedTransactionID: nil,
                didMutate: false,
                succeeded: false
            )
        }
    }

    // MARK: - Query & Filtering Helpers

    private enum QueryFilterError: LocalizedError {
        case invalidDate(field: String, value: String)
        case reversedDateRange(start: String, end: String)
        case invalidPeriod(String)
        case ambiguousAccount(query: String, candidates: [String])

        var errorDescription: String? {
            switch self {
            case let .invalidDate(field, value):
                "Invalid \(field) '\(value)'. Expected a valid Gregorian YYYY-MM-DD date."
            case let .reversedDateRange(start, end):
                "Invalid date range: start_date_iso (\(start)) must be on or before end_date_iso (\(end))."
            case let .invalidPeriod(value):
                "Unknown period '\(value)'. Valid options: today, this_week, this_month, last_month, last_3_months, this_year, all_time."
            case let .ambiguousAccount(query, candidates):
                "Account filter '\(query)' is ambiguous. Matching accounts: \(candidates.joined(separator: ", "))."
            }
        }
    }

    private func filterTransactions(
        in context: ModelContext,
        query: String?,
        category: String?,
        accountName: String?,
        kind: String?,
        startDateISO: String?,
        endDateISO: String?,
        period: String?
    ) -> Result<[Transaction], QueryFilterError> {
        let cal = NebiusLLMService.gregorianLocalCalendar
        let now = Date.now

        let trimmedStart = startDateISO?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEnd = endDateISO?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasStart = (trimmedStart?.isEmpty == false)
        let hasEnd = (trimmedEnd?.isEmpty == false)

        let dateInterval: DateInterval?
        if hasStart || hasEnd {
            let start: Date
            if let s = trimmedStart, !s.isEmpty {
                guard let parsedStart = NebiusLLMService.parseStrictISODay(s, calendar: cal) else {
                    return .failure(.invalidDate(field: "start_date_iso", value: s))
                }
                start = cal.startOfDay(for: parsedStart)
            } else {
                start = Date.distantPast
            }

            let endExclusive: Date
            if let e = trimmedEnd, !e.isEmpty {
                guard let parsedEnd = NebiusLLMService.parseStrictISODay(e, calendar: cal) else {
                    return .failure(.invalidDate(field: "end_date_iso", value: e))
                }
                endExclusive = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: parsedEnd)) ?? parsedEnd
            } else {
                endExclusive = Date.distantFuture
            }

            guard start < endExclusive else {
                return .failure(.reversedDateRange(start: trimmedStart ?? "", end: trimmedEnd ?? ""))
            }
            dateInterval = DateInterval(start: start, end: endExclusive)
        } else if let period {
            switch period.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "today":
                let start = cal.startOfDay(for: now)
                let end = cal.date(byAdding: .day, value: 1, to: start) ?? now
                dateInterval = DateInterval(start: start, end: end)
            case "this_week":
                dateInterval = cal.dateInterval(of: .weekOfYear, for: now)
            case "this_month":
                dateInterval = TransactionPeriod.thisMonth.dateInterval(reference: now, calendar: cal)
            case "last_month":
                dateInterval = TransactionPeriod.lastMonth.dateInterval(reference: now, calendar: cal)
            case "last_3_months":
                dateInterval = TransactionPeriod.last3Months.dateInterval(reference: now, calendar: cal)
            case "this_year":
                dateInterval = TransactionPeriod.thisYear.dateInterval(reference: now, calendar: cal)
            case "all_time":
                dateInterval = nil
            default:
                return .failure(.invalidPeriod(period))
            }
        } else {
            dateInterval = nil
        }

        let liveAccounts = fetchLiveAccounts(in: context)
        let filterAccount: Account?
        let accountKeyword = accountName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let accountName, !accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            switch matchAccount(named: accountName, in: liveAccounts) {
            case .matched(let found):
                filterAccount = found
            case .ambiguous(let candidates):
                return .failure(.ambiguousAccount(query: accountName, candidates: candidates))
            case .notFound, .emptyQuery:
                filterAccount = nil
            }
        } else {
            filterAccount = nil
        }

        let descriptor = FetchDescriptor<Transaction>(
            sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)]
        )
        let all = (try? context.fetch(descriptor)) ?? []

        let keyword = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filterCategory = category.flatMap { raw -> TransactionCategory? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : TransactionCategory.fromLLM(trimmed)
        }
        let filterKind = kind.flatMap { TransactionKind(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }

        let matched = all.filter { tx in
            if let interval = dateInterval {
                guard tx.date >= interval.start && tx.date < interval.end else { return false }
            }
            if let filterKind, tx.kind != filterKind {
                return false
            }
            if let filterCategory, tx.category != filterCategory {
                return false
            }
            if let filterAccount {
                let matchesAcc = tx.account?.id == filterAccount.id || tx.destinationAccount?.id == filterAccount.id
                if !matchesAcc { return false }
            } else if let accountKeyword, !accountKeyword.isEmpty {
                let matchesText = (tx.account?.name.lowercased().contains(accountKeyword) ?? false)
                    || (tx.destinationAccount?.name.lowercased().contains(accountKeyword) ?? false)
                if !matchesText { return false }
            }
            if let keyword, !keyword.isEmpty {
                let matches = tx.title.lowercased().contains(keyword)
                    || tx.note.lowercased().contains(keyword)
                    || tx.category.rawValue.lowercased().contains(keyword)
                    || (tx.account?.name.lowercased().contains(keyword) ?? false)
                    || (tx.destinationAccount?.name.lowercased().contains(keyword) ?? false)
                if !matches { return false }
            }
            return true
        }
        return .success(matched)
    }

    private func scheduleBackgroundLogoAttach(
        txID: UUID,
        title: String,
        domain: String?,
        credentials: LogoSearchCredentials,
        in context: ModelContext
    ) {
        Task {
            if let logo = await LogoDiscoveryService.shared.resolveLogo(
                for: title,
                domainHint: domain,
                credentials: credentials
            ) {
                let fetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == txID })
                if let liveTx = try? context.fetch(fetch).first, !liveTx.isDeleted {
                    liveTx.logoSlug = logo.slug
                    liveTx.logoPlate = logo.plate
                    try? context.save()
                }
            }
        }
    }

    // MARK: - Helpers

    private func promptLooksLikePureLogging(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let questionOrFollowUpSignals = [
            "?", "how much", "what is", "what's", "whats", "balance", "remaining",
            "left", "total", "summary", "tell me", "show me", "compare",
            "delete", "remove", "edit", "update", "change", "rename", "create account",
            "kitna", "kitnay", "batao", "bata"
        ]
        return !questionOrFollowUpSignals.contains { lower.contains($0) }
    }

    private func beginNewOperation(initialPhase: ComposerPhase) -> UUID {
        activeTask?.cancel()
        activeTask = nil
        isStartingRecording = false
        if recorder.isRecording {
            recorder.stopAndDiscard()
        }
        errorBanner = nil
        statusToast = nil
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

    private func showTransientToast(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        statusToast = trimmed
        toastClearTask?.cancel()
        // Give longer analytical answers more comfortable reading time
        let displaySeconds: Double = trimmed.count > 75 ? 9.0 : 5.0
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(displaySeconds))
            guard !Task.isCancelled, let self else { return }
            self.statusToast = nil
        }
    }

    private func fetchLiveAccounts(in context: ModelContext) -> [Account] {
        let descriptor = FetchDescriptor<Account>(
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    private enum AccountLookupResult {
        case emptyQuery
        case matched(Account)
        case ambiguous([String])
        case notFound
    }

    private func matchAccount(named query: String?, in accounts: [Account]) -> AccountLookupResult {
        switch AccountMatcher.resolve(query: query, accountNames: accounts.map(\.name)) {
        case .emptyQuery:
            return .emptyQuery
        case .matched(let index):
            return .matched(accounts[index])
        case .ambiguous(let candidates):
            return .ambiguous(candidates)
        case .notFound:
            return .notFound
        }
    }

    private func currentLogoCredentials(from store: APIKeyStore) -> LogoSearchCredentials {
        LogoSearchCredentials(
            firecrawlKey: store.value(for: .firecrawl),
            exaKey: store.value(for: .exa),
            contextDevKey: store.value(for: .contextDev)
        )
    }

    private func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false}"
        }
        return str
    }
}
