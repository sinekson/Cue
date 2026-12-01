import UIKit

/// The bare overlay: what's playing, where it is, and a spinner while the
/// engine waits. Shows nothing that takes focus.
final class PlayerOverlay: UIView {
    /// A view, so the gradient follows the bounds without its own animation.
    /// What goes beside the time, as Apple's.
    enum Mark: Equatable {
        case paused
        case step(forward: Bool)
        case scan(forward: Bool, level: Int)

        var symbol: String {
            switch self {
            case .paused: "pause.circle"
            case .step(let forward): forward ? "goforward.10" : "gobackward.10"
            case .scan(let forward, _): forward ? "forward.circle" : "backward.circle"
            }
        }

        /// The scan's level, from the second on.
        var number: String? {
            if case .scan(_, let level) = self, level > 0 { return String(level + 1) }
            return nil
        }
    }

    private(set) var isShown = false

    private let controls = UIView()
    private let title = UILabel()
    private let episode = UILabel()
    private let elapsed = UILabel()
    private let remaining = UILabel()
    private let bar = UIView()
    /// Its own view: the bar clips.
    private let barShadow = UIView()
    private var barFocused = false
    /// What's on disk, every span of it, the dimmer white wherever the fill
    /// isn't: masked to the bar past the fill, so it moves with it.
    private let held = UIView()
    private let heldMask = UIView()
    private let fill = UIView()
    private let scrubStart = UIView()
    private let scrubMarker = UIView()
    private let markIcon = UIImageView()
    private let markNumber = UILabel()
    private var mark: Mark?
    private let spinner = LoadingSymbol(size: 64)
    private let preview = UIImageView()
    private static let previewSize = CGSize(width: 480, height: 270)
    private let previewHolder = UIView()
    private var scrubStartFraction: CGFloat = 0
    private var fraction: CGFloat = 0
    private var isScrubbing = false
    private var isDetached = false
    private var promptUp = false
    private var heldSpans: [(from: CGFloat, to: CGFloat)] = []
    private static let barHeight: CGFloat = 8
    private static let restingFill: CGFloat = 0.56
    private static let focusedFill: CGFloat = 0.85
    /// To 12 pt, focused.
    private static let barGrowth = CGAffineTransform(scaleX: 1, y: 1.5)

    init(title text: String, episode line: String?) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        controls.alpha = 0
        addSubview(controls)
        addSubview(spinner)


        episode.font = .systemFont(ofSize: 26, weight: .medium)
        episode.textColor = CueInk.ui(TextLevel.body)
        title.text = text
        episode.text = line
        title.font = .systemFont(ofSize: 32, weight: .medium)
        title.textColor = CueInk.ui(TextLevel.primary)
        for label in [title, episode] {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOffset = .zero
            label.layer.shadowRadius = 8
            label.layer.shadowOpacity = 0.8
        }
        for label in [elapsed, remaining] {
            label.font = .monospacedDigitSystemFont(ofSize: 24, weight: .regular)
            label.textColor = CueInk.ui(TextLevel.primary)
        }
        remaining.textAlignment = .right
        markIcon.tintColor = CueInk.ui(TextLevel.primary)
        markIcon.isHidden = true
        markNumber.font = .monospacedDigitSystemFont(ofSize: 24, weight: .medium)
        markNumber.textColor = CueInk.ui(TextLevel.primary)
        bar.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        bar.layer.cornerRadius = Self.barHeight / 2
        bar.clipsToBounds = true
        barShadow.layer.shadowColor = UIColor.black.cgColor
        barShadow.layer.shadowOpacity = 0.4
        barShadow.layer.shadowRadius = 10
        barShadow.layer.shadowOffset = .zero
        fill.backgroundColor = .white
        fill.alpha = Self.restingFill
        heldMask.backgroundColor = .black
        held.mask = heldMask
        for sub in [held, fill, scrubStart, scrubMarker] {
            bar.addSubview(sub)
        }
        for line in [scrubStart, scrubMarker] {
            line.backgroundColor = .white
            line.isHidden = true
        }
        preview.contentMode = .scaleAspectFit
        preview.backgroundColor = .black
        let clip = UIView()
        clip.layer.cornerRadius = Spotlight.cornerRadius
        clip.layer.cornerCurve = .continuous
        clip.clipsToBounds = true
        clip.layer.borderWidth = 1
        clip.layer.borderColor = UIColor.white.withAlphaComponent(0.2).cgColor
        clip.frame = CGRect(origin: .zero, size: Self.previewSize)
        preview.frame = clip.bounds
        clip.addSubview(preview)
        previewHolder.addSubview(clip)
        previewHolder.layer.shadowColor = UIColor.black.cgColor
        previewHolder.layer.shadowRadius = 36
        previewHolder.layer.shadowOffset = CGSize(width: 0, height: 10)
        previewHolder.layer.shadowPath = UIBezierPath(roundedRect: clip.bounds, cornerRadius: Spotlight.cornerRadius).cgPath
        previewHolder.layer.shadowOpacity = 0.7
        previewHolder.isHidden = true
        for sub in [title, episode, elapsed, markIcon, markNumber, remaining, barShadow, bar, previewHolder] as [UIView] {
            controls.addSubview(sub)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 80
        let width = bounds.width - inset * 2
        // Bounds and center: its transform is what the shelf pushes.
        controls.bounds = bounds
        controls.center = CGPoint(x: bounds.midX, y: bounds.midY)
        // Left above the bar, level with the buttons, clear of them.
        title.frame = CGRect(x: inset, y: bounds.height - 208, width: width - 220, height: 40)
        episode.frame = CGRect(x: inset, y: bounds.height - 242, width: width - 220, height: 32)
        bar.bounds = CGRect(x: 0, y: 0, width: width, height: Self.barHeight)
        bar.center = CGPoint(x: bounds.midX, y: bounds.height - 143)
        barShadow.bounds = bar.bounds
        barShadow.center = bar.center
        barShadow.layer.shadowPath = UIBezierPath(roundedRect: bar.bounds, cornerRadius: Self.barHeight / 2).cgPath
        placeFill()
        placeHeld()
        placeElapsed()
        remaining.frame = CGRect(x: inset + width - 200, y: bounds.height - 126, width: 200, height: 32)
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        placePreview()
    }

    func setBarFocused(_ focused: Bool) {
        guard focused != barFocused else { return }
        barFocused = focused
        UIView.animate(withDuration: Motion.focusDuration, delay: 0, usingSpringWithDamping: 1,
                       initialSpringVelocity: 0, options: [.beginFromCurrentState]) { [self] in
            bar.transform = focused ? Self.barGrowth : .identity
            barShadow.transform = bar.transform
            fill.alpha = focused ? Self.focusedFill : Self.restingFill
        }
    }

    /// Detached, the fill stops at the nearer of the two lines; past it the
    /// bar shows what's on disk, the scrub's span marked only by the lines.
    private func placeFill() {
        let (width, height) = (bar.bounds.width, Self.barHeight)
        let start = isDetached ? scrubStartFraction : fraction
        let from = min(fraction, start)
        fill.frame = CGRect(x: 0, y: 0, width: width * from, height: height)
        heldMask.frame = CGRect(x: width * from, y: 0, width: width * (1 - from), height: height)
        scrubStart.frame = CGRect(x: width * scrubStartFraction - 1, y: 0, width: 2, height: height)
        scrubMarker.frame = CGRect(x: width * fraction - 1, y: 0, width: 2, height: height)
    }

    private func placeHeld() {
        let width = bar.bounds.width
        held.frame = bar.bounds
        while held.subviews.count < heldSpans.count {
            let span = UIView()
            span.backgroundColor = UIColor.white.withAlphaComponent(0.25)
            held.addSubview(span)
        }
        for (index, span) in held.subviews.enumerated() {
            guard index < heldSpans.count else { span.isHidden = true; continue }
            let (from, to) = heldSpans[index]
            span.isHidden = false
            span.frame = CGRect(x: width * from, y: 0, width: width * max(to - from, 0), height: Self.barHeight)
        }
    }

    /// Under the marker, always, the mark to its right; the time left makes
    /// way for them at the end.
    private func placeElapsed() {
        let width = elapsed.intrinsicContentSize.width
        let extra = markWidth
        let marker = bar.frame.minX + bar.bounds.width * fraction - width / 2
        let x = min(max(marker, bar.frame.minX), bar.frame.maxX - width - extra)
        elapsed.frame = CGRect(x: x, y: bounds.height - 126, width: width, height: 32)
        placeMark()
        let alpha: CGFloat = x + width + extra > bar.frame.maxX - remaining.intrinsicContentSize.width - 24 ? 0 : 1
        guard remaining.alpha != alpha else { return }
        UIView.animate(withDuration: Motion.fadeDuration) { self.remaining.alpha = alpha }
    }

    private var markWidth: CGFloat {
        guard mark != nil else { return 0 }
        let number = markNumber.isHidden ? 0 : markNumber.intrinsicContentSize.width + 8
        return 12 + (markIcon.image?.size.width ?? 0) + number
    }

    private func placeMark() {
        let icon = markIcon.image?.size ?? .zero
        markIcon.frame = CGRect(x: elapsed.frame.maxX + 12, y: elapsed.frame.midY - icon.height / 2,
                                width: icon.width, height: icon.height)
        markNumber.frame = CGRect(x: markIcon.frame.maxX + 8, y: elapsed.frame.minY,
                                  width: markNumber.intrinsicContentSize.width, height: 32)
    }

    /// Placed at once: a mark coming in doesn't fly in from where it last was.
    private func setMark(_ new: Mark?) {
        guard new != mark else { return }
        mark = new
        // In the image itself: its size places it, and a configuration on the
        // view wouldn't change that.
        let size = UIImage.SymbolConfiguration(pointSize: 28, weight: .medium)
        markIcon.image = new.map { UIImage(systemName: $0.symbol, withConfiguration: size) } ?? nil
        markIcon.isHidden = new == nil
        markNumber.text = new?.number
        markNumber.isHidden = new?.number == nil
        placeMark()
    }

    private func placePreview() {
        let size = Self.previewSize
        let x = min(max(bar.frame.minX + bar.bounds.width * fraction - size.width / 2, bar.frame.minX),
                    bar.frame.maxX - size.width)
        previewHolder.frame = CGRect(x: x, y: bounds.height - 176 - size.height, width: size.width, height: size.height)
    }

    /// nil: time only (no still for that spot yet). The preview isn't there
    /// until its first still, then fades in.
    func setPreview(_ image: CGImage?) {
        guard image !== preview.image?.cgImage else { return }
        preview.image = image.map { UIImage(cgImage: $0) }
        if image == nil { hidePreview() } else { revealPreview() }
    }

    private func revealPreview() {
        guard previewHolder.isHidden else { return }
        previewHolder.alpha = 0
        previewHolder.isHidden = false
        UIView.animate(withDuration: Motion.fadeDuration) { self.previewHolder.alpha = 1 }
    }

    private func hidePreview() {
        previewHolder.layer.removeAllAnimations()
        previewHolder.isHidden = true
        previewHolder.alpha = 1
    }

    func setTitle(_ text: String, episode line: String?) {
        title.text = text
        episode.text = line
    }

    /// A prompt takes the title's place for as long as it's there.
    func setPromptUp(_ up: Bool) {
        guard up != promptUp else { return }
        promptUp = up
        fadeTitle()
    }

    private func fadeTitle() {
        let alpha: CGFloat = isDetached || promptUp ? 0 : 1
        UIView.animate(withDuration: Motion.fadeDuration) {
            self.title.alpha = alpha
            self.episode.alpha = alpha
        }
    }

    /// `detached`: the fill stays behind the marker. A press while playing
    /// isn't: the two move as one.
    func setScrubbing(_ scrubbing: Bool, detached: Bool) {
        if scrubbing, preview.image != nil {
            revealPreview()
        } else if !scrubbing {
            hidePreview()
        }
        if scrubbing != isScrubbing {
            scrubStartFraction = fraction
            scrubMarker.isHidden = !scrubbing
            isScrubbing = scrubbing
            placeElapsed()
        }
        let detach = scrubbing && detached
        guard detach != isDetached else { return }
        isDetached = detach
        scrubStart.isHidden = !detach
        fadeTitle()
        glide(placeFill)
    }

    private func glide(_ place: @escaping () -> Void) {
        UIView.animate(withDuration: Motion.moveDuration, delay: 0, usingSpringWithDamping: 1,
                       initialSpringVelocity: 0, options: [.beginFromCurrentState], animations: place)
    }

    func move(time: Double, duration: Double, mark: Mark?, animated: Bool = false) {
        fraction = duration > 0 ? CGFloat(min(max(time / duration, 0), 1)) : 0
        elapsed.text = duration > 0 ? Self.clock(time) : nil
        setMark(duration > 0 ? mark : nil)
        let place = { [self] in
            placeFill()
            placePreview()
            placeElapsed()
        }
        if animated { glide(place) } else { place() }
        remaining.text = duration > 0 ? "-" + Self.clock(max(duration - time, 0)) : nil
    }

    /// What's on disk, a shade over the empty bar.
    func setHeld(_ spans: [ClosedRange<Double>], duration: Double) {
        guard duration > 0 else { return }
        let clamp = { (t: Double) in CGFloat(min(max(t / duration, 0), 1)) }
        heldSpans = spans.map { (clamp($0.lowerBound), clamp($0.upperBound)) }
        UIView.performWithoutAnimation(placeHeld)
    }

    func update(time: Double, duration: Double, mark: Mark?, waiting: Bool) {
        move(time: time, duration: duration, mark: mark)
        if waiting != spinner.isAnimating {
            if waiting { spinner.startAnimating() } else { spinner.stopAnimating() }
        }
    }

    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        UIView.animate(withDuration: Motion.fadeDuration) {
            self.controls.alpha = shown ? 1 : 0
        }
    }

    /// Up as the shelf opens; in and out with no shelf, a short way as they fade.
    func setShift(_ shift: CGFloat) {
        UIView.animate(withDuration: Motion.presentDuration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0) {
            self.controls.transform = CGAffineTransform(translationX: 0, y: shift)
        }
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        let (hours, minutes, rest) = (total / 3600, total % 3600 / 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest)
                         : String(format: "%d:%02d", minutes, rest)
    }
}

/// What IntroDB knows of an episode or film: community timings, by IMDb id.
struct PlayerSegments {
    var recap: Range<Double>?
    var intro: Range<Double>?
    var outro: Range<Double>?

    static func fetch(meta: MetaItem, video: MetaVideo?) async -> PlayerSegments? {
        guard let id = ((video?.id ?? meta.id).firstMatch(of: /tt\d{6,}/) ?? meta.id.firstMatch(of: /tt\d{6,}/))
            .map({ String($0.output) }),
            var parts = URLComponents(string: "https://api.introdb.app/segments") else { return nil }
        parts.queryItems = [URLQueryItem(name: "imdb_id", value: id)]
        if let video {
            guard let season = video.season, let episode = video.episode else { return nil }
            parts.queryItems? += [URLQueryItem(name: "season", value: String(season)),
                                  URLQueryItem(name: "episode", value: String(episode))]
        } else {
            parts.queryItems?.append(URLQueryItem(name: "is_movie", value: "true"))
        }
        guard let url = parts.url,
              let (data, reply) = try? await URLSession.shared.data(from: url),
              (reply as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return PlayerSegments(recap: span(json["recap"]), intro: span(json["intro"]), outro: span(json["outro"]))
    }

    private static func span(_ value: Any?) -> Range<Double>? {
        guard let segment = value as? [String: Any],
              let start = seconds(segment["start_sec"]), let end = seconds(segment["end_sec"]),
              start < end else { return nil }
        return start..<end
    }

    /// A number, or "mm:ss".
    private static func seconds(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        guard let text = value as? String else { return nil }
        return text.split(separator: ":").reduce(0.0 as Double?) { total, part in
            guard let total, let part = Double(part) else { return nil }
            return total * 60 + part
        }
    }
}
