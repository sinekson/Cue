import Foundation

/// A parsed incoming deep link. Mirrors the Android DeepLinkParser: `cue://`
/// links open a title; `stremio://…/manifest.json` installs an addon.
enum DeepLink: Equatable {
    /// Open or play a title: the Top Shelf's cards, or a plain link to its
    /// Details. Its id is a Stremio one (`tt…` or `tmdb:<n>`).
    case title(TopShelfPress)
    /// Install a Stremio/Cue addon from its manifest URL.
    case addonInstall(url: String)

    static func details(type: String, id: String) -> DeepLink {
        .title(TopShelfPress(action: .detail, type: type, id: id))
    }
}

/// The URL scheme that reaches THIS install (used by the Top Shelf extension).
///
/// Not `cue`: that scheme is declared by every build of this app that has
/// ever been sideloaded onto the box, and tvOS resolves a shared scheme to
/// whichever one it likes. The second URL type in Info.plist is
/// the bundle id, which is unique per install; read it from the Info.plist
/// rather than from `Bundle.main.bundleIdentifier`, because the SYSTEM
/// registers what the plist says and a re-signing tool that rewrites the id
/// leaves the plist's scheme as the one that actually routes.
enum AppCallbackScheme {
    static let value: String = {
        let fallback = "cue"
        guard let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        else { return fallback }
        let schemes = types.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
        // The shared ones are the generic names; anything else is ours alone.
        return schemes.first { $0 != "cue" && $0 != "stremio" } ?? fallback
    }()
}

enum DeepLinkService {
    static func parse(_ url: URL) -> DeepLink? {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        // Path segments without the leading slash.
        let segments = url.path.split(separator: "/").map(String.init)

        if scheme == "stremio" {
            // stremio://<addon-host>/manifest.json → install.
            return looksLikeAddonHost(host) ? .addonInstall(url: httpsManifest(from: url)) : nil
        }
        // Both accepted: "cue" is current, "orivio" stays valid for links
        // (and Top Shelf entries) saved before the rename.
        // …and the install-unique callback scheme, which the Top Shelf
        // extension uses.
        guard scheme == "cue" || scheme == "orivio"
                || scheme == AppCallbackScheme.value.lowercased() else {
            // A bare https manifest link also installs.
            if scheme == "https", url.absoluteString.lowercased().hasSuffix("manifest.json") {
                return .addonInstall(url: url.absoluteString)
            }
            return nil
        }

        let query = queryParams(url)
        switch host {
        case "shelf":
            guard let type = firstParam(query, "type"), let id = metaID(query) else { return nil }
            return .title(TopShelfPress(
                action: firstParam(query, "action").flatMap(TopShelfPress.Action.init) ?? .detail,
                type: normalizeType(type), id: id, name: query["name"] ?? "",
                season: query["season"].flatMap { Int($0) }, episode: query["episode"].flatMap { Int($0) },
                episodeTitle: firstParam(query, "episodetitle"),
                profile: query["profile"].flatMap { Int($0) }))
        case "meta":
            if let type = firstParam(query, "type", "mediatype", "media_type"),
               let id = metaID(query) {
                return .details(type: normalizeType(type), id: id)
            }
            return metaFromPath(segments)
        case "detail", "details", "open", "watch":
            return metaFromPath(segments)
        case "imdb", "tmdb":
            guard let raw = segments.first else { return nil }
            let type = normalizeType(firstParam(query, "type", "mediatype", "media_type") ?? "movie")
            let id = host == "tmdb" ? "tmdb:\(raw)" : raw
            return .details(type: type, id: id)
        case "movie", "movies", "film", "series", "show", "tv":
            guard let raw = segments.first else { return nil }
            return .details(type: normalizeType(host), id: normalizeID(raw))
        default:
            if looksLikeAddonHost(host) {
                return .addonInstall(url: httpsManifest(from: url))
            }
            return nil
        }
    }

    // MARK: Helpers

    private static func metaFromPath(_ segments: [String]) -> DeepLink? {
        guard segments.count >= 2 else { return nil }
        let type = normalizeType(segments[0])
        let id = normalizeID(segments[1])
        return type.isEmpty || id.isEmpty ? nil : .details(type: type, id: id)
    }

    private static func metaID(_ query: [String: String]) -> String? {
        if let imdb = firstParam(query, "id", "imdb", "imdbid", "imdb_id"), !imdb.isEmpty {
            return normalizeID(imdb)
        }
        if let tmdb = firstParam(query, "tmdb", "tmdbid", "tmdb_id"), !tmdb.isEmpty {
            return "tmdb:\(tmdb)"
        }
        return nil
    }

    private static func normalizeType(_ value: String) -> String {
        switch value.trimmingCharacters(in: .whitespaces).lowercased() {
        case "series", "show", "tv", "shows": return "series"
        case "movie", "movies", "film": return "movie"
        default: return value.lowercased()
        }
    }

    /// A bare TMDB numeric id becomes `tmdb:<n>`; everything else passes through.
    private static func normalizeID(_ value: String) -> String {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("tt") || v.hasPrefix("tmdb:") || v.contains(":") { return v }
        if Int(v) != nil { return "tmdb:\(v)" }
        return v
    }

    /// Deliberately loose — any dotted host counts, because addon links come
    /// from every corner of the Stremio ecosystem and a stricter test would
    /// reject legitimate ones.
    ///
    /// That breadth is the reason `.addonInstall` is NOT self-authorizing: this
    /// is reachable from any `stremio://<dotted-host>`, any
    /// `https://…manifest.json`, and the `cue://` catch-all, i.e. from any
    /// app or QR code that can make tvOS open a URL. The install itself is
    /// gated on an explicit confirmation naming the add-on (see
    /// `requestAddonInstall` in CueApp) — parsing a link must never be
    /// taken as consent to install one.
    private static func looksLikeAddonHost(_ host: String) -> Bool {
        host.contains(".")
    }

    private static func httpsManifest(from url: URL) -> String {
        var s = url.absoluteString
        if let range = s.range(of: "://") { s.replaceSubrange(s.startIndex..<range.lowerBound, with: "https") }
        return s
    }

    private static func queryParams(_ url: URL) -> [String: String] {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [:] }
        var out: [String: String] = [:]
        for item in items where item.value != nil { out[item.name.lowercased()] = item.value }
        return out
    }

    private static func firstParam(_ query: [String: String], _ keys: String...) -> String? {
        for key in keys { if let v = query[key.lowercased()], !v.isEmpty { return v } }
        return nil
    }
}
