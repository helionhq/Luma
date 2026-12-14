import PhotosUI
import SwiftUI

/// Bottom Liquid Glass AI Logging Composer matching Doop's `Composer` component
/// across `idle`, `typing`, `recording`, and glowing `working` states.
struct ComposerBarView: View {
    @Bindable var orchestrator: LumaAIOrchestrator
    let onSubmitText: () -> Void
    let onToggleVoice: () -> Void
    let onManualAdd: () -> Void
    let onReceiptPicked: (Data) -> Void

    @FocusState private var isTextFieldFocused: Bool
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var rotationAngle: Double = 0
    @State private var haloBreath: Bool = false
    @State private var shimmerOffset: CGFloat = -1.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isTypingMode: Bool {
        isTextFieldFocused || !orchestrator.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            // Soft breathing 4-color outer halo while Luma is working
            if orchestrator.isWorking {
                Capsule()
                    .fill(
                        AngularGradient(
                            colors: LumaColor.glowGradientColors,
                            center: .center,
                            angle: .degrees(rotationAngle)
                        )
                    )
                    .blur(radius: 14)
                    .opacity(reduceMotion ? 0.45 : (haloBreath ? 0.70 : 0.38))
                    .padding(-2)
                    .allowsHitTesting(false)
            }

            // Main 48pt Liquid Glass capsule
            HStack(spacing: 0) {
                leadingControl
                centerContent
                trailingControl
            }
            .padding(.horizontal, 4)
            .frame(height: 48)
            .glassEffect(.regular.interactive(), in: Capsule())
            .overlay {
                if orchestrator.isWorking {
                    Capsule()
                        .strokeBorder(
                            AngularGradient(
                                colors: LumaColor.glowGradientColors,
                                center: .center,
                                angle: .degrees(rotationAngle)
                            ),
                            lineWidth: 1.75
                        )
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
                    // Per Doop spec: "Tap to cancel; there is no stop button."
                    orchestrator.cancelActiveWork()
                } else if !orchestrator.isRecording {
                    isTextFieldFocused = true
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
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
                startWorkingAnimations()
            } else {
                rotationAngle = 0
                haloBreath = false
                shimmerOffset = -1.0
            }
        }
        .onChange(of: isTextFieldFocused) { _, focused in
            if focused && !orchestrator.isWorking && !orchestrator.isRecording {
                orchestrator.phase = .typing
            } else if !focused && orchestrator.phase == .typing && orchestrator.inputText.isEmpty {
                orchestrator.phase = .idle
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: orchestrator.isRecording)
    }

    // MARK: - Leading Slot

    @ViewBuilder
    private var leadingControl: some View {
        if orchestrator.isWorking {
            Color.clear.frame(width: 40, height: 40)
        } else if orchestrator.isRecording {
            Button {
                orchestrator.cancelActiveWork()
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
                Button {
                    showPhotoPicker = true
                } label: {
                    Label("Scan Receipt or Screenshot", systemImage: "doc.viewfinder")
                }
                Button {
                    onManualAdd()
                } label: {
                    Label("Manual Entry", systemImage: "square.and.pencil")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(LumaColor.ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Attach receipt or manual entry")
        }
    }

    // MARK: - Center Slot

    @ViewBuilder
    private var centerContent: some View {
        switch orchestrator.phase {
        case .working(let status):
            shimmerStatusLabel(status)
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
            .transition(.scale(scale: 0.9).combined(with: .opacity))
            .accessibilityLabel("Log transaction")
        } else {
            Button {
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

    // MARK: - Shimmer & Glow Animations

    @ViewBuilder
    private func shimmerStatusLabel(_ status: String) -> some View {
        let base = Text(status)
            .font(.system(size: 16, weight: .medium))
            .tracking(-0.3)
            .lineLimit(1)

        if reduceMotion {
            base.foregroundStyle(LumaColor.ink2)
        } else {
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
                        .offset(x: shimmerOffset * geo.size.width)
                    }
                    .mask(base)
                }
        }
    }

    private func startWorkingAnimations() {
        guard !reduceMotion else { return }
        rotationAngle = 0
        withAnimation(.linear(duration: 3.0).repeatForever(autoreverses: false)) {
            rotationAngle = 360
        }
        haloBreath = false
        withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
            haloBreath = true
        }
        shimmerOffset = -0.6
        withAnimation(.linear(duration: 1.9).repeatForever(autoreverses: false)) {
            shimmerOffset = 1.2
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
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
