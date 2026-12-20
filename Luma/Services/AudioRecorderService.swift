import AVFoundation
import Foundation
import Observation
import os

enum AudioRecorderError: LocalizedError, Sendable {
    case permissionDenied
    case sessionFailed(String)
    case recordingFailed(String)
    case noRecordingAvailable
    case recordingTooShort

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Microphone access is required for voice logging. Enable it in Settings."
        case .sessionFailed(let msg):
            "Couldn't start audio session: \(msg)"
        case .recordingFailed(let msg):
            "Couldn't record audio: \(msg)"
        case .noRecordingAvailable:
            "No audio was recorded."
        case .recordingTooShort:
            "Recording was too short. Hold or speak a little longer."
        }
    }
}

/// Lightweight, main-actor audio recorder capturing compact 16kHz mono AAC (.m4a)
/// for fast upload to AssemblyAI, with NaN-safe live metering, rolling waveform history
/// for the ChatGPT-style dictation bar, and audio-session interruption protection.
@Observable
final class AudioRecorderService {
    private static let logger = Logger(subsystem: "com.luma.finance", category: "AudioRecorder")
    static let waveformSampleCapacity = 54

    private(set) var isRecording = false
    private(set) var elapsedSeconds: TimeInterval = 0
    private(set) var normalizedPower: Float = 0
    /// Rolling right-to-left history of normalized speech levels (0 = silence dot, 1 = peak bar).
    private(set) var waveformSamples: [Float] = Array(repeating: 0, count: waveformSampleCapacity)

    /// Invoked if iOS forcibly interrupts recording (e.g. incoming phone call or Siri).
    var onUnexpectedInterruption: (() -> Void)?

    private var recorder: AVAudioRecorder?
    private var currentFileURL: URL?
    private nonisolated(unsafe) var meterTask: Task<Void, Never>?
    private nonisolated(unsafe) var interruptionObserver: NSObjectProtocol?
    private var startedAt: Date?
    private var smoothedPower: Float = 0

    deinit {
        meterTask?.cancel()
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func startRecording() async throws {
        let granted = await AVAudioApplication.requestRecordPermission()
        try Task.checkCancellation()
        guard granted else {
            throw AudioRecorderError.permissionDenied
        }

        stopAndDiscard()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            deactivateAudioSession()
            throw AudioRecorderError.sessionFailed(error.localizedDescription)
        }

        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("luma-voice-\(UUID().uuidString).m4a")

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        do {
            try Task.checkCancellation()
            let rec = try AVAudioRecorder(url: fileURL, settings: settings)
            rec.isMeteringEnabled = true
            guard rec.prepareToRecord(), rec.record() else {
                throw AudioRecorderError.recordingFailed("Recorder refused to start.")
            }
            self.recorder = rec
            self.currentFileURL = fileURL
            self.startedAt = .now
            self.elapsedSeconds = 0
            self.normalizedPower = 0
            self.smoothedPower = 0
            self.waveformSamples = Array(repeating: 0, count: Self.waveformSampleCapacity)
            self.isRecording = true
            installInterruptionObserver()
            startMeteringLoop()
        } catch let err as CancellationError {
            try? FileManager.default.removeItem(at: fileURL)
            deactivateAudioSession()
            throw err
        } catch let err as AudioRecorderError {
            try? FileManager.default.removeItem(at: fileURL)
            deactivateAudioSession()
            throw err
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            deactivateAudioSession()
            throw AudioRecorderError.recordingFailed(error.localizedDescription)
        }
    }

    func stopRecording() throws -> URL {
        meterTask?.cancel()
        meterTask = nil
        removeInterruptionObserver()

        let recordedDuration = startedAt.map { Date.now.timeIntervalSince($0) } ?? elapsedSeconds
        recorder?.stop()
        recorder = nil
        startedAt = nil
        isRecording = false
        normalizedPower = 0
        smoothedPower = 0
        deactivateAudioSession()

        guard let url = currentFileURL, FileManager.default.fileExists(atPath: url.path) else {
            currentFileURL = nil
            throw AudioRecorderError.noRecordingAvailable
        }
        currentFileURL = nil

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        if recordedDuration < 0.25 || fileSize < 512 {
            try? FileManager.default.removeItem(at: url)
            throw AudioRecorderError.recordingTooShort
        }

        return url
    }

    func stopAndDiscard() {
        meterTask?.cancel()
        meterTask = nil
        removeInterruptionObserver()

        recorder?.stop()
        recorder = nil
        startedAt = nil
        isRecording = false
        elapsedSeconds = 0
        normalizedPower = 0
        smoothedPower = 0
        waveformSamples = Array(repeating: 0, count: Self.waveformSampleCapacity)

        if let url = currentFileURL {
            try? FileManager.default.removeItem(at: url)
            currentFileURL = nil
        }
        deactivateAudioSession()
    }

    private func startMeteringLoop() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecording else { break }
                if let rec = self.recorder, let start = self.startedAt {
                    guard rec.isRecording else {
                        self.stopAndDiscard()
                        self.onUnexpectedInterruption?()
                        break
                    }
                    rec.updateMeters()
                    let rawAverage = rec.averagePower(forChannel: 0)
                    let rawPeak = rec.peakPower(forChannel: 0)
                    let safeAvg = rawAverage.isFinite ? rawAverage : -160.0
                    let safePeak = rawPeak.isFinite ? rawPeak : -160.0
                    // Blend average + peak for crisp ChatGPT-style voice reactivity
                    let combinedDB = safeAvg * 0.72 + safePeak * 0.28

                    // Noise-floor gate (-48dB -> 0) up to lively voice (-8dB -> 1)
                    let clamped = max(-48.0, min(-8.0, combinedDB))
                    let linear = (clamped + 48.0) / 40.0
                    // Gentle power curve keeps ambient room noise as quiet dots while voices pop cleanly
                    let shaped = powf(max(0, min(1, linear)), 1.35)
                    let nextPower = shaped.isFinite ? shaped : 0

                    // Fast attack, smooth decay
                    let blend: Float = nextPower > self.smoothedPower ? 0.65 : 0.35
                    self.smoothedPower = self.smoothedPower + (nextPower - self.smoothedPower) * blend
                    self.normalizedPower = self.smoothedPower

                    var samples = self.waveformSamples
                    if samples.count >= Self.waveformSampleCapacity {
                        samples.removeFirst(samples.count - Self.waveformSampleCapacity + 1)
                    }
                    samples.append(self.smoothedPower)
                    self.waveformSamples = samples

                    self.elapsedSeconds = max(0, Date.now.timeIntervalSince(start))
                }
                try? await Task.sleep(for: .milliseconds(55))
            }
        }
    }

    private func installInterruptionObserver() {
        removeInterruptionObserver()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal),
                  type == .began else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                Self.logger.info("Audio session interrupted while recording; stopping cleanly")
                self.stopAndDiscard()
                self.onUnexpectedInterruption?()
            }
        }
    }

    private func removeInterruptionObserver() {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
    }

    private func deactivateAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            Self.logger.debug("Audio session deactivation note: \(error.localizedDescription, privacy: .public)")
        }
    }
}
