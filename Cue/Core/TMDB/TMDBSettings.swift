import Foundation
import UIKit
import Vision

/// TMDB settings, mirroring the Android `TmdbSettings`. Persisted locally;
/// governs metadata enrichment and whether TMDB collection sources resolve.
struct TMDBSettings: Codable, Equatable {
    var enabled: Bool = false
    var enrichContinueWatching: Bool = true
    var language: String = "en"
    // Granular enrichment toggles (mirror Android's per-section TMDB switches).
    var useCredits: Bool = true
    var useTrailers: Bool = true
    var useMoreLikeThis: Bool = true
    /// Country / spoken-language detail fields.
    var useDetails: Bool = true
    /// Release-date field.
    var useReleaseDates: Bool = true
    /// Production companies row.
    var useProductions: Bool = true
    /// Collection ("part of…") row and its parts.
    var useCollections: Bool = true
    /// Per-episode ratings + air dates.
    var useEpisodes: Bool = true
    /// The viewer's OWN TMDB v3 API key. There is no app-embedded key any
    /// more — TMDB keys are per-account and free, and one shared key meant
    /// every install competed for the same rate limit. Optional so blobs
    /// written before this field existed (and by other Cue clients) still
    /// decode; nil and "" both mean "not configured".
    var apiKey: String?

    static let `default` = TMDBSettings()

    /// Trimmed key, or "" when unset.
    var trimmedAPIKey: String {
        (apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// TMDB can answer: a key means on. (`enabled` and the `use…` switches
    /// are only kept for the account's settings round-trip — Cue has no
    /// switches for them.)
    var isUsable: Bool { !trimmedAPIKey.isEmpty }
}

@MainActor
final class TMDBSettingsStore: ObservableObject {
    @Published var settings: TMDBSettings {
        didSet {
            guard settings != oldValue else { return }
            save()
            TMDBService.preferredLanguage = settings.language
            TMDBService.apiKey = effectiveAPIKey
            if !applyingRemote { onLocalChange?() }
        }
    }

    /// Fired on a local (user-driven) change so the sync manager can push it up.
    var onLocalChange: (() -> Void)?
    private var applyingRemote = false

    private static let key = "cue.tmdb.settings.v1"

    /// PER PROFILE (upstream scopes `tmdb_settings` per profile): each profile
    /// keeps its own language, enrichment switches — and, on tvOS, its own
    /// key, since keys here are the viewer's personal TMDB login. The legacy
    /// device-wide blob (key included) goes to the PRIMARY profile; other
    /// profiles start unconfigured and enter their own key in Settings →
    /// Integrations → TMDB (Trakt-switch semantics).
    private(set) var profileID: Int

    /// The active profile's own key, or Primary's when this profile hasn't
    /// set one of its own (Cue-only fallback; never written into this
    /// profile's synced settings).
    var effectiveAPIKey: String {
        let own = settings.trimmedAPIKey
        if !own.isEmpty || profileID == 1 { return own }
        return Self.load(profile: 1).trimmedAPIKey
    }

    init() {
        profileID = ProfileScopedDefaults.activeProfileID
        settings = Self.load(profile: profileID)
        // A key that predates "a key means on" — flip it on rather than leaving
        // the viewer with a configured, silent TMDB.
        if !settings.enabled, !settings.trimmedAPIKey.isEmpty { settings.enabled = true }
        // Localize every TMDB request from launch (get() reads this global).
        TMDBService.preferredLanguage = settings.language
        // Same for the key: every request reads it off the service.
        TMDBService.apiKey = effectiveAPIKey
    }

    private static func load(profile: Int) -> TMDBSettings {
        if let data = ProfileScopedDefaults.data(key, profile),
           let decoded = try? JSONDecoder().decode(TMDBSettings.self, from: data) {
            return decoded
        }
        return .default
    }

    /// Point the store at a profile. The `settings` didSet re-points the
    /// service globals (key + language), so requests speak for the new
    /// profile immediately.
    func setProfile(_ id: Int) {
        guard id != profileID else { return }
        profileID = id
        applyingRemote = true
        settings = Self.load(profile: id)
        applyingRemote = false
    }

    func forgetProfile(_ id: Int) {
        ProfileScopedDefaults.forget([Self.key], profile: id)
        if id == profileID {
            applyingRemote = true
            settings = Self.load(profile: id)
            applyingRemote = false
        }
    }

    /// Save a key. Turning TMDB on is part of saving one: there is no reason to
    /// enter a key except to use it, and the extra switch was a trap.
    func setAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = settings
        next.apiKey = trimmed
        if !trimmed.isEmpty { next.enabled = true }
        settings = next
    }

    /// Apply settings pulled from the account without echoing them back up.
    func applyRemote(_ new: TMDBSettings) {
        var new = new
        // Never let a remote blob ERASE the key. Older clients (and Android)
        // write this struct without an `apiKey` field at all, so taking the
        // remote value wholesale would wipe the key this device just had
        // typed into it the moment any other device pushed its preferences.
        // A remote key that IS present is a real change and wins.
        if new.trimmedAPIKey.isEmpty {
            new.apiKey = settings.apiKey
            // ...and neither can it meaningfully say whether TMDB is ON. A
            // client that knows nothing about per-viewer keys writes its own
            // `enabled`, and letting that land would switch TMDB off for every
            // collection here on the next sync, for no reason the viewer could
            // see. An explicit off still syncs from any client that carries a
            // key, which is every client that can actually use TMDB.
            new.enabled = settings.enabled
        }
        guard new != settings else { return }
        applyingRemote = true
        settings = new
        applyingRemote = false
    }

    /// Enabled AND configured. Callers gate TMDB features on this, so turning
    /// the switch on without a key never advertises sources that can't load.
    var isEnabled: Bool { !effectiveAPIKey.isEmpty }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(
            data, forKey: ProfileScopedDefaults.key(Self.key, profileID))
    }
}
