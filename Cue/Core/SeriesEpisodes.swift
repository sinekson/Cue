import Foundation
import os

/// A SERIES' EPISODE LIST — one source for the whole app: the add-on's
/// (what the Episodes page shows and playback uses), TMDB's only when no
/// add-on has one. Counts and "latest episode" come from it too, so the
/// facts line ("3 Seasons"), the billboard ("S3 E7") and the Episodes page
/// agree. (TMDB numbers some shows differently — many anime as one long
/// season — which is what made them disagree.)
@MainActor
enum SeriesEpisodes {
    /// The title with its episode list: the first meta add-on that has one,
    /// else TMDB's. Movies and titles nobody knows come back as they were.
    ///
    /// Asks every meta add-on that could serve the id, not just the first:
    /// a series from a catalog-only add-on can come back from the first with
    /// a name and NO episodes. Capped at four — a dozen meta add-ons shouldn't
    /// mean a dozen serial round trips on a title none of them can serve.
    /// `revalidateAfter`: what's on disk is still returned at once, but
    /// older than this it's asked again in the background (Details of an
    /// airing show — `StremioAPI.meta`).
    ///
    /// `findParts` (Details): look for the IMDb titles TMDB counts in the
    /// show (`ShowParts`); those already found join its list everywhere.
    static func fullMeta(for item: MetaItem, addonManager: AddonManager,
                         revalidateAfter: TimeInterval? = nil, findParts: Bool = false) async -> MetaItem {
        var meta = await lookUp(item, addonManager: addonManager, revalidateAfter: revalidateAfter)
        // The genres the title came with: Cue's (`Genres`, TMDB's or an
        // anime's AniList's), not the add-on's (Cinemeta's are IMDb's three,
        // alphabetical: Spice and Wolf's facts line read "Adventure").
        if let genres = item.genres, !genres.isEmpty, meta.genres != genres {
            meta = MetaItem(
                id: meta.id, type: meta.type, name: meta.name,
                poster: meta.poster, background: meta.background, logo: meta.logo,
                description: meta.description, releaseInfo: meta.releaseInfo,
                imdbRating: meta.imdbRating, runtime: meta.runtime,
                genres: genres, cast: meta.cast, videos: meta.videos)
        }
        if meta.isSeries, meta.id.hasPrefix("tt"), !(meta.videos ?? []).isEmpty,
           let addon = addonManager.metaAddons(for: meta.type, id: meta.id).first {
            if findParts, ShowParts.needsLook(meta.id) { await lookForParts(meta, addon: addon) }
            meta = await withParts(meta, addon: addon)
        }
        if meta.isSeries, !(meta.videos ?? []).isEmpty { known[meta.id] = meta }
        return meta
    }

    /// Series whose episode list has been looked up this run, for what has to
    /// answer at once (a hold menu's "Mark Series as Unwatched").
    private(set) static var known: [String: MetaItem] = [:]

    private static func lookUp(_ item: MetaItem, addonManager: AddonManager,
                               revalidateAfter: TimeInterval?) async -> MetaItem {
        var best: MetaItem?
        for addon in addonManager.metaAddons(for: item.type, id: item.id).prefix(4) {
            guard let full = try? await StremioAPI.meta(addon: addon, type: item.type, id: item.id,
                                                        revalidateAfter: revalidateAfter)
            else { continue }
            if best == nil { best = full }
            // A movie has nothing more to find; a series is only done when it
            // has an episode list.
            guard item.isSeries else { break }
            if !(full.videos ?? []).isEmpty { best = full; break }
        }
        let meta = best ?? item
        // Still no episodes: TMDB knows the structure of essentially every
        // series.
        guard meta.isSeries, (meta.videos ?? []).isEmpty, TMDBService.hasAPIKey else { return meta }
        let episodes = await TMDBService.episodes(for: meta.id, type: meta.type)
        guard !episodes.isEmpty else { return meta }
        return MetaItem(
            id: meta.id, type: meta.type, name: meta.name,
            poster: meta.poster, background: meta.background, logo: meta.logo,
            description: meta.description, releaseInfo: meta.releaseInfo,
            imdbRating: meta.imdbRating, runtime: meta.runtime,
            genres: meta.genres, cast: meta.cast, videos: episodes
        )
    }

    /// The show's list with its parts' seasons after its own (`ShowParts`):
    /// each episode keeps its own id (what the add-ons are asked by), its
    /// season numbered on (Thousand-Year Blood War's 1 is Bleach's 17).
    private static func withParts(_ meta: MetaItem, addon: InstalledAddon) async -> MetaItem {
        let parts = ShowParts.parts(of: meta.id)
        guard !parts.isEmpty else { return meta }
        var videos = meta.videos ?? []
        for part in parts {
            guard let full = try? await StremioAPI.meta(addon: addon, type: "series", id: part.part) else { continue }
            for video in full.videos ?? [] {
                guard let season = video.season, season > 0 else { continue }
                videos.append(MetaVideo(id: video.id, title: video.title, season: season + part.offset,
                                        episode: video.episode, thumbnail: video.thumbnail,
                                        overview: video.overview, released: video.released))
            }
        }
        return MetaItem(
            id: meta.id, type: meta.type, name: meta.name,
            poster: meta.poster, background: meta.background, logo: meta.logo,
            description: meta.description, releaseInfo: meta.releaseInfo,
            imdbRating: meta.imdbRating, runtime: meta.runtime,
            genres: meta.genres, cast: meta.cast, videos: videos
        )
    }

    /// TMDB has a season that began after the list's last episode (60 days
    /// on: not a list a little behind): the show's other IMDb titles, by
    /// name, whose first episode aired that day (two either side: TMDB's
    /// dates are the country's, the list's UTC), and so on for a later one.
    /// Recorded either way, looked for again in a week.
    private static func lookForParts(_ meta: MetaItem, addon: InstalledAddon) async {
        let listed = (meta.videos ?? []).filter { ($0.season ?? 0) > 0 }
        guard TMDBService.hasAPIKey, let last = listed.compactMap(\.airedDate).max(),
              let tmdb = await TMDBService.resolveTMDBID(from: meta.id, type: meta.type), !tmdb.isMovie
        else { return }
        let gap: TimeInterval = 60 * 86_400
        let later = await TMDBService.seasonPremieres(tmdbID: tmdb.id).compactMap(TMDBService.localDay)
            .filter { $0 > last.addingTimeInterval(gap) }.sorted()
        guard var after = later.first else { ShowParts.record(meta.id, parts: []); return }
        struct Candidate { let id: String; let start: Date; let end: Date; let seasons: Int }
        var candidates: [Candidate] = []
        let hits = (try? await StremioAPI.search(addon: addon, type: "series", query: meta.name)) ?? []
        for hit in hits.prefix(8) where hit.id.hasPrefix("tt") && hit.id != meta.id {
            guard let full = try? await StremioAPI.meta(addon: addon, type: "series", id: hit.id) else { continue }
            let episodes = (full.videos ?? []).filter { ($0.season ?? 0) > 0 }
            let dates = episodes.compactMap(\.airedDate)
            guard let start = dates.min(), let end = dates.max(),
                  let seasons = episodes.compactMap(\.season).max() else { continue }
            candidates.append(Candidate(id: hit.id, start: start, end: end, seasons: seasons))
        }
        var parts: [ShowParts.Part] = []
        var offset = listed.compactMap(\.season).max() ?? 0
        while let found = candidates.first(where: { abs($0.start.timeIntervalSince(after)) <= 2 * 86_400 }) {
            parts.append(ShowParts.Part(host: meta.id, part: found.id, offset: offset))
            offset += found.seasons
            candidates.removeAll { $0.id == found.id }
            guard let next = later.first(where: { $0 > found.end.addingTimeInterval(gap) }) else { break }
            after = next
        }
        AppProbe.data("parts \(meta.id): " + (parts.isEmpty ? "none" : parts.map { "\($0.part) +\($0.offset)" }
            .joined(separator: ", ")))
        ShowParts.record(meta.id, parts: parts)
    }

    /// Every episode in playback order, season by season (as Details' row).
    nonisolated static func inPlayOrder(_ meta: MetaItem) -> [MetaVideo] {
        meta.playbackSeasons.flatMap { meta.episodesIncludingLinkedSpecials(season: $0) }
    }

    /// What a show goes on with, one rule for Continue Watching's card and
    /// Details' Play (2026-11-29; three copies of it disagreed): the episode
    /// you're in the middle of — the unfinished one touched most recently —
    /// unless an episode at or after it was watched since (you moved past
    /// it); else the episode after the furthest watched (rewatching an older
    /// one doesn't send you back), aired or airing within two weeks; none
    /// watched, the first. Caught up: nil (a season skipped behind the
    /// furthest doesn't count).
    enum UpNext: Equatable {
        case resume(MetaVideo, WatchProgress)
        case start(MetaVideo)

        var episode: MetaVideo {
            switch self { case .resume(let episode, _), .start(let episode): episode }
        }
    }

    /// `rows`: the show's progress rows; `watchedAt`: when an episode
    /// (season, number) was marked watched, nil if never.
    nonisolated static func upNext(in all: [MetaVideo], rows: [WatchProgress],
                                   watchedAt: (Int, Int?) -> Date?) -> UpNext? {
        guard !all.isEmpty else { return nil }
        var index: [SeasonEpisode: Int] = [:]
        for (i, episode) in all.enumerated() {
            guard let season = episode.season, let number = episode.episode else { continue }
            let point = SeasonEpisode(season: season, episode: number)
            if index[point] == nil { index[point] = i }
        }
        var latest: (index: Int, row: WatchProgress)?
        for row in rows where row.positionSeconds > 0 && !row.isFinished {
            guard let season = row.season, let number = row.episode,
                  let i = index[SeasonEpisode(season: season, episode: number)] else { continue }
            if let current = latest, (current.row.updatedAt, current.row.id) >= (row.updatedAt, row.id) { continue }
            latest = (i, row)
        }
        if let latest {
            let movedPast = all[latest.index...].contains { episode in
                watchedAt(episode.season ?? 0, episode.episode).map { $0 > latest.row.updatedAt } ?? false
            }
            if !movedPast { return .resume(all[latest.index], latest.row) }
        }
        let isWatched = { (episode: MetaVideo) in watchedAt(episode.season ?? 0, episode.episode) != nil }
        if let furthest = all.lastIndex(where: isWatched) {
            return all[(furthest + 1)...].first(where: \.isNextUpCandidate).map(UpNext.start)
        }
        return all.first { $0.isNextUpCandidate }.map(UpNext.start)
    }

    /// The episode Play starts on a show (Details' Play, a card's menu):
    /// `upNext`, else (caught up) the first, to watch again.
    static func playTarget(_ showID: String, in all: [MetaVideo], progress: ProgressStore,
                           watched: WatchedStore) -> MetaVideo? {
        let rows = progress.items.values.filter { $0.metaID == showID }
        let next = upNext(in: all, rows: Array(rows)) { season, episode in
            watched.items[WatchedItem.key(contentID: showID, season: season, episode: episode)]?.watchedAt
        }
        return next?.episode ?? all.first
    }

    /// Seasons and episodes, specials (season 0) never counted.
    static func size(of meta: MetaItem) -> TMDBService.ShowSize? {
        let episodes = (meta.videos ?? []).filter { ($0.season ?? 0) > 0 }
        guard !episodes.isEmpty else { return nil }
        return TMDBService.ShowSize(seasons: meta.regularSeasons.count, episodes: episodes.count)
    }

    /// The latest episode that has aired (specials left out).
    static func latestAired(in meta: MetaItem) -> (episode: MetaVideo, aired: Date)? {
        let now = Date()
        return (meta.videos ?? [])
            .filter { ($0.season ?? 0) > 0 }
            .compactMap { video in video.airedDate.map { (video, $0) } }
            .filter { $0.1 <= now }
            .max { $0.1 < $1.1 }
            .map { (episode: $0.0, aired: $0.1) }
    }
}

/// A SHOW TMDB BUNDLES FROM SEVERAL IMDb TITLES (Bleach: IMDb's tt0434665,
/// seasons 1–16, and Thousand-Year Blood War, tt14986406, its own 1–4;
/// TMDB's one Bleach). In Cue the show is TMDB's one title: the part's
/// seasons follow the host's in its episode list (Bleach S17–S20), and
/// every store keeps that numbering. Its episodes play by their own ids
/// (`tt14986406:1:1`: the add-ons know no Bleach S17), and the Nuvio sync
/// sends and takes them as the part's own (its id, its seasons): what the
/// other Nuvio apps know (`own`, `shown`). Found from Details
/// (`SeriesEpisodes.lookForParts`), kept on the device.
enum ShowParts {
    struct Part: Codable, Sendable, Equatable {
        let host: String
        let part: String
        /// The part's season s is the host's s + offset.
        let offset: Int
    }

    private struct Saved: Codable, Sendable {
        var parts: [Part] = []
        /// When each show was last looked at.
        var checked: [String: Date] = [:]
    }

    /// A part found: the stores take their marks over (`liftParts`).
    static let changed = Notification.Name("cue.showPartsChanged")
    private static let state = OSAllocatedUnfairLock<Saved>(initialState: read())
    private static var file: URL { KeptFiles.url("show-parts.json") }

    static func parts(of host: String) -> [Part] {
        state.withLock { $0.parts.filter { $0.host == host }.sorted { $0.offset < $1.offset } }
    }

    /// The show's numbering → the part's own: (Bleach, 17) → (TYBW, 1).
    /// nil: the show's own season (or no part).
    static func own(_ id: String, season: Int?) -> (id: String, season: Int)? {
        guard let season, season > 0 else { return nil }
        return state.withLock { saved in
            saved.parts.filter { $0.host == id && season > $0.offset }.max { $0.offset < $1.offset }
                .map { ($0.part, season - $0.offset) }
        }
    }

    /// The part's own → the show's numbering: (TYBW, 1) → (Bleach, 17).
    static func shown(_ id: String, season: Int?) -> (id: String, season: Int)? {
        guard let season, season > 0 else { return nil }
        return state.withLock { saved in
            saved.parts.first { $0.part == id }.map { ($0.host, season + $0.offset) }
        }
    }

    /// An episode's id from the show's numbering ("tt14986406:1:1" for
    /// Bleach S17:E1): what the add-ons are asked by.
    static func videoID(_ show: String, season: Int, episode: Int) -> String {
        if let own = own(show, season: season) { return "\(own.id):\(own.season):\(episode)" }
        return "\(show):\(season):\(episode)"
    }

    static func needsLook(_ host: String) -> Bool {
        let at = state.withLock { $0.checked[host] }
        return at.map { Date().timeIntervalSince($0) > 7 * 86_400 } ?? true
    }

    static func record(_ host: String, parts: [Part]) {
        let (saved, added) = state.withLock { saved -> (Saved, Bool) in
            let before = saved.parts.filter { $0.host == host }
            saved.parts.removeAll { $0.host == host }
            saved.parts += parts
            saved.checked[host] = Date()
            return (saved, before != parts)
        }
        if let data = try? JSONEncoder().encode(saved) {
            try? FileManager.default.createDirectory(at: KeptFiles.folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        if added { Task { @MainActor in NotificationCenter.default.post(name: changed, object: nil) } }
    }

    private static func read() -> Saved {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }
}

extension WatchedItem {
    /// As the Nuvio sync has it: a part's episode under its own id and season.
    var own: WatchedItem {
        guard let own = ShowParts.own(contentID, season: season) else { return self }
        return WatchedItem(contentID: own.id, contentType: contentType, title: title, season: own.season,
                           episode: episode, watchedAt: watchedAt)
    }
    /// As Cue keeps it: in the show's numbering.
    var shown: WatchedItem {
        guard let shown = ShowParts.shown(contentID, season: season) else { return self }
        return WatchedItem(contentID: shown.id, contentType: contentType, title: title, season: shown.season,
                           episode: episode, watchedAt: watchedAt)
    }
}

extension WatchProgress {
    /// As the Nuvio sync has it (see `WatchedItem.own`).
    var own: WatchProgress {
        guard let own = ShowParts.own(metaID, season: season) else { return self }
        return moved(to: own.id, season: own.season)
    }
    /// As Cue keeps it.
    var shown: WatchProgress {
        guard let shown = ShowParts.shown(metaID, season: season) else { return self }
        return moved(to: shown.id, season: shown.season)
    }
    private func moved(to metaID: String, season: Int) -> WatchProgress {
        var row = WatchProgress(
            id: id, metaID: metaID, type: type, name: name, poster: poster, background: background, logo: logo,
            season: season, episode: episode, episodeTitle: episodeTitle, episodeThumbnail: episodeThumbnail,
            positionSeconds: positionSeconds, durationSeconds: durationSeconds, streamURL: streamURL,
            streamSignature: streamSignature, updatedAt: updatedAt, syncSource: syncSource,
            newEpisodeCount: newEpisodeCount)
        row.airsAt = airsAt
        return row
    }
}
