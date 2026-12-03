import UIKit

/// Pictures decoded ahead into memory, each at the size it will show at
/// (`PictureSize`): what focus can reach (`preloadReachable`) and the
/// title preloader's (`TitlePreloader`). One place, one decode per picture.
@MainActor
final class PicturePreloader {
    static let shared = PicturePreloader()

    struct Want {
        let url: String?
        let size: CGFloat
        init(_ url: String?, _ size: CGFloat) { self.url = url; self.size = size }
    }

    private var loading: [String: Task<Void, Never>] = [:]
    /// The latest `want`'s pictures: one still waiting for its turn
    /// (`DecodeGate`) when focus has moved on is dropped, not decoded.
    private var wanted = Set<String>()

    /// Decodes what isn't in memory, through the queue's focus band
    /// (`LoadQueue`), in order; returns at once. Replaces the last call's
    /// wishes.
    func want(_ wants: [Want]) {
        wanted = Set(wants.compactMap { want in
            want.url.map { RemoteImage.memoryKey($0, maxDimension: want.size, maxPixels: nil) }
        })
        var jobs: [LoadQueue.Job] = []
        for want in wants {
            guard let url = want.url else { continue }
            let key = RemoteImage.memoryKey(url, maxDimension: want.size, maxPixels: nil)
            guard ImageCache.shared.image(for: key) == nil else { continue }
            jobs.append(.picture(url, want.size, band: .focus, order: jobs.count, source: "reach",
                                 still: { [weak self] in self?.wanted.contains(key) ?? false }))
        }
        LoadQueue.shared.replace(source: "reach", with: jobs)
    }

    /// Decodes it unless it's in memory; returns once it is (or failed).
    func load(_ want: Want) async {
        guard let url = want.url else { return }
        let key = RemoteImage.memoryKey(url, maxDimension: want.size, maxPixels: nil)
        guard ImageCache.shared.image(for: key) == nil else { return }
        if let existing = loading[key] {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            _ = await ImageCache.shared.preload(url, maxDimension: want.size, turn: .ahead)
        }
        loading[key] = task
        await task.value
        loading.removeValue(forKey: key)
    }
}

/// The records (`TitleRecords`) of what focus can reach
/// (`preloadReachable`'s titles) brought up to date, in the queue's focus band behind the
/// pictures (`LoadQueue`). After a 0.3 s rest, so a held Left/Right
/// doesn't ask for every title it passes (MDBList counts requests); a
/// record is asked again once a day at most.
@MainActor
final class TitleExtras {
    static let shared = TitleExtras()
    private var task: Task<Void, Never>?

    func want(_ titles: [MetaItem]) {
        task?.cancel()
        task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            LoadQueue.shared.replace(source: "extras", with: titles.enumerated().map { index, item in
                .record(item, band: .focus, order: 100 + index, source: "extras")
            })
        }
    }
}

enum FixedFocusImages {
    private static var requested: [ObjectIdentifier: String] = [:]

    /// Decodes pictures into memory ahead — a page's first screen, so it
    /// swaps in whole: a card asking for one has it at once. Returns once
    /// they're in, or after `limit` (the rest go on loading).
    @MainActor
    static func prefetch(_ pictures: [(url: String?, maxDimension: CGFloat)], within limit: Duration) async {
        let wanted = pictures.compactMap { picture in picture.url.map { ($0, picture.maxDimension) } }
        guard !wanted.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: limit) }
            group.addTask { @MainActor in
                await withTaskGroup(of: Void.self) { all in
                    for (url, size) in wanted { all.addTask { @MainActor in await warm(url, maxDimension: size) } }
                }
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// A picture's key in memory and how it's decoded: by its longest side
    /// (`maxDimension`, points), or to cover a card (`fill`, points).
    @MainActor
    static func sizing(_ url: String, maxDimension: CGFloat, fill: CGSize?)
        -> (key: String, budget: CGFloat?, fill: CGSize?) {
        guard let fill else {
            return (RemoteImage.memoryKey(url, maxDimension: maxDimension, maxPixels: nil),
                    RemoteImage.pixelBudget(maxDimension: maxDimension, maxPixels: nil), nil)
        }
        let scale = UIScreen.main.scale
        let pixels = CGSize(width: (fill.width * scale).rounded(.up), height: (fill.height * scale).rounded(.up))
        return ("\(url)#\(Int(pixels.width))x\(Int(pixels.height))", nil, pixels)
    }

    /// A card's picture decoded into memory under the key the card reads
    /// (as `load`): on screen from the card's first frame.
    @MainActor
    /// A picture cut from another shape (`fill`) or Home's billboard card's
    /// (`screen`) has its faces found too (`PictureFaces`): the card waits
    /// for nothing.
    static func preload(_ url: String, maxDimension: CGFloat, fill: CGSize?) async {
        let (key, budget, fillPixels) = sizing(url, maxDimension: maxDimension, fill: fill)
        let faces = fill != nil || maxDimension == PictureSize.screen
        func found(_ image: UIImage) async {
            if faces, let picture = image.cgImage { await PictureFaces.find(url, in: picture) }
        }
        if let hit = ImageCache.shared.image(for: key) { await found(hit); return }
        if let hit = await ImageCache.shared.diskImage(for: url, budget: budget, fill: fillPixels, memoryKey: key) {
            await found(hit)
            return
        }
        guard let remote = URL(string: url), let data = try? await ImageCache.shared.download(remote),
              let image = await DecodeGate.shared.run(.now, {
                  ImageCache.decodeDownsampled(data, budget: budget, fill: fillPixels)
              }) else { return }
        ImageCache.shared.insert(image, for: url, data: data, memoryKey: key)
        await found(image)
    }

    /// A card's picture on disk at the size the card reads, not decoded
    /// into memory (the launch's further rows).
    @MainActor
    static func keepOnDisk(_ url: String, maxDimension: CGFloat, fill: CGSize?) async {
        let (key, budget, fillPixels) = sizing(url, maxDimension: maxDimension, fill: fill)
        await ImageCache.shared.keepOnDisk(url, key: key, budget: budget, fill: fillPixels)
    }

    @MainActor
    private static func warm(_ url: String, maxDimension: CGFloat) async {
        let memoryKey = RemoteImage.memoryKey(url, maxDimension: maxDimension, maxPixels: nil)
        if ImageCache.shared.image(for: memoryKey) != nil { return }
        let budget = RemoteImage.pixelBudget(maxDimension: maxDimension, maxPixels: nil)
        if await ImageCache.shared.diskImage(for: url, budget: budget, memoryKey: memoryKey) != nil { return }
        guard let remote = URL(string: url), let data = try? await ImageCache.shared.download(remote) else { return }
        if let image = await DecodeGate.shared.run(.now, { ImageCache.decodeDownsampled(data, budget: budget) }) {
            ImageCache.shared.insert(image, for: url, data: data, memoryKey: memoryKey)
        }
    }

    /// `image` into `view`; a logo without its empty edges (as the
    /// billboard's), trimmed off the main thread the first time
    /// (`LogoFit.trimmedInBackground`): in once it's made, if still wanted.
    @MainActor
    private static func show(_ image: UIImage?, in view: UIImageView, key: String, url: String,
                             waiting: ((Bool) -> Void)?) {
        guard let image, view is FixedFocusLogo else {
            view.image = image
            waiting?(false)
            return
        }
        if let trimmed = LogoFit.cachedTrim(key: key) {
            view.image = trimmed
            waiting?(false)
            return
        }
        view.image = nil
        let slot = ObjectIdentifier(view)
        Task { @MainActor [weak view] in
            let trimmed = await LogoFit.trimmedInBackground(image, key: key)
            guard let view, requested[slot] == url else { return }
            view.image = trimmed
            waiting?(false)
        }
    }

    /// A picture another view already shows for `url` at this size: in at
    /// once, any load still running into `view` dropped.
    @MainActor
    static func adopt(_ image: UIImage, url: String?, into view: UIImageView) {
        requested[ObjectIdentifier(view)] = url
        view.image = image
    }

    /// `waiting`: true while the picture is on its way (the card shows the
    /// placeholder — `FixedFocusPlaceholder`), false once it's in, or when
    /// there's none to wait for.
    @MainActor
    /// `faces`: a picture cut around its faces (`PictureFaces`) goes in
    /// once they're known, so it lands where it stays (in at the middle,
    /// it moved when they were found).
    static func load(_ url: String?, into view: UIImageView, maxDimension: CGFloat, fill: CGSize? = nil,
                     faces: Bool = false, waiting: ((Bool) -> Void)? = nil) {
        let slot = ObjectIdentifier(view)
        requested[slot] = url
        guard let url else { view.image = nil; waiting?(false); return }
        let (memoryKey, budget, fillPixels) = sizing(url, maxDimension: maxDimension, fill: fill)
        if let hit = ImageCache.shared.image(for: memoryKey), !faces || PictureFaces.isKnown(url) {
            show(hit, in: view, key: memoryKey, url: url, waiting: waiting)
            return
        }
        view.image = nil
        waiting?(true)
        // Dropped, not decoded, once the view has asked for another
        // (a held Left/Right: the box has moved on).
        let still: @MainActor () -> Bool = { requested[slot] == url }
        Task { @MainActor [weak view] in
            var image = await ImageCache.shared.diskImage(for: url, budget: budget, fill: fillPixels,
                                                          memoryKey: memoryKey, still: still)
            if image == nil, still(), let remote = URL(string: url),
               let data = await ImageCache.shared.downloadRetrying(remote, still: still) {
                // Off the main thread (it decoded here, mid-scroll).
                image = await DecodeGate.shared.run(.now) {
                    ImageCache.decodeDownsampled(data, budget: budget, fill: fillPixels)
                }
                // In memory too (under the same key a SwiftUI RemoteImage of
                // this size uses): the Detail page opened from the billboard
                // shows the very same picture from its first frame.
                // Not stored when it doesn't decode: on disk it passed
                // for the picture.
                if let image { ImageCache.shared.insert(image, for: url, data: data, memoryKey: memoryKey) }
            }
            guard let view, requested[slot] == url else { return }
            // None after every try: the placeholder stays (the card
            // made again tries anew), not an empty card inside its edge.
            guard let image else { return }
            if faces, let picture = image.cgImage { await PictureFaces.find(url, in: picture) }
            guard requested[slot] == url else { return }
            show(image, in: view, key: memoryKey, url: url, waiting: waiting)
        }
    }
}

/// Where a picture's faces are (Vision), for every card and picture cut
/// around them (the tall and square cards, Today's Pick, Home's billboard
/// card, Details' card): one store, by picture, kept on disk
/// (`CueCache/faces.json`), so a picture seen before goes in where it
/// stays; a new one waits for them (`FixedFocusImages.load(faces:)`).
@MainActor
enum PictureFaces {
    /// Across and down (0–1); nil: none found.
    private static var known: [String: CGPoint?] = [:]
    private static var finding: [String: Task<Void, Never>] = [:]
    private static var saveTask: Task<Void, Never>?
    private static let queue = DispatchQueue(label: "cue.picture-faces", qos: .userInitiated)
    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CueCache/faces.json")
    }
    /// The same picture at any of TMDB's sizes.
    private static func key(_ url: String) -> String { TMDBService.originalSize(url) ?? url }

    static func isKnown(_ url: String) -> Bool { known[key(url)] != nil }

    /// Where to centre the cut: across a picture wider than its card,
    /// down one narrower. Nil: not known, or no face.
    static func centre(_ url: String, across: Bool) -> CGFloat? {
        guard let point = known[key(url)] ?? nil else { return nil }
        return across ? point.x : point.y
    }

    /// Found elsewhere (Top 10's picture chosen by its faces).
    static func record(_ url: String, _ point: CGPoint?) {
        guard known[key(url)] == nil else { return }
        known[key(url)] = .some(point)
        save()
    }

    /// Found from `image` (any size: read from a small copy), once.
    static func find(_ url: String, in image: CGImage) async {
        let key = key(url)
        if known[key] != nil { return }
        if let running = finding[key] { await running.value; return }
        let task = Task { @MainActor in
            let point: CGPoint? = await withCheckedContinuation { done in
                // Vision blocks its thread: a queue of its own, not Swift's pool.
                queue.async {
                    let width = min(480, image.width)
                    let height = max(1, Int(CGFloat(width) * CGFloat(image.height) / CGFloat(max(image.width, 1))))
                    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                    else { done.resume(returning: nil); return }
                    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                    done.resume(returning: context.makeImage().flatMap(TMDBService.faces))
                }
            }
            known[key] = .some(point)
            finding[key] = nil
            save()
        }
        finding[key] = task
        await task.value
    }

    /// Read at launch, off the main thread.
    static func load() async {
        let url = file
        let read: [String: [Double]] = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return [:] }
            return (try? JSONDecoder().decode([String: [Double]].self, from: data)) ?? [:]
        }.value
        for (key, value) in read where known[key] == nil {
            known[key] = .some(value.count == 2 ? CGPoint(x: value[0], y: value[1]) : nil)
        }
    }

    /// A few seconds after a change, off the main thread.
    private static func save() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            let all = known.mapValues { point in point.map { [Double($0.x), Double($0.y)] } ?? [] }
            let url = file
            Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) }
            }
        }
    }
}
