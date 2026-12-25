import AetherEngine
import SwiftUI
import UIKit

// Progress, and the player coming in and going.
extension PlayerController {
    /// Transient: a publish would redraw Home behind the player.
    func save(_ engine: AetherEngine) {
        saving.saved()
        progress.updateTransient(
            meta: meta, video: video, streamURL: entry.stream.url,
            position: position, duration: engine.duration,
            signature: entry.stream.signature(addonName: entry.addonName)
        )
    }

    /// Pausing or leaving the app: now, to both.
    func saveAndPush() {
        guard counts, !closed, let engine else { return }
        save(engine)
        progress.requestSyncPush()
    }

    /// Before the engine's teardown, which may take the clock with it.
    @objc func leavingApp() {
        leftAt = position
        saveAndPush()
    }

    /// The engine lets go of its picture in the background, and a link may
    /// expire there, so a return loads again, paused at the spot.
    @objc func wentAway() { away = true }

    @objc func cameBack() {
        guard away, !closed, let engine else { return }
        away = false
        // Silent, because a paused load (`autoplay`) draws no picture, even after a seek.
        mountPaused = !carriesOn && (mountPaused || hasPlayed)
        carriesOn = false
        if mountPaused { engine.volume = 0 }
        transport.dismissed = false
        reload(engine, from: leftAt)
        tick()
    }

    func plays(_ press: TopShelfPress) -> Bool {
        meta.id == press.id && video?.season == press.season && video?.episode == press.episode
    }

    /// What plays was pressed on the Top Shelf: on with it, not paused as a
    /// plain return is (the link may come before or after `cameBack`).
    func carryOn() {
        if away {
            carriesOn = true
        } else if mountPaused {
            mountPaused = false
            engine?.volume = 1
        } else if engine?.state == .paused {
            engine?.play()
        }
    }

    /// Free scrub extractors and cached preview frames on memory pressure.
    @objc func memoryWarning() {
        dropStills()
        engine?.clearResidentPreviewFrames()
        if !transport.isScrubbing { overlay.setPreview(nil) }
        note("memory warning · mem \(Int(PlayerProbe.footprintMB())) MB · subCues \(engine?.subtitleCues.count ?? 0) · cacheMB \(Int((engine?.liveTelemetry?.cachedBytes ?? 0) / 1_048_576))")
    }

    /// Publishes, and `update` pushes. The end counts however little was played;
    /// going on to the next episode is the end, and so is leaving past the
    /// finish point (the credits, the Next Episode card: `finishPoint`).
    func saveFinal(finished: Bool = false) {
        guard let engine, !isDemo, hasPlayed || saving.played > 0 else { return }
        let duration = engine.duration > 0 ? engine.duration : lastDuration
        let past = duration > 0 && position >= WatchProgress.finishPoint(
            duration: duration, outro: segments?.outro?.lowerBound, episode: video != nil)
        let ended = finished || (hasPlayed && engine.state == .ended) || past
        guard ended || saving.counts(hasPlayed: true) else { return }
        progress.update(
            meta: meta, video: video, streamURL: entry.stream.url,
            position: ended ? duration : position, duration: duration,
            signature: entry.stream.signature(addonName: entry.addonName),
            finished: ended
        )
    }

    /// With a picture up, it fades back to the page; the engine stops after.
    func close() {
        guard !closing else { return }
        closing = true
        note("closed at \(Self.clock(engine?.currentTime ?? 0)), played \(Self.clock(saving.played))")
        guard revealed else {
            teardown()
            return onClose()
        }
        UIView.animate(withDuration: Motion.fadeDuration) {
            self.view.alpha = 0
        } completion: { _ in
            self.teardown()
            self.onClose()
        }
    }

    /// The film grows out of the stage's card: its first frame comes in
    /// over the card's picture, in the card (held paused, `filmIn`), then
    /// the card's window grows to the screen, corners easing off (the
    /// opening's zoom), the film playing, its sound rising. The film is laid
    /// out on the whole screen, the card a window onto it (the trailer's
    /// way). All Core Animation in the player's own view: the stage's
    /// SwiftUI lights-down (its card growing as its picture went black, the
    /// film rising out of the black) lagged while the stream started.
    func reveal() {
        guard !revealed, let engine else { return }
        revealed = true
        guard PlayStage.shared.scene != nil else { return rise() }
        arriving = true
        engine.volume = 0
        engine.pause()
        let window = CALayer()
        window.backgroundColor = UIColor.black.cgColor
        window.frame = StagePictureView.startingCard
        window.cornerRadius = Spotlight.cornerRadius
        window.cornerCurve = .continuous
        // A mask is outside the layer tree: `-slowMo`'s window speed
        // doesn't reach it.
        window.speed = view.window?.layer.speed ?? 1
        surface.layer.mask = window
        // A letterboxed film's bars black in the card, not the still.
        surface.backgroundColor = .black
        UIView.animate(withDuration: Self.filmIn, delay: 0, options: .curveEaseInOut) {
            self.surface.alpha = 1
        } completion: { [weak self] _ in
            guard let self, !self.closed, !self.closing else { return }
            engine.play()
            self.soundUp(engine)
            self.grow(window)
        }
    }

    /// The card's window to the screen, on the opening's zoom.
    func grow(_ window: CALayer) {
        let from = window.frame
        let full = surface.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        window.frame = full
        window.cornerRadius = 0
        CATransaction.commit()
        let duration = DetailTransition.pictureSettle
        func animate(_ key: String, _ value: Any) {
            let move = CABasicAnimation(keyPath: key)
            move.fromValue = value
            move.duration = duration
            move.timingFunction = DetailTransition.zoomInCurve
            window.add(move, forKey: key)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.closed, !self.closing else { return }
            self.surface.layer.mask = nil
            self.arrived()
            self.view.backgroundColor = .black
            self.onShown()
        }
        animate("bounds", CGRect(origin: .zero, size: from.size))
        animate("position", CGPoint(x: from.midX, y: from.midY))
        animate("cornerRadius", Spotlight.cornerRadius)
        CATransaction.commit()
    }

    /// The sound comes up with the picture: a ramp a little longer than the
    /// rise, squared so it feels even to the ear.
    func soundUp(_ engine: AetherEngine) {
        let start = CACurrentMediaTime()
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return timer.invalidate() }
                let t = min(1, (CACurrentMediaTime() - start) / Self.soundRise)
                engine.volume = Float(t * t)
                if t >= 1 { timer.invalidate() }
            }
        }
    }

    func rise() {
        UIView.animate(withDuration: Motion.presentDuration, delay: 0, options: .curveEaseOut) {
            self.surface.alpha = 1
        } completion: { [weak self] _ in
            guard let self, !self.closed, !self.closing else { return }
            self.arrived()
            self.view.backgroundColor = .black
            self.onShown()
        }
    }

    /// The film is in: no controls left over from the setup's wake (held
    /// back while arriving, they came up for what was left of it, then went).
    func arrived() {
        transport.expire()
        arriving = false
        arrivedAt = Date()
    }

    /// Runs however the player goes: its own Back, or the system dismissing it
    /// with the press never reaching us.
    func teardown() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        shelf.details.stopRunning()
        subtitles.stop()
        transport.end()
        transport.stop()
        saveFinal()
        loadTask?.cancel()
        linkSearch?.cancel()
        refreshTask?.cancel()
        segmentsTask?.cancel()
        externalSubtitlesTask?.cancel()
        nextUp.reset()
        showTask?.cancel()
        episodeTask?.cancel()
        dropStills()
        engine?.stop()
        Self.isPlaying = false
    }
}
