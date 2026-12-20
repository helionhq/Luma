import Foundation

/// Account categories matching the 3-segment control in New Account.
nonisolated enum AccountKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case bank
    case mobileWallet
    case cash

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bank: "Bank"
        case .mobileWallet: "Mobile Wallet"
        case .cash: "Cash"
        }
    }

    var systemSymbol: String {
        switch self {
        case .bank: "building.columns"
        case .mobileWallet: "wallet.bifold"
        case .cash: "banknote"
        }
    }

    /// Best-effort fuzzy mapping from free-form LLM account kind strings.
    static func fromLLM(_ raw: String?) -> AccountKind {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return .bank
        }
        if let exact = Self.allCases.first(where: { $0.rawValue.lowercased() == normalized }) {
            return exact
        }
        if normalized.contains("cash") || normalized.contains("physical") || normalized.contains("hand") {
            return .cash
        }
        if normalized.contains("wallet") || normalized.contains("mobile") || normalized.contains("digital") || normalized.contains("ewallet") {
            return .mobileWallet
        }
        return .bank
    }
}

/// Transaction direction/type matching the 3-segment control in New Transaction.
nonisolated enum TransactionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case expense
    case income
    case transfer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .expense: "Expense"
        case .income: "Income"
        case .transfer: "Transfer"
        }
    }

    var isInflow: Bool {
        self == .income
    }
}

/// Curated personal finance categories for Luma.
nonisolated enum TransactionCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case food = "Food"
    case transport = "Transport"
    case groceries = "Groceries"
    case shopping = "Shopping"
    case entertainment = "Entertainment"
    case bills = "Bills & Utilities"
    case health = "Health"
    case salary = "Salary"
    case transfer = "Transfer"
    case personal = "Personal"
    case other = "Other"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .food: "fork.knife"
        case .transport: "car.fill"
        case .groceries: "basket.fill"
        case .shopping: "bag.fill"
        case .entertainment: "tv.fill"
        case .bills: "bolt.fill"
        case .health: "heart.fill"
        case .salary: "banknote.fill"
        case .transfer: "arrow.left.arrow.right"
        case .personal: "person.fill"
        case .other: "tag.fill"
        }
    }

    /// Best-effort fuzzy mapping from free-form LLM category strings.
    static func fromLLM(_ raw: String?) -> TransactionCategory {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return .other
        }
        if let exact = Self.allCases.first(where: { $0.rawValue.lowercased() == normalized }) {
            return exact
        }
        if normalized.contains("food") || normalized.contains("dining") || normalized.contains("coffee") || normalized.contains("restaurant") || normalized.contains("chai") {
            return .food
        }
        if normalized.contains("transport") || normalized.contains("ride") || normalized.contains("uber") || normalized.contains("careem") || normalized.contains("fuel") || normalized.contains("petrol") {
            return .transport
        }
        if normalized.contains("grocer") || normalized.contains("supermarket") || normalized.contains("mart") {
            return .groceries
        }
        if normalized.contains("shop") || normalized.contains("cloth") || normalized.contains("tech") || normalized.contains("electronic") {
            return .shopping
        }
        if normalized.contains("entertain") || normalized.contains("stream") || normalized.contains("subscrip") || normalized.contains("movie") || normalized.contains("game") {
            return .entertainment
        }
        if normalized.contains("bill") || normalized.contains("util") || normalized.contains("internet") || normalized.contains("electric") || normalized.contains("rent") || normalized.contains("phone") {
            return .bills
        }
        if normalized.contains("health") || normalized.contains("med") || normalized.contains("pharm") || normalized.contains("doctor") || normalized.contains("gym") {
            return .health
        }
        if normalized.contains("salary") || normalized.contains("pay") || normalized.contains("income") || normalized.contains("freelance") || normalized.contains("bonus") {
            return .salary
        }
        if normalized.contains("transfer") {
            return .transfer
        }
        if normalized.contains("person") || normalized.contains("friend") || normalized.contains("family") || normalized.contains("gift") || normalized.contains("lend") || normalized.contains("loan") {
            return .personal
        }
        return .other
    }
}

/// Visual framing for a cached brand/bank logo inside a circular tile.
/// Mirrors Doop's `TxRow` plate prop: `white`, `black`, or `cover`.
nonisolated enum LogoPlate: String, Codable, Sendable {
    case white
    case black
    case cover
}

/// Period selector options matching `06 Period Menu`.
nonisolated enum TransactionPeriod: Equatable, Hashable, Sendable {
    case thisMonth
    case lastMonth
    case last3Months
    case thisYear
    case allTime
    case customMonth(year: Int, month: Int)

    var pillLabel: String {
        switch self {
        case .thisMonth: "This Month"
        case .lastMonth: "Last Month"
        case .last3Months: "Last 3 Months"
        case .thisYear: "This Year"
        case .allTime: "All Time"
        case let .customMonth(year, month):
            Self.shortMonthYear(year: year, month: month)
        }
    }

    func subtitle(reference: Date = .now, calendar: Calendar = .current) -> String {
        switch self {
        case .thisMonth:
            return PKRFormatter.monthYear(reference, calendar: calendar)
        case .lastMonth:
            let prev = calendar.date(byAdding: .month, value: -1, to: reference) ?? reference
            return PKRFormatter.monthYear(prev, calendar: calendar)
        case .last3Months:
            let start = calendar.date(byAdding: .month, value: -2, to: reference) ?? reference
            let fmt = DateFormatter()
            fmt.calendar = calendar
            fmt.locale = Locale(identifier: "en_US")
            fmt.dateFormat = "MMM"
            let startStr = fmt.string(from: start)
            let endFmt = DateFormatter()
            endFmt.calendar = calendar
            endFmt.locale = Locale(identifier: "en_US")
            endFmt.dateFormat = "MMM yyyy"
            return "\(startStr) \u{2013} \(endFmt.string(from: reference))"
        case .thisYear:
            return "\(calendar.component(.year, from: reference))"
        case .allTime:
            return "All Time"
        case let .customMonth(year, month):
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = 1
            let date = calendar.date(from: comps) ?? reference
            return PKRFormatter.monthYear(date, calendar: calendar)
        }
    }

    func dateInterval(reference: Date = .now, calendar: Calendar = .current) -> DateInterval? {
        switch self {
        case .thisMonth:
            return calendar.dateInterval(of: .month, for: reference)
        case .lastMonth:
            guard let prev = calendar.date(byAdding: .month, value: -1, to: reference) else { return nil }
            return calendar.dateInterval(of: .month, for: prev)
        case .last3Months:
            guard let currentMonth = calendar.dateInterval(of: .month, for: reference),
                  let start = calendar.date(byAdding: .month, value: -2, to: currentMonth.start) else {
                return nil
            }
            return DateInterval(start: start, end: currentMonth.end)
        case .thisYear:
            return calendar.dateInterval(of: .year, for: reference)
        case .allTime:
            return nil
        case let .customMonth(year, month):
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = 1
            guard let date = calendar.date(from: comps) else { return nil }
            return calendar.dateInterval(of: .month, for: date)
        }
    }

    func contains(_ date: Date, reference: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let interval = dateInterval(reference: reference, calendar: calendar) else {
            return true
        }
        return date >= interval.start && date < interval.end
    }

    private static func shortMonthYear(year: Int, month: Int) -> String {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        let cal = Calendar.current
        let date = cal.date(from: comps) ?? .now
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US")
        fmt.dateFormat = "MMM yyyy"
        return fmt.string(from: date)
    }
}
