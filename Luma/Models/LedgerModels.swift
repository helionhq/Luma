import Foundation
import SwiftData

@Model
final class Account {
    var id: UUID
    var name: String
    var kindRaw: String
    var balance: Int
    var isDefault: Bool
    var logoSlug: String?
    var logoPlateRaw: String
    var sortOrder: Int
    var createdAt: Date

    @Relationship(deleteRule: .nullify, inverse: \Transaction.account)
    var transactions: [Transaction] = []

    @Relationship(deleteRule: .nullify, inverse: \Transaction.destinationAccount)
    var incomingTransfers: [Transaction] = []

    init(
        id: UUID = UUID(),
        name: String,
        kind: AccountKind,
        balance: Int,
        isDefault: Bool = false,
        logoSlug: String? = nil,
        logoPlate: LogoPlate = .white,
        sortOrder: Int = 0,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.kindRaw = kind.rawValue
        self.balance = balance
        self.isDefault = isDefault
        self.logoSlug = logoSlug
        self.logoPlateRaw = logoPlate.rawValue
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    var kind: AccountKind {
        get { AccountKind(rawValue: kindRaw) ?? .cash }
        set { kindRaw = newValue.rawValue }
    }

    var logoPlate: LogoPlate {
        get { LogoPlate(rawValue: logoPlateRaw) ?? .white }
        set { logoPlateRaw = newValue.rawValue }
    }
}

@Model
final class Transaction {
    var id: UUID
    var title: String
    var amount: Int
    var kindRaw: String
    var categoryRaw: String
    var date: Date
    var note: String
    var loggedWithLuma: Bool
    var originalPrompt: String?
    var logoSlug: String?
    var logoPlateRaw: String
    var createdAt: Date

    var account: Account?
    var destinationAccount: Account?

    init(
        id: UUID = UUID(),
        title: String,
        amount: Int,
        kind: TransactionKind,
        category: TransactionCategory = .other,
        date: Date = .now,
        note: String = "",
        loggedWithLuma: Bool = false,
        originalPrompt: String? = nil,
        logoSlug: String? = nil,
        logoPlate: LogoPlate = .white,
        account: Account? = nil,
        destinationAccount: Account? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.amount = abs(amount)
        self.kindRaw = kind.rawValue
        self.categoryRaw = category.rawValue
        self.date = date
        self.note = note
        self.loggedWithLuma = loggedWithLuma
        self.originalPrompt = originalPrompt
        self.logoSlug = logoSlug
        self.logoPlateRaw = logoPlate.rawValue
        self.account = account
        self.destinationAccount = destinationAccount
        self.createdAt = createdAt
    }

    var kind: TransactionKind {
        get { TransactionKind(rawValue: kindRaw) ?? .expense }
        set { kindRaw = newValue.rawValue }
    }

    var category: TransactionCategory {
        get { TransactionCategory(rawValue: categoryRaw) ?? .other }
        set { categoryRaw = newValue.rawValue }
    }

    var logoPlate: LogoPlate {
        get { LogoPlate(rawValue: logoPlateRaw) ?? .white }
        set { logoPlateRaw = newValue.rawValue }
    }

    /// Subtitle string rendered on `TxRow`, e.g. `"JazzCash · Today"` or `"Meezan Bank → Cash · Today"`.
    var metadataLine: String {
        let day = PKRFormatter.relativeDay(date)
        if kind == .transfer, let from = account?.name, let to = destinationAccount?.name {
            return "\(from) \u{2192} \(to) \u{00B7} \(day)"
        }
        let accountName = account?.name ?? "Cash"
        return "\(accountName) \u{00B7} \(day)"
    }

    /// Signed PKR display string (`− Rs 640`, `+ Rs 285,000`, or `Rs 10,000` for transfers).
    var formattedSignedAmount: String {
        switch kind {
        case .expense:
            PKRFormatter.signed(amount, isIncome: false)
        case .income:
            PKRFormatter.signed(amount, isIncome: true)
        case .transfer:
            PKRFormatter.plain(amount)
        }
    }
}
