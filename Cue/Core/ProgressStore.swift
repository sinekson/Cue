import Foundation
import Combine

enum WatchHistoryClearState {
    private static let clearedAtKey = "cue.watchHistoryClearedAt.v1"

    static var clearedAt: Date? {
        let timestamp = UserDefaults.standard.double(forKey: clearedAtKey)
        guard timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: timestamp)
    }

    @discardableResult
    static func markClearedNow() -> Date {
        let date = Date()
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: clearedAtKey)
        // An explicit new clear overrides an earlier reset.
        UserDefaults.standard.removeObject(forKey: clearedResetKey)
        return date
    }

    private static let clearedResetKey = "cue.watchHistoryClearedAt.reset.v1"

    /// Whether this device deliberately dropped its clear point. Sticky,
    /// because the point also lives in the account blob: without this, the very
    /// next pull re-adopted the horizon that was just reset and nothing changed.
    static var wasReset: Bool { UserDefaults.standard.bool(forKey: clearedResetKey) }

    /// Forget the clear point entirely, and stop the account re-supplying it.
    static func reset() {
        UserDefaults.standard.removeObject(forKey: clearedAtKey)
        UserDefaults.standard.set(true, forKey: clearedResetKey)
    }

    /// Adopt a clear point learned from the account (synced prefs blob). The
    /// clear point used to be CONTAINER-LOCAL only — so any other install of
    /// the app (a dev build, a fresh sideload) had none and pushed old history
    /// back up to the account, undoing the curation done on the device that
    /// cleared. Newest
    /// wins; nil never regresses an existing local clear.
    static func adopt(_ remote: Date?) {
        // A device that reset its horizon must not have it handed back by the
        // account on the next pull.
        guard !wasReset, let remote else { return }
        if let clearedAt, clearedAt >= remote { return }
        UserDefaults.standard.set(remote.timeIntervalSince1970, forKey: clearedAtKey)
    }
}

struct WatchProgress: Codable, Identifiable, Hashable {
    let id: String
    let metaID: String
    let type: String
    let name: String
    let poster: String?
    let background: String?
    let logo: String?
    let season: Int?
    let episode: Int?
    let episodeTitle: String?
    /// Episode still image, so Continue Watching can show it instead of the
    /// show poster. Optional → old saves without it decode to nil.
    var episodeThumbnail: String? = nil
    var positionSeconds: Double
    var durationSeconds: Double
    var streamURL: String?
    /// Format fingerprint of the link that was playing, so a resume can pick a
    /// fresh link with the same look (DV/HDR/Atmos/resolution). Local-only (the
    /// backend has no field for it); optional so old saves + synced rows decode.
    var streamSignature: StreamSignature? = nil
    var updatedAt: Date
    var syncSource: String? = nil
    /// How many episodes have aired SINCE this viewer started the show that
    /// they haven't watched — the "+2" badge on the Continue Watching card.
    ///
    /// Deliberately a count of NEW episodes, not of unwatched ones: a back
    /// catalogue that was already out when you started is not something you
    /// are "behind" on, so only episodes whose air date falls after your first
    /// watch of the show count. Optional so rows written before this existed
    /// (and rows from other clients) decode as "unknown", not "zero".
    ///
    /// Derived, never synced as a field: the backend stores no column for it,
    /// and it is a pure function of watch history (which DOES sync to the
    /// account) plus episode air dates, so every
    /// device arrives at the same number on its own.
    var newEpisodeCount: Int? = nil

    /// A Next Up episode that hasn't aired yet: when it airs. Set only on
    /// the rows Home synthesises (never stored or synced), so Continue
    /// Watching's card says "Airs in 3 days" exactly like the episode row.
    var airsAt: Date? = nil

    var fraction: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }

    /// When a title counts as watched, one rule for the store and the
    /// player (2026-11-29): its credits (IntroDB's outro, when it sits in
    /// the second half), else an episode 2 min before its end — where the
    /// Next Episode card comes up (never before 80 %) — and a film 95 %.
    /// Closing on the Next Episode card left the episode at "2m left".
    nonisolated static func finishPoint(duration: Double, outro: Double? = nil, episode: Bool) -> Double {
        if let outro, outro >= duration * 0.5, outro < duration { return outro }
        return episode ? max(duration - 120, duration * 0.8) : duration * 0.95
    }

    /// Past its finish point (`finishPoint`, credits unknown here).
    var isFinished: Bool {
        durationSeconds > 0
            && positionSeconds >= Self.finishPoint(duration: durationSeconds, episode: season != nil)
    }

    /// Past 30 s and not finished. Under that it's unstarted: "Up Next", no bar.
    var isStarted: Bool { positionSeconds >= 30 && !isFinished }

    var remainingTimeText: String? {
        guard durationSeconds.isFinite,
              positionSeconds.isFinite,
              durationSeconds > positionSeconds,
              fraction > 0,
              !isFinished else { return nil }
        let minutes = max(1, Int(((durationSeconds - positionSeconds) / 60).rounded(.up)))
        if minutes >= 60 {
            let hours = minutes / 60
            let remainder = minutes % 60
            return remainder > 0 ? "\(hours)h \(remainder)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    static func shouldReplaceTitle(_ title: String, id: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed == id { return true }
        if trimmed.hasPrefix("tt") && trimmed.dropFirst(2).allSatisfy(\.isNumber) { return true }
        return false
    }

}

@MainActor
final class ProgressStore: ObservableObject {
    @Published private(set) var items: [String: WatchProgress] = [:] {
        didSet {
            latestUnfinishedMemo = nil
            revision &+= 1
        }
    }
    /// Bumped on every `items` change: a cheap key for memos built from it.
    private(set) var revision = 0

    /// `latestUnfinished`, cleared on any items change.
    private var latestUnfinishedMemo: [WatchProgress]?

    /// Rows written by `updateTransient` (the periodic in-playback save) that
    /// are NOT yet reflected in `items` — by design, since publishing them
    /// would re-render Home behind the player.
    ///
    /// They have to be remembered, though, because `items` is what every other
    /// `save()` encodes. Without this, any unrelated write during playback — a
    /// sync pull landing, marking something watched, removing a row — reached
    /// disk carrying the position from when the movie STARTED and silently
    /// undid every periodic save since. A crash then lost the whole session,
    /// which is exactly what the periodic save exists to prevent.
    private var transientOverrides: [String: WatchProgress] = [:]

    /// Monotonic stamp for persistence writes. Encode + write happen off the
    /// main actor, so two saves in flight could otherwise land out of order
    /// and leave the OLDER snapshot on disk.
    private var saveSequence: UInt64 = 0

    /// Hand a snapshot to the serializing writer.
    private func persist(_ snapshot: [String: WatchProgress],
                         shelf: [TopShelfExporter.Entry]?) {
        saveSequence += 1
        let sequence = saveSequence
        let key = storageKey
        let shelfTicket = shelf == nil ? 0 : TopShelfExporter.nextSequence()
        Task.detached(priority: .utility) {
            await ProgressPersister.shared.write(snapshot, key: key, sequence: sequence,
                                                 shelf: shelf, shelfSequence: shelfTicket)
        }
    }

    /// Called after a local progress change so account sync can push. Not
    /// fired while merging remote data (guarded by `suppressChange`).
    var onLocalUpdate: (() -> Void)?
    /// Called when a title/episode crosses the "finished" threshold, so it can
    /// be recorded in watched history.
    var onFinished: ((MetaItem, MetaVideo?) -> Void)?
    /// Called with the progress keys of entries the user explicitly deleted, so
    /// account sync can delete them server-side too — otherwise they'd
    /// resurrect on the next pull.
    var onRemove: (([String]) -> Void)?
    /// Fired when the USER removes a title from Continue Watching (with its
    /// metaID), so the coordinator can kick a full sync. A LIST for the same reason as
    /// the WatchedStore hooks: more than one thing needs to hear it. Not fired
    /// for internal migrations (recanonicalize) — the title is still being
    /// watched, its key just changed.
    var onTrackerProgressRemove: [(String) -> Void] = []
    /// Whether a row's episode was marked watched AFTER the row was last
    /// written (installed by the app from `WatchedStore`). Such a row is a
    /// stale copy of an episode the viewer has since finished, and no merge
    /// may put it back.
    ///
    /// Finishing retires the row here, but copies elsewhere outlive it: the
    /// account row the periodic pushes wrote handed the episode back at the
    /// position it had reached before the credits, and Continue Watching
    /// went back to an episode already watched. The watched mark is the
    /// record that outlives them all.
    var episodeWatchedAfter: ((WatchProgress) -> Bool)?
    private var suppressChange = false

    /// Active profile scope. Profile 1 uses the original (unsuffixed) key so
    /// existing data is preserved; other profiles get a suffixed namespace.
    /// Read from the SAME key `ProfileStore` persists, so the scope is right
    /// from LAUNCH. The sync manager rescopes every store shortly after start,
    /// but defaulting to 1 here meant a device on any other profile decoded
    /// profile 1's blob on the main actor and then decoded the correct one a
    /// moment later — twice the launch cost, and a reload cascade on top.
    private static let activeProfileKey = "cue.profiles.active"
    private var profileID = UserDefaults.standard.object(forKey: activeProfileKey) as? Int ?? 1
    private var storageKey: String {
        profileID == 1 ? "cue.progress.v1" : "cue.progress.v1.p\(profileID)"
    }

    // MARK: - Removed from Continue Watching (persisted, per profile)

    /// Shows the user removed from Continue Watching → when they removed them.
    ///
    /// A removal has to outlast the ACCOUNT handing the title back: when the server delete is still retrying, when an
    ///   in-flight push captured the row before the removal and re-upserted it
    ///   right after the delete landed, or when the key the server holds is
    ///   not one this device ever knew (another client keys episodes
    ///   differently).
    ///
    /// So every merge path consults this: an incoming row for a removed show
    /// is dropped unless it is NEWER than the removal, which means the title
    /// was watched again elsewhere and the removal is over. Watching the show
    /// here clears it too. Persisted per profile (the `.p<id>` suffix is what
    /// a profile deletion sweeps), never synced — it is this device's memory of
    /// what its user asked for, and the other devices hear about the removal
    /// through the server delete.
    private var removedShows: [String: Date] = [:] {
        didSet { if Set(removedShows.keys) != removedShowIDs { removedShowIDs = Set(removedShows.keys) } }
    }
    /// The shows removed, for Continue Watching (`ContinueWatching`): one
    /// record for a removed card, whether it was a row or a next episode (a
    /// separate Next Up dismissal list, and per-key tombstones that lasted
    /// three minutes, were before: five guards, each patching the last).
    @Published private(set) var removedShowIDs: Set<String> = []
    private var removedShowsKey: String {
        profileID == 1 ? "cue.progress.removedShows.v1" : "cue.progress.removedShows.v1.p\(profileID)"
    }
    /// A removal older than this has nothing left to block — any row that
    /// still carries an older timestamp is stale beyond caring — so the map
    /// cannot grow without bound.
    private static let removalLife: TimeInterval = 180 * 24 * 60 * 60

    private func loadRemovedShows() {
        let raw = UserDefaults.standard.dictionary(forKey: removedShowsKey) as? [String: Double] ?? [:]
        let cutoff = Date().addingTimeInterval(-Self.removalLife).timeIntervalSince1970
        var shows = raw.filter { $0.value > cutoff }
            .mapValues { Date(timeIntervalSince1970: $0) }
        // The old Next Up dismissals, folded in once.
        let oldKey = profileID == 1 ? "cue.nextUp.dismissed.v1" : "cue.nextUp.dismissed.v1.p\(profileID)"
        if let dismissed = UserDefaults.standard.stringArray(forKey: oldKey) {
            for id in dismissed where shows[id] == nil { shows[id] = Date() }
            UserDefaults.standard.removeObject(forKey: oldKey)
            removedShows = shows
            saveRemovedShows()
        } else {
            removedShows = shows
        }
    }

    private func saveRemovedShows() {
        if removedShows.isEmpty {
            UserDefaults.standard.removeObject(forKey: removedShowsKey)
        } else {
            UserDefaults.standard.set(removedShows.mapValues { $0.timeIntervalSince1970 },
                                      forKey: removedShowsKey)
        }
    }

    private func recordRemoval(metaID: String, at date: Date = Date()) {
        removedShows[metaID] = date
        saveRemovedShows()
    }

    private func clearRemoval(metaID: String) {
        guard removedShows.removeValue(forKey: metaID) != nil else { return }
        saveRemovedShows()
    }

    /// Whether an incoming row is one the user removed and has not watched
    /// since. A row newer than the removal WITH real progress is a re-watch
    /// elsewhere: it lifts the removal and is accepted.
    ///
    /// The progress requirement keeps a synthesized "start the next episode"
    /// row at position 0, stamped now, from lifting the removal.
    private func isBlockedByRemoval(_ entry: WatchProgress) -> Bool {
        guard let removedAt = removedShows[entry.metaID] else { return false }
        if entry.updatedAt > removedAt, entry.positionSeconds > 0 {
            clearRemoval(metaID: entry.metaID)
            return false
        }
        return true
    }

    /// How long after a removal this device may still DELETE matching rows on
    /// the account. Deliberately far shorter than `removalLife`.
    ///
    /// Suppressing a row locally is this device's own business and can last as
    /// long as the record does. Deleting it from the ACCOUNT reaches every
    /// other device, and the only evidence here is a timestamp comparison —
    /// which is not a reliable ordering signal: an import carries the
    /// ORIGINAL watch time, so a title legitimately re-added on a phone months
    /// later can arrive stamped older than the removal. Left unbounded, this
    /// device would keep deleting it from everyone's account for half a year.
    /// A week is long enough to converge an account that was simply offline.
    private static let removalDeleteWindow: TimeInterval = 7 * 24 * 60 * 60

    /// The keys of `remote` rows a removal would block, WITHOUT lifting any
    /// removal. The sync manager asks this of a server snapshot so it can
    /// queue those keys for deletion: hiding them here is not enough, the
    /// account has to converge too or every other device keeps the card.
    /// Bounded by `removalDeleteWindow` — see above.
    func remoteKeysBlockedByRemoval(_ remote: [WatchProgress]) -> [String] {
        let deleteCutoff = Date().addingTimeInterval(-Self.removalDeleteWindow)
        return remote.compactMap { entry in
            guard let removedAt = removedShows[entry.metaID],
                  entry.updatedAt <= removedAt,
                  removedAt >= deleteCutoff else { return nil }
            return entry.id
        }
    }

    /// The keys of `remote` rows for an episode finished after the row was
    /// last written (see `episodeWatchedAfter`). The merge would drop them;
    /// the sync manager asks so it can delete them from the account too, or
    /// the account and every other device keep a position this one hides. A
    /// newer local row (the episode played again here) keeps its key.
    func remoteKeysWatchedSince(_ remote: [WatchProgress]) -> [String] {
        remote.compactMap { entry in
            guard episodeWatchedAfter?(entry) == true else { return nil }
            if let local = items[entry.id], local.updatedAt > entry.updatedAt,
               episodeWatchedAfter?(local) != true { return nil }
            return entry.id
        }
    }

    private static let maxProgressSeconds: Double = 30 * 24 * 60 * 60

    private nonisolated static func sanitized(_ entry: WatchProgress) -> WatchProgress? {
        guard entry.positionSeconds.isFinite,
              entry.durationSeconds.isFinite,
              entry.updatedAt.timeIntervalSince1970.isFinite,
              entry.durationSeconds > 60,
              entry.durationSeconds <= maxProgressSeconds,
              entry.positionSeconds >= 0 else { return nil }
        var sanitized = entry
        sanitized.positionSeconds = min(entry.positionSeconds, entry.durationSeconds)
        return sanitized
    }

    init() {
        load()
        NotificationCenter.default.addObserver(forName: ShowParts.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.liftParts() }
        }
    }

    /// A show's part found (`ShowParts`): rows kept under the part's own id
    /// and season (pulled before it was known) go to the show's numbering.
    /// Their keys (the episodes' own ids) stay; the account has them as
    /// they were.
    func liftParts() {
        var moved = items
        var changed = false
        for (key, row) in items {
            let shown = row.shown
            guard shown.metaID != row.metaID else { continue }
            moved[key] = shown
            changed = true
        }
        guard changed else { return }
        items = moved
        save()
    }

    /// Switch to another profile's data: the current profile is already
    /// persisted, so just re-point storage and reload.
    func setProfile(_ id: Int) {
        guard id != profileID else { return }
        profileID = id
        // Invalidate a load still in flight for the profile we are leaving (the
        // profile guard also catches it, but the bump keeps the two paths
        // identical and covers a clear that races the switch).
        loadGeneration &+= 1
        suppressChange = true
        items = [:]
        // The in-playback overrides belong to the profile we are LEAVING. Left
        // in place, the next save/push folds them into the new profile's data.
        transientOverrides.removeAll()
        load()   // also re-reads this profile's removal record
        suppressChange = false
    }

    /// Re-export the Top Shelf snapshot without touching stored progress.
    /// Needed when something OTHER than progress changes what may be shown —
    /// today, a profile's PIN being switched on or off, which changes whether
    /// this profile's Continue Watching may appear on the home screen at all.
    /// Without this the shelf kept the pre-PIN rows until the next playback
    /// save or relaunch.
    func refreshTopShelf() {
        ContinueWatching.shared.exportTopShelf()
    }

    /// The key the ACCOUNT stores a row under.
    ///
    /// Nuvio Sync names an episode `<metaID>_s<season>e<episode>` — the phone
    /// app, the Android TV app and the reference tvOS client all key it that
    /// way — while this store keys a row by the add-on's video id
    /// (`tt123:2:2`), which is what the player and the details page look
    /// rows up by. Pushed, deleted and pulled under the
    /// local key, the two never met: a pull never returned the `:2:2` row, so
    /// the reconcile dropped what the player had just saved and kept the
    /// account's older `_s2e2` copy, and a delete sent as `:2:2` deleted
    /// nothing, so a finished episode came straight back. A movie (or any row
    /// without a season and episode) has the same key on both sides.
    nonisolated static func accountProgressKey(for row: WatchProgress) -> String {
        // (A show's part under its own id and season, as the account has it.)
        let row = row.own
        guard let season = row.season, let episode = row.episode else { return row.id }
        return "\(row.metaID)_s\(season)e\(episode)"
    }

    /// Every key, local and account form, that a row still in the store
    /// answers to — published rows and periodic in-playback ones alike.
    func accountKeysHeld() -> Set<String> {
        var held = Set<String>()
        for row in items.values {
            held.insert(row.id)
            held.insert(Self.accountProgressKey(for: row))
        }
        for row in transientOverrides.values {
            held.insert(row.id)
            held.insert(Self.accountProgressKey(for: row))
        }
        return held
    }

    /// What to delete on the ACCOUNT for rows that have just left this store:
    /// each row's own key and the account's name for it.
    ///
    /// Nothing is sent for an episode that a row still in the store stands
    /// for — a duplicate collapsed onto its survivor, a key migrated in place.
    /// The account holds one row per episode, so deleting the retired key's
    /// account name deleted the SURVIVOR's row: resuming a synced episode from
    /// Continue Watching did exactly that, and when the viewer left before the
    /// player saved again, the episode vanished and the card fell back to an
    /// earlier one. Call after the rows are gone from `items`.
    private func accountDeleteKeys(for removed: [WatchProgress]) -> [String] {
        let held = accountKeysHeld()
        var keys: [String] = []
        for row in removed {
            let accountKey = Self.accountProgressKey(for: row)
            guard !held.contains(accountKey) else { continue }
            for key in [row.id, accountKey] where !keys.contains(key) {
                keys.append(key)
            }
        }
        return keys
    }

    /// The same row under another key. `WatchProgress.id` is a `let`, so a
    /// key change means rebuilding it, every field carried.
    private static func rekeyed(_ row: WatchProgress, to id: String) -> WatchProgress {
        WatchProgress(
            id: id, metaID: row.metaID, type: row.type, name: row.name,
            poster: row.poster, background: row.background, logo: row.logo,
            season: row.season, episode: row.episode, episodeTitle: row.episodeTitle,
            episodeThumbnail: row.episodeThumbnail,
            positionSeconds: row.positionSeconds, durationSeconds: row.durationSeconds,
            streamURL: row.streamURL, streamSignature: row.streamSignature,
            updatedAt: row.updatedAt,
            syncSource: row.syncSource,
            newEpisodeCount: row.newEpisodeCount
        )
    }

    func serviceBackedForSync() -> [WatchProgress] {
        // Fold in the periodic in-playback saves, exactly as `save()` does.
        // Without this the account was pushed the position from when the film
        // STARTED: the row in `items` is only refreshed by the publishing
        // `update()`, which during playback never runs. A title watched for
        // forty minutes and still playing looked, to every other device, like
        // it had never been touched.
        var merged = items
        for (key, transient) in transientOverrides {
            guard let live = merged[key] else { merged[key] = transient; continue }
            if transient.updatedAt > live.updatedAt { merged[key] = transient }
        }
        return merged.values.filter { item in
            guard item.syncSource != nil else { return false }
            // A row for a show the user removed is never uploaded again — the
            // periodic override of the title that was playing when they
            // removed it, or a row an external merge slipped in, would
            // otherwise re-create on the server what the delete just retired.
            if let removedAt = removedShows[item.metaID], item.updatedAt <= removedAt { return false }
            return true
        }
    }

    /// Ask account sync to push what the periodic saves have written, WITHOUT
    /// publishing. `update()` would refresh `items` and re-render every view
    /// observing this store — including the Home screen sitting behind the
    /// player, which is the periodic playback hiccup this store works hard to
    /// avoid. The data is already on disk and in `transientOverrides`; this
    /// just tells the sync manager to send it.
    func requestSyncPush() {
        guard !suppressChange else { return }
        onLocalUpdate?()
    }

    func importEntries(_ entries: [WatchProgress]) {
        guard !entries.isEmpty else { return }
        AppProbe.data("cw import \(entries.count)")
        var changed = false
        for entry in entries {
            guard var entry = Self.sanitized(entry) else { continue }
            // `load()` drops rows with no `syncSource` (a legacy-purge), so an
            // imported row that arrived without one would survive in memory and
            // then vanish on the next launch. A restore is explicit user
            // intent — stamp it local rather than let it be silently discarded.
            if entry.syncSource == nil { entry.syncSource = "local" }
            if let local = items[entry.id], local.updatedAt >= entry.updatedAt { continue }
            // A restore is the user's explicit word: it overrides a removal.
            clearRemoval(metaID: entry.metaID)
            items[entry.id] = entry
            changed = true
        }
        if changed {
            save()
            if !suppressChange { onLocalUpdate?() }
        }
    }

    /// Grace window protecting a just-created local row from deletion
    /// reconciliation. A row's own push fires immediately on change but takes a
    /// round-trip to land; if a pull's server snapshot was captured before that
    /// push arrived, the row is legitimately absent from `remote` yet must NOT
    /// be treated as deleted. Anything older than this is safe to reconcile.
    private static let deletionGrace: TimeInterval = 120

    private func coalesced(remote entry: WatchProgress, local: WatchProgress) -> WatchProgress {
        WatchProgress(
            id: entry.id,
            metaID: entry.metaID,
            type: entry.type,
            name: WatchProgress.shouldReplaceTitle(entry.name, id: entry.metaID) ? local.name : entry.name,
            poster: entry.poster ?? local.poster,
            background: entry.background ?? local.background,
            logo: entry.logo ?? local.logo,
            season: entry.season,
            episode: entry.episode,
            episodeTitle: entry.episodeTitle
                ?? (local.season == entry.season && local.episode == entry.episode ? local.episodeTitle : nil),
            episodeThumbnail: entry.episodeThumbnail
                ?? (local.season == entry.season && local.episode == entry.episode ? local.episodeThumbnail : nil),
            positionSeconds: entry.positionSeconds,
            durationSeconds: entry.durationSeconds,
            streamURL: entry.streamURL
                ?? (local.season == entry.season && local.episode == entry.episode ? local.streamURL : nil),
            streamSignature: local.season == entry.season && local.episode == entry.episode
                ? local.streamSignature : nil,
            updatedAt: entry.updatedAt,
            syncSource: entry.syncSource,
            newEpisodeCount: entry.newEpisodeCount ?? local.newEpisodeCount
        )
    }

    /// Replace local Continue Watching with the Nuvio account snapshot. This
    /// removes stale device-local progress that otherwise bloats Continue
    /// Watching forever.
    func replaceWithNuvioSnapshot(_ remote: [WatchProgress], preserveLocalAdditions: Bool = false) {
        suppressChange = true
        defer { suppressChange = false }

        let sanitizedRemote = remote.compactMap(Self.sanitized)
        // A local row for the same EPISODE under another key is the same row,
        // not a second one. Rows pulled before the account keys were translated
        // sit here under the account's `_sXeY` form, and another
        // client can key an episode its own way. Matched by key alone, the
        // pulled row landed beside them without their title, still or stream
        // signature, and the leftover was dropped as absent from the server.
        // Newest row per episode, ties broken on the key.
        var localByEpisode: [String: WatchProgress] = [:]
        for row in items.values where row.season != nil && row.episode != nil {
            let identity = Self.identity(of: row)
            if let held = localByEpisode[identity],
               (held.updatedAt, held.id) >= (row.updatedAt, row.id) { continue }
            localByEpisode[identity] = row
        }
        // Local rows folded into a pulled row under another key. They must not
        // also survive beside it through the keep rules below.
        var mergedLocalIDs = Set<String>()

        var next: [String: WatchProgress] = [:]
        for entry in sanitizedRemote {
            // A show the user removed stays removed until it is watched again
            // somewhere — see `removedShows`.
            if isBlockedByRemoval(entry) { continue }
            // The row CURRENTLY PLAYING: its live position rides
            // `transientOverrides`, and the pulled row is the echo of what this
            // device pushed moments ago. Adopting it republished Home behind the
            // player at every pull.
            // Only for a row `items` already holds: one it lacks is adopted as
            // before, or a session that ended without publishing (an exit in
            // the middle of a source switch) stayed off the row until relaunch.
            if let local = items[entry.id], let transient = transientOverrides[entry.id],
               transient.updatedAt >= entry.updatedAt {
                next[entry.id] = local
                continue
            }
            let local = items[entry.id]
                ?? (entry.season != nil && entry.episode != nil
                    ? localByEpisode[Self.identity(of: entry)] : nil)
            var merged = entry
            if let local {
                if local.id != entry.id { mergedLocalIDs.insert(local.id) }
                // Newest side wins. This path was remote-always-wins: it adopted the server's position AND its
                // timestamp unconditionally, so with any clock skew (or a snapshot
                // captured before our push landed) an OLDER remote row overwrote a
                // newer local resume point and playback jumped backwards.
                if local.updatedAt >= entry.updatedAt {
                    merged = local.id == entry.id ? local : Self.rekeyed(local, to: entry.id)
                } else {
                    merged = coalesced(remote: entry, local: local)
                }
            }
            // The episode was finished after this row was last written: a stale
            // copy the account still holds (see `episodeWatchedAfter`).
            if episodeWatchedAfter?(merged) == true { continue }
            next[entry.id] = merged
        }
        if preserveLocalAdditions {
            for (id, local) in items where next[id] == nil && !mergedLocalIDs.contains(id) {
                guard Self.sanitized(local) != nil, local.syncSource != nil else { continue }
                next[id] = local
            }
        }
        // A row updated in the last two minutes may simply not have reached
        // the server yet (its push is in flight): kept.
        let graceCutoff = Date().addingTimeInterval(-Self.deletionGrace)
        for (id, local) in items where next[id] == nil && !mergedLocalIDs.contains(id) {
            guard local.updatedAt >= graceCutoff, Self.sanitized(local) != nil else { continue }
            next[id] = local
        }

        guard next != items else { return }
        // Rows this snapshot drops: their periodic in-playback row too, or
        // `save()` folded it back onto disk.
        for id in items.keys where next[id] == nil {
            transientOverrides.removeValue(forKey: id)
        }
        items = next
        save()
    }

    /// Backfill resolved title/artwork onto existing rows (matched by id),
    /// WITHOUT touching playback position, timestamps, or triggering a push —
    /// used by sync to replace a raw "tt…" id with the real title once a meta
    /// addon has been consulted. A real title is never regressed to an id, and
    /// existing artwork is kept. No-op for ids not currently present.
    func applyEnrichedMetadata(_ enriched: [WatchProgress]) {
        suppressChange = true
        defer { suppressChange = false }
        var changed = false
        for row in enriched {
            guard let existing = items[row.id] else { continue }
            let keepTitle = !WatchProgress.shouldReplaceTitle(existing.name, id: existing.metaID)
                || WatchProgress.shouldReplaceTitle(row.name, id: row.metaID)
            let merged = WatchProgress(
                id: existing.id,
                metaID: existing.metaID,
                type: existing.type,
                name: keepTitle ? existing.name : row.name,
                poster: existing.poster ?? row.poster,
                background: existing.background ?? row.background,
                logo: existing.logo ?? row.logo,
                season: existing.season,
                episode: existing.episode,
                episodeTitle: existing.episodeTitle ?? row.episodeTitle,
                episodeThumbnail: existing.episodeThumbnail ?? row.episodeThumbnail,
                positionSeconds: existing.positionSeconds,
                durationSeconds: existing.durationSeconds,
                streamURL: existing.streamURL,
                streamSignature: existing.streamSignature,
                updatedAt: existing.updatedAt,
                syncSource: existing.syncSource,
                newEpisodeCount: existing.newEpisodeCount
            )
            if merged != existing {
                items[row.id] = merged
                changed = true
            }
        }
        if changed { save() }
    }

    /// metaID + season + episode — the same episode however it was keyed.
    private static func identity(of item: WatchProgress) -> String {
        "\(item.metaID)|\(item.season.map(String.init) ?? "-")|\(item.episode.map(String.init) ?? "-")"
    }

    /// Collapse rows that are the same episode under different keys, keeping
    /// one and deleting the rest from the account too.
    ///
    /// The survivor is the most recently updated row; on a tie the first by
    /// key, so the choice is the same every run.
    @discardableResult
    func collapseDuplicateEpisodes() -> [String] {
        var best: [String: String] = [:]      // identity -> winning key
        var losers: [String] = []
        for (key, item) in items.sorted(by: { $0.key < $1.key }) {
            let id = Self.identity(of: item)
            guard let current = best[id], let held = items[current] else {
                best[id] = key
                continue
            }
            let heldWins = held.updatedAt >= item.updatedAt
            if heldWins { losers.append(key) } else { best[id] = key; losers.append(current) }
        }
        guard !losers.isEmpty else { return [] }
        var loserRows: [WatchProgress] = []
        for key in losers {
            if let row = items.removeValue(forKey: key) { loserRows.append(row) }
            // The losing key may be the one currently playing, whose periodic
            // row lives only in `transientOverrides`. Left behind, `save()`
            // folds it straight back onto disk and the push re-uploads it right
            // after `onRemove` asked the server to delete it — the duplicate
            // card returns on the next launch.
            transientOverrides.removeValue(forKey: key)
        }
        save()
        if !suppressChange {
            // Delete the dropped keys from the account as well, or the next
            // pull hands the duplicate straight back — except where the account
            // row IS the survivor's, which is every same-episode pair: the
            // account holds one row per episode, and deleting it there took the
            // episode off the account until the next push restored it.
            let accountKeys = accountDeleteKeys(for: loserRows)
            if !accountKeys.isEmpty { onRemove?(accountKeys) }
            onLocalUpdate?()
        }
        return losers
    }

    /// Each title's newest unfinished row, newest first: what you've been
    /// watching (the taste's history, the sync's counts). Not Continue
    /// Watching's row: that's `ContinueWatching`, which knows what's next.
    var latestUnfinished: [WatchProgress] {
        if let memo = latestUnfinishedMemo { return memo }
        var latestPerShow: [String: WatchProgress] = [:]
        for item in items.values where !item.isFinished {
            // Ties by id: a dictionary's order differs run to run.
            if let existing = latestPerShow[item.metaID],
               (existing.updatedAt, existing.id) >= (item.updatedAt, item.id) { continue }
            latestPerShow[item.metaID] = item
        }
        let result = latestPerShow.values.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        latestUnfinishedMemo = result
        return result
    }

    func progress(for key: String) -> WatchProgress? {
        items[key]
    }

    static func key(metaID: String, video: MetaVideo?) -> String {
        guard let video else { return metaID }
        return video.id
    }

    /// Retire this episode from Continue Watching and record it as watched.
    ///
    /// Extracted from `update`'s 95% branch so the PLAYER can call it directly.
    /// Position is not the only thing that means "done with this episode": the
    /// Up Next card arms at the credits chapter, which on a show with long
    /// credits is well under 95%, so advancing from the card left the outgoing
    /// episode sitting in Continue Watching at whatever fraction the credits
    /// happened to start at — and the viewer came back to a card offering the
    /// episode they had just finished, at its last saved position.
    ///
    /// `save` is false for the in-`update` caller, which saves once at the end
    /// of its own body.
    func markFinished(meta: MetaItem, video: MetaVideo?, save shouldSave: Bool = true) {
        let key = Self.key(metaID: meta.id, video: video)
        AppProbe.data("cw finish \(meta.id) \(video?.seasonEpisodeCode ?? "")")
        // Finishing an episode is watching the show, so it lifts a previous
        // "remove from Continue Watching" just as an in-progress save does.
        // Without this, removing a show and later watching a new episode
        // straight through left the dismissal in place for good and Next Up
        // never offered that show again.
        clearRemoval(metaID: meta.id)
        // Every row that IS this episode, not only the one under the player's
        // key: a copy under another key (the account's `_sXeY`, another client's)
        // kept the finished episode on the row at its old position.
        //
        // And a row that exists only as a periodic save counts as removed. An
        // episode played straight through to the Up Next card is never
        // published to `items`, so this used to find nothing to remove — no
        // account delete — while the periodic pushes had already
        // put its credits-time position on the account, and the next pull
        // brought the finished episode back.
        var finished: [String: WatchProgress] = [:]
        if let row = items[key] ?? transientOverrides[key] { finished[key] = row }
        if let season = video?.season, let episode = video?.episode {
            for (rowKey, row) in items
            where row.metaID == meta.id && row.season == season && row.episode == episode {
                finished[rowKey] = row
            }
            for (rowKey, row) in transientOverrides
            where finished[rowKey] == nil
                && row.metaID == meta.id && row.season == season && row.episode == episode {
                finished[rowKey] = row
            }
        }
        for rowKey in finished.keys {
            items.removeValue(forKey: rowKey)
            // Retire the periodic row too. Without this, `save()` folds it back
            // into the snapshot and the finished title returns to Continue
            // Watching on the next launch — and `serviceBackedForSync()` pushes it
            // back to the account right after `onRemove` asked for a delete.
            // (A pull before the delete lands: the watched mark, newer than
            // the row, keeps it out: `episodeWatchedAfter`.)
            transientOverrides.removeValue(forKey: rowKey)
        }
        if !suppressChange {
            if !finished.isEmpty { onRemove?(accountDeleteKeys(for: Array(finished.values))) }
            onFinished?(meta, video)
        }
        if shouldSave {
            self.save()
            if !suppressChange { onLocalUpdate?() }
        }
    }

    func update(
        meta: MetaItem,
        video: MetaVideo?,
        streamURL: String?,
        position: Double,
        duration: Double,
        signature: StreamSignature? = nil,
        finished: Bool = false
    ) {
        guard duration.isFinite,
              position.isFinite,
              duration > 60,
              duration <= Self.maxProgressSeconds,
              position > 0 else { return }
        let key = Self.key(metaID: meta.id, video: video)
        if finished || position >= WatchProgress.finishPoint(duration: duration, episode: video != nil) {
            markFinished(meta: meta, video: video, save: false)
        } else {
            items[key] = WatchProgress(
                id: key,
                metaID: meta.id,
                type: meta.type,
                name: meta.name,
                poster: meta.poster,
                background: meta.background,
                logo: meta.logo,
                season: video?.season,
                episode: video?.episode,
                episodeTitle: video?.title,
                episodeThumbnail: video?.thumbnail,
                positionSeconds: position,
                durationSeconds: duration,
                streamURL: streamURL,
                streamSignature: signature ?? items[key]?.streamSignature,
                updatedAt: Date(),
                syncSource: "nuvio"
            )
            // `items` now carries the newest position for this key, so the
            // periodic override is stale — retire it instead of accumulating.
            transientOverrides.removeValue(forKey: key)
            // Watching it again is an undo of "remove from Continue Watching".
            clearRemoval(metaID: meta.id)
        }
        save()
        if !suppressChange { onLocalUpdate?() }
    }

    /// Periodic in-playback save: persists to disk (crash safety) WITHOUT
    /// touching the published `items` — publishing re-rendered the whole Home
    /// screen sitting behind the player on every save, a periodic playback
    /// hiccup. The player's teardown/exit paths call the normal `update`,
    /// which publishes once and brings the UI up to date.
    func updateTransient(
        meta: MetaItem,
        video: MetaVideo?,
        streamURL: String?,
        position: Double,
        duration: Double,
        signature: StreamSignature? = nil
    ) {
        guard duration.isFinite,
              position.isFinite,
              duration > 60,
              duration <= Self.maxProgressSeconds,
              position > 0,
              position < WatchProgress.finishPoint(duration: duration, episode: video != nil) else { return }
        let key = Self.key(metaID: meta.id, video: video)
        // Watching it again lifts a removal, as the publishing `update()`
        // does: `serviceBackedForSync` would otherwise refuse to upload it.
        clearRemoval(metaID: meta.id)
        var snapshot = items
        snapshot[key] = WatchProgress(
            id: key,
            metaID: meta.id,
            type: meta.type,
            name: meta.name,
            poster: meta.poster,
            background: meta.background,
            logo: meta.logo,
            season: video?.season,
            episode: video?.episode,
            episodeTitle: video?.title,
            episodeThumbnail: video?.thumbnail,
            positionSeconds: position,
            durationSeconds: duration,
            streamURL: streamURL,
            streamSignature: signature ?? items[key]?.streamSignature,
            updatedAt: Date(),
            syncSource: "nuvio"
        )
        transientOverrides[key] = snapshot[key]
        persist(snapshot, shelf: nil)
    }

    func remove(id: String) {
        guard let row = items.removeValue(forKey: id) else { return }
        AppProbe.data("cw remove \(id)")
        transientOverrides.removeValue(forKey: id)
        // Deliberately NO show-level removal record here: this path's callers
        // are internal cleanups (dropping the optimistic row after an external
        // player failed to start). The user-facing "Remove from Continue
        // Watching" goes through `removeShow`, which does record.
        save()
        if !suppressChange {
            onRemove?(accountDeleteKeys(for: [row]))
            onLocalUpdate?()
        }
    }

    /// - Returns: the keys to delete on the account for everything cleared (see
    ///   `accountDeleteKeys`).
    @discardableResult
    /// `keepRemovals` false (an account switch): the removals go too, or
    /// they'd keep the incoming account's shows off the row.
    func clearAllProgress(notify: Bool = true, keepRemovals: Bool = true) -> [String] {
        // Invalidate any in-flight async `load()`. It captured its blob BEFORE
        // this clear, so its continuation would otherwise see `items` empty and
        // repopulate it from the retired account's snapshot — and the next save
        // (and the new account's first push) would write that history back.
        loadGeneration &+= 1
        let removedKeys = Array(items.keys)
        let removedRows = Array(items.values)
        if !keepRemovals {
            removedShows.removeAll()
            saveRemovedShows()
        }
        guard !removedKeys.isEmpty || !keepRemovals else { return [] }
        items.removeAll()
        // Periodic in-playback rows are part of "all progress" too — leaving
        // them behind let the very next save re-materialise the history the
        // user just cleared.
        transientOverrides.removeAll()
        rebuildContinueFractions()
        // Go through the serializing writer instead of clearing the key
        // directly: a save queued moments ago would otherwise land AFTER this
        // and restore the cleared history.
        persist([:], shelf: nil)
        guard !removedKeys.isEmpty else { return [] }
        let accountKeys = accountDeleteKeys(for: removedRows)
        if notify && !suppressChange {
            onRemove?(accountKeys)
            onLocalUpdate?()
        }
        return accountKeys
    }

    /// What a Continue Watching row plays as (Select, Start Over, Choose
    /// Source): its id and type repaired from what sync sources leave behind
    /// — `tmdb:` ids (Cinemeta and the stream add-ons only speak `tt`), rows
    /// typed "tv", "show" or "anime", a season and episode only in the key —
    /// and the stored row moved to the repaired key, so playing it doesn't
    /// fork a second card.
    func playIdentity(for progress: WatchProgress) async -> (MetaItem, MetaVideo?) {
        // "tv", "show", "anime" too: tested as `!= "series"`, those went down
        // TMDB's movie endpoint and into `/stream/tv/…` (no sources).
        let isSeries = ["series", "tv", "show", "tvshow", "anime"].contains(progress.type.lowercased())
        // A synced row can carry no season or episode while its key still
        // spells them ("tt123:2:5"); without them it asked for the show's
        // streams (none for a series).
        var season = progress.season
        var episode = progress.episode
        if isSeries, season == nil || episode == nil {
            let parts = progress.id.split(separator: ":")
            if parts.count >= 3, let s = Int(parts[parts.count - 2]), let e = Int(parts[parts.count - 1]) {
                season = s
                episode = e
            }
        }
        var metaID = progress.metaID
        if metaID.hasPrefix("tmdb:"), let n = Int(metaID.dropFirst("tmdb:".count)),
           let tt = await TMDBService.imdbID(tmdbID: n, isMovie: !isSeries) {
            metaID = tt
        }
        // The episode's id built from its parts, not trusted from the row: a
        // synced row's falls back to the bare show id when the account sent
        // none. Only for `tt` shows; other id schemes and films as they are.
        var episodeID = progress.id
        if metaID.hasPrefix("tt"), let season, let episode {
            episodeID = ShowParts.videoID(metaID, season: season, episode: episode)
        } else if metaID != progress.metaID, !isSeries {
            // A film's `tmdb:` → `tt`: its id is the film's. Never a series
            // (with no episode to recover it would collapse to the show's).
            episodeID = metaID
        }
        if episodeID != progress.id || metaID != progress.metaID {
            recanonicalize(oldID: progress.id, newID: episodeID, newMetaID: metaID)
        }
        // Only "series" and "movie" exist in a stream add-on's path.
        let meta = MetaItem(id: metaID, type: isSeries ? "series" : "movie", name: progress.name,
                            poster: progress.poster, background: progress.background, logo: progress.logo)
        let video = season != nil || episode != nil
            ? MetaVideo(id: episodeID, title: progress.episodeTitle, season: season, episode: episode)
            : nil
        return (meta, video)
    }

    /// Rewrite a progress entry's identifiers to their canonical IMDb (`tt`)
    /// form, preserving position/timestamps. Used when resuming a TMDB-sourced
    /// item whose stored `tmdb:` key can't be served by Cinemeta/Torrentio —
    /// without this the migrated playback would save under the new key and
    /// leave the old `tmdb:` entry behind as a duplicate Continue Watching card.
    func recanonicalize(oldID: String, newID: String, newMetaID: String) {
        guard oldID != newID, let existing = items[oldID] else { return }
        items.removeValue(forKey: oldID)
        transientOverrides.removeValue(forKey: oldID)
        // A row already under the canonical key that is NEWER is the better
        // copy — the migration must not roll it back to this older one.
        let canonicalIsNewer = items[newID].map { $0.updatedAt > existing.updatedAt } ?? false
        if !canonicalIsNewer {
            // Carry episodeThumbnail and newEpisodeCount too: rebuilding without them
            // made a tmdb:→tt: migrated card drop back to the show poster (and lose
            // its "new episode" pip) the moment the key was canonicalized.
            items[newID] = WatchProgress(
                id: newID, metaID: newMetaID, type: existing.type, name: existing.name,
                poster: existing.poster, background: existing.background, logo: existing.logo,
                season: existing.season, episode: existing.episode, episodeTitle: existing.episodeTitle,
                episodeThumbnail: existing.episodeThumbnail,
                positionSeconds: existing.positionSeconds, durationSeconds: existing.durationSeconds,
                streamURL: existing.streamURL, streamSignature: existing.streamSignature,
                updatedAt: existing.updatedAt,
                syncSource: existing.syncSource,
                newEpisodeCount: existing.newEpisodeCount
            )
        }
        save()
        if !suppressChange {
            // Delete the stale tmdb: key server-side. Nothing is deleted when the
            // account names both keys' row the same (`_s2e2` → `tt…:2:2`): that
            // row IS the canonical entry, and deleting it on the way into the
            // player took the episode off the account — so leaving before the
            // player saved again dropped it and the card fell back to an
            // earlier episode.
            let accountKeys = accountDeleteKeys(for: [existing])
            if !accountKeys.isEmpty { onRemove?(accountKeys) }
            onLocalUpdate?()     // push the canonical entry
        }
    }

    /// Removes every stored entry for a show (all episodes), the way "Remove
    /// from Continue Watching" works on Netflix/Hulu. Deleting just the visible
    /// episode would leave the show's other episodes behind, so the card would
    /// immediately reappear with a different episode.
    /// `notifySync` must be passed ONLY from an explicit user action ("Remove
    /// from Continue Watching") — it kicks a full sync of the removal, which
    /// no internal cleanup/migration should do.
    func removeShow(metaID: String, notifySync: Bool = false) {
        AppProbe.data("cw removeShow \(metaID) notify=\(notifySync.probe)")
        // Suppress the Next Up suggestion too, even when there is nothing
        // stored to delete. A Next Up card is synthesised from watched history
        // and has no progress row, so this method used to bail immediately and
        // the card the user asked to remove simply stayed on screen.
        // Only for a real user action — an internal merge/cleanup removing rows
        // is not the user saying "stop suggesting this".
        if !suppressChange {
            // Remembered across launches, so no source can hand the show
            // back until it is watched again.
            recordRemoval(metaID: metaID)
        }
        let removedRows = items.values.filter { $0.metaID == metaID }
        let removedKeys = removedRows.map(\.id)
        guard !removedKeys.isEmpty else {
            if !suppressChange {
                onRemove?([metaID])
                if notifySync { for hook in onTrackerProgressRemove { hook(metaID) } }
                onLocalUpdate?()
            }
            return
        }
        for key in removedKeys {
            items.removeValue(forKey: key)
            transientOverrides.removeValue(forKey: key)
        }
        save()
        if !suppressChange {
            onRemove?(accountDeleteKeys(for: removedRows))
            if notifySync { for hook in onTrackerProgressRemove { hook(metaID) } }
            onLocalUpdate?()
        }
    }

    // MARK: - Cheap poster lookups

    /// metaID → latest unfinished fraction. Maintained on every mutation so
    /// poster cards can look their progress up in O(1) — computing
    /// `continueWatching` (scan + sort) per card per render was measurable
    /// jank on the A10X.
    private(set) var continueFractions: [String: Double] = [:]

    private func rebuildContinueFractions() {
        // Ties broken by (updatedAt, id), matching `continueWatching` exactly.
        // With `existing.0 >= item.updatedAt` the winner among equal timestamps
        // was whichever row the (unordered) dictionary happened to yield first,
        // while the Continue Watching card picked the highest id — so for
        // batch-imported rows sharing a timestamp a poster's progress bar
        // showed a DIFFERENT episode's fraction than the card for that show.
        var latest: [String: (updatedAt: Date, id: String, fraction: Double)] = [:]
        for item in items.values where !item.isFinished {
            if let existing = latest[item.metaID],
               (existing.updatedAt, existing.id) >= (item.updatedAt, item.id) { continue }
            latest[item.metaID] = (item.updatedAt, item.id, item.fraction)
        }
        continueFractions = latest.mapValues { $0.fraction }
    }

    /// Bumped by `setProfile`/`clearAllProgress`. An async `load()` captured its
    /// blob before an intentional clear; the continuation checks this so it
    /// cannot repopulate `items` from the stale snapshot (see clearAllProgress).
    private var loadGeneration = 0

    private func load() {
        loadRemovedShows()
        guard let data = UserDefaults.standard.data(forKey: storageKey) else {
            items = [:]
            finishLoadHousekeeping()
            return
        }
        // Decode + sanitize OFF the main actor, publish when it lands — same
        // rationale and race guards as WatchedStore.load(): the content
        // stores' init-time decodes ran serially on the main thread before
        // first frame, the dominant launch cost on the A8.
        let key = storageKey
        let expectedProfile = profileID
        let generation = loadGeneration
        Task.detached(priority: .userInitiated) {
            let decoded = try? JSONDecoder().decode([String: WatchProgress].self, from: data)
            let sanitized = decoded.map { raw in
                raw.compactMapValues { Self.sanitized($0) }
                    .filter { _, item in item.syncSource != nil }
            }
            await MainActor.run { [weak self] in
                guard let self, self.profileID == expectedProfile,
                      self.loadGeneration == generation else { return }
                guard let decoded, let sanitized else {
                    // An UNREADABLE blob is not an empty one. Treating it as
                    // empty let the first save overwrite the whole history
                    // with one row (and the deletion reconcile then removed
                    // the rest from the account). Keep the bytes recoverable
                    // before anything writes over them.
                    UnreadableBlobGuard.preserve(data, key: key)
                    if self.items.isEmpty { self.items = [:] }
                    self.finishLoadHousekeeping()
                    return
                }
                var needsSave = sanitized.count != decoded.count
                if self.items.isEmpty {
                    self.items = sanitized
                } else {
                    // A write beat the decode (an early playback save, a fast
                    // merge): keep the newer in-memory rows, fold the
                    // persisted ones in underneath, re-persist the union.
                    self.items.merge(sanitized) { current, _ in current }
                    needsSave = true
                }
                // A show's part found since they were saved (`ShowParts`).
                if self.items.values.contains(where: { $0.shown.metaID != $0.metaID }) {
                    self.items = self.items.mapValues(\.shown)
                    needsSave = true
                }
                // save() redoes the fraction rebuild + Top Shelf export.
                if needsSave { self.save() } else { self.finishLoadHousekeeping() }
            }
        }
    }

    /// The post-load bookkeeping the old synchronous `load()` ran in a defer:
    /// rebuild the fraction index and refresh the Top Shelf snapshot so the
    /// tvOS home shelf reflects Continue Watching immediately (save() only
    /// fires during playback).
    private func finishLoadHousekeeping() {
        rebuildContinueFractions()
    }

    private func save() {
        rebuildContinueFractions()
        // Encode + persist OFF the main thread: serializing the whole history
        // and writing UserDefaults on main was part of the periodic playback
        // hiccup (this runs every 30s while a video plays).
        // Fold in any periodic in-playback saves `items` doesn't know about,
        // but never over a row `items` has more recent news about (the exit
        // path publishes a real update, and a remote merge can supersede too).
        var snapshot = items
        for (key, transient) in transientOverrides {
            guard let live = snapshot[key] else { snapshot[key] = transient; continue }
            if transient.updatedAt > live.updatedAt { snapshot[key] = transient }
        }
        // (The Top Shelf follows `ContinueWatching`, made from these.)
        persist(snapshot, shelf: nil)
    }
}

/// Serializes progress writes off the main actor. Encoding and writing happen
/// outside the main actor (serializing the whole history on main was itself a
/// playback hiccup), so two saves can be in flight at once — an actor plus a
/// monotonic sequence keeps the OLDER snapshot from landing last and undoing
/// the newer one.
private actor ProgressPersister {
    static let shared = ProgressPersister()
    /// Per STORAGE KEY, not global. One counter compared across different
    /// profiles' keys meant a burst of writes to several profiles — which is
    /// exactly what an account switch does — could drop a whole profile's write
    /// as "out of order" when it was simply for a different key, silently
    /// leaving that profile's history on disk.
    private var lastSequence: [String: UInt64] = [:]

    func write(_ snapshot: [String: WatchProgress], key: String,
               sequence: UInt64, shelf: [TopShelfExporter.Entry]?,
               shelfSequence: UInt64) async {
        guard sequence > (lastSequence[key] ?? 0) else { return }
        lastSequence[key] = sequence
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: key)
        if let shelf { await TopShelfExporter.writeOrdered(shelf, sequence: shelfSequence) }
    }
}

/// A persisted blob that no longer decodes must not be mistaken for "nothing
/// saved": the next save would overwrite it and the history is gone. Copy the
/// raw bytes aside (once) under `<key>.unreadable` so they stay recoverable.
enum UnreadableBlobGuard {
    /// Copies go to a FILE under Application Support, not back into the
    /// defaults domain: doubling a large blob there would push the domain
    /// toward the CFPreferences size abort the collections store already met.
    /// One copy per key, kept until a human looks at it.
    static func preserve(_ data: Data, key: String) {
        // CACHES, not Application Support: tvOS does not provide an
        // Application Support directory, so this whole guard was writing into
        // a path that never existed and silently preserved NOTHING — on every
        // store that relies on it (progress, watched, library, ratings, home
        // layout). Caches is the same directory CollectionsStore moved its
        // library to for exactly this reason.
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return }
        let dir = base.appendingPathComponent("cue-unreadable", isDirectory: true)
        let file = dir.appendingPathComponent(key + ".json")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try data.write(to: file, options: .atomic)
            NSLog("[CueStore] %@ did not decode (%d bytes) — kept a copy at %@",
                  key, data.count, file.path)
        } catch {
            NSLog("[CueStore] %@ did not decode and the copy failed: %@", key, String(describing: error))
        }
    }
}

// MARK: - Continue Watching

/// CONTINUE WATCHING, ONE LIST FOR EVERY SCREEN (2026-11-29): Home's row,
/// its hold menu and Select, the Top Shelf and the launch's stills all read
/// `entries`. One card a show: the episode you're in the middle of, else
/// the next (`SeriesEpisodes.upNext`, Details' Play's rule too), a film
/// while it's unfinished. Made from the stores and the shows' episode lists
/// (`SeriesEpisodes.known`) in one pass, so finishing an episode swaps its
/// card for the next in one change: removing its row, then adding the next
/// once up to twenty lists had loaded, was two changes, the second held
/// while focus sat in the row. Before, Home, the Top Shelf and Details each
/// worked it out their own way.
@MainActor
final class ContinueWatching: ObservableObject {
    static let shared = ContinueWatching()

    /// In the row's order (the setting's).
    @Published private(set) var entries: [WatchProgress] = []
    /// metaID → episodes aired since you started the show, ahead of you ("+N").
    @Published private(set) var newEpisodeCounts: [String: Int] = [:]
    /// Shows with every aired episode watched (Hide Watched Titles).
    @Published private(set) var finishedShows: Set<String> = []

    /// A show gets a next-episode card only with something of it watched this recently.
    nonisolated static let nextUpWindow: TimeInterval = 30 * 86_400

    private weak var progress: ProgressStore?
    private weak var watched: WatchedStore?
    private weak var addons: AddonManager?
    private var sortMode: () -> ContinueWatchingSortMode = { .recentlyWatched }
    private var observers: [AnyCancellable] = []
    private var reasons: [String] = []
    private var generation = 0
    /// Episode lists asked for (once each until the hourly pass).
    private var asked: Set<String> = []
    /// The series the last list was made from.
    private var series: [(id: String, type: String)] = []
    private var ticker: Task<Void, Never>?

    func attach(progress: ProgressStore, watched: WatchedStore, addons: AddonManager,
                sortMode: @escaping () -> ContinueWatchingSortMode) {
        self.progress = progress
        self.watched = watched
        self.addons = addons
        self.sortMode = sortMode
        observers = [
            progress.$items.dropFirst().sink { [weak self] _ in self?.refresh("progress") },
            watched.$items.dropFirst().sink { [weak self] _ in self?.refresh("watched") },
            progress.$removedShowIDs.dropFirst().sink { [weak self] _ in self?.refresh("removed") },
        ]
        // A new episode airs on its day, which no store notices: hourly,
        // the shows' lists asked again (what's on disk at once, fetched
        // anew behind it once an hour old) and the list made again.
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard let self else { return }
                self.asked.removeAll()
                self.load(self.series, revalidate: true)
            }
        }
        refresh("attached")
    }

    /// Made again on the next turn of the run loop: the changes of one
    /// action (a finish: its row out, its watched mark in) count once.
    func refresh(_ reason: String) {
        reasons.append(reason)
        guard reasons.count == 1 else { return }
        DispatchQueue.main.async { [weak self] in self?.make() }
    }

    /// Made now and waited on (the launch's stills).
    func current() async -> [WatchProgress] {
        reasons.append("asked")
        await makeNow()
        return entries
    }

    private func make() { Task { await makeNow() } }

    private func makeNow() async {
        guard let progress, let watched, !reasons.isEmpty else { reasons = []; return }
        let reason = Array(Set(reasons)).sorted().joined(separator: ", ")
        reasons = []
        generation += 1
        let made = generation
        let rows = Array(progress.items.values)
        let marks = Array(watched.items.values)
        let removed = progress.removedShowIDs
        let lists = SeriesEpisodes.known
        let mode = sortMode()
        let result = await Task.detached(priority: .userInitiated) {
            Self.derive(rows: rows, marks: marks, removed: removed, lists: lists, now: Date())
        }.value
        guard made == generation else { return }
        let ordered = Self.ordered(result.entries, mode)
        if ordered != entries {
            entries = ordered
            AppProbe.data("cw list (\(reason)): \(ordered.count) · " + ordered.prefix(4).map { row in
                "\(row.name)\(row.season.map { " S\($0)" } ?? "")\(row.episode.map { "E\($0)" } ?? "")"
                    + (row.positionSeconds > 0 ? " \(Int(row.fraction * 100))%" : " next")
            }.joined(separator: ", ") + (result.missing.isEmpty ? "" : " · \(result.missing.count) lists to load"))
            exportTopShelf()
        }
        if result.counts != newEpisodeCounts { newEpisodeCounts = result.counts }
        if result.finished != finishedShows { finishedShows = result.finished }
        series = result.series
        load(result.missing)
    }

    /// The Top Shelf mirrors the row.
    func exportTopShelf() {
        let shelf = TopShelfExporter.entries(from: entries)
        let ticket = TopShelfExporter.nextSequence()
        Task.detached(priority: .utility) { await TopShelfExporter.writeOrdered(shelf, sequence: ticket) }
    }

    /// Shows whose episode list isn't in yet: looked up (the same lookup
    /// as Details', its parts too), then the list made again.
    private func load(_ missing: [(id: String, type: String)], revalidate: Bool = false) {
        let wanted = missing.filter { !asked.contains($0.id) }
        guard !wanted.isEmpty, let addons else { return }
        asked.formUnion(wanted.map(\.id))
        // Every one asked for, 40 at a time (only the first 40 were, the
        // rest marked asked and left until the hourly pass), the list made
        // again after each batch so cards come as their lists do.
        Task { [weak self] in
            var start = 0
            while start < wanted.count {
                let batch = wanted[start..<min(start + 40, wanted.count)]
                start += batch.count
                await withTaskGroup(of: Void.self) { group in
                    for show in batch {
                        group.addTask { @MainActor in
                            _ = await SeriesEpisodes.fullMeta(for: MetaItem(id: show.id, type: show.type, name: ""),
                                                              addonManager: addons,
                                                              revalidateAfter: revalidate ? 3600 : nil)
                        }
                    }
                }
                guard let self else { return }
                self.refresh(revalidate ? "hourly" : "lists")
            }
        }
    }

    private static func ordered(_ rows: [WatchProgress], _ mode: ContinueWatchingSortMode) -> [WatchProgress] {
        let byRecency = rows.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        switch mode {
        case .recentlyWatched: return byRecency
        case .streamingStyle: return byRecency.filter(\.isStarted) + byRecency.filter { !$0.isStarted }
        }
    }

    struct Derived: Sendable {
        var entries: [WatchProgress] = []
        var counts: [String: Int] = [:]
        var finished: Set<String> = []
        var missing: [(id: String, type: String)] = []
        var series: [(id: String, type: String)] = []
    }

    /// The list from the stores' contents, off the main thread.
    nonisolated static func derive(rows: [WatchProgress], marks: [WatchedItem], removed: Set<String>,
                                   lists: [String: MetaItem], now: Date) -> Derived {
        var out = Derived()
        let windowStart = now.addingTimeInterval(-nextUpWindow)
        var rowsByShow: [String: [WatchProgress]] = [:]
        for row in rows { rowsByShow[row.metaID, default: []].append(row) }
        var marksByShow: [String: [SeasonEpisode: Date]] = [:]
        var lastMark: [String: Date] = [:]
        var markType: [String: String] = [:]
        for mark in marks {
            guard let season = mark.season, let episode = mark.episode else { continue }
            marksByShow[mark.contentID, default: [:]][SeasonEpisode(season: season, episode: episode)] = mark.watchedAt
            lastMark[mark.contentID] = max(lastMark[mark.contentID] ?? .distantPast, mark.watchedAt)
            markType[mark.contentID] = mark.contentType
        }
        // Shows with an unfinished row, and shows watched lately.
        var shows = Set(rows.filter { !$0.isFinished }.map(\.metaID))
        for (id, at) in lastMark where at >= windowStart && !removed.contains(id) { shows.insert(id) }

        for id in shows {
            let showRows = rowsByShow[id] ?? []
            let unfinished = showRows.filter { !$0.isFinished }
            let latestRow = unfinished.max { ($0.updatedAt, $0.id) < ($1.updatedAt, $1.id) }
            let showMarks = marksByShow[id] ?? [:]
            let isSeries = showRows.contains { $0.season != nil } || !showMarks.isEmpty
            guard isSeries else {
                if let latestRow { out.entries.append(latestRow) }
                continue
            }
            let type = showRows.first?.type ?? markType[id] ?? "series"
            out.series.append((id, type))
            let watchedAt = { (season: Int, episode: Int?) -> Date? in
                episode.flatMap { showMarks[SeasonEpisode(season: season, episode: $0)] }
            }
            let lastActivity = max(lastMark[id] ?? .distantPast, showRows.map(\.updatedAt).max() ?? .distantPast)
            guard let meta = lists[id] else {
                // The list not in yet: the row as it is, unless watched past
                // since; asked for.
                out.missing.append((id, type))
                if let latestRow, let season = latestRow.season, let episode = latestRow.episode,
                   !showMarks.contains(where: { $0.key >= SeasonEpisode(season: season, episode: episode)
                       && $0.value > latestRow.updatedAt }) {
                    out.entries.append(latestRow)
                }
                continue
            }
            let all = SeriesEpisodes.inPlayOrder(meta)
            let count = newEpisodeCount(all, marks: showMarks, rows: showRows, now: now)
            if count > 0 { out.counts[id] = count }
            let aired = all.filter { ($0.season ?? 0) > 0 && ($0.airedDate.map { $0 <= now } ?? true) }
            if !aired.isEmpty, aired.allSatisfy({ watchedAt($0.season ?? 0, $0.episode) != nil }) {
                out.finished.insert(id)
            }
            let next = SeriesEpisodes.upNext(in: all, rows: showRows, watchedAt: watchedAt)
            // A row whose episode the list doesn't number (another
            // numbering), newer than every mark: still what you're watching.
            if case .resume = next {} else if let latestRow, latestRow.updatedAt > lastMark[id] ?? .distantPast,
               !all.contains(where: { $0.season == latestRow.season && $0.episode == latestRow.episode }) {
                out.entries.append(stamped(latestRow, count))
                continue
            }
            switch next {
            case .resume(_, let row):
                out.entries.append(stamped(row, count))
            case .start(let episode):
                guard !removed.contains(id), lastActivity >= windowStart else { continue }
                out.entries.append(nextRow(meta: meta, id: id, episode: episode, lastActivity: lastActivity,
                                           count: count, now: now))
            case nil:
                break
            }
        }
        return out
    }

    private nonisolated static func stamped(_ row: WatchProgress, _ count: Int) -> WatchProgress {
        var copy = row
        copy.newEpisodeCount = count
        return copy
    }

    /// The card for an episode not started: dated by the show's last
    /// activity, or the day it aired when that's later (newly out, it comes
    /// up front).
    private nonisolated static func nextRow(meta: MetaItem, id: String, episode: MetaVideo, lastActivity: Date,
                                            count: Int, now: Date) -> WatchProgress {
        var episodeID = episode.id
        if id.hasPrefix("tt"), let s = episode.season, let e = episode.episode {
            episodeID = ShowParts.videoID(id, season: s, episode: e)
        }
        var availableAt = lastActivity
        if let aired = episode.airedDate, aired > lastActivity, aired <= now { availableAt = aired }
        return WatchProgress(
            id: episodeID, metaID: id, type: "series", name: meta.name,
            poster: meta.poster, background: meta.background, logo: meta.logo,
            season: episode.season, episode: episode.episode, episodeTitle: episode.title,
            episodeThumbnail: episode.thumbnail,
            positionSeconds: 0, durationSeconds: 1, streamURL: nil, updatedAt: availableAt,
            newEpisodeCount: count,
            airsAt: episode.hasAired ? nil : (episode.airedDate ?? .distantFuture)
        )
    }

    /// Episodes ahead of the furthest one reached (watched or started),
    /// aired since you started the show: a back catalogue isn't being
    /// behind, nor is the episode you're in. No air date: not counted.
    private nonisolated static func newEpisodeCount(_ all: [MetaVideo], marks: [SeasonEpisode: Date],
                                                   rows: [WatchProgress], now: Date) -> Int {
        var reached = Set(marks.keys)
        for row in rows { if let s = row.season, let e = row.episode { reached.insert(SeasonEpisode(season: s, episode: e)) } }
        guard let startedAt = (Array(marks.values) + rows.map(\.updatedAt)).min(), !reached.isEmpty else { return 0 }
        var furthest: SeasonEpisode?
        for episode in all {
            guard let s = episode.season, let e = episode.episode,
                  let aired = episode.airedDate, aired <= now else { continue }
            let point = SeasonEpisode(season: s, episode: e)
            if reached.contains(point), furthest.map({ point > $0 }) ?? true { furthest = point }
        }
        guard let furthest else { return 0 }
        return all.reduce(into: 0) { total, episode in
            guard let s = episode.season, let e = episode.episode, SeasonEpisode(season: s, episode: e) > furthest,
                  let aired = episode.airedDate, aired > startedAt, aired <= now else { return }
            total += 1
        }
    }
}
