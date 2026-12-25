import SwiftUI

// The root's way into the player: the stage, the source list, resuming
// from Continue Watching.
extension RootView {
    /// Plays a picked link — from its saved position, or from the start.
    func play(_ meta: MetaItem, _ video: MetaVideo?, _ entry: StreamEntry, _ all: [StreamEntry],
                      fromStart: Bool, pickedByHand: Bool = false) {
        let key = ProgressStore.key(metaID: meta.id, video: video)
        // The test stream (Debug) as the demo: from the start, nothing saved.
        startPlayback(PlaybackRequest(meta: meta, video: video, entry: entry, allEntries: all,
                                      resumePosition: fromStart || entry.isTest ? nil
                                          : progressStore.progress(for: key)?.positionSeconds,
                                      pickedByHand: pickedByHand,
                                      isDemo: entry.isTest))
    }

    /// In and out at once: the fades are the stage's and the player's own.
    func startPlayback(_ request: PlaybackRequest) {
        PlayStage.shared.show(request.meta, request.video)
        setPlayback(request)
    }

    func setPlayback(_ request: PlaybackRequest?) {
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { playback = request }
    }

    /// Before its first frame the stage is still under the player: Back from
    /// a picked link lands on the list, else it goes.
    func playerClosed() {
        if sourcePicker.request != nil { sourcePicker.picked = false } else { stage.leave() }
    }

    /// Continue Watching's Select and Start Over: into the stage as into
    /// Details (`DetailTransition.openStage`). The stored row canonicalized
    /// first (`tmdb:` ids to IMDb's: Cinemeta and Torrentio only speak `tt`).
    /// `fromCard: false`: from the Top Shelf, no card on screen to grow out
    /// of; `covered` puts the page under it right once it's out of sight.
    func resume(_ progress: WatchProgress, fromBeginning: Bool = false, fromCard: Bool = true,
                covered: @escaping () -> Void = {}) {
        DetailTransition.shared.openStage(ContinueActions.title(progress), fromCard: fromCard) { picture in
            covered()
            let (meta, video) = await progressStore.playIdentity(for: progress)
            await Self.stageReady(meta)
            // Always a fresh link, the first one, as Play: a remembered URL expires.
            PlayLauncher.shared.play(meta, video, fromStart: fromBeginning, art: picture,
                                     grown: true)
        }
    }

    /// Play/Pause on a title's card (`PlayButton`): into the stage as
    /// Continue Watching's Select, playing what Details' Play would (a
    /// show's next episode, `SeriesEpisodes.playTarget`), or held, its
    /// source list.
    func playTitle(_ item: MetaItem, sources: Bool, fromCard: Bool = true, covered: @escaping () -> Void = {}) {
        DetailTransition.shared.openStage(item, fromCard: fromCard) { picture in
            covered()
            let meta = await SeriesEpisodes.fullMeta(for: item, addonManager: addonManager)
            let video = meta.isSeries
                ? SeriesEpisodes.playTarget(meta.id, in: SeriesEpisodes.inPlayOrder(meta),
                                            progress: progressStore, watched: watched) : nil
            await Self.stageReady(meta)
            // A show with no episodes known: its list says so.
            if sources || (meta.isSeries && video == nil) {
                SourcePicker.shared.open(meta, video, fresh: true, art: picture, grown: true)
            } else {
                PlayLauncher.shared.play(meta, video, art: picture, grown: true)
            }
        }
    }

    /// What the stage draws over the card decoded before it's shown under
    /// the cover (its logo), so its parts appear whole.
    static func stageReady(_ meta: MetaItem) async {
        guard let logo = meta.logo ?? BillboardPicks.metaHubLogo(meta.id) else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = await ImageCache.shared.preload(logo, maxDimension: PictureSize.logo) }
            group.addTask { try? await Task.sleep(for: .seconds(1)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// The source list on the stage.
    func sources(_ request: SourcePicker.Request, _ place: PlayerSheet.Place) -> some View {
        SourcePanel(meta: request.meta, video: request.video, fresh: request.fresh, place: place,
                    onPlay: { entry, all in
            sourcePicker.picked = true
            stage.note = nil
            play(request.meta, request.video, entry, all, fromStart: request.fromStart, pickedByHand: true)
        }, onClose: { sourcePicker.back() })
        .id(request.id)
        .ignoresSafeArea()
    }

    /// Continue Watching hold → "Choose Source": the source picker, through
    /// the SAME identity repair as a resume (`tmdb:` metaIDs, rows typed "tv",
    /// synced rows missing season/episode) — the raw stored row found no
    /// sources.
    func playManuallyFromProgress(_ progress: WatchProgress) {
        // Into the stage as into Details; Back fades off.
        DetailTransition.shared.openStage(ContinueActions.title(progress)) { picture in
            let (meta, video) = await progressStore.playIdentity(for: progress)
            await Self.stageReady(meta)
            SourcePicker.shared.open(meta, video, fresh: true, art: picture, grown: true)
        }
    }
}
