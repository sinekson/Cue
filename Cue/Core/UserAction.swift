import UIKit

/// A change you made (a hold menu's pick, back from the player): for a
/// moment the rows take new content at once, even the row focus is in.
/// Only what you didn't do waits there for focus to leave
/// (`FixedFocusRowsController.update`): an action needs its answer on
/// screen at once (a removed card stayed until focus left the row).
@MainActor
enum UserAction {
    /// Long enough for the stores and Home's rows to follow the action.
    static let window: CFTimeInterval = 2
    static let acted = Notification.Name("cue.userActed")
    private static var until: CFTimeInterval = 0
    static var recent: Bool { CACurrentMediaTime() < until }

    static func mark() {
        until = CACurrentMediaTime() + window
        NotificationCenter.default.post(name: acted, object: nil)
    }
}
