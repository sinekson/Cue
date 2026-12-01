import SwiftUI

/// Every animation in the app is one of these four. No bounce anywhere:
/// springs with bounce 0 keep their speed when a new press interrupts them
/// (fast remote swipes), which timing curves can't.
/// Rule: one press, one movement.
enum Motion {
    static let focusDuration: Double = 0.3
    static let moveDuration: Double = 0.35
    static let fadeDuration: Double = 0.25
    /// Home Up/Down (a whole row plus the box opening): longer than `move`.
    static let verticalDuration: Double = 0.5
    static let presentDuration: Double = 0.45

    /// Focus outline, highlights, button focus, presses.
    static let focus: Animation = .spring(duration: focusDuration, bounce: 0)
    /// Rows sliding, wrapping, changing row.
    static let move: Animation = .spring(duration: moveDuration, bounce: 0)
    /// Crossfades: box art, text, chrome in and out.
    static let fade: Animation = .easeInOut(duration: fadeDuration)
    /// Screen changes: billboard ⇄ Details, box → Details.
    static let present: Animation = .spring(duration: presentDuration, bounce: 0)

    // The older pieces' (the toast; the press dip on the top bar's tabs and
    // the profile gate's tiles and keys): still their own curves, not yet the
    // four above.
    /// The Select-press dip of the card button styles (`View.cardPressDip`).
    static let pressScale: CGFloat = 0.97
    static let press: Animation = .easeOut(duration: 0.12)

    /// The app-wide toast (`ToastCenter`).
    enum Toast {
        static let show: Animation = .timingCurve(0.22, 1, 0.36, 1, duration: 0.22)
        static let hide: Animation = .timingCurve(0.4, 0, 0.6, 1, duration: 0.20)
        /// How long it stays.
        static let visible: Double = 2.6
    }
}
