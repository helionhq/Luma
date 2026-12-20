import PhotosUI
import SwiftUI
import UIKit

/// Bottom Liquid Glass AI Logging Composer across `idle`, `typing`,
/// ChatGPT-inspired `recording`, and glowing `working` states.
struct ComposerBarView: View {
    @Bindable var orchestrator: LumaAIOrchestrator
    let onSubmitText: () -> Void
    let onStartVoice: () -> Void
    let onStopAndTranscribe: () -> Void
    let onStopAndSend: () -> Void
    let onReceiptPicked: (Data) -> Void

    @FocusState private var isTextFieldFocused: Bool
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isTypingMode: Bool {
        isTextFieldFocused || !orchestrator.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isBusyOrRecording: Bool {
        orchestrator.isWorking || orchestrator.isRecording || orchestrator.isStartingRecording
    }

    var body: some View {
        HStack(spacing: orchestrator.isRecording ? 10 : 0) {
            leadingControl
            centerContent
            trailingControl
        }
        .padding(.horizontal, orchestrator.isRecording ? 7 : 6)
        .frame(height: 52)
        .glassEffect(.regular.interactive(), in: Capsule())
        // Glow halo and border ring live inside background/overlay of the capsule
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
            }
        }
        .contentShape(Capsule())
        .onTapGesture {
            if orchestrator.isWorking {
                LumaHaptics.buttonTap()
                orchestrator.cancelActiveWork()
            } else if !orchestrator.isRecording && !orchestrator.isStartingRecording {
                LumaHaptics.buttonTap()
                isTextFieldFocused = true
            }
        }
        .animation(reduceMotion ? LumaMotion.reduced : LumaMotion.snappy, value: orchestrator.isRecording)
        .animation(reduceMotion ? LumaMotion.reduced : LumaMotion.snappy, value: orchestrator.isWorking)
        .padding(.horizontal, 18)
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
        .onChange(of: orchestrator.isRecording) { _, recording in
            if recording {
                isTextFieldFocused = false
            }
        }
        .onChange(of: orchestrator.focusInputRequestCount) { _, _ in
            guard !isBusyOrRecording else { return }
            isTextFieldFocused = true
        }
        .onChange(of: isTextFieldFocused) { _, focused in
            if focused && !isBusyOrRecording {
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
            Color.clear.frame(width: 38, height: 38)
        } else if orchestrator.isRecording {
            Button {
                LumaHaptics.buttonTap()
                orchestrator.cancelActiveWork()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(LumaColor.ink)
                    .frame(width: 38, height: 38)
                    .background(recordingSecondaryButtonFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
            .transition(.scale(scale: 0.92).combined(with: .opacity))
            .accessibilityLabel("Cancel dictation")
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
            ChatGPTWaveformView(
                samples: orchestrator.recorder.waveformSamples,
                livePower: orchestrator.recorder.normalizedPower,
                reduceMotion: reduceMotion
            )
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .transition(.opacity)
            .accessibilityLabel("Recording audio, \(formatDuration(orchestrator.recorder.elapsedSeconds))")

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
            Color.clear.frame(width: 38, height: 38)
        } else if orchestrator.isRecording {
            HStack(spacing: 8) {
                Button {
                    LumaHaptics.recordingStop()
                    onStopAndTranscribe()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(LumaColor.ink)
                        .frame(width: 38, height: 38)
                        .background(recordingSecondaryButtonFill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
                .accessibilityLabel("Stop and transcribe into text box")

                Button {
                    LumaHaptics.recordingStop()
                    onStopAndSend()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(LumaColor.accentBlue, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
                .accessibilityLabel("Finish dictation and send")
            }
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        } else if isTypingMode && !orchestrator.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button {
                LumaHaptics.buttonTap()
                isTextFieldFocused = false
                onSubmitText()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(LumaColor.surface)
                    .frame(width: 36, height: 36)
                    .background(LumaColor.ink, in: Circle())
                    .padding(2)
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
            .transition(.scale(scale: 0.92).combined(with: .opacity))
            .accessibilityLabel("Send")
        } else {
            Button {
                guard !orchestrator.isStartingRecording else { return }
                LumaHaptics.recordingStart()
                isTextFieldFocused = false
                onStartVoice()
            } label: {
                Image(systemName: "mic")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(LumaColor.ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.90))
            .disabled(orchestrator.isStartingRecording)
            .accessibilityLabel("Dictate transaction")
        }
    }

    private var recordingSecondaryButtonFill: Color {
        Color(
            light: UIColor(white: 0, alpha: 0.08),
            dark: UIColor(white: 1, alpha: 0.14)
        )
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - ChatGPT-Inspired Live Dictation Waveform

/// Smooth right-to-left scrolling dotted audio waveform matching ChatGPT's dictation composer:
/// quiet moments sit as delicate evenly-spaced dots while speech rises into crisp vertical pills,
/// fading gracefully along the leading edge.
private struct ChatGPTWaveformView: View {
    let samples: [Float]
    let livePower: Float
    let reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            HStack(spacing: 4) {
                let multipliers: [CGFloat] = [0.35, 0.65, 1.0, 0.72, 0.42]
                ForEach(0..<multipliers.count, id: \.self) { idx in
                    let clampedPower = CGFloat(livePower.isFinite ? max(0, min(1, livePower)) : 0)
                    let height = 3.0 + clampedPower * multipliers[idx] * 18.0
                    Capsule()
                        .fill(LumaColor.ink.opacity(0.45 + 0.45 * clampedPower))
                        .frame(width: 3, height: height)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        } else {
            Canvas { context, size in
                guard size.width > 4, size.height > 4 else { return }

                let barWidth: CGFloat = 2.6
                let barSpacing: CGFloat = 3.6
                let pitch = barWidth + barSpacing
                let slotCount = max(1, Int((size.width + barSpacing) / pitch))
                let totalWidth = CGFloat(slotCount) * pitch - barSpacing
                let startX = size.width - totalWidth
                let centerY = size.height * 0.5
                let minBarHeight: CGFloat = barWidth // quiet moments form clean dots
                let maxBarHeight = max(minBarHeight + 2, size.height - 4)

                let tailSamples = samples.suffix(slotCount)
                let leadingEmptySlots = max(0, slotCount - tailSamples.count)

                for slot in 0..<slotCount {
                    let level: CGFloat
                    if slot < leadingEmptySlots {
                        level = 0
                    } else {
                        let sampleIdx = tailSamples.index(tailSamples.startIndex, offsetBy: slot - leadingEmptySlots)
                        let raw = tailSamples[sampleIdx]
                        level = CGFloat(raw.isFinite ? max(0, min(1, raw)) : 0)
                    }

                    let x = startX + CGFloat(slot) * pitch
                    let barHeight = minBarHeight + level * (maxBarHeight - minBarHeight)
                    let rect = CGRect(
                        x: x,
                        y: centerY - barHeight * 0.5,
                        width: barWidth,
                        height: barHeight
                    )
                    let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)
                    let opacity = 0.34 + 0.60 * min(1.0, level * 1.35)
                    context.fill(path, with: .color(LumaColor.ink.opacity(opacity)))
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black.opacity(0.55), location: 0.08),
                        .init(color: .black, location: 0.18),
                        .init(color: .black, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .allowsHitTesting(false)
        }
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
                            .frame(width: max(0, geo.size.width * 0.55))
                            .offset(x: offsetFraction * geo.size.width)
                        }
                        .mask(base)
                    }
            }
        }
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
            let capturedImage = info[.originalImage] as? UIImage
            dismiss()
            guard let capturedImage else { return }
            let callback = onCapture
            Task {
                let jpeg = await Task.detached(priority: .userInitiated) {
                    NebiusLLMService.prepareVisionJPEGData(from: capturedImage)
                }.value
                if let jpeg {
                    callback(jpeg)
                }
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }
    }
}
