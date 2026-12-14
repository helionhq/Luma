import SwiftUI

/// Borderless Apple Cash-style number pad matching Doop's `Keypad` component:
/// 1-9, 00, 0, backspace. Built with static rows (no LazyVGrid or conflicting gestures)
/// for zero-latency press feedback and rock-solid stability.
struct AmountKeypadView: View {
    @Binding var amountString: String
    var maxDigits: Int = 9

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                digitButton("1")
                digitButton("2")
                digitButton("3")
            }
            HStack(spacing: 4) {
                digitButton("4")
                digitButton("5")
                digitButton("6")
            }
            HStack(spacing: 4) {
                digitButton("7")
                digitButton("8")
                digitButton("9")
            }
            HStack(spacing: 4) {
                doubleZeroButton()
                digitButton("0")
                deleteButton()
            }
        }
    }

    private func digitButton(_ digit: String) -> some View {
        Button {
            LumaHaptics.keypadTap()
            if amountString == "0" {
                amountString = digit == "0" ? "0" : digit
            } else if amountString.count < maxDigits {
                amountString.append(digit)
            }
        } label: {
            Text(digit)
                .font(.system(size: 28, weight: .medium))
                .tracking(-0.5)
                .foregroundStyle(LumaColor.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .contentShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        }
        .buttonStyle(KeypadButtonStyle())
        .accessibilityLabel(digit)
    }

    private func doubleZeroButton() -> some View {
        Button {
            LumaHaptics.keypadTap()
            guard !amountString.isEmpty, amountString != "0" else { return }
            let remaining = maxDigits - amountString.count
            if remaining >= 2 {
                amountString.append("00")
            } else if remaining == 1 {
                amountString.append("0")
            }
        } label: {
            Text("00")
                .font(.system(size: 22, weight: .medium))
                .tracking(-0.5)
                .foregroundStyle(LumaColor.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .contentShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        }
        .buttonStyle(KeypadButtonStyle())
        .accessibilityLabel("Double zero")
    }

    private func deleteButton() -> some View {
        Button {
            LumaHaptics.keypadDelete()
            if !amountString.isEmpty {
                amountString.removeLast()
            }
        } label: {
            Image(systemName: "delete.left")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(LumaColor.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .contentShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        }
        .buttonStyle(KeypadButtonStyle())
        .accessibilityLabel("Delete")
    }
}

private struct KeypadButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous)
                    .fill(configuration.isPressed ? LumaColor.surface2 : Color.clear)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1.0)
            .animation(.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.12), value: configuration.isPressed)
    }
}
