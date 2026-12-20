import Foundation
import SwiftData
import os

enum LedgerError: LocalizedError, Sendable {
    case invalidAmount
    case invalidTransferEndpoints
    case missingAccount
    case cannotDeleteLastAccount
    case persistenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            "Amount must be a positive whole PKR value."
        case .invalidTransferEndpoints:
            "Transfers require two different existing accounts (From and To)."
        case .missingAccount:
            "Please select an account before saving."
        case .cannotDeleteLastAccount:
            "You need to keep at least one account."
        case .persistenceFailed(let message):
            "Couldn't save changes: \(message)"
        }
    }
}

/// Input specification for one transaction inside an atomic batch creation.
struct TransactionCreationSpec {
    let title: String
    let amount: Int
    let kind: TransactionKind
    let category: TransactionCategory
    let date: Date
    let note: String
    let account: Account?
    let destinationAccount: Account?
    let loggedWithLuma: Bool
    let originalPrompt: String?
    let logoSlug: String?
    let logoPlate: LogoPlate
}

/// Transactional ledger operations on SwiftData's `ModelContext`.
/// Validates invariants before mutating balances and rolls back `ModelContext` on persistence failure.
enum LedgerOperations {
    private static let logger = Logger(subsystem: "com.luma.finance", category: "Ledger")

    @discardableResult
    static func createTransaction(
        in context: ModelContext,
        title: String,
        amount: Int,
        kind: TransactionKind,
        category: TransactionCategory,
        date: Date,
        note: String,
        account: Account?,
        destinationAccount: Account? = nil,
        loggedWithLuma: Bool = false,
        originalPrompt: String? = nil,
        logoSlug: String? = nil,
        logoPlate: LogoPlate = .white
    ) throws -> Transaction {
        let spec = TransactionCreationSpec(
            title: title,
            amount: amount,
            kind: kind,
            category: category,
            date: date,
            note: note,
            account: account,
            destinationAccount: destinationAccount,
            loggedWithLuma: loggedWithLuma,
            originalPrompt: originalPrompt,
            logoSlug: logoSlug,
            logoPlate: logoPlate
        )
        let created = try createTransactionsBatch([spec], in: context)
        return created[0]
    }

    /// Validates and persists a batch of transactions atomically in one `save()` call.
    @discardableResult
    static func createTransactionsBatch(
        _ specs: [TransactionCreationSpec],
        in context: ModelContext
    ) throws -> [Transaction] {
        // Validate every item before touching any account balances or inserting into context
        for spec in specs {
            try validateTransaction(
                amount: spec.amount,
                kind: spec.kind,
                account: spec.account,
                destinationAccount: spec.destinationAccount
            )
        }

        var inserted: [Transaction] = []
        inserted.reserveCapacity(specs.count)

        let baseTime = Date.now
        for (offset, spec) in specs.enumerated() {
            let sanitizedAmount = spec.amount == Int.min ? Int.max : abs(spec.amount)
            // Preserve ordering across a multi-entry batch so top-to-bottom order is deterministic
            let createdAt = baseTime.addingTimeInterval(Double(specs.count - 1 - offset) * 0.001)
            let tx = Transaction(
                title: spec.title.trimmingCharacters(in: .whitespacesAndNewlines),
                amount: sanitizedAmount,
                kind: spec.kind,
                category: spec.category,
                date: spec.date,
                note: spec.note.trimmingCharacters(in: .whitespacesAndNewlines),
                loggedWithLuma: spec.loggedWithLuma,
                originalPrompt: spec.originalPrompt,
                logoSlug: spec.logoSlug,
                logoPlate: spec.logoPlate,
                account: spec.account,
                destinationAccount: spec.kind == .transfer ? spec.destinationAccount : nil,
                createdAt: createdAt
            )
            context.insert(tx)
            applyBalanceEffect(
                amount: sanitizedAmount,
                kind: spec.kind,
                account: spec.account,
                destinationAccount: spec.destinationAccount,
                multiplier: 1
            )
            inserted.append(tx)
        }

        try saveOrRollback(context)
        return inserted
    }

    static func updateTransaction(
        _ tx: Transaction,
        in context: ModelContext,
        title: String? = nil,
        amount: Int? = nil,
        kind: TransactionKind? = nil,
        category: TransactionCategory? = nil,
        date: Date? = nil,
        note: String? = nil,
        account: Account?? = nil,
        destinationAccount: Account?? = nil
    ) throws {
        let nextAmount = amount ?? tx.amount
        let nextKind = kind ?? tx.kind
        let nextAccount = account ?? tx.account
        let nextDestination = nextKind == .transfer ? (destinationAccount ?? tx.destinationAccount) : nil

        // Validate BEFORE reversing or applying any balance changes
        try validateTransaction(
            amount: nextAmount,
            kind: nextKind,
            account: nextAccount,
            destinationAccount: nextDestination
        )

        // Reverse previous balance impact
        applyBalanceEffect(
            amount: tx.amount,
            kind: tx.kind,
            account: tx.account,
            destinationAccount: tx.destinationAccount,
            multiplier: -1
        )

        if let title { tx.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
        tx.amount = abs(nextAmount)
        tx.kind = nextKind
        if let category { tx.category = category }
        if let date { tx.date = date }
        if let note { tx.note = note.trimmingCharacters(in: .whitespacesAndNewlines) }
        tx.account = nextAccount
        tx.destinationAccount = nextDestination

        // Apply new balance impact
        applyBalanceEffect(
            amount: tx.amount,
            kind: tx.kind,
            account: tx.account,
            destinationAccount: tx.destinationAccount,
            multiplier: 1
        )

        try saveOrRollback(context)
    }

    static func deleteTransaction(_ tx: Transaction, in context: ModelContext) throws {
        applyBalanceEffect(
            amount: tx.amount,
            kind: tx.kind,
            account: tx.account,
            destinationAccount: tx.destinationAccount,
            multiplier: -1
        )
        context.delete(tx)
        try saveOrRollback(context)
    }

    @discardableResult
    static func createAccount(
        in context: ModelContext,
        existingAccounts: [Account],
        name: String,
        kind: AccountKind,
        balance: Int,
        isDefault: Bool,
        logoSlug: String? = nil,
        logoPlate: LogoPlate = .white
    ) throws -> Account {
        let shouldBeDefault = isDefault || existingAccounts.isEmpty
        if shouldBeDefault {
            for acc in existingAccounts {
                acc.isDefault = false
            }
        }
        let nextOrder = (existingAccounts.map(\.sortOrder).max() ?? -1) + 1
        let account = Account(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind,
            balance: balance,
            isDefault: shouldBeDefault,
            logoSlug: logoSlug,
            logoPlate: logoPlate,
            sortOrder: nextOrder
        )
        context.insert(account)
        try saveOrRollback(context)
        return account
    }

    /// Updates an account. Pass `balance: nil` when the user did not edit the balance field so
    /// concurrent live balance mutations (e.g. from AI logging) are preserved untouched.
    static func updateAccount(
        _ account: Account,
        allAccounts: [Account],
        in context: ModelContext,
        name: String,
        kind: AccountKind,
        balance: Int?,
        isDefault: Bool,
        logoSlug: String?,
        logoPlate: LogoPlate
    ) throws {
        account.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        account.kind = kind
        if let balance {
            account.balance = balance
        }
        account.logoSlug = logoSlug
        account.logoPlate = logoPlate

        if isDefault {
            for acc in allAccounts {
                acc.isDefault = (acc.id == account.id)
            }
        } else if account.isDefault {
            if let fallback = allAccounts.first(where: { $0.id != account.id }) {
                account.isDefault = false
                fallback.isDefault = true
            }
        }
        try saveOrRollback(context)
    }

    static func deleteAccount(
        _ account: Account,
        allAccounts: [Account],
        in context: ModelContext
    ) throws {
        guard allAccounts.count > 1 else { throw LedgerError.cannotDeleteLastAccount }
        let wasDefault = account.isDefault
        context.delete(account)
        if wasDefault, let next = allAccounts.first(where: { $0.id != account.id }) {
            next.isDefault = true
        }
        try saveOrRollback(context)
    }

    /// Ensures a new install always has at least one default Cash account ready for instant logging.
    static func ensureDefaultAccountExists(in context: ModelContext) {
        let descriptor = FetchDescriptor<Account>()
        let count = (try? context.fetchCount(descriptor)) ?? 0
        guard count == 0 else { return }

        let cash = Account(
            name: "Cash",
            kind: .cash,
            balance: 0,
            isDefault: true,
            sortOrder: 0
        )
        context.insert(cash)
        try? saveOrRollback(context)
    }

    /// Replaces local data with realistic sample Pakistani accounts & transactions.
    /// Aborts cleanly if clearing existing data fails.
    static func loadSampleData(in context: ModelContext) throws {
        try clearAllData(in: context)

        let cash = Account(name: "Cash", kind: .cash, balance: 18_400, isDefault: true, sortOrder: 0)
        let meezan = Account(name: "Meezan Bank", kind: .bank, balance: 1_152_300, isDefault: false, sortOrder: 1)
        let jazzCash = Account(name: "JazzCash", kind: .mobileWallet, balance: 42_750, isDefault: false, sortOrder: 2)
        let easypaisa = Account(name: "Easypaisa", kind: .mobileWallet, balance: 34_600, isDefault: false, sortOrder: 3)

        [cash, meezan, jazzCash, easypaisa].forEach { context.insert($0) }

        let cal = Calendar.current
        let today = Date.now
        let yesterday = cal.date(byAdding: .day, value: -1, to: today) ?? today
        let threeDaysAgo = cal.date(byAdding: .day, value: -3, to: today) ?? today

        let samples: [Transaction] = [
            Transaction(title: "Chai Dhaba", amount: 350, kind: .expense, category: .food, date: today, note: "Evening chai with friends", loggedWithLuma: true, account: cash),
            Transaction(title: "Salary", amount: 285_000, kind: .income, category: .salary, date: today, note: "Monthly salary", loggedWithLuma: false, account: meezan),
            Transaction(title: "Careem", amount: 640, kind: .expense, category: .transport, date: today, note: "Ride to office", loggedWithLuma: true, account: jazzCash),
            Transaction(title: "Netflix", amount: 2_240, kind: .expense, category: .entertainment, date: today, note: "Monthly subscription", loggedWithLuma: false, account: meezan),
            Transaction(title: "Imtiaz Supermarket", amount: 6_820, kind: .expense, category: .groceries, date: yesterday, note: "Weekly groceries", loggedWithLuma: true, account: meezan),
            Transaction(title: "Sent to Ahmed", amount: 5_000, kind: .expense, category: .personal, date: threeDaysAgo, note: "Dinner split", loggedWithLuma: true, account: easypaisa),
            Transaction(title: "Ali paid back", amount: 2_000, kind: .income, category: .personal, date: threeDaysAgo, note: "Movie tickets", loggedWithLuma: true, account: jazzCash)
        ]

        samples.forEach { context.insert($0) }
        try saveOrRollback(context)
    }

    static func clearAllData(in context: ModelContext) throws {
        do {
            try context.delete(model: Transaction.self)
            try context.delete(model: Account.self)
            try saveOrRollback(context)
        } catch let err as LedgerError {
            throw err
        } catch {
            context.rollback()
            logger.error("Failed clearing ledger data: \(error.localizedDescription, privacy: .public)")
            throw LedgerError.persistenceFailed(error.localizedDescription)
        }
    }

    /// Resets all data and recreates the default Cash account cleanly; aborts if clear fails.
    static func resetToDefaultAccount(in context: ModelContext) throws {
        try clearAllData(in: context)
        let cash = Account(
            name: "Cash",
            kind: .cash,
            balance: 0,
            isDefault: true,
            sortOrder: 0
        )
        context.insert(cash)
        try saveOrRollback(context)
    }

    // MARK: - Validation & Persistence

    private static func validateTransaction(
        amount: Int,
        kind: TransactionKind,
        account: Account?,
        destinationAccount: Account?
    ) throws {
        guard amount > 0 else { throw LedgerError.invalidAmount }
        switch kind {
        case .expense, .income:
            guard account != nil else { throw LedgerError.missingAccount }
        case .transfer:
            guard let from = account, let to = destinationAccount, from.id != to.id else {
                throw LedgerError.invalidTransferEndpoints
            }
        }
    }

    private static func applyBalanceEffect(
        amount: Int,
        kind: TransactionKind,
        account: Account?,
        destinationAccount: Account?,
        multiplier: Int
    ) {
        let (delta, mulOverflow) = amount.multipliedReportingOverflow(by: multiplier)
        guard !mulOverflow else { return }

        switch kind {
        case .expense:
            if let account {
                let (next, overflow) = account.balance.subtractingReportingOverflow(delta)
                account.balance = overflow ? (delta >= 0 ? Int.min : Int.max) : next
            }
        case .income:
            if let account {
                let (next, overflow) = account.balance.addingReportingOverflow(delta)
                account.balance = overflow ? (delta >= 0 ? Int.max : Int.min) : next
            }
        case .transfer:
            guard let from = account, let to = destinationAccount, from.id != to.id else { return }
            let (nextFrom, fromOverflow) = from.balance.subtractingReportingOverflow(delta)
            from.balance = fromOverflow ? (delta >= 0 ? Int.min : Int.max) : nextFrom
            let (nextTo, toOverflow) = to.balance.addingReportingOverflow(delta)
            to.balance = toOverflow ? (delta >= 0 ? Int.max : Int.min) : nextTo
        }
    }

    private static func saveOrRollback(_ context: ModelContext) throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            logger.error("SwiftData save failed (rolled back): \(error.localizedDescription, privacy: .public)")
            throw LedgerError.persistenceFailed(error.localizedDescription)
        }
    }
}
