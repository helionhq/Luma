import Foundation

/// Pure value-type summary of inflows, outflows, and net flow for a set of transactions.
nonisolated struct FlowSummary: Equatable, Sendable {
    let moneyIn: Int
    let moneyInCount: Int
    let moneyOut: Int
    let moneyOutCount: Int

    var netChange: Int {
        moneyIn - moneyOut
    }
}

/// Pure, testable snapshot of a transaction used for deterministic calculations.
nonisolated struct TransactionMetricsItem: Equatable, Sendable {
    let amount: Int
    let kind: TransactionKind
    let date: Date
}

/// Pure calculations over ledger values — kept decoupled from SwiftData for fast unit testing.
nonisolated enum LedgerCalculator {
    static func totalBalance(accountBalances: [Int]) -> Int {
        accountBalances.reduce(0) { partial, next in
            let (sum, overflow) = partial.addingReportingOverflow(next)
            return overflow ? (next >= 0 ? Int.max : Int.min) : sum
        }
    }

    static func flowSummary(
        for items: [TransactionMetricsItem],
        in period: TransactionPeriod,
        reference: Date = .now,
        calendar: Calendar = .current
    ) -> FlowSummary {
        var moneyIn = 0
        var moneyInCount = 0
        var moneyOut = 0
        var moneyOutCount = 0

        for item in items where period.contains(item.date, reference: reference, calendar: calendar) {
            let magnitude = item.amount == Int.min ? Int.max : abs(item.amount)
            switch item.kind {
            case .income:
                let (sum, overflow) = moneyIn.addingReportingOverflow(magnitude)
                moneyIn = overflow ? Int.max : sum
                moneyInCount += 1
            case .expense:
                let (sum, overflow) = moneyOut.addingReportingOverflow(magnitude)
                moneyOut = overflow ? Int.max : sum
                moneyOutCount += 1
            case .transfer:
                // Internal transfers between own accounts do not alter net worth or total In/Out.
                break
            }
        }

        return FlowSummary(
            moneyIn: moneyIn,
            moneyInCount: moneyInCount,
            moneyOut: moneyOut,
            moneyOutCount: moneyOutCount
        )
    }

    static func countLabel(_ count: Int) -> String {
        count == 1 ? "1 transaction" : "\(count) transactions"
    }
}
