import os
import AetherEngine
import ImageIO
import UIKit
import UniformTypeIdentifiers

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
        cancelPreview()
        stillCache.clear()
        lastPrewarmAt = .distantPast
        let old = stills
        stills = nil
        Task { await old?.shutdown() }
    }

    func cancelPreview() {
        restWait?.cancel()
        restWait = nil
        localPreviewID &+= 1
        localPreviewTask?.cancel()
        localPreviewTask = nil
        localPreviewBusy = false
        cancelRemoteStill()
        if prewarmTask != nil { lastPrewarmAt = .distantPast }
        prewarmID &+= 1
        prewarmTask?.cancel()
        prewarmTask = nil
        exactStale?.withLock { $0 = true }
        exactStale = nil
        exactWanted = false
        shownPreviewAt = nil
    }

    private func cancelRemoteStill() {
        remoteStillID &+= 1
        remoteStillTask?.cancel()
        remoteStillTask = nil
        remoteStillTarget = nil
        remoteStillExact = false
        remoteScanDirection = 0
    }

    private func showPreview(_ image: CGImage, at time: Double) {
        shownPreviewAt = time
        overlay.setPreview(image)
    }

    private func showPlaceholderIfCloser(_ image: CGImage, at time: Double, target: Double) {
        if let shown = shownPreviewAt, abs(shown - target) <= abs(time - target) { return }
        showPreview(image, at: time)
    }

    private func prewarmStillsIfNeeded(for target: Double, engine: AetherEngine) {
        guard hasPlayed, engine.state != .seeking, !engine.isBuffering else { return }
        let isResident = engine.residentRanges.contains { $0.contains(target) }
        guard transport.isDetached || !isResident else { return }
        guard engine.state == .paused || engine.bufferedPosition - position >= 5 else { return }
        guard prewarmTask == nil, Date().timeIntervalSince(lastPrewarmAt) >= 6 else { return }
        if stills == nil { stills = engine.makeFrameExtractor() }
        guard let extractor = stills else { return }
        lastPrewarmAt = Date()
        prewarmID &+= 1
        let id = prewarmID
        prewarmTask = Task { [weak self] in
            await extractor.prewarm()
            guard let self, self.prewarmID == id else { return }
            self.prewarmTask = nil
            if self.stills === extractor { self.lastPrewarmAt = Date() }
        }
    }

    /// Two-lane scrub preview: local resident / cached hits respond at once, while
    /// off-disk misses are fetched on a cancellable lane that stops as soon as the
    /// viewer moves past them and keeps decoded stills in a compact session cache.
    func loadPreview(exact: Bool = false) {
        guard let engine, let target = transport.target else { return }
        prewarmStillsIfNeeded(for: target, engine: engine)

        if !exact {
            if let dir = transport.scan?.direction {
                if remoteScanDirection == 0 || remoteScanDirection != dir { cancelRemoteStill() }
            } else {
                cancelRemoteStill()
            }
        }

        if let hit = stillCache.image(for: target, exact: exact) {
            showPreview(hit.image, at: hit.time)
            if transport.scan == nil { cancelRemoteStill() }
            return
        }

        let isResident = engine.residentRanges.contains { $0.contains(target) }
        if exact && !isResident {
            if remoteStillTask != nil && !remoteStillExact && remoteStillTarget == target {
                exactWanted = true
                return
            }
            exactWanted = false
            scheduleRemoteStill(for: target, exact: true, settle: false)
            return
        }

        guard !localPreviewBusy else { return }
        localPreviewBusy = true
        if exact { exactWanted = false }
        let stale = OSAllocatedUnfairLock(initialState: false)
        exactStale = exact ? stale : nil
        localPreviewID &+= 1
        let id = localPreviewID
        localPreviewTask = Task { [weak self] in
            guard let self else { return }
            let held = await engine.scrubPreviewFrame(atSeconds: target, refined: exact,
                                                      maxWidth: Self.stillWidth) { stale.withLock { $0 } }
            guard self.localPreviewID == id else { return }
            self.localPreviewBusy = false
            self.localPreviewTask = nil
            guard !Task.isCancelled, let latest = self.transport.target else { return }

            let resident = engine.residentRanges.contains { $0.contains(target) }
            if let held {
                let coversTarget = held.validRange?.contains(target) ?? (abs(held.actualSeconds - target) <= 6)
                if coversTarget {
                    if abs(latest - target) <= 2.5 || self.transport.scan != nil {
                        self.showPreview(held.image, at: held.actualSeconds)
                    }
                    if !exact || held.refined || resident {
                        if self.transport.scan == nil { self.cancelRemoteStill() }
                    } else if latest == target && self.transport.isFine {
                        self.scheduleRemoteStill(for: target, exact: true, settle: false)
                    }
                } else {
                    if let nearby = self.stillCache.nearest(to: latest, within: 20),
                       abs(nearby.time - latest) < abs(held.actualSeconds - latest) {
                        self.showPlaceholderIfCloser(nearby.image, at: nearby.time, target: latest)
                    } else {
                        self.showPlaceholderIfCloser(held.image, at: held.actualSeconds, target: latest)
                    }
                    if !resident && !stale.withLock({ $0 }) {
                        self.scheduleOffDiskStill(for: latest, exact: exact)
                    }
                }
            } else if !stale.withLock({ $0 }) {
                if let nearby = self.stillCache.nearest(to: latest, within: 20) {
                    self.showPlaceholderIfCloser(nearby.image, at: nearby.time, target: latest)
                }
                if !resident {
                    self.scheduleOffDiskStill(for: latest, exact: exact)
                }
            }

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

    private func scheduleOffDiskStill(for target: Double, exact: Bool) {
        if transport.scan != nil {
            if !exact { sampleScanStill(for: target) }
        } else {
            scheduleRemoteStill(for: target, exact: exact, settle: !exact)
        }
    }

    private func scheduleRemoteStill(for target: Double, exact: Bool, settle: Bool) {
        cancelRemoteStill()
        let id = remoteStillID
        remoteStillTarget = target
        remoteStillExact = exact
        remoteScanDirection = 0

        remoteStillTask = Task { [weak self] in
            if settle { try? await Task.sleep(for: .seconds(Self.stillSettleSeconds)) }
            guard !Task.isCancelled, let self, self.remoteStillID == id,
                  let engine = self.engine, let current = self.transport.target,
                  abs(current - target) <= (exact ? 0.05 : 2.5),
                  self.transport.scan == nil else {
                self?.clearRemoteStillIfCurrent(id)
                return
            }
            if self.stills == nil { self.stills = engine.makeFrameExtractor() }
            guard let extractor = self.stills else {
                self.clearRemoteStillIfCurrent(id)
                return
            }
            self.lastPrewarmAt = Date()
            let width = exact ? Self.stillWidth : Self.movingStillWidth
            let image = exact ? await extractor.preview(at: target, maxWidth: width)
                              : await extractor.thumbnail(at: target, maxWidth: width)
            let jpeg: Data?
            if let image, !Task.isCancelled {
                jpeg = await Task.detached(priority: .utility) { StillCache.encodeJPEG(image) }.value
            } else {
                jpeg = nil
            }
            self.clearRemoteStillIfCurrent(id)
            guard !Task.isCancelled, self.stills === extractor, let image else { return }
            self.stillCache.store(image: image, jpeg: jpeg, at: target, exact: exact, fullWidth: width >= Self.stillWidth)
            self.lastPrewarmAt = Date()
            guard self.remoteStillID == id, let latest = self.transport.target, self.transport.scan == nil else { return }
            if abs(latest - target) <= (exact ? 0.1 : 2.5) {
                self.showPreview(image, at: target)
            }
            if !exact && self.exactWanted && latest == target && self.transport.isFine {
                self.exactWanted = false
                self.scheduleRemoteStill(for: target, exact: true, settle: false)
            }
        }
    }

    private func sampleScanStill(for target: Double) {
        guard let engine, let scan = transport.scan else { return }
        if remoteStillTask != nil && remoteScanDirection == scan.direction { return }
        guard Date().timeIntervalSince(lastScanFetchAt) >= Self.scanFetchInterval else { return }
        let maxTime = max(engine.duration - 1, 0)
        let aim = min(max(target + transport.scanVelocity * Self.scanLeadSeconds, 0), maxTime)
        if engine.residentRanges.contains(where: { $0.contains(aim) }) { return }
        if stillCache.image(for: aim, exact: false) != nil { return }

        cancelRemoteStill()
        let id = remoteStillID
        lastScanFetchAt = Date()
        remoteScanDirection = scan.direction
        remoteStillTarget = aim
        remoteStillExact = false

        remoteStillTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.remoteStillID == id,
                  let engine = self.engine else {
                self?.clearRemoteStillIfCurrent(id)
                return
            }
            if self.stills == nil { self.stills = engine.makeFrameExtractor() }
            guard let extractor = self.stills else {
                self.clearRemoteStillIfCurrent(id)
                return
            }
            self.lastPrewarmAt = Date()
            let image = await extractor.thumbnail(at: aim, maxWidth: Self.movingStillWidth)
            let jpeg: Data?
            if let image, !Task.isCancelled {
                jpeg = await Task.detached(priority: .utility) { StillCache.encodeJPEG(image) }.value
            } else {
                jpeg = nil
            }
            self.clearRemoteStillIfCurrent(id)
            guard !Task.isCancelled, self.stills === extractor, let image else { return }
            self.stillCache.store(image: image, jpeg: jpeg, at: aim, exact: false, fullWidth: false)
            self.lastPrewarmAt = Date()
            guard self.remoteStillID == id, let latest = self.transport.target,
                  self.transport.scan?.direction == scan.direction else { return }
            self.showPlaceholderIfCloser(image, at: aim, target: latest)
        }
    }

    private func clearRemoteStillIfCurrent(_ id: Int) {
        guard remoteStillID == id else { return }
        remoteStillTask = nil
        remoteStillTarget = nil
        remoteStillExact = false
        remoteScanDirection = 0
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

/// Session-scoped LRU of off-disk scrub stills stored as compressed JPEGs
/// (~20-35 KB each) with a small hot decoded `CGImage` window so previously
/// fetched frames survive `FrameExtractor`'s 10 s idle teardown.
@MainActor final class StillCache {
    private struct Entry {
        let time: Double
        let exact: Bool
        let fullWidth: Bool
        let jpeg: Data
    }

    private static let bucketSeconds: Double = 2.0
    private static let maxEntries = 160
    private static let maxHotImages = 16

    private var entries: [Int: Entry] = [:]
    private var entryOrder: [Int] = []
    private var hotImages: [Int: CGImage] = [:]
    private var hotOrder: [Int] = []

    nonisolated static func encodeJPEG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.78]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    nonisolated static func decodeJPEG(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func image(for target: Double, exact: Bool) -> (image: CGImage, time: Double)? {
        let center = bucket(for: target)
        let tolerance = exact ? 0.35 : 2.5
        var best: (bucket: Int, entry: Entry, distance: Double)?
        for candidate in [center - 1, center, center + 1] {
            guard let entry = entries[candidate] else { continue }
            if exact && (!entry.exact || !entry.fullWidth) { continue }
            let distance = abs(entry.time - target)
            guard distance <= tolerance else { continue }
            if best == nil || distance < best!.distance {
                best = (candidate, entry, distance)
            }
        }
        guard let hit = best, let decoded = materialize(bucket: hit.bucket, entry: hit.entry) else {
            return nil
        }
        return (decoded, hit.entry.time)
    }

    func nearest(to target: Double, within maxDistance: Double) -> (image: CGImage, time: Double)? {
        var best: (bucket: Int, entry: Entry, distance: Double)?
        for (bucket, entry) in entries {
            let distance = abs(entry.time - target)
            guard distance <= maxDistance else { continue }
            if best == nil || distance < best!.distance {
                best = (bucket, entry, distance)
            }
        }
        guard let hit = best, let decoded = materialize(bucket: hit.bucket, entry: hit.entry) else {
            return nil
        }
        return (decoded, hit.entry.time)
    }

    func store(image: CGImage, jpeg: Data?, at time: Double, exact: Bool, fullWidth: Bool) {
        guard let jpeg else { return }
        let key = bucket(for: time)
        if let existing = entries[key],
           existing.exact && existing.fullWidth,
           !(exact && fullWidth),
           abs(existing.time - time) < 0.5 {
            return
        }
        entries[key] = Entry(time: time, exact: exact, fullWidth: fullWidth, jpeg: jpeg)
        touch(&entryOrder, key: key)
        while entryOrder.count > Self.maxEntries {
            let evicted = entryOrder.removeFirst()
            entries[evicted] = nil
            hotImages[evicted] = nil
            hotOrder.removeAll { $0 == evicted }
        }
        hotImages[key] = image
        touch(&hotOrder, key: key)
        while hotOrder.count > Self.maxHotImages {
            let evicted = hotOrder.removeFirst()
            hotImages[evicted] = nil
        }
    }

    func clear() {
        entries.removeAll()
        entryOrder.removeAll()
        hotImages.removeAll()
        hotOrder.removeAll()
    }

    private func bucket(for time: Double) -> Int {
        Int(max(0, time) / Self.bucketSeconds)
    }

    private func materialize(bucket key: Int, entry: Entry) -> CGImage? {
        touch(&entryOrder, key: key)
        if let hot = hotImages[key] {
            touch(&hotOrder, key: key)
            return hot
        }
        guard let decoded = Self.decodeJPEG(entry.jpeg) else {
            entries[key] = nil
            entryOrder.removeAll { $0 == key }
            return nil
        }
        hotImages[key] = decoded
        touch(&hotOrder, key: key)
        while hotOrder.count > Self.maxHotImages {
            let evicted = hotOrder.removeFirst()
            hotImages[evicted] = nil
        }
        return decoded
    }

    private func touch(_ order: inout [Int], key: Int) {
        if let idx = order.firstIndex(of: key) { order.remove(at: idx) }
        order.append(key)
    }
}
