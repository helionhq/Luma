import CoreGraphics
import Foundation
import UIKit
import os

/// On-device cached brand/bank logo alongside its automatically analyzed circular plate framing.
nonisolated struct CachedLogo: Sendable {
    let slug: String
    let pngData: Data
    let plate: LogoPlate
    let source: String
}

/// Pure image processing helpers: normalizes logos to crisp <=256px PNGs and classifies
/// whether the logo should render edge-to-edge (`cover`), on a `white` plate, or on a `black` plate.
nonisolated enum LogoImageAnalyzer {
    static func processAndClassify(imageData: Data) -> (pngData: Data, plate: LogoPlate)? {
        guard let image = UIImage(data: imageData),
              let cgImage = image.cgImage else {
            return nil
        }

        let width = cgImage.width
        let height = cgImage.height
        // Reject tiny/broken 1px tracking pixels or corrupt images
        guard width >= 24, height >= 24 else { return nil }

        let plate = detectPlate(for: cgImage)
        let normalized = resizeIfNeeded(image, maxDimension: 256)
        guard let png = normalized.pngData(), !png.isEmpty else { return nil }
        return (png, plate)
    }

    /// Inspects corner alpha & luminance plus foreground ink luminance to choose `.cover`, `.white`, or `.black`.
    static func detectPlate(for cgImage: CGImage) -> LogoPlate {
        let size = 32
        let bytesPerRow = size * 4
        var pixels = [UInt8](repeating: 0, count: size * bytesPerRow)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &pixels,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return .white
        }

        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        // Sample the 4 corners (2px inset to avoid edge anti-aliasing artifacts)
        let cornerCoords = [(2, 2), (size - 3, 2), (2, size - 3), (size - 3, size - 3)]
        var opaqueCorners = 0
        var nearWhiteCorners = 0
        var nearBlackCorners = 0

        for (cx, cy) in cornerCoords {
            let idx = (cy * size + cx) * 4
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0
            let a = Double(pixels[idx + 3]) / 255.0
            if a > 0.85 {
                opaqueCorners += 1
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                if lum > 0.90 { nearWhiteCorners += 1 }
                if lum < 0.14 { nearBlackCorners += 1 }
            }
        }

        // Solid dark square (like Netflix icon) -> black plate / cover
        if opaqueCorners == 4 && nearBlackCorners == 4 {
            return .black
        }

        // Solid colored app icon (like Careem dark green or Meezan) -> cover edge-to-edge
        if opaqueCorners == 4 && nearWhiteCorners < 3 {
            return .cover
        }

        // Transparent or white background: check average luminance of non-transparent foreground pixels
        var fgLumSum = 0.0
        var fgCount = 0
        for y in 0..<size {
            for x in 0..<size {
                let idx = (y * size + x) * 4
                let a = Double(pixels[idx + 3]) / 255.0
                guard a > 0.25 else { continue }
                let r = min(1.0, Double(pixels[idx]) / 255.0 / a)
                let g = min(1.0, Double(pixels[idx + 1]) / 255.0 / a)
                let b = min(1.0, Double(pixels[idx + 2]) / 255.0 / a)
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                fgLumSum += lum
                fgCount += 1
            }
        }

        if opaqueCorners == 0 && fgCount > 0 {
            let avgLum = fgLumSum / Double(fgCount)
            // Very light/white transparent mark needs a dark plate
            if avgLum > 0.82 {
                return .black
            }
        }

        return .white
    }

    private static func resizeIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension else { return image }

        let scale = maxDimension / longest
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

/// Two-tier (memory + disk) persistent logo cache stored in `Library/Caches/LumaLogos/`.
actor LogoCache {
    static let shared = LogoCache()

    private static let logger = Logger(subsystem: "com.luma.finance", category: "LogoCache")

    private struct DiskMetadata: Codable {
        let plate: LogoPlate
        let source: String
        let cachedAt: Date
        let isMiss: Bool
    }

    private var memoryCache: [String: CachedLogo] = [:]
    private let directoryURL: URL

    init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            self.directoryURL = caches.appendingPathComponent("LumaLogos", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
    }

    /// Normalizes a merchant/bank name into a filesystem-safe cache slug.
    nonisolated static func slug(for name: String) -> String {
        let lower = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = lower.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "-"
        }
        let collapsed = String(allowed)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "unknown" : collapsed
    }

    enum LookupResult: Sendable {
        case hit(CachedLogo)
        case recentMiss
        case absent
    }

    func lookup(slug: String) -> LookupResult {
        if let mem = memoryCache[slug] {
            return .hit(mem)
        }

        let metaURL = metadataURL(for: slug)
        guard let metaData = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(DiskMetadata.self, from: metaData) else {
            return .absent
        }

        if meta.isMiss {
            // Re-check misses after 7 days in case API keys were added later
            if Date.now.timeIntervalSince(meta.cachedAt) < 7 * 24 * 3600 {
                return .recentMiss
            }
            return .absent
        }

        let imgURL = imageURL(for: slug)
        guard let pngData = try? Data(contentsOf: imgURL), !pngData.isEmpty else {
            return .absent
        }

        let entry = CachedLogo(slug: slug, pngData: pngData, plate: meta.plate, source: meta.source)
        memoryCache[slug] = entry
        return .hit(entry)
    }

    func store(_ logo: CachedLogo) {
        memoryCache[logo.slug] = logo
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let meta = DiskMetadata(plate: logo.plate, source: logo.source, cachedAt: .now, isMiss: false)
        do {
            try logo.pngData.write(to: imageURL(for: logo.slug), options: .atomic)
            let metaData = try JSONEncoder().encode(meta)
            try metaData.write(to: metadataURL(for: logo.slug), options: .atomic)
        } catch {
            Self.logger.error("Failed writing logo cache for \(logo.slug, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func storeMiss(slug: String) {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let meta = DiskMetadata(plate: .white, source: "miss", cachedAt: .now, isMiss: true)
        if let metaData = try? JSONEncoder().encode(meta) {
            try? metaData.write(to: metadataURL(for: slug), options: .atomic)
        }
    }

    func invalidate(slug: String) {
        memoryCache.removeValue(forKey: slug)
        try? FileManager.default.removeItem(at: imageURL(for: slug))
        try? FileManager.default.removeItem(at: metadataURL(for: slug))
    }

    func clearAll() {
        memoryCache.removeAll()
        try? FileManager.default.removeItem(at: directoryURL)
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    func stats() -> (count: Int, bytes: Int64) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else {
            return (0, 0)
        }
        var totalBytes: Int64 = 0
        var imageCount = 0
        for file in files {
            if file.pathExtension == "png" { imageCount += 1 }
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                totalBytes += Int64(size)
            }
        }
        return (imageCount, totalBytes)
    }

    private func imageURL(for slug: String) -> URL {
        directoryURL.appendingPathComponent("\(slug).png")
    }

    private func metadataURL(for slug: String) -> URL {
        directoryURL.appendingPathComponent("\(slug).json")
    }
}
