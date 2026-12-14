import SwiftData
import SwiftUI

/// Full transaction history screen matching `05 All Transactions` and `06 Period Menu`.
struct AllTransactionsView: View {
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [SortDescriptor(\Transaction.date, order: .reverse), SortDescriptor(\Transaction.createdAt, order: .reverse)])
    private var allTransactions: [Transaction]

    @State private var selectedPeriod: TransactionPeriod = .thisMonth
    @State private var kindFilter: TransactionKind? = nil
    @State private var showMonthPicker = false

    private var periodTransactions: [Transaction] {
        allTransactions.filter { selectedPeriod.contains($0.date) }
    }

    private var displayedTransactions: [Transaction] {
        guard let kindFilter else { return periodTransactions }
        return periodTransactions.filter { $0.kind == kindFilter }
    }

    private var summary: FlowSummary {
        let items = periodTransactions.map {
            TransactionMetricsItem(amount: $0.amount, kind: $0.kind, date: $0.date)
        }
        return LedgerCalculator.flowSummary(for: items, in: selectedPeriod)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            LumaColor.ground.ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    topBar
                    headerBlock
                    flowCards
                    transactionsListCard
                }
                .padding(.bottom, 48)
            }

            // Subtle bottom fade matching 05 All Transactions
            LinearGradient(
                stops: [
                    .init(color: LumaColor.ground.opacity(0), location: 0.0),
                    .init(color: LumaColor.ground, location: 0.85)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 54)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .lumaInteractivePopGesture()
        .sheet(isPresented: $showMonthPicker) {
            MonthPickerSheet(selectedPeriod: $selectedPeriod)
                .presentationDetents([.height(340)])
                .presentationCornerRadius(38)
                .presentationDragIndicator(.hidden)
        }
    }

    // MARK: - Top Bar & Period Menu (06 Period Menu)

    private var topBar: some View {
        HStack {
            LumaGlassIconButton(
                systemImage: "chevron.left",
                tone: .glass,
                size: .md,
                accessibilityLabel: "Back"
            ) {
                dismiss()
            }

            Spacer()

            Menu {
                periodMenuOption(.thisMonth, label: "This Month")
                periodMenuOption(.lastMonth, label: "Last Month")
                periodMenuOption(.last3Months, label: "Last 3 Months")
                periodMenuOption(.thisYear, label: "This Year")
                periodMenuOption(.allTime, label: "All Time")

                Divider()

                Button {
                    showMonthPicker = true
                } label: {
                    Label("Choose Month…", systemImage: "calendar")
                }
            } label: {
                LumaGlassPillLabel(title: selectedPeriod.pillLabel)
            }
        }
        .padding(.top, 6)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func periodMenuOption(_ period: TransactionPeriod, label: String) -> some View {
        Button {
            LumaHaptics.selection()
            withAnimation(LumaMotion.snappy) {
                selectedPeriod = period
            }
        } label: {
            if selectedPeriod == period {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
    }

    // MARK: - Header

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Transactions")
                .font(.system(size: 34, weight: .bold))
                .tracking(-0.9)
                .foregroundStyle(LumaColor.ink)

            Text(selectedPeriod.subtitle())
                .font(.system(size: 15))
                .tracking(-0.2)
                .foregroundStyle(LumaColor.ink2)
        }
        .padding(.top, 14)
        .padding(.horizontal, 20)
    }

    // MARK: - Money In / Money Out Flow Cards

    private var flowCards: some View {
        VStack(spacing: 8) {
            Button {
                LumaHaptics.selection()
                withAnimation(LumaMotion.snappy) {
                    kindFilter = (kindFilter == .income) ? nil : .income
                }
            } label: {
                FlowCardView(
                    isIncome: true,
                    label: "Money In",
                    countText: LedgerCalculator.countLabel(summary.moneyInCount),
                    amountText: PKRFormatter.signed(summary.moneyIn, isIncome: true),
                    isSelectedFilter: kindFilter == .income
                )
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.985))

            Button {
                LumaHaptics.selection()
                withAnimation(LumaMotion.snappy) {
                    kindFilter = (kindFilter == .expense) ? nil : .expense
                }
            } label: {
                FlowCardView(
                    isIncome: false,
                    label: "Money Out",
                    countText: LedgerCalculator.countLabel(summary.moneyOutCount),
                    amountText: PKRFormatter.signed(summary.moneyOut, isIncome: false),
                    isSelectedFilter: kindFilter == .expense
                )
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.985))
        }
        .padding(.top, 18)
        .padding(.horizontal, 16)
    }

    // MARK: - Transactions List

    private var transactionsListCard: some View {
        VStack(spacing: 0) {
            if displayedTransactions.isEmpty {
                VStack(spacing: 8) {
                    Text("No transactions in this period")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(LumaColor.ink)
                    if kindFilter != nil {
                        Button("Show All Types") {
                            withAnimation(LumaMotion.snappy) { kindFilter = nil }
                        }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(LumaColor.ink2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(LumaColor.surface)
            } else {
                ForEach(Array(displayedTransactions.enumerated()), id: \.element.id) { index, tx in
                    NavigationLink(value: tx) {
                        TransactionRowView(
                            transaction: tx,
                            showDivider: index < displayedTransactions.count - 1
                        )
                    }
                    .buttonStyle(LumaRowButtonStyle())
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        .padding(.top, 26)
        .padding(.horizontal, 16)
    }
}

/// Compact month/year chooser triggered by `Choose Month…` in the Period Menu.
private struct MonthPickerSheet: View {
    @Binding var selectedPeriod: TransactionPeriod
    @Environment(\.dismiss) private var dismiss

    @State private var chosenMonth: Int
    @State private var chosenYear: Int

    private let months = Calendar.current.monthSymbols
    private let years: [Int]

    init(selectedPeriod: Binding<TransactionPeriod>) {
        self._selectedPeriod = selectedPeriod
        let now = Calendar.current.dateComponents([.year, .month], from: .now)
        let currentYear = now.year ?? 2026
        let currentMonth = now.month ?? 1
        self.years = Array((currentYear - 5)...(currentYear + 1))

        if case let .customMonth(y, m) = selectedPeriod.wrappedValue {
            self._chosenYear = State(initialValue: y)
            self._chosenMonth = State(initialValue: m)
        } else {
            self._chosenYear = State(initialValue: currentYear)
            self._chosenMonth = State(initialValue: currentMonth)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeaderView(title: "Choose Month", onClose: { dismiss() }) {
                LumaGlassIconButton(
                    systemImage: "checkmark",
                    tone: .ink,
                    size: .sm,
                    accessibilityLabel: "Apply Month"
                ) {
                    selectedPeriod = .customMonth(year: chosenYear, month: chosenMonth)
                    dismiss()
                }
            }

            HStack(spacing: 0) {
                Picker("Month", selection: $chosenMonth) {
                    ForEach(1...12, id: \.self) { m in
                        Text(months[m - 1]).tag(m)
                    }
                }
                .pickerStyle(.wheel)

                Picker("Year", selection: $chosenYear) {
                    ForEach(years, id: \.self) { y in
                        Text(String(y)).tag(y)
                    }
                }
                .pickerStyle(.wheel)
                .frame(width: 110)
            }
            .padding(.horizontal, 16)

            Spacer()
        }
        .background(LumaColor.ground.ignoresSafeArea())
    }
}
