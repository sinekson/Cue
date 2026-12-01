import SwiftUI

/// The developer launch arguments the root acts on (CLAUDE.md, Build and
/// run: the dev launch args), in one place. Screens read their own
/// (`-homeFocusRow`, `-slowMo`, …); these open a screen, start the player,
/// or run a repair.
@MainActor
enum DevLaunch {
    private static let args = ProcessInfo.processInfo.arguments
    private static func has(_ flag: String) -> Bool { args.contains(flag) }
    /// The argument after `flag`, if any.
    private static func value(after flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    /// Launched into a screen to look at: no gate covering it.
    static var demoMode: Bool {
        ["-detailDemo", "-detailDemoSeries", "-homeDemo", "-settingsDemo", "-searchDemo",
         "-discoverDemo", "-accountDemo", "-settingsTabDemo", "-settingsPage",
         "-playerDemo", "-playerDemoMKV", "-playerDemoFailover", "-playerDemoDead"].contains(where: has)
    }

    /// `-welcomeDemo`: onboarding whatever the account and the done flag
    /// (the only way to see it twice on one install).
    static var forcesWelcome: Bool { has("-welcomeDemo") || has("-welcomeOfferDemo") }

    /// The tab to open on (`-settingsDemo`, `-settingsTabDemo`, `-searchDemo`).
    static var initialTab: AppTab? {
        if has("-settingsDemo") || has("-settingsTabDemo") { return .settings }
        if has("-searchDemo") { return .search }
        return nil
    }

    // MARK: Screens

    /// `-detailDemo [-detailSeries] [-detailID tt… [-detailMovie]]`: Details
    /// alone as the whole app, no Home under it (the page's opening focus and
    /// its hold menu, driven without Home).
    static var detailScreen: AnyView? {
        guard has("-detailDemo") else { return nil }
        let item: MetaItem
        if let picked = value(after: "-detailID") {
            item = MetaItem(id: picked, type: has("-detailMovie") ? "movie" : "series", name: picked)
        } else if has("-detailSeries") {
            item = MetaItem(id: "tt0903747", type: "series", name: "Breaking Bad",
                            description: "A chemistry teacher turns to making meth.")
        } else {
            item = MetaItem(id: "tt0111161", type: "movie", name: "The Shawshank Redemption",
                            description: "Two imprisoned men bond over a number of years.")
        }
        return AnyView(ZStack {
            CueColor.darkPage.ignoresSafeArea()
            DetailView(item: item)
        })
    }

    /// `-detailDemoSeries [tt…]`: that show's Details pushed on Home
    /// (Breaking Bad by default).
    static var detailRoute: Route? {
        guard let at = args.firstIndex(of: "-detailDemoSeries") else { return nil }
        let id = args.indices.contains(at + 1) && args[at + 1].hasPrefix("tt") ? args[at + 1] : "tt0903747"
        return .detail(MetaItem(id: id, type: "series", name: id == "tt0903747" ? "Breaking Bad" : ""))
    }

    /// `-browseDemo <person|genre|keyword|company|network> <tmdb id> <name>`:
    /// a browse page, opened from Home.
    static var browseRoute: Route? {
        guard let flag = args.firstIndex(of: "-browseDemo"), flag + 3 < args.count,
              let id = Int(args[flag + 2]) else { return nil }
        let name = args[flag + 3]
        switch args[flag + 1] {
        case "person": return .browse(.init(kind: .person, id: id, name: name))
        case "genre": return .genre(id: id, name: name, isMovie: true)
        case "keyword": return .keyword(id: id, name: name, isMovie: true)
        case "company": return .browse(.init(kind: .company, id: id, name: name))
        case "network": return .browse(.init(kind: .network, id: id, name: name))
        default: return nil
        }
    }

    /// `-playerDemo` (Apple's BipBop HLS), `-playerDemoMKV` (an MKV sample),
    /// `-playerDemoFailover` (three dead links, then the stream),
    /// `-playerDemoDead` (dead links only): nothing saved or synced. Once a
    /// process: the root appears again whenever the player's cover goes.
    static func playerRequest() -> PlaybackRequest? {
        let mkv = has("-playerDemoMKV")
        let failover = has("-playerDemoFailover"), dead = has("-playerDemoDead")
        guard mkv || has("-playerDemo") || failover || dead, !playerStarted else { return nil }
        playerStarted = true
        let meta = MetaItem(id: "tt0111161", type: "movie", name: mkv ? "Demo Stream (MKV)" : "Demo Stream (HLS)")
        let good = StreamEntry(addonName: "Demo", stream: Stream(
            name: mkv ? "MKV Sample\n1080p" : "Apple HLS\n1080p",
            title: mkv ? "Big Buck Bunny MKV sample" : "BipBop advanced fMP4 example",
            description: nil,
            url: mkv
                ? "https://test-videos.co.uk/vids/bigbuckbunny/mkv/1080/Big_Buck_Bunny_1080_10s_5MB.mkv"
                : "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8",
            infoHash: nil, behaviorHints: nil))
        var entries = [good]
        if failover || dead {
            let deadLinks = (1...4).map { n -> StreamEntry in
                let url = "http://127.0.0.1:9/dead\(n).mkv"
                return StreamEntry(addonName: "Demo", stream: Stream(name: url, title: url, description: nil, url: url,
                                                                     infoHash: nil, behaviorHints: nil))
            }
            entries = dead ? deadLinks : Array(deadLinks.prefix(3)) + [good]
        }
        return PlaybackRequest(meta: meta, video: nil, entry: entries[0], allEntries: entries,
                               resumePosition: nil, isDemo: true)
    }
    private static var playerStarted = false

    // MARK: Actions

    /// The launch's dev actions, once the stores and the sync are up.
    static func runActions(_ s: AppStores, sync: NuvioSyncManager, launch: LaunchPreloader) {
        // `-addonServerProbe`: the add-on import server alone, its address
        // logged, to exercise the HTTP path without the settings UI.
        if has("-addonServerProbe") { startAddonServer(s.addons) }
        // `-removeCW:<id>`: Continue Watching's removal, as the hold menu's.
        if let meta = args.first(where: { $0.hasPrefix("-removeCW:") })?.dropFirst("-removeCW:".count),
           !meta.isEmpty {
            s.progress.removeShow(metaID: String(meta), notifySync: true)
        }
        // `-profile:<id>`: switch profile, as the gate does.
        if let p = args.first(where: { $0.hasPrefix("-profile:") })?.dropFirst("-profile:".count), let id = Int(p) {
            s.profiles.setActive(id)
        }
        // `-railDemo`: focus on the top bar after launch (the sim's keys are
        // unreliable).
        if has("-railDemo") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                TopBar.shared.focus(AppTab.home.rawValue)
            }
        }
        // `-profileGateDemo`: the gate as opened from the top bar's avatar.
        if has("-profileGateDemo") { launch.showGate(.topBar) }
        // `-restoreProgress`: Continue Watching rows from
        // Documents/cue-progress-restore.json (a `[WatchProgress]`, e.g. from
        // a backup) pushed to the account, each stamped now so it wins over
        // anything stale and sits after a history clear's horizon.
        if has("-restoreProgress") {
            Task { @MainActor [weak sync] in
                try? await Task.sleep(for: .seconds(6))
                let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("cue-progress-restore.json")
                guard let data = try? Data(contentsOf: url),
                      let rows = try? JSONDecoder().decode([WatchProgress].self, from: data) else {
                    NSLog("[NuvioSync] -restoreProgress: no readable payload at %@", url.path)
                    return
                }
                let stamped = rows.map { row -> WatchProgress in
                    var copy = row
                    copy.updatedAt = Date()
                    return copy
                }
                s.progress.importEntries(stamped)
                await sync?.pushThisDevice()
                NSLog("[NuvioSync] -restoreProgress: imported %d rows", stamped.count)
            }
        }
        // `-clearWatchHistory`: the account-wide clear (Settings' path), to
        // repair a flooded box over devicectl.
        if has("-clearWatchHistory") {
            Task { @MainActor [weak sync] in
                try? await Task.sleep(for: .seconds(8))
                await sync?.clearWatchHistoryEverywhere()
                NSLog("[NuvioSync] -clearWatchHistory launch action finished")
            }
        }
    }

    private static var addonServer: AddonImportServer?

    private static func startAddonServer(_ addons: AddonManager) {
        let server = AddonImportServer()
        server.onInstall = { [weak addons] url in
            guard let addons else { return .failure(URLError(.cancelled)) }
            do {
                try await addons.install(manifestURL: url)
                let m = addons.addons.first { $0.manifestURL == url }?.manifest
                return .success(.init(manifestURL: url, name: m?.name ?? url, logo: m?.logo,
                                      description: m?.description))
            } catch { return .failure(error) }
        }
        server.start()
        addonServer = server
        Task { @MainActor in
            for _ in 0..<20 {
                if let address = server.address { NSLog("[CueAddonServer] listening at %@", address); return }
                try? await Task.sleep(for: .milliseconds(250))
            }
            NSLog("[CueAddonServer] never became ready: %@", server.lastError ?? "unknown")
        }
    }
}
