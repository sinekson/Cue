import SwiftUI
import UIKit

/// Tonight's deck: the session's cards one after another (`TonightDeckController`),
/// the card in the middle's trailer on it after the trailers' rest, full
/// screen from its hold menu as Details' (the card opening to the screen).
struct TonightDeckView: View {
    @ObservedObject var model: TonightModel
    let active: Bool
    /// Details pushed (the opening, `DetailTransition`, is the deck's: it
    /// grows out of the card).
    let pushDetails: (MetaItem) -> Void
    let onDismiss: () -> Void

    @StateObject private var trailer = StageTrailer()
    @ObservedObject private var trailerGate = TrailerGate.shared
    @EnvironmentObject private var layout: HomeCatalogSettingsStore
    @EnvironmentObject private var profiles: ProfileStore
    @Environment(\.scenePhase) private var scenePhase

    @FocusState private var emptyFocused: Bool
    /// The card in the middle, as the deck reports it.
    @State private var current: TonightModel.Pick?
    /// The full-screen trailer's cover: there at once, clear…
    @State private var trailerCover = false
    /// …and the card opening to the screen under it, animated.
    @State private var trailerFull = false

    var body: some View {
        ZStack {
            // The app's background, still (each title's own bands, changing
            // at every vote, were too busy).
            ATVBackground()

            switch model.phase {
            case .idle, .loading:
                ZStack {
                    FocusAnchor()
                    SweepLine(text: "Picking titles for tonight", sweeping: true)
                        .frame(width: 1200, height: 44)
                        .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .results:
                if model.picks.isEmpty {
                    empty
                } else {
                    deck
                }
            }
        }
        .ignoresSafeArea()
        // Every card gone (the pool ran out): the session's deck is done.
        .onChange(of: model.picks.isEmpty) { _, isEmpty in
            if isEmpty, model.phase == .results { leave() }
        }
        .onChange(of: active) { _, _ in restTrailer() }
        .onChange(of: scenePhase) { _, _ in restTrailer() }
        .onChange(of: trailerGate.idle) { _, _ in restTrailer() }
        .onChange(of: trailerGate.playerUp) { _, _ in restTrailer() }
        .onChange(of: layout.heroTrailersEnabled) { _, _ in restTrailer() }
        .onChange(of: layout.heroTrailerSound) { _, _ in restTrailer() }
        .onChange(of: profiles.activeProfileID) { _, _ in
            model.resetForProfileChange()
            leave()
        }
        // Full screen as Details': the cover comes and goes at once, clear
        // (the picture under it is the trailer's); the card opens to it.
        .onChange(of: trailer.full) { _, full in
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { trailerCover = full }
            withAnimation(Motion.present) { trailerFull = full }
        }
        .fullScreenCover(isPresented: Binding(get: { trailerCover }, set: { if !$0 { closeFullTrailer() } }),
                         onDismiss: closeFullTrailer) {
            TrailerFullScreen(trailer: trailer, title: current?.item.name ?? "", close: closeFullTrailer)
                .ignoresSafeArea()
                .presentationBackground(.clear)
        }
        .onDisappear { trailer.stop() }
        .onExitCommand {
            if model.phase == .loading { model.cancelLoading() }
            leave()
        }
    }

    private var deck: some View {
        ZStack(alignment: .top) {
            TonightDeckStrip(
                picks: model.picks,
                fullTrailer: trailerFull,
                onFocus: { pick, stage in
                    current = pick
                    trailer.stage = stage
                    model.prefetchAround(pick.id)
                    restTrailer()
                },
                onOpen: { pick, opening, resting in
                    // As Home's billboard card: the window out of the card's own
                    // picture, its trailer playing on into Details.
                    // Back shrinks into it: the deck stays as it is while
                    // Details is up, using the pre-captured resting card window.
                    DetailTransition.shared.open(pick.item, keepsPicture: true, trailer: trailer.handOver(),
                                                 from: opening, back: { resting }) { pushDetails(pick.item) }
                },
                onFullTrailer: { pick in
                    trailer.playFull(on: pick.item, season: nil, aired: nil)
                },
                onVote: { pick, action in
                    trailer.stop()
                    model.vote(pick, action)
                },
                onUndo: { pick in model.undo(pick) }
            )

            TonightVoteCounters(
                passedCount: model.passedCount,
                likedCount: model.shortlist.count,
                hidden: trailerFull
            )
            .padding(.top, StagePictureView.detailsCard.minY + StagePictureView.cardMargin - FixedFocusBadges.padding)
        }
        .frame(width: 1920, height: 1080)
    }

    private var empty: some View {
        VStack(spacing: 24) {
            Image(systemName: "sparkles")
                .font(.system(size: 56))
                .foregroundStyle(CueInk.tertiary)
            Text("No matching picks found")
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(CueInk.primary)
            Text("Try switching length or starting a fresh session.")
                .font(.system(size: 24))
                .foregroundStyle(CueInk.secondary)
            TonightCapsuleButton(icon: "arrow.left", title: "Back to Tonight") { leave() }
                .focused($emptyFocused)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { emptyFocused = true }
    }

    private func leave() {
        trailer.stop()
        onDismiss()
    }

    /// The card in the middle's trailer, after the trailers' rest, as every
    /// card's: the trailers' settings and gate (idle, the player up).
    private func restTrailer() {
        guard !trailer.full else { return }
        let resting = active && scenePhase == .active && model.phase == .results
            && !trailerGate.playerUp && layout.heroTrailersEnabled
        if resting, let current {
            trailer.rest(on: current.item, sound: layout.heroTrailerSound, rise: true, honoursSeen: false)
        } else {
            trailer.pause()
        }
    }

    private func closeFullTrailer() {
        trailer.leaveFull(resting: active && scenePhase == .active && layout.heroTrailersEnabled,
                          sound: layout.heroTrailerSound)
        restTrailer()
    }
}

private struct TonightDeckStrip: UIViewControllerRepresentable {
    let picks: [TonightModel.Pick]
    let fullTrailer: Bool
    let onFocus: (TonightModel.Pick, StagePictureView) -> Void
    let onOpen: (TonightModel.Pick, DetailTransition.Window?, DetailTransition.Window?) -> Void
    let onFullTrailer: (TonightModel.Pick) -> Void
    let onVote: (TonightModel.Pick, TonightModel.Swipe) -> Void
    let onUndo: (TonightModel.Pick) -> Void

    func makeUIViewController(context: Context) -> TonightDeckController {
        let controller = TonightDeckController()
        controller.loadViewIfNeeded()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: TonightDeckController, context: Context) {
        controller.onFocus = onFocus
        controller.onOpen = onOpen
        controller.onFullTrailer = onFullTrailer
        controller.onVote = onVote
        controller.onUndo = onUndo
        controller.fullTrailer = fullTrailer
        controller.apply(picks: picks)
    }
}

/// Tonight's deck: a vertical column of cards at Details' full card size
/// (`StagePictureView.detailsCard`), the current one at the top, the next
/// peeking at the bottom; none above (going back is no common way here).
/// The column is one view, scrolled as one (its cards can't drift apart).
/// Every card one size, the focused one too (its edge and shadow say it).
/// Right (heart) and Left (cross) scroll immediately to the next card
/// while the paired bottom-right vote counters (`TonightVoteCounters`)
/// pulse, highlight, and tick their count as confirmation. Down: skip
/// without changing counts. Up: undo the last press once, scrolling its
/// card back down from the top and decrementing the undone counter.
/// Focus rests on one still view over the card's place
/// (`TonightFocusSpot`), never on the cards; presses that move nowhere
/// (all four arrows) come as failed focus moves.
@MainActor
private final class TonightDeckController: UIViewController, HoldMenuProviding {
    /// From one card's place to the next's: 48 pt between them (`94 pt` bottom peek).
    private static let gap: CGFloat = 48
    private static var pitch: CGFloat { TonightCardView.cardHeight + gap }
    /// The cards made ahead of the front one: the next (peeking) and one
    /// more past the screen.
    private static let ahead = 2
    /// A card going out: carried past the top edge of the screen so its lower
    /// edge clears cleanly as the column scrolls down.
    private static var outCarry: CGFloat {
        max(0, TonightCardView.cardCenter.y - pitch + TonightCardView.cardHeight / 2) + 48
    }

    var onFocus: ((TonightModel.Pick, StagePictureView) -> Void)?
    var onOpen: ((TonightModel.Pick, DetailTransition.Window?, DetailTransition.Window?) -> Void)?
    var onFullTrailer: ((TonightModel.Pick) -> Void)?
    var onVote: ((TonightModel.Pick, TonightModel.Swipe) -> Void)?
    var onUndo: ((TonightModel.Pick) -> Void)?
    /// The card in the middle's trailer full screen: its picture opened to
    /// the screen, the other cards out of the way.
    var fullTrailer = false {
        didSet {
            guard fullTrailer != oldValue, let current else { return }
            current.stage.setFullScreen(fullTrailer)
            let others = cards.values.filter { $0 !== current }
            UIView.animate(withDuration: StagePictureView.fullPartsFade, delay: 0,
                           options: [.curveEaseInOut, .beginFromCurrentState]) {
                others.forEach { $0.alpha = self.fullTrailer ? 0 : 1 }
            }
        }
    }

    /// The row: its cards at their slots, scrolled by its bounds.
    private let row = UIView()
    private let spot = TonightFocusSpot()
    /// The slot in the middle of the screen.
    private var slot = 0
    /// The model's front (its first pick); the slot before it is the card
    /// gone by, kept for an undo.
    private var front = 0
    /// The cards by slot.
    private var cards: [Int: TonightCardView] = [:]
    private var lit = false
    private var pressed = false
    /// The last press can be taken back (one step only).
    private var canUndo = false
    private var moveObserver: NSObjectProtocol?

    private var current: TonightCardView? { cards[slot] }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [spot] }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        row.frame = CGRect(origin: .zero, size: StagePictureView.pictureSize)
        row.isUserInteractionEnabled = false
        view.addSubview(row)
        spot.bounds = CGRect(origin: .zero, size: TonightCardView.size)
        spot.center = TonightCardView.cardCenter
        spot.onFocus = { [weak self] focused in self?.setLit(focused) }
        view.addSubview(spot)

        moveObserver = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.movementDidFailNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.handleMovementFail(note) }
        }
    }

    deinit {
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        HoldMenu.shared.install()
        tellFocus()
    }

    private func tellFocus() {
        guard let current else { return }
        onFocus?(current.pick, current.stage)
    }

    private func setLit(_ focused: Bool) {
        guard lit != focused else { return }
        lit = focused
        FixedFocusMotion.handOver(focused: focused) { self.current?.setLit(focused) }
        if focused { tellFocus() }
    }

    // MARK: The row

    private func place(_ card: TonightCardView, at index: Int) {
        card.bounds = CGRect(origin: .zero, size: TonightCardView.size)
        card.center = CGPoint(x: TonightCardView.cardCenter.x,
                              y: TonightCardView.cardCenter.y + CGFloat(index) * Self.pitch)
    }

    /// The column to `index`, the card there lit, the one leaving not; the
    /// cards gone out at the top hidden once the slide is over (no peek
    /// that way).
    private func scroll(to index: Int, alongside: (() -> Void)? = nil) {
        let old = current
        slot = index
        let new = current
        new?.isHidden = false
        // Lit and unlit as Details' episodes, outside the slide.
        if old !== new { FixedFocusMotion.handOver(focused: false) { old?.setLit(false) } }
        FixedFocusMotion.handOver(focused: true) { new?.setLit(self.lit) }
        FixedFocusMotion.run(duration: Motion.verticalDuration, animations: {
            self.row.bounds.origin.y = CGFloat(index) * Self.pitch
            alongside?()
        }) { [weak self] _ in
            guard let self else { return }
            for (i, card) in self.cards where i < self.slot { card.isHidden = true }
        }
        tellFocus()
    }

    /// The cards for the picks from the front on: kept where their title
    /// is the same, made where it's new. The card gone by stays as it is.
    func apply(picks: [TonightModel.Pick]) {
        let window = Array(picks.prefix(Self.ahead + 1))
        let first = cards.isEmpty
        for (offset, pick) in window.enumerated() {
            let index = front + offset
            if let card = cards[index], card.pick.id == pick.id {
                card.update(pick)
                continue
            }
            cards[index]?.removeFromSuperview()
            let card = TonightCardView(pick: pick)
            place(card, at: index)
            row.addSubview(card)
            cards[index] = card
            // A card come in where one was shown (the model's change, not
            // a press): it fades in in place.
            if !first, abs(index - slot) <= 1, view.window != nil {
                card.alpha = 0
                UIView.animate(withDuration: Motion.fadeDuration) { card.alpha = 1 }
            }
            if index == slot {
                UIView.performWithoutAnimation { card.setLit(lit) }
                tellFocus()
            }
        }
        for (index, card) in cards where index >= front + window.count || index < front - 1 {
            card.removeFromSuperview()
            cards[index] = nil
        }
        if first { row.bounds.origin.y = CGFloat(slot) * Self.pitch }
    }

    func holdMenu(for focused: UIView) -> HoldMenuRequest? {
        guard !fullTrailer, focused === spot, let card = current else { return nil }
        let pick = card.pick
        return HoldMenuRequest(
            entries: [MenuEntry(title: "Watch Trailer", icon: "play.fill") { [weak self] in
                self?.onFullTrailer?(pick)
            }],
            anchor: card.convert(card.bounds, to: nil),
            onHeld: { [weak card] held in card?.setHeld(held) },
            direct: true
        )
    }

    // MARK: Presses

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }), !HoldMenu.shared.isOpen, !fullTrailer, spot.isFocused {
            pressed = true
            current?.setPressed(true)
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }), pressed {
            pressed = false
            let opening = current?.openingWindow(live: true)
            current?.setPressed(false)
            let resting = current?.openingWindow(live: false)
            if !HoldMenu.shared.releasePending, !HoldMenu.shared.isOpen, !fullTrailer, let card = current {
                onOpen?(card.pick, opening, resting)
            }
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }), pressed {
            pressed = false
            current?.setPressed(false)
            return
        }
        super.pressesCancelled(presses, with: event)
    }

    private func handleMovementFail(_ note: Notification) {
        guard view.window != nil, !fullTrailer, !HoldMenu.shared.isOpen,
              let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
              context.previouslyFocusedView === spot else { return }
        if context.focusHeading.contains(.up) {
            undo()
            return
        }
        if context.focusHeading.contains(.right) {
            vote(.liked)
        } else if context.focusHeading.contains(.left) {
            vote(.passed)
        } else if context.focusHeading.contains(.down) {
            vote(.skipped)
        }
    }

    // MARK: Votes and undo

    /// A vote or skip on the card in view: records the choice and scrolls
    /// immediately to the next card. The card leaving is carried out past
    /// the top edge.
    private func vote(_ action: TonightModel.Swipe) {
        guard let card = current, slot == front else { return }
        front += 1
        canUndo = true
        onVote?(card.pick, action)
        guard cards[slot + 1] != nil else { return }
        scroll(to: slot + 1) { card.center.y -= Self.outCarry }
    }

    /// Up: the last press taken back, once: its card slides back down from
    /// the top to the front slot.
    private func undo() {
        guard canUndo else { return }
        canUndo = false
        front -= 1
        guard let card = cards[front] else { return }
        onUndo?(card.pick)
        scroll(to: front) { self.place(card, at: self.front) }
    }
}

/// Where Tonight's focus rests: a still, clear view over the card's place.
/// The cards come and go under it; it never moves, so focus never does.
@MainActor
private final class TonightFocusSpot: UIView {
    var onFocus: ((Bool) -> Void)?
    override var canBecomeFocused: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Clear, not transparent: tvOS skips views at alpha 0.
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { nil }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        onFocus?(isFocused)
    }
}

/// Tonight's card: Home's billboard card (`StagePictureView`: its edge,
/// its bottom fade, its text) with the cards' shadow under it. One title.
/// Pressed and held as the billboard card; never focused itself
/// (`TonightFocusSpot`).
@MainActor
private final class TonightCardView: UIView {
    /// Exact `StagePictureView.detailsCard` size (`1872 × 914` at `24, 24`)
    /// so opening into Details expands cleanly without changing card bounds,
    /// while the next card peeks at the bottom (`y = 986`).
    private static var screenCard: CGRect { StagePictureView.detailsCard }
    static var cardWidth: CGFloat { screenCard.width }
    static var cardHeight: CGFloat { screenCard.height }
    static var size: CGSize { screenCard.size }
    static var cardCenter: CGPoint { CGPoint(x: screenCard.midX, y: screenCard.midY) }

    private(set) var pick: TonightModel.Pick
    let stage = StagePictureView(frame: CGRect(origin: .zero, size: StagePictureView.pictureSize))
    private let shadow = UIImageView()
    /// Black in the card's shape under its picture: a card is never see-
    /// through (its picture fading in showed the card under it).
    private let backing = UIView()
    private var growth = BillboardCardFocus()

    init(pick: TonightModel.Pick) {
        self.pick = pick
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        backgroundColor = .clear
        isUserInteractionEnabled = false

        shadow.image = FixedFocusCardEdge.shadowImage
        shadow.alpha = 0
        addSubview(shadow)

        backing.backgroundColor = .black
        backing.layer.cornerRadius = Spotlight.cornerRadius
        backing.layer.cornerCurve = .continuous
        addSubview(backing)

        stage.cardFrame = Self.screenCard
        stage.text = { [weak self] item in
            Self.overlay(for: item, reason: self?.pick.reason)
        }
        addSubview(stage)

        let url = TMDBService.originalSize(pick.item.background) ?? pick.item.poster
        stage.show(url, item: pick.item, direction: 0, animated: false)
        applyGrowth()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pad = FixedFocusCardEdge.shadowPad
        shadow.frame = bounds.insetBy(dx: -pad, dy: -pad)
        backing.frame = bounds
        stage.frame = CGRect(origin: CGPoint(x: -Self.screenCard.minX, y: -Self.screenCard.minY),
                             size: StagePictureView.pictureSize)
    }

    /// The card's window on screen: `live == true` reads the rendered
    /// presentation scale at the press so Details starts flush; `live == false`
    /// reads the resting size for Back's shrink target.
    func openingWindow(live: Bool) -> DetailTransition.Window? {
        guard var base = stage.openingWindow() else { return nil }
        guard live else { return base }
        let modelScale = transform.a
        let liveScale = layer.presentation()?.transform.m11 ?? modelScale
        guard modelScale > 0, liveScale > 0, abs(liveScale - modelScale) > 0.0005 else { return base }
        let ratio = liveScale / modelScale
        let anchor = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)
        func scaleRect(_ r: CGRect) -> CGRect {
            CGRect(x: anchor.x + (r.minX - anchor.x) * ratio,
                   y: anchor.y + (r.minY - anchor.y) * ratio,
                   width: r.width * ratio,
                   height: r.height * ratio)
        }
        base.card = scaleRect(base.card)
        base.picture = base.picture.map(scaleRect)
        base.screen = scaleRect(base.screen)
        return base
    }

    /// The same title, its data come in (a rating, the tagline).
    func update(_ newPick: TonightModel.Pick) {
        guard newPick != pick else { return }
        pick = newPick
        stage.refreshText()
    }

    private static func overlay(for item: MetaItem, reason: String?) -> AnyView {
        let cornerInset = StagePictureView.cardMargin - FixedFocusBadges.padding
        return AnyView(
            ZStack(alignment: .bottomLeading) {
                BillboardCorners(item: item, reason: reason.map { .row(title: $0) })
                    .frame(width: cardWidth - 2 * cornerInset, alignment: .topLeading)
                    .padding(cornerInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                FixedFocusBillboardText(
                    item: item,
                    info: TitleRecords.shared.size(item),
                    reason: nil,
                    ratings: nil,
                    tagline: TitleRecords.shared.tagline(item),
                    corners: true
                )
                .padding(.leading, StagePictureView.cardMargin)
                .padding(.bottom, StagePictureView.cardMargin - FixedFocusBillboardText.lineInset)
            }
            .frame(width: cardWidth, height: cardHeight, alignment: .bottomLeading)
            .padding(.leading, screenCard.minX)
            .padding(.top, screenCard.minY)
        )
    }

    // MARK: Size: set inside the caller's animation

    /// The focused one or not: its edge and shadow (the size stays).
    func setLit(_ lit: Bool) {
        growth.lit = lit
        applyGrowth()
    }

    func setPressed(_ newPressed: Bool) {
        guard growth.pressed != newPressed, newPressed ? growth.lit : true else { return }
        growth.pressed = newPressed
        UIView.animate(withDuration: newPressed ? 0.12 : 0.2, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.applyGrowth()
        }
    }

    func setHeld(_ newHeld: Bool) {
        guard growth.held != newHeld else { return }
        growth.held = newHeld
        growth.pressed = false
        UIView.animate(withDuration: FixedFocusMetrics.heldDuration, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState]) {
            self.applyGrowth()
        }
    }

    private func applyGrowth() {
        let s = growth.scale(card: Self.size) - (growth.lit ? FixedFocusMetrics.focusLift(Self.size) : 0)
        transform = CGAffineTransform(scaleX: s, y: s)
        shadow.alpha = growth.lit ? 1 : 0
        stage.cardLit = growth.lit
    }
}

/// Always-visible paired pass (`✕`) and shortlist (`♥`) counters top-centered
/// in Tonight's card: the chosen capsule grows, highlights, ticks its count,
/// and springs back as confirmation while the deck scrolls.
private struct TonightVoteCounters: View {
    let passedCount: Int
    let likedCount: Int
    let hidden: Bool

    private enum Pulse: Equatable { case idle, up, down }

    @State private var passedPulse: Pulse = .idle
    @State private var likedPulse: Pulse = .idle
    @State private var previousPassed = 0
    @State private var previousLiked = 0
    @State private var passedTask: Task<Void, Never>?
    @State private var likedTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 22) {
            CounterPill(
                icon: "xmark",
                iconWeight: .bold,
                iconColor: CueInk.primary,
                highlightColor: .white,
                count: passedCount,
                pulse: passedPulse
            )

            CounterPill(
                icon: "heart.fill",
                iconWeight: .semibold,
                iconColor: Color(uiColor: FixedFocusBadges.cue),
                highlightColor: Color(uiColor: FixedFocusBadges.cue),
                count: likedCount,
                pulse: likedPulse
            )
        }
        .opacity(hidden ? 0 : 1)
        .animation(.easeOut(duration: Motion.fadeDuration), value: hidden)
        .allowsHitTesting(false)
        .onAppear {
            previousPassed = passedCount
            previousLiked = likedCount
        }
        .onDisappear {
            passedTask?.cancel()
            likedTask?.cancel()
        }
        .onChange(of: passedCount) { _, newValue in
            let delta = newValue - previousPassed
            previousPassed = newValue
            guard !hidden, delta != 0 else { return }
            trigger(delta > 0 ? .up : .down, state: $passedPulse, task: &passedTask)
        }
        .onChange(of: likedCount) { _, newValue in
            let delta = newValue - previousLiked
            previousLiked = newValue
            guard !hidden, delta != 0 else { return }
            trigger(delta > 0 ? .up : .down, state: $likedPulse, task: &likedTask)
        }
    }

    private func trigger(_ pulse: Pulse, state: Binding<Pulse>, task: inout Task<Void, Never>?) {
        task?.cancel()
        state.wrappedValue = pulse
        let holdMs = pulse == .up ? 260 : 140
        task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(holdMs))
            guard !Task.isCancelled else { return }
            state.wrappedValue = .idle
        }
    }

    private struct CounterPill: View {
        let icon: String
        let iconWeight: Font.Weight
        let iconColor: Color
        let highlightColor: Color
        let count: Int
        let pulse: Pulse

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 26, weight: iconWeight))
                    .foregroundStyle(iconColor)
                Text("\(count)")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(CueInk.primary)
                    .contentTransition(.numericText(value: Double(count)))
            }
            .padding(.horizontal, 28)
            .frame(minWidth: 128)
            .frame(height: 64)
            .liquidGlass(in: Capsule(), untinted: true)
            .overlay(Capsule().fill(highlightColor.opacity(pulse == .up ? 0.28 : 0)))
            .overlay(Capsule().strokeBorder(highlightColor.opacity(pulse == .up ? 0.95 : 0), lineWidth: 2.5))
            .environment(\.colorScheme, .dark)
            .scaleEffect(pulse == .up ? 1.28 : (pulse == .down ? 0.88 : 1))
            .animation(.spring(response: 0.36, dampingFraction: 0.62), value: pulse)
            .animation(.easeOut(duration: 0.22), value: count)
        }
    }
}
