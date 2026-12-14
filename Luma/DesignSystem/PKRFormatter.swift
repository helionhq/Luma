import Foundation

/// Pure value-type formatting helpers for Pakistani Rupees (PKR / Rs) and Luma dates.
nonisolated enum PKRFormatter {
    /// Formats a whole-rupee integer with commas, e.g. `1248050` -> `"1,248,050"`.
    /// Pure Swift implementation: zero shared mutable `NumberFormatter` state, 100% concurrency-safe.
    static func number(_ amount: Int) -> String {
        let digits = String(abs(amount))
        guard digits.count > 3 else { return digits }

        var result = ""
        result.reserveCapacity(digits.count + (digits.count - 1) / 3)
        let firstGroup = digits.count % 3
        for (index, ch) in digits.enumerated() {
            if index > 0 && (index - firstGroup) % 3 == 0 {
                result.append(",")
            }
            result.append(ch)
        }
        return result
    }

    /// Formats an unsigned PKR figure, e.g. `18400` -> `"Rs 18,400"`, negative -> `"−Rs 18,400"`.
    static func plain(_ amount: Int) -> String {
        let prefix = amount < 0 ? "\u{2212}Rs " : "Rs "
        return prefix + number(amount)
    }

    /// Formats a signed transaction or delta amount with proper typographic minus (`−`).
    /// - Expense / outflow: `"− Rs 350"`
    /// - Income / inflow: `"+ Rs 285,000"`
    static func signed(_ amount: Int, isIncome: Bool) -> String {
        let sign = isIncome ? "+" : "\u{2212}"
        return "\(sign) Rs \(number(amount))"
    }

    /// Formats a net monthly balance change, e.g. `"+ Rs 198,580"` or `"− Rs 12,400"`.
    static func delta(_ netAmount: Int) -> String {
        if netAmount >= 0 {
            return "+ Rs \(number(netAmount))"
        } else {
            return "\u{2212} Rs \(number(netAmount))"
        }
    }

    /// Strictly parses a whole-rupee integer string (allowing optional `"Rs"` prefix and `,` separators),
    /// rejecting decimal notation (e.g. `"12.50"`) or non-numeric characters instead of silently stripping them.
    static func parseAmount(_ raw: String, allowNegative: Bool = false) -> Int? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        // Normalize typographic minus to ASCII minus
        cleaned = cleaned.replacingOccurrences(of: "\u{2212}", with: "-")

        var isNegative = false
        if cleaned.hasPrefix("-") {
            guard allowNegative else { return nil }
            isNegative = true
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        } else if cleaned.hasPrefix("+") {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        }

        if cleaned.lowercased().hasPrefix("rs") {
            cleaned.removeFirst(2)
            cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        }

        // Remove thousand-separator commas only; reject dots, letters, or extra signs
        cleaned = cleaned.replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty, cleaned.allSatisfy(\.isASCII), cleaned.allSatisfy(\.isNumber) else {
            return nil
        }

        guard let magnitude = Int(cleaned), magnitude <= 1_000_000_000_000 else {
            return nil
        }
        return isNegative ? -magnitude : magnitude
    }

    /// Formats a transaction day label for row metadata:
    /// `"Today"`, `"Yesterday"`, or `"Dec 11"` (or `"Dec 11, 2025"` if another year).
    /// Never includes a clock time (logging can happen later).
    static func relativeDay(
        _ date: Date,
        reference: Date = .now,
        calendar: Calendar = .current
    ) -> String {
        if calendar.isDate(date, inSameDayAs: reference) {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: reference),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: reference)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = sameYear ? "MMM d" : "MMM d, yyyy"
        return formatter.string(from: date)
    }

    /// Full date under transaction detail amount, e.g. `"Monday, 14 December"`.
    static func fullDetailDate(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "EEEE, d MMMM"
        return formatter.string(from: date)
    }

    /// Compact date in detail list rows, e.g. `"Mon, Dec 14"`.
    static func shortRowDate(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "EEE, MMM d"
        return formatter.string(from: date)
    }

    /// Month + year subtitle on All Transactions, e.g. `"December 2026"`.
    static func monthYear(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "MMMM yyyy"
        return formatter.string(from: date)
    }
}
