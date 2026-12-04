import SwiftUI

enum Route: Hashable {
    case detail(MetaItem)
    /// From Details: `backdrop`, that title's picture (behind the page,
    /// blurred).
    /// A person's, studio's or network's titles: Discover round them.
    case browse(DiscoverModel.Subject, backdrop: String? = nil)
    /// A genre's titles (films or shows).
    case genre(id: Int, name: String, isMovie: Bool, backdrop: String? = nil)
    /// A tag's (TMDB keyword's) titles.
    case keyword(id: Int, name: String, isMovie: Bool, backdrop: String? = nil)
    /// Discover filled in from a title (a card's hold menu): its sentence's
    /// words by slot, `name` the title's.
    case discover(name: String, picks: [String: String], backdrop: String? = nil)
    /// Tonight's full-canvas card deck.
    case tonightDeck

    /// What a pushed page draws behind itself, shown at the press
    /// (`PageFade.push`).
    var pageBackground: AnyView? {
        switch self {
        case .browse(_, let backdrop),
             .genre(_, _, _, let backdrop), .keyword(_, _, _, let backdrop), .discover(_, _, let backdrop):
            AnyView(TitleBandsBackground(url: backdrop))
        default: nil
        }
    }
}

extension Route {
    /// A page of the trail above where you started (`RootView.trail`):
    /// Details, a browse page — not a source list.
    var isTrailPage: Bool {
        switch self {
        case .detail, .browse, .genre, .keyword, .discover: return true
        default: return false
        }
    }

    /// Its key for `PageFade`'s stills (Details: its title's id).
    var fadeKey: AnyHashable {
        if case .detail(let item) = self { return item.id }
        return self
    }
}

/// Human names for the probe's `[app]` block and its nav events. Kept beside
/// the enum so a new case is obvious here too — an unnamed route reads as
/// "route" in the tail and tells the reader nothing.
extension Route {
    var probeName: String {
        switch self {
        case .detail: return "Detail"
        case .browse(let subject, _): return subject.kind == .person ? "Cast" : "Studio"
        case .genre: return "Genre"
        case .keyword: return "Tag"
        case .discover: return "Discover"
        case .tonightDeck: return "TonightDeck"
        }
    }

    var probeDetail: String {
        switch self {
        case .detail(let item): return "\(item.name) [\(item.type) \(item.id)]"
        case .browse(let subject, _): return subject.name
        case .genre(_, let name, _, _): return name
        case .keyword(_, let name, _, _): return name
        case .discover(let name, _, _): return name
        default: return ""
        }
    }
}

/// Details as a layer over a home-like tab (`detailLayers`). Its root is
/// the first page of the trail above the tab — Details, or a page opened
/// from it once the trail moved on (`detailLayerPath`).
struct DetailLayer {
    var root: Route
    var path: [Route] = []
    let id = UUID()
    /// Back: the page under it shown again at once, the layer itself gone
    /// only once the fade is over (taken down with the close, the update
    /// held the main thread ~0.3 s before the fade could start).
    var leaving = false
}
