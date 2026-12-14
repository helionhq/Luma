import Foundation
import UIKit
import Vision

enum ReceiptOCRError: LocalizedError, Sendable {
    case invalidImage
    case noTextDetected

    var errorDescription: String? {
        switch self {
        case .invalidImage: "Couldn't read the selected image."
        case .noTextDetected: "No readable text found on that image."
        }
    }
}

/// On-device Vision OCR for receipts & bank transfer screenshots attached from the composer.
nonisolated struct ReceiptOCRService: Sendable {
    @concurrent
    func extractText(from imageData: Data) async throws -> String {
        guard let uiImage = UIImage(data: imageData), let cgImage = uiImage.cgImage else {
            throw ReceiptOCRError.invalidImage
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let lines = (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first?.string
        }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            throw ReceiptOCRError.noTextDetected
        }
        return joined
    }
}
