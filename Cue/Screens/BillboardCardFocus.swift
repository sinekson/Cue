import QuartzCore
import UIKit

/// The growth of a billboard card outside the rows (Tonight's deck):
/// focused, grown as every card; pressed a little less; held (its hold
/// menu) more. Only the sizes: the deck applies them.
struct BillboardCardFocus {
    /// Focused: grown as every card.
    var lit = false {
        didSet { if !lit { pressed = false; held = false } }
    }
    /// Select down on it: a little less grown (the press reaches the hidden
    /// focus cell, not the card).
    var pressed = false
    /// Its hold menu open: more grown, as every card.
    var held = false
    /// The card's scale now, for a card of `size`.
    func scale(card size: CGSize?) -> CGFloat {
        guard lit, let size else { return 1 }
        return 1 + FixedFocusMetrics.focusLift(size)
            - (pressed ? FixedFocusMetrics.pressDrop(size) : 0)
            + (held ? FixedFocusMetrics.heldGrowth(size) : 0)
    }
}
