import Foundation
import UIKit
import Vision

extension TMDBService {
    // MARK: - ID mapping

    /// TMDB id -> IMDb id is a PERMANENT mapping, so it is worth keeping across
    /// launches. In memory only, every relaunch re-resolved every id from
    /// scratch — and this sits in front of first paint on a collection page.
    static let imdbDiskCache = DiskCache<String>(name: "tmdb-imdb-ids")
    private static let imdbDiskTTL: TimeInterval = 90 * 24 * 60 * 60
    /// Two folders containing the same title fired two simultaneous lookups,
    /// because the in-memory cache is only written once a response lands.
    private actor IMDbCoalescer {
        private var inFlight: [String: Task<String?, Never>] = [:]

        func resolve(_ key: String, _ work: @Sendable @escaping () async -> String?) async -> String? {
            if let existing = inFlight[key] { return await existing.value }
            let task = Task { await work() }
            inFlight[key] = task
            let value = await task.value
            inFlight[key] = nil
            return value
        }
    }
    private static let imdbCoalescer = IMDbCoalescer()

    /// Map a TMDB id to an IMDB tt id via /external_ids. Cached; nil on failure.
    static func imdbID(tmdbID: Int, isMovie: Bool) async -> String? {
        let cacheKey = "\(isMovie ? "m" : "t"):\(tmdbID)"
        if let hit = cachedIMDB(cacheKey) { return hit.isEmpty ? nil : hit }
        if let stored = await imdbDiskCache.value(for: cacheKey, ttl: imdbDiskTTL) {
            storeIMDB(stored, for: cacheKey)
            return stored.isEmpty ? nil : stored
        }
        let path = isMovie ? "/movie/\(tmdbID)/external_ids" : "/tv/\(tmdbID)/external_ids"
        struct ExternalIDs: Decodable { let imdb_id: String? }
        // Coalesced on the cache key so concurrent callers share one round trip.
        // "TMDB says there is no IMDb id" and "the request failed" are NOT
        // the same answer. Storing "" for a 429/offline/timeout pinned the
        // title to its `tmdb:` id for 90 days across relaunches — no streams,
        // no sync matching, and nothing ever retried it. Only a response that
        // arrived may write the negative entry.
        // nil = the request failed (cache nothing); "" = TMDB answered and
        // the title has no IMDb id (a real negative, cached).
        let outcome: String? = await imdbCoalescer.resolve(cacheKey) {
            guard let ids = try? await get(path) as ExternalIDs else { return nil }
            return ids.imdb_id ?? ""
        }
        guard let imdb = outcome else { return nil }
        storeIMDB(imdb, for: cacheKey)
        await imdbDiskCache.store(imdb, for: cacheKey)
        return imdb.isEmpty ? nil : imdb
    }

    /// Resolve an IMDb `tt…` id through TMDB. This is a fallback for newer or
    /// upcoming titles that Cinemeta can miss, preventing saved/synced rows from
    /// displaying only the raw IMDb id.
    static func metaItem(imdbID: String, type: String) async -> MetaItem? {
        guard imdbID.hasPrefix("tt") else { return nil }
        struct FindResponse: Decodable {
            struct Movie: Decodable {
                let id: Int
                let title: String?
                let poster_path: String?
                let backdrop_path: String?
                let overview: String?
                let release_date: String?
                let vote_average: Double?
            }
            struct TV: Decodable {
                let id: Int
                let name: String?
                let poster_path: String?
                let backdrop_path: String?
                let overview: String?
                let first_air_date: String?
                let vote_average: Double?
            }
            let movie_results: [Movie]?
            let tv_results: [TV]?
        }
        guard let body: FindResponse = try? await get(
            "/find/\(imdbID)",
            query: ["external_source": "imdb_id"]
        ) else { return nil }

        let preferredType = type.lowercased()
        if ["series", "tv", "show", "tvshow"].contains(preferredType), let show = body.tv_results?.first, let name = show.name, !name.isEmpty {
            return MetaItem(
                id: imdbID,
                type: "series",
                name: name,
                poster: imageURL(show.poster_path, size: "w500") ?? imageURL(show.backdrop_path, size: "w780"),
                background: imageURL(show.backdrop_path, size: "original"),
                logo: nil,
                description: show.overview,
                releaseInfo: show.first_air_date.map { String($0.prefix(4)) },
                genres: nil
            )
        }
        if let movie = body.movie_results?.first, let title = movie.title, !title.isEmpty {
            return MetaItem(
                id: imdbID,
                type: "movie",
                name: title,
                poster: imageURL(movie.poster_path, size: "w500") ?? imageURL(movie.backdrop_path, size: "w780"),
                background: imageURL(movie.backdrop_path, size: "original"),
                logo: nil,
                description: movie.overview,
                releaseInfo: movie.release_date.map { String($0.prefix(4)) },
                genres: nil
            )
        }
        if let show = body.tv_results?.first, let name = show.name, !name.isEmpty {
            return MetaItem(
                id: imdbID,
                type: "series",
                name: name,
                poster: imageURL(show.poster_path, size: "w500") ?? imageURL(show.backdrop_path, size: "w780"),
                background: imageURL(show.backdrop_path, size: "original"),
                logo: nil,
                description: show.overview,
                releaseInfo: show.first_air_date.map { String($0.prefix(4)) },
                genres: nil
            )
        }
        return nil
    }
}
