import UIKit

/// Centralized, main-actor haptic engine using pre-warmed UIKit feedback generators.
/// Fires synchronously on the causal interaction frame without SwiftUI `.sensoryFeedback` layout triggers.
enum LumaHaptics {
    private static let softImpact = UIImpactFeedbackGenerator(style: .soft)
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func keypadTap() {
        softImpact.impactOccurred(intensity: 0.65)
        softImpact.prepare()
    }

    static func keypadDelete() {
        lightImpact.impactOccurred(intensity: 0.7)
        lightImpact.prepare()
    }

    static func buttonTap() {
        lightImpact.impactOccurred(intensity: 0.6)
        lightImpact.prepare()
    }

    static func selection() {
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    static func recordingStart() {
        mediumImpact.impactOccurred(intensity: 0.85)
        mediumImpact.prepare()
    }

    static func recordingStop() {
        lightImpact.impactOccurred(intensity: 0.8)
        lightImpact.prepare()
    }

    static func success() {
        notificationGenerator.notificationOccurred(.success)
        notificationGenerator.prepare()
    }

    static func warning() {
        notificationGenerator.notificationOccurred(.warning)
        notificationGenerator.prepare()
    }

    static func error() {
        notificationGenerator.notificationOccurred(.error)
        notificationGenerator.prepare()
    }
}
