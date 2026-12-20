import SwiftUI

/// Single transaction row matching Doop's `TxRow` component, including the
/// luminous multi-entry prismatic arrival wash, leading accent edge, and diagonal light wave
/// when newly logged by Luma.
struct TransactionRowView: View {
    let transaction: Transaction
    var showDivider: Bool = true
    var isNewlyLogged: Bool = false
    var arrivalIndex: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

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
        .background {
            ZStack {
                LumaColor.surface
                if isNewlyLogged {
                    NewEntryAuraBackground(
                        arrivalIndex: arrivalIndex,
                        reduceMotion: reduceMotion,
                        isDarkMode: colorScheme == .dark
                    )
                    .transition(.opacity)
                }
            }
        }
        .overlay(alignment: .leading) {
            if isNewlyLogged {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [LumaColor.glowMint, LumaColor.glowSky, LumaColor.glowBlush],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 3)
                    .padding(.vertical, 11)
                    .padding(.leading, 4)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(LumaColor.line)
                    .frame(height: 0.5)
                    .padding(.leading, 68)
            }
        }
        .clipped()
        .animation(.easeOut(duration: 0.55), value: isNewlyLogged)
        .lumaArrival(isNewlyLogged: isNewlyLogged, arrivalIndex: arrivalIndex)
    }
}

/// Cohesive prismatic glow wash and diagonal shimmer sweep that cascades across
/// all simultaneously newly-logged transactions as one synchronized light wave.
private struct NewEntryAuraBackground: View {
    let arrivalIndex: Int
    let reduceMotion: Bool
    let isDarkMode: Bool

    var body: some View {
        let washOpacity: Double = isDarkMode ? 0.17 : 0.14
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: LumaColor.glowMint.opacity(washOpacity), location: 0.0),
                    .init(color: LumaColor.glowSky.opacity(washOpacity * 0.95), location: 0.38),
                    .init(color: LumaColor.glowBlush.opacity(washOpacity * 0.90), location: 0.74),
                    .init(color: LumaColor.glowSun.opacity(washOpacity * 0.70), location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if !reduceMotion {
                TimelineView(.animation) { context in
                    let period: Double = 1.9
                    let phaseOffset = Double(min(arrivalIndex, 6)) * 0.14
                    let raw = (context.date.timeIntervalSinceReferenceDate - phaseOffset)
                        .truncatingRemainder(dividingBy: period)
                    let normalized = (raw < 0 ? raw + period : raw) / period
                    // Ease-out sweep across the row with a gentle pause between passes
                    let sweepFraction = min(1.0, normalized / 0.78)
                    let eased = 1.0 - pow(1.0 - sweepFraction, 2.4)
                    let offsetRatio = -0.65 + eased * 2.3

                    GeometryReader { geo in
                        let beamWidth = max(48, geo.size.width * 0.42)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: Color.white.opacity(isDarkMode ? 0.12 : 0.58), location: 0.5),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: beamWidth, height: geo.size.height * 1.8)
                        .rotationEffect(.degrees(14))
                        .position(
                            x: offsetRatio * geo.size.width,
                            y: geo.size.height * 0.5
                        )
                    }
                }
            }
        }
        .allowsHitTesting(false)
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
                .lineLimit(1)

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
