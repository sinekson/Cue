import SwiftUI

// The root's pages: each tab's stack, Details as a layer over Home, the
// trail that keeps Back two presses from where you started, the pages a
// route opens, and deep links.
extension RootView {
    /// Home in its stack, Details a layer over it.
    func homeStackWithLayers(path: Binding<[Route]>, active: Bool) -> some View {
        let tab = AppTab.home
        let layer = detailLayers[tab.rawValue]
        let covered = layer.map { !$0.leaving } ?? false
        return ZStack {
            // Under Details: still in the window and laid out — only not
            // shown and out of the focus engine's way (inactive: its rows
            // hidden, as a tab behind — `.disabled` alone let focus slip
            // onto its first card, and Back landed there).
            homeStack(tab, path: path, active: active && !covered)
                .opacity(covered ? 0 : 1)
                .disabled(covered)
            if let layer {
                let layerPath = detailLayerPath(tab)
                NavigationStack(path: layerPath) {
                    layerRoot(layer.root, tab: tab, path: layerPath, leaving: layer.leaving)
                        // A page the trail moves down here is a new view
                        // (else the old root's state stays on screen).
                        .id(layer.root)
                        .probeScreen(layer.root.probeName) { layer.root.probeDetail }
                        .navigationDestination(for: Route.self) { destination(for: $0, path: layerPath) }
                }
                .id(layer.id)
                .opacity(layer.leaving ? 0 : 1)
                .disabled(layer.leaving)
            }
        }
    }

    /// Opens Details over a home-like tab: on its root, as its layer
    /// (`detailLayers`); deeper (a folder), pushed.
    func openFromHome(_ route: Route, tab: AppTab, path: Binding<[Route]>) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if case .detail(let item) = route, path.wrappedValue.isEmpty {
                detailLayers[tab.rawValue] = DetailLayer(root: .detail(item))
            } else {
                path.wrappedValue.append(route)
            }
        }
    }

    /// The layer's pages, as `trail`: its root counts as the first page,
    /// so a page opened from the second makes that one the root.
    func detailLayerPath(_ tab: AppTab) -> Binding<[Route]> {
        Binding(get: { detailLayers[tab.rawValue]?.path ?? [] }, set: { new in
            guard var layer = detailLayers[tab.rawValue] else { return }
            let old = layer.path
            if let added = new.last, added.isTrailPage, new.count == old.count + 1,
               Array(new.dropLast()) == old, let kept = old.last {
                Self.leave([layer.root] + old.dropLast(), kept: kept, keepStill: false)
                layer.root = kept
                layer.path = [added]
            } else {
                layer.path = new
            }
            detailLayers[tab.rawValue] = layer
        })
    }

    /// The layer's first page: Details, or a browse page the trail left
    /// there; Back from it fades the layer off the page under it.
    @ViewBuilder
    func layerRoot(_ root: Route, tab: AppTab, path: Binding<[Route]>, leaving: Bool) -> some View {
        if case .detail(let item) = root {
            detailView(item, path: path, leaving: leaving) { closeDetailLayer(tab) }
        } else {
            destinationBody(for: root, path: path)
                .environment(\.pageBack) { closeDetailLayer(tab) }
        }
    }

    /// Back from the layer's first page: it fades off the page under it.
    func closeDetailLayer(_ tab: AppTab) {
        guard let id = detailLayers[tab.rawValue]?.id else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        let close = {
            withTransaction(instant) { detailLayers[tab.rawValue]?.leaving = true }
            // As after a pop: focus lands on the page, not the top bar.
            lastHomePopAt = Date()
            TopBar.shared.settle(for: TopBar.settleTime)
        }
        // Hidden by then; taken down once the remote is still (it holds
        // the main thread ~0.3 s: done as the move landed, a press just
        // after it came late). A Details opened meanwhile replaces it.
        let gone = {
            InputHold.whenIdle {
                guard detailLayers[tab.rawValue]?.id == id else { return }
                withTransaction(instant) { detailLayers[tab.rawValue] = nil }
            }
        }
        if case .detail(let item) = detailLayers[tab.rawValue]?.root {
            DetailTransition.shared.closeLayer(itemID: item.id, close: close, gone: gone)
        } else {
            PageFade.shared.fadeOff(close, gone: gone)
        }
    }

    /// Back is never more than two presses from where you started (a
    /// tab's own page): above it only the page on screen and
    /// the one it came from — opening another, the older ones go. (Deep
    /// in Details — a similar title, a voice actor, a genre… — Back took
    /// as many presses home.)
    func trail(_ path: Binding<[Route]>) -> Binding<[Route]> {
        Binding(get: { path.wrappedValue }, set: { new in
            let old = path.wrappedValue
            let pages = old[...]
            guard let added = new.last, added.isTrailPage, new.count == old.count + 1,
                  Array(new.dropLast()) == old, pages.count >= 2, let kept = pages.last else {
                path.wrappedValue = new
                return
            }
            Self.leave(Array(pages.dropLast()), kept: kept, keepStill: true)
            path.wrappedValue = [kept, added]
        })
    }

    /// Pages taken off the trail under the one on screen: gone as if
    /// closed. `kept`, now first above where you started, takes the first
    /// one's still — that page (`keepStill`; a layer's root has none: its
    /// Back fades off the live page).
    static func leave(_ dropped: [Route], kept: Route, keepStill: Bool) {
        PageFade.shared.reroot(kept.fadeKey, from: keepStill ? dropped.first?.fadeKey : nil)
        for route in dropped {
            if case .detail(let item) = route {
                DetailTransition.shared.dropped(itemID: item.id)
            } else {
                PageFade.shared.drop(route.fadeKey)
            }
        }
    }

    func homeStack(_ tab: AppTab, path: Binding<[Route]>, active: Bool) -> some View {
        NavigationStack(path: path) {
            homeRoot(tab, path: path, active: active)
                .onExitCommand {
                    // Handing over to Details: this Back is Details' (it
                    // takes the swap straight back).
                    if modeSwap.handingOver { modeSwap.heldPress = .back; return }
                    // Ignore a Menu that lands right after popping back from
                    // a pushed screen — tvOS sometimes delivers a lingering
                    // second Back, which would take focus to the top bar.
                    if let popped = lastHomePopAt, Date().timeIntervalSince(popped) < Self.popEchoWindow { return }
                    // Focus to the top bar; below the billboard the page goes
                    // up to it on the way (focus never on its buttons).
                    HomeBack.shared.handle { focusTopBar(tab.rawValue) }
                }
                .onChange(of: path.wrappedValue.count) { oldCount, newCount in
                    // Only a pop that lands ON the page matters here.
                    guard newCount < oldCount, newCount == 0 else { return }
                    lastHomePopAt = Date()
                    // Popping all the way back: the top bar not focusable for
                    // a beat, so focus lands on a card, not on it.
                    TopBar.shared.settle(for: TopBar.settleTime)
                }
                .navigationDestination(for: Route.self) { destination(for: $0, path: trail(path)) }
        }
    }

    func homeRoot(_ tab: AppTab, path: Binding<[Route]>, active: Bool) -> some View {
        return HomeView(
            viewModel: homeViewModel,
            active: active,
            onSelect: { openDetail($0) { openFromHome($0, tab: tab, path: path) } },
            // From the billboard (`DetailTransition` already running).
            onSelectFeatured: { openFromHome(Route.detail($0), tab: tab, path: path) },
            onResume: { resume($0) },
            onStartOver: { resume($0, fromBeginning: true) },
            onChooseSource: { playManuallyFromProgress($0) },
            onContentReady: {
                // The rows a beat to take first focus before the top bar can.
                // Only the re-enable: this fires on every reload, and
                // disabling first would take focus off the bar mid-use.
                TopBar.shared.enable(after: 0.8)
            }
        )
        .probeScreen("Home")
    }

    /// Into Details, from anywhere: through black (`DetailTransition`),
    /// pushed under it without a slide.
    func openDetail(_ item: MetaItem, append: @escaping (Route) -> Void) {
        DetailTransition.shared.open(item) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { append(Route.detail(item)) }
        }
    }

    /// Details pushed without the system's slide (a title's zoom brings it in).
    func openInPlace(_ path: Binding<[Route]>) -> (MetaItem) -> Void {
        { item in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { path.wrappedValue.append(Route.detail(item)) }
        }
    }

    func searchRoot(active: Bool, atRoot: Bool, onRebuildSearch: @escaping () -> Void) -> some View {
        SearchView(
            viewModel: searchViewModel,
            active: active,
            atRoot: atRoot,
            onOpenInPlace: { item in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { searchPath.append(Route.detail(item)) }
            },
            onOpenPerson: { id, name in
                browse(.init(kind: .person, id: id, name: name), backdrop: nil, $searchPath)
            },
            onOpenStudio: { id, name in
                browse(.init(kind: .company, id: id, name: name), backdrop: nil, $searchPath)
            },
            onRebuildSearch: onRebuildSearch
        )
        .probeScreen("Search")
    }

    /// Shared navigation destinations. `path` is the binding for whichever
    /// tab's stack is presenting, so nested pushes stay within that tab.
    /// Every pushed screen goes through here, so ONE marker covers all of
    /// them — and a route added later is instrumented the moment it is
    /// reachable, with no second place to remember.
    func destination(for route: Route, path: Binding<[Route]>) -> some View {
        destinationBody(for: route, path: path)
            .environment(\.pageBack) {
                PageFade.shared.back(key: route) {
                    if !path.wrappedValue.isEmpty { path.wrappedValue.removeLast() }
                }
            }
            .probeScreen(route.probeName) { route.probeDetail }
            // The trail moves pages down the stack: each keeps its own view
            // (by place, the page first in line kept the dropped one's).
            .id(route)
    }

    /// A card's Discover: the title's words (`DiscoverModel.like`; only
    /// films or shows where TMDB doesn't know it), pushed on the tab
    /// showing, over its Details where that's up.
    func discoverLike(_ item: MetaItem) {
        let settled = ContinuousClock.now + .seconds(HoldMenu.settle)
        Task { @MainActor in
            var picks: [DiscoverModel.Slot: String] = [.type: item.isSeries ? "shows" : "movies"]
            if let (id, isMovie) = await TMDBService.resolveTMDBID(from: item.id, type: item.type),
               let traits = await TMDBService.traits(tmdbID: id, isMovie: isMovie) {
                picks = DiscoverModel.like(traits, isMovie: isMovie)
            }
            // Picked from the hold menu: in once it's gone (`HoldMenu.settle`).
            try? await Task.sleep(until: settled, clock: .continuous)
            let path: Binding<[Route]>
            switch AppTab(rawValue: selectedTab) {
            case .home:
                path = detailLayers[AppTab.home.rawValue].map { !$0.leaving } == true
                    ? detailLayerPath(.home) : trail($homePath)
            case .search: path = trail($searchPath)
            case .discover: path = trail($discoverPath)
            case .tonight: path = trail($tonightPath)
            default: return
            }
            pushPage(Route.discover(name: item.name,
                                    picks: Dictionary(uniqueKeysWithValues: picks.map { ($0.key.rawValue, $0.value) }),
                                    backdrop: item.background ?? item.poster), path)
        }
    }

    /// A person's, studio's or network's page: its titles start at the
    /// press, the page in once they are (`PagePreparer`).
    func browse(_ subject: DiscoverModel.Subject, backdrop: String?, _ path: Binding<[Route]>) {
        DiscoverModel.open(subject) { pushPage(Route.browse(subject, backdrop: backdrop), path) }
    }

    /// A page (a browse page) in: `PageFade`'s crossfade, no slide.
    func pushPage(_ route: Route, _ path: Binding<[Route]>) {
        PageFade.shared.push(key: route, background: route.pageBackground) { path.wrappedValue.append(route) }
    }

    /// Details, its pages pushed on `path`.
    func detailView(_ item: MetaItem, path: Binding<[Route]>, leaving: Bool = false,
                            onBack: @escaping () -> Void) -> some View {
        DetailView(
            item: item,
            onSelectItem: { openDetail($0) { path.wrappedValue.append($0) } },
            onSelectPerson: { id, name, backdrop in
                browse(.init(kind: .person, id: id, name: name), backdrop: backdrop, path)
            },
            onSelectCompany: { company, backdrop in
                browse(.init(kind: company.isNetwork ? .network : .company, id: company.id, name: company.name),
                       backdrop: backdrop, path)
            },
            onSelectGenre: { genre, isMovie, backdrop in
                pushPage(Route.genre(id: genre.id, name: genre.name, isMovie: isMovie, backdrop: backdrop), path)
            },
            onSelectKeyword: { keyword, isMovie, backdrop in
                pushPage(Route.keyword(id: keyword.id, name: keyword.name, isMovie: isMovie,
                                       backdrop: backdrop), path)
            },
            onReturnToBillboard: onBack,
            takesPrepared: !leaving
        )
    }

    @ViewBuilder
    func destinationBody(for route: Route, path: Binding<[Route]>) -> some View {
        switch route {
        case .detail(let item):
            // Back: `DetailTransition` (the simple exit) — no system slide.
            detailView(item, path: path) {
                DetailTransition.shared.close(itemID: item.id) {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if !path.wrappedValue.isEmpty { path.wrappedValue.removeLast() }
                    }
                }
            }
        case .browse(let subject, let backdrop):
            DiscoverView(DiscoverModel.prepared(subject), backdrop: backdrop, onOpenInPlace: openInPlace(path),
                         onOpenSubject: { browse($0, backdrop: backdrop, path) })
        // Discover, filled in.
        case .genre(let id, let name, let isMovie, let backdrop):
            DiscoverView(DiscoverModel.genre(id: id, name: name, isMovie: isMovie), backdrop: backdrop,
                         onOpenInPlace: openInPlace(path))
        case .keyword(let id, let name, let isMovie, let backdrop):
            DiscoverView(DiscoverModel.keyword(id: id, name: name, isMovie: isMovie), backdrop: backdrop,
                         onOpenInPlace: openInPlace(path))
        case .discover(_, let picks, let backdrop):
            DiscoverView(DiscoverModel(picks: Dictionary(uniqueKeysWithValues: picks.compactMap { key, value in
                DiscoverModel.Slot(rawValue: key).map { ($0, value) }
            }), extras: [:]), backdrop: backdrop, onOpenInPlace: openInPlace(path))
        case .tonightDeck:
            TonightDeckView(
                model: tonightModel,
                active: AppTab(rawValue: selectedTab) == .tonight && tonightPath.last == .tonightDeck,
                pushDetails: { item in
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { tonightPath.append(Route.detail(item)) }
                },
                onDismiss: {
                    if !tonightPath.isEmpty { tonightPath.removeLast() }
                }
            )
            .probeScreen("TonightDeck")
        }
    }

    /// Route an incoming `cue://` / `stremio://` deep link.
    func handleDeepLink(_ url: URL) {
        guard let link = DeepLinkService.parse(url) else { return }
        switch link {
        case .meta(let type, let id):
            // Open the title on the Home tab. DetailView fetches full meta +
            // canonicalizes tmdb→tt from this id.
            let meta = MetaItem(id: id, type: type, name: "")
            selectedTab = 0
            // Defer the push one runloop turn so it lands AFTER the tab switch
            // has rebuilt the Home NavigationStack. Mutating `selectedTab` and
            // the path in the same tick is the documented grey/ghost shape the
            // player cover's own deferral exists to avoid.
            DispatchQueue.main.async { homePath.append(Route.detail(meta)) }
        case .addonInstall(let manifestURL):
            addonPrompt.request(manifestURL, addons: addonManager)
        }
    }
}
