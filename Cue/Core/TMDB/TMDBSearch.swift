import Foundation
import UIKit
import Vision

extension TMDBService {
    // MARK: - Search (studios, people)

    struct CompanySearchResult: Identifiable, Hashable {
        let id: Int
        let name: String
        let logoURL: String?
    }

    /// TMDB has no company-name matching in `/search/company` beyond substring,
    /// but that's exactly what the editor needs to let a user find "Marvel" etc.
    static func searchCompanies(_ query: String) async -> [CompanySearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        struct Response: Decodable {
            struct Item: Decodable { let id: Int; let name: String; let logo_path: String? }
            let results: [Item]
        }
        guard let body: Response = try? await get("/search/company", query: ["query": trimmed]) else { return [] }
        return body.results.prefix(20).map {
            CompanySearchResult(id: $0.id, name: $0.name, logoURL: imageURL($0.logo_path, size: "w300"))
        }
    }

    struct PersonSearchResult: Identifiable, Hashable {
        let id: Int
        let name: String
        let profileURL: String?
        let knownFor: String?
        /// TMDB's popularity, and the votes of their best-known title (for
        /// Search's own order).
        var popularity: Double = 0
        var knownForVotes: Int = 0
    }

    static func searchPeople(_ query: String) async -> [PersonSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        struct Response: Decodable {
            struct Item: Decodable {
                let id: Int; let name: String; let profile_path: String?
                let known_for_department: String?
                let popularity: Double?
                struct Title: Decodable { let vote_count: Int? }
                let known_for: [Title]?
            }
            let results: [Item]
        }
        guard let body: Response = try? await get("/search/person", query: ["query": trimmed]) else { return [] }
        return body.results.prefix(20).map {
            PersonSearchResult(id: $0.id, name: $0.name,
                               profileURL: imageURL($0.profile_path, size: "w300"),
                               knownFor: $0.known_for_department,
                               popularity: $0.popularity ?? 0,
                               knownForVotes: $0.known_for?.compactMap(\.vote_count).max() ?? 0)
        }
    }

    /// A title's picture for the billboard, Details and Today's Pick: TMDB's
    /// main backdrop, the original file — the large rows' cards' too, so a
    /// card opens into the same picture. (Tried: the best of it and two
    /// text-free ones by faces and light: it ignored resolution and picked a
    /// 1280 px one at times, blurry at 4K; one of several at random looked
    /// bad too often.) nil: none, or not asked (no key, an id TMDB can't
    /// map, the request failed).
    static func backdrop(id: String, type: String) async -> String? {
        guard hasAPIKey, let (tmdbID, isMovie) = await resolveTMDBID(from: id, type: type) else { return nil }
        struct Response: Decodable { let backdrop_path: String? }
        let path = (isMovie ? "/movie/" : "/tv/") + "\(tmdbID)"
        guard let body: Response = try? await cachedGet(path, query: [:], fresh: { _ in 7 * day }, keep: 60 * day),
              let file = body.backdrop_path
        else { return nil }
        return imageURL(file, size: "original")
    }

    // MARK: - TMDB lists as titles

    /// A TMDB entity flattened to the fields we need before IMDB resolution.
    /// `Sendable` so `mapToMetaItems` can hand items to `boundedConcurrentMap`.
    struct TMDBRawItem: Sendable {
        let tmdbID: Int
        let isMovie: Bool
        let name: String
        let poster: String?
        let background: String?
        let description: String?
        let releaseInfo: String?
        let rating: Double?
        var genres: [String]? = nil
        /// TMDB's vote count, where the order needs it (Search's best-known
        /// titles).
        var votes: Int = 0
    }

    /// TMDB's genre id→name lists are small and effectively fixed — hardcoded
    /// here instead of an extra `/genre/movie|tv/list` round-trip per resolve.
    static let movieGenres: [Int: String] = [
        28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime",
        99: "Documentary", 18: "Drama", 10751: "Family", 14: "Fantasy", 36: "History",
        27: "Horror", 10402: "Music", 9648: "Mystery", 10749: "Romance",
        878: "Science Fiction", 10770: "TV Movie", 53: "Thriller", 10752: "War", 37: "Western",
    ]
    static let tvGenres: [Int: String] = [
        10759: "Action & Adventure", 16: "Animation", 35: "Comedy", 80: "Crime",
        99: "Documentary", 18: "Drama", 10751: "Family", 10762: "Kids", 9648: "Mystery",
        10763: "News", 10764: "Reality", 10765: "Sci-Fi & Fantasy", 10766: "Soap",
        10767: "Talk", 10768: "War & Politics", 37: "Western",
    ]

    /// TMDB's genre ids as names, on its side's list (nil for none).
    static func genreNames(_ ids: [Int]?, isMovie: Bool) -> [String]? {
        let names = (ids ?? []).compactMap { isMovie ? movieGenres[$0] : tvGenres[$0] }
        return names.isEmpty ? nil : names
    }

    /// Concurrency window for the `/external_ids` resolves in `mapToMetaItems`.
    /// Higher than the addon sweep limits on purpose: these are tiny JSON
    /// responses (and, after the first pass over a folder, mostly cache hits),
    /// so the peak-memory argument behind `AddonSweepLimits` barely applies.
    ///
    /// Widened because this sits IN FRONT OF FIRST PAINT: a 60-item collection
    /// page at a window of 12 is five sequential round-trip rounds before a
    /// single poster appears. These are tiny responses and mostly cache hits
    /// after the first pass, so the window is the only thing setting the wait.
    static var imdbResolveWindow: Int { PerformanceProfile.isLowPower ? 12 : 24 }

    /// How many recommendations get an IMDb id resolved up front. The row is
    /// horizontally scrolling and this many comfortably fills it.
    static let moreLikeThisResolveCap = 12

    static func mapToMetaItems(_ raw: [TMDBRawItem]) async -> [MetaItem] {
        // Resolve EVERY item's IMDb id, not just `raw.prefix(40)`. The task
        // group resolved 40 but the mapping ran over the whole array, so item
        // 41 onward silently kept a `tmdb:` id — and a `tmdb:` id is a
        // different animal everywhere downstream (Trakt id mapping, addon
        // selection, Cinemeta meta lookups all key on `tt…`), so the tail of a
        // big company/network/genre folder behaved unlike its head.
        //
        // Bounded rather than unbounded: `boundedConcurrentMap` keeps at most
        // `imdbResolveWindow` requests in flight and returns results in input
        // order, so a 500-item folder resolves fully without firing 500
        // simultaneous URLSession requests at a 2 GB Apple TV. "" = unresolved
        // (a plain `String` avoids the double-optional the generic result would
        // otherwise carry).
        let resolvedIDs = await boundedConcurrentMap(raw, limit: imdbResolveWindow) { item in
            await imdbID(tmdbID: item.tmdbID, isMovie: item.isMovie) ?? ""
        }
        // Deduplicate on the FINAL id. Dedup upstream is by TMDB id, but the id
        // is then REWRITTEN to the resolved `tt…`, and two TMDB records can map
        // to one IMDb title (duplicate entries; a movie + tv pair in
        // `browseCompany`, which concatenates both discover calls). Two
        // MetaItems with the same id inside a SwiftUI `ForEach` take the tvOS
        // focus engine down, and several callers feed this straight into one —
        // so it has to happen here, where every caller is covered.
        var seenIDs = Set<String>()
        var mapped: [MetaItem] = []
        mapped.reserveCapacity(raw.count)
        for (index, item) in raw.enumerated() {
            let resolved = index < resolvedIDs.count ? resolvedIDs[index] : ""
            let id = resolved.isEmpty ? "tmdb:\(item.tmdbID)" : resolved
            guard seenIDs.insert(id).inserted else { continue }
            mapped.append(MetaItem(
                id: id,
                type: item.isMovie ? "movie" : "series",
                name: item.name,
                poster: item.poster,
                background: item.background,
                // (The logo as the add-ons' catalogs have it — by IMDb id.)
                logo: id.hasPrefix("tt") ? "https://images.metahub.space/logo/medium/\(id)/img" : nil,
                description: item.description,
                releaseInfo: item.releaseInfo,
                genres: item.genres
            ))
        }
        return mapped
    }

    // MARK: - Endpoint helpers

    static func resolveCollection(id: Int?, language: String) async throws -> [TMDBRawItem] {
        guard let id else { throw TMDBError.missing }
        struct CollectionResponse: Decodable { let parts: [Part]? }
        struct Part: Decodable {
            let id: Int; let title: String?
            let poster_path: String?; let backdrop_path: String?
            let overview: String?; let release_date: String?; let vote_average: Double?
        }
        let body: CollectionResponse = try await get("/collection/\(id)", query: ["language": language])
        // In release order (TMDB's isn't); parts with no date yet last.
        // Without any picture (a blank card): left out.
        let parts = (body.parts ?? []).sorted {
            ($0.release_date.flatMap { $0.isEmpty ? nil : $0 } ?? "9999") < ($1.release_date.flatMap { $0.isEmpty ? nil : $0 } ?? "9999")
        }
        return parts.compactMap { part in
            guard let title = part.title, !title.isEmpty else { return nil }
            guard part.poster_path != nil || part.backdrop_path != nil else { return nil }
            return TMDBRawItem(
                tmdbID: part.id, isMovie: true, name: title,
                poster: imageURL(part.poster_path, size: "w500") ?? imageURL(part.backdrop_path, size: "w780"),
                background: imageURL(part.backdrop_path, size: "original"),
                description: part.overview,
                releaseInfo: part.release_date.map { String($0.prefix(4)) },
                rating: part.vote_average
            )
        }
    }
}
