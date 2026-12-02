import UIKit

// The prompts over the bar: Skip (IntroDB's spans) and the next episode.

extension PlayerController {
    enum Prompt: Equatable {
        case skip(String, to: Double)
        case next

        /// Skip goes this long before what it skips ends: by then there's
        /// nothing left to save.
        static let skipGoneSeconds: Double = 3

        /// The prompt for this moment: the next episode once it's found
        /// (`nextFound`) and its time has come; else Skip, inside recap, intro,
        /// or (no next episode found or being looked for) the credits.
        static func wanted(at time: Double, duration: Double, ended: Bool, segments: PlayerSegments?,
                           nextFound: Bool, nextSearching: Bool) -> Prompt? {
            let gone = time + skipGoneSeconds
            if nextFound, ended || time >= NextUp.startsAt(duration: duration, segments: segments) {
                return .next
            }
            if let recap = segments?.recap, recap.contains(time), recap.contains(gone) {
                return .skip("Skip Recap", to: recap.upperBound)
            }
            if let intro = segments?.intro, intro.contains(time), intro.contains(gone) {
                return .skip("Skip Intro", to: intro.upperBound)
            }
            if !nextFound, !nextSearching, let outro = segments?.outro,
               outro.contains(time), outro.contains(gone) {
                return .skip("Skip Credits", to: outro.upperBound)
            }
            return nil
        }
    }
}

/// The episode after this one: its link looked for a minute before its card
/// comes up (the same release first), with the picture Details shows for it.
@MainActor
final class NextUp {
    /// Its link is looked for this much before it comes up.
    static let searchSeconds: Double = 60
    /// Between the end of the file and the next episode playing by itself.
    static let countdown: TimeInterval = 5

    private(set) var found: PlayLauncher.NextEpisode?
    private(set) var picture: UIImage?
    private var searched = false
    private var task: Task<Void, Never>?

    var isSearching: Bool { task != nil }

    /// Where the next episode comes up: the outro, else two minutes before the end.
    nonisolated static func startsAt(duration: Double, segments: PlayerSegments?) -> Double {
        WatchProgress.finishPoint(duration: duration, outro: segments?.outro?.lowerBound, episode: true)
    }

    /// Once a minute before its time: the next episode and its link.
    func searchIfDue(after meta: MetaItem, _ video: MetaVideo, current: StreamEntry,
                     position: Double, duration: Double, segments: PlayerSegments?) {
        guard !searched, duration > 0,
              position >= Self.startsAt(duration: duration, segments: segments) - Self.searchSeconds else { return }
        searched = true
        task = Task { [weak self] in
            let next = await PlayLauncher.shared.next(after: meta, video, current: current)
            // The episode's picture as Details shows it (`EpisodePicture`).
            var picture: UIImage?
            if let next, let season = next.video.season, let episode = next.video.episode,
               let address = await EpisodePictures.shared.picture(
                   metaID: next.meta.id, type: next.meta.type, season: season, episode: episode,
                   thumbnail: next.video.thumbnail, backdrop: next.meta.background) {
                picture = await Self.picture(address)
            }
            guard !Task.isCancelled, let self else { return }
            self.found = next
            self.picture = picture
            self.task = nil
        }
    }

    /// A new episode playing, or the player closing: nothing found, nothing looked for.
    func reset() {
        task?.cancel()
        task = nil
        found = nil
        picture = nil
        searched = false
    }

    private static func picture(_ address: String) async -> UIImage? {
        guard let url = URL(string: address),
              let data = try? await ImageCache.shared.download(url) else { return nil }
        return ImageCache.decodeDownsampled(data)
    }
}

/// What IntroDB knows of an episode or film: community timings, by IMDb id.
struct PlayerSegments {
    var recap: Range<Double>?
    var intro: Range<Double>?
    var outro: Range<Double>?

    static func fetch(meta: MetaItem, video: MetaVideo?) async -> PlayerSegments? {
        var resolved = ((video?.id ?? meta.id).firstMatch(of: /tt\d{6,}/) ?? meta.id.firstMatch(of: /tt\d{6,}/))
            .map { String($0.output) }
        if resolved == nil, meta.id.hasPrefix("tmdb:"), let number = Int(meta.id.dropFirst("tmdb:".count)) {
            resolved = await TMDBService.imdbID(tmdbID: number, isMovie: !meta.isSeries)
        }
        guard let id = resolved,
              var parts = URLComponents(string: "https://api.introdb.app/segments") else { return nil }
        parts.queryItems = [URLQueryItem(name: "imdb_id", value: id)]
        if let video {
            guard let season = video.season, let episode = video.episode else { return nil }
            parts.queryItems? += [URLQueryItem(name: "season", value: String(season)),
                                  URLQueryItem(name: "episode", value: String(episode))]
        } else {
            parts.queryItems?.append(URLQueryItem(name: "is_movie", value: "true"))
        }
        guard let url = parts.url,
              let (data, reply) = try? await URLSession.shared.data(from: url),
              (reply as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return PlayerSegments(recap: span(json["recap"]), intro: span(json["intro"]), outro: span(json["outro"]))
    }

    private static func span(_ value: Any?) -> Range<Double>? {
        guard let segment = value as? [String: Any],
              let start = seconds(segment["start_sec"]), let end = seconds(segment["end_sec"]),
              start < end else { return nil }
        return start..<end
    }

    /// A number, or "mm:ss".
    private static func seconds(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        guard let text = value as? String else { return nil }
        return text.split(separator: ":").reduce(0.0 as Double?) { total, part in
            guard let total, let part = Double(part) else { return nil }
            return total * 60 + part
        }
    }
}
