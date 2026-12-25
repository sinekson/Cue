import SwiftUI

/// The stage: Details' picture down to the screen's foot, and what plays.
/// Every way into the player goes through it, from the press until the film's
/// first frame has come up over it. The root shows it while `scene` is set.
@MainActor
final class PlayStage: ObservableObject {
    static let shared = PlayStage()

    /// Coming up, slower than a page's fade: the room going dark before a film.
    nonisolated static let fadeInDuration: Double = 0.7
    /// Opening on the list (Choose Source): as into Details.
    nonisolated static let listFadeIn: Double = 0.3
    /// Out of Details' card: its parts fade, then the picture opens down to
    /// the screen's foot, pushing the page under it out; closing on Back.
    nonisolated static let partsOut = 0.25
    nonisolated static let openDelay = 0.1
    nonisolated static let openTime = 0.5
    nonisolated static let closeTime = 0.4
    /// The status and the add-ons' names, in the opening's last third.
    nonisolated static let statusAt = openDelay + openTime * 0.66
    /// The shelf up this long after them at the soonest: the opening over,
    /// then a moment's rest.
    nonisolated static let shelfRest = 0.5

    struct Scene: Equatable {
        let meta: MetaItem
        var title: String { meta.name }
        /// The card's picture: TMDB's backdrop, as Details'; an episode's
        /// still only for one picked in the player with no link found.
        var art: String?
        /// Grown out of a card on Home as into Details
        /// (`DetailTransition.openStage`): there at once under the cover,
        /// Back one fade off.
        var grown = false
        let logo: String?
        /// A show's episode: its name, and "Season 2, Episode 5".
        let episodeName: String?
        let episodeNumber: String?
        /// What it says while it works: one line of each set per press.
        let searchingLine: String
        let startingLine: String
    }

    /// Past the plain search and start.
    enum Note: Equatable {
        /// A link failed before its first frame: the next is tried.
        case swapping
        /// Every link tried failed (this many): the list is up to pick another.
        case allFailed(tried: Int)
        /// Only Cached Links: every link found says it isn't cached.
        case noneCached
    }

    static let searchingLines = ["Finding a print", "Finding a good copy", "Checking under the couch"]
    static let startingLines = ["Lights down", "Shh, it's starting", "Curtain up"]
    static let swappingLine = "Swapping reels"
    static func allFailedLine(tried: Int) -> String {
        switch tried {
        case 1: "That one wouldn't play. Pick another."
        case 2: "The first two wouldn't play. Pick another."
        // A list searched again on the way: not just the first ones.
        default: "These wouldn't play. Pick another."
        }
    }
    static let noneCachedLine = "None of these are cached. Pick one to play anyway."
    static let nothingFoundLine = "No prints anywhere. Try Refresh in a bit."
    static let noAddonsLine = "No add-ons with sources. Add one in Settings."

    @Published private(set) var scene: Scene?
    @Published var note: Note?
    /// Grown out of a card: the transition's cover is going (the stage
    /// scrolls with it, `DetailTransition.openStage`).
    @Published var coverGoing = false

    func show(_ meta: MetaItem, _ video: MetaVideo?, art: String? = nil,
              logo: String? = nil, grown: Bool = false, opens: Bool = false) {
        if scene == nil {
            coverGoing = false
            still = opens ? Still() : nil
        }
        let same = scene?.title == meta.name
        var name = same ? scene?.episodeName : nil, number = same ? scene?.episodeNumber : nil
        if let video, let season = video.season, let episode = video.episode {
            name = video.title.flatMap { $0.isEmpty ? nil : $0 }
            number = "\(season == 0 ? "Specials" : "Season \(season)"), Episode \(episode)"
        }
        // The caller's picture (`EpisodePicture`), else the one up for this title.
        let known = art ?? (same ? scene?.art : nil)
        if !same { note = nil }
        scene = Scene(meta: meta, art: known,
                      grown: grown || (same && scene?.grown == true),
                      // Kept for the same title: a show's full record can
                      // name another logo file (it swapped in mid-move).
                      logo: (same ? scene?.logo : nil) ?? logo ?? meta.logo ?? BillboardPicks.metaHubLogo(meta.id),
                      episodeName: name, episodeNumber: number,
                      searchingLine: same ? scene?.searchingLine ?? Self.pick(Self.searchingLines, not: nil)
                          : Self.pick(Self.searchingLines, not: scene?.searchingLine ?? lastSearching),
                      startingLine: same ? scene?.startingLine ?? Self.pick(Self.startingLines, not: nil)
                          : Self.pick(Self.startingLines, not: scene?.startingLine ?? lastStarting))
        lastSearching = scene?.searchingLine
        lastStarting = scene?.startingLine
        artTask?.cancel()
        guard known == nil else { return }
        // Not handed one (a card's hold menu): TMDB's backdrop, as Details
        // shows it; the card's own background only where TMDB has none or
        // takes too long. Never the poster (a smear, stretched to 16:9).
        let fallback = meta.background
        artTask = Task { [weak self] in
            let found = await Self.backdrop(meta) ?? fallback
            guard !Task.isCancelled, let self, self.scene?.title == meta.name else { return }
            if self.scene?.art == nil { self.scene?.art = found }
        }
    }

    /// Details as it stood at the press, its card in place: what's on the
    /// card, and the page under it.
    struct Still {
        let card: UIView
        let page: UIView
        @MainActor init?() {
            let foot = StagePictureView.detailsFrame.maxY
            let size = StagePictureView.pictureSize
            guard let window = DetailTransition.window,
                  let card = window.resizableSnapshotView(from: CGRect(x: 0, y: 0, width: size.width, height: foot),
                                                          afterScreenUpdates: false, withCapInsets: .zero),
                  let page = window.resizableSnapshotView(from: CGRect(x: 0, y: foot, width: size.width,
                                                                       height: size.height - foot),
                                                          afterScreenUpdates: false, withCapInsets: .zero)
            else { return nil }
            self.card = card
            self.page = page
        }
    }
    private(set) var still: Still?

    private var artTask: Task<Void, Never>?
    /// The last press's lines: the next press says something else.
    private var lastSearching: String?
    private var lastStarting: String?

    private static func pick(_ lines: [String], not last: String?) -> String {
        lines.filter { $0 != last }.randomElement() ?? lines[0]
    }

    /// TMDB's backdrop, at most `artWait` (from its cache at once).
    private static func backdrop(_ meta: MetaItem) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { await TMDBService.backdrop(id: meta.id, type: meta.type) }
            group.addTask { try? await Task.sleep(for: .seconds(artWait)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static let artWait = 1.5

    /// The way in reversed (`PlayStageView`), then what's given. Nil: at once.
    var move: ((@escaping () -> Void) -> Void)?

    /// Back: off as it came, then gone.
    func leave(_ then: (() -> Void)? = nil) {
        let then = then ?? { self.clear() }
        if scene != nil, let move { move(then) } else { then() }
    }

    func clear() {
        scene = nil
        still = nil
        coverGoing = false
        note = nil
    }
}

/// The source row (`SourcePanel`), on the stage, not tied to a screen:
/// Details opens it (hold Play; Play finding nothing), Continue Watching too
/// ("Choose Source"). The root shows it while `request` is set and plays
/// what's picked; `picked` while that loads, the list hidden, for Back to
/// come back to.
@MainActor
final class SourcePicker: ObservableObject {
    static let shared = SourcePicker()

    struct Request: Identifiable {
        let id = UUID()
        let meta: MetaItem
        let video: MetaVideo?
        /// Play the pick from the start (else from the saved position).
        var fromStart = false
        /// Opened by hand: the add-ons are asked, whatever's kept from the
        /// last minutes. Not after links that didn't play: those are listed.
        var fresh = false
    }

    @Published private(set) var request: Request?
    @Published var picked = false
    /// The list has nothing to show yet: the stage waits as for Play.
    @Published var searching = false
    /// The search is done and found nothing.
    @Published var empty = false
    /// No add-on gives links at all.
    @Published var noAddons = false
    /// Links tried for this title that didn't play (`rejectionKey`), marked
    /// on the list until it closes or Refresh brings new links.
    @Published var failed: Set<String> = []
    /// The stage's holding view has had focus: it goes, and focus falls into
    /// the list (`PlayStageView`).
    @Published var listShown = false
    /// Links are in: the shelf comes up from its names (`PlayStageView`).
    @Published var found = false

    func open(_ meta: MetaItem, _ video: MetaVideo?, fromStart: Bool = false, fresh: Bool = false, art: String? = nil,
              logo: String? = nil, grown: Bool = false, opens: Bool = false) {
        if request?.meta.id != meta.id || request?.video?.id != video?.id { failed = [] }
        PlayStage.shared.show(meta, video, art: art, logo: logo, grown: grown, opens: opens)
        picked = false
        searching = false
        empty = false
        noAddons = false
        listShown = false
        found = false
        request = Request(meta: meta, video: video, fromStart: fromStart, fresh: fresh)
    }

    /// Back from the list.
    func back() { PlayStage.shared.leave { self.close() } }

    func close() {
        request = nil
        picked = false
        searching = false
        empty = false
        noAddons = false
        failed = []
        listShown = false
        found = false
        PlayStage.shared.clear()
    }
}
