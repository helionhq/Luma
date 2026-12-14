import PhotosUI
import SwiftUI
import UIKit

/// Bottom Liquid Glass AI Logging Composer matching Doop's `Composer` component
/// across `idle`, `typing`, `recording`, and glowing `working` states.
struct ComposerBarView: View {
    @Bindable var orchestrator: LumaAIOrchestrator
    let onSubmitText: () -> Void
    let onToggleVoice: () -> Void
    let onReceiptPicked: (Data) -> Void

    @FocusState private var isTextFieldFocused: Bool
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isTypingMode: Bool {
        isTextFieldFocused || !orchestrator.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 0) {
            leadingControl
            centerContent
            trailingControl
        }
        .padding(.horizontal, 4)
        .frame(height: 48)
        .glassEffect(.regular.interactive(), in: Capsule())
        // Glow halo and border ring live inside background/overlay of the 48pt capsule
        // so they remain strictly bound to the composer and can never expand across the screen.
        .background {
            if orchestrator.isWorking {
                WorkingGlowHalo(reduceMotion: reduceMotion)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if orchestrator.isWorking {
                WorkingGlowRing(reduceMotion: reduceMotion)
                    .allowsHitTesting(false)
            } else if orchestrator.isRecording {
                Capsule()
                    .strokeBorder(LumaColor.spend.opacity(0.65), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Capsule())
        .onTapGesture {
            if orchestrator.isWorking {
                LumaHaptics.buttonTap()
                orchestrator.cancelActiveWork()
            } else if !orchestrator.isRecording {
                LumaHaptics.buttonTap()
                isTextFieldFocused = true
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .fullScreenCover(isPresented: $showCameraPicker) {
            ReceiptCameraPicker { imageData in
                onReceiptPicked(imageData)
            }
            .ignoresSafeArea()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    onReceiptPicked(data)
                }
                selectedPhotoItem = nil
            }
        }
        .onChange(of: orchestrator.isWorking) { _, working in
            if working {
                isTextFieldFocused = false
            }
        }
        .onChange(of: isTextFieldFocused) { _, focused in
            if focused && !orchestrator.isWorking && !orchestrator.isRecording {
                orchestrator.phase = .typing
            } else if !focused && orchestrator.phase == .typing && orchestrator.inputText.isEmpty {
                orchestrator.phase = .idle
            }
        }
    }

    // MARK: - Leading Slot

    @ViewBuilder
    private var leadingControl: some View {
        if orchestrator.isWorking {
            Color.clear.frame(width: 40, height: 40)
        } else if orchestrator.isRecording {
            Button {
                orchestrator.cancelActiveWork()
                LumaHaptics.buttonTap()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(LumaColor.ink2)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel("Cancel recording")
        } else {
            Menu {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        LumaHaptics.buttonTap()
                        isTextFieldFocused = false
                        showCameraPicker = true
                    } label: {
                        Label("Camera", systemImage: "camera")
                    }
                }
                Button {
                    LumaHaptics.buttonTap()
                    isTextFieldFocused = false
                    showPhotoPicker = true
                } label: {
                    Label("Photo Library", systemImage: "photo.on.rectangle")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(LumaColor.ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Capture or pick a receipt photo")
        }
    }

    // MARK: - Center Slot

    @ViewBuilder
    private var centerContent: some View {
        switch orchestrator.phase {
        case .working(let status):
            WorkingShimmerText(status: status, reduceMotion: reduceMotion)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("\(status). Tap to cancel.")

        case .recording:
            HStack(spacing: 10) {
                LiveAudioBars(power: orchestrator.recorder.normalizedPower)
                Text(formatDuration(orchestrator.recorder.elapsedSeconds))
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(LumaColor.ink)
            }
            .frame(maxWidth: .infinity)

        case .idle, .typing:
            ZStack {
                if !isTypingMode {
                    Text("Log a transaction")
                        .font(.system(size: 17))
                        .tracking(-0.4)
                        .foregroundStyle(LumaColor.ink2)
                        .allowsHitTesting(false)
                }

                TextField(
                    "",
                    text: $orchestrator.inputText,
                    prompt: isTypingMode
                        ? Text("e.g. 1850 at KFC on cash").foregroundStyle(LumaColor.ink3)
                        : nil
                )
                .font(.system(size: 17))
                .tracking(-0.3)
                .foregroundStyle(LumaColor.ink)
                .multilineTextAlignment(isTypingMode ? .leading : .center)
                .submitLabel(.send)
                .focused($isTextFieldFocused)
                .onSubmit {
                    LumaHaptics.buttonTap()
                    onSubmitText()
                }
                .padding(.horizontal, isTypingMode ? 4 : 0)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Trailing Slot

    @ViewBuilder
    private var trailingControl: some View {
        if orchestrator.isWorking {
            Color.clear.frame(width: 40, height: 40)
        } else if orchestrator.isRecording {
            Button {
                onToggleVoice()
                LumaHaptics.recordingStop()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(LumaColor.spend, in: Circle())
                    .padding(3)
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel("Finish recording and log")
        } else if isTypingMode && !orchestrator.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button {
                LumaHaptics.buttonTap()
                isTextFieldFocused = false
                onSubmitText()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(LumaColor.surface)
                    .frame(width: 34, height: 34)
                    .background(LumaColor.ink, in: Circle())
                    .padding(3)
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
            .transition(.scale(scale: 0.92).combined(with: .opacity))
            .accessibilityLabel("Log transaction")
        } else {
            Button {
                LumaHaptics.recordingStart()
                isTextFieldFocused = false
                onToggleVoice()
            } label: {
                Image(systemName: "mic")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(LumaColor.ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel("Dictate transaction")
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Contained ProMotion-Smooth AI Glow Components

private struct WorkingGlowHalo: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let degrees = reduceMotion ? 0.0 : (t * 120.0).truncatingRemainder(dividingBy: 360.0)
            let breath = reduceMotion ? 0.50 : (0.42 + 0.24 * (0.5 + 0.5 * sin(t * 2.1)))

            Capsule()
                .fill(
                    AngularGradient(
                        colors: LumaColor.glowGradientColors,
                        center: .center,
                        angle: .degrees(degrees)
                    )
                )
                .padding(-2)
                .blur(radius: 10)
                .opacity(breath)
        }
    }
}

private struct WorkingGlowRing: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let degrees = reduceMotion ? 0.0 : (t * 120.0).truncatingRemainder(dividingBy: 360.0)

            Capsule()
                .strokeBorder(
                    AngularGradient(
                        colors: LumaColor.glowGradientColors,
                        center: .center,
                        angle: .degrees(degrees)
                    ),
                    lineWidth: 1.75
                )
        }
    }
}

private struct WorkingShimmerText: View {
    let status: String
    let reduceMotion: Bool

    var body: some View {
        let base = Text(status)
            .font(.system(size: 16, weight: .medium))
            .tracking(-0.3)
            .lineLimit(1)

        if reduceMotion {
            base.foregroundStyle(LumaColor.ink2)
        } else {
            TimelineView(.animation) { context in
                let cycle = (context.date.timeIntervalSinceReferenceDate / 1.9).truncatingRemainder(dividingBy: 1.0)
                let offsetFraction = -0.6 + cycle * 2.2

                base
                    .foregroundStyle(LumaColor.ink2)
                    .overlay {
                        GeometryReader { geo in
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: LumaColor.ink, location: 0.5),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: geo.size.width * 0.55)
                            .offset(x: offsetFraction * geo.size.width)
                        }
                        .mask(base)
                    }
            }
        }
    }
}

/// Subtle 5-bar voice level indicator reacting smoothly to real microphone metering.
private struct LiveAudioBars: View {
    let power: Float
    private let multipliers: [CGFloat] = [0.45, 0.80, 1.0, 0.72, 0.50]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<multipliers.count, id: \.self) { idx in
                let level = max(0.18, CGFloat(power) * multipliers[idx])
                Capsule()
                    .fill(LumaColor.spend)
                    .frame(width: 3, height: 6 + level * 16)
                    .animation(.spring(duration: 0.14, bounce: 0), value: power)
            }
        }
        .frame(height: 22)
    }
}

/// Native iOS camera capture sheet for photographing physical receipts.
private struct ReceiptCameraPicker: UIViewControllerRepresentable {
    let onCapture: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, dismiss: dismiss)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onCapture: (Data) -> Void
        let dismiss: DismissAction

        init(onCapture: @escaping (Data) -> Void, dismiss: DismissAction) {
            self.onCapture = onCapture
            self.dismiss = dismiss
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.85) {
                onCapture(data)
            }
            dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }
    }
}
