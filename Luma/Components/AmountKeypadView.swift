import SwiftUI

/// Borderless Apple Cash-style number pad matching Doop's `Keypad` component:
/// 1-9, 00, 0, backspace. Press scales to 0.94 with light impact haptic feedback.
struct AmountKeypadView: View {
    @Binding var amountString: String
    var maxDigits: Int = 9

    @State private var tapTrigger: Int = 0

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    private enum Key: Hashable {
        case digit(String)
        case doubleZero
        case delete
    }

    private let keys: [Key] = [
        .digit("1"), .digit("2"), .digit("3"),
        .digit("4"), .digit("5"), .digit("6"),
        .digit("7"), .digit("8"), .digit("9"),
        .doubleZero, .digit("0"), .delete
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(keys, id: \.self) { key in
                keyButton(for: key)
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.55), trigger: tapTrigger)
    }

    @ViewBuilder
    private func keyButton(for key: Key) -> some View {
        Button {
            handleTap(key)
        } label: {
            Group {
                switch key {
                case .digit(let d):
                    Text(d)
                        .font(.system(size: 28, weight: .medium))
                        .tracking(-0.5)
                case .doubleZero:
                    Text("00")
                        .font(.system(size: 22, weight: .medium))
                        .tracking(-0.5)
                case .delete:
                    Image(systemName: "delete.left")
                        .font(.system(size: 22, weight: .medium))
                }
            }
            .foregroundStyle(LumaColor.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .contentShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        }
        .buttonStyle(KeypadButtonStyle())
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                if case .delete = key {
                    amountString = ""
                    tapTrigger += 1
                }
            }
        )
        .accessibilityLabel(accessibilityLabel(for: key))
    }

    private func handleTap(_ key: Key) {
        tapTrigger += 1
        switch key {
        case .digit(let d):
            if amountString == "0" {
                amountString = d == "0" ? "0" : d
            } else if amountString.count < maxDigits {
                amountString.append(d)
            }
        case .doubleZero:
            guard !amountString.isEmpty, amountString != "0" else { return }
            let remaining = maxDigits - amountString.count
            if remaining >= 2 {
                amountString.append("00")
            } else if remaining == 1 {
                amountString.append("0")
            }
        case .delete:
            if !amountString.isEmpty {
                amountString.removeLast()
            }
        }
    }

    private func accessibilityLabel(for key: Key) -> String {
        switch key {
        case .digit(let d): d
        case .doubleZero: "Double zero"
        case .delete: "Delete"
        }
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
