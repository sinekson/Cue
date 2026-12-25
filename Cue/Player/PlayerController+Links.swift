import AetherEngine
import UIKit

// Links: starting a stream, a link failing or lost, a fresh search.
extension PlayerController {
    func start() {
        guard let engine else { return }
        engine.bind(view: surface)
        guard let raw = entry.stream.url, let url = URL(string: raw) else {
            linkFailed()
            return
        }
        attempt += 1
        let attempt = attempt
        loadStarted = Date()
        let file = entry.stream.behaviorHints?.filename ?? entry.stream.title?.split(separator: "\n").first.map(String.init) ?? ""
        note("link \(attempt) · \(entry.addonName) · \(file.prefix(80))")
        var options = LoadOptions(
            httpHeaders: entry.stream.behaviorHints?.proxyHeaders?.requestHeaders ?? [:],
            matchContentEnabled: view.window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? true,
            confirmAtmos: true
        )
        options.forwardBufferSegments = Self.windowSegments
        options.sessionCacheByteBudget = Self.windowBytes
        options.preserveASSMarkup = true
        // What Apple TV can't send as it is (TrueHD, DTS-HD, …) goes out as
        // lossless PCM, up to 7.1, as Infuse's (the default, E-AC-3 5.1 at
        // 768 kbps, was lossy). Behind a legacy ARC that's stereo; the engine
        // can't tell ARC from eARC. Objects and heights are lost either way:
        // E-AC-3 Atmos is preferred over TrueHD (`preferAtmos`).
        options.audioBridgeMode = .lossless
        let (resume, base) = (resume, options)
        loadTask = Task { [weak self] in
            await self?.learnOriginalLanguage()
            guard !Task.isCancelled, self?.attempt == attempt else { return }
            var options = base
            options.preferredAudioLanguages = self?.trackChoice.audioLanguages ?? []
            options.preferredSubtitleLanguages = self?.trackChoice.subtitleLanguages ?? []
            do {
                let probe = try await engine.load(url: url, startPosition: resume, options: options)
                guard let self, !Task.isCancelled, !self.closed, self.attempt == attempt else {
                    if self?.closed ?? true { engine.stop() }
                    return
                }
                self.note(String(format: "opened in %.1f s · %@ · %@", Date().timeIntervalSince(self.loadStarted),
                                 engine.playbackBackend.rawValue, engine.videoRoute.rawValue))
                self.probe = probe
                await self.restorePicks(engine)
                guard !Task.isCancelled, !self.closed, self.attempt == attempt else {
                    if self.closed { engine.stop() }
                    return
                }
                self.autoSubtitles(engine)
                self.loadExternalSubtitles(engine)
            } catch is CancellationError {
            } catch {
                guard self?.attempt == attempt else { return }
                self?.note("load failed: \(error.localizedDescription)")
                self?.linkFailed()
            }
            // Left mid-load: the load outlives the stop, so stop what it started.
            if self?.closed ?? true { engine.stop() }
        }
    }

    /// The subtitle add-ons' files, each a track of its own, once the link plays:
    /// a slow add-on holds nothing up.
    func loadExternalSubtitles(_ engine: AetherEngine) {
        externalSubtitlesTask?.cancel()
        unknownFormats = []
        let (meta, video, attempt) = (meta, video, attempt)
        externalSubtitlesTask = Task { [weak self] in
            var id = meta.id
            if id.hasPrefix("tmdb:"), let number = Int(id.dropFirst("tmdb:".count)),
               let imdb = await TMDBService.imdbID(tmdbID: number, isMovie: !meta.isSeries) {
                id = imdb
            }
            if id.hasPrefix("tt"), let season = video?.season, let episode = video?.episode {
                id = ShowParts.videoID(id, season: season, episode: episode)
            } else {
                id = video?.id ?? id
            }
            let (found, type) = (id, meta.type)
            let addons = AddonManager.shared?.subtitleAddons.filter { $0.handles(id: found) } ?? []
            await withTaskGroup(of: (String, [StremioAPI.AddonSubtitle]).self) { group in
                for addon in addons {
                    group.addTask {
                        (addon.displayName, (try? await StremioAPI.subtitles(addon: addon, type: type, id: found)) ?? [])
                    }
                }
                for await (name, files) in group {
                    guard let self, !Task.isCancelled, !self.closed, self.attempt == attempt else { return }
                    for file in files {
                        guard let url = URL(string: file.url) else { continue }
                        let track = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: url, name: name, language: file.lang))
                        if !["srt", "ass", "ssa", "vtt", "sup"].contains(url.pathExtension.lowercased()) {
                            self.unknownFormats.insert(track.id)
                        }
                    }
                    // A pick or full subtitles Auto wanted that the file lacked.
                    await self.restorePicks(engine)
                    guard !Task.isCancelled, !self.closed, self.attempt == attempt else { return }
                    if engine.activeSubtitleTrackIndex == nil { self.autoSubtitles(engine) }
                }
            }
        }
    }

    /// Before the first frame, the next link in the add-ons' order, silently;
    /// out of tries or links (or picked by hand), the source list.
    func linkFailed() {
        guard !closed, !hasPlayed, linkSearch == nil else { return }
        if !pickedByHand, Date().timeIntervalSince(linksFound) > Self.linksFreshSeconds {
            searchAgain()
            return
        }
        let links = (linksOwn ? nil : PlayLauncher.shared.links(meta, video)) ?? links
        let next = links.first {
            $0.stream.playsByItself && !tried.contains($0.rejectionKey)
        }
        guard !pickedByHand, tried.count <= Self.maxRetries, let next else {
            note("no link played (\(tried.count) tried): the source list")
            let picker = SourcePicker.shared
            if picker.request?.meta.id == meta.id && picker.request?.video?.id == video?.id {
                picker.failed.formUnion(tried)
                PlayStage.shared.note = .allFailed(tried: tried.count)
                close()
            } else {
                let (meta, video, fromStart) = (meta, video, resume == nil)
                // Open before the player goes, or the stage leaves with it.
                // (No picture: the stage keeps the one it shows.)
                picker.open(meta, video, fromStart: fromStart)
                PlayStage.shared.note = .allFailed(tried: tried.count)
                picker.failed.formUnion(tried)
                close()
            }
            return
        }
        PlayStage.shared.note = .swapping
        tried.append(next.rejectionKey)
        entry = next
        loadTask?.cancel()
        dropStills()
        engine?.stop()
        start()
    }

    /// The list is old, so its links likely are too. Nothing found: on through
    /// the old one.
    func searchAgain() {
        note("links over 5 min old: searching again")
        loadTask?.cancel()
        dropStills()
        engine?.stop()
        let (meta, video, current) = (meta, video, entry)
        linkSearch = Task { [weak self] in
            let found = await PlayLauncher.shared.freshLinks(meta, video)
            guard let self, !Task.isCancelled else { return }
            self.linkSearch = nil
            self.linksFound = Date()
            if !found.isEmpty {
                self.links = Self.sameReleaseFirst(found, as: current)
                self.linksOwn = true
                self.tried = []
            }
            self.linkFailed()
        }
    }

    /// The shelf's Refresh: every add-on asked again, past the caches; what
    /// plays goes on.
    func refreshLinks() {
        refreshTask?.cancel()
        shelf.searching = true
        let (meta, video, id) = (meta, video, UUID())
        refreshID = id
        refreshTask = Task { [weak self] in
            let found = await PlayLauncher.shared.freshLinks(meta, video) { [weak self] fresh, answered in
                guard let self, self.refreshID == id, self.meta.id == meta.id, self.video?.id == video?.id else { return }
                self.takeFresh(fresh, answered: answered)
            }
            guard let self, !Task.isCancelled else { return }
            self.refreshTask = nil
            defer { self.shelf.searching = false }
            guard !found.isEmpty, self.meta.id == meta.id, self.video?.id == video?.id else { return }
            self.links = found
            self.linksOwn = true
            self.linksFound = Date()
            self.tried = []
            self.shelf.foundAt = self.linksFound
            self.shelf.refreshSources()
        }
    }

    /// Refresh's links as the add-ons answer: theirs replace what they gave
    /// before, the rest stay, in the add-ons' order.
    func takeFresh(_ fresh: [StreamEntry], answered: Set<String>) {
        let old = (linksOwn ? nil : PlayLauncher.shared.links(meta, video)) ?? links
        var names: [String] = []
        for name in (old + fresh).map(\.sourceAddonName) where !names.contains(name) { names.append(name) }
        links = names.flatMap { name in
            let new = fresh.filter { $0.sourceAddonName == name }
            return !new.isEmpty || answered.contains(name) ? new : old.filter { $0.sourceAddonName == name }
        }
        linksOwn = true
        shelf.refreshSources()
    }

    /// The same file, freshly signed, then its release, then the add-ons' order.
    static func sameReleaseFirst(_ links: [StreamEntry], as entry: StreamEntry) -> [StreamEntry] {
        let group = entry.stream.behaviorHints?.bingeGroup
        func rank(_ link: StreamEntry) -> Int {
            if link.rejectionKey == entry.rejectionKey { return 0 }
            return group != nil && link.stream.behaviorHints?.bingeGroup == group ? 1 : 2
        }
        return (0...2).flatMap { wanted in links.filter { rank($0) == wanted } }
    }

    /// Past the first frame, the stream gone (`StreamWatch`): the same link
    /// again from here.
    func streamLost(_ engine: AetherEngine) -> Bool {
        guard hasPlayed else { return false }
        var stalled = false
        if case .stalled = engine.playbackPhase { stalled = true }
        let time = engine.currentTime
        switch watch.check(state: engine.state, stalled: stalled, time: time,
                           buffered: engine.bufferedPosition, duration: engine.duration) {
        case .fine:
            return false
        case .ranDry(let at, let ahead):
            note(String(format: "stalled at %@, %.0f s ahead", Self.clock(at), ahead))
            return false
        case .lost(let lost):
            let stuck = Int(StreamWatch.stuckSeconds)
            let why: String
            switch lost {
            case .error: why = engine.errorInfo?.message ?? "an error"
            case .endedEarly(let by): why = "ended \(Self.clock(by)) early"
            case .ranDry: why = "stalled \(stuck) s"
            case .clockStuck: why = "clock stuck \(stuck) s"
            }
            note("stream lost at \(Self.clock(time)): \(why); the same link again")
            recover(engine)
            return true
        }
    }

    /// The same link again from here, then on through the links as at the
    /// start (`linkFailed`). What's on screen stays until it plays.
    func recover(_ engine: AetherEngine) {
        if counts { save(engine) }
        pickedByHand = false
        reload(engine, from: position)
    }

    func reload(_ engine: AetherEngine, from here: Double) {
        linkSearch?.cancel()
        linkSearch = nil
        watch.reset()
        transport.end()
        hasPlayed = false
        audioPicked = false
        resume = here > 0 ? here : nil
        resumeFloor = max(here, 0)
        tried = [entry.rejectionKey]
        loadTask?.cancel()
        subtitles.resetTrack()
        dropStills()
        engine.stop()
        start()
    }
}
