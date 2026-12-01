import AetherEngine
import UIKit

// Tracks: `TrackChoice` decides, these apply its picks to the engine.
extension PlayerController {
    /// The rules for this title as they stand: its picks by hand are read
    /// fresh, as a pick in the menus changes them.
    var trackChoice: TrackChoice {
        TrackChoice(settings: settings, memory: PlaybackMemory.memory(for: meta.id),
                    original: originalLanguage, isAnimation: isAnimation)
    }

    /// The title's own language and whether it's animation, for Original
    /// Audio and an untagged track (once a session).
    func learnOriginalLanguage() async {
        guard !originalLearned else { return }
        originalLearned = true
        let learned = await TrackChoice.titleLanguage(for: meta)
        originalLanguage = learned?.language
        isAnimation = learned?.animation
            ?? meta.genres?.contains { ["animation", "anime"].contains($0.lowercased()) } ?? false
    }

    /// Subtitles Auto, once the audio is known (`TrackChoice.autoSubtitle`).
    func autoSubtitles(_ engine: AetherEngine, replacing: Bool = false) {
        let audio = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }
        switch trackChoice.autoSubtitle(tracks: engine.subtitleTracks, active: engine.activeSubtitleTrackIndex,
                                        audio: audio, replacing: replacing) {
        case .keep: break
        case .select(let id): engine.selectSubtitleTrack(index: id)
        case .clear: engine.clearSubtitle()
        }
    }

    /// The title's picks by hand, made true once the tracks are known.
    func restorePicks(_ engine: AetherEngine) {
        let choice = trackChoice
        if let audio = choice.restoredAudio(tracks: engine.audioTracks, active: engine.activeAudioTrackIndex) {
            Task { try? await engine.selectAudioTrack(index: audio) }
        }
        if let subtitle = choice.restoredSubtitle(tracks: engine.subtitleTracks,
                                                  active: engine.activeSubtitleTrackIndex) {
            engine.selectSubtitleTrack(index: subtitle)
        }
    }

    /// E-AC-3 Atmos over TrueHD, once (`TrackChoice.atmosInstead`); never
    /// over a track picked by hand.
    func preferAtmos(_ engine: AetherEngine) {
        guard !audioPicked,
              let atmos = TrackChoice.atmosInstead(of: engine.activeAudioTrackIndex, in: engine.audioTracks)
        else { return }
        audioPicked = true
        Task { try? await engine.selectAudioTrack(index: atmos) }
    }
}
