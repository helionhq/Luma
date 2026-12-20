import SwiftData
import SwiftUI
import UIKit
import os

@main
struct LumaApp: App {
    private static let logger = Logger(subsystem: "com.luma.finance", category: "App")
    let modelContainer: ModelContainer

    init() {
        let schema = Schema([Account.self, Transaction.self])
        let persistentConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            self.modelContainer = try ModelContainer(for: schema, configurations: [persistentConfig])
        } catch {
            Self.logger.error("Persistent SwiftData store failed to open: \(error.localizedDescription, privacy: .public). Falling back to in-memory container.")
            let fallbackConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            do {
                self.modelContainer = try ModelContainer(for: schema, configurations: [fallbackConfig])
            } catch {
                fatalError("Failed to initialize fallback Luma SwiftData container: \(error)")
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .tint(LumaColor.ink)
        }
        .modelContainer(modelContainer)
    }
}

/// Re-enables iOS's native edge swipe-back gesture on pushed views that hide the system navigation bar,
/// while refusing pops at the root and restoring the original delegate when the pushed view leaves.
private struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> EnablerController {
        EnablerController()
    }

    func updateUIViewController(_ uiViewController: EnablerController, context: Context) {}

    final class EnablerController: UIViewController, UIGestureRecognizerDelegate {
        private weak var trackedNavigationController: UINavigationController?
        private weak var originalDelegate: (any UIGestureRecognizerDelegate)?
        private var didInstallDelegate = false

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil {
                installDelegateIfNeeded()
            } else {
                restoreOriginalDelegate()
            }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            installDelegateIfNeeded()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if isMovingFromParent || parent == nil {
                restoreOriginalDelegate()
            }
        }

        deinit {
            // Best-effort safety; primary restoration happens synchronously in didMove/viewDidDisappear.
        }

        private func installDelegateIfNeeded() {
            guard !didInstallDelegate, let nav = navigationController else { return }
            trackedNavigationController = nav
            originalDelegate = nav.interactivePopGestureRecognizer?.delegate
            nav.interactivePopGestureRecognizer?.isEnabled = true
            nav.interactivePopGestureRecognizer?.delegate = self
            didInstallDelegate = true
        }

        private func restoreOriginalDelegate() {
            guard didInstallDelegate else { return }
            if let recognizer = trackedNavigationController?.interactivePopGestureRecognizer,
               recognizer.delegate === self {
                recognizer.delegate = originalDelegate
            }
            trackedNavigationController = nil
            originalDelegate = nil
            didInstallDelegate = false
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = trackedNavigationController else { return false }
            return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil
        }
    }
}

extension View {
    func lumaInteractivePopGesture() -> some View {
        background(InteractivePopGestureEnabler().allowsHitTesting(false))
    }
}
