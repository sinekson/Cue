import AetherEngine
import UIKit

/// The subtitles on screen (CLAUDE.md, the player's subtitles): the engine's
/// cues drawn on their frame, ours for text, libass for an ASS track's signs
/// (`AssTrack`), pictures as they are; low at rest, rising to clear what comes
/// up, gone while scrubbing; the delay; the style's sample line.
///
/// Two views for the player to stack: `rising` makes way for the controls,
/// `fixed` (signs, lines asking for the top, the sample) stays put.
@MainActor
final class SubtitleLayer: NSObject {
    /// The foot above the bottom of the screen, at rest.
    static let rest: CGFloat = 90
    /// Clear of the title and the buttons.
    static let clear: CGFloat = 250
    static let topInset: CGFloat = 60
    /// How far the time runs on past the engine's, which it updates ten
    /// times a second. A stall stops it here.
    static let clockReach: CFTimeInterval = 0.25
    static let delayStep = 0.25
    static let sampleLines: [SubtitleText.Run] = [
        .init(text: "I didn't think you'd come back.\n", italic: false),
        .init(text: "Neither did I.", italic: true)
    ]

    let rising = UIView()
    let fixed = UIView()
    private let text = SubtitleText()
    private let image = UIImageView()
    private let top = SubtitleText()
    private let sample = SubtitleText()
    private var assTrack: AssTrack?
    private weak var engine: AetherEngine?
    private var link: CADisplayLink?
    private var clock: (time: Double, at: CFTimeInterval, shown: Double) = (0, 0, 0)
    /// The next start or end of a cue: the frame that changes what's up.
    private var nextEdge = Double.infinity
    private var floor = SubtitleLayer.rest

    /// Seconds a track shows later, for a file out of sync. Until the track or
    /// the episode changes.
    var delay: Double = 0 {
        didSet { if delay != oldValue { show() } }
    }

    var delayText: String? {
        guard delay != 0 else { return nil }
        return String(format: "%g s %@", abs(delay), delay > 0 ? "Later" : "Earlier")
    }

    /// The ASS track's signs are libass's (the HUD says so).
    var usesLibass: Bool { assTrack != nil }

    init(engine: AetherEngine?) {
        self.engine = engine
        super.init()
        for sub in [image, text] as [UIView] { rising.addSubview(sub) }
        rising.isUserInteractionEnabled = false
        fixed.addSubview(top)
        fixed.addSubview(sample)
        sample.alpha = 0
        fixed.isUserInteractionEnabled = false
    }

    // MARK: The player's calls

    func layout(in bounds: CGRect) {
        rising.bounds = bounds
        rising.center = CGPoint(x: bounds.midX, y: bounds.midY)
        fixed.frame = bounds
    }

    /// Every frame, a look at whether a cue starts or ends.
    func start() {
        let link = CADisplayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        assTrack?.stop()
        assTrack = nil
    }

    /// Where the foot sits (`rest`, `clear`, or above a prompt or the
    /// shelf), on the controls' spring; hidden while scrubbing.
    func place(floor: CGFloat, hidden: Bool) {
        if floor != self.floor {
            self.floor = floor
            UIView.animate(withDuration: Motion.presentDuration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0) {
                self.rising.transform = CGAffineTransform(translationX: 0, y: Self.rest - floor)
            }
        }
        let alpha: CGFloat = hidden ? 0 : 1
        if rising.alpha != alpha {
            UIView.animate(withDuration: Motion.fadeDuration) {
                self.rising.alpha = alpha
                self.fixed.alpha = alpha
            }
        }
    }

    /// The style changed: every line drawn again.
    func restyle() {
        for line in [text, top, sample] { line.render(within: width) }
        fit()
    }

    /// The sample line up while Subtitles is in use, a top line making way.
    func showSample(_ shown: Bool) {
        if shown, sample.show(Self.sampleLines, within: width) { fit() }
        let alpha: CGFloat = shown ? 1 : 0
        guard sample.alpha != alpha else { return }
        UIView.animate(withDuration: Motion.fadeDuration, delay: 0, options: [.beginFromCurrentState]) {
            self.sample.alpha = alpha
            self.top.alpha = 1 - alpha
        }
    }

    /// What's up at the engine's time, and when that next changes.
    func show() {
        guard let engine else { return }
        let time = self.time(engine)
        nextEdge = engine.subtitleCues.reduce(.infinity) { edge, cue in
            min(edge, cue.startTime > time ? cue.startTime : .infinity, cue.endTime > time ? cue.endTime : .infinity)
        }
        let cues = engine.subtitleCues.filter { $0.startTime <= time && time < $0.endTime }
        var runs: [SubtitleText.Run]
        var topRuns: [SubtitleText.Run] = []
        if let ass = updateAssTrack(engine) {
            (runs, topRuns) = ass.dialogue(in: engine.subtitleCues, at: time)
        } else {
            runs = SubtitleText.joined(cues.compactMap { cue -> [SubtitleText.Run]? in
                switch cue.body {
                case .richText(let parts): parts.map { .init(text: $0.text, italic: $0.isItalic) }
                case .text(let line): [.init(text: Self.plain(line), italic: false)]
                case .image: nil
                }
            })
        }
        let picture = cues.lazy.compactMap { cue -> SubtitleImage? in
            if case .image(let picture) = cue.body { return picture }
            return nil
        }.first

        let bottomChanged = text.show(runs, within: width)
        let topChanged = top.show(topRuns, within: width)
        if bottomChanged || topChanged { fit() }

        let bounds = fixed.bounds
        if let picture {
            image.image = UIImage(cgImage: picture.cgImage)
            image.frame = CGRect(
                x: picture.position.minX * bounds.width, y: picture.position.minY * bounds.height,
                width: picture.position.width * bounds.width, height: picture.position.height * bounds.height
            )
        } else {
            image.image = nil
        }
    }

    // MARK: Inside

    /// Lines wrap within 70 % of the width.
    private var width: CGFloat { fixed.bounds.width * 0.7 }

    @objc private func frame() {
        guard let engine, time(engine) >= nextEdge else { return }
        show()
    }

    /// The engine's time, run on between its updates, with the delay.
    private func time(_ engine: AetherEngine) -> Double {
        let source = engine.clock.sourceTime
        let now = CACurrentMediaTime()
        if source != clock.time { (clock.time, clock.at) = (source, now) }
        var time = source
        if engine.state == .playing { time += min(now - clock.at, Self.clockReach) }
        // An update landing just behind isn't a step back; a seek is.
        if time < clock.shown, clock.shown - time < Self.clockReach { time = clock.shown }
        clock.shown = time
        return time - delay
    }

    /// The ASS track on, kept across frames; nil on anything else.
    private func updateAssTrack(_ engine: AetherEngine) -> AssTrack? {
        let track = engine.subtitleTracks.first { $0.id == engine.activeSubtitleTrackIndex }
        guard let track, let header = track.assHeader ?? engine.sidecarASSHeader else {
            assTrack?.stop()
            assTrack = nil
            return nil
        }
        if assTrack?.trackID != track.id {
            assTrack?.stop()
            assTrack = AssTrack(trackID: track.id, header: header, fonts: engine.fontAttachments, host: fixed) { [weak self, weak engine] in
                engine.flatMap { self?.time($0) } ?? 0
            }
        }
        return assTrack
    }

    private func fit() {
        let bounds = fixed.bounds
        let size = text.fitted
        text.frame = CGRect(x: (bounds.width - size.width) / 2, y: bounds.height - Self.rest - size.height,
                            width: size.width, height: size.height)
        for line in [top, sample] {
            let size = line.fitted
            line.frame = CGRect(x: (bounds.width - size.width) / 2, y: Self.topInset, width: size.width, height: size.height)
        }
    }

    /// A line as it reads: no leftover tags.
    private static func plain(_ line: String) -> String {
        line.replacingOccurrences(of: "<[^>]+>|\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\N", with: "\n")
    }
}
