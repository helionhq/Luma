import CoreGraphics
import Foundation
import ImageIO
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
    private enum DownsampleResult {
        case image(CGImage)
        case tooSmall
        case unsupported
    }

    static func processAndClassify(imageData: Data) -> (pngData: Data, plate: LogoPlate)? {
        guard !imageData.isEmpty else { return nil }

        // Check original pixel dimensions BEFORE downsampling so valid wide/tall logos
        // (e.g. 512x32 wordmarks) pass while tiny 1px-23px tracking pixels are rejected,
        // without decompressing huge 48MP photos full-size into RAM.
        let image: UIImage
        let cgImage: CGImage
        switch downsampleValidatedCGImage(from: imageData, maxDimension: 256, minOriginalEdge: 24) {
        case .image(let inspected):
            cgImage = inspected
            image = UIImage(cgImage: inspected)
        case .tooSmall:
            return nil
        case .unsupported:
            guard let fallbackImage = UIImage(data: imageData),
                  let fallbackCG = fallbackImage.cgImage,
                  fallbackCG.width >= 24,
                  fallbackCG.height >= 24 else {
                return nil
            }
            let resized = resizeIfNeeded(fallbackImage, maxDimension: 256)
            guard let resizedCG = resized.cgImage else { return nil }
            image = resized
            cgImage = resizedCG
        }

        guard cgImage.width >= 1, cgImage.height >= 1 else { return nil }

        let plate = detectPlate(for: cgImage)
        guard let png = image.pngData(), !png.isEmpty else { return nil }
        return (png, plate)
    }

    private static func downsampleValidatedCGImage(
        from data: Data,
        maxDimension: CGFloat,
        minOriginalEdge: Int
    ) -> DownsampleResult {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return .unsupported
        }

        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           let origWidth = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
           let origHeight = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue {
            guard origWidth >= minOriginalEdge, origHeight >= minOriginalEdge else {
                return .tooSmall
            }
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return .unsupported
        }
        return .image(cgThumb)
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

/// Two-tier (memory + disk) persistent logo cache.
/// - Downloaded brand/bank logos live in `Library/Caches/LumaLogos/` and are cleared by "Clear Logo Cache".
/// - User-selected custom account icons live durably in `Library/Application Support/LumaCustomIcons/`
///   under unique `custom-<uuid>` slugs so they never collide with shared brand logos or get wiped by cache clearing.
actor LogoCache {
    static let shared = LogoCache()

    nonisolated static let customSlugPrefix = "custom-"
    private static let logger = Logger(subsystem: "com.luma.finance", category: "LogoCache")

    private struct DiskMetadata: Codable {
        let plate: LogoPlate
        let source: String
        let cachedAt: Date
        let isMiss: Bool
    }

    private var memoryCache: [String: CachedLogo] = [:]
    private let directoryURL: URL
    private let customDirectoryURL: URL

    init(directoryURL: URL? = nil, customDirectoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directoryURL = caches.appendingPathComponent("LumaLogos", isDirectory: true)
        }
        if let customDirectoryURL {
            self.customDirectoryURL = customDirectoryURL
        } else if let directoryURL {
            self.customDirectoryURL = directoryURL.appendingPathComponent("CustomIcons", isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.customDirectoryURL = appSupport.appendingPathComponent("LumaCustomIcons", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.customDirectoryURL, withIntermediateDirectories: true)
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
        let base = collapsed.isEmpty ? "unknown" : collapsed
        // Prevent any brand name starting with "custom-" from colliding with durable user-icon namespace
        if base.hasPrefix(customSlugPrefix) {
            return "brand-\(base)"
        }
        return base
    }

    nonisolated static func isCustomSlug(_ slug: String) -> Bool {
        slug.hasPrefix(customSlugPrefix)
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
        let dir = storageDirectory(for: logo.slug)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let meta = DiskMetadata(plate: logo.plate, source: logo.source, cachedAt: .now, isMiss: false)
        do {
            try logo.pngData.write(to: imageURL(for: logo.slug), options: .atomic)
            let metaData = try JSONEncoder().encode(meta)
            try metaData.write(to: metadataURL(for: logo.slug), options: .atomic)
        } catch {
            Self.logger.error("Failed writing logo cache for \(logo.slug, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Saves a user-selected custom icon in durable Application Support storage under a unique slug.
    func storeCustomIcon(pngData: Data, plate: LogoPlate) -> CachedLogo {
        let slug = "\(Self.customSlugPrefix)\(UUID().uuidString.lowercased())"
        let entry = CachedLogo(slug: slug, pngData: pngData, plate: plate, source: "custom")
        store(entry)
        return entry
    }

    func storeMiss(slug: String) {
        guard !Self.isCustomSlug(slug) else { return }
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

    /// Clears downloaded logos from the cache directory while preserving durable custom user icons.
    func clearAll() {
        memoryCache = memoryCache.filter { Self.isCustomSlug($0.key) }
        if let files = try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent != customDirectoryURL.lastPathComponent {
                try? FileManager.default.removeItem(at: file)
            }
        }
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    func stats() -> (count: Int, bytes: Int64) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]
        ) else {
            return (0, 0)
        }
        var totalBytes: Int64 = 0
        var imageCount = 0
        for file in files {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if values?.isDirectory == true { continue }
            if file.pathExtension == "png" { imageCount += 1 }
            if let size = values?.fileSize {
                totalBytes += Int64(size)
            }
        }
        return (imageCount, totalBytes)
    }

    private func storageDirectory(for slug: String) -> URL {
        Self.isCustomSlug(slug) ? customDirectoryURL : directoryURL
    }

    private func imageURL(for slug: String) -> URL {
        storageDirectory(for: slug).appendingPathComponent("\(slug).png")
    }

    private func metadataURL(for slug: String) -> URL {
        storageDirectory(for: slug).appendingPathComponent("\(slug).json")
    }
}
