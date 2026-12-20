import SwiftData
import SwiftUI
import UIKit
import os

@main
struct LumaApp: App {
    var body: some Scene {
        WindowGroup {
            LumaRootView()
                .tint(LumaColor.ink)
        }
    }
}

/// Owns persistent SwiftData container initialization with a retryable recovery screen
/// so Luma never silently drops into a temporary in-memory store if local storage fails to open.
private struct LumaRootView: View {
    private static let logger = Logger(subsystem: "com.luma.finance", category: "App")

    @State private var modelContainer: ModelContainer?
    @State private var storageErrorMessage: String?

    init() {
        let result = Self.openPersistentContainer()
        switch result {
        case .success(let container):
            self._modelContainer = State(initialValue: container)
            self._storageErrorMessage = State(initialValue: nil)
        case .failure(let error):
            self._modelContainer = State(initialValue: nil)
            self._storageErrorMessage = State(initialValue: error.localizedDescription)
        }
    }

    var body: some View {
        if let modelContainer {
            HomeView()
                .modelContainer(modelContainer)
        } else {
            StorageRecoveryView(
                errorMessage: storageErrorMessage ?? "Local storage could not be opened.",
                onRetry: retryOpenStore
            )
        }
    }

    private func retryOpenStore() {
        switch Self.openPersistentContainer() {
        case .success(let container):
            storageErrorMessage = nil
            modelContainer = container
        case .failure(let error):
            storageErrorMessage = error.localizedDescription
        }
    }

    private static func openPersistentContainer() -> Result<ModelContainer, Error> {
        let schema = Schema([Account.self, Transaction.self])
        let persistentConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            let container = try ModelContainer(for: schema, configurations: [persistentConfig])
            return .success(container)
        } catch {
            logger.error("Persistent SwiftData store failed to open: \(error.localizedDescription, privacy: .public)")
            return .failure(error)
        }
    }
}

private struct StorageRecoveryView: View {
    let errorMessage: String
    let onRetry: () -> Void

    var body: some View {
        ZStack {
            LumaColor.ground.ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 42, weight: .medium))
                    .foregroundStyle(LumaColor.ink2)

                Text("Couldn't Open Local Ledger")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(LumaColor.ink)
                    .multilineTextAlignment(.center)

                Text("Your existing accounts and transactions were not deleted. Luma paused writes to protect your data while storage is unavailable.")
                    .font(.system(size: 15))
                    .lineSpacing(3)
                    .foregroundStyle(LumaColor.ink2)
                    .multilineTextAlignment(.center)

                Text(errorMessage)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(LumaColor.ink2)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LumaColor.surface, in: RoundedRectangle(cornerRadius: LumaRadius.md, style: .continuous))

                LumaCapsuleButton(title: "Try Again", tone: .primary, fullWidth: true) {
                    onRetry()
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 24)
        }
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
