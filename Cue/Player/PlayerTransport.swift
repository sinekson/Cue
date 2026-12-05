import AVKit
import UIKit

/// What the bar plays: the engine (`PlayerController`) or a trailer's
/// `AVPlayer` (`TrailerController`).
@MainActor protocol TransportMedia: AnyObject {
    var duration: Double { get }
    /// Where the bar stands while nothing is scrubbed.
    var position: Double { get }
    var isPaused: Bool { get }
    func play()
    func pause()
    func togglePlayPause()
    func seek(to seconds: Double) async
}

/// The bar's behaviour, one for the player and the trailer: a press is 10 s
/// and presses add up, one seek 0.3 s after the last input; held 0.5 s
/// playing, the scan; paused, a swipe is fine control with a glide; and the
/// controls' own timing (up 3 s after a press, Back's grace once they hide by
/// themselves). Drives `overlay`; what's around the bar stays the owner's.
@MainActor final class PlayerTransport: NSObject {
    let overlay: PlayerOverlay
    weak var media: TransportMedia?
    /// Scrubbing is allowed (the player: once the picture has played).
    var canScrub: () -> Bool = { true }
    /// The target moved (the player's preview stills).
    var moved: () -> Void = {}
    /// A seek is on its way (the player's resume floor goes).
    var committed: () -> Void = {}
    /// Scrubbing ended or committed.
    var ended: () -> Void = {}

    /// How long the overlay stays after a press.
    private static let overlaySeconds: TimeInterval = 3
    /// Back in this long after the controls hid by themselves was meant for them.
    private static let backGuardSeconds: TimeInterval = 1
    /// A press moves the target this far, paused or playing.
    private static let scrubStep: Double = 10
    /// Paused, a swipe is fine control: about 45 s across the pad, whatever the
    /// title's length, so going far stays a job for the scan.
    private static let swipeSecondsPerPoint: Double = 0.03
    /// A swipe lets go with its speed and eases out over this.
    private static let swipeFastSpeed: Double = 2000
    private static let swipeMostGain: Double = 4
    private static let glideSeconds: Double = 0.25
    private static let glideStop: Double = 1
    /// Playing, a press held this long starts the scan, which goes on by itself.
    private static let scanHoldSeconds: TimeInterval = 0.5
    /// The scan's slider, in seconds of title per second. The picture is paused:
    /// the engine plays 2× at most and never backwards.
    private static let scanSpeeds: [Double] = [30, 120, 300, 600]
    /// The seek waits this long after the last input, so a run of inputs is one seek.
    private static let scrubCommitSeconds: TimeInterval = 0.3
    /// The bar follows at this rate; the swipe comes in at twice it.
    private static let scrubDrawInterval: TimeInterval = 1.0 / 30

    private var overlayUntil = Date.distantPast
    private var backGuardUntil = Date.distantPast
    /// Back put them away: they stay gone, even paused, until the next press.
    var dismissed = false

    /// Where the viewer is scrubbing to; playback goes on until it lands.
    private(set) var target: Double?
    private var commitAt = Date.distantPast
    private var lastDraw = Date.distantPast
    /// Where a commit is going: the bar stays there until the seek is done.
    private(set) var landing: Double?
    /// The arrow going down, until it's up or the scan takes over.
    private var holdDirection: Double = 0
    private var holdWait: Task<Void, Never>?
    private(set) var scan: (direction: Double, level: Int)?
    /// The way of the last arrow press in this scrub; 0 once a swipe took over.
    private var stepDirection: Double = 0
    private var glide: Double = 0
    private var runLink: CADisplayLink?
    private(set) var panning = false
    private var panLast: CGFloat = 0
    private var seekGeneration = 0

    init(overlay: PlayerOverlay) {
        self.overlay = overlay
        super.init()
    }

    // MARK: The controls' timing

    /// A press: the controls up for a while, Back's dismissal forgotten.
    func wake() {
        dismissed = false
        overlayUntil = Date().addingTimeInterval(Self.overlaySeconds)
    }

    /// Back put them away.
    func dismiss() { dismissed = true }

    /// The press's while is over (the shelf took over).
    func expire() { overlayUntil = .distantPast }

    /// Up for a press's while, or paused, unless Back put them away.
    var wantsShown: Bool {
        !dismissed && (media?.isPaused == true || Date() < overlayUntil)
    }

    /// The overlay is about to be `shown`; `byThemselves`: if they go now, it's
    /// their own timing, so Back's grace starts.
    func noteShown(_ shown: Bool, byThemselves: Bool) {
        if overlay.isShown, !shown, !dismissed, byThemselves {
            backGuardUntil = Date().addingTimeInterval(Self.backGuardSeconds)
        }
    }

    /// Back just after they hid by themselves: meant for them.
    var inBackGrace: Bool { Date() < backGuardUntil }

    // MARK: The bar

    var isScrubbing: Bool { target != nil || scan != nil }
    var isFine: Bool { media?.isPaused == true && scan == nil }
    /// The scan and anything paused: nothing has landed, so the fill stays.
    var isDetached: Bool { scan != nil || isFine }
    /// Where the bar stands.
    var time: Double { target ?? landing ?? media?.position ?? 0 }

    var mark: PlayerOverlay.Mark? {
        if let scan { return .scan(forward: scan.direction > 0, level: scan.level) }
        if stepDirection != 0, target != nil { return .step(forward: stepDirection > 0) }
        return media?.isPaused == true && landing == nil ? .paused : nil
    }

    var scanVelocity: Double {
        scan.map { $0.direction * Self.scanSpeeds[$0.level] } ?? 0
    }

    /// Select, Play, Left and Right on the bar; false: not the bar's.
    func press(_ type: UIPress.PressType) -> Bool {
        switch type {
        case .select where target != nil, .playPause where target != nil:
            wake()
            commit(resume: true)
        case .select, .playPause:
            wake()
            media?.togglePlayPause()
        case .leftArrow:
            wake()
            arrowPressed(-1)
        case .rightArrow:
            wake()
            arrowPressed(1)
        default:
            return false
        }
        return true
    }

    /// Back's part: a scan lands, a scrub cancels; false: nothing of the bar's.
    func back() -> Bool {
        if scan != nil {
            commit(resume: true)
        } else if target != nil {
            end()
            wake()
        } else {
            return false
        }
        return true
    }

    /// The scrub, landed (a prompt's skip: straight there).
    func seek(to seconds: Double) {
        guard let media else { return }
        target = min(seconds, max(media.duration - 1, 0))
        commit()
    }

    /// A new title in the same player: nothing of the last one's.
    func reset() {
        seekGeneration &+= 1
        end()
        landing = nil
    }

    func move(to seconds: Double, press: Bool = false) {
        guard let media, canScrub(), media.duration > 0 else { return }
        let target = min(max(seconds, 0), max(media.duration - 1, 0))
        self.target = target
        commitAt = Date().addingTimeInterval(Self.scrubCommitSeconds)
        overlay.setScrubbing(true, detached: isDetached)
        moved()
        guard press || Date().timeIntervalSince(lastDraw) >= Self.scrubDrawInterval else { return }
        lastDraw = Date()
        overlay.move(time: target, duration: media.duration, mark: mark, animated: press)
    }

    private func arrowPressed(_ direction: Double) {
        if scan != nil {
            shiftScan(direction)
        } else if panning, target != nil {
            // A swipe ending in a click on the pad's edge.
            commit(resume: true)
        } else {
            glide = 0
            stepDirection = direction
            move(to: (target ?? media?.position ?? 0) + direction * Self.scrubStep, press: true)
            if target != nil, !isFine { waitForHold(direction) }
        }
    }

    private func waitForHold(_ direction: Double) {
        holdDirection = direction
        holdWait?.cancel()
        holdWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.scanHoldSeconds))
            guard let self, !Task.isCancelled, self.holdDirection == direction else { return }
            self.holdDirection = 0
            self.scan = (direction, 0)
            self.media?.pause()
            self.startRun()
        }
    }

    /// An arrow let go: no scan, and the seek waits from here.
    func endHold(_ presses: Set<UIPress>) {
        guard presses.contains(where: { $0.type == .leftArrow || $0.type == .rightArrow }) else { return }
        stopHold()
        commitAt = Date().addingTimeInterval(Self.scrubCommitSeconds)
    }

    private func stopHold() {
        holdDirection = 0
        holdWait?.cancel()
    }

    /// The same way, faster; the other way, slower, and through the slowest
    /// speed it turns round.
    private func shiftScan(_ direction: Double) {
        guard let current = scan else { return }
        if direction == current.direction {
            scan?.level = min(current.level + 1, Self.scanSpeeds.count - 1)
        } else if current.level > 0 {
            scan?.level = current.level - 1
        } else {
            scan?.direction = direction
        }
    }

    private func startRun() {
        guard runLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(runStep))
        link.add(to: .main, forMode: .common)
        runLink = link
    }

    private func stopRun() {
        glide = 0
        runLink?.invalidate()
        runLink = nil
    }

    @objc private func runStep(_ link: CADisplayLink) {
        guard let target, let media else { return stopRun() }
        if let scan {
            let next = target + scan.direction * Self.scanSpeeds[scan.level] * link.duration
            move(to: next)
            if next <= 0 || next >= media.duration - 1 { commit(resume: true) }
        } else {
            move(to: target + glide * link.duration)
            glide *= exp(-link.duration / Self.glideSeconds)
            if abs(glide) < Self.glideStop { stopRun() }
        }
    }

    /// The owner's clock: a scrub left alone lands (paused, it waits for Select).
    func tick() {
        guard target != nil, holdDirection == 0, scan == nil, !panning, !isFine,
              Date() > commitAt else { return }
        commit()
    }

    func commit(resume: Bool = false) {
        guard let media, let target else { return }
        end()
        committed()
        seekGeneration &+= 1
        let generation = seekGeneration
        landing = target
        Task { [weak self] in
            await media.seek(to: target)
            guard let self, self.seekGeneration == generation else { return }
            if resume, !self.isScrubbing { media.play() }
            self.landing = nil
        }
    }

    func end() {
        target = nil
        stopHold()
        scan = nil
        stepDirection = 0
        stopRun()
        overlay.setPreview(nil)
        ended()
    }

    /// Slow stays exact; the gain grows evenly with the speed, so no point in the swipe jumps.
    private static func swipeSeconds(_ speed: Double) -> Double {
        swipeSecondsPerPoint * min(1 + abs(speed) / swipeFastSpeed, swipeMostGain)
    }

    /// A sideways swipe (paused: the owner's recognizer lets only those begin).
    func pan(_ pan: UIPanGestureRecognizer, in view: UIView) {
        switch pan.state {
        case .began:
            panning = true
            stepDirection = 0
            stopRun()
            panLast = pan.translation(in: view).x
        case .changed:
            let x = pan.translation(in: view).x
            defer { panLast = x }
            let speed = Double(pan.velocity(in: view).x)
            move(to: (target ?? media?.position ?? 0) + Double(x - panLast) * Self.swipeSeconds(speed))
            wake()
        case .ended:
            panning = false
            let speed = Double(pan.velocity(in: view).x)
            glide = speed * Self.swipeSeconds(speed)
            if abs(glide) >= Self.glideStop { startRun() }
        default:
            panning = false
            glide = 0
        }
    }

    /// Gone with its owner.
    func stop() {
        seekGeneration &+= 1
        stopHold()
        stopRun()
    }
}
