import Foundation
import UIKit
import Vision

// MARK: - Upcoming's dates

extension TMDBService {
    /// A show's episodes around now, with their air dates: the seasons of
    /// its last aired and next episode (Upcoming).
    static func airDates(tmdbID: Int) async -> [(season: Int, episode: Int, date: String)] {
        struct Ref: Decodable { let season_number: Int? }
        struct Show: Decodable { let last_episode_to_air: Ref?; let next_episode_to_air: Ref? }
        struct Season: Decodable {
            struct Episode: Decodable { let episode_number: Int?; let air_date: String? }
            let episodes: [Episode]?
        }
        guard let show: Show = try? await cachedGet("/tv/\(tmdbID)", fresh: { _ in 12 * 60 * 60 }, keep: 7 * day)
        else { return [] }
        let seasons = Set([show.last_episode_to_air?.season_number, show.next_episode_to_air?.season_number]
            .compactMap { $0 }.filter { $0 > 0 })
        var out: [(season: Int, episode: Int, date: String)] = []
        for season in seasons.sorted() {
            guard let body: Season = try? await cachedGet("/tv/\(tmdbID)/season/\(season)",
                                                          fresh: { _ in 12 * 60 * 60 }, keep: 7 * day)
            else { continue }
            for episode in body.episodes ?? [] {
                guard let number = episode.episode_number, let date = episode.air_date, !date.isEmpty else { continue }
                out.append((season, number, date))
            }
        }
        return out
    }

    /// TMDB's "2026-11-20" as that day here (a calendar day, not a moment).
    /// Read as three numbers: a `DateFormatter` reloaded its locale's data
    /// on every parse (~1 ms each; Upcoming's calendar blocked the main
    /// thread 161 ms).
    static func localDay(_ text: String) -> Date? {
        let parts = text.prefix(10).split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// A film's release dates in a country: in cinemas (TMDB's theatrical,
    /// 2 and 3) and streaming (digital, 4).
    static func releases(tmdbID: Int, region: String) async -> (cinemas: Date?, streaming: Date?) {
        struct Body: Decodable {
            struct Country: Decodable {
                struct Release: Decodable { let release_date: String?; let type: Int? }
                let iso_3166_1: String
                let release_dates: [Release]
            }
            let results: [Country]
        }
        guard let body: Body = try? await cachedGet("/movie/\(tmdbID)/release_dates",
                                                    fresh: { _ in day }, keep: 14 * day),
              let country = body.results.first(where: { $0.iso_3166_1 == region }) else { return (nil, nil) }
        func first(_ types: Set<Int>) -> Date? {
            country.release_dates.filter { types.contains($0.type ?? 0) }
                .compactMap { $0.release_date.flatMap { localDay(String($0.prefix(10))) } }.min()
        }
        return (first([2, 3]), first([4]))
    }
}

// MARK: - A show's season premieres

extension TMDBService {
    /// The first air dates ("2026-10-04") of a show's numbered seasons:
    /// Discover's season word keeps a show only if one falls in it. The
    /// show's record as the trailers read it (a day fresh, a month kept).
    static func seasonPremieres(tmdbID: Int) async -> [String] {
        struct Seasons: Decodable {
            struct Season: Decodable { let season_number: Int?; let air_date: String? }
            let seasons: [Season]?
        }
        let day: TimeInterval = 24 * 60 * 60
        let list: Seasons? = try? await cachedGet("/tv/\(tmdbID)", fresh: { _ in day }, keep: 30 * day)
        return (list?.seasons ?? []).filter { ($0.season_number ?? 0) > 0 }.compactMap(\.air_date)
            .filter { !$0.isEmpty }
    }
}
