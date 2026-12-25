import SwiftUI
import UIKit

/// THE STAGE PICTURE, in UIKit — the billboard's backdrop as a physical
/// sheet: the picture with the billboard's shade on it (one piece: a
/// change of title slides the next in over the last, shade and all), a
/// plain bottom edge.
///
/// Home: part of the Featured row (`FixedFocusRowCell`), so it moves with
/// exactly the rows' animation.
final class StagePictureView: UIView {
    static let pictureSize = CGSize(width: 1920, height: 1080)
    /// How far past the screen's edges the picture reaches (the room the
    /// old drift on a change needed; the transition's geometry keeps it).
    static let drift: CGFloat = 16
    /// HOME'S BILLBOARD AS A CARD (trying): the picture in a large card
    /// on the page — the rows' edges, `cardGap` under the top bar and
    /// above the next row's name, the cards' corners. (Full screen, edge
    /// to edge, was before.)
    static let cardGap: CGFloat = 40
    /// The `cardGap` above the next row's name is to the card GROWN (focus
    /// grows it round its middle): its room for the growth reserved, as a
    /// row's grown card's.
    static var homeCard: CGRect {
        let top = GlassSidebar.topBarTop + GlassSidebar.topBarItemHeight + cardGap
        let bottom = FixedFocusRowsLayout.nextNameY - cardGap
        let width = 1920 - 2 * Spotlight.screenInset
        // Its growth's share (by its width, the longer side).
        let growth = FixedFocusMetrics.focusLift(CGSize(width: width, height: 1))
        return CGRect(x: Spotlight.screenInset, y: top,
                      width: width, height: ((bottom - top) / (1 + growth / 2)).rounded())
    }
    /// DETAILS AS THE CARD, OPENED: its picture the same card, larger —
    /// `detailsInset` from the screen's top and sides (the rows' edges was
    /// before) — its foot `cardGap` above the episodes' name, as Home's
    /// card's; the buttons in it, bottom right. No focus of its own, never
    /// grown. (The card smaller, the buttons on the page under it, was
    /// before.)
    static let detailsInset: CGFloat = 24
    static var detailsCard: CGRect {
        let bottom = FixedFocusRowsLayout.nextNameY - cardGap
        return CGRect(x: detailsInset, y: detailsInset, width: 1920 - 2 * detailsInset,
                      height: bottom - detailsInset)
    }
    /// The stage's card while a link starts: Details' grown at its foot to
    /// the same gap from the screen's edge as its top and sides; the film
    /// grows from it to the screen (`CuePlayer.reveal`).
    static var startingCard: CGRect {
        CGRect(x: detailsInset, y: detailsInset, width: 1920 - 2 * detailsInset,
               height: 1080 - 2 * detailsInset)
    }
    /// Details' picture: out to the screen's top and sides, square, its foot
    /// `detailsCard`'s, which still places what's on it.
    static var detailsFrame: CGRect { CGRect(x: 0, y: 0, width: pictureSize.width, height: detailsCard.maxY) }
    /// Details' buttons, in its card bottom right where Home's dots are:
    /// their foot on the tagline's line, Play's caption ("S1:E5") under
    /// them in the margin.
    static var detailsButtonsY: CGFloat { detailsCard.maxY - cardMargin - DetailActionButton.height }
    /// Their right end, from the screen's right.
    static var detailsButtonsTrailing: CGFloat { 1920 - detailsCard.maxX + cardMargin }
    /// What's in it this far in from its sides and foot: the text bottom
    /// left, Details' buttons bottom right.
    static let cardMargin: CGFloat = 63
    /// A card's text block, its bottom (the tagline's line) at the margin.
    static func textBottom(_ card: CGRect) -> CGFloat { card.maxY - cardMargin + FixedFocusBillboardText.lineInset }
    /// The text's shift in from the rows' text edge.
    static func textIn(_ card: CGRect) -> CGFloat { card.minX + cardMargin - FixedFocusMetrics.titleInset }

    /// The picture as a card shows it (screen points, the card unscaled):
    /// the page's size, moved up or down for its faces (`Page.band`) — as
    /// far as they're known yet.
    static func cardPicture(in card: CGRect, url: String?) -> CGRect {
        let size = CGSize(width: pictureSize.width + 2 * drift, height: pictureSize.height)
        var picture = CGRect(origin: CGPoint(x: -drift, y: 0), size: size)
        if let centre = url.flatMap({ PictureFaces.centre($0, across: false) }) {
            picture.origin.y = min(card.minY, max(card.maxY - size.height, card.midY - centre * size.height))
        }
        return picture
    }
    /// Clipped to this (screen points, before the billboard's travel),
    /// nil: the whole picture.
    var cardFrame: CGRect? { didSet { setNeedsLayout() } }
    private let cardMask = UIView()
    /// Out to the screen's sides (Details'): square, no edge.
    private var bleeds: Bool { cardFrame?.minX == 0 }
    private var cardCorner: CGFloat { bleeds ? 0 : Spotlight.cornerRadius }
    /// The card's edge, as every card's (Card Outlines): the rim
    /// (`FixedFocusCardEdge.rim`), and the bright edge while focused
    /// (`cardLit`: Home's card). Inside the card's mask, over everything.
    private let cardRim = UIImageView()
    private let cardOutline = UIView()
    /// Home's card in focus: the bright edge (with Edges and Focus).
    var cardLit = false { didSet { cardOutline.alpha = cardLit ? 1 : 0 } }

    /// One title's picture with its own shade — and, on Home's billboard,
    /// its own text — on it: one card.
    private final class Page: UIView {
        let picture = UIImageView()
        let shade = UIImageView()
        var url: String?
        /// Home's card: its bottom fade (`StageArt.cardShade`), not the
        /// screen's left one.
        var inCard = false { didSet { if inCard != oldValue { setNeedsLayout() } } }
        /// Home's card, in its points: the picture moved up or down so its
        /// faces sit in the card (`faces`), never uncovering it.
        var band: CGRect? { didSet { if band != oldValue { setNeedsLayout() } } }
        /// Where its faces are, down the picture (0 top, 1 foot; nil: none
        /// found, it stays centred).
        var faces: CGFloat? { didSet { if faces != oldValue { setNeedsLayout() } } }
        private var textHost: UIHostingController<AnyView>?
        /// Its text (the trailer full screen: out).
        var textView: UIView? { textHost?.view }

        func setText(_ content: AnyView?) {
            guard let content else {
                textHost?.view.removeFromSuperview()
                textHost = nil
                return
            }
            let screen = content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let textHost {
                textHost.rootView = AnyView(screen)
                return
            }
            let host = UIHostingController(rootView: AnyView(screen))
            // On the picture: dark in both appearances (`CueInk`).
            host.overrideUserInterfaceStyle = .dark
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            host.safeAreaRegions = []
            addSubview(host.view)
            textHost = host
            setNeedsLayout()
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            StagePictureView.style(picture)
            addSubview(picture)
            addSubview(shade)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            // (Its place, not its frame: it may lean in — `lean`.)
            picture.bounds = CGRect(origin: .zero, size: bounds.size)
            picture.center = CGPoint(x: bounds.midX, y: bounds.midY)
            if inCard, let band, let faces {
                let shift = min(band.minY, max(band.maxY - bounds.height, band.midY - faces * bounds.height))
                picture.center.y += shift
            }
            shade.image = band.map { StageArt.cardShade($0.offsetBy(dx: -StagePictureView.drift, dy: 0)) }
                ?? StageArt.shade
            // The whole picture, edge to edge (on the screen's part only,
            // the strip past it showed as a bright line on a sliding edge).
            shade.frame = bounds
            // The trailer on the picture (`attachTrailer`): the screen's part.
            for case let video as TrailerSurface in subviews {
                video.frame = CGRect(x: StagePictureView.drift, y: 0,
                                     width: StagePictureView.pictureSize.width, height: bounds.height)
            }
            // The text in screen points (the screen's part of the picture).
            textHost?.view.frame = CGRect(x: StagePictureView.drift, y: 0,
                                          width: StagePictureView.pictureSize.width, height: bounds.height)
        }
    }

    private let sheet = UIView()
    private let clip = UIView()
    private let page = Page()
    /// Its text, for its title (nil: none).
    var text: ((MetaItem) -> AnyView)?
    private var shownItem: MetaItem?
    /// The trailer (`StageTrailer`) onto the current card, over its
    /// picture, under its shade: it goes out with the card.
    func attachTrailer(_ surface: TrailerSurface) {
        guard surface.superview !== page else { return }
        page.insertSubview(surface, aboveSubview: page.picture)
        page.setNeedsLayout()
    }

    /// The current title's text again (its data arriving: a rating, the
    /// tagline).
    func refreshText() {
        page.setText(shownItem.flatMap { text?($0) })
    }
    private var shownURL: String?
    /// Its picture let go while the player is up (`PictureRelease`): the
    /// billboard card or Details on a tab out of sight.
    private var releasedForPlayer = false
    @objc private func releaseForPlayer() {
        guard PictureRelease.outOfSight(self) else { return }
        releasedForPlayer = true
        FixedFocusImages.load(nil, into: page.picture, maxDimension: 0)
    }
    @objc private func restoreAfterPlayer() {
        guard releasedForPlayer else { return }
        releasedForPlayer = false
        load(page.url, into: page.picture)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(releaseForPlayer),
                                               name: PictureRelease.release, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(restoreAfterPlayer),
                                               name: PictureRelease.restore, object: nil)
        isUserInteractionEnabled = false
        clipsToBounds = false
        addSubview(sheet)
        clip.clipsToBounds = true
        clip.backgroundColor = .black
        sheet.addSubview(clip)
        clip.addSubview(page)
        for edge in [cardRim, cardOutline] {
            edge.isUserInteractionEnabled = false
            addSubview(edge)
        }
        cardOutline.layer.cornerRadius = Spotlight.cornerRadius
        cardOutline.layer.cornerCurve = .continuous
        cardOutline.layer.borderColor = FixedFocusRing.color.cgColor
        cardOutline.alpha = 0
        FixedFocusRing.follow(self)
        Self.live.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    fileprivate static func style(_ view: UIImageView) {
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
    }

    /// The picture, a little wider than the screen: drifting, its edges
    /// never come into view.
    private var pageFrame: CGRect {
        CGRect(x: -Self.drift, y: 0, width: Self.pictureSize.width + 2 * Self.drift,
               height: Self.pictureSize.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let picture = CGRect(origin: .zero, size: Self.pictureSize)
        sheet.frame = picture
        clip.frame = picture
        page.frame = pageFrame
        // A card: no black behind the pictures (unmasked, it covered the page).
        clip.backgroundColor = cardFrame != nil ? .clear : .black
        page.inCard = cardFrame != nil
        page.band = cardFrame?.offsetBy(dx: Self.drift, dy: 0)
        if let cardFrame {
            if cardMask.layer.animationKeys()?.isEmpty ?? true {
                cardMask.frame = fullScreen ? CGRect(origin: .zero, size: Self.pictureSize) : cardFrame
                cardMask.layer.cornerRadius = fullScreen ? 0 : cardCorner
            }
            cardMask.backgroundColor = .black
            cardMask.layer.cornerCurve = .continuous
            if mask !== cardMask { mask = cardMask }
            cardRim.frame = cardFrame
            cardOutline.frame = cardFrame
        } else {
            if mask != nil { mask = nil }
        }
        cardRim.image = cardFrame == nil || bleeds ? nil : FixedFocusCardEdge.rim
        cardOutline.layer.borderWidth = cardFrame == nil ? 0 : FixedFocusRing.width
    }

    /// Details' trailer full screen: the card's window opens to the
    /// screen, the trailer staying where it is (it's laid out on the whole
    /// screen; the card only shows part of it), on the opening's grow
    /// (`DetailTransition.pictureSettle`, `zoomInCurve`); back, closing
    /// as Back's shrink (`shrinkTime`, `shrinkCurve`). The text and shade
    /// fade out first and come back at the end.
    private(set) var fullScreen = false
    static let fullPartsFade: Double = 0.25

    func setFullScreen(_ full: Bool) {
        guard full != fullScreen, let cardFrame else { return }
        fullScreen = full
        let screen = CGRect(origin: .zero, size: Self.pictureSize)
        let (from, to) = full ? (cardFrame, screen) : (screen, cardFrame)
        let duration = full ? DetailTransition.pictureSettle : DetailTransition.shrinkTime
        let curve = full ? DetailTransition.zoomInCurve : DetailTransition.shrinkCurve
        let layer = cardMask.layer
        let current = layer.presentation()
        let start = current?.bounds ?? CGRect(origin: .zero, size: from.size)
        let startPosition = current?.position ?? CGPoint(x: from.midX, y: from.midY)
        let startRadius = current?.cornerRadius ?? (full ? cardCorner : 0)
        cardMask.frame = to
        layer.cornerRadius = full ? 0 : cardCorner
        let group = CAAnimationGroup()
        let bounds = CABasicAnimation(keyPath: "bounds")
        bounds.fromValue = start
        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = startPosition
        let radius = CABasicAnimation(keyPath: "cornerRadius")
        radius.fromValue = startRadius
        group.animations = [bounds, position, radius]
        group.duration = duration
        group.timingFunction = curve
        layer.add(group, forKey: "full")
        // The text and shade: out at the start, back over the end.
        let parts = [page.shade, page.textView].compactMap { $0 }
        UIView.animate(withDuration: Self.fullPartsFade, delay: full ? 0 : duration - Self.fullPartsFade,
                       options: [.curveEaseInOut, .beginFromCurrentState]) {
            for part in parts { part.alpha = full ? 0 : 1 }
            // The edge is the card's: gone while it's the screen.
            self.cardRim.alpha = full ? 0 : 1
        }
    }

    /// Details' stages on screen now, for Back (`DetailTransition`).
    private static let live = NSHashTable<StagePictureView>.weakObjects()
    static func details(_ itemID: String) -> StagePictureView? {
        live.allObjects.first { $0.bleeds && $0.window != nil && $0.shownItem?.id == itemID }
    }
    var textView: UIView? { page.textView }
    /// Details' buttons, on a view of their own over it.
    weak var buttons: UIView?
    /// A still of what's on the picture (the text, the buttons), without
    /// it, where it is on the screen.
    func still(of view: UIView?) -> UIView? {
        guard let view, let still = view.snapshotView(afterScreenUpdates: false) else { return nil }
        still.frame = view.convert(view.bounds, to: nil)
        return still
    }

    /// Its text: gone while Details' rows have focus, on their move.
    func setTextShown(_ shown: Bool) { page.textView?.alpha = shown ? 1 : 0 }

    /// The card on the screen as it's drawn now — Details' opening grows
    /// a window out of it (`DetailTransition.Window`): the card, its
    /// picture (moved for its faces) and the screen's part (a trailer's).
    func openingWindow() -> DetailTransition.Window? {
        guard let cardFrame, window != nil else { return nil }
        let screenPart = CGRect(x: Self.drift, y: 0, width: Self.pictureSize.width, height: page.bounds.height)
        return DetailTransition.Window(card: convert(cardFrame, to: nil),
                                       picture: page.picture.convert(page.picture.bounds, to: nil),
                                       screen: page.convert(screenPart, to: nil))
    }

    /// `item`: whose picture (its text on it — `text`).
    func show(_ url: String?, item: MetaItem? = nil) {
        guard url != shownURL || item?.id != shownItem?.id else { return }
        shownURL = url
        shownItem = item
        page.url = url
        page.faces = nil
        load(url, into: page.picture)
        refreshText()
        setNeedsLayout()
    }

    private func load(_ url: String?, into view: UIImageView) {
        FixedFocusImages.load(url, into: view, maxDimension: PictureSize.screen, faces: true) { [weak view] waiting in
            guard !waiting, let url, let page = view?.superview as? Page, page.url == url else { return }
            page.faces = PictureFaces.centre(url, across: false)
        }
    }

    /// Found ahead, from the picture decoded (focus resting, the opening's
    /// wait): Details frames it as the opening's window did
    /// (`PictureFaces`, every card's).
    static func prepareFaces(_ url: String) async {
        guard !PictureFaces.isKnown(url),
              let image = ImageCache.shared.image(for: RemoteImage.memoryKey(url, maxDimension: PictureSize.screen,
                                                                             maxPixels: nil))?.cgImage
        else { return }
        await PictureFaces.find(url, in: image)
    }
}

/// The shades over a picture, made once: bottom fades, the cards' way
/// (a fade from the left, darkest at the screen's edge, was Details' and
/// the full-screen billboard's: disliked beside the card's).
@MainActor
enum StageArt {
    /// A card's shade: the cards' bottom fade (`FixedFocusShade`'s curve,
    /// starting higher: the billboard's text is taller than a card's), no
    /// left fade. Always `cardFade` tall from the card's foot, so the same
    /// picture is as dark on Home's card and in Details (over each one's
    /// own height, Details' taller picture was darker in its middle). A
    /// column of the screen's height, stretched across.
    static func cardShade(_ card: CGRect) -> UIImage {
        let key = "\(card.maxY)"
        if let made = cardShades[key] { return made }
        let made = bottomFade(over: (card.maxY - cardFade)...card.maxY)
        cardShades[key] = made
        return made
    }
    /// For the text at the foot, the same size on every card: a value of
    /// its own, not a card's height.
    static let cardFade: CGFloat = 800
    /// Where `cardShade(drawn)` sits for a window at `card` on its way to or
    /// from `drawn`: foot on foot, smaller only on cards shorter than the fade.
    static func shadeFrame(_ drawn: CGRect, at card: CGRect) -> CGRect {
        let scale = min(1, card.height / cardFade)
        return CGRect(x: card.minX, y: card.maxY - drawn.maxY * scale,
                      width: card.width, height: StagePictureView.pictureSize.height * scale)
    }
    private static var cardShades: [String: UIImage] = [:]
    private static let cardStops: [(at: CGFloat, dark: CGFloat)] = [(0.3, 0), (0.55, 0.3), (0.8, 0.65), (1, 0.85)]
    /// THE CURVE: how dark at this share of the fade, eased between the
    /// stops.
    private static func dark(_ share: CGFloat) -> CGFloat {
        guard share > cardStops[0].at else { return cardStops[0].dark }
        for (a, b) in zip(cardStops, cardStops.dropFirst()) where share <= b.at {
            let t = (share - a.at) / (b.at - a.at)
            let eased = t * t * (3 - 2 * t)
            return a.dark + (b.dark - a.dark) * eased
        }
        return cardStops[cardStops.count - 1].dark
    }
    /// The same, for SwiftUI (`PlayStageView`), `cardFade` tall.
    static let gradient: [Gradient.Stop] = (0...40).map {
        let share = CGFloat($0) / 40
        return Gradient.Stop(color: .black.opacity(dark(share)), location: share)
    }

    /// DETAILS' shade (and the transition's): the card's bottom fade
    /// exactly, over the screen.
    static let shade: UIImage = bottomFade(over: 0...StagePictureView.pictureSize.height)

    /// Black, darker down `span` (in the screen's points) by the curve; a
    /// column of the screen's height, stretched across.
    private static func bottomFade(over span: ClosedRange<CGFloat>) -> UIImage {
        let h = Int(StagePictureView.pictureSize.height)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: h),
                                               format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
        return renderer.image { context in
            for y in 0..<h {
                let share = (CGFloat(y) + 0.5 - span.lowerBound) / (span.upperBound - span.lowerBound)
                UIColor.black.withAlphaComponent(dark(min(max(share, 0), 1))).setFill()
                context.fill(CGRect(x: 0, y: y, width: 1, height: 1))
            }
        }
    }

}

/// The billboard's and Details' picture hosts their trailer.
extension StagePictureView: TrailerHost {}
