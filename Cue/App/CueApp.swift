import SwiftUI

@main
struct CueApp: App {
    @UIApplicationDelegateAdaptor(CueAppDelegate.self) private var delegate
    /// Reclaim orphaned player scratch space before anything else runs
    /// (`PlayerTempSweep`): launch is the one moment none of it is live.
    init() {
        // FIRST of all, before ANY UserDefaults write below: shrink an
        // oversized add-on blob a pre-compression build left behind. On a box
        // already at the ~1 MB CFPreferences abort, the first unrelated write
        // (the migration stamp, a store save) aborts the process, so the app
        // crash-loops on launch and the viewer can never reach Settings to
        // remove the add-on. This is a reducing write, which CFPreferences
        // accepts, so it breaks the loop. See AddonManager.
        AddonManager.reclaimUncompressedStorage()
        // Same emergency reclaim for the content stores. A long history
        // can put the watched history or the library past the ~1 MB
        // CFPreferences abort on its own, and on such a box the first save
        // crash-loops the app before it can ever compress — so shrink those
        // blobs here, first. Both namespaces: the rename migration below would
        // otherwise copy an oversized `nuvio.*` blob into `cue.*`.
        StoreBlob.reclaim(prefixes: ["cue.watched.v1", "cue.library.v1",
                                     "nuvio.watched.v1", "nuvio.library.v1"])
        #if !DEBUG
        // A pre-v8 release build persisted an unbounded PiP dev trail (measured
        // ~97 KB, the single largest key in the domain) that the PiP code only
        // clears once PiP actually runs. Clear it here so a viewer who never
        // opens PiP still reclaims the space before the domain can reach the
        // abort.
        UserDefaults.standard.removeObject(forKey: "dev.pipTrail")
        #endif
        PlayerTempSweep.sweepAtLaunch()
        CacheStorage.scheduleTidy()
        // The Log (Settings → Developer): on unless switched off. Resolved
        // before anything logs; the file log, its LAN server (:8123) and the
        // main thread's watchdog start with it.
        ProbeGate.configureFromDefaults()
        CueLog.start()
        LogServer.shared.start()
        Watchdog.start()
        // The browse half of the same probe. Armed HERE, not on a screen's
        // appear, so the tail covers launch itself — a cold start that hangs
        // before any view exists is exactly the session with no other witness.
        AppProbe.installLevels()
        BackCatch.install()
        InputHold.install()
        ReopenCover.shared.install()
        // Cue's own Light or Dark on the window before its first frame.
        AppAppearance.install()
        // The background, in before the gate (it fades in under the line).
        BackgroundStore.shared.load()
    }

    @StateObject private var addonManager = AddonManager()
    @StateObject private var progressStore = ProgressStore()
    @StateObject private var account = NuvioAccountManager()
    @StateObject private var library = LibraryStore()
    @StateObject private var watched = WatchedStore()
    @StateObject private var profiles = ProfileStore()
    @StateObject private var collections = CollectionsStore()
    @StateObject private var homeCatalogSettings = HomeCatalogSettingsStore()
    @StateObject private var tmdbSettings = TMDBSettingsStore()
    @StateObject private var mdblistSettings = MDBListSettingsStore()
    @StateObject private var playerSettings = PlayerSettingsStore()

    var body: some Scene {
        WindowGroup {
            RootView()

                .environmentObject(addonManager)
                .environmentObject(progressStore)
                .environmentObject(account)
                .environmentObject(library)
                .environmentObject(watched)
                .environmentObject(profiles)
                .environmentObject(collections)
                .environmentObject(homeCatalogSettings)
                .environmentObject(tmdbSettings)
                .environmentObject(mdblistSettings)
                .environmentObject(playerSettings)
        }
    }
}
