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

    /// Newly AI-logged transaction arrival (520ms strong ease-out, gentle scale + blur dissolve).
    static let arrival = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.52)

    /// Momentum-driven subtle bounce for sheets/cards only when user flicks or commits.
    static let fluid = Animation.spring(duration: 0.42, bounce: 0.14)

    /// Crossfade fallback when Reduce Motion is enabled.
    static let reduced = Animation.easeOut(duration: 0.20)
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

/// Arrival modifier for a transaction just logged by Luma AI.
/// Matches Doop's `.arrive`: rises from `-10pt`, `scale(0.98)`, `blur(4)` -> crisp settled state.
struct LumaArrivalModifier: ViewModifier {
    let isNewlyLogged: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    func body(content: Content) -> some View {
        content
            .opacity(isNewlyLogged && !hasAppeared ? 0 : 1)
            .offset(y: isNewlyLogged && !hasAppeared && !reduceMotion ? -10 : 0)
            .scaleEffect(isNewlyLogged && !hasAppeared && !reduceMotion ? 0.98 : 1.0)
            .blur(radius: isNewlyLogged && !hasAppeared && !reduceMotion ? 4 : 0)
            .onAppear {
                guard isNewlyLogged else { return }
                withAnimation(reduceMotion ? LumaMotion.reduced : LumaMotion.arrival) {
                    hasAppeared = true
                }
            }
    }
}

extension View {
    func lumaArrival(isNewlyLogged: Bool) -> some View {
        modifier(LumaArrivalModifier(isNewlyLogged: isNewlyLogged))
    }
}
