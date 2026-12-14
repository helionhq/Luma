import SwiftData
import SwiftUI
import UIKit

@main
struct LumaApp: App {
    let modelContainer: ModelContainer

    init() {
        do {
            let schema = Schema([Account.self, Transaction.self])
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
            self.modelContainer = try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Failed to initialize Luma SwiftData container: \(error)")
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

/// Re-enables iOS's native edge swipe-back gesture on pushed views that hide the system navigation bar
/// to present Luma's custom Liquid Glass back button.
private struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> EnablerController {
        EnablerController()
    }

    func updateUIViewController(_ uiViewController: EnablerController, context: Context) {}

    final class EnablerController: UIViewController {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
            navigationController?.interactivePopGestureRecognizer?.delegate = nil
        }
    }
}

extension View {
    func lumaInteractivePopGesture() -> some View {
        background(InteractivePopGestureEnabler().allowsHitTesting(false))
    }
}
