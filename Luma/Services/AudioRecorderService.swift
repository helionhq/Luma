import AVFoundation
import Foundation
import Observation
import os

enum AudioRecorderError: LocalizedError, Sendable {
    case permissionDenied
    case sessionFailed(String)
    case recordingFailed(String)
    case noRecordingAvailable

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
        }
    }
}

/// Lightweight, main-actor audio recorder capturing compact 16kHz mono AAC (.m4a)
/// for fast upload to AssemblyAI, with live metering for visual feedback.
@Observable
final class AudioRecorderService {
    private static let logger = Logger(subsystem: "com.luma.finance", category: "AudioRecorder")

    private(set) var isRecording = false
    private(set) var elapsedSeconds: TimeInterval = 0
    private(set) var normalizedPower: Float = 0

    private var recorder: AVAudioRecorder?
    private var currentFileURL: URL?
    private var meterTask: Task<Void, Never>?
    private var startedAt: Date?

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
            guard rec.record() else {
                throw AudioRecorderError.recordingFailed("Recorder refused to start.")
            }
            self.recorder = rec
            self.currentFileURL = fileURL
            self.startedAt = .now
            self.elapsedSeconds = 0
            self.normalizedPower = 0
            self.isRecording = true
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

        recorder?.stop()
        recorder = nil
        isRecording = false
        normalizedPower = 0
        deactivateAudioSession()

        guard let url = currentFileURL, FileManager.default.fileExists(atPath: url.path) else {
            throw AudioRecorderError.noRecordingAvailable
        }
        currentFileURL = nil
        return url
    }

    func stopAndDiscard() {
        meterTask?.cancel()
        meterTask = nil

        recorder?.stop()
        recorder = nil
        isRecording = false
        elapsedSeconds = 0
        normalizedPower = 0

        if let url = currentFileURL {
            try? FileManager.default.removeItem(at: url)
            currentFileURL = nil
        }
        deactivateAudioSession()
    }

    private func startMeteringLoop() {
        meterTask = Task {
            while !Task.isCancelled, isRecording {
                if let rec = recorder, let start = startedAt {
                    rec.updateMeters()
                    let db = rec.averagePower(forChannel: 0)
                    // Map -55dB .. -6dB into 0...1
                    let clamped = max(-55.0, min(-6.0, db))
                    normalizedPower = (clamped + 55.0) / 49.0
                    elapsedSeconds = Date.now.timeIntervalSince(start)
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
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
