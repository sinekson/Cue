import SwiftUI
import UIKit

/// A card pressed on the Top Shelf (or a title's link from elsewhere): what
/// it opens, all of it in the link, so nothing has to be looked up first.
struct TopShelfPress: Equatable {
    enum Action: String {
        /// Continue Watching: the episode (or film) on the card, from where it was.
        case resume
        /// Saved for Later's Play/Pause: what Details' Play would.
        case play
        case detail
    }

    var action: Action
    var type: String
    var id: String
    var name = ""
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
    /// Whose shelf it was. Nil (a link from elsewhere, a shelf written by an
    /// older build): "Who's watching?" isn't skipped.
    var profile: Int?
}

/// The press waiting for the app: for the root to be there, a PIN, or a
/// profile picked at the gate.
@MainActor
final class TopShelfPresses {
    static let shared = TopShelfPresses()
    var pending: TopShelfPress?
    /// The link the app was launched with, read before the first frame:
    /// `onOpenURL` brings it again, later (the gate would have shown first).
    private var launchedWith: URL?

    func launched(with url: URL) {
        guard case .title(let press) = DeepLinkService.parse(url) else { return }
        launchedWith = url
        pending = press
    }

    /// Launched by a press not yet acted on, whose shelf is known (else the
    /// gate comes first).
    var launching: Bool { launchedWith != nil && pending?.profile != nil }

    /// True for the launch's own link, already taken.
    func isLaunchLink(_ url: URL) -> Bool {
        defer { launchedWith = nil }
        return launchedWith == url
    }

    func wentAway() { launchedWith = nil }
}

/// Only to read the launch's link before the first frame.
final class CueAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let url = options.urlContexts.first?.url { TopShelfPresses.shared.launched(with: url) }
        return UISceneConfiguration(name: nil, sessionRole: session.role)
    }
}

// Where a Top Shelf press goes, whatever the app was doing.
extension RootView {
    /// The waiting press, if there is one. Its profile is the one whose
    /// shelf it was, so "Who's watching?" is skipped; a locked one asks its
    /// PIN first (`afterProfileGate` goes on from there).
    func openShelfPress() {
        guard let press = TopShelfPresses.shared.pending, !showWelcome else {
            return ReopenCover.shared.lift()
        }
        // What's playing is what was pressed: it plays on.
        if press.action == .resume, playback != nil, press.profile == profiles.activeProfileID,
           let player = PlayerController.current, player.plays(press) {
            TopShelfPresses.shared.pending = nil
            AppProbe.nav("top shelf: \(press.id) is already playing")
            return player.carryOn()
        }
        ReopenCover.shared.hold()
        // In the app already, as whoever it is.
        let inside = launch.gateDecided && launch.gate == nil && !launch.curtain
            && (playback != nil || !launch.gateDue)
        let profile = profiles.profiles.first { $0.id == press.profile }
        let asks = profile.map { $0.pinEnabled && !(inside && $0.id == profiles.activeProfileID) } ?? !inside
        AppProbe.nav("top shelf: \(press.action.rawValue) \(press.id)"
                     + (asks ? " (\(profile == nil ? "gate" : "PIN") first)" : ""))
        if asks {
            Task { @MainActor in
                await clearCovers()
                launch.asksPIN = profile?.id
                launch.showGate(launch.ready ? .resume : .launch)
                // (Under it: a turn later, once it's drawn.)
                DispatchQueue.main.async { ReopenCover.shared.reveal() }
            }
            return
        }
        TopShelfPresses.shared.pending = nil
        if let profile {
            let switched = profile.id != profiles.activeProfileID
            if switched { profiles.setActive(profile.id) }
            launch.passGate(switched: switched)
        }
        go(to: press)
    }

    /// The gate closed: on to the press if its profile was picked, else it's
    /// dropped (someone else's card). True: it goes on.
    func goOnAfterGate(picked: Bool) -> Bool {
        guard let press = TopShelfPresses.shared.pending else { return false }
        TopShelfPresses.shared.pending = nil
        let known = profiles.profiles.contains { $0.id == press.profile }
        guard picked, !known || press.profile == profiles.activeProfileID else { return false }
        go(to: press)
        return true
    }

    /// Into the stage or Details as from Home, whose page is under it: Back
    /// lands there. Home is put right under the transition's cover.
    private func go(to press: TopShelfPress) {
        Task { @MainActor in
            await clearCovers()
            // Its Details is what's open: as it was.
            if press.action == .detail, selectedTab == AppTab.home.rawValue, let layer = detailLayers[selectedTab],
               !layer.leaving, layer.path.isEmpty, case .detail(let shown) = layer.root, shown.id == press.id {
                return ReopenCover.shared.lift()
            }
            // Under the grey it's made at once, before Cue is in front, and
            // shown whole (the transition lifts it).
            await DetailTransition.shared.free(inFront: !ReopenCover.shared.held)
            defer { if !DetailTransition.shared.busy { ReopenCover.shared.reveal() } }
            switch press.action {
            case .resume:
                resume(continuing(press), fromCard: false) { homeAtItsRoot() }
            case .play:
                playTitle(title(press), sources: false, fromCard: false) { homeAtItsRoot() }
            case .detail:
                openDetail(title(press), fromCard: false) { route in
                    homeAtItsRoot()
                    launch.uncover()
                    openFromHome(route, tab: .home, path: $homePath)
                }
            }
        }
    }

    /// Continue Watching's own entry where it still has this episode, else
    /// one from the card (finished or removed since): it plays what it showed.
    private func continuing(_ press: TopShelfPress) -> WatchProgress {
        let rows = ContinueWatching.shared.entries + progressStore.items.values
        let match = rows.first { row in
            guard row.metaID == press.id, !row.isFinished else { return false }
            let at = ContinueActions.episode(row)
            return at?.season == press.season && at?.episode == press.episode
        }
        if let match { return match }
        var id = press.id
        if let season = press.season, let episode = press.episode { id += ":\(season):\(episode)" }
        return WatchProgress(id: id, metaID: press.id, type: press.type, name: press.name,
                             poster: nil, background: nil, logo: nil,
                             season: press.season, episode: press.episode, episodeTitle: press.episodeTitle,
                             positionSeconds: 0, durationSeconds: 0, streamURL: nil, updatedAt: Date())
    }

    private func title(_ press: TopShelfPress) -> MetaItem {
        library.items.values.first { $0.id == press.id }?.metaItem
            ?? MetaItem(id: press.id, type: press.type, name: press.name)
    }

    /// What's over the pages gone, at once: the player (its place saved as
    /// it goes), the stage, a menu, a full-screen page.
    private func clearCovers() async {
        PlayLauncher.shared.cancel()
        let played = playback != nil
        setPlayback(nil)
        if stage.scene != nil || played { sourcePicker.close() }
        let root = DetailTransition.window?.rootViewController
        // The player's cover is SwiftUI's to take down.
        for _ in 0..<40 where played && root?.presentedViewController != nil {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if root?.presentedViewController != nil, !showWelcome {
            await withCheckedContinuation { done in root?.dismiss(animated: false) { done.resume() } }
            HoldMenu.shared.closed()
        }
    }

    private func homeAtItsRoot() {
        let home = AppTab.home.rawValue
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            dropRoutes(homePath)
            homePath = []
            if let layer = detailLayers[home] {
                if !layer.leaving { dropRoutes([layer.root] + layer.path) }
                detailLayers[home] = nil
            }
        }
        if selectedTab != home { switchTab(to: home) }
    }
}
