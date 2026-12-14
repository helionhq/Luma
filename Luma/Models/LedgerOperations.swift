import Foundation
import SwiftData
import os

/// Transactional ledger operations on SwiftData's `ModelContext`.
/// Guarantees every transaction create/edit/delete updates account balances atomically.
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
    ) -> Transaction {
        let sanitizedAmount = abs(amount)
        let tx = Transaction(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            amount: sanitizedAmount,
            kind: kind,
            category: category,
            date: date,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            loggedWithLuma: loggedWithLuma,
            originalPrompt: originalPrompt,
            logoSlug: logoSlug,
            logoPlate: logoPlate,
            account: account,
            destinationAccount: kind == .transfer ? destinationAccount : nil
        )
        context.insert(tx)
        applyBalanceEffect(
            amount: sanitizedAmount,
            kind: kind,
            account: account,
            destinationAccount: destinationAccount,
            multiplier: 1
        )
        save(context)
        return tx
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
    ) {
        // Reverse previous balance impact first
        applyBalanceEffect(
            amount: tx.amount,
            kind: tx.kind,
            account: tx.account,
            destinationAccount: tx.destinationAccount,
            multiplier: -1
        )

        if let title { tx.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let amount { tx.amount = abs(amount) }
        if let kind { tx.kind = kind }
        if let category { tx.category = category }
        if let date { tx.date = date }
        if let note { tx.note = note.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let account { tx.account = account }
        if let destinationAccount { tx.destinationAccount = destinationAccount }
        if tx.kind != .transfer { tx.destinationAccount = nil }

        // Apply new balance impact
        applyBalanceEffect(
            amount: tx.amount,
            kind: tx.kind,
            account: tx.account,
            destinationAccount: tx.destinationAccount,
            multiplier: 1
        )
        save(context)
    }

    static func deleteTransaction(_ tx: Transaction, in context: ModelContext) {
        applyBalanceEffect(
            amount: tx.amount,
            kind: tx.kind,
            account: tx.account,
            destinationAccount: tx.destinationAccount,
            multiplier: -1
        )
        context.delete(tx)
        save(context)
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
    ) -> Account {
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
        save(context)
        return account
    }

    static func updateAccount(
        _ account: Account,
        allAccounts: [Account],
        in context: ModelContext,
        name: String,
        kind: AccountKind,
        balance: Int,
        isDefault: Bool,
        logoSlug: String?,
        logoPlate: LogoPlate
    ) {
        account.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        account.kind = kind
        account.balance = balance
        account.logoSlug = logoSlug
        account.logoPlate = logoPlate

        if isDefault {
            for acc in allAccounts {
                acc.isDefault = (acc.id == account.id)
            }
        } else if account.isDefault {
            // Keep at least one default account
            if let fallback = allAccounts.first(where: { $0.id != account.id }) {
                account.isDefault = false
                fallback.isDefault = true
            }
        }
        save(context)
    }

    static func deleteAccount(
        _ account: Account,
        allAccounts: [Account],
        in context: ModelContext
    ) {
        guard allAccounts.count > 1 else { return }
        let wasDefault = account.isDefault
        context.delete(account)
        if wasDefault, let next = allAccounts.first(where: { $0.id != account.id }) {
            next.isDefault = true
        }
        save(context)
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
        save(context)
    }

    /// Populates realistic sample accounts & transactions (mirroring the Luma Doop screens)
    /// when requested from Settings -> Demo Data.
    static func loadSampleData(in context: ModelContext) {
        clearAllData(in: context)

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
        save(context)
    }

    static func clearAllData(in context: ModelContext) {
        do {
            try context.delete(model: Transaction.self)
            try context.delete(model: Account.self)
            save(context)
        } catch {
            logger.error("Failed clearing ledger data: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func applyBalanceEffect(
        amount: Int,
        kind: TransactionKind,
        account: Account?,
        destinationAccount: Account?,
        multiplier: Int
    ) {
        switch kind {
        case .expense:
            account?.balance -= amount * multiplier
        case .income:
            account?.balance += amount * multiplier
        case .transfer:
            account?.balance -= amount * multiplier
            destinationAccount?.balance += amount * multiplier
        }
    }

    private static func save(_ context: ModelContext) {
        do {
            try context.save()
        } catch {
            logger.error("SwiftData save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
