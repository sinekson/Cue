import Foundation

/// When the player's position is saved (CLAUDE.md, Progress): nothing until
/// 30 s have played in the session (a Start Over keeps its old position);
/// then to the device every 10 s, to the account on the first save and every
/// 30 s; both on pause.
///
/// Only the timing: the player saves what it returns (`PlayerController.save`).
struct ProgressSaving {
    /// Played this long in a session, it counts.
    static let countsAfterSeconds: Double = 30
    /// Worst-case loss if the app dies: periodic saves reach disk this often.
    static let saveInterval: TimeInterval = 10
    /// Every this many periodic saves also goes to the account (30 s).
    static let pushEvery = 3

    enum Save: Equatable {
        case none
        case device
        case deviceAndAccount
    }

    /// A test stream: nothing of it is saved.
    let isDemo: Bool
    /// Time actually played this session, seeks not included.
    private(set) var played: Double = 0
    private var wasPaused = false
    private var lastSave = Date.distantPast
    private var saves = 0

    init(isDemo: Bool) {
        self.isDemo = isDemo
    }

    /// Played long enough, past the first frame, and not a test stream.
    func counts(hasPlayed: Bool) -> Bool {
        hasPlayed && played >= Self.countsAfterSeconds && !isDemo
    }

    /// One tick of `seconds`: the time played added, and what to save now.
    mutating func tick(seconds: Double, hasPlayed: Bool, playing: Bool, paused: Bool,
                       now: Date = Date()) -> Save {
        if hasPlayed, playing { played += seconds }
        let justPaused = paused && !wasPaused
        wasPaused = paused
        guard counts(hasPlayed: hasPlayed) else { return .none }
        if justPaused { return .deviceAndAccount }
        guard now.timeIntervalSince(lastSave) > Self.saveInterval else { return .none }
        saves &+= 1
        return saves == 1 || saves % Self.pushEvery == 0 ? .deviceAndAccount : .device
    }

    /// A save went to the device, from a tick or not (a source change, leaving).
    mutating func saved(at now: Date = Date()) {
        lastSave = now
    }

    /// The next episode: a session of its own.
    mutating func reset() {
        self = ProgressSaving(isDemo: isDemo)
    }
}
