import SwiftUI

struct RootView: View {
    @ObservedObject var modeSwap = ModeSwap.shared
    @ObservedObject var sourcePicker = SourcePicker.shared
    @ObservedObject var stage = PlayStage.shared
    @ObservedObject var perf = PerformanceSettingsStore.shared
    @EnvironmentObject var addonManager: AddonManager
    @EnvironmentObject var progressStore: ProgressStore
    @EnvironmentObject var account: NuvioAccountManager
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var watched: WatchedStore
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var collections: CollectionsStore
    @EnvironmentObject var homeCatalogSettings: HomeCatalogSettingsStore
    @EnvironmentObject var playerSettings: PlayerSettingsStore
    @EnvironmentObject var tmdbSettings: TMDBSettingsStore
    @Environment(\.scenePhase) var scenePhase

    // One navigation stack per tab, each keeping its place.
    @State var homePath: [Route] = []
    @State var searchPath: [Route] = []
    @State var discoverPath: [Route] = []
    @State var tonightPath: [Route] = []
    @State var settingsPath: [Route] = []
    /// Details over Home (by tab): a layer over the tab's
    /// stack, not a page in it — the page under it never leaves the window,
    /// so Back is one fade over it as it is (a pushed page's below is taken
    /// out of the window and put back: laid out and drawn again, ~120 ms).
    /// The layer has its own stack for the pages opened from Details.
    @State var detailLayers: [Int: DetailLayer] = [:]

    // Persisted here (not inside HomeView) so switching tabs and coming back
    // doesn't rebuild it and re-trigger the catalog load / loading spinner.
    @StateObject var homeViewModel = HomeViewModel()
    // Persisted here (not inside SearchView) so leaving the Search tab and
    // coming back keeps the query and results instead of clearing them.
    @StateObject var searchViewModel = SearchViewModel()
    @StateObject var tonightModel = TonightModel()
    @State var playback: PlaybackRequest?
    /// A deep-link add-on install waiting for a yes (`AddonInstallPrompt`).
    @StateObject var addonPrompt = AddonInstallPrompt()

    @State var sync: NuvioSyncManager?
    /// First launch, nobody signed in — the welcome screen sits in front of
    /// everything, including the profile gate.
    @State var showWelcome = false
    @State var selectedTab = 0
    /// When Home last popped back from a pushed screen: the stray second
    /// Back tvOS sometimes delivers right after is swallowed (`popEchoWindow`).
    @State var lastHomePopAt: Date?
    /// Tabs opened so far: each stays alive once built (`selectedContent`).
    @State var visitedTabs: Set<Int> = [AppTab.home.rawValue]
    /// Bumped only if tvOS collapses `UISearchController`'s keyboard so the
    /// Search `NavigationStack` can cleanly remount with a fresh keyboard.
    @State var searchHostEpoch = 0
    @ObservedObject var launch = LaunchPreloader.shared

    var body: some View {
        content
            // While the stage is up, nothing under it takes focus — nor
            // under the launch screen.
            .disabled(stage.scene != nil || launch.curtain)
            // THE LAUNCH (docs/LOADING-PLAN.md §4): over everything on a cold
            // start while the closest things get ready; Home is built under
            // it.
            .overlay { LaunchCurtain() }
            .animation(.easeOut(duration: 0.35), value: launch.curtain)
            .task {
                launch.run(home: homeViewModel, addonManager: addonManager, progress: progressStore,
                           homeSettings: homeCatalogSettings, tmdb: tmdbSettings)
            }
            // The welcome screen up: it covers it — no curtain on top (the
            // preload carries on behind). The profile gate is on the curtain.
            .onChange(of: showWelcome) { _, on in if on { launch.skip() } }
            // The way into the player, over everything (`PlayStage`): the
            // player's cover is clear until its first frame, so this stays
            // under it, and holds focus until then. Back cancels; the list
            // plays what's picked.
            .overlay {
                if let scene = stage.scene {
                    PlayStageView(scene: scene, onBack: {
                        PlayLauncher.shared.cancel(clears: false)
                        // A link already loading goes too, or it would come up later.
                        setPlayback(nil)
                        playerClosed()
                    }) { request, place in sources(request, place) }
                    // In: its own fade (`PlayStageView.shownIn`).
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    // (Its going, to the log: a stage left on screen,
                    // faded out but focusable, was suspected of holding
                    // focus after the player, 2026-11-28.)
                    .onAppear { AppProbe.nav("stage up") }
                    .onDisappear { AppProbe.nav("stage gone (its fade off done)") }
                }
            }
            .animation(Motion.fade, value: stage.scene != nil)
            // The stage gone: focus leaves it a moment later (its fade off),
            // and the top bar took it before the rows could (`returnFocus`).
            .onChange(of: stage.scene == nil) { _, gone in
                if gone { TopBar.shared.settle(for: Self.stageSettle) }
                AppProbe.nav(gone ? "stage leaving (fading off)" : "stage scene set")
            }
            .onOpenURL { handleDeepLink($0) }
            .onChange(of: homeCatalogSettings.continueWatchingSortMode) { _, _ in
                ContinueWatching.shared.refresh("order")
            }
            .onAppear {
                FocusTrace.installIfRequested()
                AppWiring.configureServices(stores, play: { meta, video, entry, all, fromStart in
                    play(meta, video, entry, all, fromStart: fromStart)
                }, openDiscover: { discoverLike($0) })
                PlayButton.shared.title = { playTitle($0, sources: $1) }
                PlayButton.shared.progress = { $1 ? playManuallyFromProgress($0) : resume($0) }
                if let request = DevLaunch.playerRequest() { startPlayback(request) }
                if let route = DevLaunch.detailRoute, homePath.isEmpty { homePath.append(route) }
            }
            .task {
                guard sync == nil else { return }
                let nuvio = AppWiring.connect(stores, home: homeViewModel, search: searchViewModel)
                sync = nuvio
                AppProbe.tab = Self.tabName(selectedTab)
                AppProbe.life("root appeared — tab=\(Self.tabName(selectedTab))")
                // Onboarding first on a fresh install; then "Who's watching?"
                // on the launch curtain. Neither over a demo screen.
                let demo = DevLaunch.demoMode
                showWelcome = (DevLaunch.forcesWelcome
                               || OnboardingState.shouldShow(signedIn: account.authState.isSignedIn)) && !demo
                launch.onGateClosed = { picked in afterProfileGate(picked: picked) }
                if showWelcome || demo {
                    launch.noGate()
                } else if TopShelfPresses.shared.pending != nil {
                    openShelfPress()
                } else {
                    launch.showGate(.launch)
                }
                if let tab = DevLaunch.initialTab { selectedTab = tab.rawValue }
                if let route = DevLaunch.browseRoute {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        PageFade.shared.push(key: route, background: route.pageBackground) { homePath.append(route) }
                    }
                }
                DevLaunch.runActions(stores, sync: nuvio, launch: launch)
            }
            // On a fresh install, before the gate: "who's watching" makes no
            // sense before "who are you" — the gate comes after it, when the
            // account has profiles to choose from.
            .fullScreenCover(isPresented: $showWelcome) {
                WelcomeView(account: account, addonManager: addonManager) {
                    OnboardingState.completed = true
                    showWelcome = false
                    launch.showGate(.resume)
                }

            }
            // Returning to the app pulls the latest Continue Watching so changes
            // made on another device show up without a relaunch (local edits
            // already push immediately on every change).
            .onChange(of: scenePhase) { old, phase in
                AppProbe.scene = "\(phase)"
                AppProbe.life("scene → \(phase)")
                // Coming back after hours away: who's watching, again. From
                // the first phase out of the background, so it's there as
                // the app shows.
                if phase == .background { launch.wentAway(); TopShelfPresses.shared.wentAway() }
                if old == .background, phase != .background {
                    launch.cameBack(needed: playback == nil && !showWelcome)
                    // Back in the app: another shape for the background.
                    BackgroundStore.shared.reshape()
                    ReopenCover.shared.cameBack()
                }
                if phase == .active {
                    // Opening the app syncs the whole account (at most
                    // every 2 min; a cycle already running is reused).
                    sync?.syncOnAppOpen(reason: "app opened")
                    // An add-on left as a stub — its manifest fetch answered
                    // during a wake, before the network was really back — has
                    // no catalogs and serves no streams, and NOTHING else
                    // re-fetches manifests until the next launch. That is why a
                    // missing add-on came back only after closing the app.
                    // Same repair the Sources screen already runs, and it does
                    // nothing when there is no stub to fix.
                    if addonManager.addons.contains(where: { $0.enabled && $0.manifest.isPlaceholder }) {
                        Task { _ = await addonManager.resolvePlaceholders() }
                    }
                }
            }
    }

    /// The whole app, or Details alone for `-detailDemo`.
    var content: some View {
        DevLaunch.detailScreen ?? AnyView(mainContent)
    }

    var stores: AppStores {
        AppStores(account: account, addons: addonManager, progress: progressStore, library: library,
                  watched: watched, profiles: profiles, collections: collections,
                  homeSettings: homeCatalogSettings, player: playerSettings, tmdb: tmdbSettings)
    }

    var mainContent: some View {
        tabLayout
        // Settings → Developer → Frame Rate: a window of its own above everything.
        .onChange(of: perf.settings.frameRate, initial: true) { _, mode in FrameRateOverlay.shared.apply(mode) }
        // The app-wide toast (`ToastCenter`).
        .overlay { ToastHost() }
        // Playing: no billboard trailer under it.
        .onChange(of: playback == nil && stage.scene == nil) { _, none in TrailerGate.shared.playerUp = !none }
        .onChange(of: playback == nil) { _, none in
            // Before the cover is presented: the page under it still in view.
            PictureRelease.player(up: !none)
            if none { playerClosed() }
        }
        .onChange(of: launch.gate != nil || showWelcome, initial: true) { _, up in TrailerGate.shared.coverUp = up }
        .fullScreenCover(item: $playback) { request in
            CuePlayer(request: request, progress: progressStore, settings: playerSettings.settings,
                      onShown: { sourcePicker.close() },
                      onClose: { setPlayback(nil) })
                .ignoresSafeArea()
                // Dark in both appearances: SwiftUI's scheme reaches the
                // controller past its own `overrideUserInterfaceStyle`.
                .environment(\.colorScheme, .dark)
                .presentationBackground(.clear)
        }
        .addonInstallPrompt(addonPrompt, addons: addonManager)
    }

    /// The current tab at its own page (nothing pushed, no Details over
    /// it): the top bar is there only then.
    var atTabRoot: Bool {
        switch AppTab(rawValue: selectedTab) {
        case .home: return homePath.isEmpty && detailLayers[AppTab.home.rawValue]?.leaving != false
        case .search: return searchPath.isEmpty
        case .discover: return discoverPath.isEmpty
        case .tonight: return tonightPath.isEmpty
        case .settings: return settingsPath.isEmpty
        case nil: return true
        }
    }

    /// Something of the root's is over the page: the top bar takes no focus.
    var barBlocked: Bool {
        stage.scene != nil || launch.curtain || launch.gate != nil || showWelcome || playback != nil
    }

    /// A Back right after a pop: tvOS sometimes delivers the pop's Back a
    /// second time, within a frame or two — a real second press comes later.
    static let popEchoWindow: TimeInterval = 0.25
    /// The top bar off while the stage goes, so focus returns to the rows.
    static let stageSettle: Double = 0.5

    /// The app's single root: the top navigation floating over full-bleed
    /// content. OVERLAY layout, so the bar just draws over the content.
    var tabLayout: some View {
        ZStack(alignment: .top) {
            selectedContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Tab changes: the new page there at once (`switchTab`).
                // (No `.id(selectedTab)`: it rebuilt each tab on every
                // switch — below 10 fps. Tabs stay alive; `selectedContent`.)
                .animation(nil, value: selectedTab)
                .focusSection()
                // Up that found nothing (a disabled moment, or nothing above
                // in reach): the top bar, as Back would (its focus guide
                // catches the rest).
                .onReceive(NotificationCenter.default.publisher(
                    for: UIFocusSystem.movementDidFailNotification)) { note in
                    guard let ctx = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                            as? UIFocusUpdateContext, ctx.focusHeading.contains(.up),
                          TopBar.shared.focused == nil, atTabRoot, !TopBarLock.shared.locked,
                          !barBlocked else { return }
                    TopBar.shared.focus(selectedTab)
                }

            // The top bar (`TopBar`): UIKit, focus and drawing; on Home,
            // Discover and Upcoming it goes up with the page (`TopBarFollow`).
            // Off a tab's root it's out of the way at once.
            TopBarView(profiles: profiles, profile: profiles.active, selected: selectedTab,
                       hidden: !atTabRoot,
                       blocked: barBlocked,
                       follows: AppTab(rawValue: selectedTab).flatMap {
                           $0 == .home ? "home" : $0 == .discover ? "discover" : nil
                       },
                       onSwitch: { switchTab(to: $0) },
                       onProfile: { launch.showGate(.topBar) })
                // Nothing of it in SwiftUI's way: a hit-testable view over
                // the page keeps SwiftUI's focus from what's under it.
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .task { await TopBar.shared.start() }
        }
        .animation(perf.motionOn
                   ? .spring(response: 0.34, dampingFraction: 0.86)
                   : nil, value: atTabRoot)
        .background(ATVBackground())
    }

    /// The tabs' pages, each in its own NavigationStack. Back on a tab's own
    /// page moves focus to the top bar; a pushed page's Back pops its stack.
    var selectedContent: some View {
        ZStack {
            // EVERY tab stays ALIVE once opened: switching only shows another
            // — instant, and each keeps its place (row, title, a pushed
            // Details, the search typed). Rebuilding the page on every switch
            // dropped below 10 fps.
            ForEach(AppTab.allCases.filter {
                visitedTabs.contains($0.rawValue) || selectedTab == $0.rawValue
            }) { tab in
                let active = selectedTab == tab.rawValue
                tabContent(tab, active: active)
                    // The bar is part of Home's page (it moves with it), so the
                    // billboard is never pushed down. The other tabs get a
                    // SAFE-AREA inset rather than a plain one — see
                    // `topBarClearance`: plain padding cut the page off under
                    // the bar, so scrolled rows hit a black band instead of
                    // sliding under the glass.
                    .safeAreaPadding(.top, tab != .home && tab != .search && (atTabRoot || !active)
                                     ? GlassSidebar.topBarClearance : 0)
                    // Search draws no background of its own: the tab gives it one.
                    .background { if tab == .search { ATVBackground() } }
                    .opacity(active ? 1 : 0)
                    .accessibilityHidden(!active)
                    .zIndex(active ? 1 : 0)
            }
        }
        .onChange(of: selectedTab) { _, tab in
            visitedTabs.insert(tab)
            // Home's pages say for themselves (`HomeUIKitView`).
        }
        // Your Rows' Open in Discover: the tab at its root with that
        // sentence, focus on its name in the bar; a person's, studio's or
        // network's row: its page pushed on the tab, focus on its titles.
        // Your Rows' Add from Discover: the tab at its root, focus on it in the bar.
        .onReceive(DiscoverPins.shared.showDiscover) {
            let discover = AppTab.discover.rawValue
            visitedTabs.insert(discover)
            dropRoutes(discoverPath)
            discoverPath = []
            switchTab(to: discover)
            focusTopBar(discover)
        }
        .onReceive(DiscoverPins.shared.$opening.compactMap { $0 }) { pin in
            let discover = AppTab.discover.rawValue
            visitedTabs.insert(discover)
            dropRoutes(discoverPath)
            discoverPath = []
            switchTab(to: discover)
            guard let subject = pin.subject else { return focusTopBar(discover) }
            DispatchQueue.main.async { DiscoverPins.shared.opening = nil }
            let model = DiscoverModel(picks: pin.slots, extras: [:], subject: subject)
            Task { await model.start() }
            PagePreparer.shared.open(DiscoverModel.key(subject), model) {
                pushPage(Route.browse(subject), $discoverPath)
            }
        }
        .task { await buildTabsAhead() }
    }

    func dropRoutes(_ routes: [Route]) {
        for route in routes {
            if case .detail(let item) = route {
                DetailTransition.shared.dropped(itemID: item.id)
            } else {
                PageFade.shared.drop(route.fadeKey)
            }
        }
    }

    /// The switch: the old page gone and the new one there in the same
    /// frame, no fade, no drift (as Netflix). Not animated: the focus move
    /// carries an animation. (Tried: a crossfade — heavy; the new page
    /// fading in over the old picture — dipped at its end; the billboard's
    /// paging slide — too much; Home drifting in 18 to 72 pt with its
    /// picture's edges carried on, and Search and Settings by a SwiftUI
    /// offset — stuttered.)
    func switchTab(to new: Int) {
        AppProbe.tab = Self.tabName(new)
        // Navigating pulls the account, as NuvioTV (at most every 2 min).
        sync?.syncOnAppOpen(reason: "tab switch")
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { selectedTab = new }
    }

    /// Every tab built, hidden, under the launch's curtain — while it waits
    /// on the network, one at a time — so the first visit is a switch like
    /// any other, not a build. (Built after the lift, 1.5 s apart, each
    /// first layout cost 90–160 ms as you pressed, and Settings arrived
    /// early had its title slide in.) A launch over before they're all in:
    /// the rest 1.5 s apart.
    func buildTabsAhead() async {
        await LaunchPreloader.shared.homeOnScreen()
        for tab in AppTab.topBarOrder where !visitedTabs.contains(tab.rawValue) {
            try? await Task.sleep(for: .milliseconds(LaunchPreloader.shared.curtain ? 300 : 1500))
            guard !Task.isCancelled else { return }
            visitedTabs.insert(tab.rawValue)
        }
    }

    @ViewBuilder
    func tabContent(_ tab: AppTab, active: Bool) -> some View {
        switch tab {
        case .search:
            NavigationStack(path: $searchPath) {
                searchRoot(active: active, atRoot: searchPath.isEmpty) {
                    var instant = Transaction()
                    instant.disablesAnimations = true
                    withTransaction(instant) { searchHostEpoch += 1 }
                }
                    .onExitCommand {
                        // From the scopes or the row: onto the keyboard first.
                        if SearchBack.shared.anchor?.backToKeyboard() == true { return }
                        focusTopBar(AppTab.search.rawValue)
                    }
                    .navigationDestination(for: Route.self) { destination(for: $0, path: trail($searchPath)) }
            }
            .id(searchHostEpoch)
            // Apple's search field and keyboard (UISearchController) ignore
            // the safe-area inset, and sat under the bar — a plain one here,
            // 20 pt more than the other pages' (the field read cramped under it).
            .padding(.top, searchPath.isEmpty ? GlassSidebar.topBarClearance + 20 : 0)
        case .settings:
            NavigationStack(path: $settingsPath) {
                CardSettingsRoot { focusTopBar(tab.rawValue) }
                    .ignoresSafeArea()
                    .probeScreen("Settings")
                    // A title's Details from a list (Watch Progress, Library);
                    // a person's or studio's page (Search History).
                    .environment(\.settingsOpenTitle) { item in
                        switch item.type {
                        case "person", "company":
                            guard let id = SearchViewModel.tmdbID(item) else { return }
                            browse(.init(kind: item.type == "person" ? .person : .company, id: id, name: item.name),
                                   backdrop: nil, $settingsPath)
                        default:
                            openDetail(item) { settingsPath.append($0) }
                        }
                    }
                    .navigationDestination(for: Route.self) { destination(for: $0, path: trail($settingsPath)) }
            }
            .environmentObject(searchViewModel)
        case .home:
            homeStackWithLayers(path: $homePath, active: active)
        case .discover:
            NavigationStack(path: $discoverPath) {
                MadeOnce {
                    DiscoverView(onOpenInPlace: { item in
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { discoverPath.append(Route.detail(item)) }
                    }, onBack: { focusTopBar(tab.rawValue) })
                }
                .equatable()
                .probeScreen("Discover")
                .navigationDestination(for: Route.self) { destination(for: $0, path: trail($discoverPath)) }
            }
        case .tonight:
            NavigationStack(path: $tonightPath) {
                TonightView(
                    model: tonightModel,
                    active: active && tonightPath.isEmpty,
                    onShowDeck: {
                        if tonightPath.last != .tonightDeck {
                            tonightPath.append(.tonightDeck)
                        }
                    },
                    onOpen: { item in
                        DetailTransition.shared.open(item) {
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { tonightPath.append(Route.detail(item)) }
                        }
                    },
                    onBack: { focusTopBar(tab.rawValue) }
                )
                .probeScreen("Tonight")
                .navigationDestination(for: Route.self) { destination(for: $0, path: trail($tonightPath)) }
            }
        }
    }

    /// Tabs by name, for the probe. Numbers in a log are a second thing
    /// to decode while reading a focus bug.
    static func tabName(_ tab: Int) -> String {
        AppTab(rawValue: tab)?.label ?? "Home"
    }

    /// Focus to the top bar on `tab` (Back on a tab's page, the gate
    /// closed from the avatar).
    func focusTopBar(_ tab: Int) {
        TopBar.shared.focus(tab)
    }

    /// The gate gone. A profile picked: focus to Home's billboard (its first
    /// button), the top bar settling first (it would take the first focus).
    /// Closed with Back (opened from the top bar): focus back on the avatar.
    func afterProfileGate(picked: Bool) {
        let goesOn = goOnAfterGate(picked: picked)
        guard picked else {
            focusTopBar(-1)
            return
        }
        TopBar.shared.settle(for: TopBar.settleTime)
        if selectedTab == AppTab.home.rawValue, !goesOn { HomeBack.shared.toBillboard?() }
    }
}

/// A tab's page that takes nothing from its parent but closures, made
/// once: they're new on every run of the app's body, so the page (Upcoming's
/// days, Discover's grid) ran its body again on every tab switch. Its own
/// state still updates it.
private struct MadeOnce<Content: View>: View, Equatable {
    @ViewBuilder let content: () -> Content
    static func == (_: Self, _: Self) -> Bool { true }
    var body: some View { content() }
}
