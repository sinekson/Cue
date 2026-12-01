import UIKit

/// Geometry shared by the controller and its cells (points, 1920 × 1080).
enum FixedFocusMetrics {
    /// THE GAP between cards at rest, every row (fixed or moving focus,
    /// the box beside its posters, grids): Apple TV's. A lifted card grows
    /// into it. (24 in the fixed rows beside 32 in the others read uneven.)
    static let gap: CGFloat = 40
    /// The original margin: the box lines up with the row names; a strip
    /// of the previous poster peeks in left of it.
    static let inset: CGFloat = Spotlight.screenInset
    /// Text next to the rounded box is indented a little (optical
    /// alignment: the corner makes the edge look further in than it is).
    static let textIndent: CGFloat = 5
    static var titleInset: CGFloat { inset + textIndent }
    /// The box 16:9 and the posters 2:3, both the portrait poster's height
    /// (`Spotlight.rowHeight`) — about 3½ posters right of the box.
    static let height: CGFloat = Spotlight.rowHeight
    static let posterWidth: CGFloat = Spotlight.posterWidth
    static let boxWidth: CGFloat = Spotlight.boxWidth
    /// A landscape card's width at a given height (the box's 16:9).
    static func landscapeWidth(height card: CGFloat) -> CGFloat { card * boxWidth / height }
    /// The row name (the original Home's size): its line, then a small gap
    /// to the row — it belongs to the row.
    static let titleLine: CGFloat = 48
    static let titleHeight: CGFloat = titleLine + 14
    /// The name sits this much low in its line, near its cards (centred it
    /// looked to float above the row).
    static let titleDrop: CGFloat = 6
    /// The row below shows as much as on the original Home at the bottom
    /// edge (a little under half); the row above shows what's left of it.
    /// Rows further up / down than the neighbours: a whole row apart.
    static var rowPitch: CGFloat { titleHeight + height + 70 }
    /// The row above: this much of its cards shows at the top (trial: fixed,
    /// 44 pt above the focused row's name).
    static let aboveVisible: CGFloat = 78
    /// Between the focused row's cards and the row below's name.
    static let peekGap: CGFloat = 56
    /// Home's centred rows (`FixedFocusRows.centred`): a little more room
    /// between the focused row and its peeks.
    static let centredGap: CGFloat = 64
    /// The row below: this much of its posters shows at the bottom (as on
    /// the original Home — a little under half).
    static var belowVisible: CGFloat { Spotlight.previewVisibleHeight }
    /// Upcoming's past days: gently dimmed. (Rows' peeks were too, until
    /// 2026-11-28: full brightness now, trying.)
    static let peekAlpha: CGFloat = 0.8
    /// Rows waiting under a rigid billboard (Details) that don't peek.
    static let dimmedAlpha: CGFloat = 0.45
    /// The focused row's name (trial: fixed, just under the top bar).
    static let rowTop: CGFloat = 122
    /// DESTINATION rows (Saved for Later, collections) — you go there for
    /// something you already know, not to be shown one title at a time:
    /// the system's own scrolling and lift, and a caption under every card.
    /// THE PORTRAIT POSTER, everywhere — Home's fixed rows (their height,
    /// `Spotlight.rowHeight`), moving focus (Search, Saved for Later, Top
    /// 10, Details' rows) and the grids: six across the content's width,
    /// the rows' gaps between them, the next one peeking (Apple TV's size).
    static let posterCard = posters(across: 6)
    /// THE SHOWCASE CARD (New & Notable): 4:5, three across (Apple TV's).
    static let showcaseCard: CGSize = {
        let width = cardWidth(across: 3)
        return CGSize(width: width, height: (width * 5 / 4).rounded())
    }()
    /// TODAY'S PICK: one showcase card the content's width, as tall as
    /// the tall cards (600 pt looked short beside them).
    static let spotlightCard = CGSize(width: bannerWidth, height: showcaseCard.height)
    /// A TOP 10'S CARD: a small showcase card, five across (two lines of
    /// five fill the screen), square (8:9 left the row below only its
    /// name to peek): the
    /// picture, its place and logo on it, a slim genre line.
    static let rankedCard: CGSize = {
        let width = cardWidth(across: 5)
        return CGSize(width: width, height: width)
    }()
    /// Smaller portraits for long rows of people (Details' Cast & Crew):
    /// seven across.
    static let portraitCard = posters(across: 7)
    /// 2:3 cards, `count` across the content's width with the rows' gaps.
    private static func posters(across count: Int) -> CGSize {
        let width = cardWidth(across: count)
        return CGSize(width: width, height: (width * 1.5).rounded())
    }
    /// A moving-focus card's width, `count` across the content's width
    /// with the rows' gaps.
    private static func cardWidth(across count: Int) -> CGFloat {
        let n = CGFloat(count)
        var width = (bannerWidth / n).rounded(.down)
        while width > 100, n * width + (n - 1) * gap > bannerWidth {
            width -= 1
        }
        return width
    }
    /// A short custom row in focus ends this far above the screen's bottom
    /// (see `FixedFocusCustomRow.contentHeight`).
    static let customBottomGap: CGFloat = 60
    /// A logo row's cards (Details' network & studios): 16:9, five across —
    /// room for wide logos (a poster's width, 140 tall, was a thin strip).
    static let logoCard: CGSize = {
        let width = cardWidth(across: 5)
        return CGSize(width: width, height: (width * 9 / 16).rounded())
    }()
    /// THE LANDSCAPE CARD (Continue Watching, Details' episodes,
    /// collections' tiles, landscape rows): 16:9, three across the
    /// content's width (Apple TV's size; 300 tall, 3.2 across, looked small).
    static let landscapeHeight: CGFloat = (cardWidth(across: 3) * 9 / 16).rounded()
    /// THE FOCUS GROWTH, every card everywhere: on its longer side, by the
    /// square root of that side — a bigger card grows more points but a
    /// smaller share — the tall cards `focusGrowth`, at most `focusGrowthCap`
    /// (the wide ones). (6 % of each card grew the tall ones 42, the squares
    /// 19; 33 pt on every card made the squares jump, 10 %.)
    static let focusGrowth: CGFloat = 40
    static let focusGrowthCap: CGFloat = 44
    /// That growth as a card's scale share.
    static func focusLift(_ size: CGSize) -> CGFloat {
        let side = max(size.width, size.height, 1)
        let points = min(focusGrowth * (side / max(showcaseCard.width, showcaseCard.height)).squareRoot(), focusGrowthCap)
        return points / side
    }
    /// Pressed, half of it back; held (its hold menu open), 65 % more
    /// (half was before, with the focus growth's 33 pt).
    static func pressDrop(_ size: CGSize) -> CGFloat { focusLift(size) / 2 }
    static func heldGrowth(_ size: CGSize) -> CGFloat { focusLift(size) * 0.65 }
    /// The text under cards (captions, the box's description): the base
    /// size (22 looked too small); the second line this far below the first.
    static let captionSize: CGFloat = 24
    static let captionLineOffset: CGFloat = 35
    /// Details' buttons while their hold menu is open: a little larger
    /// than focused.
    static let heldGrowth: CGFloat = 0.03
    /// How long the card takes to grow to that, the dim's hole with it.
    static let heldDuration: Double = 0.28
    /// Their focus: tvOS's lift (tilt, sheen) — off: Cue's own outline, as
    /// on the other rows.
    static let destinationSystemLift = false
    /// The least of the cards before / after that shows once a row moves.
    static let destinationSliver: CGFloat = 24
    /// A banner row's card: the content's width, this tall (at most).
    static let bannerHeight: CGFloat = 380
    static var bannerWidth: CGFloat { 1920 - 2 * inset }
    /// Under each card: its name and a second line, with room for the lift.
    static let captionRoom: CGFloat = 90
    /// A large row's posters and its open card (`FixedFocusFeatureLayout`):
    /// one height, the open card's right edge near the screen's middle.
    static let featurePoster = CGSize(width: 330, height: 495)
    static let featureCard = CGSize(width: 880, height: 495)
    /// Panels of cards' corners (the player's shelf).
    static let panelRadius: CGFloat = 32
    /// Under the box: the title's name, then its facts (meta) line.
    static let infoGap: CGFloat = 18
    static let factsOffset: CGFloat = 36
    static let factsHeight: CGFloat = 30
    static func descriptionText(_ item: MetaItem) -> String? {
        item.description?.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// ONE size for the text around the box and on the billboard: the
    /// title's name, its facts line and the summary (they differ only in
    /// brightness). Just above the smallest size that reads well on a TV.
    static let textSize: CGFloat = 24
    /// One row below the billboard, none of it shows: Down scrolls one whole
    /// screen.
    static let billboardTopPeek: CGFloat = 0
    /// …and that row stands this much lower than usual, under the strip.
    static var billboardStripDrop: CGFloat { max(0, billboardTopPeek + 10 - rowTop) }
    /// The box, on screen.
    static var boxFrame: CGRect {
        CGRect(x: inset, y: rowTop + titleHeight, width: boxWidth, height: height)
    }
}
