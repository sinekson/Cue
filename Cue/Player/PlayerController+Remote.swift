import os
import AetherEngine
import UIKit

// The remote: presses, Back, scrubbing and its stills.
extension PlayerController {
    /// A press, or a swipe off the buttons or a prompt. Down: off them to the
    /// bar, then the shelf. Up: to a prompt on screen, else the buttons; off
    /// either the controls go (Right is the way from a prompt to the buttons).
    /// With the controls gone, either brings them back and does nothing else.
    func stepVertically(down: Bool, _ engine: AetherEngine) {
        guard transport.scan == nil, hasPlayed else { return }
        if menu == .buttons {
            if down { promptLeft = true }
            setMenu(.none)
            if !down { hideControls() }
            return
        }
        if !down && promptView.takesFocus {
            hideControls()
            return updatePrompt(engine)
        }
        let toBar = down && promptView.takesFocus
        let toPrompt = !down && promptView.alpha > 0 && !promptView.takesFocus
        guard toBar || toPrompt else {
            if overlay.isShown { return down ? setShelf(true) : setMenu(.buttons) }
            promptLeft = true
            showControls()
            updateOverlay(engine)
            return updatePrompt(engine)
        }
        showControls()
        promptLeft = down
        updateOverlay(engine)
        updatePrompt(engine)
    }

    /// A recognizer, not `pressesBegan`: with a button or list focused, the
    /// system takes Back first and dismisses the player.
    @objc func backPressed() {
        guard !shelfOpen else {
            transport.dismiss()
            return setShelf(false)
        }
        switch menu {
        case .tracks:
            if !trackList.back() { setMenu(.buttons) }
            return
        case .buttons:
            setMenu(.none)
            return hideControls()
        case .none: break
        }
        if transport.back() {
            return
        } else if hasPlayed, overlay.isShown {
            hideControls()
        } else if transport.inBackGrace {
            return
        } else if promptView.alpha > 0, let prompt {
            dismissedPrompt = prompt
            if let engine { updatePrompt(engine) }
        } else {
            close()
        }
    }

    func showControls() { transport.wake() }

    func hideControls() {
        transport.dismiss()
        if let engine { updateOverlay(engine) }
    }

    func dropStills() {
        let old = stills
        stills = nil
        Task { await old?.shutdown() }
    }

    /// One still at a time, always for the latest target. What the engine holds
    /// comes first: the disk window, then its sparse stills across the title.
    /// Moving takes the nearest keyframe, one frame to decode. An exact still
    /// decodes from there to the frame, too much for a 4K file on every move,
    /// so it waits for a rest and is dropped as soon as the target moves.
    func loadPreview(exact: Bool = false) {
        guard let engine, let target = transport.target, !previewBusy else { return }
        previewBusy = true
        if exact { exactWanted = false }
        let stale = OSAllocatedUnfairLock(initialState: false)
        exactStale = exact ? stale : nil
        Task { [weak self] in
            guard let self else { return }
            let held = await engine.scrubPreviewFrame(atSeconds: target, refined: exact,
                                                      maxWidth: Self.stillWidth) { stale.withLock { $0 } }
            var image = held?.image
            if image == nil, !stale.withLock({ $0 }) { image = await self.fetchStill(target, exact: exact) }
            self.previewBusy = false
            guard let latest = self.transport.target else { return }
            if let image { self.overlay.setPreview(image) }
            if latest != target {
                self.loadPreview()
            } else if self.exactWanted {
                self.loadPreview(exact: true)
            }
        }
    }

    func waitForRest() {
        exactStale?.withLock { $0 = true }
        exactWanted = false
        restWait?.cancel()
        guard transport.isFine, let target = transport.target else { return }
        restWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.stillRestSeconds))
            guard let self, !Task.isCancelled, self.transport.target == target, self.transport.isFine else { return }
            self.exactWanted = true
            self.loadPreview(exact: true)
        }
    }

    func fetchStill(_ target: Double, exact: Bool) async -> CGImage? {
        try? await Task.sleep(for: .seconds(Self.stillSettleSeconds))
        guard let engine, transport.target == target else { return nil }
        if stills == nil { stills = engine.makeFrameExtractor() }
        return exact ? await stills?.preview(at: target, maxWidth: Self.stillWidth)
                     : await stills?.thumbnail(at: target, maxWidth: Self.stillWidth)
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        if arriving { return false }
        let velocity = pan.velocity(in: view)
        panVertical = abs(velocity.y) > abs(velocity.x) * Self.verticalSwipeRatio
        if shelfOpen { return false }
        if menu != .none { return menu == .buttons && panVertical }
        guard hasPlayed else { return false }
        return panVertical ? transport.scan == nil : transport.isFine && abs(velocity.x) > abs(velocity.y)
    }

    @objc func panned(_ pan: UIPanGestureRecognizer) {
        guard !panVertical else {
            guard pan.state == .began else { return }
            // Never the shelf: a stray touch shouldn't cover the picture.
            if menu != .none || promptView.takesFocus, let engine {
                stepVertically(down: pan.velocity(in: view).y > 0, engine)
            }
            return
        }
        transport.pan(pan, in: view)
    }
}
