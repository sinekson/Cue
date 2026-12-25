import UIKit

/// The launch screen's grey over everything while the app is away or a Top
/// Shelf press gets its title ready, so no page about to be replaced is seen.
///
/// Away: for tvOS's snapshot of the app (it can stand in for the launch
/// screen); gone before the app is seen again. A press: it stays, the same
/// grey tvOS shows as it opens the app, until the title's page is whole and
/// tvOS's own opening is over; then the page, in one cut. (Tried: Cue's
/// background away, grey from the press: the change flickered; a 0.2 s fade
/// at the end, under tvOS's zoom: read as the page being turned up.)
@MainActor
final class ReopenCover {
    static let shared = ReopenCover()
    private var cover: UIView?
    /// A Top Shelf press is on its way: its page is made under the cover.
    private(set) var held = false
    private var watches: [NSObjectProtocol] = []

    /// Longer than this, the loading symbol on it.
    static let dotsAfter: Double = 2.5
    /// Whatever goes wrong on the way, never for good.
    static let longest: Double = 12

    func install() {
        guard watches.isEmpty else { return }
        let centre = NotificationCenter.default
        watches = [
            centre.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let window = DetailTransition.window else { return }
                    ReopenCover.shared.lift()
                    ReopenCover.shared.add(to: window)
                }
            },
            // Launched by a press: over the app's first frame already.
            centre.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    guard TopShelfPresses.shared.launching, let window = note.object as? UIWindow else { return }
                    ReopenCover.shared.hold(in: window)
                }
            }
        ]
    }

    private func add(to window: UIWindow) {
        let view = UIView(frame: window.bounds)
        view.backgroundColor = UIColor(named: "AppBackground")
        window.addSubview(view)
        cover = view
    }

    /// Coming back: gone, unless a press holds it. A turn later: the gate,
    /// if it's due, is up by then.
    func cameBack() {
        DispatchQueue.main.async { if !self.held { self.lift() } }
    }

    /// A press, before Cue is on screen. Not over an app already in front.
    func hold(in window: UIWindow? = nil) {
        guard !held else { return }
        if cover == nil, let window { add(to: window) }
        guard let cover else { return }
        held = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dotsAfter) { [weak self, weak cover] in
            guard let self, let cover, self.cover === cover, self.held else { return }
            let dots = LoadingSymbol(size: 64)
            // White: the grey is dark in light mode too.
            dots.color = UIColor.white.withAlphaComponent(TextLevel.primary)
            dots.center = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
            cover.addSubview(dots)
            dots.startAnimating()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longest) { [weak self, weak cover] in
            if let self, cover != nil, self.cover === cover { self.lift() }
        }
    }

    /// Over what's just been put on the window (the transition's cover).
    func stayOnTop() {
        if let cover { cover.superview?.bringSubviewToFront(cover) }
    }

    /// The page under it is whole: shown once tvOS has the app in place.
    func reveal() {
        guard let cover else { held = false; return }
        Task { @MainActor [weak cover] in
            while let cover, self.cover === cover, UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .milliseconds(16))
            }
            if let cover, self.cover === cover { self.lift() }
        }
    }

    /// Gone at once.
    func lift() {
        held = false
        cover?.removeFromSuperview()
        cover = nil
    }
}
