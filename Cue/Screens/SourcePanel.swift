import SwiftUI
import UIKit

/// The stage: Details' picture, opening down to the screen's foot and pushing
/// the page under it out, then standing still to the film. At Details' text's place the logo and
/// what plays (a show's episode, a film's facts and tagline), where Details'
/// buttons were a line on what's happening. With the source list the player's
/// shelf under them: the add-ons' names peeking while they're asked, then it
/// comes up, the text riding up with it.
/// The film's first frame comes in over it all (`CuePlayer.reveal`).
/// Back while finding or loading stops it.
struct PlayStageView<Sources: View>: View {
    @ObservedObject private var picker = SourcePicker.shared
    @ObservedObject private var launcher = PlayLauncher.shared
    let scene: PlayStage.Scene
    let onBack: () -> Void
    @ViewBuilder let sources: (SourcePicker.Request, PlayerSheet.Place) -> Sources

    /// Holds focus while there's no list, so Back reaches the stage.
    @FocusState private var holding: Bool
    /// Kept here: the stage's own is gone while this still fades off.
    @State private var still = PlayStage.shared.still
    /// The picture is down to the screen's foot; else it ends where Details'
    /// does, the page under it (`PlayStage.still`).
    @State private var opened = PlayStage.shared.still == nil
    /// What was on Details' card is gone.
    @State private var partsGone = PlayStage.shared.still == nil
    /// Back, closing: the card's part of the stage fades off Details' own.
    @State private var cardGone = false
    /// Far enough in for the status and the add-ons' names.
    @State private var settled = false
    /// The shelf may come up (`PlayStage.shelfRest`).
    @State private var rested = false
    /// Its own fade in (the root's insertion transition never ran: it cut
    /// in, a flicker).
    @State private var shownIn = false
    /// On the way out (`leave`).
    @State private var leaving = false
    /// Back's fade off as a whole.
    @State private var gone = false

    @ObservedObject private var stage = PlayStage.shared

    private var listUp: Bool { picker.request != nil && !picker.picked }
    /// Where the source shelf is: its names while the add-ons are asked, up
    /// once there are links.
    private var place: PlayerSheet.Place {
        guard settled, !leaving, listUp else { return .away }
        return picker.found && rested ? .open : .peek
    }
    /// There's something on it to focus: links, or Refresh with none.
    private var listReady: Bool {
        place == .open || (place == .peek && (picker.empty || picker.noAddons))
    }
    private var searchingNow: Bool { launcher.searching != nil || picker.searching }
    /// At work: a line from the press's set, the light passing through it.
    private var waiting: Bool { !listUp || picker.searching }
    /// The line: at work, or with the list up, why there's nothing to play.
    private var status: String? {
        guard settled, !leaving else { return nil }
        if waiting {
            if searchingNow { return scene.searchingLine }
            return stage.note == .swapping ? PlayStage.swappingLine : scene.startingLine
        }
        if case .allFailed(let tried) = stage.note { return PlayStage.allFailedLine(tried: tried) }
        if stage.note == .noneCached { return PlayStage.noneCachedLine }
        if picker.noAddons { return PlayStage.noAddonsLine }
        if picker.empty { return PlayStage.nothingFoundLine }
        return nil
    }

    /// All of it on the picture: dark always.
    var body: some View {
        ZStack(alignment: .topLeading) {
            picture
                .offset(y: -Self.foot)
                .frame(width: Self.size.width, height: Self.size.height - Self.foot, alignment: .top)
                .clipped()
                .offset(y: Self.foot)
            if let still {
                StillView(view: still.page)
                    .frame(width: Self.size.width, height: Self.size.height - Self.foot)
                    .offset(y: opened ? Self.size.height : Self.foot)
            }
            ZStack(alignment: .topLeading) {
                picture
                    .frame(width: Self.size.width, height: Self.foot, alignment: .top)
                    .clipped()
                ShelfRide(up: place == .open) {
                    text.environment(\.colorScheme, .dark)
                        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
                }
            }
            .compositingGroup()
            .opacity(cardGone ? 0 : 1)
            if let still {
                StillView(view: still.card)
                    .frame(width: Self.size.width, height: Self.foot)
                    .opacity(partsGone ? 0 : 1)
            }
            // With the list too, until it has taken focus from Details' Play
            // behind the stage: then it goes, and focus falls into the list
            // (SwiftUI's host refuses UIKit's own requests).
            if !listReady || !picker.listShown {
                Color.clear
                    .focusable()
                    .focused($holding)
                    .onExitCommand(perform: back)
            }
            if let request = picker.request {
                sources(request, place)
                    .disabled(!listReady)
            }
        }
        .frame(width: 1920, height: 1080, alignment: .topLeading)
        .ignoresSafeArea()
        // As one picture: without the group each layer took the opacity
        // (the black and the picture through each other: a
        // grey wash mid-fade).
        .compositingGroup()
        .opacity((scene.grown || still != nil || shownIn) && !gone ? 1 : 0)
        .onExitCommand(perform: back)
        // Focus here at once: left where it was (Details' Play, in its own
        // host, isn't disabled with the page), a Back reached no handler.
        .onAppear {
            stage.move = leave
            // Back on Home: focus to the row it left (else the first card
            // on screen took it, Continue Watching).
            // (From Details' buttons, focus goes back to them.)
            if still == nil { FixedFocusRowsController.keepReturnRows() }
            DispatchQueue.main.async { holding = true }
            if still != nil {
                withAnimation(.easeInOut(duration: PlayStage.partsOut)) { partsGone = true }
                withAnimation(.easeInOut(duration: PlayStage.openTime).delay(PlayStage.openDelay)) { opened = true }
                settle(after: PlayStage.statusAt)
            } else if scene.grown {
                // Grown out of a card (`DetailTransition.openStage`): there at
                // once under the cover, the rest as the cover goes.
                if stage.coverGoing { settle(after: 0) }
            } else {
                // From Details' rows: a fade.
                let fade = picker.request != nil ? PlayStage.listFadeIn : PlayStage.fadeInDuration
                withAnimation(.easeInOut(duration: fade)) { shownIn = true }
                settle(after: fade * 0.66)
            }
        }
        .onChange(of: stage.coverGoing) { _, going in if going, scene.grown { settle(after: 0) } }
        .onDisappear { stage.move = nil }
        // Ready while it already holds focus: it goes now, or it kept focus
        // and the list never got it.
        .onChange(of: listReady) { _, ready in
            if !ready { holding = true } else if holding { picker.listShown = true }
        }
        .onChange(of: holding) { _, on in if on, listReady { picker.listShown = true } }
    }

    /// Back: with the list up it closes (as the list's own Back), else the
    /// stage stops what it's doing.
    private func back() {
        if listUp { picker.back() } else { onBack() }
    }

    private func settle(after wait: Double) {
        Task {
            try? await Task.sleep(for: .seconds(wait))
            settled = true
            try? await Task.sleep(for: .seconds(PlayStage.shelfRest))
            rested = true
        }
    }

    /// Back, the way in reversed: the shelf down with the text, then the
    /// picture closing, the page under it back up, Details' own parts showing
    /// through; no such page (Home, Details' rows): the stage fades. Presses
    /// meanwhile are dropped. Then focus back on the page's row it left
    /// (Home; Details takes its own back).
    private func leave(_ then: @escaping () -> Void) {
        guard !leaving else { return }
        let wait = place == .open ? 0.25 : 0
        leaving = true
        let done = {
            then()
            if still == nil { DispatchQueue.main.async { FixedFocusRowsController.returnFocus() } }
        }
        guard still != nil else {
            withAnimation(.easeInOut(duration: PlayStage.listFadeIn).delay(wait)) { gone = true } completion: { done() }
            return
        }
        withAnimation(.easeInOut(duration: PlayStage.closeTime).delay(wait)) {
            opened = false
            cardGone = true
        } completion: { done() }
    }

    private static var size: CGSize { StagePictureView.pictureSize }
    private static var foot: CGFloat { StagePictureView.detailsFrame.maxY }

    /// The picture where Details shows it, its shade too; under Details' foot
    /// it goes on, as dark as there. Moved up for its faces in Details, it
    /// comes down to fill the screen as it opens. With the shelf up, a shade
    /// for the text above it (`shelfGradient`).
    private var picture: some View {
        let shown = StagePictureView.cardPicture(in: StagePictureView.detailsFrame, url: scene.art)
        let (foot, size) = (Self.foot, Self.size)
        return ZStack(alignment: .topLeading) {
            Color.black
            RemoteImage(url: scene.art, maxDimension: PictureSize.screen, showsPlaceholder: false)
                .frame(width: shown.width, height: shown.height)
                .offset(x: shown.minX, y: opened ? 0 : shown.minY)
            VStack(spacing: 0) {
                LinearGradient(stops: StageArt.gradient, startPoint: .top, endPoint: .bottom)
                    .frame(height: StageArt.cardFade)
                StageArt.gradient[StageArt.gradient.count - 1].color
            }
            .frame(width: size.width, height: size.height - foot + StageArt.cardFade)
            .offset(y: foot - StageArt.cardFade)
            .opacity(place == .open ? 0 : 1)
            LinearGradient(stops: StageArt.shelfGradient, startPoint: .top, endPoint: .bottom)
                .frame(width: size.width, height: size.height)
                .opacity(place == .open ? 1 : 0)
        }
        .animation(Motion.present, value: place)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }
}

extension PlayStageView {
    /// Bottom left the logo and what plays, as Details' text; bottom right,
    /// where its buttons were, what's happening.
    private var text: some View {
        let card = StagePictureView.detailsCard
        return ZStack(alignment: .topLeading) {
            block
                .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                .frame(width: card.width - 2 * StagePictureView.cardMargin,
                       height: StagePictureView.textBottom(card) - card.minY, alignment: .bottomLeading)
                .offset(x: card.minX + StagePictureView.cardMargin, y: card.minY)
            work
                .frame(width: Self.statusWidth, height: Self.statusHeight)
                .offset(x: card.maxX - StagePictureView.cardMargin - Self.statusWidth,
                        y: StagePictureView.textBottom(card) - Self.statusHeight + Self.statusDrop)
        }
    }

    private typealias Text26 = FixedFocusBillboardText

    /// The logo, then two lines: a show's "Season 2, Episode 5" over the
    /// episode's name; a film's facts over its tagline, as Details.
    private var block: some View {
        let meta = scene.meta
        let episode = scene.episodeNumber != nil
        let first = episode ? scene.episodeNumber ?? ""
            : FixedFocusShowInfo.factsLine(meta, info: TitleRecords.shared.size(meta))
        let second = episode ? scene.episodeName ?? " " : TitleRecords.shared.tagline(meta) ?? meta.name
        return VStack(alignment: .leading, spacing: 0) {
            mark
            Text(first)
                .font(.system(size: Text26.textSize, weight: .medium))
                .foregroundStyle(CueInk.body)
                .frame(height: Text26.lineHeight, alignment: .leading)
                .padding(.top, Text26.space - Text26.lineInset)
            Text(second)
                .font(episode ? .system(size: Text26.textSize, weight: .regular)
                              : .system(size: Text26.textSize, weight: .regular).italic())
                .foregroundStyle(CueInk.secondary)
                .frame(height: Text26.lineHeight, alignment: .leading)
                .padding(.top, Text26.gap - 2 * Text26.lineInset)
        }
        .lineLimit(1)
        .frame(maxWidth: Self.textWidth, alignment: .leading)
    }

    /// What's happening, keeping its room so nothing moves: at work a line
    /// from the press's set with a light passing through it; with the list
    /// up, why there's nothing to play, still.
    private var work: some View {
        SweepLine(text: status ?? " ", sweeping: waiting, alignment: .right)
            .id(status)
            .transition(.opacity)
            .opacity(status == nil ? 0 : 1)
            .animation(Motion.fade, value: status)
    }

    /// The logo as Details' card's (`FixedFocusBillboardText`'s fit); the
    /// name where there's none.
    @ViewBuilder private var mark: some View {
        if let logo = scene.logo {
            RemoteImage(url: logo, maxDimension: Text26.logoMaxSize.width, showsPlaceholder: false,
                        fallback: AnyView(name),
                        logoFit: LogoFit(area: Text26.logoArea, maxSize: Text26.logoMaxSize))
        } else {
            name
        }
    }

    private var name: some View {
        Text(scene.title)
            .font(CueFont.heroTitle)
            .foregroundStyle(CueInk.primary)
            .lineLimit(2)
            .minimumScaleFactor(0.74)
            .frame(maxWidth: TitleBlock.logoWidth, alignment: .bottomLeading)
    }

    private static var textWidth: CGFloat { 900 }
    private static var statusWidth: CGFloat { 760 }
    private static var statusHeight: CGFloat { 36 }
    /// The status's baseline on the second line's.
    private static var statusDrop: CGFloat { 3 }
}

/// Part of Details as it stood (`PlayStage.Still`).
private struct StillView: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView {
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// The stage's text, riding up and down with the source shelf as one: drawn
/// in a UIKit view and moved as `PlayerSheet.move` moves the shelf, by as
/// much, in the same turn (a SwiftUI animation starts a frame later).
private struct ShelfRide<Content: View>: UIViewRepresentable {
    let up: Bool
    @ViewBuilder let content: Content

    final class Coordinator {
        let host: UIHostingController<Content>
        var up = false
        init(_ content: Content) {
            host = UIHostingController(rootView: content)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(content) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        let text = context.coordinator.host.view!
        text.frame = CGRect(origin: .zero, size: StagePictureView.pictureSize)
        view.addSubview(text)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let ride = context.coordinator
        ride.host.rootView = content
        guard up != ride.up else { return }
        ride.up = up
        PlayerSheet.animateMove {
            ride.host.view.transform = up ? CGAffineTransform(translationX: 0, y: -PlayerShelf.stageRise) : .identity
        }
    }
}

/// The sources on the stage, under the title: the player's shelf with Sources
/// unfolded: its add-on tabs, Refresh and when they were found, its place,
/// glass and cards.
/// Shown by `SourcePicker` — from Details (hold Play) and Continue Watching
/// ("Choose Source"), and when Play finds nothing. The links in the add-ons' own order
/// (an aggregator like AIOStreams has sorted and filtered them), nothing
/// filtered or re-sorted. Every enabled add-on is searched; a tab only shows
/// one add-on's links. Refresh asks them all again.
/// Select plays; Back closes.
struct SourcePanel: View {
    @EnvironmentObject private var addonManager: AddonManager
    @ObservedObject private var picker = SourcePicker.shared
    @StateObject private var model: StreamsViewModel
    /// Past the links kept from the last minutes.
    let fresh: Bool
    let place: PlayerSheet.Place
    let onPlay: (StreamEntry, [StreamEntry]) -> Void
    let onClose: () -> Void

    private static let firstWait: Double = 3
    @State private var problem: String?
    /// The link picked, for focus when Back comes back from its loading.
    @State private var pickedID: UUID?
    @State private var focusRequest: StageSources.FocusRequest?
    /// A search started with Refresh: Refresh shows it, not the stage.
    @State private var refreshing = false

    init(meta: MetaItem, video: MetaVideo?, fresh: Bool, place: PlayerSheet.Place,
         onPlay: @escaping (StreamEntry, [StreamEntry]) -> Void,
         onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: StreamsViewModel(meta: meta, video: video))
        self.fresh = fresh
        self.place = place
        self.onPlay = onPlay
        self.onClose = onClose
    }

    var body: some View {
        StageSources(entries: model.entries, addons: model.addonNames, loading: model.isLoading,
                     failed: picker.failed, foundAt: model.foundAt, place: place,
                     active: !picker.picked && (picker.found || picker.empty || picker.noAddons), focusRequest: focusRequest,
                     onPick: play, onRefresh: searchAgain, onBack: onClose)
            .frame(width: 1920, height: 1080)
            .ignoresSafeArea()
            .onExitCommand(perform: onClose)
            .onChange(of: picker.picked) { _, picked in
                if !picked, let pickedID { focusRequest = .init(entry: pickedID) }
            }
            // Up on the first add-on's links; others' in already, that one gets
            // a little longer (a dead one took 20 s), then the shelf opens on
            // theirs. Refresh keeps it up unless it ends with none.
            .onChange(of: model.firstWithLinks != nil, initial: true) { _, first in if first { picker.found = true } }
            .task(id: model.entries.isEmpty) {
                guard !model.entries.isEmpty, !picker.found else { return }
                try? await Task.sleep(for: .seconds(Self.firstWait))
                if !Task.isCancelled, !model.entries.isEmpty { picker.found = true }
            }
            .onChange(of: !model.isLoading && model.entries.isEmpty) { _, none in if none { picker.found = false } }
            .onChange(of: model.isLoading && !(refreshing && picker.found), initial: true) { _, waiting in picker.searching = waiting }
            .onChange(of: !model.isLoading && model.entries.isEmpty, initial: true) { _, empty in picker.empty = empty }
            .onChange(of: !model.isLoading && model.addonNames.isEmpty, initial: true) { _, none in picker.noAddons = none }
            .task {
                await model.load(addonManager: addonManager, forceRefresh: fresh)
            }
            .alert("Can't play this source", isPresented: Binding(get: { problem != nil },
                                                                  set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
    }

    private func searchAgain() {
        refreshing = true
        // New links: the marks and the line go with the old ones.
        picker.failed = []
        PlayStage.shared.note = nil
        Task {
            defer { refreshing = false }
            await model.reload(addonManager: addonManager)
        }
    }

    private func play(_ entry: StreamEntry) {
        guard !entry.stream.isTorrent else {
            problem = "This source is a raw torrent, which Cue can't play. Configure debrid in the add-on itself."
            return
        }
        pickedID = entry.id
        onPlay(entry, model.entries)
    }
}

/// The player's sheet on the stage (`StageSheet`).
private struct StageSources: UIViewControllerRepresentable {
    struct FocusRequest: Equatable {
        let id = UUID()
        let entry: UUID
    }

    let entries: [StreamEntry]
    let addons: [String]
    let loading: Bool
    /// Links tried that didn't play: marked, focus past them.
    let failed: Set<String>
    let foundAt: Date?
    let place: PlayerSheet.Place
    /// There's something to focus: not while the add-ons are asked, nor
    /// while what's picked loads.
    let active: Bool
    let focusRequest: FocusRequest?
    let onPick: (StreamEntry) -> Void
    let onRefresh: () -> Void
    let onBack: () -> Void

    final class Coordinator {
        var served: FocusRequest?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// A controller of its own: in a plain representable, SwiftUI kept focus
    /// from leaving the cards for the tabs.
    final class Host: UIViewController {
        let sheet = StageSheet()
        override func loadView() {
            // The screen, the sheet at its foot as the player's.
            view = UIView(frame: CGRect(origin: .zero, size: StagePictureView.pictureSize))
            sheet.bounds.size = CGSize(width: PlayerShelf.width, height: PlayerShelf.height)
            sheet.center = CGPoint(x: view.bounds.midX,
                                   y: view.bounds.height - PlayerShelf.margin - PlayerShelf.height / 2)
            view.addSubview(sheet)
            // On the picture: dark in both appearances.
            sheet.overrideUserInterfaceStyle = .dark
        }
        override var preferredFocusEnvironments: [UIFocusEnvironment] { [sheet] }
    }

    func makeUIViewController(context: Context) -> Host { Host() }

    func updateUIViewController(_ host: Host, context: Context) {
        let sheet = host.sheet
        sheet.onPick = onPick
        sheet.onRefresh = onRefresh
        sheet.onBack = onBack
        sheet.failed = failed
        // Any search turns Refresh's arrows, the list's own or Refresh's.
        sheet.searching = loading
        // Nothing found: not "Found just now".
        sheet.foundAt = loading || entries.isEmpty ? nil : foundAt
        sheet.update(entries: entries, addons: addons, loading: loading, active: active)
        sheet.show(place, active: active)
        guard let focusRequest, focusRequest != context.coordinator.served else { return }
        context.coordinator.served = focusRequest
        sheet.focus(on: focusRequest.entry)
    }
}

/// The stage's line at work (and the launch curtain's): in place of the loading symbol, a soft band of
/// light passes through the words, left to right, then a brief rest, as the
/// dots' light goes with them. The words drawn once; only a mask moves, so it
/// costs nothing. Still, it sits at the body level.
struct SweepLine: UIViewRepresentable {
    let text: String
    let sweeping: Bool
    /// The words in the line's box: centred, or at its right end (the stage).
    var alignment: NSTextAlignment = .center

    func makeUIView(context: Context) -> Line { Line() }

    func updateUIView(_ line: Line, context: Context) {
        line.alignment = alignment
        line.set(text, sweeping: sweeping)
    }

    final class Line: UIView {
        private let label = UILabel()
        /// The label's box, the whole line: the mask sits on it, wider than
        /// any words, so new words never fall outside it (sized to the
        /// words, a change of line left part of the new ones masked out).
        private let holder = UIView()
        private let band = CAGradientLayer()
        private var sweeping = false
        var alignment: NSTextAlignment = .center {
            didSet { if alignment != oldValue { setNeedsLayout() } }
        }
        /// What the running sweep was made for: the same, it runs on.
        private var running: CGFloat?
        /// At rest the words a level down; the light past the primary, on
        /// purpose: at the primary it barely showed.
        private static let rest = TextLevel.secondary
        private static let peak: CGFloat = 0.85
        private static let pass: CFTimeInterval = 1.0
        private static let pause: CFTimeInterval = 0.6

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            label.font = .systemFont(ofSize: 28, weight: .medium)
            label.textAlignment = .center
            holder.isUserInteractionEnabled = false
            addSubview(holder)
            holder.addSubview(label)
            paint()
            // The page's ink by tvOS's setting (the launch curtain on the
            // page); the stage is dark always.
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (line: Line, _) in line.paint() }
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        private var light: Bool { traitCollection.userInterfaceStyle == .light }
        /// A text level in this appearance (`CueInk`'s: black at tvOS's
        /// greys on light).
        private func level(_ value: CGFloat) -> CGFloat { light ? CueInk.onLight(value) : value }

        private func paint() {
            label.textColor = light ? .black : .white
            label.alpha = sweeping ? 1 : level(TextLevel.body)
            let dim = UIColor(white: 0, alpha: level(Self.rest)).cgColor
            let lit = UIColor(white: 0, alpha: level(Self.peak)).cgColor
            band.colors = [dim, dim, lit, dim, dim]
        }

        func set(_ text: String, sweeping: Bool) {
            // New words, a new width: the band laid out and started again
            // for them at once (the old pass, sized for the old words, left
            // part of the new ones masked out).
            if label.text != text { running = nil }
            label.text = text
            self.sweeping = sweeping
            label.alpha = sweeping ? 1 : level(TextLevel.body)
            holder.layer.mask = sweeping ? band : nil
            setNeedsLayout()
            layoutIfNeeded()
            run()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let size = label.sizeThatFits(bounds.size)
            let width = min(size.width, bounds.width)
            holder.frame = bounds
            let x = alignment == .right ? bounds.width - width : (bounds.width - width) / 2
            label.frame = CGRect(x: x, y: (bounds.height - size.height) / 2,
                                 width: width, height: size.height)
            // Three times the line, so it covers it wherever the band is; a
            // wide, soft band: about half the words lit at its peak.
            let span = max(bounds.width, 1) * 3
            let half = Double(0.1 * width * 3 / span)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.frame = CGRect(x: -bounds.width, y: 0, width: span, height: bounds.height)
            band.locations = [0, NSNumber(value: 0.5 - half), 0.5, NSNumber(value: 0.5 + half), 1]
            CATransaction.commit()
            run()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            run()
        }

        /// The band from just before the words to just past them.
        private func run() {
            let width = label.bounds.width
            let wanted: CGFloat? = sweeping && window != nil && width > 0 ? width : nil
            guard wanted != running || (wanted != nil && band.animation(forKey: "sweep") == nil) else { return }
            running = wanted
            band.removeAnimation(forKey: "sweep")
            guard wanted != nil else { return }
            let move = CABasicAnimation(keyPath: "transform.translation.x")
            // Through the words, wherever they sit in the line.
            let centre = label.frame.midX - bounds.midX
            move.fromValue = centre - 0.8 * width
            move.toValue = centre + 0.8 * width
            move.duration = Self.pass
            move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            let round = CAAnimationGroup()
            round.animations = [move]
            round.duration = Self.pass + Self.pause
            round.repeatCount = .infinity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.transform = CATransform3DMakeTranslation(centre - 0.8 * width, 0, 0)
            CATransaction.commit()
            band.add(round, forKey: "sweep")
        }
    }
}
