import UIKit

/// What each row is, and so its cards' size and caption room (CLAUDE.md,
/// Cards and Home's rows): the billboard, Continue Watching, landscape,
/// destination, ranked and other grids, showcase, Today's Pick, banners,
/// portraits, logos, large rows, plain posters, a SwiftUI row's height.
///
/// Only rules about a row on its own: the page's ids in, an answer per row
/// out. Where a row stands on screen is the controller's
/// (`FixedFocusRowsController`).
struct FixedFocusRowShapes: Equatable {
    /// The billboard (see `FixedFocusRowsController.featuredRowID`).
    var featuredRowID = ""
    /// Continue Watching: landscape cards, Select resumes.
    var continueRowID = ""
    /// Landscape cards: Continue Watching's look, for other rows too.
    var landscapeRowIDs: Set<String> = []
    /// Destination rows: native scrolling, the system's lift, captions.
    var destinationRowIDs: Set<String> = []
    /// Ranked rows (Top 10): each card's place beside it.
    var rankedRowIDs: Set<String> = []
    /// Grids of their own cards (see `FixedFocusRows.gridRowIDs`).
    var gridRowIDs: Set<String> = []
    /// Showcase rows (New & Notable): tall cards with everything on them.
    var showcaseRowIDs: Set<String> = []
    /// Today's Pick: its one card the content's width.
    var spotlightRowIDs: Set<String> = []
    /// EXPERIMENT: the billboard as a row like any other: a showcase card a
    /// title, Home's billboard card's size and look.
    var billboardRowIDs: Set<String> = []
    /// One wide banner (Search's Top Result), and its height.
    var bannerRowIDs: Set<String> = []
    var bannerHeight = FixedFocusMetrics.bannerHeight
    /// Smaller portraits (`FixedFocusMetrics.portraitCard`).
    var portraitRowIDs: Set<String> = []
    /// Logos (Details' network & studios).
    var logoRowIDs: Set<String> = []
    /// SwiftUI rows (`FixedFocusCustomRow`): their height where the cards would be.
    var customHeights: [String: CGFloat] = [:]
    /// Poster rows as large rows (`FixedFocusFeatureLayout`; Home).
    var featureRows = false
    /// Names under moving-focus cards (`FixedFocusRows.captions`).
    var captions = true

    /// A grid's lines in view: two; more move a line at a time.
    static let gridLinesShown = 2

    func isFeatured(_ row: HomeRow?) -> Bool { row?.id == featuredRowID }
    func isContinue(_ row: HomeRow?) -> Bool { row?.id == continueRowID }
    func isLandscape(_ row: HomeRow?) -> Bool { isContinue(row) || has(row, landscapeRowIDs) }
    func isRanked(_ row: HomeRow?) -> Bool { has(row, rankedRowIDs) }
    /// Laid out as a grid, all in view: Top 10's, or one of `gridRowIDs`.
    func isGrid(_ row: HomeRow?) -> Bool { isRanked(row) || has(row, gridRowIDs) }
    func isShowcase(_ row: HomeRow?) -> Bool { has(row, showcaseRowIDs) }
    func isSpotlight(_ row: HomeRow?) -> Bool { has(row, spotlightRowIDs) }
    func isBillboard(_ row: HomeRow?) -> Bool { has(row, billboardRowIDs) }
    func isBanner(_ row: HomeRow?) -> Bool { has(row, bannerRowIDs) }
    func isPortrait(_ row: HomeRow?) -> Bool { has(row, portraitRowIDs) }
    func isLogo(_ row: HomeRow?) -> Bool { has(row, logoRowIDs) }
    func isDestination(_ row: HomeRow?) -> Bool { isBanner(row) || has(row, destinationRowIDs) }
    func customHeight(_ row: HomeRow?) -> CGFloat? { row.flatMap { customHeights[$0.id] } }

    /// Plain posters with moving focus and a line under them: Saved for
    /// Later, the rewatch rows (`CueRows.CardShape.plain`).
    func isPlain(_ row: HomeRow?) -> Bool {
        guard let row else { return false }
        return row.id == HomeView.libraryRowID || row.shape == .plain
    }

    /// A large row: what's left of the destination rows on Home.
    func isFeature(_ row: HomeRow?) -> Bool {
        featureRows && isDestination(row) && !isFeatured(row) && !isBanner(row)
            && !isShowcase(row) && !isGrid(row) && !isContinue(row)
            && customHeight(row) == nil && !isLandscape(row) && !isLogo(row) && !isPortrait(row)
            // Saved for Later and the rewatch rows: plain posters, moving focus.
            && !isPlain(row)
    }

    /// A grid's cards across: portraits seven (as their rows), else five.
    func gridColumns(_ row: HomeRow?) -> Int { isPortrait(row) ? 7 : 5 }

    /// A grid's lines.
    func gridLines(_ row: HomeRow?) -> Int {
        guard let row else { return 0 }
        let columns = gridColumns(row)
        return (row.items.count + columns - 1) / columns
    }

    /// A grid's line, its card and caption room.
    func gridLine(_ row: HomeRow?) -> CGFloat {
        destinationCard(row).height + (isRanked(row) || !hasCaptions(row) ? 0 : captionRoom(row))
    }

    /// A destination row's card (picture only: the caption is below it).
    func destinationCard(_ row: HomeRow?) -> CGSize {
        let landscape = CGSize(width: FixedFocusMetrics.landscapeWidth(height: FixedFocusMetrics.landscapeHeight),
                               height: FixedFocusMetrics.landscapeHeight)
        if isBanner(row) { return CGSize(width: FixedFocusMetrics.bannerWidth, height: bannerHeight) }
        if isBillboard(row) { return StagePictureView.homeCard.size }
        if isSpotlight(row) { return FixedFocusMetrics.spotlightCard }
        if isShowcase(row) { return FixedFocusMetrics.showcaseCard }
        if isFeature(row) { return FixedFocusMetrics.featureCard }
        // (A grid of logos: Top 10's squares.)
        if isLogo(row) { return isGrid(row) ? FixedFocusMetrics.rankedCard : FixedFocusMetrics.logoCard }
        if isContinue(row) { return landscape }
        if isRanked(row) { return FixedFocusMetrics.rankedCard }
        if isLandscape(row) { return landscape }
        return isPortrait(row) ? FixedFocusMetrics.portraitCard : FixedFocusMetrics.posterCard
    }

    /// Captions under the cards: everywhere but Home, where only the
    /// landscape rows (Continue Watching, New Episodes: the show over the
    /// episode's title), Saved for Later (when it was added) and the
    /// rewatch rows (when you finished it) have them.
    func hasCaptions(_ row: HomeRow?) -> Bool {
        !captionsOnCards(row) && (captions || isLandscape(row) || isPlain(row))
    }

    /// The room under a row's cards for their caption: two lines, one
    /// where no card has a second (the studios: two left a gap under the
    /// grid far larger than its one line). Landscape rows' second line
    /// is the episode's (`progress`, card states), not `subtitles`.
    func captionRoom(_ row: HomeRow?) -> CGFloat {
        let one = row?.subtitles.isEmpty == true && !isLandscape(row) && !isContinue(row)
        return FixedFocusMetrics.captionRoom - (one ? FixedFocusMetrics.captionLineOffset : 0)
    }

    /// A grid of portraits: names on the cards, not under them.
    func captionsOnCards(_ row: HomeRow?) -> Bool {
        isGrid(row) && !isRanked(row) && isPortrait(row)
    }

    /// The room under a row's cards for their captions (in `cardHeight`).
    func captionBelow(_ row: HomeRow?) -> CGFloat {
        isDestination(row) && !isBanner(row) && !isShowcase(row) && !isRanked(row)
            && !isFeature(row) && customHeight(row) == nil && hasCaptions(row) ? captionRoom(row) : 0
    }

    /// The row's cards' height (a grid: all its lines').
    func cardHeight(_ row: HomeRow?) -> CGFloat {
        if let custom = customHeight(row) { return custom }
        let count = row?.items.count ?? 0
        if isBanner(row) { return bannerHeight }
        if isBillboard(row) { return StagePictureView.homeCard.height }
        if isSpotlight(row) { return FixedFocusMetrics.spotlightCard.height }
        if isShowcase(row) { return FixedFocusMetrics.showcaseCard.height }
        if isFeature(row) { return FixedFocusMetrics.featureCard.height }
        if isRanked(row) { return FixedFocusGridLayout.height(card: FixedFocusMetrics.rankedCard.height, count: count) }
        if isGrid(row) {
            return FixedFocusGridLayout.height(card: gridLine(row), count: count, columns: gridColumns(row))
        }
        if isDestination(row) { return destinationCard(row).height + (hasCaptions(row) ? captionRoom(row) : 0) }
        return FixedFocusMetrics.height
    }

    private func has(_ row: HomeRow?, _ ids: Set<String>) -> Bool {
        row.map { ids.contains($0.id) } ?? false
    }
}
