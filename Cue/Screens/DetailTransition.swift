import SwiftUI
import AVFoundation
import Combine

/// THE way into Details, from everywhere (billboard, cards, Search, folders,
/// More Like This). Nothing shown before it's final; every move is Core
/// Animation (played by the render server — the main thread can't make it
/// jump), and nothing heavy runs while something moves. STRICT PHASES:
/// A. Move 1 — the page goes into Details' background (the title's bands,
///    `TitleBands`); the card pressed grows into Details' card, the picture
///    in it crossfading in and settling at Details' framing. Starts once
///    the picture is decoded (usually at the press).
/// B. Still — the card alone on the background while everything else is
///    loaded (`DetailPreparer`) and Details is pushed and built under it,
///    until the main thread has been quiet for a few frames.
/// C. Move 2 — the cover fades off as one over Details, which draws the
///    same card and background: only what's new appears (text, badges,
///    buttons, episodes), nothing moves. Focus is on Play from its first
///    frame. (The cover's parts faded one by one — the page under the card
///    showed through it mid-fade: a flicker.)
/// Back: the mirror. Every phase's main-thread hitches go to the LAN log
/// ("details") — `FrameWatch`.
@MainActor
final class DetailTransition {
    static let shared = DetailTransition()

    // The look — tune here (the real durations; no multiplier).
    /// A: the page going into Details' background (it only dimmed before —
    /// scaled too, it fought the picture's zoom: in, out, in).
    static let pageTime: Double = 0.3
    /// A: the window, from the card pressed into Details' card, the
    /// picture settling at Details' framing.
    static let pictureDelay: Double = 0.05
    /// The most the window waits on its picture's faces (`prepareFaces`).
    static let facesWait: Double = 0.25
    static let pictureSettle: Double = 0.55
    /// …the window's picture crossfading in over the card's, quickly: on
    /// the window's quick start a slower fade (0.38 s) left a large
    /// see-through window over the page.
    static let windowFade: Double = 0.15
    /// The info block starting at this much of the zoom's time (its tail
    /// barely moves; 1: at its very end).
    static let revealAt: Double = 0.85
    /// The picture's zoom: the original curve — quick off the mark, a long
    /// settle — a little slower (0.7 s; was 0.5, then 0.6). (Tried: linear —
    /// too abrupt; gentle starts (0.45, 0, 0.15, 1), (0.3, 0.25, 0.15, 1);
    /// ease in-out (0.35, 0, 0.25, 1).)
    static let zoomInCurve = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
    /// B: quiet frames before C (and at most this long).
    static let quietFrames = 2
    static let quietLimit: Double = 1.0
    /// C: the hand-over and the rise.
    static let reveal: Double = 0.28

    /// Back (the simple exit): one dissolve from the press, Details off
    /// the page below as it was at the opening (`backTime`);
    /// the live page takes over from the still once it's drawn — at most
    /// `exitWait` after the press — the still fading off it
    /// (`exitHandOver`) under Details, still mostly there (swapped at the
    /// end, the two differed — the pressed button, the picture's drift —
    /// and it flickered). (Tried: 0.25 s fade + shrink after the rebuild —
    /// delayed, then rushed; the page dimmed and brightening after — two
    /// steps; shrinking — the dimmed page a black border; growing; through
    /// the background picture — two steps.)
    static let exitWait: Double = 0.25
    static let exitHandOver: Double = 0.2
    /// In and Back, every page's (Details' way in is its zoom) — a layer's (over Home, Movies, Series: the page
    /// under it live, never out of the window) and a pushed one's (into
    /// the still of the page below): the tabs' dissolve — the page coming
    /// back there at once, whole, the one going out fading off it, ease
    /// in-out. (Tried: 0.6 s, a soft start and a long settle, and 0.35 s
    /// ease out — slower
    /// than the tabs'; pushed: a crossfade into a still of the page —
    /// billboard to billboard every part showed twice; Details' text out
    /// first; its picture settling to Home's size; through the background
    /// picture, 0.3 + 0.3 s and 0.4 + 0.6 s — not gentle.)
    static let backTime: Double = Motion.fadeDuration
    /// Back from Details, the same from everywhere, nothing moving: one
    /// dissolve into the page below (`detailsBack`), Details' parts — text,
    /// badges, buttons, episodes — on a quicker fade inside it
    /// (`partsBack`), so they're gone before the card and background (its
    /// text crossed the page's mid-fade). (0.25 s for it all was before.)
    static let detailsBack: Double = 0.3
    static let partsBack: Double = 0.18
    /// …into the card it opened from where it shows the same picture
    /// (Home's billboard card, Today's Pick, Tonight's; a dissolve read as
    /// a jump): ONE picture, Details' card shrinking into it, eased in and
    /// out, the background going round it, Details' parts fading in place
    /// (`partsBack`). Only landed (`shrinkFadeAt`) does it fade off, onto
    /// the live card (`shrinkFade`): its text, plates and ratings come in
    /// together. (The billboard's logo and lines, the same as Details',
    /// going along with the card was tried: calmer as one fade.) (The whole page's still
    /// fading over it was before: the picture twice, one standing, one
    /// shrinking, and the logo out in one place and in at another.)
    static let shrinkTime: Double = 0.4
    static let shrinkFadeAt: Double = 0.32
    static let shrinkFade: Double = 0.18
    /// The opening's zoom curve, quick from the start, did most of the
    /// shrink in 0.1 s under the parts' fade: a snap.
    static let shrinkCurve = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
    /// The window's corners straight only at the screen's edges: this much
    /// of the move there (its end into Details, its start on Back).
    static let cornersShare: Double = 0.45
    static let ringAfter: Double = 1.5
    static let giveUp: Double = 8

    static let inOut = CAMediaTimingFunction(name: .easeInEaseOut)
    static let out = CAMediaTimingFunction(name: .easeOut)

    private(set) var busy = false
    private var appeared: String?
    /// The picture each opened page shows (Back brings it over it again).
    private var pictures: [String: String] = [:]
    /// Details pages whose card plays a trailer now.
    private var playing = Set<String>()
    /// Details pages Back shrinks into the card they opened from (Home's
    /// billboard card, Today's Pick), wherever it is then: its window then,
    /// nil when it no longer shows the title.
    private var backInto: [String: () -> Window?] = [:]
    func cardPlays(_ itemID: String, _ shown: Bool) {
        if shown { playing.insert(itemID) } else { playing.remove(itemID) }
    }
    private let overlay = DetailTransitionOverlay()

    func pageAppeared(_ id: String) { appeared = id }


    /// The card Details grows out of, on the screen: the window opens from
    /// `card` to Details' card, the picture inside going from where the
    /// card shows it to Details' framing; a trailer from the card's screen
    /// part to the screen. Home's billboard card knows its picture (it's
    /// Details'); any other card: the picture as Details' card frames it,
    /// scaled to cover the card.
    struct Window {
        var card: CGRect
        var picture: CGRect?
        var screen: CGRect
    }

    static var screen: CGRect { CGRect(origin: .zero, size: StagePictureView.pictureSize) }
    /// Details' picture on screen: a little wider than it (the drift),
    /// stepped closer (`ModeSwap.depthScale`).
    static func detailsPicture(scale: CGFloat? = nil) -> CGRect {
        let scale = scale ?? ModeSwap.depthScale(1)
        let size = CGSize(width: (1920 + 2 * StagePictureView.drift) * scale, height: 1080 * scale)
        return CGRect(x: 960 - size.width / 2, y: 540 - size.height / 2, width: size.width, height: size.height)
    }


    /// `keepsPicture`: Details opens with the picture `item` carries (the
    /// billboard's) — else with TMDB's (`TitlePictures`).
    /// `trailer`: one playing (the billboard's, else a card's handed over —
    /// `StageTrailer.carried`) — it plays on over the picture, never
    /// zooming, into Details' (which takes it, `StageTrailer.adopt`).
    /// `from`: a window grown out of a card showing Details' own picture
    /// (Home's billboard card, Tonight's cards). `back`: the card's window
    /// at Back, for Details as a layer to shrink into.
    /// `fromCard: false`: nothing on screen was pressed (the Top Shelf): it
    /// comes from a little smaller than Details' card.
    func open(_ item: MetaItem, keepsPicture: Bool = false, trailer: AVPlayer? = nil,
              from grown: Window? = nil, fromCard: Bool = true, back: (() -> Window?)? = nil,
              push: @escaping () -> Void) {
        open(item, keepsPicture: keepsPicture, trailer: trailer, from: grown, fromCard: fromCard, back: back,
             push: push, stage: nil)
    }

    /// Returns once a move can start: none running, the app in front (a
    /// link comes before it is, and nothing animates until then; under
    /// `ReopenCover` nothing has to). 3 s at most.
    func free(inFront: Bool = true) async {
        let asked = CACurrentMediaTime()
        while CACurrentMediaTime() - asked < 3,
              busy || PageFade.shared.busy || Self.window == nil
                || (inFront && UIApplication.shared.applicationState != .active) {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Into the stage (Continue Watching's Select, Start Over and Choose
    /// Source): Details' way in, the same moves and the same card on the
    /// same background; once the card has grown, `show` brings the stage up
    /// under the cover (given Details' picture; it waits on what the stage
    /// draws), and the cover fades off over it: the stage's parts appear
    /// where Details' would.
    func openStage(_ item: MetaItem, fromCard: Bool = true, show: @escaping (_ picture: String?) async -> Void) {
        // The row focus is in, at the press: the cover takes focus from it.
        FixedFocusRowsController.keepReturnRows()
        open(item, keepsPicture: false, trailer: nil, from: nil, fromCard: fromCard, back: nil, push: {}, stage: show)
    }

    private func open(_ item: MetaItem, keepsPicture: Bool, trailer: AVPlayer?, from grown: Window?,
                      fromCard: Bool, back: (() -> Window?)?, push: @escaping () -> Void, stage: ((String?) async -> Void)?) {
        guard !busy, !PageFade.shared.busy, let window = Self.window else { return }
        let trailer = trailer ?? StageTrailer.carried(for: item.id)
        // Details' picture is a card (`StagePictureView.detailsCard`): every
        // way in grows into it, from the card pressed (a trailer playing in
        // it: from where it plays).
        let target = StagePictureView.detailsFrame
        // (Not from Home's billboard card: the same picture, nearly the
        // same size and place — a second copy fading in a little off it
        // read as a doubled picture; out of its own card the move is
        // small and as calm.)
        // (No card found: from a little smaller than Details', as a whole.)
        let small = target.insetBy(dx: target.width * 0.025, dy: target.height * 0.025)
        let card = !fromCard ? small
            : grown?.card ?? StageTrailer.carriedFrame(for: item.id) ?? Self.focusedCard(in: window) ?? small
        let carriedFrame = grown == nil ? StageTrailer.carriedFrame(for: item.id) : nil
        if let back {
            backInto[item.id] = back
        } else if stage == nil, fromCard, let cell = UIFocusSystem.focusSystem(for: window)?.focusedItem as? FixedFocusShowcaseCell,
                  cell.spotlight, cell.item?.id == item.id {
            backInto[item.id] = { [weak cell] in cell?.backWindow() }
        }
        busy = true
        if stage == nil { ModeSwap.shared.handingOver = true }
        DetailOpenProbe.pressed()
        DetailPreparer.shared.start(item, keepsPicture: keepsPicture)
        // The screen as it is, in the overlay: what dims and what the picture
        // comes over — so Details can be pushed and BUILT under it at once,
        // during move 1 (the moves are the render server's; the main thread
        // building doesn't touch them).
        let page = window.snapshotView(afterScreenUpdates: false)
        overlay.install(in: window, page: page)
        // Kept: Back dissolves into it at once (`close`).
        if let page, stage == nil { PageFade.shared.keep(page, for: item.id) }
        let watch = FrameWatch()
        // Under the grey (`ReopenCover`) nothing of the moves is seen: over at
        // once, and the page shown whole at the end.
        let unseen = ReopenCover.shared.held
        ReopenCover.shared.stayOnTop()
        let k = unseen ? 0.01 : Self.length
        Task { @MainActor in
            let start = CACurrentMediaTime()
            let ring = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.ringAfter * Self.length))
                if !Task.isCancelled { self.overlay.ring(true) }
            }
            // A. Move 1: the page goes into Details' background at once; the
            // card grows as soon as the picture is decoded. (Not awaited:
            // Details is built meanwhile.)
            watch.begin("move 1")
            var moves: [Task<Void, Never>] = []
            // The stage's bands are a step more vivid than Details'.
            let saturation = stage != nil ? BandsPicture.stageSaturation : nil
            let known = DetailPreparer.shared.peek(item.id)?.picture
            self.overlay.backdrop(TitleBands.shared.cached(known, saturation: saturation))
            // The colours started at the press, beside the picture (after
            // it, they came late).
            let bandsReady = TitleBands.shared.cached(known, saturation: saturation) != nil
            if let known, !bandsReady { Task { await TitleBands.shared.image(for: known, saturation: saturation) } }
            // The page goes with the window's start (going at the press, a
            // picture still loading left the background alone a moment).
            let pageGoes = {
                Self.animate(self.overlay.background.layer, "opacity", from: 0, to: 1, Self.pageTime * k, Self.inOut)
            }
            let url = await DetailPreparer.shared.picture(for: item, within: Self.giveUp)
            let image = url.flatMap(Self.decoded)
            // Its faces, if focus didn't rest long enough to find them: a
            // short wait, so the window frames it as Details will.
            if let url, image != nil {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await StagePictureView.prepareFaces(url) }
                    group.addTask { try? await Task.sleep(for: .seconds(Self.facesWait)) }
                    await group.next()
                    group.cancelAll()
                }
            }
            // Not drawn yet: faded in over the app's when they're in (before
            // the reveal, so Details opens on the same). Never waited on:
            // a press that hung read clunkier than colour coming late.
            let bandsIn = (CACurrentMediaTime() - start) * 1000
            // (In the system log too: Xcode's console on the TV.)
            let bandsLine = String(format: "details bands: %@, %.0f ms after the press",
                                   bandsReady && known == url ? "ready"
                                       : TitleBands.shared.cached(url, saturation: saturation) != nil
                                       ? "drawn at the press" : "late", bandsIn)
            AppProbe.data(bandsLine)
            NSLog("[CueBands] %@", bandsLine)
            if let url, TitleBands.shared.cached(url, saturation: saturation) == nil {
                Task { @MainActor in
                    if let bands = await TitleBands.shared.image(for: url, saturation: saturation), self.busy {
                        self.overlay.backdrop(bands, fade: Motion.fadeDuration)
                    }
                }
            } else if let url, !(bandsReady && known == url) {
                // In before the window starts: the page goes into them.
                self.overlay.backdrop(TitleBands.shared.cached(url, saturation: saturation))
            }
            let wait = Self.pictureDelay * k - (CACurrentMediaTime() - start)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            var zoomEnd: CFTimeInterval?
            if let url, let image {
                if stage == nil { pictures[item.id] = url }
                overlay.picture.image = image
                // Where Details' card shows it, and where the card pressed
                // shows it (Home's billboard card: its own; any other: that
                // framing scaled to cover the card).
                let framed = StagePictureView.cardPicture(in: target, url: url)
                let scale = max(card.width / target.width, card.height / target.height)
                let from = Window(
                    card: card,
                    picture: grown?.picture ?? CGRect(x: card.midX + (framed.minX - target.midX) * scale,
                                                      y: card.midY + (framed.minY - target.midY) * scale,
                                                      width: framed.width * scale, height: framed.height * scale),
                    screen: grown?.screen ?? carriedFrame ?? card)
                zoomEnd = CACurrentMediaTime() + Self.pictureSettle * k
                moves.append(Task {
                    await Self.run {
                        // The window from the card into Details', the
                        // picture crossfading in over the card's.
                        self.overlay.window(from, into: target, picture: framed, player: trailer,
                                            Self.pictureSettle * k, Self.zoomInCurve)
                        Self.animate(self.overlay.pictureFrame.layer, "opacity", from: 0, to: 1,
                                     Self.windowFade * k, Self.out)
                        pageGoes()
                    }
                })
            } else {
                moves.append(Task { await Self.run(pageGoes) })
            }
            // A frame for the moves to be handed over before the main thread
            // gets busy (Details is built during them).
            try? await Task.sleep(for: .milliseconds(20))
            // Under it: the stage instead of Details, drawing the same card.
            if let stage {
                await stage(url)
                // Its first frames drawn before the cover goes.
                try? await Task.sleep(for: .milliseconds(50))
            }
            // Under it: the rest of the data, then Details, pushed and built.
            if stage == nil { await DetailPreparer.shared.ready(item, within: Self.giveUp) }
            if stage == nil {
                ModeSwap.shared.billboardItemID = item.id
                ModeSwap.shared.billboardRatings = nil
                ModeSwap.shared.billboardFacts = nil
                appeared = nil
                DetailOpenProbe.note("push")
                DetailsOpen.shared.depth += 1
                push()
                ModeSwap.shared.handingOver = false
            }
            let built = CACurrentMediaTime()
            while stage == nil, appeared != item.id, CACurrentMediaTime() - built < 1 {
                try? await Task.sleep(for: .milliseconds(10))
            }
            let drawnAt = CACurrentMediaTime()
            // The rest once the picture looks landed — `revealAt` of its zoom
            // (its last bit hardly moves and runs out under the fade) — and
            // Details is ready.
            if let zoomEnd {
                await moves.first?.value
                let at = zoomEnd - Self.pictureSettle * k * (1 - Self.revealAt) - CACurrentMediaTime()
                if at > 0 { try? await Task.sleep(for: .seconds(at)) }
            } else {
                for move in moves { await move.value }
            }
            // B. Only if Details was drawn just now: its first frames.
            watch.begin("still")
            if CACurrentMediaTime() - drawnAt < 0.15 {
                await watch.quiet(frames: Self.quietFrames, within: Self.quietLimit)
            }
            ring.cancel()
            overlay.ring(false)
            // (Dev: `-detailsHold` keeps the cover up a while — to compare it
            // with Details on screenshots.)
            if ProcessInfo.processInfo.arguments.contains("-detailsHold") {
                try? await Task.sleep(for: .seconds(3))
            }
            // C. Hand-over: the cover off as one (Details under it draws the
            // same card on the same background — only its parts appear).
            watch.begin("move 2")
            DetailOpenProbe.note("reveal")
            if stage == nil { Self.refocus() } else { PlayStage.shared.coverGoing = true }
            await Self.run {
                Self.animate(self.overlay.root.layer, "opacity", from: 1, to: 0, Self.reveal * k, Self.inOut)
            }
            watch.end()
            overlay.remove()
            busy = false
            if unseen { ReopenCover.shared.reveal() }
        }
    }

    /// 1 — or 4 with the dev slow motion.
    static var length: Double { slowMotion ? 4 : 1 }
    /// Dev: `-transitionSlowMo` — every move 4× longer (to watch / screenshot).
    static let slowMotion = ProcessInfo.processInfo.arguments.contains("-transitionSlowMo")

    /// Back from Details: Details dissolves into the page below — one
    /// crossfade, from the press, its parts quicker (`detailsBack`).
    func close(itemID: String?, pop: @escaping () -> Void) {
        guard !busy else {
            forget(itemID)
            PageFade.shared.drop(itemID)
            DetailsOpen.shared.depth = max(0, DetailsOpen.shared.depth - 1)
            pop()
            return
        }
        // THE EXIT (from anywhere): every page's Back (`PageFade`), into the
        // still of the page below at the opening; opened from a card that
        // gave its window (Tonight's), Details' card shrinks back into it.
        let cover = cardCover(itemID)
        let shrink = shrinkBack(cover, itemID)
        forget(itemID)
        PageFade.shared.back(key: itemID, under: cover?.view, time: shrink?.time ?? Self.detailsBack,
                             parts: shrink?.parts, underMove: shrink?.move, pop)
        DetailsOpen.shared.depth = max(0, DetailsOpen.shared.depth - 1)
    }

    /// Back from Details as a layer: it fades off the live page under it
    /// (`backTime`); `close` shows the page under it, `gone` removes the
    /// layer once the fade is over.
    func closeLayer(itemID: String, close: @escaping () -> Void, gone: @escaping () -> Void) {
        guard !busy else {
            forget(itemID)
            PageFade.shared.drop(itemID)
            DetailsOpen.shared.depth = max(0, DetailsOpen.shared.depth - 1)
            close()
            gone()
            return
        }
        let cover = cardCover(itemID)
        let shrink = shrinkBack(cover, itemID)
        forget(itemID)
        PageFade.shared.drop(itemID)
        PageFade.shared.fadeOff(under: cover?.view, time: shrink?.time ?? Self.detailsBack,
                                parts: shrink?.parts, underMove: shrink?.move, close, gone: gone)
        DetailsOpen.shared.depth = max(0, DetailsOpen.shared.depth - 1)
    }

    /// Back into the card Details opened from, if it gave its window and
    /// still shows the title (Home's billboard card never pages while
    /// Details is up): `cover` shrinking into it, and Details' parts to
    /// fade over it.
    private func shrinkBack(_ cover: Cover?, _ itemID: String?)
        -> (time: Double, parts: [UIView], move: () -> Void)? {
        guard let cover, let itemID, let into = backInto[itemID]?(),
              let stage = StagePictureView.details(itemID),
              let page = Self.window?.rootViewController?.view else { return nil }
        // The page under the picture, its buttons, its text.
        let foot = StagePictureView.detailsFrame.maxY
        let below = CGRect(x: 0, y: foot, width: Self.screen.width, height: Self.screen.height - foot)
        var parts: [UIView] = []
        if let rows = page.resizableSnapshotView(from: below, afterScreenUpdates: false, withCapInsets: .zero) {
            rows.frame = below
            parts.append(rows)
        }
        if let buttons = stage.still(of: stage.buttons) { parts.append(buttons) }
        if let text = stage.still(of: stage.textView) { parts.append(text) }
        return (Self.shrinkFadeAt + Self.shrinkFade, parts, { Self.shrink(cover, into: into) })
    }

    /// A Details taken off the trail under the page on screen
    /// (`RootView.trail`): as if closed.
    func dropped(itemID: String) {
        forget(itemID)
        PageFade.shared.drop(itemID)
        DetailsOpen.shared.depth = max(0, DetailsOpen.shared.depth - 1)
    }

    private func forget(_ itemID: String?) {
        guard let itemID else { return }
        pictures[itemID] = nil
        playing.remove(itemID)
        backInto[itemID] = nil
    }

    /// Details without its parts: its card on its background.
    @MainActor private final class Cover {
        let view = UIView(frame: DetailTransition.screen)
        let background = UIImageView(frame: DetailTransition.screen)
        let card = UIView(frame: StagePictureView.detailsFrame)
        let picture = UIImageView()
        let shade = UIImageView()
        /// The cards', coming in as it shrinks into one.
        let edge = UIImageView(image: FixedFocusCardEdge.rim)
    }

    /// `cover`'s card into `into`'s card: its picture from Details' framing
    /// to the card's, its shade by its foot, the background going
    /// round it; landed, it fades off onto the card under it.
    private static func shrink(_ cover: Cover, into: Window) {
        let target = StagePictureView.detailsFrame
        let k = length
        let time = shrinkTime * k
        let end = CGRect(origin: .zero, size: into.card.size)
        animate(cover.background.layer, "opacity", from: 1, to: 0, detailsBack * k, inOut)
        move(cover.card.layer, from: target, to: into.card, time, shrinkCurve)
        // Rounded as soon as it leaves the screen's edges.
        animate(cover.card.layer, "cornerRadius", from: 0, to: Spotlight.cornerRadius, time * cornersShare, out)
        move(cover.edge.layer, from: cover.edge.frame, to: end, time, shrinkCurve)
        animate(cover.edge.layer, "opacity", from: 0, to: 1, time, shrinkCurve)
        if let picture = into.picture {
            move(cover.picture.layer, from: cover.picture.frame,
                 to: picture.offsetBy(dx: -into.card.minX, dy: -into.card.minY), time, shrinkCurve)
        }
        move(cover.shade.layer, from: cover.shade.frame,
             to: StageArt.shadeFrame(target, at: into.card).offsetBy(dx: -into.card.minX, dy: -into.card.minY),
             time, shrinkCurve)
        animate(cover.card.layer, "opacity", from: 1, to: 0, shrinkFade * k, inOut, delay: shrinkFadeAt * k)
    }

    /// Back: Details without its parts, drawn as the opening's cover draws
    /// them (the same as Details, to the pixel), under Details' parts,
    /// which fade off it quicker (`partsBack`). Nil (one plain dissolve)
    /// with a trailer on the card (it would turn into the still), its rows
    /// in focus (the card is scrolled up) or no picture.
    private func cardCover(_ itemID: String?) -> Cover? {
        guard let itemID, !playing.contains(itemID), let url = pictures[itemID],
              let image = Self.decoded(url),
              StagePictureView.details(itemID)?.transform.isIdentity != false else { return nil }
        let target = StagePictureView.detailsFrame
        let cover = Cover()
        cover.background.image = TitleBands.shared.cached(url) ?? BackgroundStore.shared.image
        cover.background.backgroundColor = DetailTransitionOverlay.backgroundColour
        cover.view.addSubview(cover.background)
        cover.card.clipsToBounds = true
        cover.card.layer.cornerCurve = .continuous
        cover.picture.image = image
        cover.picture.contentMode = .scaleAspectFill
        cover.picture.clipsToBounds = true
        cover.picture.frame = StagePictureView.cardPicture(in: target, url: url).offsetBy(dx: -target.minX, dy: -target.minY)
        cover.shade.image = StageArt.cardShade(target)
        cover.shade.frame = Self.screen.offsetBy(dx: -target.minX, dy: -target.minY)
        cover.edge.frame = cover.card.bounds
        cover.edge.layer.opacity = 0
        for part in [cover.picture, cover.shade, cover.edge] { cover.card.addSubview(part) }
        cover.view.addSubview(cover.card)
        return cover
    }

    // MARK: Core Animation

    /// The animations added in `body`, until Core Animation says they're
    /// ALL done (a fixed wait cut them short when they began late).
    /// …or until their longest one has ended by the clock, whichever comes
    /// first (a late report never holds the next phase back).
    private static func run(_ body: () -> Void) async {
        collecting = 0
        var resumed = false
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            func finish() {
                guard !resumed else { return }
                resumed = true
                done.resume()
            }
            CATransaction.begin()
            CATransaction.setCompletionBlock { MainActor.assumeIsolated { finish() } }
            body()
            CATransaction.commit()
            // To the render server NOW: otherwise only when the main thread
            // next returns to its run loop — after building Details, the
            // moves began ~0.25 s late.
            CATransaction.flush()
            let longest = collecting ?? 0
            collecting = nil
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(longest + 1.0 / 60))
                finish()
            }
        }
    }
    /// The longest animation added inside a `run` so far.
    private static var collecting: Double?
    private static func note(_ duration: Double) {
        if let longest = collecting { collecting = max(longest, duration) }
    }

    /// From → to, the model value set to the end (it stays there).
    static func animate(_ layer: CALayer, _ path: String, from: CGFloat, to: CGFloat,
                        _ duration: Double, _ curve: CAMediaTimingFunction, delay: Double = 0) {
        let animation = CABasicAnimation(keyPath: path)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = curve
        if delay > 0 {
            animation.beginTime = CACurrentMediaTime() + delay
            animation.fillMode = .backwards
        }
        note(duration + delay)
        set(layer, path, to)
        layer.add(animation, forKey: path)
    }

    /// A layer from one frame (in its superlayer) to another: its size and
    /// place (Core Animation scales a picture's contents with it).
    static func move(_ layer: CALayer, from: CGRect, to: CGRect, _ duration: Double, _ curve: CAMediaTimingFunction) {
        let bounds = CABasicAnimation(keyPath: "bounds")
        bounds.fromValue = CGRect(origin: .zero, size: from.size)
        bounds.toValue = CGRect(origin: .zero, size: to.size)
        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = CGPoint(x: from.midX, y: from.midY)
        position.toValue = CGPoint(x: to.midX, y: to.midY)
        for animation in [bounds, position] {
            animation.duration = duration
            animation.timingFunction = curve
        }
        note(duration)
        place(layer, to)
        layer.add(bounds, forKey: "bounds")
        layer.add(position, forKey: "position")
    }

    static func place(_ layer: CALayer, _ frame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.bounds = CGRect(origin: .zero, size: frame.size)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        CATransaction.commit()
    }

    static func set(_ layer: CALayer, _ path: String, _ value: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: path)
        layer.setValue(value, forKeyPath: path)
        CATransaction.commit()
    }

    static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    /// The picture as Details decodes it (same size: same memory entry).
    private static func decoded(_ url: String) -> UIImage? {
        ImageCache.shared.image(for: RemoteImage.memoryKey(url, maxDimension: PictureSize.screen,
                                                           maxPixels: nil))
    }

    /// The card focused at the press, on the screen at its focused size
    /// (its caption not counted) — what the window grows out of.
    private static func focusedCard(in window: UIWindow) -> CGRect? {
        guard let focused = UIFocusSystem.focusSystem(for: window)?.focusedItem as? UIView else { return nil }
        if let cell = focused as? FixedFocusShowcaseCell { return cell.holdMenu([]).rest ?? cell.screenCard }
        if let cell = focused as? FixedFocusDestinationCell { return cell.holdMenu([]).rest }
        return focused.convert(focused.bounds, to: nil)
    }

    /// Focus onto the page that's now up.
    private static func refocus() {
        if FixedFocusRowsController.focusDetailsButtons() { return }
        window?.rootViewController?.setNeedsFocusUpdate()
        window?.rootViewController?.updateFocusIfNeeded()
    }
}


/// Every page's way in and Back (Details' way in is its zoom): one
/// crossfade, no system slide. In: the page below, as a still, fades off
/// the new one once it's drawn; Back: the page fades into that still at
/// once (the press), the live page below rebuilt under it and taking over
/// as soon as it's drawn (`DetailTransition.exitHandOver`).
@MainActor
final class PageFade {
    static let shared = PageFade()
    private var landing = false
    private let root = UIView()
    /// The page below each open page, as it was at the push (key: the route).
    private var stills: [AnyHashable: UIView] = [:]
    private var order: [AnyHashable] = []
    /// Stills kept at most (~8 MB each).
    private static let kept = 8
    private(set) var busy = false
    /// A pushed page still under its still: its content comes in without
    /// a fade of its own (the still's is the one).
    private(set) var covering = false
    /// The longest a page's cover waits for it (then the page as it is).
    private static let coverWait: Duration = .seconds(4)
    /// The cover fading off the page whole (tried: the dissolve's 0.25 s —
    /// abrupt beside the other transitions).
    private static let handOver: Double = 0.5
    private static let coverOpacity: CGFloat = 0.995

    private init() {
        root.isUserInteractionEnabled = false
        root.frame = DetailTransition.screen
    }

    /// The page below `key`'s page (Details keeps its opening's still).
    func keep(_ still: UIView, for key: AnyHashable) {
        stills[key] = still
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.kept { stills[order.removeFirst()] = nil }
    }

    /// The still kept for `key`, left kept.
    func still(for key: AnyHashable) -> UIView? { stills[key] }

    private func take(_ key: AnyHashable?) -> UIView? {
        guard let key else { return nil }
        order.removeAll { $0 == key }
        return stills.removeValue(forKey: key)
    }

    private func install(in window: UIWindow) {
        if root.superview !== window { window.addSubview(root) }
        window.bringSubviewToFront(root)
    }

    private func add(_ view: UIView) {
        view.frame = root.bounds
        view.isUserInteractionEnabled = false
        view.layer.mask = nil
        view.layer.removeAllAnimations()
        view.layer.opacity = 1
        root.addSubview(view)
    }

    /// In: at the press the new page's background (`background`) fades
    /// in over this page — something moves at once, run by Core Animation while the page is pushed and built
    /// under it; once the page is in (`PagePreparer`: ready, or after its
    /// wait) and drawn, the cover fades off it. The tabs' dissolve both ways
    /// (`backTime`). Without a background: the still of this page fades
    /// off the new one. (Tried: the still fading off once the page was in
    /// — nothing moved for ~0.6 s; pushed only after the data's wait —
    /// ~0.8 s; 0.6 s, after two on-time frames.)
    func push(key: AnyHashable, background: AnyView? = nil, _ push: @escaping () -> Void) {
        // The page below still moving: it lands first (its still is Back's).
        guard !landing else { return }
        // (Taken now: it's handed over only during the press's call.)
        let opening = PagePreparer.shared.takeOpening()
        if FixedFocusRowsController.moving {
            landing = true
            FixedFocusRowsController.land {
                self.landing = false
                self.push(key: key, background: background, opening: opening, push)
            }
            return
        }
        self.push(key: key, background: background, opening: opening, push)
    }

    private func push(key: AnyHashable, background: AnyView?,
                      opening: (page: PreparedPage, deadline: ContinuousClock.Instant)?,
                      _ push: @escaping () -> Void) {
        let instant: () -> Void = {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { push() }
        }
        guard !busy, !DetailTransition.shared.busy, let window = Self.window,
              let still = window.snapshotView(afterScreenUpdates: false) else { instant(); return }
        busy = true
        covering = true
        let k = DetailTransition.length
        let fade = DetailTransition.backTime * k
        install(in: window)
        add(still)
        var cover: UIView = still
        if let background {
            let host = UIHostingController(rootView: background)
            host.view.backgroundColor = .clear
            host.view.frame = root.bounds
            // Faded in a plain view: the hosting view's own opacity
            // darkened the whole screen mid-fade (~25 % at half way — a
            // dip over two identical backgrounds).
            let box = UIView(frame: root.bounds)
            box.isUserInteractionEnabled = false
            box.addSubview(host.view)
            root.addSubview(box)
            host.view.layoutIfNeeded()
            // Never quite opaque: the page under it is drawn meanwhile
            // (wholly covered, it was first drawn as the cover went —
            // the fade's first 0.15 s skipped).
            DetailTransition.animate(box.layer, "opacity", from: 0, to: Self.coverOpacity, fade, DetailTransition.inOut)
            cover = box
        }
        CATransaction.flush()
        let start = ContinuousClock.now
        instant()
        Task { @MainActor in
            if let opening {
                // The background stays until the page is whole: one hand-over
                // (its placeholders showing after it, then its content,
                // flickered; the header first, the titles later, came apart).
                let deadline = cover === still ? opening.deadline : start + Self.coverWait
                while !opening.page.isReady, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            // The content's update drawn (a frame for it, one more drawn).
            let watch = FrameWatch()
            await watch.quiet(frames: opening == nil ? 1 : 2, within: DetailTransition.exitWait)
            watch.end()
            // The background all in first.
            if cover !== still {
                let left = start + .seconds(fade) - ContinuousClock.now
                if left > .zero { try? await Task.sleep(for: left) }
                still.removeFromSuperview()
            }
            // Background into the page: slower, the page settling in.
            let off = cover === still ? fade : Self.handOver * k
            CATransaction.begin()
            DetailTransition.animate(cover.layer, "opacity", from: CGFloat(cover.layer.opacity), to: 0, off, DetailTransition.inOut)
            CATransaction.commit()
            // On screen before the page's own update (its focus going in):
            // committed after it, the fade's first frames were skipped.
            CATransaction.flush()
            covering = false
            try? await Task.sleep(for: .seconds(off))
            cover.removeFromSuperview()
            still.removeFromSuperview()
            keep(still, for: key)
            root.removeFromSuperview()
            busy = false
        }
    }

    /// Back: this page fades into the still of the one below at once; the
    /// live page, rebuilt under both, takes over once it's drawn. Without
    /// a still, the fade waits for the page to be drawn.
    /// `under`: a view between the two (Details' card on its background,
    /// `DetailTransition.cardCover`) fading over `time`, the page's still
    /// quicker (`DetailTransition.partsBack`).
    /// `underMove`: `under` moved instead of faded (Details' card shrinking
    /// into the card it opened from), the page's `parts` alone fading over
    /// it, not its whole still (its picture a second time).
    func back(key: AnyHashable?, under: UIView? = nil, time: Double = DetailTransition.backTime,
              parts: [UIView]? = nil, underMove: (() -> Void)? = nil, _ pop: @escaping () -> Void) {
        let instant: () -> Void = {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { pop() }
        }
        guard !busy, let window = Self.window else { instant(); return }
        busy = true
        let k = DetailTransition.length
        let watch = FrameWatch()
        watch.begin("back")
        let shot = Self.still(parts, of: window)
        let below = take(key)
        install(in: window)
        if let below { add(below) }
        let delay = below == nil ? DetailTransition.exitWait * k : 0
        if let under { add(under) }
        if let shot {
            add(shot)
            CATransaction.begin()
            DetailTransition.animate(shot.layer, "opacity", from: 1, to: 0,
                                     (under == nil ? time : DetailTransition.partsBack) * k, DetailTransition.inOut,
                                     delay: delay)
            if let underMove {
                underMove()
            } else if let under {
                DetailTransition.animate(under.layer, "opacity", from: 1, to: 0, time * k, DetailTransition.inOut,
                                         delay: delay)
            }
            CATransaction.commit()
            CATransaction.flush()
        }
        instant()
        Task { @MainActor in
            let end = CACurrentMediaTime()
                + (time + (below == nil ? DetailTransition.exitWait : 0)) * k
            // The live page drawn (a frame or two after the pop): the still
            // fades off it — swapped at the end, the two differed (the
            // pressed button, a picture's drift) and it flickered…
            await watch.quiet(frames: 2, within: DetailTransition.exitWait)
            if let below {
                CATransaction.begin()
                DetailTransition.animate(below.layer, "opacity", from: 1, to: 0,
                                         DetailTransition.exitHandOver * k, DetailTransition.inOut)
                CATransaction.commit()
            }
            // …and the page's fade done.
            let left = end - CACurrentMediaTime()
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            watch.end()
            shot?.removeFromSuperview()
            under?.removeFromSuperview()
            below?.removeFromSuperview()
            root.removeFromSuperview()
            busy = false
        }
    }

    /// A still no longer needed.
    func drop(_ key: AnyHashable) { _ = take(key) }

    /// `key`'s page now right above `from`'s page's below (the trail moved
    /// on): it takes that still — nil, none.
    func reroot(_ key: AnyHashable, from: AnyHashable?) {
        let still = take(from)
        _ = take(key)
        if let still { keep(still, for: key) }
    }

    /// A layer's Back: a still of the screen over it, `close` (the layer
    /// gone, the page under it shown — it never left the window), the still
    /// fading off it as soon as the close is committed (`backTime`; set
    /// off with the close, the page under it came a frame late — a dip;
    /// waiting for an on-time frame cost up to 0.1 s more).
    /// `under`, `time`, `parts`, `underMove`: as `back`'s.
    func fadeOff(under: UIView? = nil, time: Double = DetailTransition.backTime,
                 parts: [UIView]? = nil, underMove: (() -> Void)? = nil,
                 _ close: @escaping () -> Void, gone: @escaping () -> Void) {
        guard !busy, let window = Self.window,
              let shot = Self.still(parts, of: window)
        else { close(); gone(); return }
        busy = true
        let k = DetailTransition.length
        install(in: window)
        if let under { add(under) }
        add(shot)
        CATransaction.flush()
        close()
        // The next turn of the run loop: the close committed (drawn on the
        // next frame), the fade starting a frame after it.
        Task { @MainActor in
            CATransaction.begin()
            DetailTransition.animate(shot.layer, "opacity", from: 1, to: 0,
                                     (under == nil ? time : DetailTransition.partsBack) * k, DetailTransition.inOut)
            if let underMove {
                underMove()
            } else if let under {
                DetailTransition.animate(under.layer, "opacity", from: 1, to: 0, time * k, DetailTransition.inOut)
            }
            CATransaction.commit()
            try? await Task.sleep(for: .seconds(time * k))
            under?.removeFromSuperview()
            shot.removeFromSuperview()
            root.removeFromSuperview()
            busy = false
            gone()
        }
    }

    /// What fades off: the screen's still, or the parts given.
    private static func still(_ parts: [UIView]?, of window: UIWindow) -> UIView? {
        guard let parts else { return window.rootViewController?.view.snapshotView(afterScreenUpdates: false) }
        let box = UIView(frame: DetailTransition.screen)
        parts.forEach(box.addSubview)
        return box
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }
}

/// Back off a pushed page (`PageFade.back`, set for each route by the
/// navigation; nil at a tab's root).
private struct PageBackKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var pageBack: (() -> Void)? {
        get { self[PageBackKey.self] }
        set { self[PageBackKey.self] = newValue }
    }
}

/// Over everything (on the window, above the app): Details' background
/// over the page, Details' card with its picture and shade exactly as
/// Details draws them, a ring for a long wait.
@MainActor
final class DetailTransitionOverlay {
    let root = UIView()
    /// Details' background (`TitleBands`, else the app's), over the page.
    let background = UIImageView()
    /// The screen, clipped: the cover picture's frame — it fades.
    let pictureFrame = UIView()
    let picture = UIImageView()
    /// The billboard's trailer, going on over the picture (`open(trailer:)`).
    let video = TrailerSurface()
    /// Details' shade over the picture (the cover is Details without its
    /// text — the reveal only adds things).
    let shade = UIImageView()
    /// The cards' edge (Card Outlines) on the window, going with it.
    let edge = UIImageView()
    private let spinner = LoadingSymbol(size: 64)

    init() {
        root.isUserInteractionEnabled = false
        root.frame = DetailTransition.screen
        background.frame = root.bounds
        background.contentMode = .scaleToFill
        background.layer.opacity = 0
        root.addSubview(background)
        pictureFrame.frame = root.bounds
        pictureFrame.clipsToBounds = true
        pictureFrame.backgroundColor = .black
        pictureFrame.layer.opacity = 0
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        pictureFrame.addSubview(picture)
        pictureFrame.addSubview(video)
        shade.contentMode = .scaleToFill
        shade.frame = root.bounds
        pictureFrame.addSubview(shade)
        edge.contentMode = .scaleToFill
        pictureFrame.addSubview(edge)
        placeOpen()
        root.addSubview(pictureFrame)
        spinner.center = CGPoint(x: 960, y: 540)
        root.addSubview(spinner)
    }

    /// The screen as it was at the press (dimmed; Details is built under it).
    private var page: UIView?

    func install(in window: UIWindow, page snapshot: UIView? = nil) {
        if root.superview !== window { window.addSubview(root) }
        window.bringSubviewToFront(root)
        if let snapshot {
            dropPage()
            snapshot.frame = root.bounds
            snapshot.isUserInteractionEnabled = false
            root.insertSubview(snapshot, at: 0)
            page = snapshot
        }
    }

    func dropPage() {
        page?.layer.mask = nil
        page?.removeFromSuperview()
        page = nil
    }

    /// Under the background picture, as `ATVBackground`'s.
    static var backgroundColour: UIColor? {
        BackgroundPicks.Mode.now == .light ? UIColor(white: 0.68, alpha: 1) : UIColor(named: "AppBackground")
    }

    /// Details' background: the title's bands, else the app's (as
    /// `TitleBandsBackground` draws it); `fade`: crossfaded in.
    func backdrop(_ bands: UIImage?, fade: Double = 0) {
        let image = bands ?? BackgroundStore.shared.image
        background.backgroundColor = Self.backgroundColour
        guard fade > 0 else { background.image = image; return }
        let swap = CATransition()
        swap.type = .fade
        swap.duration = fade
        background.layer.add(swap, forKey: "swap")
        background.image = image
    }

    func ring(_ on: Bool) { on ? spinner.startAnimating() : spinner.stopAnimating() }

    /// Details' card (`StagePictureView.detailsCard`): what shows of the
    /// cover, at once.
    private func cardMask(_ target: CGRect) {
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.cornerCurve = .continuous
        DetailTransition.place(mask, target)
        pictureFrame.layer.mask = mask
    }

    /// Out of a card (`DetailTransition.Window`): a window from that card
    /// into Details' (`target`), the cards' corners all the way, the
    /// picture in it from the card's framing to Details' (`picture`), and
    /// Details' shade on it from the start, going with the window (it
    /// came in late, over the move: the picture went bright, then dim —
    /// most cards have a fade already); a trailer from the card's screen
    /// part to the screen.
    func window(_ grown: DetailTransition.Window, into target: CGRect, picture framed: CGRect,
                player: AVPlayer?, _ duration: Double, _ curve: CAMediaTimingFunction) {
        pictureFrame.backgroundColor = .clear
        cardMask(target)
        if let mask = pictureFrame.layer.mask {
            DetailTransition.move(mask, from: grown.card, to: target, duration, curve)
            // Rounded while it grows, straight only as it reaches the
            // screen's edges (easing off from the start, they were gone
            // at once: the curve is quick).
            let corners = CAKeyframeAnimation(keyPath: "cornerRadius")
            corners.values = [Spotlight.cornerRadius, Spotlight.cornerRadius, 0]
            corners.keyTimes = [0, NSNumber(value: 1 - DetailTransition.cornersShare), 1]
            corners.timingFunctions = [DetailTransition.inOut, DetailTransition.inOut]
            corners.duration = duration
            DetailTransition.set(mask, "cornerRadius", 0)
            mask.add(corners, forKey: "cornerRadius")
        }
        DetailTransition.move(picture.layer, from: grown.picture ?? framed, to: framed, duration, curve)
        // The shade drawn for Details' card over the screen: its foot on
        // the window's all the way.
        shade.image = StageArt.cardShade(target)
        let screen = DetailTransition.screen
        let shadeStart = StageArt.shadeFrame(target, at: grown.card)
        DetailTransition.set(shade.layer, "opacity", 1)
        DetailTransition.move(shade.layer, from: shadeStart, to: screen, duration, curve)
        edge.image = FixedFocusCardEdge.rim
        DetailTransition.move(edge.layer, from: grown.card, to: target, duration, curve)
        DetailTransition.animate(edge.layer, "opacity", from: 1, to: 0, duration, curve)
        video.player = player
        video.alpha = player == nil ? 0 : 1
        if player != nil {
            DetailTransition.move(video.layer, from: grown.screen, to: DetailTransition.screen, duration, curve)
        }
    }

    /// The picture at Details' framing (no animation). The video always on
    /// the screen, as on Home (`StagePictureView.Page`): a trailer never zooms.
    func placeOpen() {
        DetailTransition.place(picture.layer, DetailTransition.detailsPicture())
        DetailTransition.place(video.layer, DetailTransition.screen)
    }

    func remove() {
        dropPage()
        root.removeFromSuperview()
        root.layer.removeAllAnimations()
        root.layer.opacity = 1
        background.layer.removeAllAnimations()
        background.layer.opacity = 0
        background.image = nil
        for layer in [pictureFrame.layer, picture.layer, video.layer, edge.layer] { layer.removeAllAnimations() }
        edge.image = nil
        video.player = nil
        video.alpha = 0
        for layer in [picture.layer, shade.layer] { layer.removeAllAnimations(); layer.opacity = 1 }
        pictureFrame.backgroundColor = .black
        pictureFrame.layer.mask = nil
        pictureFrame.layer.opacity = 0
        placeOpen()
        picture.image = nil
        spinner.stopAnimating()
    }
}

/// Main-thread hitches per phase of a transition (LAN log, "details"): a
/// display link counts frames that came later than one refresh. The moves
/// themselves are Core Animation — this shows what the main thread did
/// meanwhile (and B waits on it: `quiet`).
@MainActor
final class FrameWatch {
    private var link: CADisplayLink?
    private var phase: String?
    private var phaseStart: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var frames = 0, late = 0
    private var worst: CFTimeInterval = 0
    private var quietRun = 0
    private final class Target: NSObject {
        weak var watch: FrameWatch?
        @objc func tick(_ link: CADisplayLink) { MainActor.assumeIsolated { watch?.tick(link) } }
    }
    private let target = Target()

    init() {
        target.watch = self
        let link = CADisplayLink(target: target, selector: #selector(Target.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let refresh = max(link.duration, 1.0 / 120)
        if last > 0 {
            let gap = now - last
            frames += 1
            if gap > refresh * 1.5 { late += 1; quietRun = 0 } else { quietRun += 1 }
            worst = max(worst, gap)
        }
        last = now
    }

    func begin(_ name: String) {
        report()
        phase = name
        phaseStart = CACurrentMediaTime()
        frames = 0; late = 0; worst = 0
    }

    /// Until `frames` frames in a row came on time (or `within` passed).
    func quiet(frames count: Int, within: Double) async {
        quietRun = 0
        let deadline = CACurrentMediaTime() + within
        while quietRun < count, CACurrentMediaTime() < deadline {
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    func end() {
        report()
        link?.invalidate()
        link = nil
    }

    private func report() {
        guard let phase else { return }
        PlayerProbe.event("details", String(format: "frames %@: %.0f ms · %d frames · %d late · worst %.0f ms",
                                            phase, (CACurrentMediaTime() - phaseStart) * 1000, frames, late, worst * 1000))
    }
}

/// How many Details pages are up (opened through `DetailTransition`). Its
/// own object: it changes only at a push / pop, not with the animation.
@MainActor
final class DetailsOpen: ObservableObject {
    static let shared = DetailsOpen()
    @Published var depth = 0
}
