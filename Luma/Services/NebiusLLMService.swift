import Foundation
import UIKit
import os

/// Snapshot of an existing user account sent to the LLM for accurate account matching.
nonisolated struct AccountContextItem: Codable, Sendable {
    let name: String
    let kind: String
    let balance: Int
    let isDefault: Bool

    init(name: String, kind: String, balance: Int = 0, isDefault: Bool) {
        self.name = name
        self.kind = kind
        self.balance = balance
        self.isDefault = isDefault
    }
}

/// One parsed transaction returned by the LLM (via tool call or structured JSON).
nonisolated struct ParsedTransactionDraft: Equatable, Sendable {
    let title: String
    let amount: Int
    let kind: TransactionKind
    let accountName: String?
    let destinationAccountName: String?
    let category: TransactionCategory
    let date: Date
    let note: String
    let isRecognizedBrand: Bool
    let brandDomain: String?
}

/// Complete structured parse result supporting 1 or multiple transactions.
nonisolated struct LumaParseResult: Equatable, Sendable {
    let statusSummary: String
    let transactions: [ParsedTransactionDraft]
}

/// One OpenAI-compatible tool call emitted by the agent model.
nonisolated struct AgentToolCall: Equatable, Sendable {
    let id: String
    let name: String
    let argumentsJSON: String
}

/// One assistant step returned by Nebius Token Factory during the agentic tool loop.
nonisolated struct AgentStepResponse: Equatable, Sendable {
    let assistantText: String
    let toolCalls: [AgentToolCall]
}

/// Wire message in the multi-turn agent conversation.
nonisolated enum AgentConversationMessage: Sendable {
    case system(String)
    case userText(String)
    case userImage(prompt: String, jpegBase64: String)
    case assistant(content: String, toolCalls: [AgentToolCall])
    case toolResult(toolCallID: String, content: String)
}

enum NebiusLLMError: LocalizedError, Sendable {
    case missingAPIKey
    case httpError(Int, String)
    case invalidJSONResponse(String)
    case noTransactionsParsed

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Add your Nebius Token Factory API key in Accounts \u{2192} Settings to use Luma."
        case .httpError(let code, let message):
            "Nebius API error (\(code)): \(message)"
        case .invalidJSONResponse(let detail):
            "Couldn't understand Luma's response: \(detail)"
        case .noTransactionsParsed:
            "Couldn't find an action or transaction in that message."
        }
    }
}

/// Client for Nebius Token Factory (`https://api.tokenfactory.nebius.com/v1/chat/completions`)
/// supporting native Vision (`image_url`), high reasoning (`reasoning_effort`), and full
/// OpenAI-compatible multi-turn tool calling on `zai-org/GLM-5.3-Flash`.
nonisolated struct NebiusLLMService: Sendable {
    static let endpoint = URL(string: "https://api.tokenfactory.nebius.com/v1/chat/completions")!
    static let defaultModel = "zai-org/GLM-5.3-Flash"
    static let defaultReasoningEffort = "high"
    static let maxSupportedPKR = 1_000_000_000_000.0

    private static let logger = Logger(subsystem: "com.luma.finance", category: "NebiusLLM")

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Agentic Multi-Turn Vision + Reasoning + Tool Calling

    func runAgentStep(
        messages: [AgentConversationMessage],
        apiKey: String,
        model: String = defaultModel,
        reasoningEffort: String = defaultReasoningEffort
    ) async throws -> AgentStepResponse {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw NebiusLLMError.missingAPIKey }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60

        var body: [String: Any] = [
            "model": model,
            "temperature": 0.1,
            "messages": messages.map(Self.encodeMessage),
            "tools": Self.toolDefinitions,
            "tool_choice": "auto"
        ]

        let normalizedEffort = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalizedEffort.isEmpty, normalizedEffort != "none", normalizedEffort != "off" {
            body["reasoning_effort"] = normalizedEffort
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(statusCode) else {
            let snippet = String(data: data, encoding: .utf8) ?? ""
            throw NebiusLLMError.httpError(statusCode, String(snippet.prefix(240)))
        }

        let step = try Self.decodeAgentStepResponse(data)
        Self.logger.info("Agent step returned \(step.toolCalls.count) tool call(s), \(step.assistantText.count) text chars")
        return step
    }

    /// Compresses a camera or photo-library image to a clean JPEG data payload sized for fast Vision inference.
    static func prepareVisionJPEGData(from rawImageData: Data, maxDimension: CGFloat = 1280) -> Data? {
        guard let image = UIImage(data: rawImageData) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }

        let longest = max(size.width, size.height)
        let targetSize: CGSize
        if longest > maxDimension {
            let scale = maxDimension / longest
            targetSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        } else {
            targetSize = size
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return rendered.jpegData(compressionQuality: 0.78)
    }

    /// Lightweight connectivity check for Settings -> Test Connection.
    func testConnection(
        apiKey: String,
        model: String = defaultModel,
        reasoningEffort: String = defaultReasoningEffort
    ) async throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw NebiusLLMError.missingAPIKey }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30

        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16,
            "messages": [
                ["role": "user", "content": "Reply with OK"]
            ]
        ]
        let normalizedEffort = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalizedEffort.isEmpty, normalizedEffort != "none", normalizedEffort != "off" {
            body["reasoning_effort"] = "low"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let snippet = String(data: data, encoding: .utf8) ?? ""
            throw NebiusLLMError.httpError(code, String(snippet.prefix(180)))
        }
    }

    // MARK: - System Prompt & Tool Schemas

    static func buildAgentSystemPrompt(
        accounts: [AccountContextItem],
        referenceDate: Date = .now
    ) -> String {
        let isoDay = formatISODay(referenceDate)
        let weekdayFormatter = DateFormatter()
        weekdayFormatter.calendar = gregorianLocalCalendar
        weekdayFormatter.locale = Locale(identifier: "en_US")
        weekdayFormatter.dateFormat = "EEEE"
        let weekday = weekdayFormatter.string(from: referenceDate)

        let accountsText: String
        if accounts.isEmpty {
            accountsText = "- Cash (Cash, balance: Rs 0, DEFAULT)"
        } else {
            accountsText = accounts.map { acc in
                "- \(acc.name) (\(acc.kind), balance: \(PKRFormatter.plain(acc.balance))\(acc.isDefault ? ", DEFAULT" : ""))"
            }.joined(separator: "\n")
        }

        return """
        You are Luma, an intelligent personal finance agent for a user in Pakistan using PKR (Rs).
        Today's date is \(isoDay) (\(weekday)).

        User's current accounts:
        \(accountsText)

        Capabilities:
        - You have tools to log transactions (expenses, income, transfers), edit or delete existing transactions, list recent transactions, and create or update accounts.
        - Inputs may be English, Roman Urdu, PKR shorthand ("1.85k" = 1850, "20 hazaar" = 20000, "2.85 lakh" = 285000), voice transcripts, or physical receipts / bank transfer screenshots.
        - For receipt images or bank transfer screenshots: read the merchant name, final total paid (in PKR, rounded to nearest whole rupee), date on the receipt (defaulting to \(isoDay) if unreadable), and payment account if shown, then call `log_transaction`.
        - If a single message mentions multiple transactions, call `log_transaction` once per transaction (you can issue multiple tool calls in one turn).
        - If the user asks to edit or delete a previous transaction, call `list_recent_transactions` first to find the exact `transaction_id`, then call `edit_transaction` or `delete_transaction`.
        - For `is_recognized_brand`: set true ONLY for real companies, chains, apps, supermarkets, or banks that have a real logo (KFC, Careem, Netflix, Foodpanda, Imtiaz Supermarket, Meezan Bank, HBL, JazzCash, Easypaisa, Uber, Spotify, Daraz, Shell, PSO, etc.). Set false for generic local spots or people ("Chai Dhaba", "Salary", "Sent to Ahmed", "Ali paid back", "Barber").
        - When `is_recognized_brand` is true, also provide `brand_domain` (e.g. "kfc.com.pk", "careem.com", "netflix.com", "imtiaz.com.pk", "meezanbank.com").
        - Omit `account_name` if the user did not mention an account so Luma uses their DEFAULT account.
        - After finishing tool calls, reply with one very short confirmation sentence (under 10 words, no markdown, no em dashes).
        """
    }

    static var toolDefinitions: [[String: Any]] {
        let categories = TransactionCategory.allCases.map(\.rawValue)
        return [
            [
                "type": "function",
                "function": [
                    "name": "log_transaction",
                    "description": "Log a new expense, income, or account transfer in PKR.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "title": ["type": "string", "description": "Clean concise merchant or description (e.g. 'KFC', 'Careem', 'Salary')."],
                            "amount": ["type": "integer", "description": "Positive whole PKR amount."],
                            "kind": ["type": "string", "enum": ["expense", "income", "transfer"]],
                            "account_name": ["type": "string", "description": "Matching account name from user's accounts; omit to use default account."],
                            "destination_account_name": ["type": "string", "description": "Required ONLY when kind is 'transfer': destination account name."],
                            "category": ["type": "string", "enum": categories],
                            "date_iso": ["type": "string", "description": "Transaction date in Gregorian YYYY-MM-DD format."],
                            "note": ["type": "string", "description": "Optional brief context note."],
                            "is_recognized_brand": ["type": "boolean", "description": "True only for real recognizable brands, chains, apps, or banks."],
                            "brand_domain": ["type": "string", "description": "Official domain when is_recognized_brand is true, e.g. 'kfc.com.pk'."]
                        ],
                        "required": ["title", "amount", "kind", "category"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "list_recent_transactions",
                    "description": "List recent transactions with their IDs, titles, amounts, accounts, and dates so you can answer questions or locate an entry to edit or delete.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "limit": ["type": "integer", "description": "Max transactions to return (1 to 30, default 10)."],
                            "query": ["type": "string", "description": "Optional merchant, note, or account keyword filter."]
                        ]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "edit_transaction",
                    "description": "Edit fields of an existing transaction by its transaction_id.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "transaction_id": ["type": "string", "description": "UUID string from list_recent_transactions."],
                            "title": ["type": "string"],
                            "amount": ["type": "integer"],
                            "kind": ["type": "string", "enum": ["expense", "income", "transfer"]],
                            "account_name": ["type": "string"],
                            "destination_account_name": ["type": "string"],
                            "category": ["type": "string", "enum": categories],
                            "date_iso": ["type": "string"],
                            "note": ["type": "string"]
                        ],
                        "required": ["transaction_id"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "delete_transaction",
                    "description": "Delete an existing transaction by its transaction_id and automatically adjust account balances.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "transaction_id": ["type": "string", "description": "UUID string from list_recent_transactions."]
                        ],
                        "required": ["transaction_id"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "create_account",
                    "description": "Create a new bank, mobile wallet, or cash account.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string", "description": "Account name, e.g. 'HBL', 'Meezan Bank', 'NayaPay'."],
                            "kind": ["type": "string", "enum": ["bank", "mobileWallet", "cash"]],
                            "balance": ["type": "integer", "description": "Current balance in whole PKR."],
                            "is_default": ["type": "boolean", "description": "Whether to set this as the default account."]
                        ],
                        "required": ["name", "kind", "balance"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "update_account",
                    "description": "Update an existing account's name, current balance, or default status.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "account_name": ["type": "string", "description": "Current name of the account to update."],
                            "new_name": ["type": "string"],
                            "new_balance": ["type": "integer"],
                            "is_default": ["type": "boolean"]
                        ],
                        "required": ["account_name"]
                    ]
                ]
            ]
        ]
    }

    // MARK: - Encoding & Decoding

    private static func encodeMessage(_ message: AgentConversationMessage) -> [String: Any] {
        switch message {
        case .system(let text):
            return ["role": "system", "content": text]
        case .userText(let text):
            return ["role": "user", "content": text]
        case let .userImage(prompt, jpegBase64):
            return [
                "role": "user",
                "content": [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpegBase64)"]]
                ]
            ]
        case let .assistant(content, toolCalls):
            var dict: [String: Any] = ["role": "assistant", "content": content]
            if !toolCalls.isEmpty {
                dict["tool_calls"] = toolCalls.map { call in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.argumentsJSON
                        ]
                    ]
                }
            }
            return dict
        case let .toolResult(toolCallID, content):
            return [
                "role": "tool",
                "tool_call_id": toolCallID,
                "content": content
            ]
        }
    }

    static func decodeAgentStepResponse(_ data: Data) throws -> AgentStepResponse {
        struct RawFunction: Decodable {
            let name: String
            let arguments: String
        }
        struct RawToolCall: Decodable {
            let id: String
            let function: RawFunction
        }
        struct RawMessage: Decodable {
            let content: String?
            let tool_calls: [RawToolCall]?
        }
        struct RawChoice: Decodable {
            let message: RawMessage
        }
        struct RawResponse: Decodable {
            let choices: [RawChoice]
        }

        let decoded: RawResponse
        do {
            decoded = try JSONDecoder().decode(RawResponse.self, from: data)
        } catch {
            throw NebiusLLMError.invalidJSONResponse(error.localizedDescription)
        }

        guard let msg = decoded.choices.first?.message else {
            throw NebiusLLMError.invalidJSONResponse("Empty choices array")
        }

        let calls = (msg.tool_calls ?? []).map {
            AgentToolCall(id: $0.id, name: $0.function.name, argumentsJSON: $0.function.arguments)
        }
        return AgentStepResponse(
            assistantText: (msg.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            toolCalls: calls
        )
    }

    /// Parses arguments JSON from a `log_transaction` tool call into a validated `ParsedTransactionDraft`.
    static func decodeLogTransactionArguments(
        _ argumentsJSON: String,
        referenceDate: Date = .now
    ) throws -> ParsedTransactionDraft {
        let cleaned = extractJSONObject(from: argumentsJSON)
        guard let data = cleaned.data(using: .utf8) else {
            throw NebiusLLMError.invalidJSONResponse("Non-UTF8 tool arguments")
        }

        struct RawArgs: Decodable {
            let title: String
            let amount: Double
            let kind: String?
            let account_name: String?
            let destination_account_name: String?
            let category: String?
            let date_iso: String?
            let note: String?
            let is_recognized_brand: Bool?
            let brand_domain: String?
        }

        let raw = try JSONDecoder().decode(RawArgs.self, from: data)
        guard raw.amount.isFinite else { throw NebiusLLMError.noTransactionsParsed }
        let rounded = raw.amount.rounded()
        guard rounded >= 1, rounded <= maxSupportedPKR, let intAmount = Int(exactly: rounded) else {
            throw NebiusLLMError.noTransactionsParsed
        }

        let cleanTitle = raw.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw NebiusLLMError.noTransactionsParsed }

        let kind = TransactionKind(rawValue: (raw.kind ?? "expense").lowercased()) ?? .expense
        let category = TransactionCategory.fromLLM(raw.category)
        let parsedDate = parseISODay(raw.date_iso, fallback: referenceDate)
        let cleanDomain = sanitizeDomain(raw.brand_domain)

        return ParsedTransactionDraft(
            title: cleanTitle,
            amount: intAmount,
            kind: kind,
            accountName: raw.account_name?.trimmingCharacters(in: .whitespacesAndNewlines),
            destinationAccountName: raw.destination_account_name?.trimmingCharacters(in: .whitespacesAndNewlines),
            category: category,
            date: parsedDate,
            note: (raw.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            isRecognizedBrand: raw.is_recognized_brand ?? false,
            brandDomain: cleanDomain
        )
    }

    /// Legacy structured JSON parser kept for compatibility and unit tests.
    static func decodeStructuredResponse(
        _ rawContent: String,
        referenceDate: Date = .now
    ) throws -> LumaParseResult {
        let cleaned = extractJSONObject(from: rawContent)
        guard let data = cleaned.data(using: .utf8) else {
            throw NebiusLLMError.invalidJSONResponse("Non-UTF8 output")
        }

        struct RawTx: Decodable {
            let title: String
            let amount: Double
            let kind: String
            let account_name: String?
            let destination_account_name: String?
            let category: String?
            let date_iso: String?
            let note: String?
            let is_recognized_brand: Bool?
            let brand_domain: String?
        }

        struct RawPayload: Decodable {
            let status_summary: String?
            let transactions: [RawTx]
        }

        let decoded: RawPayload
        do {
            decoded = try JSONDecoder().decode(RawPayload.self, from: data)
        } catch {
            throw NebiusLLMError.invalidJSONResponse(error.localizedDescription)
        }

        let drafts: [ParsedTransactionDraft] = decoded.transactions.compactMap { raw in
            guard raw.amount.isFinite else { return nil }
            let rounded = raw.amount.rounded()
            guard rounded >= 1, rounded <= maxSupportedPKR, let roundedAmount = Int(exactly: rounded) else {
                return nil
            }
            let cleanTitle = raw.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { return nil }

            let kind = TransactionKind(rawValue: raw.kind.lowercased()) ?? .expense
            let category = TransactionCategory.fromLLM(raw.category)
            let parsedDate = parseISODay(raw.date_iso, fallback: referenceDate)

            return ParsedTransactionDraft(
                title: cleanTitle,
                amount: roundedAmount,
                kind: kind,
                accountName: raw.account_name?.trimmingCharacters(in: .whitespacesAndNewlines),
                destinationAccountName: raw.destination_account_name?.trimmingCharacters(in: .whitespacesAndNewlines),
                category: category,
                date: parsedDate,
                note: (raw.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                isRecognizedBrand: raw.is_recognized_brand ?? false,
                brandDomain: sanitizeDomain(raw.brand_domain)
            )
        }

        guard !drafts.isEmpty else {
            throw NebiusLLMError.noTransactionsParsed
        }

        let fallbackStatus: String
        if drafts.count == 1, let first = drafts.first {
            fallbackStatus = "Logging Rs \(PKRFormatter.number(first.amount)) at \(first.title)…"
        } else {
            fallbackStatus = "Logging \(drafts.count) transactions…"
        }

        let summary = decoded.status_summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        return LumaParseResult(
            statusSummary: (summary?.isEmpty == false) ? summary! : fallbackStatus,
            transactions: drafts
        )
    }

    // MARK: - Helpers

    static func extractJSONObject(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstBrace = trimmed.firstIndex(of: "{"),
           let lastBrace = trimmed.lastIndex(of: "}") {
            return String(trimmed[firstBrace...lastBrace])
        }
        return trimmed
    }

    private static func sanitizeDomain(_ raw: String?) -> String? {
        guard let domain = raw?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .split(separator: "/").first
            .map(String.init),
              !domain.isEmpty else {
            return nil
        }
        return domain
    }

    static var gregorianLocalCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        return cal
    }

    static func formatISODay(_ date: Date, calendar: Calendar = gregorianLocalCalendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    static func parseISODay(
        _ raw: String?,
        fallback: Date,
        calendar: Calendar = gregorianLocalCalendar
    ) -> Date {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return fallback
        }
        let parts = raw.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1900...2200).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return fallback
        }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let parsed = calendar.date(from: comps) else {
            return fallback
        }
        if calendar.isDate(parsed, inSameDayAs: fallback) {
            return fallback
        }
        return parsed
    }
}
