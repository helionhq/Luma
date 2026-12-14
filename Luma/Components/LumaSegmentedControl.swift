import SwiftUI

/// Three-option pill segmented control matching Doop's `Segmented` component,
/// with interruptible critically-damped spring thumb slide and selection haptics.
struct LumaSegmentedControl<Option: Identifiable & Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    @Namespace private var thumbNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    guard selection != option else { return }
                    withAnimation(reduceMotion ? LumaMotion.reduced : LumaMotion.segment) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.1)
                        .foregroundStyle(isSelected ? LumaColor.ink : LumaColor.ink2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(LumaColor.surface)
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(LumaColor.hairline, lineWidth: 0.5)
                                    )
                                    .shadow(color: LumaColor.floatShadow, radius: 5, y: 2)
                                    .matchedGeometryEffect(id: "luma.segment.thumb", in: thumbNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .frame(height: 40)
        .background(LumaColor.surface2, in: Capsule())
        .sensoryFeedback(.selection, trigger: selection)
    }
}
