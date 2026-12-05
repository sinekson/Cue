import AetherEngine
import UIKit

// The buttons' menus (Audio, Subtitles) and the shelf (Details, Episodes, Sources).
extension PlayerController {
    /// Bounds and center: its transform is its focus.
    func placeButtons() {
        let size = PlayerButton.size
        let center = view.bounds.height - PlayerPrompt.bottom - size / 2 + controlsShift
        for (index, button) in buttons.reversed().enumerated() {
            button.bounds.size = CGSize(width: size, height: size)
            button.center = CGPoint(x: view.bounds.width - 80 - size / 2 - CGFloat(index) * (size + 20), y: center)
        }
    }

    /// Bar, title and buttons as one, with the shelf.
    func moveControls() {
        let shift = shelfOpen ? -shelf.rise : overlay.isShown ? 0 : PlayerSheet.drop
        guard shift != controlsShift else { return }
        controlsShift = shift
        overlay.setShift(shift)
        UIView.animate(withDuration: Motion.presentDuration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0) {
            self.placeButtons()
            self.promptView.setShift(shift)
        }
    }

    func setShelf(_ open: Bool) {
        if open {
            transport.commit()
            transport.expire()
            if let engine { showFacts(engine) }
            shelf.foundAt = linksFound
            shelf.details.startRunning()
            shelf.move(to: .open)
        } else {
            shelf.details.stopRunning()
        }
        shelfOpen = open
        promptView.takesFocus = false
        focusView.takesFocus = !open && menu == .none
        if let engine {
            updateOverlay(engine)
            updatePrompt(engine)
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    func setMenu(_ new: Menu) {
        if new != .none { transport.commit() }
        // Subtitles first; the button a list opened from only when the list closes.
        if menu == .none { lastButton = nil }
        menu = new
        // Left off Subtitles reaches a prompt.
        promptView.takesFocus = new == .buttons && promptView.alpha > 0
        focusView.takesFocus = new == .none && !shelfOpen
        for button in buttons { button.takesFocus = new == .buttons }
        // Manage Styles closed with the menu: its deletes done, the lines back.
        if new != .tracks { styleMenu.leave() }
        if new != .tracks, !trackList.isHidden {
            UIView.animate(withDuration: Motion.fadeDuration) { self.trackList.alpha = 0 } completion: { _ in
                if self.trackList.alpha == 0 { self.trackList.isHidden = true }
            }
        }
        showControls()
        if let engine { updateOverlay(engine) }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        showSample()
    }

    @objc func buttonPressed(_ button: PlayerButton) {
        guard let engine else { return }
        lastButton = button
        let audio = button === audioButton
        trackList.load { [unowned self] in
            audio ? MenuPanel.Menu(rows: audioRows(engine)) : subtitleMenu(engine)
        }
        // Unfolds out of its bottom right corner, over the buttons. Its alpha
        // lands at 1 at once: tvOS wouldn't focus into it otherwise.
        trackList.layer.anchorPoint = CGPoint(x: 1, y: 1)
        trackList.center = CGPoint(x: view.bounds.width - 80,
                                   y: view.bounds.height - PlayerPrompt.bottom - PlayerButton.size - 24)
        trackList.isHidden = false
        trackList.alpha = 0
        trackList.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        UIView.animate(withDuration: Motion.presentDuration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0) {
            self.trackList.alpha = 1
            self.trackList.transform = .identity
        }
        setMenu(.tracks)
    }

    func loadShow() {
        guard video != nil, !isDemo else { return }
        let meta = meta
        showTask = Task { [weak self] in
            let found = await PlayLauncher.shared.episodes(of: meta)
            guard !Task.isCancelled else { return }
            self?.show = found
            guard let found, TMDBService.hasAPIKey else { return }
            // The playing season and those either side first, then the rest.
            let seasons = Array(Set(found.episodes.map { $0.season ?? 0 })).sorted()
            let playing = self?.video?.season ?? seasons.first ?? 0
            let near = seasons.filter { abs($0 - playing) <= 1 }
            for batch in [near, seasons.filter { !near.contains($0) }] where !batch.isEmpty {
                let (id, type, videos) = (found.meta.id, found.meta.type, found.meta.videos ?? [])
                let extras = await withTaskGroup(of: (Int, [Int: TMDBService.EpisodeExtra]).self) { group in
                    for season in batch {
                        group.addTask { (season, await TMDBService.seasonEpisodes(imdbID: id, type: type,
                                                                                  season: season, videos: videos)) }
                    }
                    var all: [Int: [Int: TMDBService.EpisodeExtra]] = [:]
                    for await (season, found) in group where !found.isEmpty { all[season] = found }
                    return all
                }
                guard !Task.isCancelled else { return }
                self?.showExtras.merge(extras) { old, _ in old }
            }
        }
    }

    /// The stage's picture, as Details passes it: the still, else `backdrop`
    /// (nil: the stage keeps the one it shows, the same episode's).
    func stageArt(_ episode: MetaVideo?, backdrop: String?) -> String? {
        let extra = episode.flatMap { e in e.episode.flatMap { showExtras[e.season ?? 0]?[$0] } }
        return EpisodePicture.pick(extra, seasonKnown: true, thumbnail: nil, backdrop: backdrop)
    }

    func shelfEpisodes() -> [PlayerShelf.Episode] {
        guard let show else { return [] }
        let hideSpoilers = UserDefaults.standard.bool(forKey: DetailHideSpoilers.key)
        return show.episodes.map { episode in
            let saved = progress.progress(for: ProgressStore.key(metaID: show.meta.id, video: episode))
            let playing = episode.id == video?.id
            let watched = saved?.isFinished ?? false
            let started = saved?.isStarted == true
            let state = FixedFocusCardState(
                label: episode.seasonEpisodeCode, fraction: started ? saved?.fraction : nil,
                right: playing ? "Playing" : watched ? "Watched" : started ? saved?.remainingTimeText : nil,
                blurred: hideSpoilers && !watched && !started && !playing)
            return PlayerShelf.Episode(
                item: MetaItem(id: episode.id, type: "episode", name: episode.title ?? episode.seasonEpisodeCode,
                               background: EpisodePicture.pick(episode, extras: showExtras,
                                                               backdrop: show.meta.background)),
                subtitle: nil, state: state, playing: playing
            ) { [weak self] in self?.pickEpisode(episode, of: show.meta) }
        }
    }

    func shelfSources() -> [PlayerShelf.Source] {
        let all = (linksOwn ? nil : PlayLauncher.shared.links(meta, video)) ?? links
        let playable = all.filter { !$0.stream.isTorrent }
        return playable.map { link in
            PlayerShelf.Source(entry: link, addon: link.sourceAddonName, playing: link.rejectionKey == entry.rejectionKey) { [weak self] in
                self?.pickSource(link)
            }
        }
    }

    /// What plays goes on until the new one is ready. No link: the source list.
    func pickEpisode(_ episode: MetaVideo, of show: MetaItem) {
        setShelf(false)
        guard episode.id != video?.id else { return }
        let current = entry
        episodeTask?.cancel()
        episodeTask = Task { [weak self] in
            let ready = await PlayLauncher.shared.ready(episode, of: show, current: current)
            guard let self, !Task.isCancelled else { return }
            self.episodeTask = nil
            if let ready {
                self.play(ready, finished: false)
            } else {
                self.close()
                SourcePicker.shared.open(show, episode, art: self.stageArt(episode, backdrop: show.background))
            }
        }
    }

    /// The same spot on another link.
    func pickSource(_ link: StreamEntry) {
        setShelf(false)
        guard let engine, link.rejectionKey != entry.rejectionKey else { return }
        if counts { save(engine) }
        pickedByHand = true
        entry = link
        reload(engine, from: position)
    }

    func audioRows(_ engine: AetherEngine) -> [MenuPanel.Row] {
        engine.audioTracks.enumerated().map { index, track in
            MenuPanel.Row(title: audioTitle(track), detail: audioDetail(track, among: engine.audioTracks), active: track.id == engine.activeAudioTrackIndex,
                          header: index == 0 ? "Audio Track" : nil) { [weak self] in
                guard let self else { return }
                self.audioPicked = true
                PlaybackMemory.update(self.meta.id) {
                    $0.audioLanguage = AudioLanguageMatch.language(code: track.language, label: track.name)
                }
                Task {
                    try? await engine.selectAudioTrack(index: track.id)
                    self.autoSubtitles(engine, replacing: true)
                }
            }
        }
    }

    func subtitleMenu(_ engine: AetherEngine) -> MenuPanel.Menu {
        let tracks = engine.subtitleTracks
        let active = tracks.first { $0.id == engine.activeSubtitleTrackIndex }
        if let active { lastSubtitle = active.id }
        let language = settings.languageCode
        let next = active ?? tracks.first { $0.id == lastSubtitle }
            ?? tracks.first { AudioLanguageMatch.matches(code: $0.language, label: $0.name, preferred: language) } ?? tracks.first
        var rows: [MenuPanel.Row] = []
        if let next {
            rows.append(MenuPanel.Row(title: "On", active: active != nil) { [weak self] in self?.pickSubtitle(next, engine) })
        }
        rows.append(MenuPanel.Row(title: "Off", active: active == nil) { [weak self] in
            engine.clearSubtitle()
            guard let self else { return }
            PlaybackMemory.update(self.meta.id) { $0.subtitleLanguage = "off" }
        })
        if let next {
            rows.append(MenuPanel.Row(title: "Track", detail: subtitleTitle(next), separated: true, page: { [unowned self] in
                MenuPanel.Menu(rows: subtitleTrackRows(tracks, active: active, engine))
            }))
            rows.append(MenuPanel.Row(title: "Delay", detail: subtitles.delayText ?? "None", page: { [unowned self] in
                subtitleDelayMenu()
            }))
        }
        rows.append(MenuPanel.Row(title: "Style", detail: styleDetail(active),
                                  separated: next == nil, page: { [unowned self] in styleMenu.list() }))
        return MenuPanel.Menu(title: "Subtitles", rows: rows)
    }

    /// What's in the file, then the add-ons', the preferred language first:
    /// they can be hundreds.
    func subtitleTrackRows(_ tracks: [TrackInfo], active: TrackInfo?, _ engine: AetherEngine) -> [MenuPanel.Row] {
        let language = settings.languageCode
        let external = tracks.filter(\.isExternal)
        let preferred = external.filter { AudioLanguageMatch.matches(code: $0.language, label: $0.name, preferred: language) }
        let preferredIDs = Set(preferred.map(\.id))
        let parts = [("Included", tracks.filter { !$0.isExternal }),
                     ("External", preferred + external.filter { !preferredIDs.contains($0.id) })]
            .filter { !$0.1.isEmpty }
        return parts.enumerated().flatMap { part, entry in
            let titles = entry.1.map(subtitleTitle)
            var counts: [String: Int] = [:]
            counts.reserveCapacity(entry.1.count)
            for (index, track) in entry.1.enumerated() {
                counts["\(titles[index])\0\(track.codec)", default: 0] += 1
            }
            return entry.1.enumerated().map { index, track in
                let title = titles[index]
                let alike = (counts["\(title)\0\(track.codec)"] ?? 0) > 1
                return MenuPanel.Row(title: title, detail: subtitleDetail(track, alike: alike), active: track.id == active?.id,
                                     separated: part > 0 && index == 0, header: index == 0 ? entry.0 : nil) { [weak self] in
                    self?.pickSubtitle(track, engine)
                }
            }
        }
    }

    /// The format; the add-on, or the file's own title where the list needs it
    /// to tell two tracks apart ("Full" and "Signs & Songs").
    func subtitleDetail(_ track: TrackInfo, alike: Bool) -> String? {
        var parts = track.isExternal || alike ? fileTitle(track).map { [$0] } ?? [] : []
        if !unknownFormats.contains(track.id) { parts.append(subtitleFormat(track.codec)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A picture track is drawn as its authors drew it: Style can't reach it.
    func styleDetail(_ active: TrackInfo?) -> String {
        if let active, TrackChoice.pictureCodecs.contains(active.codec) {
            return "Not used by \(subtitleFormat(active.codec))"
        }
        if let active, isASSTrack(active), usesFileStyling(active) { return "The File's" }
        let name = SubtitleStyles.shared.current.name
        return active.map(usesFileStyling) == true ? "\(name), the file's colours" : name
    }

    /// Who made a track's subtitles, for remembering its styling: the
    /// add-on for one of theirs, else the link's release group.
    func subtitleSource(_ track: TrackInfo) -> String? {
        if track.isExternal { return "addon:\(track.name)" }
        return entry.facts.group.map { "group:\($0)" }
    }

    func isASSTrack(_ track: TrackInfo) -> Bool {
        track.assHeader != nil || track.codec == "ass" || track.codec == "ssa"
            || (engine?.activeSubtitleTrackIndex == track.id && engine?.sidecarASSHeader != nil)
    }

    func usesFileStyling(_ track: TrackInfo) -> Bool {
        PlaybackMemory.fileStyling(meta.id, source: subtitleSource(track))
            ?? settings.usesFileStyling(isASS: isASSTrack(track))
    }

    /// The Style menu's File's Styling row, for the track on.
    func fileStylingChoice() -> SubtitleStyleMenu.FileStyling? {
        guard let engine, let track = engine.subtitleTracks.first(where: { $0.id == engine.activeSubtitleTrackIndex }) else { return nil }
        let kind: SubtitleStyleMenu.FileStyling.Kind = TrackChoice.pictureCodecs.contains(track.codec) ? .picture
            : isASSTrack(track) ? .ass : .text
        return .init(kind: kind, on: usesFileStyling(track)) { [weak self] on in
            guard let self else { return }
            PlaybackMemory.setFileStyling(meta.id, source: subtitleSource(track), on)
            subtitles.show()
        }
    }

    func subtitleFormat(_ codec: String) -> String {
        switch codec {
        case "subrip", "srt": "SRT"
        case "ass", "ssa": "ASS"
        case "webvtt": "VTT"
        case "mov_text": "Text"
        case "hdmv_pgs_subtitle", "pgssub": "PGS"
        case "dvd_subtitle": "VobSub"
        case "dvb_subtitle": "DVB"
        default: codec.uppercased()
        }
    }

    func subtitleDelayMenu() -> MenuPanel.Menu {
        func row(_ title: String, _ delay: @escaping (Double) -> Double, active: Bool = false, separated: Bool = false) -> MenuPanel.Row {
            MenuPanel.Row(title: title, active: active, separated: separated, stays: true) { [weak self] in
                guard let self else { return }
                subtitles.delay = delay(subtitles.delay)
            }
        }
        return MenuPanel.Menu(title: subtitles.delayText ?? "Delay", rows: [
            row("Earlier") { $0 - SubtitleLayer.delayStep },
            row("Later") { $0 + SubtitleLayer.delayStep },
            row("No Delay", { _ in 0 }, active: subtitles.delay == 0, separated: true)
        ])
    }

    func pickSubtitle(_ track: TrackInfo, _ engine: AetherEngine) {
        subtitles.delay = 0
        engine.selectSubtitleTrack(index: track.id)
        PlaybackMemory.update(meta.id) {
            $0.subtitleLanguage = AudioLanguageMatch.language(code: track.language, label: track.name)
            $0.subtitleForced = TrackChoice.isForced(track)
        }
    }

    /// The sample line up while Subtitles is in use.
    func showSample() {
        subtitles.showSample(menu == .tracks && lastButton === subtitleButton)
    }
}
