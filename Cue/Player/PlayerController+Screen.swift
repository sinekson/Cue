import AVKit
import AetherEngine
import UIKit

// The screen: the tick, the overlay, the facts, subtitles drawn, the HUD.
extension PlayerController {
    func tick() {
        if away { return }
        if let engine {
            if streamLost(engine) { return }
            if engine.state == .ended { reachedEnd(engine); return }
            if !hasPlayed {
                var errored = false
                if case .error = engine.state { errored = true }
                if errored || Date().timeIntervalSince(loadStarted) > Self.firstFrameSeconds {
                    note(errored ? "error: \(engine.errorInfo?.message ?? "?")"
                                 : "no picture in \(Int(Self.firstFrameSeconds)) s")
                    linkFailed()
                    return
                }
            }
            // A resume reads near zero until its seek lands.
            if engine.state == .playing, engine.currentTime > 0, engine.currentTime >= resumeFloor - 5 {
                if !hasPlayed {
                    note(String(format: "first frame after %.1f s", Date().timeIntervalSince(loadStarted)))
                }
                hasPlayed = true
                reveal()
                resumeFloor = 0
                if mountPaused {
                    engine.pause()
                    engine.volume = 1
                }
                mountPaused = false
            }
            switch saving.tick(seconds: Self.tickInterval, hasPlayed: hasPlayed,
                               playing: engine.state == .playing, paused: engine.state == .paused) {
            case .none: break
            case .device: save(engine)
            case .deviceAndAccount: saveAndPush()
            }
            showSubtitle(engine)
            preferAtmos(engine)
            transport.tick()
            updateOverlay(engine)
            findNext(engine)
            updatePrompt(engine)
            if shelfOpen { showFacts(engine) }
        }
        let showHUD = failure != nil || PerformanceSettingsStore.shared.settings.showPlaybackHUD
        hud.isHidden = !showHUD
        guard showHUD else { return }
        hud.show(hudSections())
        let size = hud.sizeThatFits(CGSize(width: 900, height: view.bounds.height - 80))
        hud.frame = CGRect(x: 60, y: 40, width: size.width, height: size.height)
    }

    func updateOverlay(_ engine: AetherEngine) {
        let waiting = revealed && (!hasPlayed || episodeTask != nil || watch.dryAt != nil || engine.state == .seeking || engine.isBuffering)
        overlay.setBarFocused(barHasFocus)
        overlay.update(
            time: transport.time, duration: engine.duration,
            mark: transport.mark, waiting: waiting
        )
        let resident = engine.residentRanges
        overlay.setHeld(resident.isEmpty ? [position...max(position, engine.bufferedPosition)] : resident,
                        duration: engine.duration)
        let shown = !shelfOpen && !arriving && (menu != .none || transport.target != nil || revealed && !hasPlayed
            || transport.wantsShown)
        transport.noteShown(shown, byThemselves: menu == .none && !shelfOpen)
        overlay.setShown(shown)
        moveControls()
        placeSubtitles()
        let alpha: CGFloat = shown && !(transport.target != nil && transport.isDetached) ? 1 : 0
        if audioButton.alpha != alpha {
            UIView.animate(withDuration: Motion.fadeDuration) {
                for button in self.buttons { button.alpha = alpha }
            }
        }
        if !shelfOpen { shelf.move(to: alpha > 0 && hasPlayed ? .peek : .away) }
        overlay.setScrubbing(transport.isScrubbing, detached: transport.isDetached)
    }

    /// What's really playing, to check against what the stream claims.
    func showFacts(_ engine: AetherEngine) {
        typealias Fact = DetailsPage.Fact
        var left = [Fact(label: "Title", value: meta.name)]
        if let video, let season = video.season, let episode = video.episode {
            left.append(Fact(label: "Episode", value: "Season \(season), Episode \(episode)"))
        }
        left.append(Fact(label: "Add-on", value: entry.addonName))
        if let file = entry.stream.behaviorHints?.filename, !file.isEmpty {
            left.append(Fact(label: "File", value: file))
        }
        if engine.duration > 0 {
            let minutes = Int(engine.duration / 60)
            let length = minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
            left.append(Fact(label: "Length", value: length))
        }
        // As the source card says them.
        if let size = entry.facts.size { left.append(Fact(label: "File Size", value: size)) }
        let bytes = entry.stream.sizeBytes ?? 0
        let rate = entry.facts.bitrate
            ?? (bytes > 0 && engine.duration > 0 ? String(format: "%.2f Mbps", Double(bytes) * 8 / engine.duration / 1_000_000) : nil)
            ?? (engine.sourceVideoBitrate > 0 ? String(format: "%.2f Mbps", Double(engine.sourceVideoBitrate) / 1_000_000) : nil)
        if let rate { left.append(Fact(label: "Bitrate", value: rate)) }

        var right: [Fact] = []
        if let probe, probe.videoWidth > 0 {
            let tier = probe.videoWidth >= 3200 ? " (4K)" : probe.videoWidth >= 1800 ? " (1080p)"
                : probe.videoWidth >= 1200 ? " (720p)" : ""
            let video = [probe.videoCodecName.map(Self.codecName), "\(probe.videoWidth) × \(probe.videoHeight)\(tier)",
                         probe.videoFrameRate.map { String(format: "%.3g fps", $0) }]
            right.append(Fact(label: "Video", value: video.compactMap { $0 }.joined(separator: " · ")))
            var range = Self.rangeName(engine.videoFormat)
            if engine.videoFormat != probe.videoFormat {
                range += " (file: \(Self.rangeName(probe.videoFormat)))"
            } else if let profile = probe.dvProfile {
                range += " Profile \(profile)"
            }
            right.append(Fact(label: "Range", value: range))
        }
        if let audio = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }) {
            right.append(Fact(label: "Audio", value: audioFact(audio, engine)))
        }
        if let output = Self.audioOutput() { right.append(Fact(label: "Output", value: output)) }
        let subtitle = engine.subtitleTracks.first { $0.id == engine.activeSubtitleTrackIndex }
        right.append(Fact(label: "Subtitles", value: subtitle.map { "\(languageName($0.language)) · \(subtitleFormat($0.codec))" } ?? "Off"))
        if let container = engine.sourceContainerFormat.map(Self.containerName)
            ?? (engine.videoRoute == .remoteBypass ? "HLS" : nil) {
            right.append(Fact(label: "Container", value: container))
        }
        switch engine.videoRoute {
        case .software: right.append(Fact(label: "Decoding", value: "Software"))
        case .loopback, .remoteBypass: right.append(Fact(label: "Decoding", value: "Hardware"))
        default: break
        }
        shelf.details.show(left: left, right: right)
    }

    /// Where the sound goes, and as how many channels.
    static func audioOutput() -> String? {
        let session = AVAudioSession.sharedInstance()
        guard let port = session.currentRoute.outputs.first else { return nil }
        let channels = session.outputNumberOfChannels
        let layout = [1: "Mono", 2: "Stereo", 6: "5.1", 8: "7.1"][channels] ?? "\(channels) ch"
        switch port.portType {
        case .HDMI: return "HDMI · \(layout)"
        case .airPlay: return "AirPlay · \(port.portName)"
        default: return "\(port.portName) · \(layout)"
        }
    }

    /// libavformat's names ("matroska,webm") as people know them.
    static func containerName(_ format: String) -> String {
        let first = format.split(separator: ",").first.map(String.init) ?? format
        let names = ["matroska": "MKV", "mov": "MP4", "mpegts": "MPEG-TS", "avi": "AVI", "hls": "HLS", "flv": "FLV"]
        return names[first] ?? first.uppercased()
    }

    /// A bridged or decoded track has lost its objects, whatever the file says.
    func audioFact(_ track: TrackInfo, _ engine: AetherEngine) -> String {
        let channels = [1: "Mono", 2: "Stereo", 6: "5.1", 8: "7.1"][track.channels] ?? "\(track.channels) ch"
        let format = "\(Self.codecName(track.codec)) \(channels)"
        let objects = track.isAtmos ? "Atmos" : track.isDTSX ? "DTS:X" : nil
        switch engine.audioDelivery {
        case .streamCopy: return [format, objects].compactMap { $0 }.joined(separator: " ")
        case .bridged, .decoded: return format + (objects.map { ", as PCM, no \($0)" } ?? ", as PCM")
        default: return format
        }
    }

    static func codecName(_ codec: String) -> String {
        let names = ["h264": "H.264", "eac3": "E-AC-3", "ac3": "AC-3", "truehd": "TrueHD", "opus": "Opus", "flac": "FLAC"]
        return names[codec.lowercased()] ?? codec.uppercased()
    }

    static func rangeName(_ format: VideoFormat) -> String {
        switch format {
        case .sdr: return "SDR"
        case .hdr10: return "HDR10"
        case .hdr10Plus: return "HDR10+"
        case .dolbyVision: return "Dolby Vision"
        case .hlg: return "HLG"
        }
    }

    func audioTitle(_ track: TrackInfo) -> String {
        var title = languageName(track.language)
        if track.isCommentary { title += ", Commentary" }
        if track.isVisualImpaired { title += ", Audio Description" }
        return title
    }

    /// The format; the file's own title only where two tracks would read the same.
    func audioDetail(_ track: TrackInfo, among tracks: [TrackInfo]) -> String {
        let alike = tracks.filter { audioTitle($0) == audioTitle(track) && audioFormat($0) == audioFormat(track) }.count > 1
        return ((alike ? fileTitle(track).map { [$0] } ?? [] : []) + [audioFormat(track)]).joined(separator: " · ")
    }

    func audioFormat(_ track: TrackInfo) -> String {
        let codec = switch track.codec {
        case "eac3": "E-AC-3"
        case "ac3": "AC-3"
        case "truehd": "TrueHD"
        case "flac": "FLAC"
        case "opus": "Opus"
        default: track.codec.uppercased()
        }
        let channels = switch track.channels {
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 8: "7.1"
        default: "\(track.channels) ch"
        }
        let layout = track.isAtmos ? "Atmos" : track.isDTSX ? "DTS:X" : channels
        return "\(codec) \(layout)"
    }

    /// Untitled, the engine makes a name up: "ENG (subrip)".
    func fileTitle(_ track: TrackInfo) -> String? {
        guard track.name != languageName(track.language), !track.name.hasSuffix("(\(track.codec))") else { return nil }
        return track.name.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " · ")
    }

    func subtitleTitle(_ track: TrackInfo) -> String {
        var title = languageName(track.language)
        if track.isForced { title += ", Forced" }
        if track.isHearingImpaired { title += ", SDH" }
        if track.isCommentary { title += ", Commentary" }
        return title
    }

    func languageName(_ code: String?) -> String {
        guard let code, !code.isEmpty else { return "Unknown" }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// Low at rest; above whatever comes up, on the same spring. Gone while
    /// scrubbing: the line belongs to a moment left behind.
    func placeSubtitles() {
        var floor = overlay.isShown ? Self.subtitleClear : Self.subtitleRest
        if shelfOpen {
            floor = PlayerShelf.margin + PlayerShelf.height + 24
        } else if promptView.alpha > 0 {
            floor = max(floor, PlayerPrompt.bottom - controlsShift + promptView.bounds.height + 24)
        }
        if floor != subtitleFloor {
            subtitleFloor = floor
            UIView.animate(withDuration: Motion.presentDuration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0) {
                self.subtitles.transform = CGAffineTransform(translationX: 0, y: Self.subtitleRest - floor)
            }
        }
        let alpha: CGFloat = transport.isScrubbing ? 0 : 1
        if subtitles.alpha != alpha {
            UIView.animate(withDuration: Motion.fadeDuration) {
                self.subtitles.alpha = alpha
                self.fixedSubtitles.alpha = alpha
            }
        }
    }

    /// The ASS track on, kept across ticks; nil on anything else.
    func updateAssTrack(_ engine: AetherEngine) -> AssTrack? {
        let track = engine.subtitleTracks.first { $0.id == engine.activeSubtitleTrackIndex }
        guard let track, let header = track.assHeader ?? engine.sidecarASSHeader else {
            assTrack?.stop()
            assTrack = nil
            return nil
        }
        if assTrack?.trackID != track.id {
            assTrack?.stop()
            assTrack = AssTrack(trackID: track.id, header: header, fonts: engine.fontAttachments, host: fixedSubtitles) { [weak self, weak engine] in
                engine.flatMap { self?.subtitleTime($0) } ?? 0
            }
        }
        return assTrack
    }

    /// The engine's time, run on between its updates, with the delay.
    func subtitleTime(_ engine: AetherEngine) -> Double {
        let source = engine.clock.sourceTime
        let now = CACurrentMediaTime()
        if source != subtitleClock.time { (subtitleClock.time, subtitleClock.at) = (source, now) }
        var time = source
        if engine.state == .playing { time += min(now - subtitleClock.at, Self.subtitleClockReach) }
        // An update landing just behind isn't a step back; a seek is.
        if time < subtitleClock.shown, subtitleClock.shown - time < Self.subtitleClockReach { time = subtitleClock.shown }
        subtitleClock.shown = time
        return time - subtitleDelay
    }

    @objc func subtitleFrame() {
        guard let engine, subtitleTime(engine) >= nextSubtitleEdge else { return }
        showSubtitle(engine)
    }

    func showSubtitle(_ engine: AetherEngine) {
        let time = subtitleTime(engine)
        nextSubtitleEdge = engine.subtitleCues.reduce(.infinity) { edge, cue in
            min(edge, cue.startTime > time ? cue.startTime : .infinity, cue.endTime > time ? cue.endTime : .infinity)
        }
        let cues = engine.subtitleCues.filter { $0.startTime <= time && time < $0.endTime }
        var runs: [SubtitleText.Run]
        var top: [SubtitleText.Run] = []
        if let ass = updateAssTrack(engine) {
            (runs, top) = ass.dialogue(in: engine.subtitleCues, at: time)
        } else {
            runs = SubtitleText.joined(cues.compactMap { cue -> [SubtitleText.Run]? in
                switch cue.body {
                case .richText(let parts): parts.map { .init(text: $0.text, italic: $0.isItalic) }
                case .text(let line): [.init(text: Self.plain(line), italic: false)]
                case .image: nil
                }
            })
        }
        let image = cues.lazy.compactMap { cue -> SubtitleImage? in
            if case .image(let picture) = cue.body { return picture }
            return nil
        }.first

        let bounds = view.bounds
        let bottomChanged = subtitleText.show(runs, within: bounds.width * 0.7)
        let topChanged = subtitleTop.show(top, within: bounds.width * 0.7)
        if bottomChanged || topChanged { fitSubtitles() }

        if let image {
            subtitleImage.image = UIImage(cgImage: image.cgImage)
            subtitleImage.frame = CGRect(
                x: image.position.minX * bounds.width, y: image.position.minY * bounds.height,
                width: image.position.width * bounds.width, height: image.position.height * bounds.height
            )
        } else {
            subtitleImage.image = nil
        }
    }

    /// A line as it reads: no leftover tags.
    static func plain(_ line: String) -> String {
        line.replacingOccurrences(of: "<[^>]+>|\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\N", with: "\n")
    }

    /// The Playback HUD's sections (Settings → Developer): live numbers only;
    /// what the stream claims is the shelf's Details.
    func hudSections() -> [PlaybackHUD.Section] {
        typealias Row = PlaybackHUD.Row
        var sections: [PlaybackHUD.Section] = []
        if let failure { sections.append(.init(title: "Failed", rows: [Row(label: "Why", value: failure)])) }
        guard let engine else { return sections }
        let live = engine.liveTelemetry
        func mbps(_ value: Double?) -> String? { value.map { String(format: "%.1f Mbps", $0) } }
        func bytes(_ value: Int64?) -> String? {
            value.flatMap { $0 > 0 ? ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) : nil }
        }
        func join(_ parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: " · ") }

        // Video
        var video: [Row] = []
        let decode: String = switch engine.playbackBackend {
        case .native: "Hardware (VideoToolbox)"
        case .software: "Software (FFmpeg)"
        default: engine.playbackBackend.rawValue
        }
        video.append(Row(label: "Path", value: join([decode, engine.videoRoute.rawValue])))
        if let probe {
            video.append(Row(label: "Source", value: join([
                probe.videoCodecName.map { $0.uppercased() }, "\(probe.videoWidth)×\(probe.videoHeight)",
                probe.videoFrameRate.map { String(format: "%.3f fps", $0) },
                probe.isDolbyVision ? "DV" + (probe.dvProfile.map { " P\($0)" } ?? "") : nil,
                engine.sourceVideoBitrate > 0 ? String(format: "%.1f Mbps", Double(engine.sourceVideoBitrate) / 1e6) : nil,
            ])))
        }
        let manager = view.window?.avDisplayManager
        let screen = AetherEngine.displayCapabilities
        video.append(Row(label: "Showing", value: join([
            "\(engine.videoFormat)",
            engine.dolbyVisionConversion.map { "\($0)" },
            manager.map { $0.isDisplayCriteriaMatchingEnabled ? "Match Content on" : "Match Content off" },
            manager?.isDisplayModeSwitchInProgress == true ? "switching" : nil,
            screen.supportsDolbyVision ? "screen DV" : screen.supportsHDR10 ? "screen HDR10" : "screen SDR",
        ])))
        video.append(Row(label: "Frames", value: join([
            "dropped \(live?.droppedFrameCount.map(String.init) ?? "—")",
            live?.observedFps.map { String(format: "%.1f fps", $0) },
            live?.avSyncGapMs.map { String(format: "A/V %.0f ms", $0) },
            live?.displayCushionSeconds.map { String(format: "cushion %.2f s", $0) },
        ])))
        sections.append(.init(title: "Video", rows: video))

        // Network
        let ahead = engine.bufferedPosition - engine.currentTime
        sections.append(.init(title: "Network", rows: [
            Row(label: "Playing", value: join([mbps(live?.instantBitrateMbps).map { "\($0) now" },
                                               mbps(live?.averageBitrateMbps).map { "\($0) average" }])),
            Row(label: "Link", value: join([mbps(live?.networkThroughputMbps) ?? "idle",
                                            bytes(live?.demuxerBytesFetched).map { "\($0) fetched" }])),
            Row(label: "Ahead", value: join([
                engine.bufferedPosition > 0 ? String(format: "%.0f s", max(ahead, 0)) : nil,
                live?.forwardBufferSeconds.map { String(format: "player %.0f s", $0) },
                live?.readerWindowAheadBytes.map { bytes(Int64($0)).map { "reader \($0)" } ?? "" },
                bytes(live?.cachedBytes).map { "disk \($0) of \(bytes(Int64(Self.windowBytes)) ?? "")" },
            ])),
        ]))

        // Audio
        let audio = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }
        let session = AVAudioSession.sharedInstance()
        var sound: [Row] = [
            Row(label: "Track", value: audio.map { join([$0.codec.uppercased(), "\($0.channels) ch",
                                                       $0.isAtmos ? "Atmos" : $0.isDTSX ? "DTS:X" : nil,
                                                       $0.language]) } ?? "none"),
            Row(label: "Sent as", value: join([engine.audioDelivery.rawValue, engine.activeAudioDecoder,
                                               mbps(live?.audioBridgeBitrateMbps)])),
            Row(label: "Out", value: join([session.currentRoute.outputs.first?.portName,
                                           "\(session.outputNumberOfChannels) of \(session.maximumOutputNumberOfChannels) ch"])),
        ]
        if let objects = live?.objectAudio { sound.append(Row(label: "Objects", value: "\(objects)")) }
        sections.append(.init(title: "Audio", rows: sound))

        // Subtitles
        let subtitle = engine.subtitleTracks.first { $0.id == engine.activeSubtitleTrackIndex }
        let renderer: String? = subtitle.map { track in
            let codec = track.codec.lowercased()
            if codec.contains("pgs") || codec.contains("dvd") || codec.contains("dvb") { return "a picture, as drawn" }
            if codec == "ass" || codec == "ssa" { return assTrack != nil ? "ours, signs by libass" : "ours" }
            return "ours"
        }
        sections.append(.init(title: "Subtitles", rows: [
            Row(label: "Track", value: subtitle.map { join([subtitleFormat($0.codec), $0.language, renderer]) } ?? "off"),
        ]))

        // Session
        var rows = [
            Row(label: "State", value: join(["\(engine.state)", "\(Self.clock(engine.currentTime)) of \(Self.clock(engine.duration))"])),
            Row(label: "App", value: String(format: "%.0f MB · CPU %.0f %%", PlayerProbe.footprintMB(), PlayerProbe.cpuPercent())),
        ]
        if let error = engine.errorInfo { rows.append(Row(label: "Error", value: error.message)) }
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss"
        for (index, event) in history.reversed().enumerated() {
            rows.append(Row(label: index == 0 ? "History" : "", value: stamp.string(from: event.at) + "  " + event.text))
        }
        sections.append(.init(title: "Session", rows: rows))
        return sections
    }
}
