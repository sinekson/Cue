import Foundation
import UIKit
import Vision

extension TMDBService {
    /// TMDB's "2026-11-20" as that day here (a calendar day, not a moment).
    static func localDay(_ text: String) -> Date? {
        let parts = text.prefix(10).split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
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
