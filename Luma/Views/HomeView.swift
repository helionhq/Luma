import SwiftData
import SwiftUI

struct HomeView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)])
    private var accounts: [Account]

    @Query(sort: [SortDescriptor(\Transaction.date, order: .reverse), SortDescriptor(\Transaction.createdAt, order: .reverse)])
    private var transactions: [Transaction]

    @State private var orchestrator = LumaAIOrchestrator()
    @State private var showAccountsSheet = false
    @State private var showAddTransactionSheet = false
    @State private var showSettingsSheet = false

    private var totalBalance: Int {
        LedgerCalculator.totalBalance(accountBalances: accounts.map(\.balance))
    }

    private var monthlyFlow: FlowSummary {
        let items = transactions.map {
            TransactionMetricsItem(amount: $0.amount, kind: $0.kind, date: $0.date)
        }
        return LedgerCalculator.flowSummary(for: items, in: .thisMonth)
    }

    private var recentTransactions: [Transaction] {
        Array(transactions.prefix(15))
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                LumaColor.ground.ignoresSafeArea()

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        balanceHeader
                        transactionsSection
                    }
                    // Extra bottom scroll clearance for the floating Liquid Glass composer
                    .padding(.bottom, 108)
                }
                .scrollDismissesKeyboard(.interactively)

                bottomComposerOverlay
            }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: Transaction.self) { tx in
                TransactionDetailView(transaction: tx)
            }
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .allTransactions:
                    AllTransactionsView()
                }
            }
        }
        .sheet(isPresented: $showAccountsSheet) {
            AccountsSheet(onOpenSettings: {
                showAccountsSheet = false
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    showSettingsSheet = true
                }
            })
            .presentationCornerRadius(38)
            .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: $showAddTransactionSheet) {
            AddTransactionSheet()
                .presentationCornerRadius(38)
                .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsSheet(onBeforeLedgerReset: {
                orchestrator.invalidateForDataReset()
            })
            .presentationCornerRadius(38)
            .presentationDragIndicator(.hidden)
        }
        .onChange(of: orchestrator.needsAPIKeySetup) { _, needsSetup in
            if needsSetup {
                orchestrator.needsAPIKeySetup = false
                showSettingsSheet = true
            }
        }
        .onChange(of: orchestrator.newlyLoggedTransactionIDs) { _, ids in
            if !ids.isEmpty {
                LumaHaptics.success()
            }
        }
        .onChange(of: orchestrator.errorBanner) { _, banner in
            if banner != nil {
                LumaHaptics.error()
            }
        }
        .onAppear {
            LedgerOperations.ensureDefaultAccountExists(in: modelContext)
        }
    }

    // MARK: - Balance Header

    private var balanceHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text("Luma")
                    .font(.system(size: 34, weight: .bold))
                    .tracking(-0.9)
                    .foregroundStyle(LumaColor.ink)

                Spacer()

                LumaToolbarGroup(
                    onAccountsTap: { showAccountsSheet = true },
                    onAddTap: { showAddTransactionSheet = true }
                )
            }
            .padding(.top, 6)
            .padding(.leading, 20)
            .padding(.trailing, 16)

            VStack(alignment: .leading, spacing: 0) {
                Text("Total Balance")
                    .font(.system(size: 15, weight: .medium))
                    .tracking(-0.2)
                    .foregroundStyle(LumaColor.ink2)

                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(totalBalance < 0 ? "\u{2212}Rs" : "Rs")
                        .font(.system(size: 28, weight: .semibold))
                        .tracking(-0.6)
                        .foregroundStyle(LumaColor.ink2)

                    Text(PKRFormatter.number(totalBalance))
                        .font(.system(size: 44, weight: .bold))
                        .tracking(-1.8)
                        .monospacedDigit()
                        .foregroundStyle(LumaColor.ink)
                        .contentTransition(.numericText(value: Double(totalBalance)))
                        .animation(LumaMotion.snappy, value: totalBalance)
                        .minimumScaleFactor(0.65)
                        .lineLimit(1)
                }
                .padding(.top, 8)

                HStack(spacing: 5) {
                    Text(PKRFormatter.delta(monthlyFlow.netChange))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(monthlyFlow.netChange >= 0 ? LumaColor.income : LumaColor.spend)
                        .contentTransition(.numericText(value: Double(monthlyFlow.netChange)))
                        .animation(LumaMotion.snappy, value: monthlyFlow.netChange)

                    Text("this month")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(LumaColor.ink2)
                }
                .padding(.top, 10)
            }
            .padding(.top, 30)
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Transactions Card

    private var transactionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Transactions")
                    .font(.system(size: 20, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(LumaColor.ink)

                Spacer()

                NavigationLink(value: HomeRoute.allTransactions) {
                    Text("See All")
                        .font(.system(size: 15))
                        .tracking(-0.2)
                        .foregroundStyle(LumaColor.ink2)
                }
                .buttonStyle(LumaPressButtonStyle(pressedScale: 0.96))
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 10)

            if recentTransactions.isEmpty {
                emptyTransactionsCard
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(recentTransactions.enumerated()), id: \.element.id) { index, tx in
                        NavigationLink(value: tx) {
                            TransactionRowView(
                                transaction: tx,
                                showDivider: index < recentTransactions.count - 1,
                                isNewlyLogged: orchestrator.newlyLoggedTransactionIDs.contains(tx.id),
                                arrivalIndex: orchestrator.newlyLoggedRank(for: tx.id)
                            )
                        }
                        .buttonStyle(LumaRowButtonStyle())
                    }
                }
                .animation(LumaMotion.snappy, value: recentTransactions.map(\.id))
                .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
            }
        }
        .padding(.top, 36)
        .padding(.horizontal, 16)
    }

    private var emptyTransactionsCard: some View {
        VStack(spacing: 4) {
            Text("No transactions yet")
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(LumaColor.ink)
            Text("Log one below or tap + to add manually.")
                .font(.system(size: 13))
                .tracking(-0.1)
                .foregroundStyle(LumaColor.ink2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
        .background(LumaColor.surface, in: RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
    }

    // MARK: - Bottom Composer & Fade Scrim

    private var bottomComposerOverlay: some View {
        VStack(spacing: 8) {
            if let error = orchestrator.errorBanner {
                errorToast(message: error)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let toast = orchestrator.statusToast {
                statusConfirmationToast(message: toast)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            ComposerBarView(
                orchestrator: orchestrator,
                onSubmitText: {
                    orchestrator.submitText(accounts: accounts, in: modelContext)
                },
                onStartVoice: {
                    orchestrator.startVoiceRecording()
                },
                onStopAndTranscribe: {
                    orchestrator.stopVoiceRecordingAndTranscribe()
                },
                onStopAndSend: {
                    orchestrator.stopVoiceRecordingAndSend(in: modelContext)
                },
                onReceiptPicked: { data in
                    orchestrator.submitReceiptImageData(data, accounts: accounts, in: modelContext)
                }
            )
        }
        .padding(.top, 24)
        .background(alignment: .bottom) {
            LinearGradient(
                stops: [
                    .init(color: LumaColor.ground.opacity(0), location: 0.0),
                    .init(color: LumaColor.ground, location: 0.72)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
        .animation(LumaMotion.snappy, value: orchestrator.errorBanner)
        .animation(LumaMotion.snappy, value: orchestrator.statusToast)
    }

    private func statusConfirmationToast(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LumaColor.ink2)
                .padding(.top, 2)
            Text(message)
                .font(.system(size: 14, weight: .medium))
                .lineSpacing(2)
                .foregroundStyle(LumaColor.ink)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                orchestrator.dismissStatusToast()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LumaColor.ink2)
                    .padding(4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: LumaRadius.md, style: .continuous))
        .padding(.horizontal, 18)
    }

    private func errorToast(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(LumaColor.spend)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .lineSpacing(2)
                .foregroundStyle(LumaColor.ink)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                orchestrator.dismissError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LumaColor.ink2)
                    .padding(4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: LumaRadius.md, style: .continuous))
        .padding(.horizontal, 18)
    }
}

private nonisolated enum HomeRoute: Hashable {
    case allTransactions
}
