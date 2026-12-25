import UIKit

enum SourceCardStyle: String, CaseIterable {
    case styled, raw

    static let key = "cue.appearance.sourceCards"
    static var current: Self { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .raw }
    /// Down held on a link swaps to this for that list only (`SourcesRow`).
    var other: Self { self == .raw ? .styled : .raw }
}

/// What's playing, as Music's: three thin bars rising and falling, each at its
/// own slow pace, so they never read as the loading dots.
final class PlayingBars: UIView {
    static let size = CGSize(width: 16, height: 16)
    private let bars = (0..<3).map { _ in CALayer() }
    private static let barWidth: CGFloat = 3
    private static let paces: [CFTimeInterval] = [0.9, 1.25, 0.75]
    private static let lows: [CGFloat] = [0.3, 0.45, 0.25]

    var colour: UIColor = .white {
        didSet { bars.forEach { $0.backgroundColor = colour.cgColor } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        bars.forEach { layer.addSublayer($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap = (bounds.width - Self.barWidth * 3) / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.anchorPoint = CGPoint(x: 0.5, y: 1)
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(index) * (Self.barWidth + gap) + Self.barWidth / 2, y: bounds.height)
            bar.cornerRadius = Self.barWidth / 2
        }
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        run()
    }

    override var isHidden: Bool { didSet { run() } }

    /// Running only while seen; started again after the app was away.
    func run() {
        guard window != nil, !isHidden else {
            bars.forEach { $0.removeAnimation(forKey: "rise") }
            return
        }
        for (index, bar) in bars.enumerated() where bar.animation(forKey: "rise") == nil {
            let rise = CABasicAnimation(keyPath: "transform.scale.y")
            rise.fromValue = Self.lows[index]
            rise.toValue = 1
            rise.duration = Self.paces[index]
            rise.autoreverses = true
            rise.repeatCount = .infinity
            rise.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            rise.timeOffset = Self.paces[index] * Double(index) * 0.6
            bar.add(rise, forKey: "rise")
        }
    }
}

/// The resolution pill on a source card: a crisp solid pill matching the card's ink.
final class SourceBadge: UIView {
    let height: CGFloat = 34
    private static let padding: CGFloat = 12
    private let label = UILabel()
    /// The pill fill: the card's ink.
    var colour = UIColor(white: 1, alpha: TextLevel.primary) {
        didSet { backgroundColor = colour }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = colour
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 20, weight: .heavy)
        label.textColor = .black
        label.textAlignment = .center
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var words: String? {
        didSet {
            label.text = words
            isHidden = words == nil
        }
    }

    func width(upTo limit: CGFloat) -> CGFloat {
        min(ceil(label.sizeThatFits(.zero).width) + Self.padding * 2, limit)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }
}

/// One link, on the shelf and the stage, on the title's dominant colour:
/// dimmed at rest, less for what's playing; focused, lit and lifted.
/// Styled: every fact has one fixed place, and a place with nothing to show
/// stays clear, so a row can be scanned. Raw: the add-on's own text, its first
/// line large.
final class SourceCard: UICollectionViewCell {
    /// Styled: an episode card, the cell keeping its caption room so the tops line up.
    private static let face = PlayerShelf.card
    /// Raw: down to the episodes' caption baseline and 16:9, room for the
    /// add-on's text.
    static let rawFace = CGSize(width: FixedFocusMetrics.landscapeWidth(height: PlayerShelf.cardRow), height: PlayerShelf.cardRow)
    static func size(_ style: SourceCardStyle) -> CGSize {
        style == .raw ? rawFace : CGSize(width: face.width, height: PlayerShelf.cardRow)
    }
    private var faceSize: CGSize { isRaw ? Self.rawFace : Self.face }
    /// Every card's growth in points (`FixedFocusMetrics.focusGrowth`).
    private var lift: CGFloat { FixedFocusMetrics.focusLift(faceSize) }
    private static let inset: CGFloat = 28
    private static let lineGap: CGFloat = 6
    private static let footGap: CGFloat = 14
    private static let fadeHeight: CGFloat = 56
    /// A line of facts in Styled mode.
    private static let rowHeight: CGFloat = 28
    /// The rule's gap each side: to the language's baseline above, the foot's
    /// capitals below.
    private static let ruleGap: CGFloat = 16
    /// Room for the cached mark.
    private static let cachedRoom: CGFloat = 34
    /// A line's words stop this short of what sits at its end (score, cached mark).
    private static let endGap: CGFloat = 20
    /// The resolution's widest, so quality keeps its room.
    private static let playingEnd: CGFloat = 116
    /// Raw's first line: leading the card, not shouting.
    private static let rawNameFont = UIFont.systemFont(ofSize: 26, weight: .semibold)
    /// Details' size (used for Weight / Raw details).
    private static let detailFont = UIFont.systemFont(ofSize: 23)
    private static let factFont = UIFont.systemFont(ofSize: 22)
    private static let factMediumFont = UIFont.systemFont(ofSize: 22, weight: .medium)
    /// Raw's lines: the text's floor, add-ons' descriptions run long.
    private static let rawDetailFont = UIFont.systemFont(ofSize: 23)
    private static let footFont = UIFont.systemFont(ofSize: 20, weight: .semibold)
    private static let footKern: CGFloat = 2.4
    private static let nameFont = UIFont.systemFont(ofSize: 28, weight: .bold)
    /// The colour's brightness: dimmed at rest, less for what's playing, lit focused.
    private static let restLight: CGFloat = 0.24
    private static let playingLight: CGFloat = 0.3
    private static let focusLight: CGFloat = 0.4
    /// A link that didn't play: its words at about half.
    private static let failedDim: CGFloat = 0.5
    /// On the player's shelf: the colour at this, the glass showing through.
    private static let overFilmOpacity: CGFloat = 0.6

    private let tiltStage = UIView()
    private let card = UIView()
    private let shadow = UIView()
    private let sheenLayer = FocusTilt.makeSheenLayer()
    private let tilt = FocusTilt()
    /// Styled's places.
    private let styled = UIView()
    private let title = UILabel()
    private let resolution = SourceBadge()
    /// Size and bitrate.
    private let weight = UILabel()
    private let language = UILabel()
    /// Cached: a bolt (it starts at once); not cached: a dimmer hourglass;
    /// nothing where the add-on doesn't say.
    private let cached = UIImageView()
    private let video = UILabel()
    private let audio = UILabel()
    private let rule = UIView()
    private let score = UILabel()
    /// Raw's lines: one label a line with adaptive typography inside `rawContent`,
    /// panning gently on focus when a long formatter still overflows the card.
    private let text = UIView()
    private let rawContent = UIView()
    private let fade = CAGradientLayer()
    private var nameLines: [UILabel] = []
    private var detailLines: [UILabel] = []
    private var rawOverflow: CGFloat = 0
    private var rawScrollWork: DispatchWorkItem?
    /// The foot's own line, kept clear of the add-on's text, however long.
    private let foot = UILabel()
    /// Playing, or Didn't play: Styled, under the card in its caption room;
    /// Raw, at the foot. Led by the bars, or the mark.
    private let playing = UILabel()
    private let bars = PlayingBars()
    private let mark = UIImageView(image: UIImage(systemName: "play.slash"))
    /// The note's size under the card: the episodes' caption.
    private static let captionFont = UIFont.systemFont(ofSize: 22)
    private var isPlaying = false
    private var isRaw = false
    private var art: String?
    private var tint = SourceTint.plain
    private var footWords: String?
    private var cachedAlpha: CGFloat = 0.85
    private var overFilm = false
    private var estimatedBitrate = false
    /// Size and bitrate, rounded, their numbers apart from their units.
    private var weightParts: [(number: String, unit: String)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        tiltStage.isUserInteractionEnabled = false
        tiltStage.clipsToBounds = false
        contentView.addSubview(tiltStage)
        shadow.isUserInteractionEnabled = false
        tiltStage.addSubview(shadow)
        FixedFocusRing.attachShadow(to: shadow)
        card.clipsToBounds = true
        card.layer.cornerRadius = Spotlight.cornerRadius
        card.layer.cornerCurve = .continuous
        tiltStage.addSubview(card)
        title.font = Self.nameFont
        weight.font = Self.detailFont
        language.font = Self.factFont
        video.font = Self.factMediumFont
        audio.font = Self.factMediumFont
        cached.contentMode = .right
        cached.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: Self.factFont)
        score.font = .systemFont(ofSize: 22, weight: .semibold)
        score.textAlignment = .right
        for sub in [title, resolution, weight, language, cached, video, audio, rule, score] as [UIView] {
            styled.addSubview(sub)
        }
        text.clipsToBounds = true
        text.addSubview(rawContent)
        fade.colors = [UIColor.black.cgColor, UIColor.clear.cgColor]
        // A quiet note, not a label: the card's own brighter rest says it too.
        for sub in [styled, text, foot] as [UIView] { card.addSubview(sub) }
        card.layer.addSublayer(sheenLayer)
        mark.contentMode = .center
        applyFocus(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        tilt.detach(from: self, reset: true)
        cancelRawScroll()
        rawOverflow = 0
        estimatedBitrate = false
        video.numberOfLines = 1
        video.lineBreakMode = .byTruncatingTail
        title.text = nil
        resolution.words = nil
        cached.image = nil
        score.text = nil
        footWords = nil
    }

    /// The foot's spaced capitals.
    private func footText(_ words: String, _ colour: UIColor) -> NSAttributedString {
        NSAttributedString(string: words.uppercased(), attributes: [
            .font: Self.footFont, .kern: Self.footKern, .foregroundColor: colour,
        ])
    }

    /// `failed`: tried and didn't play: set aside, still to pick (a link that
    /// timed out can work a minute later).
    /// `overFilm`: on the shelf's glass, coloured by the picture under it: the
    /// card's colour lets that through a little.
    /// `style`: the list's look (Settings', or swapped there for a moment).
    func show(_ entry: StreamEntry, style: SourceCardStyle, playing isPlaying: Bool, failed: Bool = false, overFilm: Bool = false) {
        cancelRawScroll()
        rawOverflow = 0
        self.overFilm = overFilm
        isRaw = style == .raw
        styled.isHidden = isRaw
        text.isHidden = !isRaw
        self.isPlaying = isPlaying
        setTint(SourceTint.art)
        playing.text = isPlaying ? "Playing" : "Didn't play"
        // Raw has no caption room: its note stays on the card.
        let host = isRaw ? card : contentView
        playing.font = isRaw ? Self.detailFont : Self.captionFont
        mark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: playing.font)
        for sub in [playing, bars, mark] as [UIView] where sub.superview !== host { host.addSubview(sub) }
        playing.sizeToFit()
        playing.isHidden = !(isPlaying || failed)
        bars.isHidden = !isPlaying
        mark.isHidden = !failed || isPlaying
        styled.alpha = failed ? Self.failedDim : 1
        text.alpha = styled.alpha
        if isRaw {
            let words = (entry.displayName + "\n" + entry.displayDetail)
                .components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            nameLines = lines(words.first, into: nameLines, font: Self.rawNameFont)
            detailLines = lines(words.dropFirst().joined(separator: "\n"), into: detailLines, font: Self.rawDetailFont)
            footWords = nil
            estimatedBitrate = false
        } else {
            let found = entry.facts
            title.text = found.quality ?? found.fallbackHeadline ?? entry.sourceAddonName
            resolution.words = found.resolution
            let sizePart = found.size.flatMap(Self.rounded)
            if let br = found.bitrate, let brPart = Self.rounded(br) {
                estimatedBitrate = false
                weightParts = [sizePart, brPart].compactMap { $0 }
            } else if let bytes = entry.sizeBytes, bytes > 0,
                      let minutes = PlayStage.shared.scene?.meta.runtimeMinutes, minutes > 0 {
                let mbps = (Double(bytes) * 8) / (minutes * 60 * 1_000_000)
                if (0.5...250).contains(mbps),
                   let brPart = Self.rounded(String(format: "%.1f Mbps", mbps)) {
                    estimatedBitrate = true
                    weightParts = [sizePart, brPart].compactMap { $0 }
                } else {
                    estimatedBitrate = false
                    weightParts = [sizePart].compactMap { $0 }
                }
            } else {
                estimatedBitrate = false
                weightParts = [sizePart].compactMap { $0 }
            }
            language.text = found.language
            cached.image = found.cached.map { UIImage(systemName: $0 ? "bolt.fill" : "hourglass") } ?? nil
            cachedAlpha = found.cached == true ? 0.92 : 0.50
            audio.text = found.audio
            if found.video == nil && found.audio == nil && found.language == nil {
                video.text = found.fallbackSummary
                video.font = Self.factFont
                video.numberOfLines = 2
                video.lineBreakMode = .byTruncatingTail
            } else {
                video.text = found.video
                video.font = Self.factMediumFont
                video.numberOfLines = 1
                video.lineBreakMode = .byTruncatingTail
            }
            score.text = found.score
            // AIOStreams gathers other add-ons: the one that found this link.
            let isGathered = entry.sourceAddonName.localizedCaseInsensitiveContains("aiostreams")
            let source = (isGathered ? found.gatheredFrom : nil) ?? entry.sourceAddonName
            let origin = found.origin.filter { $0.caseInsensitiveCompare(source) != .orderedSame }
            footWords = ([source] + origin).joined(separator: " · ")
        }
        applyFocus(isFocused)
        setNeedsLayout()
    }

    private func lines(_ words: String?, into old: [UILabel], font: UIFont) -> [UILabel] {
        let wanted = (words ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).filter { !$0.isEmpty }
        var pool = old
        while pool.count > wanted.count { pool.removeLast().removeFromSuperview() }
        while pool.count < wanted.count {
            let line = UILabel()
            line.numberOfLines = 0
            line.lineBreakMode = .byWordWrapping
            rawContent.addSubview(line)
            pool.append(line)
        }
        for (line, words) in zip(pool, wanted) {
            line.font = font
            line.text = words
        }
        return pool
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Bounds and centre: they may be grown (transformed).
        tiltStage.bounds = CGRect(origin: .zero, size: faceSize)
        tiltStage.center = CGPoint(x: bounds.midX, y: faceSize.height / 2)
        let localCenter = CGPoint(x: faceSize.width / 2, y: faceSize.height / 2)
        card.bounds = CGRect(origin: .zero, size: faceSize)
        card.center = localCenter
        FocusTilt.layoutSheen(sheenLayer, in: card.bounds)
        styled.frame = card.bounds
        shadow.center = localCenter
        sizeShadow()
        let inner = card.bounds.insetBy(dx: Self.inset, dy: Self.inset)
        let footHeight = ceil(Self.detailFont.lineHeight)
        let footY = inner.maxY - footHeight
        if isRaw {
            playing.frame.origin = CGPoint(x: inner.maxX - playing.bounds.width, y: footY)
            placeLead()
            foot.frame = .zero
            // The tabs name the add-on; the foot is only for Playing.
            layoutRaw(in: inner, bottom: playing.isHidden ? inner.maxY : footY - Self.footGap)
        } else {
            // The foot runs up to the score, as wide as it is, or the card's end.
            let scoreWidth = score.text?.isEmpty == false ? ceil(score.intrinsicContentSize.width) : 0
            let scoreRoom = scoreWidth > 0 ? scoreWidth + Self.endGap : 0
            foot.frame = CGRect(x: inner.minX, y: footY, width: inner.width - scoreRoom, height: footHeight)
            // As far from the foot's capitals as from the language's baseline.
            let capsTop = footY + (footHeight - Self.footFont.lineHeight) / 2 + Self.footFont.ascender - Self.footFont.capHeight
            rule.frame = CGRect(x: inner.minX, y: capsTop - Self.ruleGap - 1.5, width: inner.width, height: 1.5)
            score.frame = CGRect(x: inner.maxX - scoreWidth, y: foot.frame.midY - 20, width: scoreWidth, height: 40)
            layoutStyled(in: inner)
            placeNote()
        }
    }

    private func layoutStyled(in inner: CGRect) {
        let pill = resolution.width(upTo: Self.playingEnd)
        let titleHeight = ceil(Self.nameFont.lineHeight)
        let titleWidth = resolution.isHidden ? inner.width : inner.width - pill - 16
        title.frame = CGRect(x: inner.minX, y: inner.minY - 2, width: titleWidth, height: titleHeight)
        resolution.frame = CGRect(x: inner.maxX - pill, y: title.frame.midY - resolution.height / 2,
                                  width: pill, height: resolution.height)
        // Quality (or cleaned fallback) and weight from the top; middle facts stack upward from the rule with no blank gaps.
        weight.isHidden = weightParts.isEmpty
        weight.frame = CGRect(x: inner.minX, y: title.frame.maxY + 4, width: inner.width,
                              height: weightParts.isEmpty ? 0 : Self.rowHeight)

        let baseline = rule.frame.minY - Self.ruleGap
        let lastY = baseline - (Self.rowHeight - Self.factFont.lineHeight) / 2 - Self.factFont.ascender
        let markRoom = cached.image == nil ? 0 : Self.cachedRoom + 8
        cached.frame = CGRect(x: inner.maxX - Self.cachedRoom, y: lastY, width: Self.cachedRoom, height: Self.rowHeight)

        let middle = [language, audio, video]
        var visible: [UILabel] = []
        for label in middle {
            let empty = label.text?.isEmpty ?? true
            label.isHidden = empty
            if !empty { visible.append(label) }
        }

        let minTop = (weightParts.isEmpty ? title.frame.maxY : weight.frame.maxY) + 4
        var cursorBottom = lastY + Self.rowHeight
        for (index, label) in visible.enumerated() {
            let rowWidth = index == 0 ? max(80, inner.width - markRoom) : inner.width
            let rowHeight: CGFloat
            if label === video, label.numberOfLines == 2 {
                let fit = ceil(label.sizeThatFits(CGSize(width: rowWidth, height: Self.rowHeight * 2)).height)
                rowHeight = min(Self.rowHeight * 2, max(Self.rowHeight, fit))
            } else {
                rowHeight = Self.rowHeight
            }
            let y = max(minTop, cursorBottom - rowHeight)
            label.frame = CGRect(x: inner.minX, y: y, width: rowWidth, height: rowHeight)
            cursorBottom = y
        }
    }

    /// Styled: under the card as the episodes' caption, keeping its distance
    /// to the card at its focused size.
    private func placeNote() {
        let lead = PlayingBars.size.width + Self.leadGap
        let top = Self.face.height * (isFocused ? 1 + lift : 1) / 2 + tiltStage.center.y + FixedFocusMetrics.infoGap
        let left = tiltStage.center.x - Self.face.width / 2 + FixedFocusMetrics.textIndent
        playing.frame = CGRect(x: left + lead, y: top, width: playing.bounds.width, height: 30)
        placeLead()
    }
    private static let leadGap: CGFloat = 10

    /// The bars or the mark before the words, standing on their baseline.
    private func placeLead() {
        let font = playing.font!
        let baseline = playing.frame.minY + (playing.frame.height - font.lineHeight) / 2 + font.ascender
        let size = PlayingBars.size
        bars.frame = CGRect(x: playing.frame.minX - Self.leadGap - size.width, y: baseline - size.height,
                            width: size.width, height: size.height)
        mark.frame = CGRect(x: bars.frame.minX - 4, y: baseline - font.capHeight / 2 - 12, width: size.width + 8, height: 24)
    }

    private static let rawTiers: [(name: CGFloat, detail: CGFloat, gap: CGFloat)] = [
        (26, 23, 6), (24, 21, 4), (22, 19, 3), (20, 18, 2)
    ]

    private static func isFilenameLine(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if [".mkv", ".mp4", ".avi", ".mov", ".m4v", ".ts", ".webm"].contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        let separators = trimmed.filter { $0 == "." || $0 == "_" }.count
        let spaces = trimmed.filter { $0 == " " }.count
        return trimmed.count >= 42 && separators >= 4 && spaces <= 2
    }

    private func configureRawLine(_ line: UILabel, font: UIFont, width: CGFloat) {
        line.font = font
        let content = line.text ?? ""
        if Self.isFilenameLine(content) {
            line.numberOfLines = 2
            line.lineBreakMode = .byTruncatingMiddle
            line.adjustsFontSizeToFitWidth = false
            return
        }
        let singleWidth = (content as NSString).size(withAttributes: [.font: font]).width
        if singleWidth > width && singleWidth <= width * 1.18 {
            line.numberOfLines = 1
            line.lineBreakMode = .byTruncatingTail
            line.adjustsFontSizeToFitWidth = true
            line.minimumScaleFactor = 0.85
        } else {
            line.numberOfLines = 0
            line.lineBreakMode = .byWordWrapping
            line.adjustsFontSizeToFitWidth = false
        }
    }

    private func layoutRaw(in inner: CGRect, bottom: CGFloat) {
        let availableHeight = max(1, bottom - inner.minY)
        let allLines = nameLines + detailLines

        var chosenFrames: [CGRect] = []
        var totalHeight: CGFloat = 0

        for (tierIndex, tier) in Self.rawTiers.enumerated() {
            let nameFont = UIFont.systemFont(ofSize: tier.name, weight: .semibold)
            let detailFont = UIFont.systemFont(ofSize: tier.detail)
            var y: CGFloat = 0
            var frames: [CGRect] = []
            frames.reserveCapacity(allLines.count)

            for (index, line) in allLines.enumerated() {
                if index > 0 { y += tier.gap }
                let font = index < nameLines.count ? nameFont : detailFont
                configureRawLine(line, font: font, width: inner.width)
                let h = ceil(line.sizeThatFits(CGSize(width: inner.width, height: .greatestFiniteMagnitude)).height)
                frames.append(CGRect(x: 0, y: y, width: inner.width, height: h))
                y += h
            }
            chosenFrames = frames
            totalHeight = y
            if y <= availableHeight || tierIndex == Self.rawTiers.count - 1 { break }
        }

        for (line, frame) in zip(allLines, chosenFrames) {
            line.frame = frame
        }

        text.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: availableHeight)
        let savedY = rawContent.frame.origin.y
        let clampedY = max(-max(0, totalHeight - availableHeight), min(0, savedY))
        rawContent.frame = CGRect(x: 0, y: clampedY, width: inner.width, height: max(availableHeight, totalHeight))
        rawOverflow = max(0, totalHeight - availableHeight)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = text.bounds
        let from = (text.bounds.height - Self.fadeHeight) / max(text.bounds.height, 1)
        fade.locations = [NSNumber(value: Double(from)), 1]
        CATransaction.commit()
        text.layer.mask = rawOverflow > 1 ? fade : nil

        if isFocused && rawOverflow > 1 && rawScrollWork == nil && abs(rawContent.frame.origin.y) < 1 {
            scheduleRawScroll()
        } else if rawOverflow <= 1 {
            cancelRawScroll()
        }
    }

    private func scheduleRawScroll() {
        rawScrollWork?.cancel()
        let overflow = rawOverflow
        guard isRaw, overflow > 1 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRaw, self.isFocused, self.rawOverflow > 1 else { return }
            let duration = max(1.2, Double(self.rawOverflow) / 35.0)
            UIView.animate(withDuration: duration, delay: 0,
                           options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.rawContent.frame.origin.y = -self.rawOverflow
            }
        }
        rawScrollWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func cancelRawScroll() {
        rawScrollWork?.cancel()
        rawScrollWork = nil
        rawContent.layer.removeAllAnimations()
        rawContent.frame.origin.y = 0
    }

    /// Sized, not scaled, as the focus ring.
    private func sizeShadow() {
        let size = faceSize
        shadow.bounds = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
    }

    private var scale: CGFloat = 1
    private var pressed = false

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { setPressed(true) }
        super.pressesBegan(presses, with: event)
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { setPressed(false) }
        super.pressesEnded(presses, with: event)
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { setPressed(false) }
        super.pressesCancelled(presses, with: event)
    }

    private func setPressed(_ new: Bool) {
        guard new != pressed else { return }
        pressed = new
        UIView.animate(withDuration: new ? 0.12 : 0.2, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.applyFocus(self.isFocused)
        }
    }

    private func setTint(_ new: String?) {
        guard new != art else { return }
        art = new
        tint = SourceTint.cached(for: new) ?? SourceTint.plain
        applyFocus(isFocused)
        guard SourceTint.cached(for: new) == nil, let new else { return }
        Task { @MainActor [weak self] in
            let found = await SourceTint.tint(for: new)
            guard let self, self.art == new else { return }
            self.tint = found
            UIView.animate(withDuration: Motion.fadeDuration) { self.applyFocus(self.isFocused) }
        }
    }

    /// Every word in the card's ink, at its level.
    private func applyInk() {
        let ink = { SourceTint.ink(self.tint, $0) }
        nameLines.forEach { $0.textColor = ink(0.95) }
        detailLines.forEach { $0.textColor = ink(0.8) }
        title.textColor = ink(0.95)
        score.textColor = ink(0.95)
        weight.textColor = ink(0.85)
        language.textColor = ink(0.88)
        [video, audio].forEach { $0.textColor = ink(0.78) }
        cached.tintColor = ink(cachedAlpha)
        weight.attributedText = weightText(ink)
        rule.backgroundColor = ink(0.24)
        // Under the card: the caption's white, brighter focused.
        let caption = UIColor.white.withAlphaComponent(isFocused ? TextLevel.primary : TextLevel.secondary)
        playing.textColor = isRaw ? ink(0.55) : caption
        bars.colour = isRaw ? ink(0.7) : caption
        mark.tintColor = playing.textColor
        resolution.colour = ink(TextLevel.primary)
        foot.attributedText = footWords.map { footText($0, ink(0.7)) }
        let words = nameLines + detailLines + [title, score, weight, language, video, audio, foot] + (isRaw ? [playing] : [])
        words.forEach(Self.press)
        Self.pressDarkEdge(cached.layer)
        // Pressed into the card only where it's on it.
        for layer in [bars.layer, mark.layer] {
            if isRaw { Self.pressDarkEdge(layer) } else { layer.shadowOpacity = 0 }
        }
        if !isRaw { playing.shadowColor = nil }
    }

    /// "6.6 GB at 37 Mbps": the numbers at the line's level in equal-width
    /// digits, so they line up across the row; units and "at" a level down.
    private func weightText(_ ink: (CGFloat) -> UIColor) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let number: [NSAttributedString.Key: Any] = [.font: Self.weightFont, .foregroundColor: ink(0.85)]
        let quiet: [NSAttributedString.Key: Any] = [.font: Self.detailFont, .foregroundColor: ink(TextLevel.secondary)]
        for (index, part) in weightParts.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: " at ", attributes: quiet)) }
            let isBitratePart = estimatedBitrate && (index == 1 || weightParts.count == 1)
            let digits = isBitratePart ? "~\(part.number)" : part.number
            text.append(NSAttributedString(string: digits, attributes: number))
            text.append(NSAttributedString(string: " " + part.unit, attributes: quiet))
        }
        return text
    }
    private static let weightFont = UIFont.monospacedDigitSystemFont(ofSize: 23, weight: .regular)

    /// "6.56 GB" → 6.6 GB, "36.69 Mbps" → 37 Mbps: a decimal only under 10.
    private static func rounded(_ value: String) -> (number: String, unit: String)? {
        let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let amount = Double(parts[0]) else { return nil }
        let number = amount < 10 && amount.rounded() != amount
            ? String(format: "%.1f", amount) : String(format: "%.0f", amount)
        return (number, parts[1])
    }

    /// Letterpress: the words pressed into the card, lit from above: a dark edge at the top of each letter, a faint light one below.
    private static func press(_ label: UILabel) {
        label.shadowColor = UIColor.white.withAlphaComponent(pressLight)
        label.shadowOffset = CGSize(width: 0, height: 1)
        pressDarkEdge(label.layer)
    }

    private static func pressDarkEdge(_ layer: CALayer) {
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = pressDark
        layer.shadowOffset = CGSize(width: 0, height: -1)
        layer.shadowRadius = 0
    }
    private static let pressLight: CGFloat = 0.18
    private static let pressDark: Float = 0.45

    private func cardColour(_ focused: Bool) -> UIColor {
        SourceTint.shade(tint, focused ? Self.focusLight : isPlaying ? Self.playingLight : Self.restLight)
            .withAlphaComponent(overFilm ? Self.overFilmOpacity : 1)
    }

    /// As `FixedFocusDestinationCell`: the same lift and shadow.
    private func applyFocus(_ focused: Bool) {
        applyInk()
        card.backgroundColor = cardColour(focused)
        scale = focused ? 1 + lift - (pressed ? FixedFocusMetrics.pressDrop(faceSize) : 0) : 1
        card.transform = CGAffineTransform(scaleX: scale, y: scale)
        sizeShadow()
        shadow.alpha = focused ? 1 : 0
        if !isRaw { placeNote() }
        if isRaw && focused && rawOverflow > 1 {
            scheduleRawScroll()
        } else {
            cancelRawScroll()
        }
        tilt.setActive(focused, on: self, target: tiltStage, sheen: sheenLayer, style: .landscape)
        if focused { superview?.bringSubviewToFront(self) }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isFocused
        FixedFocusMotion.run(duration: Motion.moveDuration) {
            self.applyFocus(focused)
        } completion: { _ in }
    }
}
