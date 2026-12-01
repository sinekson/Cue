import Foundation
import UIKit
import Vision

// MARK: - Billboard picks (see `BillboardPicks`)

extension TMDBService {
    /// TMDB's recommendations for a title ("Because you watched …"), as titles
    /// with IMDb ids. Light: just the list, not the full detail call.
    static func recommendations(imdbID: String, type: String, limit: Int = 6) async -> [MetaItem] {
        guard let (tmdbID, isMovie) = await resolveTMDBID(from: imdbID, type: type) else { return [] }
        let path = isMovie ? "/movie/\(tmdbID)/recommendations" : "/tv/\(tmdbID)/recommendations"
        guard let body: PickList = try? await get(path, query: ["language": preferredLanguage]) else { return [] }
        return await mapToMetaItems(body.raw(defaultMovie: isMovie, limit: limit))
    }

    /// What's trending today, films and series together.
    static func trending(limit: Int = 15) async -> [MetaItem] {
        guard let body: PickList = try? await get("/trending/all/day",
                                                  query: ["language": preferredLanguage]) else { return [] }
        return await mapToMetaItems(body.raw(defaultMovie: true, limit: limit))
    }

    /// What's trending this week, as kinds: each title's side, genres (by
    /// name) and original language. Discover's popular starting points.
    struct TrendingKind: Sendable {
        let isMovie: Bool
        let genres: [String]
        let language: String?
    }

    static func trendingKinds() async -> [TrendingKind] {
        var kinds: [TrendingKind] = []
        for page in 1...3 {
            guard let body: PickList = try? await get("/trending/all/week",
                                                      query: ["language": preferredLanguage, "page": String(page)])
            else { break }
            for result in body.results ?? [] {
                let isMovie: Bool
                switch result.media_type {
                case "movie": isMovie = true
                case "tv": isMovie = false
                default: continue
                }
                let genres = (result.genre_ids ?? []).compactMap { isMovie ? movieGenres[$0] : tvGenres[$0] }
                kinds.append(TrendingKind(isMovie: isMovie, genres: genres, language: result.original_language))
            }
        }
        return kinds
    }

    /// How well known a title is (TMDB's votes and popularity): Search's
    /// order.
    struct SearchFame: Sendable {
        let name: String
        let originalName: String?
        let year: Int?
        let isMovie: Bool
        let popularity: Double
        let votes: Int

        /// One number: votes (lasting fame) and popularity (right now),
        /// both on a log scale.
        var score: Double { log1p(Double(votes)) + log1p(popularity) }
    }

    /// One title from TMDB's search.
    struct SearchHit: Sendable {
        let raw: TMDBRawItem
        let fame: SearchFame
    }

    /// TMDB's films and series for a search — two requests side by side
    /// (one page each): Search's suggestions, order and results. Empty
    /// without a key.
    static func search(_ query: String) async -> [SearchHit] {
        guard hasAPIKey else { return [] }
        struct Page: Decodable {
            struct Result: Decodable {
                let id: Int
                let title: String?
                let name: String?
                let original_title: String?
                let original_name: String?
                let release_date: String?
                let first_air_date: String?
                let poster_path: String?
                let backdrop_path: String?
                let overview: String?
                let vote_average: Double?
                let popularity: Double?
                let vote_count: Int?
            }
            let results: [Result]?
        }
        func search(_ kind: String) async -> [SearchHit] {
            let isMovie = kind == "movie"
            guard let page: Page = try? await get("/search/\(kind)", query: ["query": query, "language": preferredLanguage])
            else { return [] }
            return (page.results ?? []).compactMap { result in
                guard let name = result.title ?? result.name, !name.isEmpty else { return nil }
                let date = result.release_date ?? result.first_air_date
                let year = date.flatMap { Int($0.prefix(4)) }
                let raw = TMDBRawItem(
                    tmdbID: result.id, isMovie: isMovie, name: name,
                    poster: imageURL(result.poster_path, size: "w500"),
                    background: imageURL(result.backdrop_path, size: "w1280"),
                    description: result.overview, releaseInfo: year.map(String.init),
                    rating: result.vote_average.flatMap { $0 > 0 ? $0 : nil })
                return SearchHit(raw: raw, fame: SearchFame(
                    name: name, originalName: result.original_title ?? result.original_name, year: year,
                    isMovie: isMovie, popularity: result.popularity ?? 0, votes: result.vote_count ?? 0))
            }
        }
        async let movies = search("movie")
        async let series = search("tv")
        return await movies + series
    }

    /// TMDB's combined search (films, series, people — one list, its own
    /// order): Search's Top Results. Titles by their IMDb ids (none, or no
    /// picture: left out), people as `person:<id>` cards (no photo: left
    /// out) — in TMDB's order.
    static func searchMulti(_ query: String) async -> [MetaItem] {
        guard hasAPIKey else { return [] }
        struct Page: Decodable {
            struct Result: Decodable, Sendable {
                let id: Int
                let media_type: String?
                let title: String?
                let name: String?
                let release_date: String?
                let first_air_date: String?
                let poster_path: String?
                let backdrop_path: String?
                let profile_path: String?
                let overview: String?
                let vote_average: Double?
                let known_for_department: String?
            }
            let results: [Result]?
        }
        guard let page: Page = try? await get("/search/multi", query: ["query": query, "language": preferredLanguage])
        else { return [] }
        let results = (page.results ?? []).filter { ["movie", "tv", "person"].contains($0.media_type ?? "") }
        let ids = await boundedConcurrentMap(results, limit: imdbResolveWindow) { result in
            result.media_type == "person" ? "" : await imdbID(tmdbID: result.id, isMovie: result.media_type == "movie") ?? ""
        }
        var seen = Set<String>()
        return results.indices.compactMap { index -> MetaItem? in
            let result = results[index]
            guard let name = result.title ?? result.name, !name.isEmpty else { return nil }
            if result.media_type == "person" {
                guard let photo = imageURL(result.profile_path, size: "w300") else { return nil }
                return MetaItem(id: "person:\(result.id)", type: "person", name: name, poster: photo,
                                background: nil, releaseInfo: result.known_for_department)
            }
            let id = ids[index]
            let poster = imageURL(result.poster_path, size: "w500")
            let background = imageURL(result.backdrop_path, size: "w1280")
            guard id.hasPrefix("tt"), poster != nil || background != nil, seen.insert(id).inserted else { return nil }
            return MetaItem(id: id, type: result.media_type == "movie" ? "movie" : "series", name: name,
                            poster: poster, background: background,
                            logo: "https://images.metahub.space/logo/medium/\(id)/img",
                            description: result.overview,
                            releaseInfo: (result.release_date ?? result.first_air_date).map { String($0.prefix(4)) })
        }
    }

    /// Search's titles, playable: by their IMDb ids (what the stream
    /// add-ons take) — those without one, or without any picture, left out.
    static func playable(_ hits: [SearchHit]) async -> [MetaItem] {
        let pictured = hits.map(\.raw).filter { $0.poster != nil || $0.background != nil }
        return await mapToMetaItems(pictured).filter { $0.id.hasPrefix("tt") }
    }

    /// A TMDB result list (recommendations, trending).
    struct PickList: Decodable {
        struct Result: Decodable {
            let id: Int
            let title: String?
            let name: String?
            let media_type: String?
            let poster_path: String?
            let backdrop_path: String?
            let overview: String?
            let release_date: String?
            let first_air_date: String?
            let vote_average: Double?
            let genre_ids: [Int]?
            let original_language: String?
        }
        let results: [Result]?

        /// Films and series only (trending also lists people), up to `limit`.
        func raw(defaultMovie: Bool, limit: Int) -> [TMDBRawItem] {
            (results ?? []).compactMap { result -> TMDBRawItem? in
                let isMovie: Bool
                switch result.media_type {
                case "movie": isMovie = true
                case "tv": isMovie = false
                case nil: isMovie = defaultMovie
                default: return nil
                }
                guard let name = isMovie ? result.title : result.name, !name.isEmpty else { return nil }
                let date = isMovie ? result.release_date : result.first_air_date
                let genres = (result.genre_ids ?? []).compactMap { isMovie ? movieGenres[$0] : tvGenres[$0] }
                return TMDBRawItem(
                    tmdbID: result.id, isMovie: isMovie, name: name,
                    poster: imageURL(result.poster_path, size: "w500"),
                    background: imageURL(result.backdrop_path, size: "original"),
                    description: result.overview,
                    releaseInfo: date.map { String($0.prefix(4)) },
                    rating: result.vote_average,
                    genres: genres.isEmpty ? nil : genres
                )
            }
            .prefix(limit)
            .map { $0 }
        }
    }

}
