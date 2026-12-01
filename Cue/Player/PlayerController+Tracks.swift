import AetherEngine
import UIKit

// Tracks: audio and subtitles picked by the languages and the title's memory.
extension PlayerController {
    /// The title's own language and whether it's animation (TMDB's), for
    /// Original Audio and an untagged track; a second at most, else without.
    func learnOriginalLanguage() async {
        guard !originalLearned else { return }
        originalLearned = true
        let meta = meta
        let facts = await withTaskGroup(of: TMDBService.TitleFacts?.self) { group in
            group.addTask { await TMDBService.facts(for: meta) }
            group.addTask { try? await Task.sleep(for: .seconds(1)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        originalLanguage = facts?.language?.lowercased()
        isAnimation = facts?.isAnimation ?? meta.genres?.contains { ["animation", "anime"].contains($0.lowercased()) } ?? false
    }

    /// What was picked by hand for this title, then the original language
    /// (Original Audio), then the language. Never the file's first track:
    /// that may be a dub.
    func audioLanguages() -> [String] {
        let wanted = [PlaybackMemory.memory(for: meta.id)?.audioLanguage,
                      settings.originalAudio(original: originalLanguage, animation: isAnimation),
                      settings.languageCode]
        var out: [String] = []
        for case let language? in wanted where !language.isEmpty && !out.contains(language) {
            out.append(language)
        }
        return out
    }

    /// Auto starts with none: it's chosen once the audio is known (`autoSubtitles`).
    func subtitleLanguages() -> [String] {
        if let picked = PlaybackMemory.memory(for: meta.id)?.subtitleLanguage {
            return picked == "off" ? [] : [picked]
        }
        return settings.subtitles == .always ? [settings.languageCode] : []
    }

    /// Subtitles Auto, from the audio that plays: not the language, its full
    /// subtitles; the language, only forced ones (signs, foreign lines).
    /// Never over a pick by hand. `replacing`: the audio changed, so what's
    /// on may go.
    func autoSubtitles(_ engine: AetherEngine, replacing: Bool = false) {
        guard settings.subtitles == .auto, PlaybackMemory.memory(for: meta.id)?.subtitleLanguage == nil else { return }
        let language = settings.languageCode
        let ours = engine.subtitleTracks.filter { !$0.isCommentary && Self.speaks($0, language) }
        let wantForced = audioIsLanguage(engine)
        if let pick = Self.ranked(ours.filter { Self.isForced($0) == wantForced }).first {
            if pick.id != engine.activeSubtitleTrackIndex { engine.selectSubtitleTrack(index: pick.id) }
        } else if replacing, engine.activeSubtitleTrackIndex != nil {
            engine.clearSubtitle()
        }
    }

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

    /// The title's picks by hand, made true once the tracks are known: the
    /// load options go by tags only, so an untagged track or a forced one
    /// (the engine prefers full) is set here.
    func restorePicks(_ engine: AetherEngine) {
        guard let memory = PlaybackMemory.memory(for: meta.id) else { return }
        if let language = memory.audioLanguage,
           let active = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }),
           !Self.speaks(active, language),
           let track = engine.audioTracks.first(where: { !$0.isCommentary && Self.speaks($0, language) }) {
            Task { try? await engine.selectAudioTrack(index: track.id) }
        }
        guard let language = memory.subtitleLanguage, language != "off" else { return }
        let forced = memory.subtitleForced ?? false
        if let active = engine.subtitleTracks.first(where: { $0.id == engine.activeSubtitleTrackIndex }),
           Self.speaks(active, language), Self.isForced(active) == forced { return }
        let theirs = engine.subtitleTracks.filter { !$0.isCommentary && Self.speaks($0, language) }
        let pick = Self.ranked(theirs.filter { Self.isForced($0) == forced }).first
            ?? (engine.activeSubtitleTrackIndex == nil ? Self.ranked(theirs).first : nil)
        if let pick { engine.selectSubtitleTrack(index: pick.id) }
    }

    /// Is the audio playing in the language? A track that tags none and
    /// doesn't say it is taken as the title's own language, else as the language.
    func audioIsLanguage(_ engine: AetherEngine) -> Bool {
        let language = settings.languageCode
        guard let audio = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }) else { return true }
        if let tag = audio.language, !tag.isEmpty, tag.lowercased() != "und" {
            return AudioLanguageMatch.matches(code: tag, label: nil, preferred: language)
        }
        if AudioLanguageMatch.matches(code: nil, label: audio.name, preferred: language) { return true }
        guard let originalLanguage else { return true }
        return AudioLanguageMatch.matches(code: originalLanguage, label: nil, preferred: language)
    }

    /// TrueHD loses its objects in the bridge, so E-AC-3 Atmos in the same
    /// language plays instead. Atmos is confirmed during playback, hence here.
    func preferAtmos(_ engine: AetherEngine) {
        guard !audioPicked,
              let active = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }),
              active.codec.lowercased() == "truehd",
              let atmos = engine.audioTracks.first(where: {
                  $0.isAtmos && $0.codec.lowercased() == "eac3" && !$0.isCommentary
                      && $0.language == active.language
              }) else { return }
        audioPicked = true
        Task { try? await engine.selectAudioTrack(index: atmos.id) }
    }
}
