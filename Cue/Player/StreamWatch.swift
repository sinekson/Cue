import AetherEngine
import Foundation

/// Past the first frame, is the stream still there? Lost: an error, an end
/// well before the duration, or the clock getting nowhere while it should run
/// (CLAUDE.md, the player: "A stream lost mid-play").
///
/// Only the watching: the engine's numbers in each tick, a verdict out. The
/// player recovers (`PlayerController.recover`).
struct StreamWatch {
    /// Meant to play and getting nowhere this long: the engine's own
    /// reconnecting has had its turn and the link counts as lost.
    static let stuckSeconds: TimeInterval = 20
    /// Less than this ahead of the playhead, a stalled source has run dry.
    static let dryAheadSeconds: Double = 2
    /// An end further than this from the duration is the stream cutting out.
    static let earlyEndSeconds: Double = 30

    enum Lost: Equatable {
        case error
        case endedEarly(by: Double)
        case ranDry
        case clockStuck
    }

    enum Verdict: Equatable {
        case fine
        /// The source just ran dry here, this much ahead: not lost yet.
        case ranDry(at: Double, ahead: Double)
        case lost(Lost)
    }

    /// Where the picture stopped with the source gone. The engine's clock runs
    /// on, still "playing", over a frozen picture: it can't be believed.
    private(set) var dryAt: Double?
    private var drySince = Date()
    /// The clock's last value, and when it last moved.
    private var lastClock: Double = 0
    private var clockMoved = Date()
    /// Where a cut-short stream ended: ending there again is the file's real end.
    private var earlyEnd: Double?

    /// A new load: nothing dry, the clock's wait starting now.
    mutating func reset(now: Date = Date(), clearEarlyEnd: Bool = false) {
        dryAt = nil
        clockMoved = now
        if clearEarlyEnd { earlyEnd = nil }
    }

    /// One tick's look at the engine.
    mutating func check(state: PlaybackState, stalled: Bool, time: Double, buffered: Double,
                        duration: Double, now: Date = Date()) -> Verdict {
        defer { lastClock = time }
        switch state {
        case .error:
            return .lost(.error)
        case .ended:
            let short = duration - time
            let early = short > Self.earlyEndSeconds && earlyEnd.map { abs($0 - time) > Self.earlyEndSeconds } ?? true
            guard early else { return .fine }
            earlyEnd = time
            return .lost(.endedEarly(by: short))
        case .playing, .seeking:
            if stalled, buffered - time < Self.dryAheadSeconds {
                if dryAt == nil {
                    dryAt = time
                    drySince = now
                    return .ranDry(at: time, ahead: buffered - time)
                }
                return now.timeIntervalSince(drySince) > Self.stuckSeconds ? .lost(.ranDry) : .fine
            }
            dryAt = nil
            if time != lastClock { clockMoved = now }
            return now.timeIntervalSince(clockMoved) > Self.stuckSeconds ? .lost(.clockStuck) : .fine
        default:
            dryAt = nil
            clockMoved = now
            return .fine
        }
    }
}
