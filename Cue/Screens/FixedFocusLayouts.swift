import UIKit

/// The billboard's strip: title i at `inset + i × pitch`.
final class FixedFocusStripLayout: UICollectionViewLayout {
    /// The row extends this far beyond the screen on both sides; positions
    /// are shifted by it (so on screen nothing moves).
    static let overscan: CGFloat = 1200
    /// The cards' width (posters; landscape: box-wide) and height.
    var cardWidth: () -> CGFloat = { FixedFocusMetrics.posterWidth }
    var cardHeight: () -> CGFloat = { FixedFocusMetrics.height }
    private var frames: [CGRect] = []
    private var contentWidth: CGFloat = 0
    private var height = FixedFocusMetrics.height

    override func prepare() {
        super.prepare()
        let count = collectionView?.numberOfItems(inSection: 0) ?? 0
        let card = cardWidth()
        height = cardHeight()
        let pitch = card + FixedFocusMetrics.gap
        frames = (0..<count).map { i in
            CGRect(x: Self.overscan + FixedFocusMetrics.inset + CGFloat(i) * pitch, y: 0,
                   width: card, height: height)
        }
        // Room after the last title so it too can reach the spot.
        contentWidth = (frames.last?.maxX ?? 0) + 1920 + 2 * Self.overscan
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: contentWidth, height: height)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        frames.indices.compactMap { i in
            frames[i].intersects(rect) ? attributes(i) : nil
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        frames.indices.contains(indexPath.item) ? attributes(indexPath.item) : nil
    }

    private func attributes(_ i: Int) -> UICollectionViewLayoutAttributes {
        let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
        a.frame = frames[i]
        return a
    }
}

/// The row list's layout: no scrolling — every row placed around the
/// focused one. The focused row at the fixed spot; the row above so its
/// posters' lower third shows at the top; the row below so the original
/// preview height shows at the bottom; the rest off screen, a row apart.
/// On Up/Down the layout is recomputed and the rows glide to their places.
final class FixedFocusRowsLayout: UICollectionViewLayout {
    var focusedRow: () -> Int = { 0 }
    /// The focused row's name, on screen.
    var rowTop: () -> CGFloat = { FixedFocusMetrics.rowTop }
    /// How much lower than usual the focused row stands (the row under the
    /// billboard): `rowTop()` includes it.
    var rowDrop: () -> CGFloat = { 0 }
    /// Centred rows: how much lower than the usual spot row `r` stands in
    /// focus (nil: at the spot).
    var centredDrop: (Int) -> CGFloat? = { _ in nil }
    /// See `FixedFocusRows.rigidRest`.
    var rigidRest: () -> CGFloat? = { nil }
    /// The billboard's own distance up at a depth, if it has one.
    var billboardUp: (Int) -> CGFloat? = { _ in nil }
    /// Every row's top with row `f` focused, as the last `prepare` laid
    /// them out (the billboard follows the row under it: `rowTop(_:focus:)`).
    private var topsFor: ((Int) -> [CGFloat])?
    func rowTop(_ r: Int, focus f: Int) -> CGFloat? {
        guard let tops = topsFor?(f), tops.indices.contains(r) else { return nil }
        return tops[r]
    }
    /// A row's cards' height (one size, but for a side-info row).
    var cardHeight: (Int) -> CGFloat = { _ in FixedFocusMetrics.height }
    /// A row's cards this much lower under its name (a line under it).
    var titleExtra: (Int) -> CGFloat = { _ in 0 }
    /// How much of the rows above and below shows.
    var peeks: () -> (above: CGFloat, below: CGFloat) = {
        (FixedFocusMetrics.aboveVisible, FixedFocusMetrics.belowVisible)
    }
    /// How much of a row's height is below its cards (a destination row's
    /// captions): the row above shows its CARDS' lower part, as any row.
    var belowCards: (Int) -> CGFloat = { _ in 0 }
    /// How far a focused row draws, from its anchor (its name; a panel's
    /// top) to the end of what shows under its cards (the fixed box's info,
    /// captions, a panel's edge): the next row's name the peek gap below it.
    var drawnHeight: (Int) -> CGFloat = { _ in
        FixedFocusMetrics.titleHeight + FixedFocusMetrics.height
    }
    /// The row below always shows at least this much of its cards (a tall
    /// focused row pushes it down only so far).
    static let minimumPeek: CGFloat = 70
    /// A custom row's content height from its anchor (nil: not one, or not
    /// measured — see `FixedFocusCustomRow.contentHeight`). Coming into it,
    /// the rows only scroll as far as needed to show it all.
    var customContent: (Int) -> CGFloat? = { _ in nil }
    /// The next row's top with this one in focus, where it isn't the usual
    /// gap below (the billboard as a row).
    var nextTop: (Int) -> CGFloat? = { _ in nil }
    /// The Featured row (the billboard), if any.
    var featuredRow: () -> Int? = { nil }
    /// Billboard in focus, scrolling to or from the rows: the rows below are
    /// AWAY — at their places with the next row in focus, a whole scroll
    /// lower (off the screen), so they move exactly as far as the picture.
    /// At rest under the billboard they wait at the bottom edge instead.
    var belowAway: () -> Bool = { false }
    /// How far everything scrolls between the billboard and the rows: the
    /// picture, all the way off the screen.
    static let billboardTravel: CGFloat = StagePictureView.pictureSize.height
    /// Under the billboard the next row waits with its (hidden) cards just
    /// on the screen at the bottom edge: enough for tvOS to focus them.
    static let restingCardsOnScreen: CGFloat = 2
    /// The next row's name on the billboard sits here (bottom left, in line
    /// with the dots) — see the controller's `titleLift`.
    static var nextNameY: CGFloat {
        let dotsMid = TitleBlock.hintY(screenHeight: 1080) + SectionHint.size * 1.3 / 2
        return (dotsMid - FixedFocusMetrics.titleLine / 2).rounded()
    }
    /// One row below the billboard its lower edge still shows this far down
    /// (never below the focused row's name, so the rows' entry stays off
    /// the screen).
    static func topPeek(focusY: CGFloat) -> CGFloat { FixedFocusMetrics.billboardTopPeek }
    /// How far everything moves between the billboard and the rows: the
    /// picture, the rows and the billboard's text alike.
    static func scrollDistance(focusY: CGFloat) -> CGFloat { billboardTravel - topPeek(focusY: focusY) }
    /// How far the billboard has gone up with focus `depth` rows below it:
    /// ONE formula for its picture (the Featured row) and its text and dots
    /// (SwiftUI, above the rows), so they move as one.
    static func billboardScroll(depth: Int) -> CGFloat {
        guard depth > 0 else { return 0 }
        return scrollDistance(focusY: FixedFocusMetrics.rowTop)
            + (depth > 1 ? FixedFocusMetrics.billboardStripDrop + CGFloat(depth - 1) * FixedFocusMetrics.rowPitch : 0)
    }
    /// A RIGID billboard's (see `FixedFocusRows.rigidRest`): the first row
    /// from its rest up to the spot, then a row at a time.
    static func billboardScroll(depth: Int, rigidRest rest: CGFloat, rowTop: CGFloat = FixedFocusMetrics.rowTop) -> CGFloat {
        guard depth > 0 else { return 0 }
        return rest - rowTop + CGFloat(depth - 1) * FixedFocusMetrics.rowPitch
    }
    /// The list extends this far beyond the screen, above and below (see
    /// the controller's `viewDidLayoutSubviews`); rows are placed in screen
    /// coordinates shifted by it.
    static let overscan: CGFloat = 1100
    private var frames: [CGRect] = []
    /// The rows' places before the last change: a row coming on screen in
    /// a move starts from there (and one leaving goes on to its new place)
    /// — the rows scroll, as one. (By default they faded in at the new
    /// place and out at the old: on a move of several rows, rows ran
    /// through each other.)
    private var previousFrames: [CGRect] = []

    override func prepare() {
        super.prepare()
        let old = frames
        defer { if frames != old { previousFrames = old } }
        let count = collectionView?.numberOfItems(inSection: 0) ?? 0
        let f = focusedRow()
        let heights = (0..<count).map { FixedFocusMetrics.titleHeight + titleExtra($0) + cardHeight($0) }
        let focusY = rowTop()
        // (The list's own height: the whole screen on Home.)
        let screen = (collectionView?.bounds.height).map { $0 - 2 * Self.overscan } ?? 1080
        screenBand = CGRect(x: 0, y: Self.overscan, width: 1920, height: screen)
        let peek = peeks()
        /// The lowest the row below the focused one may start: its name and
        /// the minimum peek of its cards still on the screen.
        let lowestBelow = screen - FixedFocusMetrics.titleHeight - Self.minimumPeek
        /// Every row's top with row `f` focused: the focused one at the spot;
        /// the next the same gap below the end of what the focused one draws
        /// (whatever its height — so the peek varies, the gap doesn't), but
        /// never lower than its minimum peek; the ones after it the same gap
        /// apart; the one before peeking down from the top, the rest a row
        /// apart above it.
        func tops(_ f: Int) -> [CGFloat] {
            var y = [CGFloat](repeating: 0, count: count)
            guard count > 0 else { return y }
            let f = min(max(f, 0), count - 1)
            let centred = centredDrop(f)
            let focusY = centred.map { focusY - rowDrop() + $0 } ?? focusY
            let gap = centred == nil ? FixedFocusMetrics.peekGap : FixedFocusMetrics.centredGap
            y[f] = focusY
            if f + 1 < count {
                let after = focusY + drawnHeight(f) + gap
                y[f + 1] = nextTop(f) ?? (centred == nil ? min(after, lowestBelow) : after)
            }
            // Further down: the same gap below each row (its height, captions
            // in) — a row coming up to be next doesn't move again.
            if f + 2 < count {
                for r in (f + 2)..<count {
                    y[r] = y[r - 1] + heights[r - 1] + gap
                }
            }
            if f > 0, centred != nil {
                // Centred: the row above the same gap over it as the one below.
                y[f - 1] = y[f] - gap - heights[f - 1] + belowCards(f - 1)
            } else if f > 0 {
                y[f - 1] = peek.above - heights[f - 1] + belowCards(f - 1)
            }
            // Further up: the same gap above each row, below the cards of the
            // one over it (out of focus, its captions don't show).
            if f > 1 {
                for r in stride(from: f - 2, through: 0, by: -1) {
                    y[r] = y[r + 1] - gap - heights[r] + belowCards(r)
                }
            }
            return y
        }
        topsFor = tops
        let focusedTops = tops(f)
        func normal(_ r: Int, _ f: Int) -> CGFloat {
            f == self.focusedRow() ? focusedTops[r] : tops(f)[r]
        }
        let featured = featuredRow()
        /// Focus in a custom row (Details' About), from a row above that
        /// isn't the billboard: the rows as with that row in focus, all moved
        /// up by one distance — just enough that its content ends
        /// `customBottomGap` above the screen's bottom (never past the usual
        /// spot; not at all if it already shows).
        let customScroll: (tops: [CGFloat], by: CGFloat)? = {
            guard count > 0, f > 0, f < count, featured != f - 1, let content = customContent(f) else { return nil }
            let before = tops(f - 1)
            let target = screen - FixedFocusMetrics.customBottomGap - content
            let top = min(before[f], max(focusY, target))
            return (before, before[f] - top)
        }()
        frames = (0..<count).map { r in
            let y: CGFloat
            if let featured, f == featured, r != featured {
                // Under the billboard, as with the next row in focus: AWAY a
                // whole scroll lower (the picture's distance: one page), or
                // at rest with the next row's hidden cards just touching the
                // bottom edge (see the controller's `rowConcealed`).
                let next = featured + 1
                if let rest = rigidRest() {
                    // Rigid: the rows as with the next one in focus, lower
                    // by exactly the scroll.
                    y = normal(r, next) + rest - focusY - (centredDrop(next) ?? 0)
                } else if belowAway() {
                    y = normal(r, next) + Self.billboardScroll(depth: 1)
                } else {
                    let cardsTop = screen - Self.restingCardsOnScreen
                    y = normal(r, next) + cardsTop - FixedFocusMetrics.titleHeight - focusY
                }
            } else if let featured, r == featured, f > featured {
                // Scrolled away above: the picture and its edge off the top
                // — one row down, its lower edge still shows (as the row
                // above does).
                // (From the usual spot, not the dropped one: the picture's
                // frame is laid out from it.)
                y = focusY - rowDrop() - (billboardUp(f - featured) ?? rigidRest().map {
                    Self.billboardScroll(depth: f - featured, rigidRest: $0, rowTop: focusY)
                } ?? Self.billboardScroll(depth: f - featured))
            } else if let scroll = customScroll {
                // Into a custom row: the rows as they were, scrolled up just
                // far enough to show it all.
                y = scroll.tops[r] - scroll.by
            } else {
                y = normal(r, f)
            }
            return CGRect(x: 0, y: y + Self.overscan, width: 1920, height: heights[r])
        }
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: 1920, height: 1080 + 2 * Self.overscan)
    }

    /// The rows on display as a move began (the controller's `beginMove`):
    /// a row coming into the list in it, off screen, is left out of the
    /// press's layout and made a moment later, the move already running
    /// (made in the press, its cards cost 2–3 frames before the move began).
    var holding: Set<Int>?
    /// The screen, in the list's coordinates.
    private var screenBand = CGRect.zero

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        frames.indices.compactMap { r in
            guard frames[r].intersects(rect) else { return nil }
            if let holding, !holding.contains(r), !frames[r].intersects(screenBand) { return nil }
            return attributes(r)
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        frames.indices.contains(indexPath.item) ? attributes(indexPath.item) : nil
    }

    override func initialLayoutAttributesForAppearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let r = itemIndexPath.item
        guard previousFrames.count == frames.count, frames.indices.contains(r) else {
            return super.initialLayoutAttributesForAppearingItem(at: itemIndexPath)
        }
        let a = attributes(r)
        a.frame = previousFrames[r]
        return a
    }

    override func finalLayoutAttributesForDisappearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let r = itemIndexPath.item
        guard previousFrames.count == frames.count, frames.indices.contains(r) else {
            return super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)
        }
        return attributes(r)
    }

    private func attributes(_ r: Int) -> UICollectionViewLayoutAttributes {
        let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: r, section: 0))
        a.frame = frames[r]
        // The billboard's picture lies under the rows scrolling over it.
        if r == featuredRow() { a.zIndex = -1 }
        return a
    }
}

/// A large row (Home's browsing rows): portrait posters, focus held at
/// the spot. The focused card is open there, in focus or not, a wide card
/// as tall as a poster (`featureCard`, its right edge near the screen's
/// middle; the row's box, `FixedFocusRowCell.syncBox`); the posters after
/// it beside it, the ones before gone out at the left. A card's frame
/// follows from where it is against the focused one, nothing else: a move
/// changes `focused`, and every card goes to its new frame on one spring.
/// The row's height never changes.
final class FixedFocusFeatureLayout: UICollectionViewLayout {
    var focused = 0
    var left: CGFloat = 0
    static var large: CGSize { FixedFocusMetrics.featureCard }
    static var poster: CGSize { FixedFocusMetrics.featurePoster }
    private var frames: [CGRect] = []
    private var width: CGFloat = 0

    /// The offset that puts card `index` at the spot.
    func offset(for index: Int) -> CGFloat { CGFloat(index) * (Self.poster.width + FixedFocusMetrics.gap) }

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else { return }
        let count = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
        let gap = FixedFocusMetrics.gap
        var x = left
        frames = (0..<count).map { index in
            // Every card a poster: the open card is the row's box above them
            // (`FixedFocusRowCell.syncBox`), its room left after the focused one.
            // The focused one centred in that room: posters go in and come
            // out on both sides alike (at its left, Right's were quicker).
            let under = index == focused
            defer { x += (under ? Self.large.width : Self.poster.width) + gap }
            let inset = under ? (Self.large.width - Self.poster.width) / 2 : 0
            return CGRect(origin: CGPoint(x: x + inset, y: 0), size: Self.poster)
        }
        // Room for the last card open at the spot.
        width = x - gap + left + Self.large.width - Self.poster.width
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: max(width, collectionView?.bounds.width ?? 0), height: Self.large.height)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        frames.indices.filter { frames[$0].intersects(rect) }.map(attributes)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        frames.indices.contains(indexPath.item) ? attributes(indexPath.item) : nil
    }

    private func attributes(_ index: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        attributes.frame = frames[index]
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { false }
}

/// A Top 10's cards: two lines of five, all on screen, in rank order
/// (1–5 above, 6–10 below), the rows' gap between cards and lines alike.
final class FixedFocusGridLayout: UICollectionViewLayout {
    /// The grid's height for `count` cards, each line `card` tall (its
    /// caption room in).
    static func height(card: CGFloat, count: Int, columns: Int = 5) -> CGFloat {
        let lines = CGFloat(max(1, (count + columns - 1) / columns))
        return lines * card + (lines - 1) * FixedFocusMetrics.gap
    }
    var columns = 5
    var left: CGFloat = 0
    var cell: CGSize = .zero
    /// A line's height: the card and its caption room.
    var lineHeight: CGFloat = 0
    private var frames: [CGRect] = []

    override func prepare() {
        super.prepare()
        let count = collectionView?.numberOfItems(inSection: 0) ?? 0
        let gap = FixedFocusMetrics.gap
        frames = (0..<count).map { i in
            let column = CGFloat(i % columns), line = CGFloat(i / columns)
            return CGRect(x: left + column * (cell.width + gap), y: line * (lineHeight + gap),
                          width: cell.width, height: lineHeight)
        }
    }
    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        frames.indices.filter { frames[$0].intersects(rect) }.compactMap {
            layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
        }
    }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard frames.indices.contains(indexPath.item) else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = frames[indexPath.item]
        return attributes
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { false }
}
