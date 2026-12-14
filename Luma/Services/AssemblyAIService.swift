import Foundation
import os

enum AssemblyAIError: LocalizedError, Sendable {
    case missingAPIKey
    case uploadFailed(Int, String)
    case transcriptRequestFailed(Int, String)
    case transcriptionFailed(String)
    case emptyTranscript
    case timedOut

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Add your AssemblyAI API key in Accounts \u{2192} Settings to use voice logging."
        case .uploadFailed(let code, let body):
            "AssemblyAI upload failed (\(code)): \(body)"
        case .transcriptRequestFailed(let code, let body):
            "AssemblyAI request failed (\(code)): \(body)"
        case .transcriptionFailed(let reason):
            "Transcription failed: \(reason)"
        case .emptyTranscript:
            "Didn't catch any speech. Try speaking a little closer to the mic."
        case .timedOut:
            "Transcription timed out. Please try again."
        }
    }
}

/// AssemblyAI Speech-to-Text client using REST upload + Universal-2 transcription + cooperative polling.
nonisolated struct AssemblyAIService: Sendable {
    private static let uploadURL = URL(string: "https://api.assemblyai.com/v2/upload")!
    private static let transcriptURL = URL(string: "https://api.assemblyai.com/v2/transcript")!
    private static let logger = Logger(subsystem: "com.luma.finance", category: "AssemblyAI")

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func transcribe(audioFileURL: URL, apiKey: String) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AssemblyAIError.missingAPIKey }

        defer {
            try? FileManager.default.removeItem(at: audioFileURL)
        }

        let audioData = try Data(contentsOf: audioFileURL)
        try Task.checkCancellation()

        // Step 1: Upload raw audio binary
        let uploadedURL = try await uploadAudio(data: audioData, apiKey: key)
        try Task.checkCancellation()

        // Step 2: Create transcript job using Universal-2 with automatic language detection
        let transcriptID = try await createTranscript(audioURL: uploadedURL, apiKey: key)
        try Task.checkCancellation()

        // Step 3: Poll until completed
        return try await pollTranscript(id: transcriptID, apiKey: key)
    }

    private func uploadAudio(data: Data, apiKey: String) async throws -> String {
        var request = URLRequest(url: Self.uploadURL)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30

        let (responseData, response) = try await session.upload(for: request, from: data)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(statusCode) else {
            let body = String(data: responseData, encoding: .utf8) ?? ""
            throw AssemblyAIError.uploadFailed(statusCode, String(body.prefix(200)))
        }

        struct UploadResponse: Decodable {
            let upload_url: String
        }
        let decoded = try JSONDecoder().decode(UploadResponse.self, from: responseData)
        return decoded.upload_url
    }

    private func createTranscript(audioURL: String, apiKey: String) async throws -> String {
        var request = URLRequest(url: Self.transcriptURL)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20

        struct TranscriptRequest: Encodable {
            let audio_url: String
            let speech_models: [String]
            let language_detection: Bool
            let punctuate: Bool
            let format_text: Bool
        }
        let payload = TranscriptRequest(
            audio_url: audioURL,
            speech_models: ["universal-2"],
            language_detection: true,
            punctuate: true,
            format_text: true
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (responseData, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(statusCode) else {
            let body = String(data: responseData, encoding: .utf8) ?? ""
            throw AssemblyAIError.transcriptRequestFailed(statusCode, String(body.prefix(200)))
        }

        struct CreateResponse: Decodable {
            let id: String
        }
        return try JSONDecoder().decode(CreateResponse.self, from: responseData).id
    }

    private func pollTranscript(id: String, apiKey: String) async throws -> String {
        let pollURL = Self.transcriptURL.appendingPathComponent(id)
        let deadline = Date.now.addingTimeInterval(45)

        struct PollResponse: Decodable {
            let status: String
            let text: String?
            let error: String?
        }

        while Date.now < deadline {
            try Task.checkCancellation()

            var request = URLRequest(url: pollURL)
            request.httpMethod = "GET"
            request.setValue(apiKey, forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 15

            let (data, response) = try await session.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                throw AssemblyAIError.transcriptRequestFailed(statusCode, String(body.prefix(200)))
            }

            let result = try JSONDecoder().decode(PollResponse.self, from: data)
            switch result.status {
            case "completed":
                let text = (result.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw AssemblyAIError.emptyTranscript }
                Self.logger.info("AssemblyAI transcript completed (\(text.count) chars)")
                return text
            case "error":
                throw AssemblyAIError.transcriptionFailed(result.error ?? "Unknown error")
            default:
                try await Task.sleep(for: .milliseconds(550))
            }
        }
        throw AssemblyAIError.timedOut
    }
}
