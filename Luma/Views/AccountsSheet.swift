import SwiftData
import SwiftUI

/// Accounts overview sheet matching `08 Accounts — Light / Dark`, with trailing
/// Settings gear button for API Keys & Preferences.
struct AccountsSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)])
    private var accounts: [Account]

    let onOpenSettings: () -> Void

    @State private var editingAccount: Account?
    @State private var showNewAccountSheet = false

    private var totalBalance: Int {
        LedgerCalculator.totalBalance(accountBalances: accounts.map(\.balance))
    }

    private var defaultAccountName: String {
        accounts.first(where: \.isDefault)?.name ?? accounts.first?.name ?? "Cash"
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeaderView(title: "Accounts", onClose: { dismiss() }) {
                LumaGlassIconButton(
                    systemImage: "gearshape",
                    tone: .glass,
                    size: .sm,
                    accessibilityLabel: "API Keys and Settings",
                    action: onOpenSettings
                )
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    summaryHeader
                    accountsListCard
                    addAccountButton
                    helperFooter
                }
                .padding(.bottom, 32)
            }
        }
        .background(LumaColor.ground.ignoresSafeArea())
        .sheet(isPresented: $showNewAccountSheet) {
            AccountFormSheet(editingAccount: nil)
                .presentationCornerRadius(38)
                .presentationDragIndicator(.hidden)
        }
        .sheet(item: $editingAccount) { account in
            AccountFormSheet(editingAccount: account)
                .presentationCornerRadius(38)
                .presentationDragIndicator(.hidden)
        }
    }

    private var summaryHeader: some View {
        VStack(spacing: 4) {
            Text("Across \(accounts.count) \(accounts.count == 1 ? "account" : "accounts")")
                .font(.system(size: 15))
                .tracking(-0.2)
                .foregroundStyle(LumaColor.ink2)

            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(totalBalance < 0 ? "\u{2212}Rs" : "Rs")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.5)
                    .foregroundStyle(LumaColor.ink2)

                Text(PKRFormatter.number(totalBalance))
                    .font(.system(size: 44, weight: .bold))
                    .tracking(-1.6)
                    .monospacedDigit()
                    .foregroundStyle(LumaColor.ink)
                    .contentTransition(.numericText(value: Double(totalBalance)))
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 22)
        .padding(.horizontal, 16)
    }

    private var accountsListCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                Button {
                    editingAccount = account
                } label: {
                    AccountRowView(
                        account: account,
                        showDivider: index < accounts.count - 1
                    )
                }
                .buttonStyle(LumaRowButtonStyle())
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        .padding(.top, 28)
        .padding(.horizontal, 16)
    }

    private var addAccountButton: some View {
        Button {
            showNewAccountSheet = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(LumaColor.surface2)
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(LumaColor.ink)
                }
                .frame(width: 40, height: 40)

                Text("Add Account")
                    .font(.system(size: 16, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(LumaColor.ink)

                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 64)
            .background(LumaColor.surface, in: RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        }
        .buttonStyle(LumaPressButtonStyle(pressedScale: 0.98))
        .padding(.top, 16)
        .padding(.horizontal, 16)
    }

    private var helperFooter: some View {
        Text("\(defaultAccountName) is your default. Anything you log without naming an account goes here.")
            .font(.system(size: 13))
            .tracking(-0.1)
            .lineSpacing(3)
            .foregroundStyle(LumaColor.ink2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .padding(.horizontal, 32)
    }
}
