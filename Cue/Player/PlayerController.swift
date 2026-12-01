import os
import AetherEngine
import UIKit

/// The player: AetherEngine's picture under Cue's own controls. Its parts by
/// concern: `+Links` (starting, failover, fresh searches), `+Tracks`,
/// `+Progress` (saving, coming in and going), `+Remote` (presses,
/// scrubbing), `+NextUp` (skip prompts, the next episode), `+Menus` (Audio,
/// Subtitles, the shelf), `+Screen` (the tick, overlay, facts, subtitles,
/// HUD). The views are their own files (`PlayerOverlay`, `PlayerSheet`, …).
final class PlayerController: UIViewController, UIGestureRecognizerDelegate {
    /// What's on disk around the playhead: 2 minutes ahead at most (every
    /// byte fetched is written once; ahead more was mostly thrown away on a
    /// stop or skip), and the budget (the engine keeps it under a quarter of
    /// free space) holds that and what's behind. Seeks and stills inside it
    /// never touch the network.
    static let windowSegments = 30
    static let windowBytes = 6 << 30

    /// Background preloading stands down while a title plays. Set by the
    /// player alone.
    static var isPlaying = false

    static let tickInterval: TimeInterval = 0.2
    /// How far the subtitles' time runs on past the engine's, which it updates
    /// ten times a second. A stall stops it here.
    static let subtitleClockReach: CFTimeInterval = 0.25
    static let subtitleDelayStep = 0.25
    /// Played this long in a session, it counts. Until then nothing is saved,
    /// so a Start Over keeps its old position.
    static let countsAfterSeconds: Double = 30
    /// Worst-case loss if the app dies: periodic saves reach disk this often.
    static let saveInterval: TimeInterval = 10
    /// Links tried silently after the first, then the source list (two in a
    /// row failing usually share a cause; the list beats a third guess).
    static let maxRetries = 1
    /// A failure with a list older than this searches again (the Play cache's age).
    static let linksFreshSeconds: TimeInterval = 5 * 60
    /// No first frame by then: the link counts as failed.
    static let firstFrameSeconds: TimeInterval = 20
    /// Meant to play and getting nowhere this long: the engine's own
    /// reconnecting has had its turn and the link counts as lost.
    static let stuckSeconds: TimeInterval = 20
    /// Less than this ahead of the playhead, a stalled source has run dry.
    static let dryAheadSeconds: Double = 2
    /// An end further than this from the duration is the stream cutting out.
    static let earlyEndSeconds: Double = 30

    /// The episode playing: the player stays open from one to the next.
    var meta: MetaItem
    var video: MetaVideo?
    var resume: Double?
    var links: [StreamEntry]
    var linksFound = Date()
    /// A search of our own replaced the list: the launcher's is the older one.
    var linksOwn = false
    var linkSearch: Task<Void, Never>?
    var refreshTask: Task<Void, Never>?
    var refreshID: UUID?
    let isDemo: Bool
    let progress: ProgressStore
    let settings: PlayerSettings
    let onShown: () -> Void
    let onClose: () -> Void
    let engine: AetherEngine?

    let focusView = PlayerFocusView()
    let surface = AetherPlayerView()
    let subtitleText = SubtitleText()
    let subtitleImage = UIImageView()
    let subtitleTop = SubtitleText()
    /// A line to style by: at the top while Subtitles' list is open.
    let subtitleSample = SubtitleText()
    /// What stays where it is when the controls come up: signs, and lines
    /// asking for the top.
    let fixedSubtitles = UIView()
    var assTrack: AssTrack?
    /// Both kinds of subtitle: they make way as the controls come up.
    let subtitles = UIView()
    var subtitleFloor = PlayerController.subtitleRest
    let overlay: PlayerOverlay
    let audioButton = PlayerButton(icon: "waveform", label: "Audio")
    let subtitleButton = PlayerButton(icon: "captions.bubble", label: "Subtitles")
    let trackList: MenuPanel = {
        let menu = MenuPanel()
        menu.minWidth = 400
        menu.maxWidth = 620
        return menu
    }()
    let shelf = PlayerShelf()
    let promptView = PlayerPrompt()
    let hud = PlaybackHUD()
    /// What happened to this session, newest last: the HUD's history, and
    /// each into the log (`note`).
    var history: [(at: Date, text: String)] = []

    /// The link playing, once failover has moved on from the request's.
    var entry: StreamEntry
    var tried: [String]
    var loadStarted = Date()
    /// Tells a superseded load from the current one.
    var attempt = 0

    var probe: SourceProbe?
    var failure: String?
    var timer: Timer?
    var loadTask: Task<Void, Never>?
    var started = false
    var closed = false

    /// The first frame has played: only then does the clock mean anything.
    var hasPlayed = false
    /// The first frame has come up over the stage. Until then the view is
    /// clear, and all there is to see is the stage.
    var revealed = false
    var closing = false
    /// Time actually played this session, seeks not included.
    var played: Double = 0
    var wasPaused = false
    /// Until then a save would stomp the saved position with the clock's zero.
    var resumeFloor: Double
    var lastSave = Date.distantPast
    var saves = 0
    /// Audio picked by hand, or the Atmos switch made: no automatic audio
    /// pick after it (`preferAtmos`).
    var audioPicked = false
    /// The title's own language (TMDB's, lower case) and its genre, asked once.
    var originalLanguage: String?
    var isAnimation = false
    var originalLearned = false
    /// The clock's last value, and when it last moved.
    var lastClock: Double = 0
    var clockMoved = Date()
    /// Where the picture stopped with the source gone. The engine's clock runs
    /// on, still "playing", over a frozen picture: it can't be believed.
    var dryAt: Double?
    var drySince = Date()
    /// Where a cut-short stream ended: ending there again is the file's real end.
    var earlyEnd: Double?
    var leftAt: Double = 0
    var away = false
    var mountPaused = false
    /// From lights down until the film has risen: no controls (it's held
    /// paused at first), and presses dropped but Back (most are a stray
    /// second Play).
    var arriving = false
    /// The bar's behaviour and the controls' timing, shared with the trailer.
    let transport: PlayerTransport

    /// A swipe only opens something when it's clearly up or down; the rest scrubs.
    static let verticalSwipeRatio: CGFloat = 2
    static let stillWidth = 480
    /// Past what's on disk, a still waits for the target to stop.
    static let stillSettleSeconds: TimeInterval = 0.3
    static let stillRestSeconds: TimeInterval = 0.25

    var panVertical = false
    var previewBusy = false
    /// Stills for what the engine doesn't hold: its own connection to the link,
    /// made at the first such scrub.
    var stills: FrameExtractor?
    var restWait: Task<Void, Never>?
    var exactWanted = false
    var exactStale: OSAllocatedUnfairLock<Bool>?

    /// Its link is looked for this much before it comes up.
    static let nextSearchSeconds: Double = 60
    /// Between the end of the file and the next episode playing by itself.
    static let nextCountdown: TimeInterval = 5
    /// Skip goes this long before what it skips ends: by then there's nothing left to save.
    static let skipGoneSeconds: Double = 3

    enum Prompt: Equatable {
        case skip(String, to: Double)
        case next
    }

    var segments: PlayerSegments?
    var segmentsTask: Task<Void, Never>?
    var prompt: Prompt?
    var dismissedPrompt: Prompt?
    /// The film full screen (`arrived`): prompts wait `promptAfterArrival`
    /// past it (one already in place as the film came in looked odd).
    var arrivedAt: Date?
    static let promptAfterArrival: TimeInterval = 1
    /// When this prompt first showed: a Skip is up on its own
    /// `skipAlone`, then only with the controls, going with them.
    var promptShownAt: Date?
    static let skipAlone: TimeInterval = 5
    var nextUp: PlayLauncher.NextEpisode?
    var nextPicture: UIImage?
    var nextTask: Task<Void, Never>?
    var nextSearched = false
    var endedAt: Date?

    enum Menu { case none, buttons, tracks }

    /// Subtitles' foot above the bottom of the screen: at rest, and clear of
    /// the title and the buttons.
    static let subtitleRest: CGFloat = 90
    static let subtitleTopInset: CGFloat = 60
    static let subtitleClear: CGFloat = 250
    var menu = Menu.none
    weak var lastButton: PlayerButton?
    /// What On turns back on.
    var lastSubtitle: Int?
    var externalSubtitlesTask: Task<Void, Never>?
    /// Seconds a track shows later, for a file out of sync. Until the track or
    /// the episode changes.
    var subtitleDelay: Double = 0
    var subtitleClock: (time: Double, at: CFTimeInterval, shown: Double) = (0, 0, 0)
    var subtitleLink: CADisplayLink?
    /// The next start or end of a cue: the frame that changes what's up.
    var nextSubtitleEdge = Double.infinity
    /// External tracks whose address doesn't say the format.
    var unknownFormats: Set<Int> = []
    var buttons: [PlayerButton] { [subtitleButton, audioButton] }
    var shelfOpen = false
    var controlsShift: CGFloat = 0
    var show: (meta: MetaItem, episodes: [MetaVideo])?
    /// The show's TMDB seasons, for the shelf's pictures (`EpisodePicture`).
    var showExtras: [Int: [Int: TMDBService.EpisodeExtra]] = [:]
    var showTask: Task<Void, Never>?
    /// An episode from the shelf, its link being found.
    var episodeTask: Task<Void, Never>?
    /// Stepped down off the prompt: it stays up, the bar has the remote.
    var promptLeft = false

    init(request: PlaybackRequest, progress: ProgressStore, settings: PlayerSettings,
         onShown: @escaping () -> Void, onClose: @escaping () -> Void) {
        meta = request.meta
        video = request.video
        resume = request.resumePosition
        links = request.allEntries
        isDemo = request.isDemo
        self.progress = progress
        self.settings = settings
        self.onShown = onShown
        self.onClose = onClose
        resumeFloor = request.resumePosition ?? 0
        entry = request.entry
        tried = [request.entry.rejectionKey]
        overlay = PlayerOverlay(title: request.meta.name, episode: request.video?.title)
        transport = PlayerTransport(overlay: overlay)
        do {
            engine = try AetherEngine()
        } catch {
            engine = nil
            failure = error.localizedDescription
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if shelfOpen { return [shelf] }
        switch menu {
        case .none: return [promptView.takesFocus ? promptView : focusView]
        case .buttons: return [lastButton ?? buttons[0]]
        case .tracks: return [trackList]
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // On pictures or glass: dark in both appearances (`CueInk`).
        overrideUserInterfaceStyle = .dark
        surface.alpha = 0
        for sub in [focusView, surface, subtitles, fixedSubtitles, audioButton, subtitleButton, overlay,
                    promptView, trackList, shelf,
                    hud] as [UIView] {
            view.addSubview(sub)
        }

        for sub in [subtitleImage, subtitleText] as [UIView] { subtitles.addSubview(sub) }
        subtitles.isUserInteractionEnabled = false
        fixedSubtitles.addSubview(subtitleTop)
        fixedSubtitles.addSubview(subtitleSample)
        subtitleSample.alpha = 0
        fixedSubtitles.isUserInteractionEnabled = false

        trackList.isHidden = true
        trackList.picked = { [weak self] in self?.setMenu(.none) }
        for button in buttons {
            button.alpha = 0
            button.addTarget(self, action: #selector(buttonPressed), for: .primaryActionTriggered)
        }
        shelf.fill = { [weak self] in
            (self?.shelfEpisodes() ?? [], self?.shelfSources() ?? [])
        }
        shelf.again.action = { [weak self] in self?.refreshLinks() }
        if ProbeGate.isEnabled {
            let mark = PanelTab.mark()
            mark.action = { [weak self, weak mark] in
                guard let self else { return }
                CueLog.mark(from: "in the player at \(Self.clock(self.engine?.currentTime ?? 0))")
                self.history.append((Date(), "marked"))
                mark?.flash("checkmark")
            }
            shelf.mark = mark
        }

        transport.media = self
        transport.canScrub = { [weak self] in self?.hasPlayed ?? false }
        transport.moved = { [weak self] in
            self?.waitForRest()
            self?.loadPreview()
        }
        transport.committed = { [weak self] in self?.resumeFloor = 0 }

        let back = UITapGestureRecognizer(target: self, action: #selector(backPressed))
        back.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(back)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.delegate = self
        view.addGestureRecognizer(pan)

        hud.isHidden = true

        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(leavingApp), name: UIApplication.willResignActiveNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(wentAway), name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(cameBack), name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        focusView.frame = view.bounds
        surface.frame = view.bounds
        overlay.frame = view.bounds
        subtitles.bounds = view.bounds
        subtitles.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        fixedSubtitles.frame = view.bounds
        placeButtons()
        shelf.bounds.size = CGSize(width: view.bounds.width - 160, height: PlayerShelf.height)
        shelf.center = CGPoint(x: view.bounds.midX, y: view.bounds.height - PlayerShelf.margin - PlayerShelf.height / 2)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Self.isPlaying = true
        setNeedsFocusUpdate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        let link = CADisplayLink(target: self, selector: #selector(subtitleFrame))
        link.add(to: .main, forMode: .common)
        subtitleLink = link
        var name = meta.name
        if let season = video?.season, let episode = video?.episode { name += " S\(season):E\(episode)" }
        note("open \(name)" + (resume.map { " from \(Self.clock($0))" } ?? ""))
        start()
        loadSegments()
        loadShow()
    }

    /// One thing that happened to the session: the HUD's history and the log.
    func note(_ text: String) {
        history.append((Date(), text))
        if history.count > 6 { history.removeFirst(history.count - 6) }
        PlayerProbe.event("play", text)
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        teardown()
    }

    var position: Double {
        dryAt ?? max(engine?.currentTime ?? 0, resumeFloor)
    }

    var counts: Bool {
        hasPlayed && played >= Self.countsAfterSeconds && !isDemo
    }

    /// The film's first frame dissolving in over the card's picture.
    nonisolated static let filmIn: Double = 0.35

    nonisolated static let soundRise: Double = 0.8

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let press = presses.first, let engine else { return }
        // Back is `backPressed`'s: here it would bring the controls back up.
        guard press.type != .menu else {
            super.pressesBegan(presses, with: event)
            return
        }
        if arriving { return }
        if press.type == .select, promptView.isFocused {
            promptPressed(engine)
            return
        }
        if shelfOpen {
            switch press.type {
            case .upArrow where shelf.closes:
                promptLeft = true
                showControls()
                setShelf(false)
            case .playPause: engine.togglePlayPause()
            default: super.pressesBegan(presses, with: event)
            }
            return
        }
        if menu != .none {
            showControls()
            switch press.type {
            case .downArrow where menu == .buttons: stepVertically(down: true, engine)
            case .upArrow where menu == .buttons: stepVertically(down: false, engine)
            case .playPause: engine.togglePlayPause()
            default: super.pressesBegan(presses, with: event)
            }
            return
        }
        // With the controls gone a prompt holds no focus: Up or Select brings them up on it.
        // A Skip gone by itself (`skipAlone`) is still there to come back: Up brings them up
        // on it (Select, with nothing seen, pauses as usual).
        let skipAway = promptShownAt != nil && prompt != nil && prompt != dismissedPrompt
        if !overlay.isShown, promptView.alpha > 0 && (press.type == .upArrow || press.type == .select)
            || promptView.alpha == 0 && skipAway && press.type == .upArrow {
            showControls()
            updateOverlay(engine)
            updatePrompt(engine)
            return
        }
        switch press.type {
        case .upArrow: stepVertically(down: false, engine)
        case .downArrow: stepVertically(down: true, engine)
        case .rightArrow where promptView.takesFocus:
            setMenu(.buttons)
        default:
            if transport.press(press.type) { return }
            showControls()
            super.pressesBegan(presses, with: event)
        }
    }

    /// Arriving, an arrow moves no focus either.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        !(arriving && !context.focusHeading.isEmpty)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        transport.endHold(presses)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        transport.endHold(presses)
        super.pressesCancelled(presses, with: event)
    }

    var subtitleDelayText: String? {
        guard subtitleDelay != 0 else { return nil }
        return String(format: "%g s %@", abs(subtitleDelay), subtitleDelay > 0 ? "Later" : "Earlier")
    }

    var subtitleStyleMenu: MenuPanel.Menu {
        MenuPanel.Menu(title: "Style", rows: SubtitleText.choices.map { choice in
            MenuPanel.Row(title: choice.title, detail: choice.name, page: { [unowned self] in subtitleChoiceMenu(choice) })
        })
    }

    static let sampleLines: [SubtitleText.Run] = [
        .init(text: "I didn't think you'd come back.\n", italic: false),
        .init(text: "Neither did I.", italic: true)
    ]

    /// A prompt keeps its claim while the controls are gone, so they come up on it.
    var barHasFocus: Bool {
        menu == .none && !shelfOpen && (promptView.alpha == 0 || promptLeft)
    }
}

/// The engine, for the bar (`PlayerTransport`).
extension PlayerController: TransportMedia {
    var duration: Double { engine?.duration ?? 0 }
    var isPaused: Bool { engine?.state == .paused }
    func play() { engine?.play() }
    func pause() { engine?.pause() }
    func togglePlayPause() { engine?.togglePlayPause() }
    func seek(to seconds: Double) async { await engine?.seek(to: seconds) }
}
