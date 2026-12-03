import SwiftUI
import UIKit

/// What a page loads before it can show its content (`PagePreparer`).
@MainActor
protocol PreparedPage: AnyObject {
    /// Its content is in (the page can open complete).
    var isReady: Bool { get }
}

/// Opening a page whose content loads: its data starts at the press, and
/// the page opens once it's in — or after `wait` at the latest, then with
/// placeholders the content takes over as it arrives. One press, one page:
/// a second press while one waits does nothing.
@MainActor
final class PagePreparer {
    static let shared = PagePreparer()
    /// About the transition's own length: cached data is in well before.
    static let wait: Duration = .milliseconds(350)
    private var pages: [String: PreparedPage] = [:]
    /// The page just pressed, for the push's still to wait on.
    private var opening: (page: PreparedPage, deadline: ContinuousClock.Instant)?

    /// `page`, already loading, is kept for the page under `key`; the
    /// page is pushed at once (it builds under the still while the data
    /// comes, `PageFade.push`).
    func open(_ key: String, _ page: PreparedPage, push: @escaping () -> Void) {
        guard !PageFade.shared.busy else { return }
        pages[key] = page
        opening = (page, ContinuousClock.now + Self.wait)
        push()
        opening = nil
    }

    func takeOpening() -> (page: PreparedPage, deadline: ContinuousClock.Instant)? {
        defer { opening = nil }
        return opening
    }

    /// What the page's press prepared (nil: opened otherwise — the page
    /// loads by itself).
    func take<Page: PreparedPage>(_ key: String) -> Page? {
        pages.removeValue(forKey: key) as? Page
    }
}

/// Step ⑤/⑥ of the loading plan (docs/LOADING-PLAN.md): a background queue
/// that gets what Details needs ready BEFORE the press — around focus first,
/// then the rows top to bottom. Never in the way:
/// - it waits until focus has stopped moving (`settle`) — nothing starts
///   during a scroll or a swap;
/// - 3 jobs at a time, each a few small requests or a decode off the main
///   thread; nothing while the player is up;
/// - a cap per launch (`cap` titles that needed the network);
/// - decoded near focus only (the focused title and its neighbours); further
///   out only to disk.
/// Three depths per title, each done at most once per launch:
/// - record: the episode list / meta, TMDB details, backdrop and logo to disk;
/// - pictures: + the backdrop decoded at the stage's size, the logo, colours;
/// - full (after a rest of `restTime` on it): + the season extras, the
///   blurred backdrop, the first episode stills to disk.
@MainActor
final class TitlePreloader {
    static let shared = TitlePreloader()

    enum Depth: Int, Comparable {
        case record, pictures, full
        static func < (a: Depth, b: Depth) -> Bool { a.rawValue < b.rawValue }
    }

    struct Context {
        let addonManager: AddonManager
        let mdb: MDBListSettings
        let progress: ProgressStore
        let watched: WatchedStore
    }

    /// Set by Home (its stores); nothing runs before.
    var context: Context?

    /// Focus still for this long: the queue starts.
    static let settle: Double = 0.35
    /// Resting on a title this long: it's warmed fully.
    static let restTime: Double = 0.5
    /// Titles per launch that went to the network.
    static let cap = PerformanceProfile.isLowPower ? 120 : 250
    /// Rows top to bottom: this many titles of each.
    static let perRow = 6

    private var done: [String: Depth] = [:]
    private var settleTask: Task<Void, Never>?
    private var restTask: Task<Void, Never>?
    private var batchedRows = Set<String>()
    private(set) var networkTitles = 0
    private var stats = (jobs: 0, disk: 0, net: 0, ms: 0.0)

    /// Focus moved to `index` in row `row` of `rows` (Home's rows engine).
    func focused(rows: [HomeRow], row: Int, index: Int) {
        guard rows.indices.contains(row), rows[row].items.indices.contains(index) else { return }
        CueRows.Memory.shared.focused(row: rows[row].id, item: rows[row].items[index], index: index)
        guard context != nil else { return }
        settleTask?.cancel()
        restTask?.cancel()
        let item = rows[row].items[index]
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.settle))
            guard !Task.isCancelled, let self else { return }
            TitlePictures.shared.focused(item)
            self.plan(rows: rows, row: row, index: index)
        }
        if Self.wanted(item) {
            restTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.restTime))
                guard !Task.isCancelled, let self else { return }
                LoadQueue.shared.add([self.job(item, .full, order: -1)])
            }
        }
    }

    /// Titles only (not episodes, folders, people).
    private static func wanted(_ item: MetaItem) -> Bool { item.type == "movie" || item.type == "series" }

    /// The order, from where focus is: the title and its neighbours (decoded),
    /// a little further along the row and the next row (records), then the
    /// rows top to bottom (records). Replaces what was waiting — in the
    /// queue's focus band, behind what the next press reaches (`LoadQueue`).
    private func plan(rows: [HomeRow], row: Int, index: Int) {
        var list: [(MetaItem, Depth)] = []
        let items = rows[row].items
        func add(_ r: Int, _ i: Int, _ depth: Depth) {
            guard rows.indices.contains(r), rows[r].items.indices.contains(i) else { return }
            list.append((rows[r].items[i], depth))
        }
        add(row, index, .pictures)
        for offset in [1, -1] { add(row, index + offset, .pictures) }
        for offset in [2, 3, -2, 4, -3] { add(row, index + offset, .record) }
        for i in 0..<4 { add(row + 1, i, .record) }
        for r in rows.indices where r != row {
            for i in 0..<min(Self.perRow, rows[r].items.count) { add(r, i, .record) }
        }
        for i in items.indices.prefix(Self.perRow) { add(row, i, .record) }
        let jobs = list.filter { item, depth in
            Self.wanted(item) && done[item.id].map { $0 < depth } ?? true
        }.enumerated().map { index, entry in job(entry.0, entry.1, order: 200 + index) }
        batchRatings(rows)
        LoadQueue.shared.replace(source: "details", with: jobs)
    }

    /// The ratings of every title on the rows: one MDBList batch (200 a
    /// request) per new set of rows.
    private func batchRatings(_ rows: [HomeRow]) {
        guard let context else { return }
        let key = rows.map(\.id).joined(separator: ",")
        guard batchedRows.insert(key).inserted else { return }
        let items = rows.flatMap(\.items).filter(Self.wanted)
        Task.detached(priority: .utility) { await MDBListService.prefetch(items, settings: context.mdb) }
    }

    /// A Home title's Details data and pictures on disk (`.record`), for the
    /// launch: every Home title, no `cap` (Home's ~465 passed the 250 and
    /// the rest waited on the network when opened).
    func launchJob(_ item: MetaItem, band: LoadQueue.Band, order: Int) -> LoadQueue.Job? {
        guard Self.wanted(item) else { return nil }
        return job(item, .record, order: order, band: band, capped: false)
    }

    func resetForProfileSwitch() {
        settleTask?.cancel()
        restTask?.cancel()
        done.removeAll()
        batchedRows.removeAll()
        networkTitles = 0
        LoadQueue.shared.replace(source: "details", with: [])
        LoadQueue.shared.replace(source: "deep", with: [])
    }

    /// One title to `depth`, as a queue job (once per launch per depth;
    /// past `cap` titles from the network, records no more — browsing's).
    private func job(_ item: MetaItem, _ depth: Depth, order: Int,
                     band: LoadQueue.Band = .focus, capped: Bool = true) -> LoadQueue.Job {
        let source = band == .focus ? "details" : (band == .deep ? "deep" : "launch")
        return LoadQueue.Job(key: "details:\(item.id):\(depth)", kind: "details", lane: .data, band: band,
                             order: order, source: source) { [weak self] in
            guard let self else { return }
            if let had = self.done[item.id], had >= depth { return }
            let first = self.done[item.id] == nil
            if capped, first, self.networkTitles >= Self.cap, depth < .pictures { return }
            self.done[item.id] = depth
            let t = CACurrentMediaTime()
            let net = await self.warm(item, depth: depth, first: first)
            self.note(item, depth: depth, net: net, ms: (CACurrentMediaTime() - t) * 1000)
        }
    }

    private func note(_ item: MetaItem, depth: Depth, net: Bool, ms: Double) {
        stats.jobs += 1
        if net { stats.net += 1; networkTitles += 1 } else { stats.disk += 1 }
        stats.ms += ms
        PlayerProbe.event("preload", String(format: "%@ %@ %.0f ms%@ · total %d (meta on disk %d, from network %d of %d)",
                                            "\(depth)", item.name, ms, net ? " (meta from network)" : "",
                                            stats.jobs, stats.disk, stats.net, Self.cap))
    }

    /// One title to `depth`. True when something came from the network.
    private func warm(_ item: MetaItem, depth: Depth, first: Bool) async -> Bool {
        guard let context else { return false }
        var net = false
        // The record (cheap when it's on disk: read, no request).
        let onDisk: Bool
        if let addon = context.addonManager.metaAddons(for: item.type, id: item.id).first {
            onDisk = await StremioAPI.warmMeta(addon: addon, type: item.type, id: item.id)
        } else { onDisk = false }
        let meta = await SeriesEpisodes.fullMeta(for: item, addonManager: context.addonManager)
        if !onDisk { net = true }
        if TMDBService.hasAPIKey, first {
            _ = await TMDBService.detail(imdbID: meta.id, type: meta.type)
        }
        // The pictures on disk: the record's and the card's, if different.
        let backdrops = Array(Set([meta.background ?? meta.poster, item.background ?? item.poster].compactMap { $0 }))
        let logo = meta.logo ?? item.logo
        if depth == .record {
            for url in backdrops { _ = await ImageCache.shared.fetchToDisk(url) }
            if let logo { _ = await ImageCache.shared.fetchToDisk(logo) }
            return net
        }
        // Decoded: the one picture Details opens on (TMDB's backdrop, else
        // the card's — `TitlePictures`), at the screen's size. (The add-on's
        // full-screen too was a second large decode Details rarely showed.)
        if let page = await TitlePictures.shared.picture(for: item) ?? item.background ?? item.poster {
            await PicturePreloader.shared.load(.init(page, PictureSize.screen))
        }
        await PicturePreloader.shared.load(.init(logo, PictureSize.logo))
        guard depth == .full else { return net }
        _ = await BlurredBackdrop.image(for: meta.background ?? meta.poster)
        // A show: the season extras Details opens with (Play's season and
        // the ones either side, as the row asks: `seasonsNearRow`) and the
        // stills around Play's episode.
        guard meta.isSeries else { return net }
        let order = SeriesEpisodes.inPlayOrder(meta)
        let target = SeriesEpisodes.playTarget(meta.id, in: order, progress: context.progress, watched: context.watched)
        if TMDBService.hasAPIKey {
            let id = meta.id, type = meta.type
            let seasons = meta.seasons.sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
            let at = target?.season.flatMap { seasons.firstIndex(of: $0) } ?? 0
            let near = seasons.isEmpty ? [] : Array(seasons[max(0, at - 1)...min(seasons.count - 1, at + 1)])
            await withTaskGroup(of: Void.self) { group in
                for season in near {
                    group.addTask { _ = await TMDBService.seasonEpisodes(imdbID: id, type: type, season: season) }
                }
            }
        }
        if let target, let at = order.firstIndex(where: { $0.id == target.id }) {
            let around = order[max(0, at - 1)..<min(order.count, at + 5)]
            var extras: [Int: [Int: TMDBService.EpisodeExtra]] = [:]
            for season in Set(around.map { $0.season ?? 0 }) {
                let found = await TMDBService.seasonEpisodes(imdbID: meta.id, type: meta.type, season: season,
                                                             videos: meta.videos ?? [])
                if !found.isEmpty { extras[season] = found }
            }
            for episode in around {
                if let url = EpisodePicture.pick(episode, extras: extras, backdrop: nil) {
                    _ = await ImageCache.shared.fetchToDisk(url)
                }
            }
        }
        return net
    }
}
