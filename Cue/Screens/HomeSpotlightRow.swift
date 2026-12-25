import SwiftUI
import AVFoundation

// MARK: - Tuning
//
// Every number that decides how the spotlight row looks and feels lives
// here, so the feel can be tuned on the Apple TV without hunting through
// the view code.

enum Spotlight {
    /// Home's rows with their own role, by id: Continue Watching (Select
    /// resumes) and the Featured billboard.
    static let continueRowID = "spotlight.continueWatching"
    static let featuredRowID = "spotlight.featured"

    /// Height of the focus box AND the posters beside it: 12 % past THE
    /// poster (`FixedFocusMetrics.posterCard`, 387: the box at its height
    /// was too small for what it carries). (490 and 440 were too large.)
    static let rowHeight: CGFloat = 434
    /// Portrait 2:3 poster at row height (289 pt).
    static var posterWidth: CGFloat { rowHeight * 2 / 3 }
    /// Landscape 16:9 box at row height (~707 pt).
    static var boxWidth: CGFloat { rowHeight * 16 / 9 }
    /// Corner radius of the box and posters.
    static let cornerRadius: CGFloat = 22

    /// How dark the gradient behind the logo gets at the box's bottom edge.
    static let logoScrimOpacity: Double = 0.75
    /// A card's state (Continue Watching, the episode rows, Details'
    /// episodes, the Top Shelf's cards): the player's bar, thicker for the
    /// card (3 pt, scaled, was too faint), at the foot, as far from it as from
    /// the sides; the episode and the time on plates at the top, their words
    /// in line with the bar's ends (`FixedFocusProgressView`).
    static let stateBarHeight: CGFloat = 6
    static let stateInset: CGFloat = 30

    /// The billboard's / Details' trailer starts after resting on a title
    /// this long (`StageTrailer`; Settings → Home & Details → Trailers,
    /// and not under Reduce Motion).
    static let trailerDelay: TimeInterval = 2.0

    // Vertical layout (fixed positions — every row puts the box in exactly
    // the same place, which is what lets the rows glide between spots).

    /// Left margin of everything. Shared with the Detail page, so both
    /// screens line up.
    static let screenInset: CGFloat = 84
    static let labelHeight: CGFloat = 40
    /// Focus row's name / the "▴ ▾" labels.
    static let headerTitleSize: CGFloat = 34

    // Next-row preview

    /// How much of the preview row shows above the screen edge.
    static let previewVisibleHeight: CGFloat = 247

    // Featured billboard (the first "row": one big box, Netflix-style)

    static let showFeatured = true

    // Background

}

/// Settings → Appearance → "Billboard pages by itself": resting on the
/// billboard, the next title every `interval` seconds.
enum BillboardAutoPage {
    static let key = "cue.home.billboardAutoPage"
    static let interval: Double = 5
}

/// Settings → Home & Details → Hide watched titles: Home's catalog rows
/// leave out watched films and shows with every aired episode watched
/// (Continue Watching, Saved for Later and the collections keep theirs).
enum HomeHideWatched {
    static let key = "cue.home.hideWatched"
}

/// Settings → Home & Details → Hide Spoilers: episodes not yet watched
/// (Details' or started there too) show their still blurred, on Home's
/// episode rows, Details and the player's shelf.
enum DetailHideSpoilers {
    static let key = "cue.details.hideSpoilers"
}

// MARK: - Shared label
