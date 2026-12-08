import Foundation
import CryptoKit
import UIKit

/// Coalesces concurrent identical requests: if the same key is already being
/// fetched, later callers await the SAME task instead of firing their own
/// network round-trip. Ported from the Android app's `inFlight*` maps in
/// MetaRepositoryImpl — without it, a Home screen (many rows) + focus-prefetch
/// + back-nav fire piles of duplicate requests for the same meta/catalog.
actor RequestCoalescer {
    private var inFlight: [String: Task<Data, Error>] = [:]

    func data(for key: String, _ work: @Sendable @escaping () async throws -> Data) async throws -> Data {
        if let existing = inFlight[key] {
            return try await existing.value
        }
        let task = Task { try await work() }
        inFlight[key] = task
        let result = await task.result
        inFlight[key] = nil
        return try result.get()
    }
}

private actor CacheMemoryRegistry {
    static let shared = CacheMemoryRegistry()
    private var cleaners: [@Sendable () async -> Void] = []

    func register(_ cleaner: @escaping @Sendable () async -> Void) {
        cleaners.append(cleaner)
    }

    func clearAll() async {
        for cleaner in cleaners { await cleaner() }
    }
}

/// A thread-safe, disk-backed TTL cache of `Codable` values keyed by string.
/// Entries survive app relaunches (JSON in Caches/), with a small in-memory
/// layer on top so repeat reads in a session don't touch disk. Reads check
/// freshness against a caller-supplied TTL. Ported from the Android app's
/// DataStore caches (StreamLinkCache / enrichment) so re-opening a title is
/// instant instead of another addon sweep or meta fetch.
actor DiskCache<Value: Codable & Sendable> {
    private struct Entry: Codable { let value: Value; let time: Date }
    private let directory: URL
    private var memory: [String: Entry] = [:]
    /// The in-RAM mirror exists only to skip repeat disk reads within a
    /// session — uncapped it grows for the app's lifetime (every catalog /
    /// meta / enrichment response ever touched stays decoded in memory).
    /// Eviction is invisible: entries re-read from disk on the next hit.
    /// Tier-scaled: the "meta" cache's values are FULL-SERIES MetaItems —
    /// among the largest payloads in the app — and 64 of them decoded in RAM
    /// is not something the 2 GB box can idle on.
    private let memoryLimit = PerformanceProfile.isLowPower ? 16
        : PerformanceProfile.isMidPower ? 32 : 64

    private func capMemory() {
        guard memory.count > memoryLimit else { return }
        // Drop the oldest half so eviction is amortized, not per-insert.
        let sorted = memory.sorted { $0.value.time < $1.value.time }
        for (key, _) in sorted.prefix(memory.count - memoryLimit / 2) {
            memory.removeValue(forKey: key)
        }
    }

    init(name: String) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("CueCache/\(name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // One-time cleanup of the pre-rebrand cache dir, so it doesn't sit
        // orphaned on disk forever (it would never be read or evicted again).
        // Off-thread: several DiskCaches init during launch, and deleting a
        // potentially large directory synchronously there would block startup.
        let legacy = base.appendingPathComponent("NuvioCache", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacy.path) {
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: legacy)
            }
        }
        Task { [weak self] in
            await CacheMemoryRegistry.shared.register { [weak self] in await self?.clearMemory() }
        }
    }

    func clearMemory() {
        memory.removeAll()
    }

    /// Fresh value for `key`, or nil if missing/stale (`ttl <= 0` disables).
    func value(for key: String, ttl: TimeInterval) -> Value? {
        guard ttl > 0 else { return nil }
        let entry: Entry?
        if let hit = memory[key] {
            entry = hit
        } else if let data = try? Data(contentsOf: fileURL(key)),
                  let decoded = try? JSONDecoder().decode(Entry.self, from: data) {
            memory[key] = decoded
            capMemory()
            entry = decoded
        } else {
            entry = nil
        }
        guard let entry else { return nil }
        guard Date().timeIntervalSince(entry.time) < ttl else {
            // Stale: evict from BOTH layers. Nothing ever unlinked these, so
            // Caches/CueCache grew for the life of the install (full-series
            // MetaItem payloads included). A fresh request repopulates it.
            memory.removeValue(forKey: key)
            try? FileManager.default.removeItem(at: fileURL(key))
            return nil
        }
        return entry.value
    }

    /// The value for `key` and its AGE, kept up to `keep` (stale-while-
    /// revalidate: the caller decides what's fresh). Older: deleted, nil.
    func entry(for key: String, keep: TimeInterval) -> (value: Value, age: TimeInterval)? {
        let entry: Entry?
        if let hit = memory[key] {
            entry = hit
        } else if let data = try? Data(contentsOf: fileURL(key)),
                  let decoded = try? JSONDecoder().decode(Entry.self, from: data) {
            memory[key] = decoded
            capMemory()
            entry = decoded
        } else {
            entry = nil
        }
        guard let entry else { return nil }
        let age = Date().timeIntervalSince(entry.time)
        guard age < keep else {
            memory.removeValue(forKey: key)
            try? FileManager.default.removeItem(at: fileURL(key))
            return nil
        }
        return (entry.value, age)
    }

    func store(_ value: Value, for key: String) {
        let entry = Entry(value: value, time: Date())
        memory[key] = entry
        capMemory()
        guard let data = try? JSONEncoder().encode(entry) else { return }
        let url = fileURL(key)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            // The directory is created ONCE, in init. Anything that removes it
            // afterwards — Settings → "Clear cache" deletes every child of the
            // cache root and recreates only the root, and tvOS may reclaim
            // Caches/ under pressure — left every store() failing silently for
            // the rest of the session: catalogs, meta and stream results all
            // stopped being cached, with no symptom but a permanently slow app
            // until relaunch. Recreate and retry once.
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private func fileURL(_ key: String) -> URL {
        let hashed = SHA256.hash(data: Data(key.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hashed).appendingPathExtension("json")
    }
}

/// RAW RESPONSES ON DISK, with their age (docs/LOADING-PLAN.md §2): the
/// bodies as they came (no re-encoding — a TMDB details body is ~44 KB), one
/// file each, the file's date as the time it was fetched. Reads hand back the
/// data AND its age: the caller decides what's fresh and what's only "still
/// usable while it refreshes" (stale-while-revalidate). Kept up to `keep`;
/// older files are deleted when met.
actor RawCache {
    static let tmdb = RawCache(name: "tmdb-raw")

    private let directory: URL
    private var memory: [String: (data: Data, time: Date)] = [:]
    private let memoryLimit = PerformanceProfile.isLowPower ? 24 : 96

    init(name: String) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("CueCache/\(name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { [weak self] in
            await CacheMemoryRegistry.shared.register { [weak self] in await self?.clearMemory() }
        }
    }

    func clearMemory() {
        memory.removeAll()
    }

    /// The body for `key` and how old it is — nil if missing or older than
    /// `keep`.
    func read(_ key: String, keep: TimeInterval) -> (data: Data, age: TimeInterval)? {
        let url = fileURL(key)
        let entry: (data: Data, time: Date)
        if let hit = memory[key] {
            entry = hit
        } else if let data = try? Data(contentsOf: url),
                  let time = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date {
            entry = (data, time)
            remember(key, entry)
        } else {
            return nil
        }
        let age = Date().timeIntervalSince(entry.time)
        guard age < keep else {
            memory.removeValue(forKey: key)
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return (entry.data, age)
    }

    func write(_ key: String, _ data: Data) {
        remember(key, (data, Date()))
        let url = fileURL(key)
        if (try? data.write(to: url, options: .atomic)) == nil {
            // (The folder removed under us — "Clear cache", tvOS reclaiming
            // Caches/: recreate once.)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private func remember(_ key: String, _ entry: (data: Data, time: Date)) {
        memory[key] = entry
        guard memory.count > memoryLimit else { return }
        for (old, _) in memory.sorted(by: { $0.value.time < $1.value.time }).prefix(memory.count - memoryLimit / 2) {
            memory.removeValue(forKey: old)
        }
    }

    private func fileURL(_ key: String) -> URL {
        let hashed = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hashed)
    }
}

/// A title's last search, for a few minutes — search, back out, search again
/// and the same list is there at once. In memory only, a fixed lifetime and
/// nothing else: after it, every search asks every add-on again (old debrid
/// links can stop working). Search Again skips it.
actor SourceListCache {
    static let shared = SourceListCache()
    static let lifetime: TimeInterval = 5 * 60

    private var lists: [String: (entries: [StreamEntry], time: Date)] = [:]

    init() {
        // The lists used to be kept on disk (and the last played link too):
        // clear what's left of them.
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        Task.detached(priority: .utility) {
            for name in ["sources", "lastlink"] {
                try? FileManager.default.removeItem(at: base.appendingPathComponent("CueCache/\(name)"))
            }
        }
    }

    /// The title's list and when it was found, if still within `lifetime`.
    func list(for id: String) -> (entries: [StreamEntry], time: Date)? {
        lists = lists.filter { Date().timeIntervalSince($0.value.time) < Self.lifetime }
        return lists[id]
    }

    func store(_ entries: [StreamEntry], for id: String) {
        lists[id] = (entries, Date())
    }
}

// MARK: - Title records

/// A card's badge (`FixedFocusBadges`): what it says and what kind it is
/// (its symbol, and which rows leave it out).
struct CardBadge: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case news, returns, finale, person, gem, acclaimed, limited, top10, taste
        /// Details' collection: the film you're on.
        case here
    }
    let kind: Kind
    let text: String
}

/// One small record per title: what its text draws besides the catalog's —
/// a series' size, the dates its status is read from, TMDB's status and
/// tagline, MDBList's ratings. A few hundred bytes each, all of them in
/// one file, read into memory at launch (`load`, under the curtain): every
/// title seen before draws its badge, ratings and season count with its
/// text, never a moment after (one small file per kind, read async, came
/// late; an expired one waited for the network). Shown as they are, then
/// asked again once a day (`maxAge`): a new answer replaces them only
/// where it differs. Pictures are not here: `ImageCache`, shared by URL.
@MainActor
final class TitleRecords {
    static let shared = TitleRecords()

    struct Record: Codable, Equatable {
        /// A series' seasons and episodes (specials left out).
        var size: TMDBService.ShowSize?
        /// The show info's episodes aired lately, by day ("2026-11-28":
        /// [season, episode]): TMDB's latest episode in the app's numbering
        /// (TMDB numbers some shows otherwise: Frieren's S2:E3 is its
        /// S1:E31), for "New episode"'s watched check.
        var recentNumbers: [String: [Int]]?
        var showAt: Date?
        /// A series' state, all TMDB's (`status`, `news`): its status
        /// ("Returning Series", "Ended", "In Production"…), last aired and
        /// next episode, each season's first day.
        var tvStatus: String?
        var lastEpisode: TMDBService.TitleFacts.EpisodeMark?
        var nextEpisode: TMDBService.TitleFacts.EpisodeMark?
        var seasonDays: [Int: Date]?
        /// An anime's franchise, AniList's (`AnimeFranchise`): a part or a
        /// sequel to come keeps it from reading as ended.
        var anime: AnimeFranchise.State?
        var animeAt: Date?
        var tagline: String?
        /// The badges' facts (`fact`), TMDB's, with the rest of its facts.
        var finale: Date?
        var finaleEndsShow: Bool?
        var limited: Bool?
        var factsAt: Date?
        /// MDBList's (nil with a date: it has none).
        var ratings: MDBListRatings?
        var ratingsAt: Date?
        /// Last asked for: unused for `forgetAfter`, dropped.
        var usedAt: Date = Date()
    }

    enum Part { case show, facts, ratings }

    static let maxAge: TimeInterval = 24 * 60 * 60
    static let forgetAfter: TimeInterval = 60 * 24 * 60 * 60

    private var records: [String: Record] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private var saveTask: Task<Void, Never>?
    private var loaded = false
    private var loadTask: Task<Void, Never>?
    /// Changed since the last save.
    private var dirty = false
    private let file: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("CueCache/title-records.json")

    private init() {
        // Saved at once when the app goes away (else every 30 s at most).
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TitleRecords.shared.saveNow() }
        }
        // (The separate caches these replace.)
        Task.detached(priority: .utility) {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            for name in ["show-sizes-v2", "series-status"] {
                try? FileManager.default.removeItem(at: base.appendingPathComponent("CueCache/\(name)"))
            }
        }
    }

    /// Trigger off-main load (non-blocking convenience).
    func load() {
        Task { await loadAsync() }
    }

    /// Read into memory off the main actor (under the launch curtain).
    func loadAsync() async {
        guard !loaded else { return }
        if let existing = loadTask { await existing.value; return }
        let url = file
        let task = Task { @MainActor [weak self] in
            let stored: [String: Record] = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: url),
                      let decoded = try? JSONDecoder().decode([String: Record].self, from: data)
                else { return [:] }
                let cutoff = Date().addingTimeInterval(-Self.forgetAfter)
                return decoded.filter { $0.value.usedAt > cutoff }
            }.value
            guard let self else { return }
            if self.records.isEmpty {
                self.records = stored
            } else {
                // Keep any fresher in-memory updates made while reading disk.
                self.records.merge(stored) { current, _ in current }
            }
            self.loaded = true
            self.loadTask = nil
        }
        loadTask = task
        await task.value
    }

    /// Everything forgotten, in memory and on disk (Settings → Storage):
    /// asked again as titles are drawn.
    func clear() {
        loadTask?.cancel()
        loadTask = nil
        loaded = true
        records = [:]
        saveTask?.cancel()
        saveTask = nil
        dirty = false
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: Reading — at once, from memory

    func size(_ item: MetaItem) -> TMDBService.ShowSize? { records[item.id]?.size }
    func tagline(_ item: MetaItem) -> String? { records[item.id]?.tagline }
    /// nil: not known yet; `.some(nil)`: known to have none.
    func ratings(_ item: MetaItem) -> MDBListRatings?? {
        guard let record = records[item.id], record.ratingsAt != nil else { return nil }
        return .some(record.ratings)
    }

    /// The latest episode aired, by TMDB (the next one, once its day has
    /// passed, though the record is from before it).
    private func latestAired(_ record: Record, now: Date) -> TMDBService.TitleFacts.EpisodeMark? {
        [record.lastEpisode, record.nextEpisode].compactMap { $0 }.filter { $0.aired <= now }
            .max { $0.aired < $1.aired }
    }

    /// A series' state, TMDB's alone (its status and its last and next
    /// episodes, from the one request for its facts):
    /// - AIRING: an episode aired within `airingWindow`, or the next is due
    ///   within it.
    /// - An anime's franchise going on (AniList's, `AnimeFranchise`):
    ///   RETURNING (a part of it to come), CONTINUES (a sequel of its own,
    ///   a film), HIATUS; over TMDB's word for it.
    /// - ENDED + the year of its last episode: ended or cancelled.
    /// - RETURNING: between seasons ("Returning Series"; "In Production",
    ///   "Planned", "Pilot" once something has aired).
    /// - None: not known yet, or nothing aired and none due (no guess from
    ///   the catalog's years: they made cards change their badge).
    func status(_ item: MetaItem) -> String? {
        guard item.isSeries, let record = records[item.id], let status = record.tvStatus else { return nil }
        let now = Date()
        let window = FixedFocusShowInfo.airingWindow
        let last = latestAired(record, now: now)
        if let last, now.timeIntervalSince(last.aired) <= window { return "AIRING" }
        if let next = record.nextEpisode, next.aired > now, next.aired.timeIntervalSince(now) <= window {
            return "AIRING"
        }
        if let airing = record.anime?.airing, airing > now, airing.timeIntervalSince(now) <= window {
            return "AIRING"
        }
        // An anime: AniList knows its franchise (a film after its last
        // season, a cour TMDB hasn't listed, a hiatus).
        if let anime = record.anime?.status { return anime }
        switch status {
        case "Ended", "Canceled":
            return last.map { "ENDED \(Calendar.current.component(.year, from: $0.aired))" } ?? "ENDED"
        case "Returning Series":
            return "RETURNING"
        default:
            return last == nil ? nil : "RETURNING"
        }
    }

    /// A card's first badge (`FixedFocusBadges`): a show's news, the first
    /// that holds — nil for films and quiet shows. TMDB's dates:
    /// - New episode: the latest aired in the last `newsWindow`, unwatched,
    ///   one of the three before it watched (in the app's numbering:
    ///   `recentNumbers`).
    /// - Season 3: the latest episode's season (not the first) began
    ///   within it.
    /// - Returns Mar 4: the next season's first day, within `returnsWithin`
    ///   (an anime's next part, AniList's, where it knows one sooner).
    func news(_ item: MetaItem) -> CardBadge? {
        guard item.isSeries, let record = records[item.id] else { return nil }
        let now = Date()
        let latest = latestAired(record, now: now)
        // The app's numbering: the show info's episode aired that day.
        let numbers: [Int]? = latest.map { latest in
            let days = [0, -1, 1].map { Self.dayKey(latest.aired.addingTimeInterval(Double($0) * 86_400)) }
            return days.lazy.compactMap { record.recentNumbers?[$0] }.first ?? [latest.season, latest.episode]
        }
        if let latest, let numbers, numbers.count == 2, let watched,
           now.timeIntervalSince(latest.aired) <= Self.newsWindow {
            let (season, episode) = (numbers[0], numbers[1])
            if !watched.isWatched(contentID: item.id, season: season, episode: episode),
               (max(1, episode - 3)..<episode).contains(where: {
                   watched.isWatched(contentID: item.id, season: season, episode: $0)
               }) {
                return CardBadge(kind: .news, text: "New episode")
            }
        }
        if let latest, let season = numbers?.first, season > 1,
           let start = record.seasonDays?[latest.season], start <= now,
           now.timeIntervalSince(start) <= Self.newsWindow {
            return CardBadge(kind: .news, text: "Season \(season)")
        }
        let latestSeason = latest?.season ?? 0
        let returns = ((record.seasonDays ?? [:]).filter { $0.key > latestSeason && $0.value > now }.map(\.value)
            + [record.nextEpisode].compactMap { $0 }.filter { $0.episode == 1 && $0.aired > now }.map(\.aired)
            + [record.anime?.next].compactMap { $0 }.filter { $0 > now }).min()
        if let returns, returns.timeIntervalSince(now) <= Self.returnsWithin {
            return CardBadge(kind: .returns, text: "Returns " + Self.newsDate.string(from: returns))
        }
        return nil
    }

    /// A day as TMDB writes it (its dates are days, read as UTC).
    private static func dayKey(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The title's facts worth a badge, in their order (the card shows the
    /// first its row doesn't already say):
    /// - Season / Series finale: aired in the last `finaleWindow`; Finale
    ///   Mar 4: the next episode, within `newsWindow`.
    /// - Hidden gem: IMDb 7.5 or more from 1,000–20,000 votes.
    /// - Acclaimed: IMDb 8 or more from 50,000 votes.
    /// - Miniseries: TMDB's Miniseries ("Limited series" read oddly).
    func facts(_ item: MetaItem) -> [CardBadge] {
        guard let record = records[item.id] else { return [] }
        var out: [CardBadge] = []
        let now = Date()
        if let finale = record.finale {
            let since = now.timeIntervalSince(finale)
            if since >= 0, since <= Self.finaleWindow {
                out.append(CardBadge(kind: .finale,
                                     text: record.finaleEndsShow == true ? "Series finale" : "Season finale"))
            } else if since < 0, -since <= Self.newsWindow {
                out.append(CardBadge(kind: .finale, text: "Finale " + Self.newsDate.string(from: finale)))
            }
        }
        if CueRows.isGem(item.id) { out.append(CardBadge(kind: .gem, text: "Hidden gem")) }
        if CueRows.isAcclaimed(item.id) { out.append(CardBadge(kind: .acclaimed, text: "Acclaimed")) }
        if record.limited == true { out.append(CardBadge(kind: .limited, text: "Miniseries")) }
        return out
    }

    static let finaleWindow: TimeInterval = 7 * 24 * 60 * 60
    /// Posted once the launch's minimum is in: the first screen's badges.
    static let badgesSettled = Notification.Name("cue.badgesSettled")

    /// Set at launch (`TitleMenu`'s): whether you've seen an episode.
    weak var watched: WatchedStore?
    static let newsWindow: TimeInterval = 14 * 24 * 60 * 60
    static let returnsWithin: TimeInterval = 90 * 24 * 60 * 60
    private static let newsDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    // MARK: Asking

    /// The parts missing or a day old asked again (each once at a time);
    /// returns once they're in. True when something shown changed.
    @discardableResult
    func refresh(_ item: MetaItem, _ parts: Set<Part>) async -> Bool {
        let before = records[item.id]
        var record = before ?? Record()
        record.usedAt = Date()
        records[item.id] = record
        let stale = { (at: Date?) in at.map { Date().timeIntervalSince($0) > Self.maxAge } ?? true }
        let settings = MDBListSettingsStore.current
        await withTaskGroup(of: Void.self) { group in
            if parts.contains(.show), item.isSeries, stale(record.showAt) || record.recentNumbers == nil {
                group.addTask { await self.once(item.id + ":show") { await self.askShow(item) } }
            }
            if parts.contains(.facts), TMDBService.hasAPIKey,
               stale(record.factsAt) || record.limited == nil || (item.isSeries && record.seasonDays == nil) {
                group.addTask { await self.once(item.id + ":facts") { await self.askFacts(item) } }
            }
            if parts.contains(.facts), item.isSeries, item.id.hasPrefix("tt"), stale(record.animeAt) {
                group.addTask { await self.once(item.id + ":anime") { await self.askAnime(item) } }
            }
            if parts.contains(.ratings), settings.isConfigured, settings.showsRatings(onDetails: false),
               stale(record.ratingsAt) {
                group.addTask { await self.once(item.id + ":ratings") { await self.askRatings(item, settings) } }
            }
        }
        let after = records[item.id]
        // Saved when an answer came, or its use is a day newer (`forgetAfter`
        // counts days): a look alone rewrote the whole file every few seconds.
        var compared = after
        compared?.usedAt = before?.usedAt ?? Date()
        if compared != before || (before.map { Date().timeIntervalSince($0.usedAt) > Self.maxAge } ?? true) {
            scheduleSave()
        }
        return before == nil || after?.size != before?.size || after?.ratings != before?.ratings
            || after?.tagline != before?.tagline || after?.tvStatus != before?.tvStatus
            || after?.lastEpisode != before?.lastEpisode || after?.nextEpisode != before?.nextEpisode
            || after?.seasonDays != before?.seasonDays || after?.anime != before?.anime || after?.recentNumbers != before?.recentNumbers
            || after?.finale != before?.finale || after?.limited != before?.limited
    }

    private func once(_ key: String, _ work: @escaping @MainActor () async -> Void) async {
        if let task = running[key] { return await task.value }
        let task = Task { @MainActor in await work() }
        running[key] = task
        await task.value
        running[key] = nil
    }

    private func askShow(_ item: MetaItem) async {
        guard let addonManager = AddonManager.shared else { return }
        let meta = await SeriesEpisodes.fullMeta(for: item, addonManager: addonManager)
        // (No list: asked again next time, what's known kept.)
        guard let size = SeriesEpisodes.size(of: meta) else { return }
        let now = Date()
        var record = records[item.id] ?? Record()
        record.size = size
        // Only the numbers by day (TMDB's dates are the ones shown): the
        // last 30 days' and the next week's.
        var numbers: [String: [Int]] = [:]
        for video in meta.videos ?? [] {
            guard let season = video.season, season > 0, let episode = video.episode,
                  let aired = video.airedDate, abs(now.timeIntervalSince(aired)) <= 30 * 86_400 else { continue }
            numbers[Self.dayKey(aired)] = [season, episode]
        }
        record.recentNumbers = numbers
        record.showAt = now
        records[item.id] = record
    }

    private func askFacts(_ item: MetaItem) async {
        guard let facts = await TMDBService.facts(for: item) else { return }
        var record = records[item.id] ?? Record()
        record.tvStatus = facts.tvStatus
        record.lastEpisode = facts.lastEpisode
        record.nextEpisode = facts.nextEpisode
        record.seasonDays = facts.seasonStarts
        record.tagline = facts.tagline
        record.finale = facts.finale
        record.finaleEndsShow = facts.finaleEndsShow
        record.limited = facts.limited
        record.factsAt = Date()
        records[item.id] = record
    }

    private func askAnime(_ item: MetaItem) async {
        guard let state = await AnimeFranchise.state(imdb: item.id) else { return }
        var record = records[item.id] ?? Record()
        record.anime = state.status == nil && state.next == nil && state.airing == nil ? nil : state
        record.animeAt = Date()
        records[item.id] = record
    }

    private func askRatings(_ item: MetaItem, _ settings: MDBListSettings) async {
        _ = await MDBListService.ratings(for: item, settings: settings)
        // (nil from the service is "none" and "failed" alike: only an
        // answer it has kept counts.)
        guard let known = MDBListService.cachedRatings(for: item) else { return }
        var record = records[item.id] ?? Record()
        record.ratings = known
        record.ratingsAt = Date()
        records[item.id] = record
    }

    /// Saved 30 s after the first change, the rest of them with it (every
    /// 3 s rewrote the whole file 13 times in two minutes of browsing).
    private func scheduleSave() {
        dirty = true
        guard saveTask == nil else { return }
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty else { return }
        dirty = false
        let snapshot = records
        let file = file
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
}

/// What Cue keeps on the device that isn't a cache (Like / Not for Me,
/// saved backgrounds): in Caches/Kept, as tvOS lets an app write nowhere
/// else (Application Support, the simulator's place for it, can't be made
/// on the box: nothing was kept there), outside what Clear Cache empties.
/// tvOS may still empty Caches when it runs short of space.
enum KeptFiles {
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Kept", isDirectory: true)

    /// `name`'s place, brought over from Application Support where an
    /// older build (in the simulator) left it.
    static func url(_ name: String) -> URL {
        let url = folder.appendingPathComponent(name)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path),
           let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let old = support.appendingPathComponent("Cue").appendingPathComponent(name)
            if fm.fileExists(atPath: old.path) {
                try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try? fm.moveItem(at: old, to: url)
            }
        }
        return url
    }
}

/// WHAT CUE KEEPS ON DISK, by kind, and one clear for all of it
/// (Settings → Storage). Every cache, honestly: pictures, the add-ons'
/// and TMDB's answers, the titles' records and ratings, trailers' links,
/// the network's own response cache, and what playback left in `tmp`.
/// Not caches, never cleared: the account, profiles, progress, library,
/// collections, settings.
enum CacheStorage {
    struct Part: Identifiable, Sendable {
        let id: String
        let name: String
        let bytes: Int64
        /// Its allowance on disk, where it has one (older entries go past it).
        let limit: Int64?
    }

    private static var caches: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }
    private static var cue: URL { caches.appendingPathComponent("CueCache", isDirectory: true) }
    private static var responses: URL {
        caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.cue.tv", isDirectory: true)
    }
    private static let addonFiles = ["meta"]
    private static let tmdbFiles = ["tmdb-raw", "tmdb-imdb-ids", "tmdb-facts-v2", "tmdb-traits", "cue-rows"]
    private static let ratingFiles = ["title-records.json", "mdblist-ratings-v2", "imdb-ratings.bin", "marks", "faces.json"]
    private static let trailerFiles = ["trailers.json"]
    /// AniList's ids to IMDb's and TMDB's (`AnimeIDs`), anime's genres
    /// (`AnimeGenres`).
    private static let animeFiles = ["anime-ids.json", "anilist-genres"]
    /// In CueCache but not a cache: kept.
    private static func kept(_ name: String) -> Bool {
        name == "collections-library.json" || name.hasPrefix("background-")
    }
    /// The network's response cache (URLCache's database and bodies; not
    /// the system's shader cache beside them).
    private static func isResponse(_ name: String) -> Bool {
        name.hasPrefix("Cache.db") || name == "fsCachedData"
    }
    private static func isPlayback(_ name: String) -> Bool {
        PlayerTempSweep.scratchPrefixes.contains(where: name.hasPrefix) || name.hasPrefix(PlayerTempSweep.spoolPrefix)
    }
    /// The responses' allowance: the add-ons' session's and TMDB's.
    static let responseLimit: Int64 = (256 + 128) << 20
    /// The player's disk window, at most (a quarter of free space).
    static let playbackLimit: Int64 = 6 << 30

    /// Each kind's size, off the main thread.
    static func measure() async -> [Part] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let cueNames = (try? fm.contentsOfDirectory(atPath: cue.path)) ?? []
            func size(_ urls: [URL]) -> Int64 { urls.reduce(0) { $0 + allocated($1, fm) } }
            func inCue(_ names: [String]) -> Int64 { size(names.map { cue.appendingPathComponent($0) }) }
            let known = Set(addonFiles + tmdbFiles + ratingFiles + trailerFiles + animeFiles)
            let other = cueNames.filter { !known.contains($0) && !kept($0) }
            let responseNames = ((try? fm.contentsOfDirectory(atPath: responses.path)) ?? []).filter(isResponse)
            let tmp = fm.temporaryDirectory
            let playbackNames = ((try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []).filter(isPlayback)
            var parts = [
                Part(id: "pictures", name: "Pictures", bytes: size([ImageCache.diskFolder]),
                     limit: Int64(ImageCache.diskLimit)),
                Part(id: "addons", name: "Add-on Data",
                     bytes: inCue(addonFiles) + size([caches.appendingPathComponent("cue-home-catalogs.json")]),
                     limit: nil),
                Part(id: "tmdb", name: "TMDB Data", bytes: inCue(tmdbFiles), limit: nil),
                Part(id: "ratings", name: "Ratings & Badges", bytes: inCue(ratingFiles), limit: nil),
                Part(id: "trailers", name: "Trailers", bytes: inCue(trailerFiles), limit: nil),
                Part(id: "anime", name: "Anime IDs", bytes: inCue(animeFiles), limit: nil),
                Part(id: "responses", name: "Network Responses",
                     bytes: size(responseNames.map { responses.appendingPathComponent($0) }), limit: responseLimit),
                Part(id: "playback", name: "Playback Files",
                     bytes: size(playbackNames.map { tmp.appendingPathComponent($0) }), limit: playbackLimit),
            ]
            let otherBytes = inCue(other)
            if otherBytes > 0 { parts.append(Part(id: "other", name: "Other", bytes: otherBytes, limit: nil)) }
            return parts
        }.value
    }

    /// Free space on this Apple TV.
    static func available() -> Int64? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// All of it cleared. What's in memory for this session stays where
    /// clearing it would empty what's on screen (pictures); the records go
    /// too (asked again as titles are drawn).
    @MainActor
    static func clear() async {
        await ImageCache.shared.clearDisk()
        await CacheMemoryRegistry.shared.clearAll()
        TitleRecords.shared.clear()
        TrailerResolver.clearChoices()
        for session in [StremioAPI.session, TMDBService.session, MDBListService.session] {
            session.configuration.urlCache?.removeAllCachedResponses()
        }
        URLCache.shared.removeAllCachedResponses()
        let playing = PlayerController.isPlaying
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: cue.path)) ?? [] where !kept(name) {
                let url = cue.appendingPathComponent(name)
                var directory: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue {
                    // Emptied, not removed: the disk caches write into it.
                    for file in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] {
                        try? fm.removeItem(at: file)
                    }
                } else {
                    try? fm.removeItem(at: url)
                }
            }
            try? fm.removeItem(at: caches.appendingPathComponent("cue-home-catalogs.json"))
            if !playing { PlayerTempSweep.sweep() }
        }.value
    }

    /// The disk caches' folders: how long an entry is any use (the longest
    /// its readers keep it; older ones they'd delete when met, but nothing
    /// met the ones never read again) and, for the big ones, a size past
    /// which the oldest go. Folders no longer used are removed.
    private static let tidyRules: [(name: String, days: Double, cap: Int64?)] = [
        ("tmdb-raw", 60, 128 << 20), ("meta", 30, 64 << 20), ("tmdb-imdb-ids", 90, nil),
        ("tmdb-traits", 30, nil), ("tmdb-card-pictures", 30, nil), ("tmdb-facts-v2", 2, nil),
        ("tmdb-news", 2, nil), ("mdblist-ratings-v2", 14, nil), ("anilist-genres", 30, nil),
    ]
    private static let retired = ["tmdb-wide-pictures", "tmdb-facts"]

    /// The disk caches kept to their rules (`tidyRules`; unbounded they had
    /// grown to ~430 MB, tens of thousands of files): once a day, as the app
    /// goes to the background — nothing on screen to compete with, tvOS
    /// leaving it ~30 s (a day's run takes well under one; cut short, the
    /// next goes on: the mark is set at the end). A TV left on Cue for days:
    /// 90 s after a launch once it's 3 days since.
    @MainActor
    static func scheduleTidy() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard tidyAge() > 24 * 60 * 60 else { return }
                var task = UIBackgroundTaskIdentifier.invalid
                task = UIApplication.shared.beginBackgroundTask(withName: "cache tidy") {
                    UIApplication.shared.endBackgroundTask(task)
                }
                Task.detached(priority: .utility) {
                    tidy(why: "going to the background")
                    await MainActor.run { UIApplication.shared.endBackgroundTask(task) }
                }
            }
        }
        Task.detached(priority: .background) {
            try? await Task.sleep(for: .seconds(90))
            if tidyAge() > 3 * 24 * 60 * 60 { tidy(why: "3 days since the last") }
        }
    }

    private static var tidyStamp: URL { cue.appendingPathComponent(".tidied") }

    /// Since the last tidy (never: forever).
    nonisolated private static func tidyAge() -> TimeInterval {
        let last = (try? FileManager.default.attributesOfItem(atPath: tidyStamp.path))?[.modificationDate] as? Date
        return last.map { Date().timeIntervalSince($0) } ?? .infinity
    }

    nonisolated private static func tidy(why: String) {
        let fm = FileManager.default
        let started = Date()
        var removed = 0
        var freed: Int64 = 0
        for name in retired {
            let url = cue.appendingPathComponent(name)
            freed += allocated(url, fm)
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        // The passed-over record, retired 2026-12-08 (`passes-p<n>.json`).
        let rows = cue.appendingPathComponent("cue-rows")
        for url in (try? fm.contentsOfDirectory(at: rows, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix("passes-p") {
            freed += allocated(url, fm)
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
        for rule in tidyRules {
            let folder = cue.appendingPathComponent(rule.name)
            let files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [])
                .compactMap { url -> (url: URL, date: Date, size: Int64)? in
                    guard let values = try? url.resourceValues(forKeys: Set(keys)),
                          let date = values.contentModificationDate else { return nil }
                    return (url, date, Int64(values.totalFileAllocatedSize ?? 0))
                }
                .sorted { $0.date > $1.date }
            let cutoff = Date().addingTimeInterval(-rule.days * 24 * 60 * 60)
            var total: Int64 = 0
            for file in files {
                let over = rule.cap.map { total + file.size > $0 } ?? false
                if file.date < cutoff || over {
                    if (try? fm.removeItem(at: file.url)) != nil { removed += 1; freed += file.size }
                } else {
                    total += file.size
                }
            }
        }
        fm.createFile(atPath: tidyStamp.path, contents: nil)
        AppProbe.life(String(format: "caches tidied (%@) — %d files, %.0f MB, %.1f s", why, removed,
                             Double(freed) / 1_048_576, Date().timeIntervalSince(started)))
    }

    private static func allocated(_ url: URL, _ fm: FileManager) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        guard values.isDirectory == true else { return Int64(values.totalFileAllocatedSize ?? 0) }
        var total: Int64 = 0
        let walker = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        while let file = walker?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
