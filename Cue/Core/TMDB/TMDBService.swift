import Foundation
import UIKit
import Vision

/// Thin TMDB v3 client. The API key is the VIEWER's own — entered in
/// Settings → Integrations → TMDB and pushed here by `TMDBSettingsStore`.
/// There is no shared app key: keys are free, per-account, and rate-limited
/// per key, so one embedded key throttled everybody at once. With no key set
/// every request fails fast with `.missingKey` and the features that depend on
/// TMDB simply stay empty. Used to resolve TMDB collection sources into
/// MetaItems and to map TMDB ids to IMDB ids so those items flow through the
/// existing Cinemeta detail/stream pipeline.
enum TMDBService {
    /// The viewer's TMDB v3 key. Read by every request on whatever task it
    /// runs and written by the settings store on main, so it is lock-guarded
    /// exactly like `preferredLanguage` below.
    private static let keyLock = NSLock()
    nonisolated(unsafe) private static var apiKeyStorage = ""
    static var apiKey: String {
        get { keyLock.lock(); defer { keyLock.unlock() }; return apiKeyStorage }
        set { keyLock.lock(); defer { keyLock.unlock() }; apiKeyStorage = newValue }
    }

    /// Whether TMDB can be called at all. Callers that want to skip work
    /// entirely (rather than eat a thrown `.missingKey`) check this first.
    static var hasAPIKey: Bool { !apiKey.isEmpty }
    private static let base = "https://api.themoviedb.org/3"
    private static let imageBase = "https://image.tmdb.org/t/p"

    /// Plain "yyyy-MM-dd" for TMDB's date-range discover params. Fixed UTC/
    /// POSIX locale so it never reflects the device's calendar/locale.
    static let isoDateOnly: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .useProtocolCachePolicy
        // Memory side tier-scaled: 16 MB of cached response bodies held in
        // RAM is real money on the 2 GB box; the disk side is cheap.
        config.urlCache = URLCache(
            memoryCapacity: PerformanceProfile.isLowPower ? (4 << 20)
                : PerformanceProfile.isMidPower ? (8 << 20) : (16 << 20),
            diskCapacity: 128 << 20)
        return URLSession(configuration: config)
    }()

    // Cache TMDB→IMDB id lookups so repeated collection loads stay cheap.
    // Guarded by `cacheLock` — these caches are read/written from many
    // concurrent `Task`s (catalog rows map items in parallel), and a plain
    // Swift Dictionary is not thread-safe (concurrent mutation → EXC_BAD_ACCESS).
    static let cacheLock = NSLock()
    private static var imdbCache: [String: String] = [:]
    private static var seasonEpisodeCache: [String: [Int: EpisodeExtra]] = [:]
    private static var episodeCastCache: [String: [CastMember]] = [:]

    /// Per-dictionary entry ceilings. These caches used to grow unbounded for
    /// the process lifetime; the two fat ones (season episode maps with
    /// overview text + still paths, episode cast lists) accumulate low MBs
    /// over a long couch session on a 2 GB box. When one hits its cap, half
    /// of it is dropped (arbitrary half — the entries are cheap to refetch),
    /// the same policy StremioResponseCache uses. The id maps are tiny per
    /// row and capped loosely.
    static let idCacheLimit = 4096
    private static let fatCacheLimit = 256
    static func capped<K, V>(_ dict: inout [K: V], limit: Int) {
        guard dict.count > limit else { return }
        for key in Array(dict.keys.prefix(dict.count - limit / 2)) {
            dict.removeValue(forKey: key)
        }
    }

    /// Emptied on memory warning — each entry is one cheap request away.
    static let cachePurgeObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification,
        object: nil, queue: .main
    ) { _ in
        cacheLock.lock(); defer { cacheLock.unlock() }
        seasonEpisodeCache.removeAll()
        episodeCastCache.removeAll()
        trailerKeyCache.removeAll()
        brandWorkCache.removeAll()
        relatedEntityCache.removeAll()
        // The id maps stay: a few bytes per row, and they save the paired
        // find/rating round trips that make collection loads cheap.
    }

    static func cachedIMDB(_ key: String) -> String? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return imdbCache[key]
    }
    static func storeIMDB(_ value: String, for key: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        capped(&imdbCache, limit: idCacheLimit)
        imdbCache[key] = value
    }
    static func cachedSeasonEpisodes(_ key: String) -> [Int: EpisodeExtra]? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return seasonEpisodeCache[key]
    }
    static func storeSeasonEpisodes(_ value: [Int: EpisodeExtra], for key: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        _ = cachePurgeObserver
        capped(&seasonEpisodeCache, limit: fatCacheLimit)
        seasonEpisodeCache[key] = value
    }
    static func cachedFind(_ key: String) -> (Int, Bool)? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return findCache[key]
    }
    static func storeFind(_ value: (Int, Bool), for key: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        capped(&findCache, limit: idCacheLimit)
        findCache[key] = value
    }

    enum TMDBError: LocalizedError {
        case badResponse(Int)
        case missing
        case badPath(String)
        case missingKey
        var errorDescription: String? {
            switch self {
            case .badResponse(let code): return "TMDB returned HTTP \(code)"
            case .missing: return "TMDB item not found"
            case .badPath(let path): return "TMDB request path is not a valid URL: \(path)"
            case .missingKey: return "No TMDB API key — add yours in Settings → Integrations → TMDB"
            }
        }
    }

    /// Preferred content language (ISO-639-1), kept in sync with the TMDB
    /// language setting so EVERY request is localized — not just the calls
    /// that happened to thread a `language:` argument. Set once at launch and
    /// on change by TMDBSettingsStore.
    /// Read by every TMDB request on whatever task it runs, written by the
    /// settings store on main — guarded, so a language change can never tear a
    /// concurrent read.
    private static let languageLock = NSLock()
    nonisolated(unsafe) private static var preferredLanguageStorage = "en"
    static var preferredLanguage: String {
        get { languageLock.lock(); defer { languageLock.unlock() }; return preferredLanguageStorage }
        set { languageLock.lock(); defer { languageLock.unlock() }; preferredLanguageStorage = newValue }
    }

    /// Same timing shell as `StremioAPI.get`, and for the same reason: every
    /// TMDB call in the app comes through here, so one wrapper answers which
    /// enrichment was slow or missing without a probe per endpoint. `path`
    /// alone is logged — the query carries the API key.
    static func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        let done = AppProbe.begin("data", "tmdb " + path)
        do {
            let value: T = try await fetch(path, query: query)
            done("ok")
            return value
        } catch {
            done("FAILED")
            AppProbe.warn("tmdb", "\(path) — \(error)")
            throw error
        }
    }

    private static func fetch<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await fetchData(path, query: query))
    }

    // MARK: Stale-while-revalidate (docs/LOADING-PLAN.md §2)

    /// A request answered from DISK when it can be: what's there is returned
    /// at once — and, older than `fresh(value)`, fetched again in the
    /// background for next time (the screen keeps what it has; TMDB data
    /// changes slowly). Kept up to `keep`. One request per question: callers
    /// asking at the same time share it.
    static func cachedGet<T: Decodable>(
        _ path: String, query: [String: String] = [:],
        fresh: @escaping (T) -> TimeInterval, keep: TimeInterval
    ) async throws -> T {
        let key = cacheKey(path, query)
        if let (data, age) = await RawCache.tmdb.read(key, keep: keep),
           let value = try? JSONDecoder().decode(T.self, from: data) {
            if age > fresh(value) {
                Task.detached(priority: .utility) { _ = try? await shared(key, path, query) }
            }
            return value
        }
        return try JSONDecoder().decode(T.self, from: try await shared(key, path, query))
    }

    /// The request behind a cache key — one at a time per key — written to
    /// disk when it comes back.
    private static func shared(_ key: String, _ path: String, _ query: [String: String]) async throws -> Data {
        // (Looked up and started in one step: two callers never both start it.)
        let task: Task<Data, Error> = inFlightLock.withLock {
            if let running = inFlight[key] { return running }
            let task = Task<Data, Error> {
                defer { inFlightLock.withLock { inFlight[key] = nil } }
                let done = AppProbe.begin("data", "tmdb " + path)
                do {
                    let data = try await fetchData(path, query: query)
                    await RawCache.tmdb.write(key, data)
                    done("ok")
                    return data
                } catch {
                    done("FAILED")
                    throw error
                }
            }
            inFlight[key] = task
            return task
        }
        return try await task.value
    }
    static let day: TimeInterval = 24 * 60 * 60
    private static let inFlightLock = NSLock()
    nonisolated(unsafe) private static var inFlight: [String: Task<Data, Error>] = [:]

    /// The request as a key: path, the parameters in a FIXED order, the
    /// language the request goes out in.
    private static func cacheKey(_ path: String, _ query: [String: String]) -> String {
        let lang = query["language"] ?? preferredLanguage
        let items = query.filter { $0.key != "language" }.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        return "\(path)?\(items)#\(lang)"
    }

    private static func fetchData(_ path: String, query: [String: String] = [:]) async throws -> Data {
        // No key, no request. Every TMDB v3 endpoint needs one, and firing
        // them anyway would just spend the network on guaranteed 401s.
        let key = apiKey
        guard !key.isEmpty else { throw TMDBError.missingKey }
        // `path` embeds ids that come from add-ons, Trakt and synced rows (e.g.
        // /find/<imdbID>) and URLComponents(string:) is strict — an id carrying
        // a space or any other illegal character made this force-unwrap TRAP,
        // taking the app down over one bad row. Escape what we can, then fail as
        // an ordinary error rather than crashing.
        guard var comps = URLComponents(string: base + path)
            ?? path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
                .flatMap({ URLComponents(string: base + $0) })
        else { throw TMDBError.badPath(path) }
        var items = [URLQueryItem(name: "api_key", value: key)]
        // Localize any request that didn't specify a language explicitly.
        if query["language"] == nil, preferredLanguage != "en" {
            items.append(URLQueryItem(name: "language", value: preferredLanguage))
        }
        // In a FIXED order: a Dictionary's changes per launch, which made the
        // same request a different URL every time — the HTTP cache missed.
        items += query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        comps.queryItems = items
        guard let url = comps.url else { throw TMDBError.badPath(path) }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // TMDB's rate limit (a 429) and a connection dropped under load are
        // a wait, not an answer: asked again, `retries` times, after TMDB's
        // Retry-After (at most 4 s) or a growing pause. (A title lookup that
        // failed here lost the title from every row.)
        for attempt in 0... {
            do {
                if !servedFromCache(request) { try await TMDBPace.shared.wait() }
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else {
                    return data
                }
                guard http.statusCode == 429, attempt < retries else { throw TMDBError.badResponse(http.statusCode) }
                let after = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)
                try await Task.sleep(for: .seconds(min(after ?? 0.5 * Double(attempt + 1), 4)))
            } catch let error as URLError where error.code == .networkConnectionLost && attempt < retries {
                try await Task.sleep(for: .seconds(0.5 * Double(attempt + 1)))
            }
        }
        throw TMDBError.missing
    }

    /// A rate-limited or dropped request's further tries (`fetchData`).
    private static let retries = 3

    /// Whether the HTTP cache answers the request without the network (a
    /// stored response still inside its max-age): it costs TMDB nothing,
    /// so it doesn't wait for a slot (the launch reads the rows' lists so).
    private static func servedFromCache(_ request: URLRequest) -> Bool {
        guard let cached = session.configuration.urlCache?.cachedResponse(for: request),
              let http = cached.response as? HTTPURLResponse,
              let control = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased(),
              !control.contains("no-cache"), !control.contains("no-store"),
              let maxAge = control.split(separator: ",")
                  .map({ $0.trimmingCharacters(in: .whitespaces) })
                  .first(where: { $0.hasPrefix("max-age=") })
                  .flatMap({ Double($0.dropFirst("max-age=".count)) }),
              let dated = http.value(forHTTPHeaderField: "Date").flatMap(httpDate.date(from:))
        else { return false }
        let age = (http.value(forHTTPHeaderField: "Age").flatMap(Double.init) ?? 0) + Date().timeIntervalSince(dated)
        return age < maxAge
    }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    /// Whether TMDB takes the key; nil when TMDB couldn't be reached.
    static func check(apiKey candidate: String) async -> Bool? {
        let key = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, var comps = URLComponents(string: base + "/configuration")
        else { return false }
        comps.queryItems = [URLQueryItem(name: "api_key", value: key)]
        guard let url = comps.url,
              let (_, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse else { return nil }
        return (200..<300).contains(http.statusCode)
    }

    static func imageURL(_ path: String?, size: String) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return "\(imageBase)/\(size)\(path)"
    }

    /// Upgrade a stored TMDB image URL (…/t/p/w500/…) to full-resolution
    /// `original`, so brand logos render crisp on a big TV. Non-TMDB URLs (and
    /// already-`original` ones) pass through untouched.
    static func originalSize(_ urlString: String?) -> String? {
        guard let urlString, urlString.contains("image.tmdb.org") else { return urlString }
        return urlString.replacingOccurrences(
            of: "/t/p/w[0-9]+/", with: "/t/p/original/", options: .regularExpression)
    }
}


/// Every request to TMDB's API waits for a slot: at most `limit` in any
/// second, however many parts of the app ask at once (TMDB allows about
/// 40 a second per address; over it, 429s). A sliding window, not a steady
/// drip: a burst goes out at once up to the limit, the rest as the
/// window's oldest slots pass. Retries take a slot too.
actor TMDBPace {
    static let shared = TMDBPace()
    static let limit = 35

    /// The last `limit` slots handed out, in order: a new one comes a
    /// second after the oldest of them at the earliest.
    private var slots: [ContinuousClock.Instant] = []
    private var waitsLogged = ContinuousClock.Instant.now - .seconds(60)

    func wait() async throws {
        let now = ContinuousClock.now
        let slot = slots.count >= Self.limit ? max(now, slots[0] + .seconds(1)) : now
        slots.append(slot)
        if slots.count > Self.limit { slots.removeFirst() }
        guard slot > now else { return }
        if slot - now > .milliseconds(500), now - waitsLogged > .seconds(10) {
            waitsLogged = now
            AppProbe.warn("tmdb", "pace: waiting \(slot - now) for a slot (\(Self.limit)/s)")
        }
        try await Task.sleep(until: slot, clock: .continuous)
    }
}
