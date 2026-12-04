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

    func findNext(_ engine: AetherEngine) {
        guard !isDemo, hasPlayed, let video else { return }
        nextUp.searchIfDue(after: meta, video, current: entry, position: position,
                           duration: engine.duration, segments: segments)
    }

    func wantedPrompt(_ engine: AetherEngine) -> Prompt? {
        guard hasPlayed, engine.duration > 0 else { return nil }
        return Prompt.wanted(at: transport.landing ?? position, duration: engine.duration,
                             ended: engine.state == .ended, segments: segments,
                             nextFound: nextUp.found != nil, nextSearching: nextUp.isSearching)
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
                if let next = nextUp.found {
                    promptView.showCard(heading: "Next Episode", detail: next.video.title ?? next.meta.name,
                                        picture: nextUp.picture)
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
            if menu == .buttons { setMenu(.none) }
            transport.seek(to: end)
        case .next: playNext()
        case nil: break
        }
    }

    /// The next episode plays after a moment, unless Back put it away.
    func reachedEnd(_ engine: AetherEngine) {
        guard dismissedPrompt != .next, !isDemo else { return close() }
        // Scrubbed to the very end: its link may still be coming.
        if nextUp.isSearching { return }
        guard nextUp.found != nil else { return close() }
        if shelfOpen || menu == .tracks || transport.isScrubbing {
            endedAt = nil
            updatePrompt(engine)
            return
        }
        let ended = endedAt ?? Date()
        endedAt = ended
        updatePrompt(engine)
        let left = NextUp.countdown - Date().timeIntervalSince(ended)
        guard left > 0 else { return playNext() }
        promptView.setHeading("Next in \(Int(left.rounded(.up)))")
    }

    func playNext() {
        guard let next = nextUp.found else { return }
        play(next, finished: true)
    }

    /// The same player goes on: new link, new window, as a fresh start.
    func play(_ next: PlayLauncher.NextEpisode, finished: Bool) {
        transport.end()
        saveFinal(finished: finished)
        loadTask?.cancel()
        linkSearch?.cancel()
        linkSearch = nil
        refreshTask?.cancel()
        refreshTask = nil
        shelf.searching = false
        episodeTask?.cancel()
        episodeTask = nil
        restWait?.cancel()
        restWait = nil
        segmentsTask?.cancel()
        externalSubtitlesTask?.cancel()
        subtitles.resetTrack()
        dropStills()
        engine?.stop()

        meta = next.meta
        subtitles.delay = 0
        lastSubtitle = nil
        unknownFormats = []
        video = next.video
        entry = next.entry
        links = next.links
        linksFound = Date()
        linksOwn = true
        pickedByHand = false
        resume = next.resume
        resumeFloor = next.resume ?? 0
        tried = [next.entry.rejectionKey]
        hasPlayed = false
        lastDuration = 0
        mountPaused = false
        saving.reset()
        audioPicked = false
        transport.reset()
        watch.reset(clearEarlyEnd: true)
        probe = nil
        segments = nil
        prompt = nil
        dismissedPrompt = nil
        nextUp.reset()
        endedAt = nil

        overlay.setTitle(next.meta.name, episode: next.video.title)
        promptView.alpha = 0
        promptView.takesFocus = false
        setShelf(false)
        setMenu(.none)
        showControls()
        start()
        loadSegments()
    }
}
