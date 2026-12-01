import AetherEngine
import Foundation

/// Which audio and subtitle tracks a title plays with (CLAUDE.md, the
/// player's Languages): what was picked by hand for the title
/// (`PlaybackMemory`) first, then Settings → Playback — one language for
/// audio and subtitles, Original Audio, Subtitles Auto / Always / Off.
///
/// Only the rules: tracks in, a pick out. It never touches the engine; the
/// player applies what it returns (`PlayerController+Tracks`).
struct TrackChoice {
    let settings: PlayerSettings
    /// The title's picks by hand, if any.
    let memory: TitleMemory?
    /// The title's own language (TMDB's, lowercased), once known.
    let original: String?
    /// TMDB's Animation genre (Original Audio's Anime).
    let isAnimation: Bool

    /// What to do with the subtitles.
    enum SubtitlePick: Equatable {
        case keep
        case select(Int)
        case clear
    }

    /// Picture subtitles (PGS, VobSub, DVB): drawn as they are, unstyled.
    static let pictureCodecs: Set<String> = ["hdmv_pgs_subtitle", "pgssub", "dvd_subtitle", "dvb_subtitle"]

    // MARK: Before the tracks are known

    /// The load's audio languages, in order: the title's pick by hand, its
    /// original language (Original Audio), the language. Never the file's
    /// first track: that may be a dub.
    var audioLanguages: [String] {
        let wanted = [memory?.audioLanguage,
                      settings.originalAudio(original: original, animation: isAnimation),
                      settings.languageCode]
        var out: [String] = []
        for case let language? in wanted where !language.isEmpty && !out.contains(language) {
            out.append(language)
        }
        return out
    }

    /// The load's subtitle languages. Auto starts with none: it's decided
    /// once the audio is known (`autoSubtitle`).
    var subtitleLanguages: [String] {
        if let picked = memory?.subtitleLanguage { return picked == "off" ? [] : [picked] }
        return settings.subtitles == .always ? [settings.languageCode] : []
    }

    // MARK: Once the tracks are known

    /// Subtitles Auto, from the audio playing: not in the language, its full
    /// subtitles; in the language, only forced ones (signs, foreign lines).
    /// Never over a pick by hand. `replacing`: the audio changed, so what's
    /// on may go.
    func autoSubtitle(tracks: [TrackInfo], active: Int?, audio: TrackInfo?, replacing: Bool) -> SubtitlePick {
        guard settings.subtitles == .auto, memory?.subtitleLanguage == nil else { return .keep }
        let ours = tracks.filter { !$0.isCommentary && Self.speaks($0, settings.languageCode) }
        let wantForced = audioIsLanguage(audio)
        if let pick = Self.ranked(ours.filter { Self.isForced($0) == wantForced }).first {
            return pick.id == active ? .keep : .select(pick.id)
        }
        return replacing && active != nil ? .clear : .keep
    }

    /// The title's audio pick by hand, made true once the tracks are known:
    /// the load goes by tags only, so an untagged track is found here.
    func restoredAudio(tracks: [TrackInfo], active: Int?) -> Int? {
        guard let language = memory?.audioLanguage,
              let playing = tracks.first(where: { $0.id == active }), !Self.speaks(playing, language)
        else { return nil }
        return tracks.first { !$0.isCommentary && Self.speaks($0, language) }?.id
    }

    /// The title's subtitle pick by hand, made true once the tracks are
    /// known: the load prefers full tracks, so a forced one is set here.
    func restoredSubtitle(tracks: [TrackInfo], active: Int?) -> Int? {
        guard let language = memory?.subtitleLanguage, language != "off" else { return nil }
        let forced = memory?.subtitleForced ?? false
        if let on = tracks.first(where: { $0.id == active }),
           Self.speaks(on, language), Self.isForced(on) == forced { return nil }
        let theirs = tracks.filter { !$0.isCommentary && Self.speaks($0, language) }
        return (Self.ranked(theirs.filter { Self.isForced($0) == forced }).first
                ?? (active == nil ? Self.ranked(theirs).first : nil))?.id
    }

    /// TrueHD loses its objects in the audio bridge, so E-AC-3 Atmos in the
    /// same language plays instead. (Atmos is only confirmed while playing.)
    static func atmosInstead(of active: Int?, in tracks: [TrackInfo]) -> Int? {
        guard let playing = tracks.first(where: { $0.id == active }), playing.codec.lowercased() == "truehd"
        else { return nil }
        return tracks.first {
            $0.isAtmos && $0.codec.lowercased() == "eac3" && !$0.isCommentary && $0.language == playing.language
        }?.id
    }

    /// Is the audio in the language? A track tagged with none that doesn't
    /// say it is taken as the title's own language, else as the language.
    func audioIsLanguage(_ audio: TrackInfo?) -> Bool {
        let language = settings.languageCode
        guard let audio else { return true }
        if let tag = audio.language, !tag.isEmpty, tag.lowercased() != "und" {
            return AudioLanguageMatch.matches(code: tag, label: nil, preferred: language)
        }
        if AudioLanguageMatch.matches(code: nil, label: audio.name, preferred: language) { return true }
        guard let original else { return true }
        return AudioLanguageMatch.matches(code: original, label: nil, preferred: language)
    }

    // MARK: Tracks

    /// Forced subtitles: flagged, or saying so in their name ("Signs & Songs").
    static func isForced(_ track: TrackInfo) -> Bool {
        let name = track.name.lowercased()
        return track.isForced || name.contains("forced") || name.contains("signs")
    }

    /// In the file before the add-ons', text before pictures, plain before SDH.
    static func ranked(_ tracks: [TrackInfo]) -> [TrackInfo] {
        func rank(_ track: TrackInfo) -> Int {
            (track.isExternal ? 4 : 0) + (pictureCodecs.contains(track.codec) ? 2 : 0) + (track.isHearingImpaired ? 1 : 0)
        }
        return tracks.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    static func speaks(_ track: TrackInfo, _ language: String) -> Bool {
        AudioLanguageMatch.matches(code: track.language, label: track.name, preferred: language)
    }

    // MARK: The title's language

    /// The title's own language and whether it's animation (nil: TMDB doesn't
    /// say), from TMDB: a second at most, else nil (the player goes on without).
    static func titleLanguage(for meta: MetaItem) async -> (language: String?, animation: Bool?)? {
        let facts = await withTaskGroup(of: TMDBService.TitleFacts?.self) { group in
            group.addTask { await TMDBService.facts(for: meta) }
            group.addTask { try? await Task.sleep(for: .seconds(1)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let facts else { return nil }
        return (facts.language?.lowercased(), facts.isAnimation)
    }
}
