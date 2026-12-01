import SwiftUI
import UIKit

/// Dev: `-focusLog` logs every focus update and every FAILED move (the focus
/// engine found no candidate) app-wide. Sim key delivery is flaky and
/// screenshots only show styled focus, so this is the only reliable truth
/// about where focus actually is.
@MainActor
enum FocusTrace {
    private static var tokens: [NSObjectProtocol] = []
    static let enabled = ProcessInfo.processInfo.arguments.contains("-focusLog")

    static func installIfRequested() {
        guard tokens.isEmpty, enabled else { return }
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: UIFocusSystem.didUpdateNotification,
                                         object: nil, queue: .main) { note in
            guard let ctx = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
            NSLog("[FocusTrace] UPDATE %@ -> %@ (heading %ld)",
                  describe(ctx.previouslyFocusedItem), describe(ctx.nextFocusedItem),
                  ctx.focusHeading.rawValue)
        })
        tokens.append(center.addObserver(forName: UIFocusSystem.movementDidFailNotification,
                                         object: nil, queue: .main) { note in
            guard let ctx = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
            NSLog("[FocusTrace] MOVE FAILED from %@ heading %ld",
                  describe(ctx.previouslyFocusedItem), ctx.focusHeading.rawValue)
        })
        NSLog("[FocusTrace] installed")
    }

    /// For a while, where every focus move lands, to the log (after the
    /// player: focus once moved for seconds through something unseen,
    /// 2026-11-28). Not the `-focusLog` tracer: always on, `focus` lines.
    static func watch(for seconds: CFTimeInterval, _ reason: String) {
        watchUntil = CACurrentMediaTime() + seconds
        AppProbe.focus("watching focus \(Int(seconds)) s (\(reason)) · now \(describe(focusedNow()))")
        guard watchTokens.isEmpty else { return }
        let center = NotificationCenter.default
        watchTokens.append(center.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard CACurrentMediaTime() < watchUntil,
                      let ctx = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
                AppProbe.focus("→ \(describe(ctx.nextFocusedItem)) (heading \(ctx.focusHeading.rawValue))")
            }
        })
        watchTokens.append(center.addObserver(forName: UIFocusSystem.movementDidFailNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard CACurrentMediaTime() < watchUntil,
                      let ctx = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
                AppProbe.focus("move failed from \(describe(ctx.previouslyFocusedItem)) (heading \(ctx.focusHeading.rawValue))")
            }
        })
    }
    private static var watchUntil: CFTimeInterval = 0
    private static var watchTokens: [NSObjectProtocol] = []

    private static func focusedNow() -> UIFocusItem? {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return window.flatMap { UIFocusSystem.focusSystem(for: $0)?.focusedItem }
    }

    /// The item, its place on screen, its container, and how visible it
    /// is (its own and its ancestors' alpha, multiplied: a faded-out view
    /// still holding focus shows as a low number).
    private static func describe(_ item: UIFocusItem?) -> String {
        guard let item else { return "NONE" }
        let cls = String(describing: type(of: item))
        // UIFocusItem.frame is in the item's own coordinate space; convert via
        // its container for a window-relative rectangle.
        var frame = item.frame
        if let view = item as? UIView, let win = view.window {
            frame = view.convert(view.bounds, to: win)
        } else if let container = item.parentFocusEnvironment as? UIView, let win = container.window {
            frame = container.convert(frame, to: win)
        }
        let parent = item.parentFocusEnvironment.map { String(describing: type(of: $0)) } ?? "-"
        var seen: CGFloat = 1
        var layer = (item as? UIView)?.layer ?? (item.parentFocusEnvironment as? UIView)?.layer
        while let current = layer { seen *= CGFloat(current.presentation()?.opacity ?? current.opacity); layer = current.superlayer }
        return String(format: "%@ @(%.0f,%.0f %.0fx%.0f) in %@ · seen %.2f", cls, frame.minX, frame.minY, frame.width, frame.height,
                      String(parent.prefix(80)), seen)
    }
}
