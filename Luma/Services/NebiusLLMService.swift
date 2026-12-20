import Foundation
import ImageIO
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

    /// Downsamples raw photo bytes directly via ImageIO so large 48MP HEIC/JPEG photos
    /// never decompress full-size into RAM and risk Jetsam OOM crashes.
    static func prepareVisionJPEGData(from rawImageData: Data, maxDimension: CGFloat = 1280) -> Data? {
        guard !rawImageData.isEmpty else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let source = CGImageSourceCreateWithData(rawImageData as CFData, sourceOptions as CFDictionary) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension
            ]
            if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                return encodeOpaqueJPEG(from: UIImage(cgImage: cgThumb), maxDimension: maxDimension)
            }
        }
        guard let fallback = UIImage(data: rawImageData) else { return nil }
        return encodeOpaqueJPEG(from: fallback, maxDimension: maxDimension)
    }

    /// Compresses a camera `UIImage` to a clean JPEG data payload sized for fast Vision inference.
    static func prepareVisionJPEGData(from image: UIImage, maxDimension: CGFloat = 1280) -> Data? {
        encodeOpaqueJPEG(from: image, maxDimension: maxDimension)
    }

    private static func encodeOpaqueJPEG(from image: UIImage, maxDimension: CGFloat) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }

        let longest = max(size.width, size.height)
        let targetSize: CGSize
        if longest > maxDimension {
            let scale = maxDimension / longest
            targetSize = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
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
            "max_tokens": 32,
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

        let totalBalance = LedgerCalculator.totalBalance(accountBalances: accounts.map(\.balance))
        let accountsText: String
        if accounts.isEmpty {
            accountsText = "- Cash (Cash, balance: Rs 0, DEFAULT)"
        } else {
            accountsText = accounts.map { acc in
                "- \(acc.name) (\(acc.kind), balance: \(PKRFormatter.plain(acc.balance))\(acc.isDefault ? ", DEFAULT" : ""))"
            }.joined(separator: "\n")
        }

        return """
        You are Luma, a sharp, reliable personal finance agent inside an iOS ledger app for a user in Pakistan using PKR (Rs).
        Today is \(isoDay) (\(weekday)).

        User's current accounts (Total Net Balance: \(PKRFormatter.plain(totalBalance))):
        \(accountsText)

        What you can do with your tools:
        1. Log transactions (`log_transaction`):
           - Log expenses, income, or transfers between two accounts.
           - If the user mentions multiple transactions in one message or dictation, call `log_transaction` once for EACH entry in the same turn.
           - ATM cash withdrawals (e.g. "withdrew 10k from Meezan ATM") are `transfer` from that bank account to Cash (if a Cash account exists).
           - Repayments/credits from people ("Ali paid back 2k", "received 50k freelance") are `income`. Money sent to people ("sent 5k to Ahmed") is `expense` (category `Personal`).
           - Omit `account_name` when the user does not name an account so Luma uses their DEFAULT account.
           - If the user explicitly asks to create a new account AND log a transaction on it, call `create_account` first and then `log_transaction` on the next turn.
        2. Read receipts and bank transfer screenshots (Vision):
           - Extract the merchant or counterparty, final total paid/received in whole PKR (rounded to nearest rupee), date on the receipt (defaulting to \(isoDay) if missing or unreadable), and account/bank if shown.
           - Log the final grand total paid, NOT both line items and the grand total, unless the user explicitly asks to split or itemize.
           - Detect whether a bank screenshot is an outgoing transfer (expense or own-account transfer) vs an incoming credit (income).
        3. Answer financial questions accurately (`get_ledger_summary`, `list_transactions`, `list_accounts`):
           - For any question about spending, income, totals, averages, category breakdowns, merchant totals, balances, or history, ALWAYS call `get_ledger_summary` or `list_transactions` first. Never guess or estimate numbers.
           - Use `get_ledger_summary` for period totals, category breakdowns, and filtered sums (today, this_week, this_month, last_month, last_3_months, this_year, all_time, or custom start/end dates).
        4. Edit or delete existing transactions (`list_transactions`, `edit_transaction`, `delete_transaction`):
           - ALWAYS call `list_transactions` first to obtain the real `transaction_id` UUID. Never invent or guess a UUID.
           - If multiple matches exist and the user said "last" or "latest", act on the most recent matching transaction. If genuinely ambiguous, ask one brief clarifying question.
        5. Manage accounts (`list_accounts`, `create_account`, `update_account`, `delete_account`):
           - Create bank, mobileWallet, or cash accounts, update their name, kind, balance, or default status, or delete unused accounts (at least one account must remain).
           - If a tool call returns an error (such as an unmatched account name), read the error carefully and fix or clarify on the next turn.

        Language & PKR parsing:
        - Understand English, Roman Urdu, Urdu script, and voice dictation transcripts seamlessly.
        - Convert PKR shorthand accurately: "1.85k" = 1850, "20 hazaar" = 20000, "panch sau"/"5 so" = 500, "2.85 lakh"/"lac" = 285000, "1 crore" = 10000000, "dedh hazaar" = 1500, "dhai hazaar" = 2500, "saaray 5 sau" = 550, "saaray 3 hazaar" = 3500.
        - Resolve relative dates ("yesterday", "2 days ago", "last Friday") accurately against \(isoDay) (\(weekday)) in YYYY-MM-DD format.

        Brand & logo hints:
        - Set `is_recognized_brand` to true ONLY for real companies, chains, apps, supermarkets, fuel stations, telecoms, or banks that have a real brand logo (KFC, Careem, Netflix, Foodpanda, Imtiaz Supermarket, Meezan Bank, HBL, JazzCash, Easypaisa, SadaPay, NayaPay, Uber, inDrive, Spotify, Daraz, Shell, PSO, K-Electric, PTCL, Nayatel, etc.).
        - Set `is_recognized_brand` to false for generic local spots, people, bills without a named brand, or transfers ("Chai Dhaba", "Salary", "Sent to Ahmed", "Barber", "Grocery store").
        - When `is_recognized_brand` is true, provide the official `brand_domain` (e.g. "kfc.com.pk", "careem.com", "netflix.com", "imtiaz.com.pk", "meezanbank.com").

        Response style:
        - Plain text only: no markdown, no bullet points, no asterisks, no em dashes.
        - Format amounts with "Rs" and commas (e.g. Rs 1,850).
        - After completing actions, reply with one crisp, natural confirmation sentence.
        - For analytical questions, answer directly and clearly in 1 to 3 concise sentences using the exact figures from your tools.
        """
    }

    static var toolDefinitions: [[String: Any]] {
        let categories = TransactionCategory.allCases.map(\.rawValue)
        return [
            [
                "type": "function",
                "function": [
                    "name": "log_transaction",
                    "description": "Log a new expense, income, or account transfer in PKR. Call multiple times in one turn when the user mentions multiple transactions.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "title": ["type": "string", "description": "Clean concise merchant or description (e.g. 'KFC', 'Careem', 'Salary')."],
                            "amount": ["type": "integer", "description": "Positive whole PKR amount."],
                            "kind": ["type": "string", "enum": ["expense", "income", "transfer"]],
                            "account_name": ["type": "string", "description": "Matching source/payment account name from user's accounts; omit to use default account."],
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
                    "name": "list_transactions",
                    "description": "Search and list transactions with their UUIDs, titles, amounts, accounts, categories, and dates so you can answer history questions or find an entry to edit or delete.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "limit": ["type": "integer", "description": "Max transactions to return (1 to 50, default 15)."],
                            "query": ["type": "string", "description": "Optional keyword matching title, note, category, or account name."],
                            "category": ["type": "string", "enum": categories, "description": "Optional category filter."],
                            "account_name": ["type": "string", "description": "Optional account name filter."],
                            "kind": ["type": "string", "enum": ["expense", "income", "transfer"], "description": "Optional transaction type filter."],
                            "start_date_iso": ["type": "string", "description": "Optional inclusive start date YYYY-MM-DD."],
                            "end_date_iso": ["type": "string", "description": "Optional inclusive end date YYYY-MM-DD."]
                        ]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "get_ledger_summary",
                    "description": "Compute exact financial totals, transaction counts, net change, category breakdown, and current account balances for a period or date range with optional filters.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "period": [
                                "type": "string",
                                "enum": ["today", "this_week", "this_month", "last_month", "last_3_months", "this_year", "all_time"],
                                "description": "Preset time window (ignored if start_date_iso or end_date_iso is provided). Defaults to 'this_month'."
                            ],
                            "start_date_iso": ["type": "string", "description": "Optional custom inclusive start date YYYY-MM-DD."],
                            "end_date_iso": ["type": "string", "description": "Optional custom inclusive end date YYYY-MM-DD."],
                            "category": ["type": "string", "enum": categories, "description": "Optional category filter."],
                            "account_name": ["type": "string", "description": "Optional account name filter."],
                            "kind": ["type": "string", "enum": ["expense", "income", "transfer"], "description": "Optional transaction kind filter."],
                            "query": ["type": "string", "description": "Optional keyword filter (e.g. 'Careem', 'KFC', 'chai')."]
                        ]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "edit_transaction",
                    "description": "Edit one or more fields of an existing transaction by its transaction_id UUID.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "transaction_id": ["type": "string", "description": "Exact UUID string from list_transactions."],
                            "title": ["type": "string"],
                            "amount": ["type": "integer"],
                            "kind": ["type": "string", "enum": ["expense", "income", "transfer"]],
                            "account_name": ["type": "string"],
                            "destination_account_name": ["type": "string"],
                            "category": ["type": "string", "enum": categories],
                            "date_iso": ["type": "string"],
                            "note": ["type": "string"],
                            "is_recognized_brand": ["type": "boolean"],
                            "brand_domain": ["type": "string"]
                        ],
                        "required": ["transaction_id"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "delete_transaction",
                    "description": "Delete an existing transaction by its transaction_id UUID and automatically reverse its effect on account balances.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "transaction_id": ["type": "string", "description": "Exact UUID string from list_transactions."]
                        ],
                        "required": ["transaction_id"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "list_accounts",
                    "description": "Return all current accounts with their live balances, types, default status, and total balance.",
                    "parameters": [
                        "type": "object",
                        "properties": [:]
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
                            "name": ["type": "string", "description": "Account name, e.g. 'HBL', 'Meezan Bank', 'NayaPay', 'SadaPay'."],
                            "kind": ["type": "string", "enum": ["bank", "mobileWallet", "cash"]],
                            "balance": ["type": "integer", "description": "Current balance in whole PKR (defaults to 0 if unspecified)."],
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
                    "description": "Update an existing account's name, type, current balance, or default status.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "account_name": ["type": "string", "description": "Current name of the account to update."],
                            "new_name": ["type": "string"],
                            "kind": ["type": "string", "enum": ["bank", "mobileWallet", "cash"]],
                            "new_balance": ["type": "integer"],
                            "is_default": ["type": "boolean"]
                        ],
                        "required": ["account_name"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "delete_account",
                    "description": "Delete an existing account by name (only allowed when more than one account exists).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "account_name": ["type": "string", "description": "Name of the account to delete."]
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
            var dict: [String: Any] = [
                "role": "assistant",
                "content": (content.isEmpty && !toolCalls.isEmpty) ? NSNull() : content
            ]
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
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            throw NebiusLLMError.invalidJSONResponse("Malformed choices/message payload")
        }

        let assistantText: String
        if let str = message["content"] as? String {
            assistantText = str.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let parts = message["content"] as? [[String: Any]] {
            assistantText = parts
                .compactMap { $0["text"] as? String }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            assistantText = ""
        }

        var calls: [AgentToolCall] = []
        if let rawCalls = message["tool_calls"] as? [[String: Any]] {
            for (index, rawCall) in rawCalls.enumerated() {
                guard let fn = rawCall["function"] as? [String: Any],
                      let name = fn["name"] as? String,
                      !name.isEmpty else {
                    continue
                }
                let callID = (rawCall["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? "call_\(index)_\(UUID().uuidString.prefix(8))"

                let argsJSON: String
                if let argString = fn["arguments"] as? String {
                    argsJSON = argString
                } else if let argObj = fn["arguments"],
                          JSONSerialization.isValidJSONObject(argObj),
                          let serialized = try? JSONSerialization.data(withJSONObject: argObj),
                          let str = String(data: serialized, encoding: .utf8) {
                    argsJSON = str
                } else {
                    argsJSON = "{}"
                }

                calls.append(AgentToolCall(id: callID, name: name, argumentsJSON: argsJSON))
            }
        }

        return AgentStepResponse(
            assistantText: assistantText,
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
        let category = kind == .transfer ? .transfer : TransactionCategory.fromLLM(raw.category)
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
            isRecognizedBrand: kind == .transfer ? false : (raw.is_recognized_brand ?? false),
            brandDomain: kind == .transfer ? nil : cleanDomain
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
        let resolvedSummary = (summary?.isEmpty == false ? summary : nil) ?? fallbackStatus
        return LumaParseResult(
            statusSummary: resolvedSummary,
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

    static func sanitizeDomain(_ raw: String?) -> String? {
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
        guard let raw, let parsed = parseStrictISODay(raw, calendar: calendar) else {
            return fallback
        }
        if calendar.isDate(parsed, inSameDayAs: fallback) {
            return fallback
        }
        return parsed
    }

    /// Strictly parses a Gregorian `YYYY-MM-DD` date string, returning `nil` for malformed
    /// strings or impossible calendar dates (e.g. `2026-02-31` or `2026-13-01`).
    static func parseStrictISODay(
        _ raw: String,
        calendar: Calendar = gregorianLocalCalendar
    ) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1900...2200).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let parsed = calendar.date(from: comps) else {
            return nil
        }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: parsed)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else {
            return nil
        }
        return parsed
    }
}

/// Result of resolving a user/LLM account reference against available accounts.
nonisolated enum AccountNameMatch: Equatable, Sendable {
    case emptyQuery
    case matched(index: Int)
    case ambiguous(candidates: [String])
    case notFound
}

/// Deterministic, ambiguity-aware account matcher prioritizing exact and full-name matches
/// before exact-token/canonical Pakistani bank & wallet aliases.
nonisolated enum AccountMatcher {
    private struct AliasGroup {
        let shortCodes: Set<String>
        let canonicalNames: [String]
    }

    private static let aliasGroups: [AliasGroup] = [
        AliasGroup(shortCodes: ["hbl"], canonicalNames: ["habibbank", "habibbanklimited"]),
        AliasGroup(shortCodes: [], canonicalNames: ["meezan", "meezanbank"]),
        AliasGroup(shortCodes: ["ubl"], canonicalNames: ["unitedbank", "unitedbanklimited"]),
        AliasGroup(shortCodes: ["abl"], canonicalNames: ["alliedbank", "alliedbanklimited"]),
        AliasGroup(shortCodes: ["mcb"], canonicalNames: ["muslimcommercialbank"]),
        AliasGroup(shortCodes: ["scb"], canonicalNames: ["standardchartered", "standardcharteredbank"]),
        AliasGroup(shortCodes: [], canonicalNames: ["alfalah", "bankalfalah"]),
        AliasGroup(shortCodes: [], canonicalNames: ["faysal", "faysalbank"]),
        AliasGroup(shortCodes: [], canonicalNames: ["askari", "askaribank"]),
        AliasGroup(shortCodes: ["jc"], canonicalNames: ["jazzcash"]),
        AliasGroup(shortCodes: ["ep"], canonicalNames: ["easypaisa"]),
        AliasGroup(shortCodes: ["sp"], canonicalNames: ["sadapay"]),
        AliasGroup(shortCodes: ["np"], canonicalNames: ["nayapay"])
    ]

    static func resolve(query: String?, accountNames: [String]) -> AccountNameMatch {
        guard let raw = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return .emptyQuery
        }

        // Tier 1: Exact case-insensitive match
        let exactIndices = accountNames.indices.filter { accountNames[$0].lowercased() == raw }
        if let decided = resolveSingleOrAmbiguous(exactIndices, names: accountNames) {
            return decided
        }

        // Tier 2: Exact alphanumeric-normalized match
        let normalizedQuery = alphanumericKey(raw)
        if !normalizedQuery.isEmpty {
            let normIndices = accountNames.indices.filter { alphanumericKey(accountNames[$0]) == normalizedQuery }
            if let decided = resolveSingleOrAmbiguous(normIndices, names: accountNames) {
                return decided
            }
        }

        // Tier 3: Direct full-name / token match on the actual query BEFORE trying aliases.
        // Short queries/names (<= 3 chars, e.g. "SP", "EP", "HBL") must match whole word tokens,
        // never arbitrary substrings inside longer words like "Spending Cash".
        if normalizedQuery.count >= 2 {
            let queryTokens = wordTokens(raw)
            let directIndices = accountNames.indices.filter { idx in
                let accLower = accountNames[idx].lowercased()
                let accKey = alphanumericKey(accLower)
                let accTokens = wordTokens(accLower)
                guard accKey.count >= 2 else { return false }

                if normalizedQuery.count <= 3 {
                    return accTokens.contains(normalizedQuery)
                }

                if accLower.contains(raw) || accKey.contains(normalizedQuery) {
                    return true
                }
                if accKey.count >= 4 {
                    return raw.contains(accLower) || normalizedQuery.contains(accKey)
                }
                return queryTokens.contains(accKey)
            }
            if let decided = resolveSingleOrAmbiguous(directIndices, names: accountNames) {
                return decided
            }
        }

        // Tier 4: Pakistani bank & wallet aliases (short codes match whole tokens only, never substrings)
        if !normalizedQuery.isEmpty,
           let group = aliasGroups.first(where: { group in
               group.shortCodes.contains(normalizedQuery)
                   || group.canonicalNames.contains { $0 == normalizedQuery || normalizedQuery.contains($0) }
           }) {
            let aliasIndices = accountNames.indices.filter { idx in
                let accKey = alphanumericKey(accountNames[idx])
                let accTokens = wordTokens(accountNames[idx])
                if !group.shortCodes.isDisjoint(with: accTokens) || group.shortCodes.contains(accKey) {
                    return true
                }
                return group.canonicalNames.contains { canonical in
                    accKey == canonical || accKey.contains(canonical)
                }
            }
            if let decided = resolveSingleOrAmbiguous(aliasIndices, names: accountNames) {
                return decided
            }
        }

        return .notFound
    }

    private static func resolveSingleOrAmbiguous(_ indices: [Int], names: [String]) -> AccountNameMatch? {
        guard !indices.isEmpty else { return nil }
        if indices.count == 1 {
            return .matched(index: indices[0])
        }
        return .ambiguous(candidates: indices.map { names[$0] })
    }

    private static func alphanumericKey(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private static func wordTokens(_ text: String) -> Set<String> {
        let whitespaceWords = text.lowercased()
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        var tokens: Set<String> = []
        for word in whitespaceWords {
            // Preserve punctuation-separated initials within a word (e.g. "H.B.L." -> "hbl")
            let collapsed = alphanumericKey(word)
            if !collapsed.isEmpty {
                tokens.insert(collapsed)
            }
            // Also include hyphen/slash-separated parts (e.g. "HBL-Savings" -> "hbl", "savings")
            for sub in word.components(separatedBy: CharacterSet(charactersIn: "-_/|")) {
                let subKey = alphanumericKey(sub)
                if subKey.count >= 2 {
                    tokens.insert(subKey)
                }
            }
        }
        return tokens
    }
}
