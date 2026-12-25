import QuartzCore
import UIKit

/// Home's billboard card's growth (CLAUDE.md, Billboard: a card): focused,
/// grown as every card; pressed a little less; held (its hold menu) more;
/// and a page's dip to its resting size and up again.
///
/// Only the sizes and the dip's curve: the rows apply them to the card,
/// its text and shadow (`FixedFocusRowsController.applyOverlayPosition`).
struct BillboardCardFocus {
    /// A page dips it all the way to its resting size…
    static let dipDepth: CGFloat = 1
    /// …down quickly (the drop reads as the press), up slowly (the rise is
    /// calm). A press while it's low or rising goes back down from where
    /// it is and rises again: quick paging is one dip, not a bounce a
    /// press. (All the way down and up on one 0.35 s curve, as the large
    /// rows' box, was heavy on so large a card; a third faint and bobbing;
    /// half too faint.)
    static let dipDown: Double = 0.12
    static let dipUp: Double = 0.4

    /// Focused: grown as every card.
    var lit = false {
        didSet { if !lit { pressed = false; held = false } }
    }
    /// Its tags, ratings, facts, tagline and dots showing: focus on it, or
    /// gone from it into what it opened (Back finds it as it was); the
    /// logo alone from the rows and the top bar.
    var details = false
    /// Select down on it: a little less grown (the press reaches the hidden
    /// focus cell, not the card).
    var pressed = false
    /// Its hold menu open: more grown, as every card.
    var held = false
    /// The running dip, to start the next from where it is.
    private var dip: (start: CFTimeInterval, from: CGFloat, low: CGFloat, down: Double)?

    /// The card's scale now, for a card of `size`.
    func scale(card size: CGSize?) -> CGFloat {
        guard lit, let size else { return 1 }
        return 1 + FixedFocusMetrics.focusLift(size)
            - (pressed ? FixedFocusMetrics.pressDrop(size) : 0)
            + (held ? FixedFocusMetrics.heldGrowth(size) : 0)
    }

    /// A page: the dip as an additive scale on whatever else moves the card
    /// (replacing its transform dropped a scroll still running: the card
    /// jumped to its place). Nil when it isn't grown.
    mutating func dipAnimation(card size: CGSize?, at clock: CFTimeInterval = CACurrentMediaTime()) -> CAAnimation? {
        guard lit, size != nil else { return nil }
        let grown = scale(card: size)
        let low = (1 + (grown - 1) * (1 - Self.dipDepth)) / grown
        let now = factor(at: clock)
        // Down only as far as it still has to go.
        let left = low < 1 ? max(0, min(1, (now - low) / (1 - low))) : 1
        let down = Self.dipDown * Double(left)
        dip = (clock, now, low, down)
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.isAdditive = true
        animation.values = [now, low, 1].map { CATransform3DMakeScale($0, $0, 1) }
        animation.keyTimes = [0, NSNumber(value: down / (down + Self.dipUp)), 1]
        animation.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        animation.duration = down + Self.dipUp
        return animation
    }

    /// The dip's own factor at `time` (1: none), on its two eased legs.
    private func factor(at time: CFTimeInterval) -> CGFloat {
        guard let dip else { return 1 }
        let t = time - dip.start
        if t < dip.down {
            let p = CGFloat(t / dip.down)
            return dip.from + (dip.low - dip.from) * (1 - (1 - p) * (1 - p))
        }
        let p = CGFloat(min(1, (t - dip.down) / Self.dipUp))
        return dip.low + (1 - dip.low) * (p * p * (3 - 2 * p))
    }
}
