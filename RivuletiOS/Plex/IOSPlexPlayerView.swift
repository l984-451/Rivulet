// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Combine
import Sentry
import SwiftUI
import UIKit

/// A Plex item on the iOS player: timeline reports, skip markers and Up Next.
/// Owned by `IOSPlaybackController`, so it keeps reporting while in PiP.
@MainActor
final class IOSPlexPlayback: ObservableObject, IOSPlaybackSession {
    /// Shared with the tvOS Startup Controls setting through iCloud.
    static let hidePlaybackControlsOnStartKey = "hidePlaybackControlsOnStart"

    let player = AetherPlayer()
    let startsWithControlsHidden = SettingsStore.bool(hidePlaybackControlsOnStartKey, default: false)
    @Published private(set) var request: PlexPlaybackRequest
    @Published private(set) var cinemaClip: PlexMetadata?
    @Published private(set) var nextEpisode: PlexMetadata?
    /// Server stream ids picked on a transcode.
    @Published private(set) var chosenAudioID: Int?
    @Published private(set) var chosenSubtitle: SubtitlePick?
    var onItemChange: (() -> Void)?
    /// A playlist plays through this instead of the show's next episode.
    @Published private(set) var queue: PlayQueue<PlexMetadata>?
    /// The server's reason when it ended this play session (dashboard Stop, paused too long; #403).
    @Published private(set) var serverStopReason: String?
    /// The server's refusal from its last decision (Plex Pass needed, no way to convert): shown when it
    /// blocks the stream, or when the load fails after it.
    @Published private(set) var serverRefusal: ServerRefusal?
    /// A fallback reload is under way: the failure that started it is not shown over it.
    @Published private(set) var isFallingBack = false
    /// A passing note for the player, such as why a transcode plays instead of the file.
    @Published private(set) var notice: PlaybackNotice?
    /// The last position the stream played at, which a failure may have zeroed on the engine.
    private var lastPlayhead: TimeInterval = 0

    private let plex: any PlayerBackend
    private var skippedMarkerIDs: Set<String> = []
    private var reportedStopped: Bool { timeline.isStopped }
    private var ended = false
    private var cinemaClipID: UUID?
    private var cinemaClipCompletion: AsyncStream<Void>.Continuation?
    var fetchCinemaClips: (PlexPlaybackRequest, Int, Bool) async throws -> [PlexMetadata] = { request, count, preRolls in
        guard let key = request.item.ratingKey else { return [] }
        return try await PlexNetworkManager.shared.cinemaExtras(
            serverURL: request.serverURL, authToken: request.token, ratingKey: key, count: count, includePreRolls: preRolls)
    }
    var loadCinemaClip: (AetherPlayer, URL, [String: String]) async throws -> Void = { player, url, headers in
        try await player.load(url: url, headers: headers)
    }
    private let playbackReports = PlaybackReportQueue()
    private var reportPosition = PlaybackReportPosition()
    /// Titles played in a row by the countdown; the Autoplay Limit stops the chain.
    private var episodesInARow = 1
    private var nextLookupTask: Task<Void, Never>?
    private var nextTask: Task<Void, Never>?
    /// The outgoing item has reported stopped and the next one is being prepared: it must not reopen.
    private var switchingItem = false
    private var reloadTask: Task<Void, Never>?
    private var longStallTask: Task<Void, Never>?
    private var transcodeStartWatch: Task<Void, Never>?
    private lazy var timeline: PlaybackTimeline = {
        let timeline = PlaybackTimeline(reports: playbackReports, position: { [weak self] in self?.player.currentTime ?? 0 }) { [weak self] state, time in
            guard let self else { return { nil } }
            let request = request, plex = plex
            let position = reportPosition.resolve(time, isLoading: player.state == .loading,
                                                  isStarting: player.isStarting, hasStarted: playbackStart.streamHasPlayed)
            TraktScrobbler.shared.report(request, state: state, at: position)
            return { await plex.reportProgress(for: request, time: position, state: state.rawValue) }
        }
        timeline.onTerminated = { [weak self] in self?.endForServerTermination($0) }
        // The server took back direct play mid-play (#572): its transcode carries on from the playhead.
        timeline.onDirectPlayWithdrawn = { [weak self] reason in
            guard let self else { return }
            guard let step = fallBackToTranscode() else { return endForServerTermination(reason) }
            notice = ServerRefusal.directPlayRefusedNotice(convertingTo: step)
        }
        return timeline
    }()
    private var stallTracker = StallTracker()
    private var stuckWatch = StuckPlaybackWatch()
    /// The player-menu pick; nil follows the Home or Away setting, item by item.
    private var sessionQuality: StreamingQuality?
    /// Server stream ids a fresh load still has to select on the engine.
    private var pendingEngineAudio: Int?
    private var pendingEngineSubtitle: SubtitlePick?
    private var playbackStart = PlaybackStartState()
    private var didFallBack = false
    /// Subtitles turned off in the player hold for this title, whatever the saved mode.
    private var subtitlesPickedOff = false
    /// A direct-play title still to pick its starting tracks once the engine lists them.
    private var needsStartingTracks = false
    private var cancellables = Set<AnyCancellable>()

    private let loadPlayer: (AetherPlayer, PlexPlaybackRequest, Bool, Int?) async throws -> Void

    init(request: PlexPlaybackRequest, plex: any PlayerBackend, queue: PlayQueue<PlexMetadata>? = nil,
         loadPlayer: @escaping (AetherPlayer, PlexPlaybackRequest, Bool, Int?) async throws -> Void = { player, request, keepingTransport, audioStreamIndex in
             try await player.load(url: request.url, headers: request.headers, startTime: request.startTime,
                                   externalSubtitles: request.sidecarSubtitles, audioStreamIndex: audioStreamIndex,
                                   keepingTransport: keepingTransport, stackedParts: request.stackedParts)
         }) {
        self.request = request
        self.plex = plex
        self.queue = queue
        self.loadPlayer = loadPlayer
        observePlayer()
    }

    var nowPlayingItem: IOSNowPlaying.Item {
        let item = cinemaClip ?? request.item
        return IOSNowPlaying.Item(
            title: item.displayTitle,
            subtitle: item.subtitle,
            artworkURL: request.localArtworkURL ?? plex.artworkURL(for: item, kind: .poster, width: 600, height: 900),
            isLive: false
        )
    }

    func begin() async {
        await playCinemaExtras()
        guard canLoad else { return }
        lookUpNextEpisode()
        await load(startsItem: true)
    }

    func end() {
        ended = true
        cinemaClipCompletion?.finish()
        WatchTogetherClient.shared.playbackClosed(self)
        upNext.reset()
        nextLookupTask?.cancel()
        nextTask?.cancel()
        reloadTask?.cancel()
        longStallTask?.cancel()
        transcodeStartWatch?.cancel()
        timeline.transportChanged(.other)
        releaseThumbnails()
        let finish = finishItem(at: player.currentTime)
        let plex = plex
        let request = request
        // Repaint only after the stopped report and scrobble land.
        Task {
            await finish?.value
            await TraktScrobbler.shared.drain()
            await plex.watchStateDidChange()
        }
        // After the stopped report, so a provider's stop carries the real position.
        Task {
            await finish?.value
            await plex.stopTranscode(request)
        }
    }

    func screen(_ controller: IOSPlaybackController) -> AnyView {
        AnyView(IOSPlexPlayerScreen(session: self, player: player, controller: controller))
    }

    // MARK: - Cinema extras

    /// Keep the prepared movie intact so the chosen version, quality and tracks survive the clips.
    private func playCinemaExtras() async {
        let count = CinemaExtras.count
        let playPreRolls = CinemaExtras.playPreRolls
        guard canLoad, request.providerPlayback == nil, !request.isLocal,
              CinemaExtras.applies(type: request.item.type, startOffset: request.startTime,
                                   inPlaylist: queue != nil, count: count, playPreRolls: playPreRolls),
              WatchTogetherSession.shared.code == nil,
              let clips = try? await fetchCinemaClips(request, count, playPreRolls),
              WatchTogetherSession.shared.code == nil else { return }

        for clip in clips {
            guard canLoad else { return }
            guard let part = clip.Media?.first?.Part?.first?.key,
                  let url = PlexSession.directPlayURL(serverURL: request.serverURL, token: request.token, partKey: part)
            else { continue }
            await playCinemaClip(clip, url: url)
        }
        guard canLoad, cinemaClip != nil else { return }
        // A skipped clip may still be playing while the movie opens its server session.
        if player.state == .playing { player.pause() }
        if case .failed = player.state { player.stop() }
        cinemaClip = nil
        onItemChange?()
    }

    private func playCinemaClip(_ clip: PlexMetadata, url: URL) async {
        cinemaClipID = UUID()
        let (completion, advance) = AsyncStream<Void>.makeStream()
        cinemaClipCompletion = advance
        cinemaClip = clip
        onItemChange?()
        let observation = player.$state.dropFirst().sink { state in
            switch state {
            case .ended, .failed: advance.finish()
            default: break
            }
        }
        defer {
            observation.cancel()
            advance.finish()
            cinemaClipCompletion = nil
            cinemaClipID = nil
        }
        // Beside the wait, so Skip and Close work while the clip is still opening.
        let loading = Task {
            do {
                try await loadCinemaClip(player, url, request.headers)
                if player.audioIsDropped { advance.finish() }
            } catch {
                // Failed extras are optional. Continue with the next clip or the movie.
                advance.finish()
            }
        }
        var iterator = completion.makeAsyncIterator()
        _ = await iterator.next()
        loading.cancel()
        // A clip dropped while opening must not start over what follows.
        if !canLoad || player.state == .loading || player.state == .idle { player.stop() }
    }

    var cinemaSkipAction: IOSPlayerContextualAction? {
        guard let clip = cinemaClip, let id = cinemaClipID else { return nil }
        return IOSPlayerContextualAction(
            title: clip.isCinemaTrailer ? String(localized: "Skip Trailer") : String(localized: "Skip Pre-Roll"),
            systemImage: "forward.end.fill",
            action: { [weak self] in
                guard let self, cinemaClipID == id else { return }
                cinemaClipCompletion?.finish()
            },
            requiresControls: true
        )
    }

    // MARK: - Loading

    private var canLoad: Bool { !ended && serverStopReason == nil && !Task.isCancelled }

    /// `startsItem` picks the title's starting tracks from Plex's per-item picks and the saved intents.
    private func load(keepingTransport: Bool = false, startsItem: Bool = false) async {
        guard canLoad else { return }
        let loadingRequest = request
        stallTracker.noteSeekOrLoad(at: .now)
        timeline.begin()
        let session = playbackReports.session
        playbackStart.beginLoad(startsItem: startsItem)
        if startsItem {
            reportPosition = PlaybackReportPosition(startTime: request.startTime ?? 0)
            lastPlayhead = 0
            subtitlesPickedOff = false
            needsStartingTracks = !isTranscoding
            // Plex reads the part's selection when a transcode session starts.
            if isTranscoding {
                let start = TrackIntentResolver.startingPlexSelection(streams: plexStreams)
                if start.audio != request.selectedPlexStreamID(streamType: 2)
                    || start.subtitle != SubtitlePick(request.selectedPlexStreamID(streamType: 3)) {
                    await plex.selectStream(start, in: loadingRequest)
                    guard canLoad, playbackReports.session === session else {
                        await plex.discardPreparedPlayback(loadingRequest, replacing: playbackReports.session === session ? nil : request)
                        return
                    }
                }
                chosenAudioID = start.audio
                chosenSubtitle = start.subtitle
            }
        }
        // A TV known to refuse this format gets the conversion at once.
        if startsItem, convertForTV() {
            awaitsTVConversion = true
            return
        }
        // A transcode's text subtitle arrives as a WebVTT rendition nothing selects; the file
        // opens on its default tracks, so picks made on a transcode carry back.
        pendingEngineAudio = isTranscoding ? nil : chosenAudioID
        pendingEngineSubtitle = isTranscoding ? selectedSubtitleID.map(SubtitlePick.track) : chosenSubtitle
        guard canLoad, playbackReports.session === session else {
            await plex.discardPreparedPlayback(loadingRequest, replacing: playbackReports.session === session ? nil : request)
            return
        }
        let refusal = await plex.openPlaySession(loadingRequest)
        guard canLoad, playbackReports.session === session else {
            await plex.discardPreparedPlayback(loadingRequest, replacing: playbackReports.session === session ? nil : request)
            return
        }
        // The server won't send this file, so its transcode plays instead.
        if refusal?.reason == .directPlayRefused, let step = fallBackToTranscode() {
            notice = ServerRefusal.directPlayRefusedNotice(convertingTo: step)
            return
        }
        // The server says no, so a transcode would only fail: a quality step plays the file instead,
        // and the refusal is kept only when shown, so its card never covers the file taking over.
        if let refusal, refusal.blocksTranscode, fallBackToOriginal(at: loadingRequest.startTime) {
            serverRefusal = nil
            return
        }
        serverRefusal = refusal?.reason == .directPlayRefused ? nil : refusal
        if refusal?.blocksTranscode == true {
            player.stop()
            return
        }
        try? await loadPlayer(player, loadingRequest, keepingTransport, openingAudioStreamIndex)
        guard canLoad, playbackReports.session === session else {
            if playbackReports.session === session { player.stop() }
            await plex.discardPreparedPlayback(loadingRequest, replacing: playbackReports.session === session ? nil : request)
            return
        }
        if player.audioIsDropped { fallBackToTranscode() }
        watchTranscodeStart(loadingRequest)
    }

    /// A Plex transcode still waiting after the deadline: log why and say so, as on tvOS (#677).
    private func watchTranscodeStart(_ loading: PlexPlaybackRequest) {
        transcodeStartWatch?.cancel()
        guard loading.providerPlayback == nil, let sessionId = loading.transcodeSessionID else { return }
        transcodeStartWatch = Task { [weak self] in
            try? await Task.sleep(for: TranscodeStartWatch.deadline)
            guard let self, !Task.isCancelled, request.transcodeSessionID == sessionId,
                  !playbackStart.streamHasPlayed, player.state != .paused else { return }
            let reported = await TranscodeStartWatch.report(
                serverURL: loading.serverURL, authToken: loading.token, sessionId: sessionId, playerState: "state=\(player.state)")
            guard !Task.isCancelled, request.transcodeSessionID == sessionId else { return }
            notice = reported
        }
    }

    func retry() {
        Task { await player.retry() }
    }

    // MARK: - Quality

    var qualityLabel: String {
        let playing = request.plan.step?.label ?? String(localized: "Original")
        return request.quality == .auto ? String(localized: "Auto · \(playing)") : playing
    }

    func switchQuality(_ quality: StreamingQuality) {
        guard quality != request.quality else { return }
        sessionQuality = quality
        reload(quality: quality)
    }

    /// Swaps the stream in place: no `onItemChange`, so PiP and Now Playing stay.
    /// `plan` skips the decision. A transcode starts on `streams`, else on the file's playing tracks.
    private func reload(
        quality: StreamingQuality,
        plan: StreamPlan? = nil,
        at time: TimeInterval? = nil,
        streams: TrackPicks? = nil,
        isFallback: Bool = false
    ) {
        reloadTask?.cancel()
        if isFallback { isFallingBack = true } else { resetTVAnswers() }
        longStallTask?.cancel()
        let previous = request
        let time = time ?? player.pendingSeekTarget ?? player.currentTime
        let plex = plex
        // A file that never listed its tracks (a failed start) has no picks to carry.
        let picks = streams ?? (previous.plan == .original && !player.audioTracks.isEmpty ? enginePicksAsPlexIDs() : nil)
        reloadTask = Task { [weak self] in
            guard let self else { return }
            defer { if isFallback { fallbackFinished() } }
            guard let next = try? await plex.preparePlayback(replacing: previous, while: { self.canLoad }, operation: {
                try await plex.reloadedPlayback(of: previous, quality: quality, plan: plan, at: time, streams: picks,
                                                forAirPlay: self.player.airPlay.receiver != nil)
            }) else { return }
            // Same plan from a menu change: only the choice moves.
            if plan == nil, streams == nil, next.plan == previous.plan, next.isForAirPlay == previous.isForAirPlay {
                var kept = previous
                kept.quality = next.quality
                kept.measuredKbps = next.measuredKbps
                kept.measuredAt = next.measuredAt
                request = kept
                return
            }
            // Plex reads the part's selection when the session starts, which is the first fetch.
            if next.plan != .original, let picks {
                await plex.selectStream(picks, in: previous)
                guard canLoad else {
                    await plex.discardPreparedPlayback(next, replacing: previous)
                    return
                }
                if let audio = picks.audio { chosenAudioID = audio }
                if let subtitle = picks.subtitle { chosenSubtitle = subtitle }
            }
            let pendingReports = playbackReports.tail
            Task {
                await pendingReports?.value
                await plex.stopTranscode(previous)
            }
            request = next
            // In place of the title's own load, this is what starts it.
            let startsItem = awaitsTVConversion
            awaitsTVConversion = false
            await load(keepingTransport: !startsItem)
        }
    }

    /// A clock the user wants moving that stops: kicked at 20 s, then the transcode, the file,
    /// or a reload 20 s later (#572). The engine's own retries can leave it paused for good.
    private func watchForStuckPlayback(at now: Date) {
        let watching = !ended && serverStopReason == nil && !isFallingBack && playbackStart.streamHasPlayed
            && player.intendsToPlay && !player.isStarting
            && (player.state == .playing || player.state == .paused)
            && UIApplication.shared.applicationState == .active
        switch stuckWatch.tick(now: now, position: player.currentTime, watching: watching) {
        case .kick:
            let time = player.currentTime
            logStuckPlayback("kick", at: time)
            Task {
                await player.seek(to: min(time + 0.1, max(player.duration, time)))
                player.play()
            }
        case .giveUp:
            logStuckPlayback("give_up", at: player.currentTime)
            if fallBackToTranscode() == nil, !fallBackToOriginal(at: resumeAfterFailure) { retry() }
        case .moving, .waiting:
            break
        }
    }

    /// The stall a user quits out of never logs a rebuffer; this does (#572).
    private func logStuckPlayback(_ step: String, at position: TimeInterval) {
        print("[Playback] Stuck at \(Int(position))s: \(step)")
        SentryBridge.log(.warn, "Playback stuck", attributes: [
            "step": step,
            "position_seconds": Int(position),
            "engine_paused": player.state == .paused,
            "route": request.plan == .original ? "aether" : "transcode",
        ])
    }

    /// Auto only: two stalls in a minute, or one that lasts, drops a step.
    private func stallChanged(_ stalled: Bool) {
        longStallTask?.cancel()
        if playbackStart.itemHasPlayed, !reportedStopped, player.state == .playing {
            report(stalled ? "buffering" : "playing")
        }
        guard stalled, request.quality == .auto else { return }
        switch stallTracker.bufferingStarted(at: .now) {
        case .ignored:
            break
        case .stepDown:
            stepDown()
        case .counted:
            longStallTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(StallTracker.longStall))
                guard !Task.isCancelled else { return }
                self?.stepDown()
            }
        }
    }

    private func stepDown() {
        guard !request.isStacked, let step = QualityDecision.stepDown(from: request.plan, sourceKbps: request.sourceKbps) else { return }
        stallTracker.noteStepDown()
        print("[Quality] Stalling, stepping down to \(step.label)")
        reload(quality: .auto, plan: .transcode(step))
    }

    /// Where a failed stream resumes: the last playhead it reached, or the start it never left.
    private var resumeAfterFailure: TimeInterval? {
        playbackStart.streamHasPlayed ? (lastPlayhead > 0 ? lastPlayhead : nil) : request.startTime ?? 0
    }

    /// The file failing, at start or after it played, gets one retry as a transcode, as on tvOS.
    /// The step follows the quality setting; Original takes the top step, since a plan always has one.
    @discardableResult
    private func fallBackToTranscode() -> QualityStep? {
        guard RouteFallback.transcodesAfterOriginalFailure(
            plan: request.plan, hasSwitched: didFallBack, isLocal: request.isLocal, isStacked: request.isStacked) else { return nil }
        didFallBack = true
        let step = QualityDecision.fallbackStep(setting: request.quality, measuredKbps: request.measuredKbps)
            ?? QualityStep.ladder[0]
        reload(quality: request.quality, plan: .transcode(step), at: resumeAfterFailure, isFallback: true)
        return step
    }

    /// A transcode quality chose (Auto's step, the menu) that fails, at start or mid-play, gives way to the file
    /// at the playhead, and Auto steps down no more for this item, as on tvOS. A relay has no file route.
    @discardableResult
    private func fallBackToOriginal(at time: TimeInterval? = nil) -> Bool {
        guard !request.isLocal, !request.isStacked,
              RouteFallback.playsOriginalAfterTranscodeFailure(
                plan: request.plan, hasSwitched: didFallBack, isRelay: PlexRelay.isRelayURL(request.serverURL))
        else { return false }
        didFallBack = true
        stallTracker.stopStepping()
        reload(quality: request.quality, plan: .original, at: time, isFallback: true)
        return true
    }

    // MARK: - AirPlay

    /// The TV took neither the file nor the server's conversion, or there is nothing to convert.
    @Published private(set) var tvCannotPlay = false
    /// A file a TV refused. Its conversion starting on that TV proves the format was the reason.
    private var refusedByTV: (format: String, receiver: AirPlayReceiver)?
    /// One conversion per title and quality pick.
    private var triedTVConversion = false
    /// The title's own load gave way to a conversion that is still being asked for.
    private var awaitsTVConversion = false
    private var isReturningFromTV = false

    private func observeAirPlay() {
        player.airPlay.$receiver
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] receiver in
                if receiver == nil { self?.pictureCameBack() } else { self?.convertForTV() }
            }
            .store(in: &cancellables)
        player.airPlay.$isRefused
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.tvRefusedStream() }
            .store(in: &cancellables)
        player.airPlay.$hasStarted
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.tvStartedStream() }
            .store(in: &cancellables)
    }

    /// Plays the server's conversion on the TV when this TV refused the file, now or before, or when a
    /// transcode made for this device is playing. False when the stream can stay.
    @discardableResult
    private func convertForTV(refused: Bool = false) -> Bool {
        guard !ended, serverStopReason == nil, !isFallingBack, !triedTVConversion, cinemaClip == nil,
              let receiver = player.airPlay.receiver else { return false }
        let format = airPlayFormat
        guard RouteFallback.convertsForAirPlay(
            plan: request.plan, isForAirPlay: request.isForAirPlay,
            refusesFile: refused || AirPlayReceivers.shared.refuses(format, on: receiver),
            isLocal: request.isLocal, isStacked: request.isStacked) else { return false }
        let step = request.plan.step
            ?? QualityDecision.fallbackStep(setting: request.quality, measuredKbps: request.measuredKbps)
            ?? QualityStep.ladder[0]
        triedTVConversion = true
        if refused { refusedByTV = (format, receiver) }
        if request.plan == .original { notice = .convertingForTV }
        needsStartingTracks = false
        reload(quality: request.quality, plan: .transcode(step), at: player.pendingSeekTarget ?? resumeAfterFailure,
               streams: playingPicks, isFallback: true)
        return true
    }

    private func tvRefusedStream() {
        guard player.airPlay.isRefused, !isFallingBack else { return }
        // A trailer is optional: on to the next one or the movie.
        if cinemaClip != nil {
            cinemaClipCompletion?.finish()
            return
        }
        guard !convertForTV(refused: true) else { return }
        refusedByTV = nil
        tvCannotPlay = true
    }

    private func tvStartedStream() {
        guard cinemaClip == nil, let receiver = player.airPlay.receiver else { return }
        if request.isForAirPlay {
            if let refusedByTV, refusedByTV.receiver == receiver {
                AirPlayReceivers.shared.noteRefusal(of: refusedByTV.format, by: receiver)
            }
            refusedByTV = nil
        } else if request.plan == .original {
            AirPlayReceivers.shared.noteStart(of: airPlayFormat, on: receiver)
        }
    }

    /// Back on this device: the file again in place of the TV's conversion, unless it failed here too.
    private func pictureCameBack() {
        resetTVAnswers()
        guard !ended, serverStopReason == nil else { return }
        if request.isForAirPlay {
            isReturningFromTV = true
            reload(quality: request.quality, plan: didFallBack ? request.plan : nil,
                   at: player.pendingSeekTarget ?? resumeAfterFailure, streams: playingPicks, isFallback: true)
        } else if case .failed = player.state {
            retry()
        }
    }

    private func resetTVAnswers() {
        tvCannotPlay = false
        refusedByTV = nil
        triedTVConversion = false
    }

    /// A fallback reload is over: act on what the TV did meanwhile.
    private func fallbackFinished() {
        isFallingBack = false
        let returned = isReturningFromTV
        isReturningFromTV = false
        guard canLoad else { return }
        if awaitsTVConversion {
            // The server made no conversion, so the TV gets the file after all.
            awaitsTVConversion = false
            needsStartingTracks = !isTranscoding
            Task { await load() }
        } else if player.airPlay.receiver == nil {
            if request.isForAirPlay, !returned { pictureCameBack() }
        } else if player.airPlay.isRefused {
            tvRefusedStream()
        } else {
            convertForTV()
        }
    }

    /// The tracks playing now as server ids, or the ones a title would start on before its file has listed any.
    private var playingPicks: TrackPicks {
        if isTranscoding { return TrackPicks(audio: selectedAudioID, subtitle: selectedSubtitleID.map(SubtitlePick.track) ?? .off) }
        return player.audioTracks.isEmpty ? TrackIntentResolver.startingPlexSelection(streams: plexStreams) : enginePicksAsPlexIDs()
    }

    private var airPlayFormat: String { AirPlayMemory.format(streams: plexStreams, audioID: playingPicks.audio) }

    // MARK: - Tracks

    private var isTranscoding: Bool { request.plan != .original }

    /// The Plex part whose BIF is held, released when the item changes or playback ends.
    private var thumbnailPartID: Int?
    /// Jellyfin trickplay for a provider item, tried before engine frames.
    private let providerPreviews = ScrubPreviewHolder()

    /// The still for a scrub position: the server's BIF, loaded on the first scrub, else
    /// a frame decoded from the file. A transcode has no file to decode from.
    func scrubStill(at time: Double) async -> UIImage? {
        if let still = await providerPreviews.image(at: time, for: request.providerPlayback) { return UIImage(cgImage: still) }
        let parts = request.item.Media.flatMap { $0.indices.contains(request.mediaIndex) ? $0[request.mediaIndex] : nil }?.Part
        if !request.isLocal, !request.serverURL.isEmpty, parts?.count == 1, let partID = parts?.first?.id,
           !PlexThumbnailService.shared.isUnavailable(partId: partID) {
            if partID != thumbnailPartID { releaseThumbnails() }
            thumbnailPartID = partID
            let still = await PlexThumbnailService.shared.getThumbnail(
                partId: partID, time: time, serverURL: request.serverURL, authToken: request.token)
            if let still { return UIImage(cgImage: still) }
        }
        guard !isTranscoding, let frame = await player.still(atSeconds: time, maxWidth: 320) else { return nil }
        return UIImage(cgImage: frame)
    }

    private func releaseThumbnails() {
        providerPreviews.clear()
        if let thumbnailPartID { PlexThumbnailService.shared.clearCache(partId: thumbnailPartID) }
        thumbnailPartID = nil
    }

    /// By language over `MediaTrack.audioMenuSubtitle`.
    var audioTracks: [AetherPlayer.Track] {
        let tracks = mediaAudio
        return tracks.map { track in
            AetherPlayer.Track(id: track.id, name: track.audioMenuTitle, codec: "", language: nil, channels: 0,
                               isDefault: track.isDefault, isForced: false, isHearingImpaired: false,
                               menuDetail: track.audioMenuSubtitle(among: tracks))
        }
    }

    /// The tracks the menu and the saved intents read: Plex's streams on a transcode,
    /// the engine's joined to them otherwise (ids are the engine's there).
    private var mediaAudio: [MediaTrack] {
        let plexAudio = plexStreams.filter(\.isAudio).map { MediaTrack(from: $0) }
        return isTranscoding ? plexAudio : TrackMerge.mergeAudio(engine: player.audioTracks.map(Self.mediaTrack), plex: plexAudio)
    }

    private var mediaSubtitles: [MediaTrack] {
        let plexSubtitles = plexStreams.filter(\.isSubtitle).map { MediaTrack(from: $0) }
        return isTranscoding
            ? plexSubtitles
            : TrackMerge.mergeSubtitles(engine: player.subtitleTracks.map(Self.mediaTrack), plex: plexSubtitles)
    }

    private static func mediaTrack(_ track: AetherPlayer.Track) -> MediaTrack {
        MediaTrack(id: track.id, name: track.name, language: track.language, languageCode: track.language,
                   codec: track.codec, isDefault: track.isDefault, isForced: track.isForced,
                   isHearingImpaired: track.isHearingImpaired, isCommentary: track.isCommentary,
                   isAudioDescription: track.isAudioDescription, channels: track.channels > 0 ? track.channels : nil,
                   streamIndex: track.isExternal ? nil : track.id, isExternal: track.isExternal)
    }

    var selectedAudioID: Int? {
        isTranscoding ? chosenAudioID ?? request.selectedPlexStreamID(streamType: 2) : player.currentAudioTrackId
    }

    var subtitleTracks: [AetherPlayer.Track] {
        isTranscoding ? request.plexTracks(streamType: 3) : player.subtitleTracks
    }

    var selectedSubtitleID: Int? {
        guard isTranscoding else { return player.currentSubtitleTrackId }
        guard let chosenSubtitle else { return request.selectedPlexStreamID(streamType: 3) }
        return chosenSubtitle.trackID
    }

    /// On a transcode the server renders the tracks, so a change restarts it at the playhead.
    /// A pick other than what the saved intent resolves to becomes the new intent.
    func selectAudio(_ id: Int) {
        let tracks = mediaAudio
        if let track = tracks.first(where: { $0.id == id }),
           TrackIntentResolver.resolveAudio(intent: TrackIntentStore.effectiveAudioIntent, in: tracks)?.id != id {
            TrackIntentStore.audioIntent = AudioIntent(from: track)
        }
        let subtitle = foreignAudioSubtitle(forAudio: tracks.first { $0.id == id })
        guard isTranscoding else {
            player.selectAudioTrack(id: id)
            if let subtitle { player.selectSubtitleTrack(id: subtitle.trackID) }
            return
        }
        chosenAudioID = id
        if let subtitle { chosenSubtitle = subtitle }
        reload(quality: request.quality, plan: request.plan, streams: TrackPicks(audio: id, subtitle: subtitle))
    }

    /// Foreign Audio follows a new audio language unless subtitles were turned off for this
    /// title: the subtitle to switch to, nil to leave them.
    private func foreignAudioSubtitle(forAudio audio: MediaTrack?) -> SubtitlePick? {
        let intent = TrackIntentStore.effectiveSubtitleIntent
        guard case .foreignAudio = intent, !subtitlesPickedOff, let audio else { return nil }
        return SubtitlePick(TrackIntentResolver.resolveSubtitle(intent: intent, in: mediaSubtitles,
                                                                audioLanguage: audio.languageCode ?? audio.language)?.id)
    }

    func selectSubtitle(_ id: Int?) {
        subtitlesPickedOff = id == nil
        let audio = mediaAudio.first { $0.id == selectedAudioID }
        TrackIntentStore.savePick(
            id.flatMap { id in mediaSubtitles.first { $0.id == id } },
            audioLanguage: audio?.languageCode ?? audio?.language)
        guard isTranscoding else { return player.selectSubtitleTrack(id: id) }
        chosenSubtitle = SubtitlePick(id)
        reload(quality: request.quality, plan: request.plan, streams: TrackPicks(audio: nil, subtitle: SubtitlePick(id)))
    }

    private var plexStreams: [PlexStream] { request.item.Media?.first?.Part?.first?.Stream ?? [] }

    /// The audio a direct-play load opens on: the pick carried in, else a new item's starting
    /// pick. Otherwise the engine switches to it once it lists its tracks, which rebuilds the
    /// load before its display handshake ends and serves Dolby Vision as its HDR10 base (#627).
    private var openingAudioStreamIndex: Int? {
        guard !isTranscoding else { return nil }
        let streams = plexStreams
        if let carried = TrackIntentResolver.audioStreamIndex(ofPlexStream: pendingEngineAudio, in: streams) {
            return carried
        }
        guard needsStartingTracks else { return nil }
        return TrackIntentResolver.audioStreamIndex(
            ofPlexStream: TrackIntentResolver.startingPlexSelection(streams: streams).audio, in: streams)
    }

    // MARK: - Subtitle search

    /// Whether the Subtitles menu offers a search: the server's rights and providers decide.
    @Published private(set) var subtitleSearchAvailable = false

    func refreshSubtitleSearch() async {
        let id = request.id
        let available = await request.subtitleSearch?.isAvailable() ?? false
        if id == request.id { subtitleSearchAvailable = available }
    }

    func makeSubtitleSearch() -> SubtitleSearchModel {
        SubtitleSearchModel(
            search: { [weak self] in
                guard let search = self?.request.subtitleSearch else { return [] }
                let language = SubtitleSearchLanguage.alpha2(
                    preferred: TrackIntentStore.effectiveSubtitleIntent.language, device: TrackLanguage.device)
                return try await search.search(language: language)
            },
            install: { [weak self] in await self?.installSubtitle($0) ?? false })
    }

    /// Downloads a result, waits for the server to list it, then reloads at the playhead with it on.
    private func installSubtitle(_ result: SubtitleSearchResult) async -> Bool {
        let previous = request
        guard let search = previous.subtitleSearch else { return false }
        let known = Set(plexStreams.filter(\.isSubtitle).map(\.id))
        let time = player.pendingSeekTarget ?? player.currentTime
        let audio = isTranscoding ? chosenAudioID : enginePicksAsPlexIDs().audio
        do {
            try await search.download(result)
            guard canLoad else { return false }
            guard let (next, id) = try await plex.requestWithNewSubtitle(previous, known: known, at: time) else { return false }
            guard canLoad else {
                await plex.discardPreparedPlayback(next, replacing: previous)
                return false
            }
            let picks = TrackPicks(audio: audio, subtitle: .track(id))
            if next.plan != .original { await plex.selectStream(picks, in: next) }
            guard canLoad else {
                await plex.discardPreparedPlayback(next, replacing: previous)
                return false
            }
            if let stream = next.item.Media?.first?.Part?.first?.Stream?.first(where: { $0.id == id }) {
                TrackIntentStore.savePick(
                    MediaTrack(from: stream),
                    audioLanguage: mediaAudio.first { $0.id == selectedAudioID }.flatMap { $0.languageCode ?? $0.language })
            }
            reloadTask?.cancel()
            subtitlesPickedOff = false
            if let audio { chosenAudioID = audio }
            chosenSubtitle = .track(id)
            Task { await plex.stopTranscode(previous) }
            request = next
            await load(keepingTransport: true)
            return true
        } catch {
            return false
        }
    }

    /// The engine's playing tracks as server stream ids, joined as `TrackMerge` joins them.
    private func enginePicksAsPlexIDs() -> TrackPicks {
        let streams = plexStreams
        let audio = player.currentAudioTrackId.flatMap {
            TrackMerge.serverID(forEngine: $0, engine: player.audioTracks.map(Self.mediaTrack),
                                server: streams.filter(\.isAudio).map { MediaTrack(from: $0) })
        }
        guard let subtitleID = player.currentSubtitleTrackId else { return TrackPicks(audio: audio, subtitle: .off) }
        let subtitle = TrackMerge.serverID(forEngine: subtitleID, engine: player.subtitleTracks.map(Self.mediaTrack),
                                           server: streams.filter(\.isSubtitle).map { MediaTrack(from: $0) })
        return TrackPicks(audio: audio, subtitle: subtitle.map(SubtitlePick.track))
    }

    /// Selects the pending Plex picks once the engine lists tracks they can map to.
    private func applyPendingEngineTracks() {
        if needsStartingTracks, !player.audioTracks.isEmpty { pickStartingTracks() }
        let streams = plexStreams
        if let id = pendingEngineAudio, let index = streams.first(where: { $0.id == id })?.index,
           player.audioTracks.contains(where: { $0.id == index }) {
            pendingEngineAudio = nil
            player.selectAudioTrack(id: index)
        }
        guard let pick = pendingEngineSubtitle, !player.subtitleTracks.isEmpty else { return }
        guard let id = pick.trackID, let stream = streams.first(where: { $0.id == id }) else {
            pendingEngineSubtitle = nil
            if pick == .off { player.selectSubtitleTrack(id: nil) }
            return
        }
        let tracks = player.subtitleTracks
        // A transcode's renditions carry only a language; the file's tracks join as the merge does.
        let match: Int? = if isTranscoding {
            (tracks.first { Self.sameLanguage($0.language, stream.languageCode ?? stream.language) }
                ?? (tracks.count == 1 ? tracks.first : nil))?.id
        } else {
            TrackMerge.engineTrack(forServer: id, engine: tracks.map(Self.mediaTrack),
                                   server: streams.filter(\.isSubtitle).map { MediaTrack(from: $0) })?.id
        }
        guard let match else { return }
        pendingEngineSubtitle = nil
        player.selectSubtitleTrack(id: match)
    }

    /// Direct play: the starting audio the load opened on, mapped onto the engine's tracks
    /// (`TrackIntentResolver.engineAudio`), then the saved subtitle intent.
    private func pickStartingTracks() {
        needsStartingTracks = false
        let streams = plexStreams
        let audio = mediaAudio
        let openedIndex = TrackIntentResolver.audioStreamIndex(
            ofPlexStream: TrackIntentResolver.startingPlexSelection(streams: streams).audio, in: streams)
        let audioTrack = TrackIntentResolver.engineAudio(
            opened: audio.first { openedIndex != nil && $0.streamIndex == openedIndex }, in: audio)
        if let audioTrack, audioTrack.id != player.currentAudioTrackId { player.selectAudioTrack(id: audioTrack.id) }

        let subtitle = TrackIntentResolver.resolveSubtitle(
            intent: TrackIntentStore.effectiveSubtitleIntent, in: mediaSubtitles,
            audioLanguage: audioTrack?.languageCode ?? audioTrack?.language)
        if subtitle?.id != player.currentSubtitleTrackId { player.selectSubtitleTrack(id: subtitle?.id) }
    }

    /// "eng" and "en" are the same language.
    private static func sameLanguage(_ a: String?, _ b: String?) -> Bool {
        func key(_ code: String?) -> String? {
            guard let code, !code.isEmpty else { return nil }
            return Locale.Language(identifier: code).languageCode?.identifier(.alpha2) ?? code.lowercased()
        }
        guard let a = key(a), let b = key(b) else { return false }
        return a == b
    }

    // MARK: - Plex reporting

    /// Feeds the timeline every transport change and playhead tick; `.ended` reports stopped and scrobbles.
    private func observePlayer() {
        upNext.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        observeAirPlay()
        player.$state
            .removeDuplicates()
            .filter { [weak self] _ in self?.cinemaClip == nil }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.stateChanged(state) }
            .store(in: &cancellables)

        player.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in self?.tick(time) }
            .store(in: &cancellables)

        player.$audioTracks
            .combineLatest(player.$subtitleTracks)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyPendingEngineTracks() }
            .store(in: &cancellables)

        player.$isStalled
            .removeDuplicates()
            .filter { [weak self] _ in self?.cinemaClip == nil }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.stallChanged($0) }
            .store(in: &cancellables)

        Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] in self?.watchForStuckPlayback(at: $0) }
            .store(in: &cancellables)

        // A seek buffers by design; the grace runs from its start and from its landing.
        player.$pendingSeekTarget
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.stallTracker.noteSeekOrLoad(at: .now) }
            .store(in: &cancellables)

        player.$isStarting.combineLatest(player.$pendingSeekTarget)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] starting, target in
                guard let self else { return }
                let sought = self.playbackStart.seekCompleted(isSeeking: target != nil, isStarting: starting)
                guard !starting, target == nil, self.playbackStart.itemHasPlayed else { return }
                if let state = self.heartbeatState {
                    self.report(state)
                } else if sought, self.player.state == .playing {
                    self.report("playing")
                }
            }
            .store(in: &cancellables)
    }

    private func stateChanged(_ state: AetherPlayer.State) {
        guard serverStopReason == nil, !ended else { return }
        switch state {
        case .playing:
            playbackStart.didPlay()
            report("playing")
        case .paused, .loading:
            guard !reportedStopped, let timelineState = heartbeatState else {
                timeline.transportChanged(.other)
                return
            }
            report(timelineState)
        case .ended:
            timeline.transportChanged(.other)
            finishItem(at: max(player.duration, player.currentTime))
            // A guest waits on the last frame: the host decides what follows.
            if !WatchTogetherClient.shared.blocksLocalAdvance(self) { upNext.update() }
        case .failed:
            timeline.transportChanged(.other)
            // On a TV the failure is the TV's answer (`tvRefusedStream`).
            guard player.airPlay.receiver == nil else { return }
            fallBackToTranscode()
            fallBackToOriginal(at: resumeAfterFailure)
        default:
            timeline.transportChanged(.other)
        }
    }

    private var heartbeatState: String? {
        playbackStart.heartbeatState(isPaused: player.state == .paused, isLoading: player.state == .loading,
                                     isStarting: player.isStarting, isSeeking: player.pendingSeekTarget != nil,
                                     isStalled: player.isStalled)
    }

    private func tick(_ time: TimeInterval) {
        guard playbackStart.streamHasPlayed else { return }
        if time > 0, player.state == .playing { lastPlayhead = time }
        // A load's clock reads 0 until it starts; an intro at 0 must not fire mid-reload.
        if !player.isStarting { evaluateAutoSkip(at: time) }
        guard player.state == .playing, !player.isStalled else { return }
        timeline.tick(time)
        if !player.isStarting { upNext.update() }
    }

    private func report(_ state: String) {
        guard serverStopReason == nil, !ended, !switchingItem, playbackStart.itemHasPlayed else { return }
        switch state {
        case "playing": timeline.transportChanged(.playing)
        case "paused": timeline.transportChanged(.paused, hasStarted: playbackStart.itemHasPlayed)
        case "buffering": timeline.transportChanged(.buffering, hasStarted: playbackStart.itemHasPlayed)
        default: timeline.transportChanged(.other)
        }
    }

    /// The server stopped this stream: stop and show its reason, with nothing to retry.
    private func endForServerTermination(_ reason: String) {
        TraktScrobbler.shared.report(request, state: .stopped, at: player.currentTime)
        timeline.close()
        reloadTask?.cancel()
        nextTask?.cancel()
        nextLookupTask?.cancel()
        longStallTask?.cancel()
        upNext.reset()
        serverStopReason = reason
        player.stop()
    }

    /// The stopped server report and watched state; the timeline has already queued any Trakt stop.
    @discardableResult
    private func finishItem(at time: TimeInterval) -> Task<Void, Never>? {
        guard !reportedStopped, playbackStart.itemHasPlayed else { return playbackReports.tail }
        let request = request
        let plex = plex
        let time = reportPosition.resolve(time, isLoading: player.state == .loading,
                                          isStarting: player.isStarting, hasStarted: playbackStart.streamHasPlayed)
        let runtime = player.duration > 0 ? player.duration : request.item.durationSeconds
        let credits = PlexPlaybackMarkers.upNextCredits(request.markers, duration: runtime)
        let watched = (WatchProgressPolicy.progress(offsetSeconds: time, runtimeSeconds: runtime) ?? 0)
            >= WatchProgressPolicy.completionThreshold || credits.map { time >= $0.startTimeSeconds } ?? false
        guard timeline.stop(at: time) != nil else { return playbackReports.tail }
        return playbackReports.enqueue {
            if watched { await plex.markWatched(request) }
        }
    }

    // MARK: - Markers

    var activeMarker: PlexMarker? {
        let time = player.currentTime
        return request.markers.first {
            !skippedMarkerIDs.contains($0.stableID) && time >= $0.start && time < $0.end
        }
    }

    private func evaluateAutoSkip(at time: TimeInterval) {
        guard let marker = activeMarker,
              MarkerSkipMode.current(for: marker.type ?? "") == .automatic else { return }
        skip(marker)
    }

    func skip(_ marker: PlexMarker) {
        skippedMarkerIDs.insert(marker.stableID)
        objectWillChange.send()
        // In a room the skip goes to everyone.
        guard !WatchTogetherClient.shared.requestSeek(to: marker.end, from: self) else { return }
        Task { await player.seek(to: marker.end, exact: true) }
    }

    // MARK: - Chapters

    var chapters: [PlexChapter] { (request.item.Chapter ?? []).filter { $0.startTimeOffset != nil } }

    /// The server's chapter image, sized for a `width`-point row.
    func chapterImageURL(_ chapter: PlexChapter, width: Int) -> URL? {
        guard !request.isLocal else { return nil }
        return plex.imageURL(path: chapter.thumb, width: width, height: width * 9 / 16, serverID: request.item.serverID)
    }

    /// A frame from the file for a chapter the server has no image for. Not on a transcode,
    /// where a second reader would open another server session.
    func chapterStill(at seconds: TimeInterval) async -> UIImage? {
        guard !isTranscoding, let frame = await player.still(atSeconds: seconds) else { return nil }
        return UIImage(cgImage: frame)
    }

    func seekToChapter(_ chapter: PlexChapter) {
        guard let start = chapter.startTimeOffset else { return }
        // In a room the seek goes to everyone.
        guard !WatchTogetherClient.shared.requestSeek(to: TimeInterval(start) / 1000, from: self) else { return }
        Task { await player.seek(to: TimeInterval(start) / 1000, exact: true) }
    }

    // MARK: - Up Next

    /// The Up Next card and its countdown.
    private(set) lazy var upNext = UpNextFlow(
        read: { [weak self] in self?.upNextReading ?? UpNextReading() },
        autoplay: { [weak self] in self?.playNext(autoplayed: true) })

    private var upNextReading: UpNextReading {
        let duration = player.duration
        return UpNextReading(
            time: player.currentTime, duration: duration,
            creditsStart: PlexPlaybackMarkers.upNextCredits(request.markers, duration: duration)?.startTimeSeconds,
            // The Credits setting is about episodes: a playlist always moves on at the credits.
            opensAtCredits: queue != nil || CreditsBehavior.current().showsUpNextAtCredits,
            countdown: AutoplayCountdown.current.rawValue,
            autoplays: AutoplayLimit.current.allowsAutoplay(afterEpisodesInARow: episodesInARow),
            hasNext: nextEpisode != nil && !switchingItem && cinemaClip == nil && !WatchTogetherClient.shared.blocksLocalAdvance(self),
            isVisible: !IOSPlaybackController.shared.isPictureInPictureActive && UIApplication.shared.applicationState == .active,
            isPlaying: player.intendsToPlay, hasEnded: player.state == .ended)
    }

    /// The next title's still, or its backdrop when it is a movie.
    var nextArtworkURL: URL? {
        nextEpisode.flatMap { plex.artworkURL(for: $0, kind: $0.type == "episode" ? .thumb : .backdrop, width: 800, height: 450) }
    }

    /// The next title failed to prepare: this one plays on, and the card waits for another try.
    private func nextFailed(isUpNext: Bool) {
        let message = queue == nil ? String(localized: "Couldn't load the next episode.") : String(localized: "Couldn't load the next item.")
        notice = PlaybackNotice(title: message, symbol: "exclamationmark.circle")
        switchingItem = false
        if isUpNext { upNext.reopen() }
    }

    private func lookUpNextEpisode() {
        nextLookupTask?.cancel()
        if let queue {
            nextEpisode = queue.next
            return
        }
        let episode = request.item
        let request = request
        let plex = plex
        nextLookupTask = Task { [weak self] in
            let next = await plex.nextEpisode(after: episode, in: request)
            guard !Task.isCancelled else { return }
            self?.nextEpisode = next
        }
    }

    func playNext() { playNext(autoplayed: false) }

    private func playNext(autoplayed: Bool) {
        guard let next = nextEpisode, !WatchTogetherClient.shared.blocksLocalAdvance(self) else { return }
        switchItem(to: next, queueIndex: queue.map { $0.index + 1 }, autoplayed: autoplayed)
    }

    /// The Playlist pane's pick, by position: a title can be in the list twice.
    func playEntry(at index: Int) {
        guard let queue, queue.entries.indices.contains(index), index != queue.index,
              !WatchTogetherClient.shared.blocksLocalAdvance(self) else { return }
        switchItem(to: queue.entries[index], queueIndex: index)
    }

    private func switchItem(to next: PlexMetadata, queueIndex: Int?, autoplayed: Bool = false) {
        episodesInARow = autoplayed ? episodesInARow + 1 : 1
        let isUpNext = upNext.state.stage == .card
        upNext.reset()
        timeline.transportChanged(.other)
        finishItem(at: player.currentTime)
        nextTask?.cancel()
        reloadTask?.cancel()
        longStallTask?.cancel()
        let previous = request
        switchingItem = true
        nextTask = Task { [weak self] in
            // Up Next keeps the player-menu pick, else decides Home or Away again; a fresh reading is reused.
            guard let self else { return }
            // A cancelled switch leaves the flag to whatever replaced it.
            defer { if !Task.isCancelled { self.switchingItem = false } }
            let nextRequest: PlexPlaybackRequest
            do {
                guard let prepared = try await self.plex.preparePlayback(replacing: previous, while: { self.canLoad }, operation: {
                    try await self.plex.upNextPlayback(for: next, quality: self.sessionQuality, previous: previous)
                }) else { return }
                nextRequest = prepared
            } catch {
                if !Task.isCancelled, !ended { nextFailed(isUpNext: isUpNext) }
                return
            }
            let plex = plex
            let pendingReports = playbackReports.tail
            Task {
                await pendingReports?.value
                await plex.stopTranscode(previous)
            }
            request = nextRequest
            if let queueIndex { queue?.jump(to: queueIndex) }
            chosenAudioID = nil
            chosenSubtitle = nil
            didFallBack = false
            stallTracker = StallTracker()
            resetTVAnswers()
            awaitsTVConversion = false
            nextEpisode = nil
            skippedMarkerIDs = []
            serverStopReason = nil
            serverRefusal = nil
            onItemChange?()
            lookUpNextEpisode()
            switchingItem = false
            WatchTogetherClient.shared.itemChanged(self)
            await load(startsItem: true)
        }
    }
}

private struct IOSPlexPlayerScreen: View {
    @ObservedObject var session: IOSPlexPlayback
    @ObservedObject var player: AetherPlayer
    @ObservedObject var controller: IOSPlaybackController
    @State private var showsPlaylist = false
    @State private var showsChapters = false
    @State private var subtitleSearch: SubtitleSearchModel?
    @State private var showsWatchTogether = false
    @State private var showsDetails = false
    /// A passing note: Watch Together's, or the session's own.
    @State private var notice: PlaybackNotice?
    @ObservedObject private var room = WatchTogetherSession.shared

    var body: some View {
        let clip = session.cinemaClip
        let item = clip ?? session.request.item
        let isBusy = session.isFallingBack || player.isBuffering || player.state == .idle
            || player.state == .loading || player.isStarting && player.state == .playing
        IOSPlayerChrome(
            title: item.displayTitle,
            subtitle: item.subtitle,
            isPlaying: player.state == .playing,
            isBusy: session.serverStopReason == nil && session.serverRefusal?.blocksTranscode != true && isBusy,
            timeline: .vod(
                position: player.pendingSeekTarget ?? player.currentTime,
                duration: player.duration > 0 ? player.duration : item.durationSeconds
            ),
            startupItemID: item.id,
            startsWithControlsHidden: session.startsWithControlsHidden,
            showsControlsWhileStopped: player.state == .paused,
            // The room owns the speed: every copy has to run at the same one.
            rate: room.isActive || clip != nil ? nil : player.rate,
            // A downloaded file has one quality: the one on disk.
            quality: session.request.isLocal || clip != nil ? nil : IOSPlayerQuality(
                choices: StreamingQuality.allChoices,
                selected: session.request.quality,
                label: session.qualityLabel
            ),
            audioTracks: clip == nil ? session.audioTracks : [],
            selectedAudioID: clip == nil ? session.selectedAudioID : nil,
            subtitleTracks: clip == nil ? session.subtitleTracks : [],
            selectedSubtitleID: clip == nil ? session.selectedSubtitleID : nil,
            contextualAction: contextualAction,
            failure: failure,
            isMuted: player.isMuted,
            canPictureInPicture: controller.isPictureInPicturePossible,
            isCovered: showsChapters || subtitleSearch != nil || showsDetails || showsWatchTogether || showsPlaylist,
            isOnTV: controller.isOnExternalScreen || player.airPlay.receiver != nil,
            card: upNextCard,
            dismissCard: session.upNext.dismiss,
            actions: playerActions(isCinemaClip: clip != nil)
        ) { osdTop in
            if controller.isOnExternalScreen || player.airPlay.receiver != nil {
                IOSPlayingOnTVView(receiver: player.airPlay.receiver)
            } else {
                IOSPlayerPicture(player: player, surface: controller.surface, osdTop: osdTop)
            }
        } trailing: {
            if clip == nil { movieButtons }
        }
        .sheet(isPresented: $showsChapters) {
            IOSPlayerChaptersPane(session: session, currentTime: player.currentTime)
        }
        .sheet(item: $subtitleSearch) { model in
            IOSSubtitleSearchPane(model: model)
        }
        .sheet(isPresented: $showsDetails) {
            IOSPlayerDetailsPane { PlaybackDetails.sections(for: session.request, host: player.detailsHost, stats: player.advancedStats()) }
        }
        .task(id: session.request.id) { await session.refreshSubtitleSearch() }
        .sheet(isPresented: $showsWatchTogether) {
            IOSWatchTogetherPane(playback: session)
        }
        .overlay(alignment: .top) {
            if let notice {
                HStack(spacing: 12) {
                    Image(systemName: notice.symbol)
                        .font(.title3.weight(.semibold))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(notice.title).font(.callout.weight(.semibold))
                        if let detail = notice.detail {
                            Text(detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: 420, alignment: .leading)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.top, 12)
                .padding(.horizontal, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.9), value: notice)
        .task {
            for await text in room.notices.values { show(PlaybackNotice(title: text, symbol: "person.2.fill")) }
        }
        .onChange(of: session.notice) { _, notice in
            if let notice { show(notice, for: 7) }
        }
        .sheet(isPresented: $showsPlaylist) {
            if let queue = session.queue {
                IOSPlayerPlaylistPane(queue: queue) { index in
                    showsPlaylist = false
                    session.playEntry(at: index)
                }
            }
        }
    }

    private func playerActions(isCinemaClip: Bool) -> IOSPlayerChromeActions {
        var actions = IOSPlayerChromeActions(
            close: controller.close,
            playPause: { IOSWatchTogether.togglePlayPause(session) },
            skip: { seconds in IOSWatchTogether.skip(session, by: seconds) },
            seek: { time in IOSWatchTogether.seek(session, to: time) },
            scrubStill: session.scrubStill,
            setRate: player.setRate,
            selectQuality: session.switchQuality,
            selectAudio: session.selectAudio,
            selectSubtitle: session.selectSubtitle,
            searchSubtitles: nil,
            stepAudioDelay: player.stepAudioDelay,
            details: nil,
            pictureInPicture: controller.startPictureInPicture,
            toggleMute: { player.setMuted(!player.isMuted) },
            setFillsScreen: { player.fillsScreen = $0 },
            retry: session.retry,
            swipeDown: controller.dismissGesture
        )
        if player.canShowOnTV { actions.showOnTV = { player.showOnTV() } }
        actions.pictureCannotReachTV = player.pictureCannotReachTV
        if isCinemaClip {
            actions.scrubStill = nil
        } else {
            actions.details = { showsDetails = true }
            if session.subtitleSearchAvailable { actions.searchSubtitles = { subtitleSearch = session.makeSubtitleSearch() } }
        }
        return actions
    }

    @ViewBuilder
    private var movieButtons: some View {
        Button { showsWatchTogether = true } label: {
            Image(systemName: room.code == nil ? "person.2" : "person.2.fill")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .accessibilityLabel("Watch Together")
        if !session.chapters.isEmpty {
            Button { showsChapters = true } label: {
                Image(systemName: "list.bullet.rectangle")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .accessibilityLabel("Chapters")
        }
        if session.queue != nil {
            Button { showsPlaylist = true } label: {
                Image(systemName: "list.bullet")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .accessibilityLabel("Playlist")
        }
    }

    private var failure: IOSPlayerFailure? {
        if session.cinemaClip != nil { return nil }
        if let reason = session.serverStopReason {
            return IOSPlayerFailure(message: reason, canRetry: false, title: String(localized: "Playback Stopped"), systemImage: "stop.circle.fill")
        }
        if session.isFallingBack { return nil }
        if session.tvCannotPlay {
            let notice = PlaybackNotice.tvCannotPlay
            return IOSPlayerFailure(message: notice.detail ?? "", canRetry: true, title: notice.title, systemImage: notice.symbol)
        }
        let failed: String? = if case .failed(let message) = player.state { message } else { nil }
        if let refusal = ServerRefusal.shown(decision: session.serverRefusal, fileIsMissing: session.request.playingFileIsMissing,
                                             failed: failed != nil) {
            return IOSPlayerFailure(message: refusal.message, canRetry: false, title: String(localized: "Server Can't Play This"),
                                    systemImage: "exclamationmark.icloud.fill")
        }
        guard let failed else { return nil }
        return IOSPlayerFailure(message: failed, canRetry: player.canRetry)
    }

    private var upNextCard: IOSUpNextCard? {
        guard session.upNext.state.stage == .card, let next = session.nextEpisode else { return nil }
        return IOSUpNextCard(caption: UpNextCaption(next), artworkURL: session.nextArtworkURL, state: session.upNext.state,
                             play: session.playNext, dismiss: session.upNext.dismiss)
    }

    private var contextualAction: IOSPlayerContextualAction? {
        if session.cinemaClip != nil { return session.cinemaSkipAction }
        if session.upNext.state.stage == .folded {
            return IOSPlayerContextualAction(title: String(localized: "Up Next"), systemImage: "forward.end.fill",
                                             action: session.upNext.reopen, fades: true)
        }
        if let marker = session.activeMarker, MarkerSkipMode.current(for: marker.type ?? "") != .off {
            return IOSPlayerContextualAction(
                title: String(localized: "Skip \(marker.displayName)"),
                systemImage: marker.isCommunity ? "person.3.fill" : nil,
                action: { session.skip(marker) },
                fades: true
            )
        }
        return nil
    }

    /// Shows `text` until `seconds` pass or another note replaces it.
    private func show(_ shown: PlaybackNotice, for seconds: Int = 4) {
        notice = shown
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if notice == shown { notice = nil }
        }
    }
}

/// The playlist around the playing entry: 5 before it and 30 after, as on tvOS.
private struct IOSPlayerPlaylistPane: View {
    let queue: PlayQueue<PlexMetadata>
    let onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(window), id: \.self) { index in
                        let item = queue.entries[index]
                        Button { onPick(index) } label: {
                            HStack(spacing: 12) {
                                IOSPlexArtwork(item: item, kind: item.type == "episode" ? .thumb : .backdrop,
                                               width: 96, aspectRatio: 16 / 9)
                                    .frame(width: 96, height: 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayTitle).font(.headline).lineLimit(2)
                                    if let subtitle = item.subtitle {
                                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                if index == queue.index {
                                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint)
                                        .accessibilityLabel("Now Playing")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(index == queue.index)
                        .id(index)
                    }
                }
                .listStyle(.plain)
                .onAppear { proxy.scrollTo(queue.index, anchor: .top) }
            }
            .navigationTitle("Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var window: Range<Int> {
        max(0, queue.index - 5)..<min(queue.entries.count, queue.index + 31)
    }
}

/// The title's chapters, opened on the one playing: the server's image, else a frame from the file.
private struct IOSPlayerChaptersPane: View {
    let session: IOSPlexPlayback
    let currentTime: TimeInterval
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let chapters = session.chapters
        let current = chapters.lastIndex { TimeInterval($0.startTimeOffset ?? 0) / 1000 <= currentTime }
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                        Button {
                            session.seekToChapter(chapter)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ChapterThumbnail(session: session, chapter: chapter)
                                    .frame(width: 96, height: 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(chapter.tag ?? String(localized: "Chapter \(index + 1)")).font(.headline).lineLimit(2)
                                    Text(Self.time(chapter.startTimeOffset ?? 0))
                                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if index == current {
                                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint)
                                        .accessibilityLabel("Now Playing")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .listStyle(.plain)
                .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            }
            .navigationTitle("Chapters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private static func time(_ ms: Int) -> String {
        let duration = Duration.milliseconds(ms)
        return duration.formatted(.time(pattern: ms >= 3_600_000 ? .hourMinuteSecond : .minuteSecond))
    }
}

private struct ChapterThumbnail: View {
    let session: IOSPlexPlayback
    let chapter: PlexChapter
    @Environment(\.displayScale) private var displayScale
    @State private var still: UIImage?

    var body: some View {
        if let url = session.chapterImageURL(chapter, width: Int(96 * displayScale)) {
            IOSPlexImage(url: url)
        } else {
            Rectangle()
                .fill(.quaternary)
                .overlay { if let still { Image(uiImage: still).resizable().scaledToFill() } }
                .clipped()
                .task { still = await session.chapterStill(at: TimeInterval(chapter.startTimeOffset ?? 0) / 1000) }
        }
    }
}
