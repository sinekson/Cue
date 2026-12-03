import SwiftUI

/// The app's stores, as the root holds them.
@MainActor
struct AppStores {
    let account: NuvioAccountManager
    let addons: AddonManager
    let progress: ProgressStore
    let library: LibraryStore
    let watched: WatchedStore
    let profiles: ProfileStore
    let collections: CollectionsStore
    let homeSettings: HomeCatalogSettingsStore
    let player: PlayerSettingsStore
    let tmdb: TMDBSettingsStore
}

/// Connects the stores to the services that act on them, and to each other
/// and the Nuvio sync — once, as the root first appears. (In the root view's
/// body before: wiring is not layout.)
@MainActor
enum AppWiring {
    /// The services the pages call: playing, Continue Watching, the hold
    /// menus, the title records. `play` starts a picked link; `openDiscover`
    /// a card's Discover page.
    static func configureServices(_ s: AppStores,
                                  play: @escaping PlayLauncher.Start,
                                  openDiscover: @escaping (MetaItem) -> Void) {
        PlayLauncher.shared.configure(.init(addonManager: s.addons, progress: s.progress, watched: s.watched,
                                            start: play))
        ContinueWatching.shared.attach(progress: s.progress, watched: s.watched,
                                       addons: s.addons) { [homeSettings = s.homeSettings] in
            homeSettings.continueWatchingSortMode
        }
        TitleMenu.shared.configure(library: s.library, watched: s.watched, progress: s.progress,
                                   addonManager: s.addons)
        TitleMenu.shared.openDiscover = openDiscover
        TitleRecords.shared.watched = s.watched
    }

    /// The stores tied to each other and to the Nuvio sync, which is made
    /// here. Returns the sync.
    static func connect(_ s: AppStores, home: HomeViewModel, search: SearchViewModel) -> NuvioSyncManager {
        // Finishing a title records it in watched history.
        s.progress.onFinished = { [weak watched = s.watched] meta, video in
            watched?.mark(meta: meta, video: video)
        }
        // A synced row for an episode finished AFTER that row was written is
        // a stale copy; no merge may restore it (`ProgressStore.episodeWatchedAfter`).
        s.progress.episodeWatchedAfter = { [weak watched = s.watched] row in
            guard let watched, let season = row.season, let episode = row.episode,
                  let mark = watched.items[WatchedItem.key(contentID: row.metaID, season: season, episode: episode)]
            else { return false }
            return mark.watchedAt > row.updatedAt
        }
        let sync = NuvioSyncManager(
            account: s.account, addonManager: s.addons, progressStore: s.progress, libraryStore: s.library,
            watchedStore: s.watched, profileStore: s.profiles, collectionsStore: s.collections,
            homeCatalogSettings: s.homeSettings, playerSettings: s.player, tmdbSettings: s.tmdb)
        LaunchPreloader.shared.sync = sync

        // Everything personal rescopes on a switch, signed in or not: add-ons
        // (the profile's use-primary fallback), player settings, TMDB, search,
        // Home's rows and picks.
        s.profiles.onSwitchLocal = { [weak addons = s.addons, weak player = s.player, weak tmdb = s.tmdb,
                                      weak search, weak profiles = s.profiles] id in
            let flags = profiles?.profiles.first { $0.id == id }
            addons?.setProfile(flags?.usesPrimaryAddons == true ? 1 : id)
            player?.setProfile(id)
            tmdb?.setProfile(id)
            search?.setProfile(id)
            DiscoverPins.shared.setProfile(id)
            TitlePreloader.shared.resetForProfileSwitch()
            home.profileSwitched()
            // Every store now points at another profile's data: reconcile
            // everywhere rather than waiting for a tick.
            SyncCoordinator.shared.requestFullSync("profile switched")
        }
        s.profiles.onProfileLockChanged = { [weak progress = s.progress, weak library = s.library] in
            progress?.refreshTopShelf()
            library?.refreshTopShelf()
        }
        s.profiles.onProfileDeleted = { [weak addons = s.addons, weak player = s.player, weak tmdb = s.tmdb,
                                        weak search, weak sync] id in
            addons?.forgetProfile(id)
            player?.forgetProfile(id)
            tmdb?.forgetProfile(id)
            search?.forgetProfile(id)
            sync?.syncProfilesNow()
            SyncCoordinator.shared.requestFullSync("profile deleted")
        }

        // The Top Shelf written once at launch: every other trigger is a
        // change, so a box whose Continue Watching came from the account had
        // nothing there until it played something. Logs where it went: "no
        // rows" and "the signer stripped the app group" look alike otherwise.
        s.progress.refreshTopShelf()
        NSLog("[TopShelf] app group %@ → %@", AppGroupResolver.identifier,
              AppGroupResolver.sharedFile("topshelf.json")?.path ?? "UNAVAILABLE")

        // A local change worth syncing kicks a full sync, debounced
        // (`SyncCoordinator`); registered by name, so safe to reach twice.
        let coordinator = SyncCoordinator.shared
        coordinator.observe(watched: s.watched, library: s.library, progress: s.progress)
        coordinator.addDestination("Nuvio") { [weak sync] in
            Task { @MainActor in
                // A change made in the player still reaches the account at
                // once, through the light pass: it can't contend with the stream.
                if NuvioSyncManager.playbackActive {
                    await sync?.syncLight(reason: "local change during playback")
                } else {
                    await sync?.syncNow()
                }
            }
        }
        installStoreProbe(s)
        return sync
    }

    /// The Log's `[stores]` block: what the app holds right now, the other
    /// half of "why is this row empty". Weak: a probe never keeps a store alive.
    private static func installStoreProbe(_ s: AppStores) {
        PlayerProbe.register("stores") { [weak addons = s.addons, weak collections = s.collections,
                                          weak library = s.library, weak progress = s.progress,
                                          weak profiles = s.profiles, weak account = s.account] in
            var out: [String] = []
            if let addons {
                let enabled = addons.addons.filter(\.enabled)
                let stubs = enabled.filter { $0.manifest.isPlaceholder }
                out.append("addons \(enabled.count)/\(addons.addons.count) enabled"
                           + (stubs.isEmpty ? "" : "  STUBS: " + stubs.map(\.manifest.name).joined(separator: ", ")))
            }
            if let collections { out.append("collections \(collections.library.count)") }
            if let library { out.append("library \(library.items.count)") }
            if let progress { out.append("continue watching \(progress.items.count)") }
            if let profiles {
                out.append("profile \(profiles.active.name) [\(profiles.active.id)]  of \(profiles.profiles.count)")
            }
            if let account { out.append("account \(account.authState.isSignedIn ? "signed in" : "signed out")") }
            return out
        }
    }
}
