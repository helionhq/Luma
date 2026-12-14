import SwiftUI

/// Single transaction row matching Doop's `TxRow` component, including the
/// mint-sky-blush arrival wash & diagonal sweep when newly logged by Luma.
struct TransactionRowView: View {
    let transaction: Transaction
    var showDivider: Bool = true
    var isNewlyLogged: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shimmerPhase: CGFloat = -1.0

    var body: some View {
        HStack(spacing: 12) {
            CachedLogoTile(
                slug: transaction.logoSlug,
                plate: transaction.logoPlate,
                size: 40
            ) {
                TransactionDirectionTile(kind: transaction.kind, size: 40)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(transaction.title)
                    .font(.system(size: 16, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(LumaColor.ink)
                    .lineLimit(1)

                Text(transaction.metadataLine)
                    .font(.system(size: 13))
                    .tracking(-0.1)
                    .foregroundStyle(LumaColor.ink2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(transaction.formattedSignedAmount)
                .font(.system(size: 16, weight: transaction.kind == .income ? .semibold : .medium))
                .tracking(-0.3)
                .monospacedDigit()
                .foregroundStyle(transaction.kind == .income ? LumaColor.income : LumaColor.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(minHeight: 64)
        .background(rowBackground)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(LumaColor.line)
                    .frame(height: 0.5)
                    .padding(.leading, 68)
            }
        }
        .clipped()
        .lumaArrival(isNewlyLogged: isNewlyLogged)
        .onAppear {
            guard isNewlyLogged, !reduceMotion else { return }
            shimmerPhase = -1.0
            withAnimation(.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 2.2).repeatCount(2, autoreverses: false)) {
                shimmerPhase = 1.4
            }
        }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isNewlyLogged {
            ZStack {
                LumaColor.surface
                LinearGradient(
                    colors: [
                        LumaColor.glowMint.opacity(0.13),
                        LumaColor.glowSky.opacity(0.13),
                        LumaColor.glowBlush.opacity(0.13)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if !reduceMotion {
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [
                                .clear,
                                LumaColor.surface.opacity(0.75),
                                .clear
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 0.45)
                        .offset(x: shimmerPhase * geo.size.width)
                    }
                    .allowsHitTesting(false)
                }
            }
        } else {
            LumaColor.surface
        }
    }
}

/// Account row matching Doop's `AccountRow` component.
struct AccountRowView: View {
    let account: Account
    var showDivider: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            CachedLogoTile(
                slug: account.logoSlug,
                plate: account.logoPlate,
                size: 40
            ) {
                AccountKindTile(kind: account.kind, size: 40)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(account.name)
                        .font(.system(size: 16, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(LumaColor.ink)
                        .lineLimit(1)

                    if account.isDefault {
                        Text("Default")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LumaColor.ink2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(LumaColor.surface2, in: Capsule())
                    }
                }

                Text(account.kind.label)
                    .font(.system(size: 13))
                    .tracking(-0.1)
                    .foregroundStyle(LumaColor.ink2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(PKRFormatter.plain(account.balance))
                .font(.system(size: 16, weight: .medium))
                .tracking(-0.3)
                .monospacedDigit()
                .foregroundStyle(LumaColor.ink)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LumaColor.ink3)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .frame(minHeight: 64)
        .background(LumaColor.surface)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(LumaColor.line)
                    .frame(height: 0.5)
                    .padding(.leading, 68)
            }
        }
    }
}

/// Money In / Money Out summary card matching Doop's `FlowCard`.
struct FlowCardView: View {
    let isIncome: Bool
    let label: String
    let countText: String
    let amountText: String
    var isSelectedFilter: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            TransactionDirectionTile(kind: isIncome ? .income : .expense, size: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 16, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(LumaColor.ink)

                Text(countText)
                    .font(.system(size: 13))
                    .tracking(-0.1)
                    .foregroundStyle(LumaColor.ink2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(amountText)
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.6)
                .monospacedDigit()
                .foregroundStyle(isIncome ? LumaColor.income : LumaColor.ink)
                .contentTransition(.numericText())
        }
        .padding(.vertical, 14)
        .padding(.leading, 14)
        .padding(.trailing, 18)
        .background(LumaColor.surface, in: RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous)
                .strokeBorder(isSelectedFilter ? (isIncome ? LumaColor.income : LumaColor.ink) : .clear, lineWidth: 1.5)
        )
    }
}

/// Settings / detail row inside an inset grouped card matching Doop's `ListRow`.
struct LumaListRow<Trailing: View>: View {
    let label: String
    var showChevron: Bool = true
    var showDivider: Bool = true
    @ViewBuilder let trailing: () -> Trailing

    init(
        label: String,
        value: String,
        valueColor: Color = LumaColor.ink2,
        showChevron: Bool = true,
        showDivider: Bool = true
    ) where Trailing == Text {
        self.label = label
        self.showChevron = showChevron
        self.showDivider = showDivider
        self.trailing = {
            Text(value)
                .font(.system(size: 16))
                .tracking(-0.3)
                .foregroundStyle(valueColor)
                .lineLimit(1)
        }
    }

    init(
        label: String,
        showChevron: Bool = false,
        showDivider: Bool = true,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.label = label
        self.showChevron = showChevron
        self.showDivider = showDivider
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 16))
                .tracking(-0.3)
                .foregroundStyle(LumaColor.ink)

            Spacer(minLength: 12)

            trailing()

            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LumaColor.ink3)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .frame(minHeight: 52)
        .background(LumaColor.surface)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(LumaColor.line)
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
    }
}
