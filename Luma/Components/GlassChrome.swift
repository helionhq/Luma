import SwiftUI

/// Floating circular Liquid Glass icon button (nav bars, sheet close, primary ink confirm).
struct LumaGlassIconButton: View {
    nonisolated enum Tone {
        case glass
        case ink
    }

    nonisolated enum Size {
        case md
        case sm

        var dimension: CGFloat {
            switch self {
            case .md: 44
            case .sm: 38
            }
        }

        var iconSize: CGFloat {
            switch self {
            case .md: 18
            case .sm: 16
            }
        }
    }

    let systemImage: String
    var tone: Tone = .glass
    var size: Size = .md
    var accessibilityLabel: String
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            LumaHaptics.buttonTap()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: size.iconSize, weight: tone == .ink ? .bold : .semibold))
                .foregroundStyle(tone == .ink ? LumaColor.surface : LumaColor.ink)
                .frame(width: size.dimension, height: size.dimension)
                .contentShape(Circle())
                .modifier(GlassCircleSurface(tone: tone))
                .opacity(isDisabled ? 0.35 : 1.0)
        }
        .buttonStyle(LumaPressButtonStyle(pressedScale: 0.92))
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct GlassCircleSurface: ViewModifier {
    let tone: LumaGlassIconButton.Tone

    func body(content: Content) -> some View {
        switch tone {
        case .glass:
            content
                .glassEffect(.regular.interactive(), in: Circle())
        case .ink:
            content
                .background(LumaColor.ink, in: Circle())
                .shadow(color: LumaColor.floatShadow, radius: 8, y: 4)
        }
    }
}

/// iOS 26 grouped Liquid Glass toolbar capsule (Accounts + Add on Home).
struct LumaToolbarGroup: View {
    let onAccountsTap: () -> Void
    let onAddTap: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    LumaHaptics.buttonTap()
                    onAccountsTap()
                } label: {
                    Image(systemName: "wallet.bifold")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(LumaColor.ink)
                        .frame(width: 46, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
                .accessibilityLabel("Accounts")

                Button {
                    LumaHaptics.buttonTap()
                    onAddTap()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(LumaColor.ink)
                        .frame(width: 46, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
                .accessibilityLabel("Add Transaction")
            }
            .padding(.horizontal, 4)
            .glassEffect(.regular.interactive(), in: Capsule())
        }
    }
}

/// Liquid Glass capsule pill with text and down-chevron (Period Menu trigger).
struct LumaGlassPillLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(LumaColor.ink)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LumaColor.ink2)
        }
        .padding(.leading, 16)
        .padding(.trailing, 13)
        .frame(height: 44)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// Full-width or auto capsule button matching Doop's `Button` component.
struct LumaCapsuleButton: View {
    nonisolated enum Tone {
        case primary
        case secondary
        case danger
        case glass
    }

    let title: String
    var tone: Tone = .primary
    var fullWidth: Bool = true
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            if tone == .danger {
                LumaHaptics.warning()
            } else {
                LumaHaptics.buttonTap()
            }
            action()
        } label: {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(foreground)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .frame(height: 52)
                .padding(.horizontal, fullWidth ? 16 : 26)
                .modifier(CapsuleButtonBackground(tone: tone))
                .opacity(isDisabled ? 0.45 : 1.0)
        }
        .buttonStyle(LumaPressButtonStyle(pressedScale: 0.97))
        .disabled(isDisabled)
    }

    private var foreground: Color {
        switch tone {
        case .primary: LumaColor.surface
        case .secondary, .glass: LumaColor.ink
        case .danger: LumaColor.spend
        }
    }
}

private struct CapsuleButtonBackground: ViewModifier {
    let tone: LumaCapsuleButton.Tone

    func body(content: Content) -> some View {
        switch tone {
        case .primary:
            content.background(LumaColor.ink, in: Capsule())
        case .secondary:
            content.background(LumaColor.surface2, in: Capsule())
        case .danger:
            content.background(LumaColor.spendSoft, in: Capsule())
        case .glass:
            content.glassEffect(.regular.interactive(), in: Capsule())
        }
    }
}

/// Top header of an iOS 26 sheet: grabber, glass close button on left, centered title, optional right action.
struct SheetHeaderView<TrailingAction: View>: View {
    let title: String
    let onClose: () -> Void
    @ViewBuilder let trailingAction: () -> TrailingAction

    init(
        title: String,
        onClose: @escaping () -> Void,
        @ViewBuilder trailingAction: @escaping () -> TrailingAction = { EmptyView() }
    ) {
        self.title = title
        self.onClose = onClose
        self.trailingAction = trailingAction
    }

    var body: some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(LumaColor.ink.opacity(0.14))
                .frame(width: 36, height: 5)
                .padding(.top, 8)

            HStack {
                LumaGlassIconButton(
                    systemImage: "xmark",
                    tone: .glass,
                    size: .sm,
                    accessibilityLabel: "Close",
                    action: onClose
                )

                Spacer(minLength: 8)

                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(LumaColor.ink)

                Spacer(minLength: 8)

                HStack {
                    trailingAction()
                }
                .frame(minWidth: 38, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
    }
}
