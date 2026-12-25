import Combine
import SwiftUI
import UIKit

/// THE LAUNCH: on a cold start, under the launch curtain (the app's background,
/// as the launch screen, and a line saying what's under way — `status`),
/// Home gets ready: its saved rows, then the minimum — every catalog fresh
/// and the Nuvio pull, the billboard's picks from those, what the first
/// screen draws and one press reaches (`minimumJobs`) — and Home is built
/// under it. Then the rest of Home, nearest first (`deep`, `LoadQueue`),
/// until `minimum` has passed; it goes on behind Home. The curtain waits
/// for the minimum however long it takes, up to `ceiling`. Then the
/// curtain fades into Home; input
/// comes back with the fade (`lift`). Every step logs a count and its time to
/// the probe.
/// "Who's watching?" (`ProfileGate`) is the curtain from its first frame,
/// one profile or more (a choice always: Add Profile is there): the preload
/// runs under it for the last profile (focus starts there, picked by itself
/// after a rest); another one picked, the same steps again for it
/// (`restart`); not ready, its avatar waits in the middle over the status
/// line; ready, it flies to the top bar as Home dissolves in (`gateLanded`). The same gate after 4 hours
/// away (`resume`) and from the top bar's avatar (`topBar`, Back closes it).
@MainActor
final class LaunchPreloader: ObservableObject {
    static let shared = LaunchPreloader()

    /// Over the app, input off — until everything's ready (or the gate has
    /// landed).
    @Published private(set) var curtain = true
    /// Under the picked avatar while Home gets ready (`ProfileGate`), the
    /// stage's style (`SweepLine`): starts calm (`lines`), then crossfades
    /// into coarse phase labels + subtle progress bar once the wait passes `detailDelay`.
    @Published private(set) var status = LaunchPreloader.lines[0]
    @Published private(set) var phaseText = ""
    @Published private(set) var loadProgress: Double = 0
    @Published private(set) var showDetails = false
    static let lines = ["Assembling the lineup", "Gathering the cast", "Aligning the satellites"]
    static let detailDelay: Double = 2.2

    var displayStatus: String { showDetails && !phaseText.isEmpty ? phaseText : status }

    enum GateMode { case launch, resume, topBar }
    /// "Who's watching?" on the curtain.
    @Published private(set) var gate: GateMode?
    /// Home is ready for the active profile (the preload done) — the gate's
    /// picked avatar flies once it is.
    @Published private(set) var ready = false
    /// The gate closed: true when a profile was picked (focus to the
    /// billboard), false when Back closed it (focus back on the avatar).
    var onGateClosed: (Bool) -> Void = { _ in }

    /// No artificial launch delay once minimum jobs are ready (`0`).
    static let minimum: Double = 0
    /// The safety ceiling: the curtain waits for the minimum however long
    /// it takes — only a broken network gets here; then placeholders.
    static let ceiling: Double = 45
    /// The account's sync (Continue Watching, library), waited for at launch.
    weak var sync: NuvioSyncManager?
    /// Away this long, the gate asks again.
    static let awayForGate: TimeInterval = 4 * 60 * 60

    private var started = false
    private var finished = false
    private var stepsStarted = CACurrentMediaTime()
    private let launchedAt = Date()

    /// The launch's account pull done (or none to wait for): Home's rows
    /// decide whether they're due only then — decided before it, a due
    /// build ran on the history not yet in ("taste from 1 titles") and the
    /// rows stayed that way. 10 s at most.
    func historySettled() async {
        let begun = CACurrentMediaTime()
        var sawSyncing = false
        while CACurrentMediaTime() - begun < 10 {
            if let sync {
                guard sync.signedIn else { return }
                if let at = sync.lastSyncedAt, at >= launchedAt { return }
                if sync.isSyncing { sawSyncing = true } else if sawSyncing { return }
            } else if CACurrentMediaTime() - begun > 3 {
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
    private var elapsed: Double { CACurrentMediaTime() - stepsStarted }
    private weak var home: HomeViewModel?
    private weak var addonManager: AddonManager?
    private weak var progress: ProgressStore?
    private weak var homeSettings: HomeCatalogSettingsStore?
    private weak var tmdb: TMDBSettingsStore?
    private var generation = 0
    private var wentAwayAt: Date?

    func run(home: HomeViewModel, addonManager: AddonManager, progress: ProgressStore,
             homeSettings: HomeCatalogSettingsStore, tmdb: TMDBSettingsStore) {
        guard !started else { return }
        started = true
        self.home = home
        self.addonManager = addonManager
        self.progress = progress
        self.homeSettings = homeSettings
        self.tmdb = tmdb
        start(firstLaunch: true)
    }

    private func start(firstLaunch: Bool) {
        generation &+= 1
        let current = generation
        finished = false
        ready = false
        status = Self.lines.randomElement() ?? Self.lines[0]
        phaseText = ""
        loadProgress = 0.05
        showDetails = false
        stepsStarted = CACurrentMediaTime()
        Task { await FixedFocusBadges.prepareMarks() }
        Task { await PictureFaces.load() }
        LateLoads.warmUp()
        Task { await steps(firstLaunch: firstLaunch, generation: current) }
        Task {
            try? await Task.sleep(for: .seconds(Self.detailDelay))
            if current == generation, !finished { showDetails = true }
        }
        Task {
            try? await Task.sleep(for: .seconds(Self.ceiling))
            if current == generation { finish(note: "ceiling reached") }
        }
    }

    private func updateProgress(_ value: Double, phase: String? = nil) {
        let next = max(loadProgress, min(1, value))
        if next - loadProgress >= 0.01 || next == 1 { loadProgress = next }
        if let phase, phase != phaseText { phaseText = phase }
    }

    /// Covered by the welcome screen: the curtain just goes.
    func skip() {
        finish(note: "covered")
        lift()
    }

    private func finish(note: String) {
        guard !finished else { return }
        finished = true
        loadProgress = 1
        line(String(format: "Total     %.2f s  (%@)", elapsed, note))
        ready = true
        guard gate == nil else { return }
        // Uncovered already (`uncover`): only what the lift would start.
        if curtain { lift() } else { LateLoads.watch() }
    }

    /// Returns once the curtain has lifted (at once if it has), or the
    /// task is cancelled — a cancelled task's sleep returns at once, so the
    /// loop spun at full speed for as long as the curtain stayed (the gate).
    func lifted() async {
        while curtain, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Home's saved rows drawn under the curtain: from here the launch
    /// mostly waits on the network, the main thread nearly idle — the
    /// other tabs are built then (`buildTabsAhead`).
    private var homeDrawn = false
    func homeOnScreen() async {
        while !homeDrawn, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// The curtain fades into Home and input comes back.
    func lift() {
        guard curtain else { return }
        curtain = false
        LateLoads.watch()
        // The focus engine doesn't pick a focus by itself — the first press
        // only woke it. Asked to, once the page is enabled.
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            let window = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            window?.rootViewController?.setNeedsFocusUpdate()
            window?.rootViewController?.updateFocusIfNeeded()
            if let speed = Self.slowMotion { window?.layer.speed = speed }
        }
    }

    /// Dev: `-slowMo [speed]` — every Core Animation and UIKit animation in
    /// the app at that speed (0.1 by default) once the curtain lifts, to
    /// watch one. Timers keep real time.
    static let slowMotion: Float? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-slowMo") else { return nil }
        return arguments.dropFirst(at + 1).first.flatMap(Float.init) ?? 0.1
    }()

    // MARK: The gate

    /// Until the root has decided (its first appearance), the curtain shows
    /// the gate it expects — the gate from the first frame, no play before it.
    @Published private(set) var gateDecided = false
    func noGate() { gateDecided = true }

    /// "Who's watching?" over the app. At launch the preload carries on
    /// under it; coming back or from the top bar Home is already there.
    func showGate(_ mode: GateMode) {
        gateDecided = true
        guard gate == nil else { return }
        gate = mode
        curtain = true
        if mode != .launch {
            ready = true
        }
    }

    /// The gate asks this profile's PIN at once (a Top Shelf card of a
    /// locked one).
    @Published var asksPIN: Int?

    /// Away long enough for the gate, before `cameBack` has decided (a link
    /// may come first).
    var gateDue: Bool {
        wentAwayAt.map { Date().timeIntervalSince($0) >= Self.awayForGate } ?? false
    }

    /// A Top Shelf press: its profile is known, no "Who's watching?".
    /// Home not ready, the curtain stays (the stage goes over it); another
    /// profile than before, its Home gets ready the launch's way.
    func passGate(switched: Bool) {
        gateDecided = true
        wentAwayAt = nil
        gate = nil
        if switched, started {
            curtain = true
            start(firstLaunch: false)
        } else if ready {
            lift()
        }
    }

    /// Details over a Home still getting ready (from the Top Shelf): the
    /// curtain gone at once, back if Details is left before it is.
    func uncover() { setCurtain(false) }
    func coverAgain() { if !ready, gate == nil { setCurtain(true) } }
    private func setCurtain(_ on: Bool) {
        guard curtain != on else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { curtain = on }
    }

    /// A profile picked at the gate. Another one than before: the stores
    /// have switched (`setActive`) — its Home gets ready the launch's way,
    /// counted from the pick.
    func picked(switched: Bool) {
        guard switched else { return }
        line("Switch    profile picked at the gate")
        start(firstLaunch: false)
    }

    /// The picked avatar has landed on the top bar: the gate is gone.
    func gateLanded() {
        gate = nil
        asksPIN = nil
        lift()
        onGateClosed(true)
    }

    /// Back at the gate opened from the top bar.
    func cancelGate() {
        guard gate == .topBar else { return }
        gate = nil
        asksPIN = nil
        lift()
        onGateClosed(false)
    }

    /// The app went to the background / came back: after `awayForGate`,
    /// the gate (if there is one to show — `needed`), at once (the system's
    /// play goes at once: the app's frame is ready). Back to the page: the
    /// page as it was.
    func wentAway() { wentAwayAt = Date() }
    func cameBack(needed: Bool) {
        defer { wentAwayAt = nil }
        if !curtain { deep() }
        guard let away = wentAwayAt else { return }
        let gateDue = needed && gate == nil && !curtain
            && Date().timeIntervalSince(away) >= Self.awayForGate
        guard gateDue else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { showGate(.resume) }
    }

    private func line(_ text: String) {
        PlayerProbe.event("launch", text)
    }

    private func steps(firstLaunch: Bool, generation current: Int) async {
        guard let home, let addonManager else { return }
        // The titles' records (`TitleRecords`): decoded off-main concurrently
        // while Home's saved rows and initial network wait run.
        async let recordsReady: Void = TitleRecords.shared.loadAsync()
        // ① From disk: Home's rows and billboard picks (Home reads its cache
        // as it's built under the curtain).
        var t = CACurrentMediaTime()
        let launchedAt = Date()
        // After a switch at the gate: the new profile's reload (`profileSwitched`)
        // — its rows and picks replace the old profile's.
        let loadedBefore = firstLaunch ? nil : home.loadedAt
        while home.entries.isEmpty, elapsed < 1.0 { try? await Task.sleep(for: .milliseconds(25)) }
        line(String(format: "Disk      rows %d · %.0f ms", home.entries.count, (CACurrentMediaTime() - t) * 1000))
        homeDrawn = true
        updateProgress(0.15, phase: "Syncing your account")

        // ② The minimum begins with the network: Home's rows (its own load,
        // started as it was built: the saved ones, made again when due) and
        // the account's pull (Continue Watching, library — `syncOnAppOpen`),
        // so Home shows the latest and nothing changes under you after the
        // curtain.
        t = CACurrentMediaTime()
        var sawSyncing = false
        func catalogsIn() -> Bool { home.loadedAt != nil && home.loadedAt != loadedBefore }
        func syncIn() -> Bool {
            guard let sync, sync.signedIn else { return true }
            if sync.isSyncing { sawSyncing = true; return false }
            if let at = sync.lastSyncedAt, at >= launchedAt { return true }
            return sawSyncing   // ended without a success (failed, abandoned)
        }
        while current == generation {
            let catalogs = catalogsIn(), synced = syncIn()
            if catalogs, synced { break }
            if !synced {
                updateProgress(catalogs ? 0.35 : 0.20, phase: "Syncing your account")
            } else {
                updateProgress(0.35, phase: "Building today's rows")
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard current == generation else { return }
        line(String(format: "Network   rows and sync · %.0f ms", (CACurrentMediaTime() - t) * 1000))
        updateProgress(0.55, phase: "Picking highlights")

        // The billboard's own picks, made from the fresh rows.
        t = CACurrentMediaTime()
        while !home.picksCurrent, current == generation { try? await Task.sleep(for: .milliseconds(25)) }
        guard current == generation else { return }
        // (Home's own: its first `BillboardPicks.count` — the model holds
        // every tab's.)
        let picks = home.billboard().map(\.item)
        let rows = home.entries
        line(String(format: "Picks     %d · %.0f ms", picks.count, (CACurrentMediaTime() - t) * 1000))
        updateProgress(0.65, phase: "Loading artwork")

        // One-time artwork (cheap), on the main actor — under the curtain.
        _ = StageArt.shade
        _ = FixedFocusCardEdge.shadowImage

        // ③ The rest of the minimum, through the queue (`LoadQueue`): what
        // the first screen draws and one press reaches — records, pictures.
        await recordsReady
        guard current == generation else { return }
        t = CACurrentMediaTime()
        let jobs = minimumJobs(picks: picks, rows: rows, addonManager: addonManager)
        let keys = jobs.map(\.key)
        LoadQueue.shared.add(jobs)
        while current == generation {
            let remaining = LoadQueue.shared.remainingCount(keys)
            if remaining == 0 { break }
            let done = max(0, keys.count - remaining)
            updateProgress(0.65 + 0.33 * Double(done) / Double(max(1, keys.count)), phase: "Loading artwork")
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard current == generation else { return }
        line(String(format: "Minimum   %d jobs · %.0f ms (at %.2f s)", jobs.count,
                    (CACurrentMediaTime() - t) * 1000, elapsed))
        // The first screen was drawn before its records: its badges now,
        // still under the curtain.
        NotificationCenter.default.post(name: TitleRecords.badgesSettled, object: nil)

        // ④ The rest of Home, nearest first, continues behind Home after lift.
        LoadQueue.shared.launchStartedAt = stepsStarted
        deep(force: true)
        if Self.minimum > 0, elapsed < Self.minimum {
            try? await Task.sleep(for: .seconds(Self.minimum - elapsed))
        }
        guard current == generation else { return }
        finish(note: "ready")
    }

    /// What the first screen draws and one press reaches: the billboard's
    /// first three titles (records, Details' data, picture, logo, colours),
    /// the first row's cards (records, posters), the first card of each of
    /// the 3 rows below in the box (its picture and logo), Continue
    /// Watching's episode stills.
    private func minimumJobs(picks: [MetaItem], rows: [HomeRow], addonManager: AddonManager) -> [LoadQueue.Job] {
        var jobs: [LoadQueue.Job] = []
        // The badges' Acclaimed and Hidden gem (from disk; the first time
        // ever, fetched).
        jobs.append(.init(key: "imdb-ratings", kind: "imdb ratings", lane: .data, band: .launch,
                          order: 0, source: "launch") { await IMDbRatings.ready() })
        func record(_ item: MetaItem) {
            jobs.append(.record(item, band: .launch, order: jobs.count, source: "launch"))
        }
        func picture(_ url: String?, _ size: CGFloat) {
            guard let url else { return }
            jobs.append(.picture(url, size, band: .launch, order: jobs.count, source: "launch"))
        }
        for item in picks.prefix(3) {
            record(item)
            picture(TMDBService.originalSize(item.background) ?? item.poster, PictureSize.screen)
            picture(item.logo, PictureSize.logo)
            if let addon = addonManager.metaAddons(for: item.type, id: item.id).first {
                jobs.append(.init(key: "meta:\(item.id)", kind: "meta", lane: .data, band: .launch,
                                  order: jobs.count, source: "launch") {
                    _ = await StremioAPI.warmMeta(addon: addon, type: item.type, id: item.id)
                })
            }
        }
        // In memory, as the cards read them (`HomeRow.cardPictures`; these
        // were the poster's and landscape's sizes, which no card here
        // reads): the first row's cards in view, the first card of the
        // next three (the box: its open card).
        func card(_ row: HomeRow, _ item: MetaItem) {
            for want in row.cardPictures(item) {
                jobs.append(.init(key: "card:\(want.url)|\(want.maxDimension)|\(want.fill.map { "\($0)" } ?? "")",
                                  kind: "picture", lane: .picture, band: .launch, order: jobs.count, source: "launch") {
                    await FixedFocusImages.preload(want.url, maxDimension: want.maxDimension, fill: want.fill)
                })
            }
        }
        for item in (rows.first?.items ?? []).prefix(8) {
            record(item)
            card(rows[0], item)
        }
        for row in rows.dropFirst().prefix(3) {
            guard let first = row.items.first else { continue }
            record(first)
            card(row, first)
        }
        if progress != nil, homeSettings != nil {
            jobs.append(.init(key: "stills", kind: "stills", lane: .data, band: .launch,
                              order: jobs.count, source: "launch") {
                let watching = Array(await ContinueWatching.shared.current().prefix(6))
                let stills = await EpisodePictures.shared.load(watching)
                await withTaskGroup(of: Void.self) { group in
                    for url in stills {
                        group.addTask { @MainActor in
                            _ = await ImageCache.shared.preload(url, maxDimension: PictureSize.landscape)
                        }
                    }
                }
            })
        }
        return jobs
    }

    /// The rest of Home behind the minimum, nearest first (`LoadQueue`'s
    /// deep band): Details for the billboard's first title and the rows'
    /// (`TitlePreloader`, as if focus rested on the billboard), every title's
    /// record (the billboard's and every row's: the badges and ratings are
    /// drawn from them at once, never late; the ratings asked of MDBList in
    /// batches first, 200 a request, so every title has them), and
    /// their pictures (each row's first 15) on
    /// disk at the size they show at — not decoded into memory (that would
    /// evict the first screen's). At launch, and coming back once an hour
    /// has passed; only what's a day old asks the network.
    private var deepAt: Date?
    private func deep(force: Bool = false) {
        guard let home else { return }
        if !force, let deepAt, Date().timeIntervalSince(deepAt) < 60 * 60 { return }
        deepAt = Date()
        let picks = home.billboard().map(\.item)
        let rows = home.entries
        let featured = HomeRow(id: Spotlight.featuredRowID, title: "Featured", items: picks)
        TitlePreloader.shared.focused(rows: [featured] + rows, row: 0, index: 0)
        var jobs: [LoadQueue.Job] = []
        // Every title's ratings in a few batched requests: the records below
        // then find them in MDBList's cache.
        let rated = picks + rows.flatMap(\.items)
        jobs.append(.init(key: "ratings", kind: "ratings", lane: .data, band: .deep, order: -1, source: "deep") {
            await MDBListService.prefetch(rated, settings: MDBListSettingsStore.current)
        })
        for (i, item) in picks.enumerated() {
            jobs.append(.record(item, band: .deep, order: i, source: "deep"))
            if let url = TMDBService.originalSize(item.background) ?? item.poster {
                jobs.append(.disk(url, PictureSize.screen, order: i))
            }
            if let logo = item.logo { jobs.append(.disk(logo, PictureSize.logo, order: i)) }
        }
        // Every row's every title, nearest first: its record, its Details
        // data, its card's pictures on disk at the sizes read (each row's
        // first 15 at the poster's size, the box's for the first 4, was
        // before: Right past them loaded the open card from the network).
        for (r, row) in rows.enumerated() {
            for (i, item) in row.items.enumerated() {
                let order = (r + 1) * 100 + i
                jobs.append(.record(item, band: .deep, order: order, source: "deep"))
                if let job = TitlePreloader.shared.launchJob(item, band: .deep, order: order) { jobs.append(job) }
                for want in row.cardPictures(item) { jobs.append(.cardOnDisk(want, band: .deep, order: order)) }
            }
        }
        // The background's pool (`BackgroundPicks`): last, one job.
        let pool = picks + rows.flatMap { $0.items.prefix(15) }
        jobs.append(.init(key: "backgrounds", kind: "backgrounds", lane: .data, band: .deep,
                          order: Int.max, source: "deep") { await BackgroundPicks.shared.offer(pool) })
        LoadQueue.shared.replace(source: "deep", with: jobs)
    }
}

/// ONE QUEUE for what's loaded ahead — records, Details' data, pictures —
/// nearest first. Three bands: focus (what the next press reaches —
/// `PicturePreloader`, `TitleExtras`, `TitlePreloader`, each replacing its
/// own waiting jobs as focus moves), the launch's minimum, and the rest of
/// Home (`deep`). Two lanes, 3 jobs each: data (requests) and pictures
/// (decodes, under `DecodeGate`); the deep band leaves room in each for
/// focus. A key is loaded once at a time; asked again nearer, a waiting job
/// moves up. Nothing new starts outside the launch while the player is up.
/// Each kind's count and time go to the probe when it runs dry (`queue`).
@MainActor
final class LoadQueue {
    static let shared = LoadQueue()

    enum Lane { case data, picture }
    enum Band: Int { case focus, launch, deep }

    struct Job {
        let key: String
        let kind: String
        let lane: Lane
        let band: Band
        let order: Int
        let source: String
        let run: @MainActor () async -> Void

        init(key: String, kind: String, lane: Lane, band: Band, order: Int, source: String,
             run: @escaping @MainActor () async -> Void) {
            self.key = key; self.kind = kind; self.lane = lane; self.band = band
            self.order = order; self.source = source; self.run = run
        }

        /// A title's record (`TitleRecords`): its size, facts, ratings.
        static func record(_ item: MetaItem, band: Band, order: Int, source: String,
                           then: (@MainActor () -> Void)? = nil) -> Job {
            Job(key: "record:\(item.id)", kind: "record", lane: .data, band: band, order: order, source: source) {
                await TitleRecords.shared.refresh(item, [.show, .facts, .ratings])
                then?()
            }
        }

        /// Decoded into memory at `size`.
        static func picture(_ url: String, _ size: CGFloat, band: Band, order: Int, source: String,
                            still: (@MainActor () -> Bool)? = nil) -> Job {
            Job(key: "picture:\(RemoteImage.memoryKey(url, maxDimension: size, maxPixels: nil))", kind: "picture",
                lane: .picture, band: band, order: order, source: source) {
                _ = await ImageCache.shared.preload(url, maxDimension: size, turn: band == .launch ? .now : .ahead,
                                                    still: still)
                // A card picture (Home's billboard, Details): its faces
                // too, so it goes in where it stays.
                if size == PictureSize.screen { await StagePictureView.prepareFaces(url) }
            }
        }

        /// A card's picture on disk at the size it's read, not in memory.
        static func cardOnDisk(_ want: HomeRow.CardPicture, band: Band, order: Int) -> Job {
            Job(key: "card-disk:\(want.url)|\(want.maxDimension)|\(want.fill.map { "\($0)" } ?? "")",
                kind: "disk", lane: .picture, band: band, order: order, source: band == .deep ? "deep" : "launch") {
                await FixedFocusImages.keepOnDisk(want.url, maxDimension: want.maxDimension, fill: want.fill)
            }
        }

        /// On disk at `size`, not in memory (`keepOnDisk`): the deep band.
        static func disk(_ url: String, _ size: CGFloat, order: Int) -> Job {
            Job(key: "disk:\(RemoteImage.memoryKey(url, maxDimension: size, maxPixels: nil))", kind: "disk",
                lane: .picture, band: .deep, order: order, source: "deep") {
                _ = await ImageCache.shared.keepOnDisk(url, maxDimension: size)
            }
        }
    }

    static let perLane = 3
    static func curtainLimit(_ lane: Lane) -> Int { lane == .data ? 6 : 4 }
    /// The deep band's share: one picture (decodes compete with focus's in
    /// `DecodeGate`), two requests.
    static func deepShare(_ lane: Lane) -> Int { lane == .picture ? 1 : 2 }

    private var waitingFocus: [Job] = []
    private var waitingLaunch: [Job] = []
    private var waitingDeep: [Job] = []
    private var dirtyBands = Set<Band>()
    private var sourcesByBand: [Band: Set<String>] = [:]
    private var keys = Set<String>()
    private var keyBand: [String: Band] = [:]
    private var running: [Lane: Int] = [:]
    private var runningDeep: [Lane: Int] = [:]
    private var stats: [String: (count: Int, ms: Double)] = [:]
    private var playerWait: Task<Void, Never>?
    /// The launch's start, for the probe's "full Home at" line.
    var launchStartedAt: Double?

    /// Any of `keys` still waiting or running.
    func busy(_ keys: [String]) -> Bool { keys.contains { self.keys.contains($0) } }
    func remainingCount(_ keys: [String]) -> Int { keys.reduce(0) { $0 + (self.keys.contains($1) ? 1 : 0) } }

    func add(_ jobs: [Job]) {
        for job in jobs {
            if keys.insert(job.key).inserted {
                append(job)
            } else if let existingBand = keyBand[job.key],
                      let oldIndex = index(of: job.key, in: existingBand) {
                let current = jobAt(oldIndex, in: existingBand)
                if (job.band.rawValue, job.order) < (current.band.rawValue, current.order) {
                    if job.band == existingBand {
                        setJob(job, at: oldIndex, in: existingBand)
                        sourcesByBand[job.band, default: []].insert(job.source)
                        dirtyBands.insert(job.band)
                    } else {
                        removeJob(at: oldIndex, in: existingBand)
                        append(job)
                    }
                }
            }
        }
        pump()
    }

    private func append(_ job: Job) {
        switch job.band {
        case .focus: waitingFocus.append(job)
        case .launch: waitingLaunch.append(job)
        case .deep: waitingDeep.append(job)
        }
        keyBand[job.key] = job.band
        sourcesByBand[job.band, default: []].insert(job.source)
        dirtyBands.insert(job.band)
    }

    private func index(of key: String, in band: Band) -> Int? {
        switch band {
        case .focus: waitingFocus.firstIndex { $0.key == key }
        case .launch: waitingLaunch.firstIndex { $0.key == key }
        case .deep: waitingDeep.firstIndex { $0.key == key }
        }
    }

    private func jobAt(_ index: Int, in band: Band) -> Job {
        switch band {
        case .focus: waitingFocus[index]
        case .launch: waitingLaunch[index]
        case .deep: waitingDeep[index]
        }
    }

    private func setJob(_ job: Job, at index: Int, in band: Band) {
        switch band {
        case .focus: waitingFocus[index] = job
        case .launch: waitingLaunch[index] = job
        case .deep: waitingDeep[index] = job
        }
    }

    private func removeJob(at index: Int, in band: Band) {
        switch band {
        case .focus: waitingFocus.remove(at: index)
        case .launch: waitingLaunch.remove(at: index)
        case .deep: waitingDeep.remove(at: index)
        }
    }

    /// `source`'s waiting jobs replaced by `jobs` (focus has moved on).
    func replace(source: String, with jobs: [Job]) {
        func prune(_ array: inout [Job], band: Band) {
            guard sourcesByBand[band]?.contains(source) == true else { return }
            array.removeAll { job in
                guard job.source == source else { return false }
                keys.remove(job.key)
                keyBand.removeValue(forKey: job.key)
                return true
            }
        }
        prune(&waitingFocus, band: .focus)
        prune(&waitingLaunch, band: .launch)
        prune(&waitingDeep, band: .deep)
        add(jobs)
    }

    private func pump() {
        let playing = PlayerController.isPlaying
        let curtain = LaunchPreloader.shared.curtain
        let dataLimit = curtain ? Self.curtainLimit(.data) : Self.perLane
        let pictureLimit = curtain ? Self.curtainLimit(.picture) : Self.perLane
        var data = running[.data, default: 0], picture = running[.picture, default: 0]
        var dataDeep = runningDeep[.data, default: 0], pictureDeep = runningDeep[.picture, default: 0]
        let dataShare = Self.deepShare(.data), pictureShare = Self.deepShare(.picture)

        func drain(_ queue: inout [Job], band: Band) {
            guard !queue.isEmpty else { return }
            if playing && band != .launch { return }
            if dirtyBands.remove(band) != nil {
                queue.sort { $0.order < $1.order }
            }
            var i = 0
            while i < queue.count {
                let dataFree = data < dataLimit, pictureFree = picture < pictureLimit
                if !dataFree, !pictureFree { break }
                if band == .deep, !(dataFree && dataDeep < dataShare), !(pictureFree && pictureDeep < pictureShare) {
                    break
                }
                let lane = queue[i].lane
                let free = lane == .data
                    ? dataFree && (band != .deep || dataDeep < dataShare)
                    : pictureFree && (band != .deep || pictureDeep < pictureShare)
                guard free else { i += 1; continue }
                if lane == .data { data += 1; if band == .deep { dataDeep += 1 } }
                else { picture += 1; if band == .deep { pictureDeep += 1 } }
                let job = queue.remove(at: i)
                keyBand.removeValue(forKey: job.key)
                start(job)
            }
        }

        drain(&waitingFocus, band: .focus)
        drain(&waitingLaunch, band: .launch)
        if !playing, waitingFocus.isEmpty, waitingLaunch.isEmpty {
            drain(&waitingDeep, band: .deep)
        }

        // Held for the player: looked at again every few seconds.
        let hasWaiting = !waitingFocus.isEmpty || !waitingLaunch.isEmpty || !waitingDeep.isEmpty
        if playing, hasWaiting, playerWait == nil {
            playerWait = Task { @MainActor [weak self] in
                while PlayerController.isPlaying { try? await Task.sleep(for: .seconds(5)) }
                self?.playerWait = nil
                self?.pump()
            }
        }
    }

    private func start(_ job: Job) {
        running[job.lane, default: 0] += 1
        if job.band == .deep { runningDeep[job.lane, default: 0] += 1 }
        Task { @MainActor in
            let t = CACurrentMediaTime()
            await job.run()
            running[job.lane, default: 0] -= 1
            if job.band == .deep { runningDeep[job.lane, default: 0] -= 1 }
            keys.remove(job.key)
            var entry = stats[job.kind] ?? (0, 0)
            entry.count += 1
            entry.ms += (CACurrentMediaTime() - t) * 1000
            stats[job.kind] = entry
            pump()
            if waitingFocus.isEmpty, waitingLaunch.isEmpty, waitingDeep.isEmpty,
               running.values.allSatisfy({ $0 == 0 }) {
                ranDry()
            }
        }
    }

    /// The probe: what ran since it last ran dry — each kind's count and
    /// its jobs' summed time — and when (from the launch, the first time:
    /// the full variant's cost).
    private func ranDry() {
        let summary = stats.sorted { $0.key < $1.key }
            .map { String(format: "%@ %d (%.1f s)", $0.key, $0.value.count, $0.value.ms / 1000) }
            .joined(separator: " · ")
        let at = launchStartedAt.map { String(format: " · at %.2f s from launch", CACurrentMediaTime() - $0) } ?? ""
        PlayerProbe.event("queue", "Dry       \(summary)\(at)")
        stats = [:]
        launchStartedAt = nil
    }
}

struct LaunchStatusView: View {
    @ObservedObject private var launch = LaunchPreloader.shared

    var body: some View {
        SweepLine(text: launch.displayStatus, sweeping: true)
            .frame(width: 1200, height: 44)
            .overlay(alignment: .bottom) {
                Capsule()
                    .fill(CueInk.color(0.14))
                    .frame(width: 280, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(CueInk.color(0.55))
                            .frame(width: max(12, 280 * min(1, max(0, launch.loadProgress))), height: 4)
                            .animation(.easeOut(duration: 0.25), value: launch.loadProgress)
                    }
                    .offset(y: 22)
                    .opacity(launch.showDetails ? 1 : 0)
                    .animation(Motion.fade, value: launch.showDetails)
            }
            .allowsHitTesting(false)
    }
}

/// The launch curtain: the background and the gate on it (`ProfileGate`),
/// from the first frame tvOS gives us — the status line alone only where
/// there's no gate (the demos).
struct LaunchCurtain: View {
    @ObservedObject private var launch = LaunchPreloader.shared
    /// The gate's avatar flying to the top bar: the background dissolves
    /// off Home with it.
    @State private var dissolving = false
    /// The background is in: the gate never comes in before it (1 s more
    /// at most — a first draw, no copy on disk yet).
    @State private var backgroundIn = BackgroundStore.shared.image != nil
    /// The gate shown — or, before the root has decided, the one it will
    /// show at launch (the same view, so nothing changes as it's decided).
    private var gate: LaunchPreloader.GateMode? {
        if let gate = launch.gate { return gate }
        guard !launch.gateDecided, !DevLaunch.demoMode else { return nil }
        return .launch
    }

    var body: some View {
        ZStack {
            if launch.curtain {
                ZStack {
                    // One background under both (two crossfading dipped).
                    ATVBackground()
                        .opacity(dissolving ? 0 : 1)
                        .animation(ProfileGate.dissolve, value: dissolving)
                        .allowsHitTesting(false)
                    if let mode = gate {
                        if backgroundIn {
                            ProfileGate(mode: mode, onFly: { dissolving = true })
                                .transition(.opacity)
                        }
                    } else {
                        LaunchStatusView()
                            .transition(.opacity)
                    }
                }
                .animation(Motion.fade, value: gate == nil)
                .animation(Motion.fade, value: backgroundIn)
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .task {
            guard !backgroundIn else { return }
            let start = CACurrentMediaTime()
            while BackgroundStore.shared.image == nil, CACurrentMediaTime() - start < 1, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(30))
            }
            // Its fade over, then the gate.
            try? await Task.sleep(for: .seconds(Motion.fadeDuration))
            backgroundIn = true
        }
        // Back for the next gate as the curtain comes (at once: reset as it
        // went, the background came back during the curtain's own fade).
        .onChange(of: launch.curtain) { _, on in
            guard on else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dissolving = false }
        }
    }
}
