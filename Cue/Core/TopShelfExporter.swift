import Foundation
import TVServices
import UIKit
import CryptoKit

/// Writes the Continue Watching list AND the Library (watchlist) into the
/// shared app-group container so the Top Shelf extension can render them on
/// the tvOS home screen — Continue Watching as landscape cards, the Library
/// as portrait posters beside it (the Crunchyroll layout). Continue Watching
/// is exported by ProgressStore whenever progress persists; the Library by
/// LibraryStore whenever it changes. Both snapshots are tiny and written
/// off-main.
///
/// Sideload caveat: if the signing tool strips the app-group entitlement,
/// `containerURL` is nil and this is a silent no-op — the app works, the
/// shelf just stays empty.
enum TopShelfExporter {
    /// Mirrored by TopShelfProvider.Entry in the extension target — keep the
    /// fields/keys in sync.
    struct Entry: Codable {
        let id: String
        let type: String
        let title: String
        let subtitle: String?
        let imageURL: String?
        /// How far in, 0...1 — drawn as the bar across the bottom of the card.
        /// Optional so a snapshot written by an older build still decodes; it
        /// reads back as nil and the card simply has no bar.
        var progress: Double? = nil
        /// What the shelf shows under the card: the EPISODE title for a
        /// series (falling back to "S1:E3" when it has none). Nil for movies
        /// and library items, which show `title`. Optional so older
        /// snapshots still decode.
        var caption: String? = nil
        /// Raw art for the card renderer (see TopShelfCardRenderer): the
        /// show/movie BACKDROP for the landscape card, the POSTER for the
        /// portrait ones. Optional so older snapshots still decode.
        var backdropURL: String? = nil
        var posterURL: String? = nil
        /// Episode coordinates, so the renderer can fetch the episode's TMDB
        /// picture (`EpisodePictures`).
        var season: Int? = nil
        var episode: Int? = nil
        /// "40m left", drawn into the card beside the bar (as on Home).
        /// Optional so older snapshots still decode (the extension ignores
        /// it — it's only for the app's renderer).
        var timeLeft: String? = nil
        /// Whose shelf it is: a press opens the app as them, no "Who's
        /// watching?" (`TopShelfPress`).
        var profile: Int? = nil
    }

    private static var activeProfile: Int {
        UserDefaults.standard.object(forKey: "cue.profiles.active") as? Int ?? 1
    }

    /// Build the export entries on the caller's (main) side — cheap — so the
    /// disk write can happen on a background task with plain value data.
    static func entries(from progresses: [WatchProgress]) -> [Entry] {
        progresses.prefix(10).map { p in
            var subtitle: String?
            var caption: String?
            if let s = p.season, let e = p.episode {
                subtitle = "S\(s):E\(e)"
                caption = subtitle
                if let t = p.episodeTitle, !t.isEmpty {
                    subtitle! += " · \(t)"
                    caption = t
                }
            }
            return Entry(
                id: p.metaID,
                type: p.type,
                title: p.name,
                subtitle: subtitle,
                // Wide art to match the .hdtv shape, only if the render
                // fails (it draws the episode's picture, `EpisodePicture`):
                // the backdrop, the add-on's thumbnail mostly 404s.
                imageURL: p.background ?? p.episodeThumbnail ?? p.poster,
                // `fraction` is already position/duration guarded against a
                // zero duration; clamp anyway because playbackProgress is
                // documented as 0...1 and a row restored from another device
                // can carry a position past its duration.
                progress: p.isStarted ? p.fraction : 0,
                caption: caption,
                // Wide card fallback when there's no TMDB episode still (the
                // renderer tries that first): the show/movie backdrop at full
                // resolution, then whatever still the add-on supplied.
                backdropURL: sharper(p.background, size: "original")
                    ?? sharper(p.episodeThumbnail ?? p.poster, size: "original"),
                posterURL: sharper(p.poster ?? p.background, size: "w780"),
                season: p.season,
                episode: p.episode,
                timeLeft: p.remainingTimeText.map { "\($0) left" },
                profile: activeProfile
            )
        }
    }

    /// The stored art URLs are often TMDB's small renditions (w300/w500),
    /// which is what made the shelf cards look soft. TMDB serves every size
    /// from the same path, so ask for a bigger one. Other hosts: unchanged.
    /// `size` must be one TMDB offers for that kind of image: posters go up
    /// to w780, stills and backdrops use "original" (stills have no w1280).
    static func sharper(_ url: String?, size: String) -> String? {
        guard let url, url.contains("image.tmdb.org") else { return url }
        return url.replacingOccurrences(of: "/t/p/(w[0-9]+|original)/", with: "/t/p/\(size)/",
                                        options: .regularExpression)
    }

    /// Library → Top Shelf entries, newest first (the Library grid's order).
    /// Portrait art: the poster, with the backdrop as a last resort.
    static func libraryEntries(from items: [SavedLibraryItem]) -> [Entry] {
        items.prefix(15).map { item in
            Entry(id: item.id, type: item.type, title: item.name,
                  subtitle: nil, imageURL: item.poster ?? item.background, profile: activeProfile)
        }
    }

    @MainActor private static var librarySequence: UInt64 = 0

    /// Export the Library. Called by LibraryStore on every change.
    @MainActor static func exportLibrary(_ items: [SavedLibraryItem]) {
        let entries = libraryEntries(from: items)
        librarySequence += 1
        let ticket = librarySequence
        Task.detached(priority: .utility) {
            await TopShelfWriter.shared.writeLibrary(entries, sequence: ticket)
        }
    }

    /// Whether the profile whose data would be exported is PIN-locked.
    ///
    /// The Top Shelf draws on the tvOS home screen — OUTSIDE the app, before
    /// the "Who's watching?" gate ever appears. Exporting a locked profile's
    /// Continue Watching would put the titles, episode names and artwork that
    /// the PIN exists to hide in front of anyone who walks up to the TV, with
    /// no PIN asked for. Read straight from the profile blob rather than
    /// taking a ProfileStore dependency: this runs on the persist path, off
    /// the main actor, where the store isn't reachable.
    fileprivate static var activeProfileIsLocked: Bool {
        struct Row: Decodable { let id: Int; let pinEnabled: Bool? }
        let defaults = UserDefaults.standard
        let active = activeProfile
        guard let data = defaults.data(forKey: "cue.profiles.v1"),
              let rows = try? JSONDecoder().decode([Row].self, from: data)
        else { return false }
        return rows.first { $0.id == active }?.pinEnabled ?? false
    }

    /// Monotonic ticket for shelf writes, taken on the main actor at each
    /// call site so the ORDER the app decided on is the order the file sees.
    /// Three writers used to race unordered (the periodic persister, the
    /// profile-switch reload and the PIN refresh), and a profile switch could
    /// have the previous profile's queued write land last — its titles on the
    /// home screen under the new profile.
    @MainActor private static var sequence: UInt64 = 0
    @MainActor static func nextSequence() -> UInt64 {
        sequence += 1
        return sequence
    }

    /// Ordered write: a ticket older than the last one written is dropped.
    static func writeOrdered(_ entries: [Entry], sequence: UInt64) async {
        await TopShelfWriter.shared.write(entries, sequence: sequence)
    }

    static let continueFile = "topshelf.json"
    static let libraryFile = "topshelf-library.json"

    /// Persist to the shared container. Safe to call from any thread.
    static func write(_ entries: [Entry], to fileName: String = continueFile) {
        guard let file = AppGroupResolver.sharedFile(fileName) else {
            NSLog("[TopShelf] no shared container — app group unavailable")
            return
        }
        // A locked profile writes an EMPTY shelf rather than skipping the
        // write. Skipping would leave whatever the previous profile exported
        // sitting on the home screen, which is the leak being closed.
        let payload = activeProfileIsLocked ? [] : entries
        guard let data = try? JSONEncoder().encode(payload) else { return }
        // Reported, not swallowed: a `try?` here is what let the unwritable
        // container root go unnoticed for as long as it did.
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            NSLog("[TopShelf] snapshot write failed at %@: %@",
                  file.path, String(describing: error))
        }
        // The scheme the extension must deep-link on, published by the ONE
        // side that knows it for certain: `cue` is claimed by every other
        // sideload of this app on the box, so a card opened on the shelf could
        // land in one of those instead of here (the same collision that sent
        // Infuse's callback to NuvioTVOS). The extension cannot derive it —
        // its own bundle id is not what the app registered — so it is written
        // next to the snapshot.
        if let schemeFile = AppGroupResolver.sharedFile("topshelf-scheme.txt") {
            try? Data(AppCallbackScheme.value.utf8).write(to: schemeFile, options: .atomic)
        }
        // Ask tvOS to reload the shelf now, instead of whenever it next
        // decides to — otherwise a title added to the Library (or a finished
        // episode) could sit wrong on the home screen for a long while.
        DispatchQueue.main.async {
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
    }
}

/// Serialises Top Shelf snapshot writes and enforces their ticket order.
private actor TopShelfWriter {
    static let shared = TopShelfWriter()
    private var lastSequence: UInt64 = 0
    private var lastLibrarySequence: UInt64 = 0

    func write(_ entries: [TopShelfExporter.Entry], sequence: UInt64) async {
        guard sequence > lastSequence else { return }
        lastSequence = sequence
        if TopShelfExporter.activeProfileIsLocked {
            TopShelfExporter.write([])
            TopShelfCardRenderer.removeCards(except: [])
            return
        }
        // Continue Watching cards are rendered by the app (art + state
        // line baked in): ALL as landscape cards — the episode still, else
        // the backdrop. tvOS's own progress bar sits flush on the card's
        // bottom edge and can't be moved, so it isn't used.
        var rendered = entries
        var keep: Set<String> = []
        for index in rendered.indices {
            guard sequence == lastSequence else { return }
            let entry = rendered[index]
            // The card shows the EPISODE — its TMDB still in full
            // resolution, the same image the app's Continue Watching uses.
            var wideSource = entry.backdropURL
            if let season = entry.season, let episode = entry.episode,
               let still = await EpisodePictures.shared.still(
                   metaID: entry.id, type: entry.type, season: season, episode: episode) {
                wideSource = still
            }
            guard sequence == lastSequence else { return }
            guard let source = wideSource ?? entry.posterURL,
                  let card = await TopShelfCardRenderer.card(
                      from: source, landscape: true, progress: entry.progress ?? 0,
                      episode: entry.season.flatMap { s in entry.episode.map { "S\(s):E\($0)" } },
                      timeLeft: entry.timeLeft)
            else { continue }   // render failed: keep the remote art + system bar
            guard sequence == lastSequence else { return }
            keep.insert(card.lastPathComponent)
            rendered[index] = TopShelfExporter.Entry(
                id: entry.id, type: entry.type, title: entry.title,
                subtitle: entry.subtitle, imageURL: card.absoluteString,
                progress: nil,   // baked into the image instead
                caption: entry.caption,
                backdropURL: entry.backdropURL, posterURL: entry.posterURL,
                season: entry.season, episode: entry.episode, timeLeft: entry.timeLeft,
                profile: entry.profile)
        }
        // A newer snapshot arrived while this one was rendering: it wins.
        guard sequence == lastSequence else { return }
        TopShelfExporter.write(rendered)
        TopShelfCardRenderer.removeCards(except: keep)
    }

    func writeLibrary(_ entries: [TopShelfExporter.Entry], sequence: UInt64) {
        guard sequence > lastLibrarySequence else { return }
        lastLibrarySequence = sequence
        TopShelfExporter.write(entries, to: TopShelfExporter.libraryFile)
    }
}

/// Renders Continue Watching cards for the Top Shelf: the artwork with
/// Home's card's state line baked in. Files live in the shared app-group folder, named by
/// art + shape + 5% progress step, so an unchanged card is never re-rendered
/// and a changed one gets a NEW file name (tvOS caches shelf images by URL).
enum TopShelfCardRenderer {
    /// Rendered at full 1080p / a tall poster so nothing is upscaled on 4K.
    static let landscapeSize = CGSize(width: 1920, height: 1080)
    static let portraitSize = CGSize(width: 600, height: 900)
    private static let prefix = "shelf-card-"

    static func card(from source: String, landscape: Bool, progress: Double,
                     episode: String? = nil, timeLeft: String? = nil) async -> URL? {
        // 5% steps; anything started shows at least one step.
        let clamped = min(max(progress, 0), 1)
        let bucket = clamped > 0 ? max(Int((clamped * 20).rounded()), 1) : 0
        // The drawn text is part of the card's identity too (a new name for
        // new text — tvOS caches shelf images by URL).
        let key = "\(source)|\(episode ?? "")|\(timeLeft ?? "")"
        let digest = SHA256.hash(data: Data(key.utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let name = "\(prefix)v9-\(digest)-\(landscape ? "l" : "p")-\(bucket)\(clamped > 0 ? "" : "n").jpg"
        guard let file = AppGroupResolver.sharedFile(name) else { return nil }
        if FileManager.default.fileExists(atPath: file.path) { return file }

        // Disk cache first (the app has usually shown this art already).
        var data = await ImageCache.shared.diskData(for: source)
        if data == nil, let url = URL(string: source) {
            data = try? await ImageCache.shared.download(url)
        }
        let size = landscape ? landscapeSize : portraitSize
        let tint = await SourceTint.tint(for: source)
        guard let data,
              let image = ImageCache.decodeDownsampled(data, budget: max(size.width, size.height)),
              let jpeg = render(image, size: size, progress: Double(bucket) / 20,
                                started: clamped > 0, episode: episode, timeLeft: timeLeft, tint: tint)
        else { return nil }
        do {
            try jpeg.write(to: file, options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    /// The dark foot, as on Home, so the line reads on bright art.
    private static let footStart: CGFloat = 0.4
    private static let footOpacity: CGFloat = 0.7

    /// `started`: the bar and the time left; else "Up Next". Home's card's
    /// state (`FixedFocusProgressView`, `Spotlight.state…`): the episode and
    /// the time on the badges' plates in the picture's colour, top left and
    /// right, the bar alone at the foot, scaled to the picture's height.
    private static func render(_ image: UIImage, size: CGSize, progress: Double, started: Bool,
                               episode: String?, timeLeft: String?, tint: UIColor?) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rendered = renderer.image { ctx in
            // Artwork, aspect-FILL.
            let scale = max(size.width / image.size.width, size.height / image.size.height)
            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (size.width - drawn.width) / 2,
                                  y: (size.height - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))

            let cg = ctx.cgContext
            let k = size.height / FixedFocusMetrics.posterCard.height
            let inset = Spotlight.stateInset * k
            let barH = Spotlight.stateBarHeight * k
            let bar = CGRect(x: inset, y: size.height - inset - barH, width: size.width - inset * 2, height: barH)
            // The dark foot under the bar only, as on Home.
            if started {
                let colors = [UIColor.black.withAlphaComponent(0).cgColor,
                              UIColor.black.withAlphaComponent(footOpacity).cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                             colors: colors, locations: [0, 1]) {
                    cg.drawLinearGradient(gradient,
                                          start: CGPoint(x: 0, y: size.height * footStart),
                                          end: CGPoint(x: 0, y: size.height), options: [])
                }
            }
            // The plates (`FixedFocusBadges`): the words in line with the
            // bar's ends, as far from the top as from the side.
            let pad = FixedFocusBadges.padding * k
            let plateH = FixedFocusBadges.height * k
            let font = UIFont.systemFont(ofSize: FixedFocusBadges.font.pointSize * k, weight: .semibold)
            let ink = tint.map { SourceTint.ink($0, TextLevel.primary) }
                ?? CueInk.ui(TextLevel.primary)
            func plate(_ text: String, leading: Bool) {
                let words = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
                let width = ceil(words.size().width) + 2 * pad
                let x = leading ? inset - pad : size.width - inset + pad - width
                let rect = CGRect(x: x, y: inset - pad, width: width, height: plateH)
                FixedFocusBadges.plate(tint).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 10 * k).fill()
                words.draw(at: CGPoint(x: rect.minX + pad, y: rect.midY - words.size().height / 2))
            }
            if let episode { plate(episode, leading: true) }
            plate(started ? (timeLeft ?? "In progress") : "Up Next", leading: false)
            guard started else { return }
            let capsule = UIBezierPath(roundedRect: bar, cornerRadius: barH / 2)
            // The soft shadow round it, not under it (the bar is see-through).
            cg.saveGState()
            let outside = UIBezierPath(rect: CGRect(origin: .zero, size: size))
            outside.append(capsule)
            outside.usesEvenOddFillRule = true
            outside.addClip()
            cg.setShadow(offset: .zero, blur: 4 * k, color: UIColor.black.withAlphaComponent(0.4).cgColor)
            UIColor.black.setFill()
            capsule.fill()
            cg.restoreGState()
            UIColor.white.withAlphaComponent(0.25).setFill()
            capsule.fill()
            cg.saveGState()
            capsule.addClip()
            UIColor.white.withAlphaComponent(0.56).setFill()
            UIRectFill(CGRect(x: bar.minX, y: bar.minY, width: bar.width * progress, height: barH))
            cg.restoreGState()
        }
        return rendered.jpegData(compressionQuality: 0.92)
    }

    /// Delete old cards so the shared folder doesn't fill up over time.
    static func removeCards(except keep: Set<String>) {
        guard let dir = AppGroupResolver.sharedFile("x")?.deletingLastPathComponent(),
              let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        else { return }
        for file in files where file.hasPrefix(prefix) && !keep.contains(file) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(file))
        }
    }
}

