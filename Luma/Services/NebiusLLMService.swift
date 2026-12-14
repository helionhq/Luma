import Foundation
import os

/// Snapshot of an existing user account sent to the LLM for accurate account matching.
nonisolated struct AccountContextItem: Codable, Sendable {
    let name: String
    let kind: String
    let isDefault: Bool
}

/// One parsed transaction returned by GLM 5.3 Flash.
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

/// Complete LLM parse result supporting 1 or multiple transactions from a single utterance.
nonisolated struct LumaParseResult: Equatable, Sendable {
    let statusSummary: String
    let transactions: [ParsedTransactionDraft]
}

enum NebiusLLMError: LocalizedError, Sendable {
    case missingAPIKey
    case httpError(Int, String)
    case invalidJSONResponse(String)
    case noTransactionsParsed

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Add your Nebius Token Factory API key in Accounts \u{2192} Settings to log with Luma."
        case .httpError(let code, let message):
            "Nebius API error (\(code)): \(message)"
        case .invalidJSONResponse(let detail):
            "Couldn't understand Luma's response: \(detail)"
        case .noTransactionsParsed:
            "Couldn't find a transaction amount or merchant in that note."
        }
    }
}

/// Client for Nebius Token Factory (`https://api.tokenfactory.nebius.com/v1/chat/completions`)
/// running `zai-org/GLM-5.3-Flash` with `reasoning_effort: "high"`.
nonisolated struct NebiusLLMService: Sendable {
    static let endpoint = URL(string: "https://api.tokenfactory.nebius.com/v1/chat/completions")!
    private static let logger = Logger(subsystem: "com.luma.finance", category: "NebiusLLM")

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func parseTransactions(
        from userInput: String,
        accounts: [AccountContextItem],
        referenceDate: Date = .now,
        apiKey: String,
        model: String = "MiniMaxAI/MiniMax-M3",
        reasoningEffort: String = "none"
    ) async throws -> LumaParseResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw NebiusLLMError.missingAPIKey }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 45

        let systemPrompt = Self.buildSystemPrompt(accounts: accounts, referenceDate: referenceDate)

        struct Message: Encodable {
            let role: String
            let content: String
        }
        struct ResponseFormat: Encodable {
            let type: String
        }
        struct ChatRequest: Encodable {
            let model: String
            let messages: [Message]
            let reasoning_effort: String?
            let temperature: Double
            let response_format: ResponseFormat
        }

        let normalizedEffort = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effortParam: String? = (normalizedEffort.isEmpty || normalizedEffort == "none" || normalizedEffort == "off")
            ? nil
            : normalizedEffort

        let payload = ChatRequest(
            model: model,
            messages: [
                Message(role: "system", content: systemPrompt),
                Message(role: "user", content: userInput)
            ],
            reasoning_effort: effortParam,
            temperature: 0.1,
            response_format: ResponseFormat(type: "json_object")
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw NebiusLLMError.httpError(statusCode, String(body.prefix(240)))
        }

        struct ChoiceMessage: Decodable {
            let content: String?
        }
        struct Choice: Decodable {
            let message: ChoiceMessage
        }
        struct ChatResponse: Decodable {
            let choices: [Choice]
        }

        let chatResponse = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let rawContent = chatResponse.choices.first?.message.content, !rawContent.isEmpty else {
            throw NebiusLLMError.invalidJSONResponse("Empty model output")
        }

        Self.logger.info("Nebius GLM-5.3-Flash returned \(rawContent.count) chars")
        return try Self.decodeStructuredResponse(rawContent, referenceDate: referenceDate)
    }

    /// Lightweight connectivity check for Settings -> Test Connection.
    func testConnection(apiKey: String, model: String = "MiniMaxAI/MiniMax-M3") async throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw NebiusLLMError.missingAPIKey }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 25

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16,
            "messages": [
                ["role": "user", "content": "Reply with OK"]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let snippet = String(data: data, encoding: .utf8) ?? ""
            throw NebiusLLMError.httpError(code, String(snippet.prefix(180)))
        }
    }

    // MARK: - Prompt & Parsing

    static func buildSystemPrompt(accounts: [AccountContextItem], referenceDate: Date) -> String {
        let isoDay = formatISODay(referenceDate)
        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = Locale(identifier: "en_US")
        weekdayFormatter.dateFormat = "EEEE"
        let weekday = weekdayFormatter.string(from: referenceDate)

        let accountsText: String
        if accounts.isEmpty {
            accountsText = "- Cash (Cash, DEFAULT)"
        } else {
            accountsText = accounts.map { acc in
                "- \(acc.name) (\(acc.kind)\(acc.isDefault ? ", DEFAULT" : ""))"
            }.joined(separator: "\n")
        }

        return """
        You are Luma, a razor-sharp personal finance parser for a user in Pakistan using PKR (Rs).
        Today's date is \(isoDay) (\(weekday)).

        User's accounts:
        \(accountsText)

        Parse the user's message (typed note, voice transcript, or OCR receipt text; may contain English, Roman Urdu, PKR shorthand like "1.85k", "2 hazaar", "2.85 lakh") into strict JSON with this exact schema:
        {
          "status_summary": "Short present-participle status like 'Logging Rs 1,850 at KFC…'",
          "transactions": [
            {
              "title": "Clean concise merchant or description (e.g. 'KFC', 'Careem', 'Chai Dhaba', 'Salary', 'Sent to Ahmed')",
              "amount": 1850,
              "kind": "expense" | "income" | "transfer",
              "account_name": "Exact matching account name from user's accounts, or null to use DEFAULT",
              "destination_account_name": "Exact destination account name ONLY if kind is 'transfer', else null",
              "category": "Food" | "Transport" | "Groceries" | "Shopping" | "Entertainment" | "Bills & Utilities" | "Health" | "Salary" | "Transfer" | "Personal" | "Other",
              "date_iso": "YYYY-MM-DD",
              "note": "Brief helpful context if mentioned (e.g. 'Ride to office'), else empty string",
              "is_recognized_brand": true or false,
              "brand_domain": "Official website domain like 'kfc.com.pk', 'careem.com', 'netflix.com', 'imtiaz.com.pk', 'meezanbank.com' ONLY when is_recognized_brand is true, else null"
            }
          ]
        }

        Rules:
        - `amount` MUST be a positive whole integer in PKR (round paisas to nearest rupee).
        - If the user mentions multiple items/expenses in one sentence, output multiple objects in `transactions`.
        - If the user did not specify an account, set `account_name` to null (the app uses the default account).
        - Set `is_recognized_brand` to true ONLY for real companies, chains, apps, supermarkets, or banks that have a real logo (KFC, Careem, Netflix, Foodpanda, Imtiaz Supermarket, Shell, Spotify, Uber, McDonald's, Daraz, etc.). Set it to false for generic local spots or people ("Chai Dhaba", "Salary", "Sent to Ahmed", "Ali paid back", "Barber", "Grocery store").
        - Resolve relative dates ("yesterday", "last Friday", "Dec 11") accurately from \(isoDay). Default to \(isoDay) if no date is mentioned.
        - Output ONLY valid JSON, with no markdown fences or extra prose.
        """
    }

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

        let maxSupportedPKR = 1_000_000_000_000.0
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
            let cleanDomain = raw.brand_domain?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
                .split(separator: "/").first
                .map(String.init)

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
                brandDomain: (cleanDomain?.isEmpty == false) ? cleanDomain : nil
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

        let summary = decoded.status_summary?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return LumaParseResult(
            statusSummary: (summary?.isEmpty == false) ? summary! : fallbackStatus,
            transactions: drafts
        )
    }

    /// Strips optional ```json ... ``` fences or leading/trailing prose around a JSON object.
    static func extractJSONObject(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstBrace = trimmed.firstIndex(of: "{"),
           let lastBrace = trimmed.lastIndex(of: "}") {
            return String(trimmed[firstBrace...lastBrace])
        }
        return trimmed
    }

    private static var gregorianLocalCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        return cal
    }

    private static func formatISODay(_ date: Date, calendar: Calendar = gregorianLocalCalendar) -> String {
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
