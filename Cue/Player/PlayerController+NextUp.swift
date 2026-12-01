import AetherEngine
import UIKit

// Skip prompts and the next episode.
extension PlayerController {
    func loadSegments() {
        // A demo too: only read, and the test stream then shows the
        // episode's own Skip prompts.
        let (meta, video) = (meta, video)
        segmentsTask = Task { [weak self] in
            let found = await PlayerSegments.fetch(meta: meta, video: video)
            guard !Task.isCancelled else { return }
            self?.segments = found
        }
    }

    /// Where the next episode comes up: the outro, else two minutes before the end.
    func nextStart(_ engine: AetherEngine) -> Double {
        WatchProgress.finishPoint(duration: engine.duration, outro: segments?.outro?.lowerBound, episode: true)
    }

    func findNext(_ engine: AetherEngine) {
        guard !nextSearched, !isDemo, hasPlayed, let video, engine.duration > 0,
              position >= nextStart(engine) - Self.nextSearchSeconds else { return }
        nextSearched = true
        let (meta, current) = (meta, entry)
        nextTask = Task { [weak self] in
            let next = await PlayLauncher.shared.next(after: meta, video, current: current)
            // The episode's picture as Details shows it (`EpisodePicture`).
            var picture: UIImage?
            if let next, let season = next.video.season, let episode = next.video.episode,
               let address = await EpisodePictures.shared.picture(
                   metaID: next.meta.id, type: next.meta.type, season: season, episode: episode,
                   thumbnail: next.video.thumbnail, backdrop: next.meta.background) {
                picture = await Self.picture(address)
            }
            guard !Task.isCancelled else { return }
            self?.nextUp = next
            self?.nextPicture = picture
            self?.nextTask = nil
        }
    }

    static func picture(_ address: String) async -> UIImage? {
        guard let url = URL(string: address),
              let data = try? await ImageCache.shared.download(url) else { return nil }
        return ImageCache.decodeDownsampled(data)
    }

    func wantedPrompt(_ engine: AetherEngine) -> Prompt? {
        guard hasPlayed, engine.duration > 0 else { return nil }
        let time = transport.landing ?? position
        let gone = time + Self.skipGoneSeconds
        if nextUp != nil, engine.state == .ended || time >= nextStart(engine) { return .next }
        if let recap = segments?.recap, recap.contains(time), recap.contains(gone) { return .skip("Skip Recap", to: recap.upperBound) }
        if let intro = segments?.intro, intro.contains(time), intro.contains(gone) { return .skip("Skip Intro", to: intro.upperBound) }
        if nextUp == nil, nextTask == nil, let outro = segments?.outro, outro.contains(time), outro.contains(gone) {
            return .skip("Skip Credits", to: outro.upperBound)
        }
        return nil
    }

    func updatePrompt(_ engine: AetherEngine) {
        let wanted = wantedPrompt(engine)
        if wanted != prompt {
            prompt = wanted
            promptShownAt = nil
            promptLeft = false
            switch wanted {
            case .skip(let label, let end):
                promptView.showPill(label, detail: "Ends at \(PlayerOverlay.clock(end))")
            case .next:
                if let nextUp {
                    promptView.showCard(heading: "Next Episode", detail: nextUp.video.title ?? nextUp.meta.name,
                                        picture: nextPicture)
                }
            case nil: break
            }
        }
        // Scrubbing or paused, Select keeps its usual job, so no prompt.
        let busy = shelfOpen || menu == .tracks || transport.isScrubbing || engine.state == .paused
        let settled = arrivedAt.map { Date().timeIntervalSince($0) >= Self.promptAfterArrival } ?? false
        var shown = wanted != nil && wanted != dismissedPrompt && !busy && settled
        if shown, case .skip = wanted, !overlay.isShown, let at = promptShownAt,
           Date().timeIntervalSince(at) >= Self.skipAlone {
            shown = false
        }
        if shown, promptShownAt == nil { promptShownAt = Date() }
        let alpha: CGFloat = shown ? 1 : 0
        overlay.setPromptUp(shown)
        if promptView.alpha != alpha {
            UIView.animate(withDuration: Motion.fadeDuration) { self.promptView.alpha = alpha }
        }
        // Scrubbing is being on the bar; with the controls gone, nothing holds focus there.
        if transport.isScrubbing { promptLeft = true } else if !overlay.isShown { promptLeft = false }
        let focused = shown && overlay.isShown && (menu == .buttons || (menu == .none && !shelfOpen && !promptLeft))
        guard focused != promptView.takesFocus else { return }
        promptView.takesFocus = focused
        focusView.takesFocus = !focused && menu == .none && !shelfOpen
        overlay.setBarFocused(barHasFocus)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    func promptPressed(_ engine: AetherEngine) {
        switch prompt {
        case .skip(_, let end):
            transport.seek(to: end)
        case .next: playNext()
        case nil: break
        }
    }

    /// The next episode plays after a moment, unless Back put it away.
    func reachedEnd(_ engine: AetherEngine) {
        guard dismissedPrompt != .next, !isDemo else { return close() }
        // Scrubbed to the very end: its link may still be coming.
        if nextTask != nil { return }
        guard nextUp != nil else { return close() }
        let ended = endedAt ?? Date()
        endedAt = ended
        updatePrompt(engine)
        let left = Self.nextCountdown - Date().timeIntervalSince(ended)
        guard left > 0 else { return playNext() }
        promptView.setHeading("Next in \(Int(left.rounded(.up)))")
    }

    func playNext() {
        guard let next = nextUp else { return }
        play(next, finished: true)
    }

    /// The same player goes on: new link, new window, as a fresh start.
    func play(_ next: PlayLauncher.NextEpisode, finished: Bool) {
        transport.end()
        saveFinal(finished: finished)
        loadTask?.cancel()
        segmentsTask?.cancel()
        externalSubtitlesTask?.cancel()
        dropStills()
        engine?.stop()

        meta = next.meta
        subtitleDelay = 0
        video = next.video
        entry = next.entry
        links = next.links
        linksFound = Date()
        linksOwn = false
        resume = next.resume
        resumeFloor = next.resume ?? 0
        tried = [next.entry.rejectionKey]
        hasPlayed = false
        played = 0
        wasPaused = false
        lastSave = .distantPast
        saves = 0
        audioPicked = false
        transport.reset()
        watch.reset()
        probe = nil
        segments = nil
        prompt = nil
        dismissedPrompt = nil
        nextUp = nil
        nextPicture = nil
        nextSearched = false
        endedAt = nil

        overlay.setTitle(next.meta.name, episode: next.video.title)
        promptView.alpha = 0
        promptView.takesFocus = false
        nextTask?.cancel()
        nextTask = nil
        setShelf(false)
        setMenu(.none)
        showControls()
        start()
        loadSegments()
    }
}
