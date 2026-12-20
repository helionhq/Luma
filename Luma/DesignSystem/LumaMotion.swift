import SwiftUI

/// Fluid motion presets grounded in Apple's critically-damped spring guidelines
/// and Emil Kowalski's crisp UI motion discipline.
enum LumaMotion {
    /// Critically damped default UI spring (no overshoot).
    static let snappy = Animation.spring(duration: 0.34, bounce: 0.0)

    /// Segmented control thumb slide — matches Doop's 300ms ease-out feel with spring interruptibility.
    static let segment = Animation.spring(duration: 0.30, bounce: 0.0)

    /// Tactile button press response (160ms strong ease-out).
    static let press = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.16)

    /// Quick highlight settle for list row taps.
    static let rowHighlight = Animation.easeOut(duration: 0.12)

    /// Newly AI-logged transaction arrival (440ms strong ease-out, gentle scale + blur dissolve).
    static let arrival = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.44)

    /// Momentum-driven subtle bounce for sheets/cards only when user flicks or commits.
    static let fluid = Animation.spring(duration: 0.42, bounce: 0.14)

    /// Crossfade fallback when Reduce Motion is enabled.
    static let reduced = Animation.easeOut(duration: 0.20)

    /// Non-uniform shrinking stagger delays (in seconds) for multi-entry arrivals.
    /// Reads as one fluid wave (total spread <= 165ms) rather than a mechanical queue.
    nonisolated static func arrivalStaggerDelay(for index: Int) -> TimeInterval {
        let clamped = max(0, index)
        let steps: [TimeInterval] = [0.0, 0.055, 0.100, 0.135, 0.165]
        return clamped < steps.count ? steps[clamped] : (steps.last ?? 0.165)
    }
}

/// Tactile press-scale button style (`scale(0.97)` on pointer-down for instant feedback).
struct LumaPressButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed && reduceMotion ? 0.72 : 1.0)
            .animation(LumaMotion.press, value: configuration.isPressed)
    }
}

/// Interactive row highlight style matching iOS inset grouped cards (`surface` -> `surface2` on press).
struct LumaRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? LumaColor.surface2 : Color.clear)
            .animation(LumaMotion.rowHighlight, value: configuration.isPressed)
    }
}

/// Bulletproof arrival modifier for one or many transactions just logged by Luma AI.
/// - Freshly mounted newly-logged rows start gently concealed and reveal in a non-uniform wave.
/// - Already-mounted rows that later highlight (e.g. edited by AI) stay fully visible without flashing.
/// - Never gets stuck invisible even if `isNewlyLogged` toggles asynchronously.
struct LumaArrivalModifier: ViewModifier {
    let isNewlyLogged: Bool
    let arrivalIndex: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRevealed: Bool

    init(isNewlyLogged: Bool, arrivalIndex: Int = 0) {
        self.isNewlyLogged = isNewlyLogged
        self.arrivalIndex = arrivalIndex
        // Only start concealed if this row is mounting fresh as a newly logged item
        self._isRevealed = State(initialValue: !isNewlyLogged)
    }

    private var showConcealed: Bool {
        isNewlyLogged && !isRevealed
    }

    func body(content: Content) -> some View {
        content
            .opacity(showConcealed ? 0 : 1)
            .offset(y: showConcealed && !reduceMotion ? -8 : 0)
            .scaleEffect(showConcealed && !reduceMotion ? 0.975 : 1.0, anchor: .top)
            .blur(radius: showConcealed && !reduceMotion ? 2.5 : 0)
            .task(id: isNewlyLogged) {
                guard isNewlyLogged else {
                    isRevealed = true
                    return
                }
                guard !isRevealed else { return }

                let delay = reduceMotion ? 0 : LumaMotion.arrivalStaggerDelay(for: arrivalIndex)
                if delay > 0 {
                    try? await Task.sleep(for: .milliseconds(Int((delay * 1000).rounded())))
                }
                guard !Task.isCancelled else {
                    isRevealed = true
                    return
                }
                withAnimation(reduceMotion ? LumaMotion.reduced : LumaMotion.arrival) {
                    isRevealed = true
                }
            }
    }
}

extension View {
    func lumaArrival(isNewlyLogged: Bool, arrivalIndex: Int = 0) -> some View {
        modifier(LumaArrivalModifier(isNewlyLogged: isNewlyLogged, arrivalIndex: arrivalIndex))
    }
}
