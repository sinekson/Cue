import Combine
import SwiftUI
import UIKit

/// Cue's own appearance (Settings → Appearance, 2026-11-29): Automatic
/// follows tvOS's, Light and Dark set it for Cue alone, on this device
/// (never synced). Set on the app's window (`overrideUserInterfaceStyle`),
/// so every read of the mode (`BackgroundPicks.Mode.now`, the trait
/// collections, SwiftUI's colour scheme) follows it, and a change goes
/// through `ModeChangeCover` as tvOS's own does. tvOS's launch snapshot
/// still follows tvOS's setting.
@MainActor
enum AppAppearance: String, CaseIterable {
    case automatic, light, dark
    static let key = "cue.appearance"
    static var current: AppAppearance {
        get { AppAppearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .automatic }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            apply()
        }
    }
    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    private var style: UIUserInterfaceStyle {
        switch self {
        case .automatic: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
    /// The app's windows (not the Frame Rate overlay's: dark on its own,
    /// above the rest).
    static func apply(to window: UIWindow? = nil) {
        let windows = window.map { [$0] } ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows where window.windowLevel == .normal {
            window.overrideUserInterfaceStyle = current.style
        }
    }
    /// At the app's start: each window as it becomes key, before its
    /// first frame.
    static func install() {
        NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil,
                                               queue: nil) { note in
            let window = note.object as? UIWindow
            MainActor.assumeIsolated { apply(to: window) }
        }
    }
}

/// tvOS's appearance changing (light to dark or back, mostly found on
/// coming back to the app): a still of the screen as it was goes over
/// everything at once, the pages, their text and the background change
/// under it, and once the new background is in it dissolves away (0.5 s),
/// one crossfade from the old look to the new. Before, the screen stood
/// while every page re-rendered, the text changed, then the background
/// faded in after.
@MainActor
final class ModeChangeCover {
    static let shared = ModeChangeCover()
    private weak var window: UIWindow?
    private var cover: UIView?
    private var watch: AnyCancellable?
    private var fallback: DispatchWorkItem?
    private var returning: NSObjectProtocol?

    /// Once a window is up (the background's first appearance).
    func install() {
        guard window == nil, let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        self.window = window
        window.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_: UIWindow, _: UITraitCollection) in
            self?.changed()
        }
    }

    private var lifting = false

    private func changed() {
        guard let window else { return }
        // No still (one up already, or none to be had while away): the
        // background changes all the same.
        guard cover == nil, let still = window.snapshotView(afterScreenUpdates: false) else {
            BackgroundStore.shared.modeChanged()
            return
        }
        still.frame = window.bounds
        still.isUserInteractionEnabled = false
        window.addSubview(still)
        cover = still
        lifting = false
        AppProbe.life("appearance → \(BackgroundPicks.Mode.now), app \(UIApplication.shared.applicationState == .active ? "in front" : "away")")
        let store = BackgroundStore.shared
        if store.image == nil || store.drawnMode == BackgroundPicks.Mode.now {
            store.modeChanged()
            lift(after: 0.05)
            return
        }
        if store.modeChanged() {
            lift(after: 0.05)
            return
        }
        // The new mode's background published: lifted once it's drawn
        // (its own fade under the still runs out first). With nothing to
        // redraw (no title up), lifted after a moment anyway.
        watch = store.$image.dropFirst().first().sink { [weak self] _ in
            self?.lift(after: Motion.fadeDuration + 0.05)
        }
        let item = DispatchWorkItem { [weak self] in self?.lift(after: 0) }
        fallback = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
    }

    private func lift(after delay: TimeInterval) {
        watch = nil
        fallback?.cancel()
        fallback = nil
        guard let still = cover, !lifting else { return }
        // Changed while away: the crossfade once Cue is in front again.
        guard UIApplication.shared.applicationState == .active else {
            if returning == nil {
                returning = NotificationCenter.default.addObserver(
                    forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if let returning = self.returning { NotificationCenter.default.removeObserver(returning) }
                        self.returning = nil
                        self.lift(after: 0.3)
                    }
                }
            }
            return
        }
        lifting = true
        UIView.animate(withDuration: 0.5, delay: delay, options: [.curveEaseInOut, .beginFromCurrentState]) {
            still.alpha = 0
        } completion: { [weak self] _ in
            still.removeFromSuperview()
            if self?.cover === still {
                self?.cover = nil
                self?.lifting = false
            }
        }
    }
}
