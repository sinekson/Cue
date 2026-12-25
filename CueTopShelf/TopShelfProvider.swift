import TVServices

/// Top Shelf: shows the app's Continue Watching row on the tvOS home screen
/// when Cue sits in the dock's top row — the tvOS equivalent of Android
/// TV's "Watch Next" channel.
///
/// Data flows one way: the app exports a small JSON snapshot of the Continue
/// Watching list into the shared app-group container every time progress
/// changes (see TopShelfExporter); this extension just reads and renders it.
/// Pressing an item deep-links into the app via cue://shelf?action=… (the
/// app's `TopShelfPress`): Continue Watching plays on, Saved for Later opens
/// Details, or plays with Play/Pause.
///
/// If the app group isn't available (e.g. a sideload signer that strips the
/// entitlement), the container URL is nil and the shelf simply stays empty —
/// the app itself is unaffected.
final class TopShelfProvider: TVTopShelfContentProvider {

    /// Mirror of TopShelfExporter.Entry — kept as its own tiny struct so the
    /// extension target doesn't need to compile any app sources.
    private struct Entry: Codable {
        let id: String
        let type: String
        let title: String
        let subtitle: String?
        let imageURL: String?
        var progress: Double? = nil
        var caption: String? = nil
        var season: Int? = nil
        var episode: Int? = nil
        var profile: Int? = nil
    }

    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        completionHandler(Self.content())
    }

    /// Continue Watching first — every title as a wide 16:9 card (the
    /// episode still with its progress, as the app renders it) — then the
    /// Library as portrait posters. Either may be empty; with both empty
    /// there's no shelf at all.
    private static func content() -> TVTopShelfContent? {
        // Written by the app beside the snapshots — see TopShelfExporter.
        let scheme = AppGroupResolver.sharedFile("topshelf-scheme.txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? "cue"

        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []

        let continueEntries = load("topshelf.json")
        if !continueEntries.isEmpty {
            let items = continueEntries.map { entry -> TVTopShelfSectionedItem in
                // The app pre-renders these cards (art + state line), so
                // the image already has the right shape and its own bar.
                let item = makeItem(entry, scheme: scheme, shape: .hdtv, select: "resume", play: "resume")
                // Just the episode title (the movie's name for a movie).
                item.title = entry.caption ?? entry.title
                // Only when the app couldn't render a card: system bar.
                if let progress = entry.progress { item.playbackProgress = progress }
                return item
            }
            let section = TVTopShelfItemCollection(items: items)
            section.title = "Continue Watching"
            sections.append(section)
        }

        let libraryEntries = load("topshelf-library.json")
        if !libraryEntries.isEmpty {
            let items = libraryEntries.map { makeItem($0, scheme: scheme, shape: .poster, select: "detail", play: "play") }
            let section = TVTopShelfItemCollection(items: items)
            section.title = "Saved for Later"
            sections.append(section)
        }

        guard !sections.isEmpty else { return nil }
        return TVTopShelfSectionedContent(sections: sections)
    }

    private static func load(_ fileName: String) -> [Entry] {
        // AppGroupResolver is shared with the app target (see project.yml) so
        // both sides resolve the SAME signer-assigned group at runtime.
        guard let file = AppGroupResolver.sharedFile(fileName),
              let data = try? Data(contentsOf: file),
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        return entries
    }

    /// One card: image, shape, and what Select and Play/Pause do.
    private static func makeItem(_ entry: Entry, scheme: String,
                                 shape: TVTopShelfSectionedItem.ImageShape,
                                 select: String, play: String) -> TVTopShelfSectionedItem {
        // Identifier scoped by shape: a title can be in both sections.
        let item = TVTopShelfSectionedItem(identifier: "\(shape.rawValue)|\(entry.id)")
        item.title = entry.title
        item.imageShape = shape
        if let urlString = entry.imageURL, let url = URL(string: urlString) {
            item.setImageURL(url, for: [.screenScale1x, .screenScale2x])
        }
        item.displayAction = link(entry, scheme: scheme, action: select).map { TVTopShelfAction(url: $0) }
        item.playAction = link(entry, scheme: scheme, action: play).map { TVTopShelfAction(url: $0) }
        return item
    }

    /// Everything the app needs to act on it, whatever it knows by then.
    private static func link(_ entry: Entry, scheme: String, action: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "shelf"
        let values: [(String, String?)] = [
            ("action", action), ("type", entry.type), ("id", entry.id), ("name", entry.title),
            ("season", entry.season.map(String.init)), ("episode", entry.episode.map(String.init)),
            // (The caption of an episode with no title is "S1:E3".)
            ("episodeTitle", entry.caption == entry.subtitle ? nil : entry.caption),
            ("profile", entry.profile.map(String.init))
        ]
        comps.queryItems = values.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        return comps.url
    }
}


private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
