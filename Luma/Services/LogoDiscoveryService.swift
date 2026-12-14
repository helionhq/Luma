import Foundation
import Synchronization
import os

/// Configuration snapshot passed into `LogoDiscoveryService` so the actor stays decoupled from UI state.
nonisolated struct LogoSearchCredentials: Sendable {
    let firecrawlKey: String
    let exaKey: String
    let contextDevKey: String
}

/// Multi-tier logo resolver for merchants, banks, and mobile wallets with on-device caching
/// and in-flight deduplication.
///
/// Waterfall priority:
/// 1. On-device `LogoCache` (instant, offline)
/// 2. Firecrawl v2 Branding / Search (when Firecrawl key configured)
/// 3. Exa Search favicon/image extraction (when Exa key configured)
/// 4. Built-in zero-key sources (Apple App Store PK/US icon search + direct domain touch icon / Google favicon)
/// 5. Context.dev Brand API — strictly LAST RESORT if every prior tier missed AND Context.dev key is configured
actor LogoDiscoveryService {
    static let shared = LogoDiscoveryService()

    private static let logger = Logger(subsystem: "com.luma.finance", category: "LogoDiscovery")

    /// Well-known Pakistani banks, wallets, and everyday merchants mapped to clean official domains
    /// so even manual entries ("HBL", "Meezan Bank", "JazzCash", "Imtiaz") resolve rapidly.
    private static let knownDomains: [String: String] = [
        "meezan": "meezanbank.com",
        "meezan bank": "meezanbank.com",
        "hbl": "hbl.com",
        "habib bank": "hbl.com",
        "ubl": "ubldigital.com",
        "mcb": "mcb.com.pk",
        "alfalah": "bankalfalah.com",
        "bank alfalah": "bankalfalah.com",
        "faysal bank": "faysalbank.com",
        "standard chartered": "sc.com",
        "askari bank": "askaribank.com",
        "allied bank": "abl.com",
        "abl": "abl.com",
        "js bank": "jsbl.com",
        "jazzcash": "jazzcash.com.pk",
        "easypaisa": "easypaisa.com.pk",
        "nayapay": "nayapay.com",
        "sadapay": "sadapay.pk",
        "careem": "careem.com",
        "indrive": "indrive.com",
        "yango": "yango.com",
        "uber": "uber.com",
        "foodpanda": "foodpanda.pk",
        "kfc": "kfc.com.pk",
        "mcdonalds": "mcdonalds.com.pk",
        "mcdonald's": "mcdonalds.com.pk",
        "netflix": "netflix.com",
        "spotify": "spotify.com",
        "youtube": "youtube.com",
        "apple": "apple.com",
        "imtiaz": "imtiaz.com.pk",
        "imtiaz supermarket": "imtiaz.com.pk",
        "al-fatah": "alfatah.pk",
        "alfatah": "alfatah.pk",
        "daraz": "daraz.pk",
        "shell": "shell.com.pk",
        "pso": "psopk.com",
        "total parco": "totalparco.com.pk",
        "k-electric": "ke.com.pk",
        "ptcl": "ptcl.com.pk",
        "nayatel": "nayatel.com",
        "stormfiber": "stormfiber.com"
    ]

    private let cache: LogoCache
    private let session: URLSession
    private var inFlight: [String: Task<CachedLogo?, Never>] = [:]

    init(cache: LogoCache = .shared, session: URLSession = .shared) {
        self.cache = cache
        self.session = session
    }

    func resolveLogo(
        for name: String,
        domainHint: String? = nil,
        credentials: LogoSearchCredentials,
        forceRefresh: Bool = false
    ) async -> CachedLogo? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }

        let slug = LogoCache.slug(for: trimmedName)

        if forceRefresh {
            await cache.invalidate(slug: slug)
        } else {
            switch await cache.lookup(slug: slug) {
            case .hit(let cached):
                return cached
            case .recentMiss:
                return nil
            case .absent:
                break
            }
        }

        // Deduplicate concurrent fetches for the same brand slug (avoids actor reentrancy double-downloads)
        if let existingTask = inFlight[slug] {
            return await existingTask.value
        }

        let task = Task<CachedLogo?, Never> { [self] in
            let found = await self.performWaterfallSearch(
                name: trimmedName,
                slug: slug,
                domainHint: domainHint,
                credentials: credentials
            )
            if let found {
                await self.cache.store(found)
            } else {
                await self.cache.storeMiss(slug: slug)
            }
            return found
        }
        inFlight[slug] = task

        let result = await task.value
        inFlight.removeValue(forKey: slug)
        return result
    }

    /// Waits at most `timeoutSeconds` for logo discovery, returning `nil` immediately when the deadline
    /// expires or the caller is cancelled—without blocking on or cancelling the shared background lookup.
    nonisolated func resolveLogoWithinDeadline(
        for name: String,
        domainHint: String? = nil,
        credentials: LogoSearchCredentials,
        timeoutSeconds: Double
    ) async -> CachedLogo? {
        guard !Task.isCancelled else { return nil }

        struct WaitState {
            var continuation: CheckedContinuation<CachedLogo?, Never>?
            var completed = false
            var value: CachedLogo?
        }

        let state = Mutex(WaitState())

        let finish: @Sendable (CachedLogo?) -> Void = { value in
            let continuationToResume = state.withLock { s -> CheckedContinuation<CachedLogo?, Never>? in
                guard !s.completed else { return nil }
                s.completed = true
                s.value = value
                let cont = s.continuation
                s.continuation = nil
                return cont
            }
            continuationToResume?.resume(returning: value)
        }

        let timerTask = Task {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            finish(nil)
        }

        let lookupTask = Task {
            let logo = await self.resolveLogo(
                for: name,
                domainHint: domainHint,
                credentials: credentials
            )
            finish(logo)
        }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CachedLogo?, Never>) in
                let earlyValue: (Bool, CachedLogo?) = state.withLock { s in
                    if s.completed {
                        return (true, s.value)
                    }
                    s.continuation = continuation
                    return (false, nil)
                }
                if earlyValue.0 {
                    continuation.resume(returning: earlyValue.1)
                }
            }
        } onCancel: {
            timerTask.cancel()
            finish(nil)
        }

        timerTask.cancel()
        _ = lookupTask // Shared discovery inside `resolveLogo` keeps running to populate cache
        return result
    }

    // MARK: - Multi-Tier Waterfall

    private func performWaterfallSearch(
        name: String,
        slug: String,
        domainHint: String?,
        credentials: LogoSearchCredentials
    ) async -> CachedLogo? {
        var resolvedDomain = sanitizeDomain(domainHint)
            ?? Self.knownDomains[name.lowercased()]

        // Tier 1: Firecrawl v2 (branding scrape or search -> branding)
        if !credentials.firecrawlKey.isEmpty {
            if let found = await fetchViaFirecrawl(
                name: name,
                slug: slug,
                domain: resolvedDomain,
                apiKey: credentials.firecrawlKey
            ) {
                return found
            }
        }

        // Tier 2: Exa Search (finds official homepage + favicon/image)
        if !credentials.exaKey.isEmpty {
            let exaResult = await fetchViaExa(
                name: name,
                slug: slug,
                apiKey: credentials.exaKey
            )
            if let found = exaResult.logo {
                return found
            }
            if resolvedDomain == nil, let discovered = exaResult.discoveredDomain {
                resolvedDomain = discovered
            }
        }

        // Tier 3A: Apple App Store Search (zero-key, super sharp 512px icons for apps, chains & PK banks)
        if let appIcon = await fetchViaAppStore(name: name, slug: slug) {
            return appIcon
        }

        // Tier 3B: Direct domain touch icon / high-res favicon (zero-key)
        if let domain = resolvedDomain {
            if let direct = await fetchDirectDomainIcon(domain: domain, slug: slug) {
                return direct
            }
        }

        // Tier 4 (LAST RESORT ONLY): Context.dev Brand API
        if !credentials.contextDevKey.isEmpty {
            if let fallback = await fetchViaContextDev(
                name: name,
                slug: slug,
                domain: resolvedDomain,
                apiKey: credentials.contextDevKey
            ) {
                return fallback
            }
        }

        return nil
    }

    // MARK: - Tier 1: Firecrawl

    private func fetchViaFirecrawl(
        name: String,
        slug: String,
        domain: String?,
        apiKey: String
    ) async -> CachedLogo? {
        var targetURLString: String?
        if let domain {
            targetURLString = "https://\(domain)"
        } else {
            targetURLString = await firecrawlFindOfficialURL(name: name, apiKey: apiKey)
        }

        guard let targetURLString else { return nil }

        guard let endpoint = URL(string: "https://api.firecrawl.dev/v2/scrape") else { return nil }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 12

        let body: [String: Any] = [
            "url": targetURLString,
            "formats": ["branding"]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }

        struct BrandingImages: Decodable {
            let logo: String?
            let favicon: String?
        }
        struct BrandingPayload: Decodable {
            let logo: String?
            let images: BrandingImages?
        }
        struct ScrapeData: Decodable {
            let branding: BrandingPayload?
        }
        struct ScrapeResponse: Decodable {
            let data: ScrapeData?
        }

        guard let parsed = try? JSONDecoder().decode(ScrapeResponse.self, from: data),
              let branding = parsed.data?.branding else {
            return nil
        }

        let candidates = [
            branding.images?.favicon,
            branding.images?.logo,
            branding.logo
        ].compactMap { $0 }

        for candidate in candidates {
            if let loaded = await downloadAndProcess(urlString: candidate, slug: slug, source: "firecrawl") {
                return loaded
            }
        }
        return nil
    }

    private func firecrawlFindOfficialURL(name: String, apiKey: String) async -> String? {
        guard let endpoint = URL(string: "https://api.firecrawl.dev/v2/search") else { return nil }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10

        let body: [String: Any] = [
            "query": "\(name) official website",
            "limit": 2
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let items = json["data"] as? [[String: Any]], let url = items.first?["url"] as? String {
            return url
        }
        if let dataObj = json["data"] as? [String: Any],
           let web = dataObj["web"] as? [[String: Any]],
           let url = web.first?["url"] as? String {
            return url
        }
        return nil
    }

    // MARK: - Tier 2: Exa

    private func fetchViaExa(
        name: String,
        slug: String,
        apiKey: String
    ) async -> (logo: CachedLogo?, discoveredDomain: String?) {
        guard let endpoint = URL(string: "https://api.exa.ai/search") else {
            return (nil, nil)
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10

        let body: [String: Any] = [
            "query": "\(name) official website",
            "type": "auto",
            "numResults": 3
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return (nil, nil)
        }

        struct ExaItem: Decodable {
            let url: String?
            let favicon: String?
            let image: String?
        }
        struct ExaResponse: Decodable {
            let results: [ExaItem]?
        }

        guard let parsed = try? JSONDecoder().decode(ExaResponse.self, from: data),
              let results = parsed.results else {
            return (nil, nil)
        }

        var firstDomain: String?
        for item in results {
            if firstDomain == nil, let urlStr = item.url, let host = URL(string: urlStr)?.host {
                firstDomain = host.replacingOccurrences(of: "www.", with: "")
            }
            if let favicon = item.favicon,
               let loaded = await downloadAndProcess(urlString: favicon, slug: slug, source: "exa") {
                return (loaded, firstDomain)
            }
        }
        return (nil, firstDomain)
    }

    // MARK: - Tier 3A: Apple App Store Icon Search (Zero-key)

    private func fetchViaAppStore(name: String, slug: String) async -> CachedLogo? {
        for country in ["pk", "us"] {
            var comps = URLComponents(string: "https://itunes.apple.com/search")
            comps?.queryItems = [
                URLQueryItem(name: "term", value: name),
                URLQueryItem(name: "entity", value: "software"),
                URLQueryItem(name: "country", value: country),
                URLQueryItem(name: "limit", value: "5")
            ]
            guard let url = comps?.url else { continue }

            var req = URLRequest(url: url)
            req.timeoutInterval = 8

            guard let (data, response) = try? await session.data(for: req),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                continue
            }

            struct AppResult: Decodable {
                let trackName: String?
                let sellerName: String?
                let artworkUrl512: String?
                let artworkUrl100: String?
            }
            struct SearchResponse: Decodable {
                let results: [AppResult]
            }

            guard let parsed = try? JSONDecoder().decode(SearchResponse.self, from: data) else {
                continue
            }

            // Pick only a result whose app or developer name genuinely matches the requested brand
            let tokens = normalizedTokens(name)
            guard !tokens.isEmpty else { continue }

            let match = parsed.results.first { app in
                let haystack = "\(app.trackName ?? "") \(app.sellerName ?? "")".lowercased()
                return tokens.allSatisfy { haystack.contains($0) }
                    || (tokens.count > 1 && haystack.contains(tokens[0]) && (app.trackName?.lowercased().hasPrefix(tokens[0]) ?? false))
            }

            if let artwork = match?.artworkUrl512 ?? match?.artworkUrl100,
               let loaded = await downloadAndProcess(urlString: artwork, slug: slug, source: "appstore") {
                return loaded
            }
        }
        return nil
    }

    // MARK: - Tier 3B: Direct Domain Icons (Zero-key)

    private func fetchDirectDomainIcon(domain: String, slug: String) async -> CachedLogo? {
        let candidates = [
            "https://\(domain)/apple-touch-icon.png",
            "https://\(domain)/apple-touch-icon-precomposed.png",
            "https://www.google.com/s2/favicons?domain=\(domain)&sz=128"
        ]
        for candidate in candidates {
            if let loaded = await downloadAndProcess(urlString: candidate, slug: slug, source: "domain") {
                return loaded
            }
        }
        return nil
    }

    // MARK: - Tier 4 (Last Resort): Context.dev Brand Retrieve

    private func fetchViaContextDev(
        name: String,
        slug: String,
        domain: String?,
        apiKey: String
    ) async -> CachedLogo? {
        guard let endpoint = URL(string: "https://api.context.dev/v1/brand/retrieve") else { return nil }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 12

        let body: [String: Any]
        if let domain {
            body = ["type": "by_domain", "domain": domain]
        } else {
            body = ["type": "by_name", "name": name]
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }

        struct ContextLogo: Decodable {
            let url: String?
            let type: String?
            let mode: String?
        }
        struct ContextBrand: Decodable {
            let logos: [ContextLogo]?
        }
        struct ContextResponse: Decodable {
            let brand: ContextBrand?
        }

        guard let parsed = try? JSONDecoder().decode(ContextResponse.self, from: data),
              let logos = parsed.brand?.logos else {
            return nil
        }

        // Prefer square icons first, then general logos
        let sorted = logos.sorted { lhs, rhs in
            let lIsIcon = lhs.type?.lowercased() == "icon"
            let rIsIcon = rhs.type?.lowercased() == "icon"
            return lIsIcon && !rIsIcon
        }

        for entry in sorted {
            guard let urlString = entry.url else { continue }
            if let loaded = await downloadAndProcess(urlString: urlString, slug: slug, source: "context.dev") {
                return loaded
            }
        }
        return nil
    }

    // MARK: - Helpers

    private func downloadAndProcess(urlString: String, slug: String, source: String) async -> CachedLogo? {
        guard let url = URL(string: urlString),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return nil
        }
        // Skip raw .svg URLs because UIImage(data:) cannot rasterize SVG natively
        if url.pathExtension.lowercased() == "svg" {
            return nil
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              data.count > 100 else {
            return nil
        }

        if let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           contentType.contains("svg") || contentType.contains("text/html") {
            return nil
        }

        guard let processed = LogoImageAnalyzer.processAndClassify(imageData: data) else {
            return nil
        }
        Self.logger.info("Cached logo for \(slug, privacy: .public) via \(source, privacy: .public) (plate=\(processed.plate.rawValue, privacy: .public))")
        return CachedLogo(slug: slug, pngData: processed.pngData, plate: processed.plate, source: source)
    }

    private func sanitizeDomain(_ domain: String?) -> String? {
        guard var clean = domain?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !clean.isEmpty else {
            return nil
        }
        clean = clean
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "www.", with: "")
        if let slash = clean.firstIndex(of: "/") {
            clean = String(clean[..<slash])
        }
        return clean.contains(".") ? clean : nil
    }

    private func normalizedTokens(_ name: String) -> [String] {
        let stopWords: Set<String> = ["bank", "supermarket", "store", "limited", "pakistan", "pk", "the"]
        let raw = name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        let meaningful = raw.filter { !stopWords.contains($0) }
        return meaningful.isEmpty ? raw : meaningful
    }
}
