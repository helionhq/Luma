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

/// Coordinates voice dictation (AssemblyAI), native multimodal receipt/screenshot Vision,
/// and the multi-turn GLM 5.3 Flash agentic tool-calling loop with live SwiftData mutations
/// and non-blocking on-device-cached logo discovery.
@Observable
final class LumaAIOrchestrator {
    private static let logger = Logger(subsystem: "com.luma.finance", category: "AIOrchestrator")

    var phase: ComposerPhase = .idle
    var inputText: String = ""
    var newlyLoggedTransactionIDs: Set<UUID> = []
    var statusToast: String?
    var errorBanner: String?
    var needsAPIKeySetup: Bool = false

    let recorder = AudioRecorderService()

    private let assemblyAI = AssemblyAIService()
    private let nebius = NebiusLLMService()

    private var activeOperationID: UUID?
    private var activeTask: Task<Void, Never>?
    private var highlightClearTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?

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

        guard let jpegData = NebiusLLMService.prepareVisionJPEGData(from: imageData) else {
            errorBanner = "Couldn't read the selected image."
            return
        }

        let base64 = jpegData.base64EncodedString()
        runAgentLoop(
            initialUserMessage: .userImage(
                prompt: "Read this receipt or bank transfer screenshot and log the transaction(s) accurately using your tools.",
                jpegBase64: base64
            ),
            originalPrompt: "Receipt photo",
            initialStatus: "Reading receipt…",
            in: context,
            keyStore: keyStore
        )
    }

    // MARK: - Voice Recording -> AssemblyAI -> Agent

    func toggleVoiceRecording(
        accounts: [Account],
        in context: ModelContext,
        keyStore: APIKeyStore = .shared
    ) {
        if isRecording {
            finishVoiceRecordingAndLog(in: context, keyStore: keyStore)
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

        let opID = beginNewOperation(initialPhase: .working(status: "Transcribing…"))
        let sttKey = keyStore.value(for: .assemblyAI)

        activeTask = Task {
            do {
                let transcript = try await assemblyAI.transcribe(audioFileURL: audioURL, apiKey: sttKey)
                try Task.checkCancellation()
                guard owns(opID) else { return }

                phase = .working(status: "Thinking…")
                await executeAgentTurns(
                    initialUserMessage: .userText(transcript),
                    originalPrompt: transcript,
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
        statusToast = nil
        errorBanner = nil
    }

    func dismissError() {
        errorBanner = nil
    }

    func dismissStatusToast() {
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

        var loggedIDs: Set<UUID> = []
        var mutatedCount = 0
        var finalAssistantReply = ""

        do {
            for turn in 0..<4 {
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

                // Execute all tool calls requested in this turn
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

                    if let newID = outcome.createdTransactionID {
                        loggedIDs.insert(newID)
                    }
                    if outcome.didMutate {
                        mutatedCount += 1
                    }
                    conversation.append(.toolResult(toolCallID: call.id, content: outcome.toolResultJSON))
                }

                // If the turn only performed direct mutations (e.g., log_transaction / create_account)
                // without needing follow-up lookup turns, we can finish immediately for snappy UX!
                let onlyDirectWrites = step.toolCalls.allSatisfy {
                    ["log_transaction", "edit_transaction", "delete_transaction", "create_account", "update_account"].contains($0.name)
                }
                if onlyDirectWrites && mutatedCount > 0 {
                    break
                }

                if turn == 3 {
                    finalAssistantReply = step.assistantText
                }
            }

            guard owns(opID) else { return }

            if !loggedIDs.isEmpty {
                newlyLoggedTransactionIDs = loggedIDs
                highlightClearTask?.cancel()
                highlightClearTask = Task {
                    try? await Task.sleep(for: .seconds(4.5))
                    guard !Task.isCancelled else { return }
                    newlyLoggedTransactionIDs.subtract(loggedIDs)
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

    // MARK: - Tool Execution

    private struct ToolOutcome {
        let toolResultJSON: String
        let createdTransactionID: UUID?
        let didMutate: Bool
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
            return await handleLogTransaction(
                argumentsJSON: call.argumentsJSON,
                operationID: opID,
                originalPrompt: originalPrompt,
                in: context,
                logoCredentials: logoCredentials
            )
        case "list_recent_transactions":
            phase = .working(status: "Checking recent transactions…")
            return handleListRecentTransactions(argumentsJSON: call.argumentsJSON, in: context)
        case "edit_transaction":
            phase = .working(status: "Updating transaction…")
            return handleEditTransaction(argumentsJSON: call.argumentsJSON, in: context)
        case "delete_transaction":
            phase = .working(status: "Deleting transaction…")
            return handleDeleteTransaction(argumentsJSON: call.argumentsJSON, in: context)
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
            return handleUpdateAccount(argumentsJSON: call.argumentsJSON, in: context)
        default:
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": "Unknown tool \(call.name)"]),
                createdTransactionID: nil,
                didMutate: false
            )
        }
    }

    private func handleLogTransaction(
        argumentsJSON: String,
        operationID opID: UUID,
        originalPrompt: String,
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async -> ToolOutcome {
        let draft: ParsedTransactionDraft
        do {
            draft = try NebiusLLMService.decodeLogTransactionArguments(argumentsJSON, referenceDate: .now)
        } catch {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                createdTransactionID: nil,
                didMutate: false
            )
        }

        phase = .working(status: "Logging Rs \(PKRFormatter.number(draft.amount)) at \(draft.title)…")

        var prefetchedLogo: CachedLogo?
        if draft.isRecognizedBrand {
            prefetchedLogo = await LogoDiscoveryService.shared.resolveLogoWithinDeadline(
                for: draft.title,
                domainHint: draft.brandDomain,
                credentials: logoCredentials,
                timeoutSeconds: 1.8
            )
        }

        guard owns(opID), !Task.isCancelled else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Cancelled"]), createdTransactionID: nil, didMutate: false)
        }

        let liveAccounts = fetchLiveAccounts(in: context)
        let defaultAccount = liveAccounts.first(where: \.isDefault) ?? liveAccounts.first

        let matchedAccount = matchAccount(named: draft.accountName, in: liveAccounts) ?? defaultAccount
        let destinationAccount = draft.kind == .transfer
            ? matchAccount(named: draft.destinationAccountName, in: liveAccounts)
            : nil

        do {
            let tx = try LedgerOperations.createTransaction(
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
                logoSlug: prefetchedLogo?.slug,
                logoPlate: prefetchedLogo?.plate ?? .white
            )

            // Finish logo fetch in background if it took longer than the 1.8s deadline
            if draft.isRecognizedBrand && tx.logoSlug == nil {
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

            return ToolOutcome(
                toolResultJSON: encodeJSON([
                    "ok": true,
                    "transaction_id": tx.id.uuidString,
                    "title": tx.title,
                    "amount": tx.amount,
                    "account": tx.account?.name ?? "Cash"
                ]),
                createdTransactionID: tx.id,
                didMutate: true
            )
        } catch {
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]),
                createdTransactionID: nil,
                didMutate: false
            )
        }
    }

    private func handleListRecentTransactions(argumentsJSON: String, in context: ModelContext) -> ToolOutcome {
        struct ListArgs: Decodable {
            let limit: Int?
            let query: String?
        }
        let args = (try? JSONDecoder().decode(ListArgs.self, from: Data(argumentsJSON.utf8)))
        let maxCount = max(1, min(30, args?.limit ?? 10))
        let keyword = args?.query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let descriptor = FetchDescriptor<Transaction>(
            sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)]
        )
        let all = (try? context.fetch(descriptor)) ?? []
        let filtered: [Transaction]
        if let keyword, !keyword.isEmpty {
            filtered = all.filter {
                $0.title.lowercased().contains(keyword)
                    || $0.note.lowercased().contains(keyword)
                    || ($0.account?.name.lowercased().contains(keyword) ?? false)
            }
        } else {
            filtered = all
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
            toolResultJSON: encodeJSON(["ok": true, "transactions": rows]),
            createdTransactionID: nil,
            didMutate: false
        )
    }

    private func handleEditTransaction(argumentsJSON: String, in context: ModelContext) -> ToolOutcome {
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
        }
        guard let args = try? JSONDecoder().decode(EditArgs.self, from: Data(argumentsJSON.utf8)),
              let uuid = UUID(uuidString: args.transaction_id) else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Invalid transaction_id"]), createdTransactionID: nil, didMutate: false)
        }

        let fetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == uuid })
        guard let tx = try? context.fetch(fetch).first else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Transaction not found"]), createdTransactionID: nil, didMutate: false)
        }

        let liveAccounts = fetchLiveAccounts(in: context)
        let newAmount: Int?
        if let amt = args.amount, amt.isFinite {
            let rounded = amt.rounded()
            guard rounded >= 1, rounded <= NebiusLLMService.maxSupportedPKR, let valid = Int(exactly: rounded) else {
                return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Invalid amount"]), createdTransactionID: nil, didMutate: false)
            }
            newAmount = valid
        } else {
            newAmount = nil
        }

        let newAccount: Account?? = args.account_name.map { matchAccount(named: $0, in: liveAccounts) }
        let newDest: Account?? = args.destination_account_name.map { matchAccount(named: $0, in: liveAccounts) }
        let newKind = args.kind.flatMap { TransactionKind(rawValue: $0.lowercased()) }
        let newCategory = args.category.map { TransactionCategory.fromLLM($0) }
        let newDate = args.date_iso.map { NebiusLLMService.parseISODay($0, fallback: tx.date) }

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
            return ToolOutcome(
                toolResultJSON: encodeJSON(["ok": true, "transaction_id": tx.id.uuidString]),
                createdTransactionID: tx.id,
                didMutate: true
            )
        } catch {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]), createdTransactionID: nil, didMutate: false)
        }
    }

    private func handleDeleteTransaction(argumentsJSON: String, in context: ModelContext) -> ToolOutcome {
        struct DeleteArgs: Decodable { let transaction_id: String }
        guard let args = try? JSONDecoder().decode(DeleteArgs.self, from: Data(argumentsJSON.utf8)),
              let uuid = UUID(uuidString: args.transaction_id) else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Invalid transaction_id"]), createdTransactionID: nil, didMutate: false)
        }
        let fetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == uuid })
        guard let tx = try? context.fetch(fetch).first else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Transaction not found"]), createdTransactionID: nil, didMutate: false)
        }
        let title = tx.title
        do {
            try LedgerOperations.deleteTransaction(tx, in: context)
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": true, "deleted": title]), createdTransactionID: nil, didMutate: true)
        } catch {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]), createdTransactionID: nil, didMutate: false)
        }
    }

    private func handleCreateAccount(
        argumentsJSON: String,
        operationID opID: UUID,
        in context: ModelContext,
        logoCredentials: LogoSearchCredentials
    ) async -> ToolOutcome {
        struct CreateAccArgs: Decodable {
            let name: String
            let kind: String
            let balance: Double
            let is_default: Bool?
        }
        guard let args = try? JSONDecoder().decode(CreateAccArgs.self, from: Data(argumentsJSON.utf8)),
              args.balance.isFinite,
              abs(args.balance) <= NebiusLLMService.maxSupportedPKR,
              let balanceInt = Int(exactly: args.balance.rounded()) else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Invalid account arguments"]), createdTransactionID: nil, didMutate: false)
        }

        let kind = AccountKind(rawValue: args.kind) ?? .bank
        let cleanName = args.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Account name is required"]), createdTransactionID: nil, didMutate: false)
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
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Cancelled"]), createdTransactionID: nil, didMutate: false)
        }

        let existing = fetchLiveAccounts(in: context)
        do {
            let acc = try LedgerOperations.createAccount(
                in: context,
                existingAccounts: existing,
                name: cleanName,
                kind: kind,
                balance: balanceInt,
                isDefault: args.is_default ?? false,
                logoSlug: logo?.slug,
                logoPlate: logo?.plate ?? .white
            )
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": true, "account": acc.name, "balance": acc.balance]), createdTransactionID: nil, didMutate: true)
        } catch {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]), createdTransactionID: nil, didMutate: false)
        }
    }

    private func handleUpdateAccount(argumentsJSON: String, in context: ModelContext) -> ToolOutcome {
        struct UpdateAccArgs: Decodable {
            let account_name: String
            let new_name: String?
            let new_balance: Double?
            let is_default: Bool?
        }
        guard let args = try? JSONDecoder().decode(UpdateAccArgs.self, from: Data(argumentsJSON.utf8)) else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Invalid arguments"]), createdTransactionID: nil, didMutate: false)
        }
        let all = fetchLiveAccounts(in: context)
        guard let target = matchAccount(named: args.account_name, in: all) else {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": "Account '\(args.account_name)' not found"]), createdTransactionID: nil, didMutate: false)
        }

        let balanceOverride: Int?
        if let bal = args.new_balance, bal.isFinite, abs(bal) <= NebiusLLMService.maxSupportedPKR {
            balanceOverride = Int(exactly: bal.rounded())
        } else {
            balanceOverride = nil
        }

        do {
            try LedgerOperations.updateAccount(
                target,
                allAccounts: all,
                in: context,
                name: args.new_name ?? target.name,
                kind: target.kind,
                balance: balanceOverride,
                isDefault: args.is_default ?? target.isDefault,
                logoSlug: target.logoSlug,
                logoPlate: target.logoPlate
            )
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": true, "account": target.name, "balance": target.balance]), createdTransactionID: nil, didMutate: true)
        } catch {
            return ToolOutcome(toolResultJSON: encodeJSON(["ok": false, "error": error.localizedDescription]), createdTransactionID: nil, didMutate: false)
        }
    }

    // MARK: - Helpers

    private func beginNewOperation(initialPhase: ComposerPhase) -> UUID {
        activeTask?.cancel()
        activeTask = nil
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
        statusToast = message
        toastClearTask?.cancel()
        toastClearTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            statusToast = nil
        }
    }

    private func fetchLiveAccounts(in context: ModelContext) -> [Account] {
        let descriptor = FetchDescriptor<Account>(
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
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

    private func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false}"
        }
        return str
    }
}
