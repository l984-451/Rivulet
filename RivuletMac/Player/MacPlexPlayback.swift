// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import AppKit
import Combine
import Sentry

/// A title on the Mac player (Plex or any provider): timeline reports, skip markers and Up Next.
/// Owned by `MacPlaybackController`, so it keeps reporting while in PiP. Derived from the iOS
/// session of the same job; the logic is the same line for line.
@MainActor
final class MacPlexPlayback: ObservableObject {
    let player = AetherPlayer()
    @Published private(set) var request: PlexPlaybackRequest
    @Published private(set) var nextEpisode: PlexMetadata?
    /// Server stream ids picked on a transcode.
    @Published private(set) var chosenAudioID: Int?
    @Published private(set) var chosenSubtitle: SubtitlePick?
    /// Set by the controller; called when `nowPlayingItem` changes (next episode).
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
    private let playbackReports = PlaybackReportQueue()
    private var reportPosition = PlaybackReportPosition()
    /// Set by `end()`: a load or reload still in flight must not start playback afterwards.
    private var ended = false
    /// Set by the controller: in PiP nobody can answer the Up Next card.
    var isInPictureInPicture: () -> Bool = { false }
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
            guard let self, !self.isPlayingCinemaExtra else { return { nil } }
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

    var nowPlayingItem: MacNowPlaying.Item {
        MacNowPlaying.Item(
            title: request.item.displayTitle,
            subtitle: request.item.subtitle,
            artworkURL: request.localArtworkURL ?? plex.artworkURL(for: request.item, kind: .poster, width: 600, height: 900),
            isLive: false
        )
    }

    /// Whether this title streams from one of the servers in `removed` (a sign-out).
    func plays(from removed: Set<String>) -> Bool {
        if let id = request.providerPlayback?.item.ref.providerID { return removed.contains(id) }
        return removed.contains { $0.hasPrefix("plex:") }
    }

    func begin() async {
        await beginCinemaExtras()
        lookUpNextEpisode()
        await load(startsItem: true)
    }

    // MARK: - Trailers before a movie

    /// The movie waiting behind the trailers playing now.
    private var cinemaFeature: PlexMetadata?
    private var cinemaQueue: [PlexMetadata] = []
    /// The version the viewer picked for the movie.
    /// nil once the movie's turn has begun, so a second Skip cannot restart it.
    private var cinemaFeatureVersion: VersionChoice?
    var fetchCinemaClips: (PlexPlaybackRequest, Int, Bool) async throws -> [PlexMetadata] = { request, count, preRolls in
        guard let key = request.item.ratingKey else { return [] }
        return try await PlexNetworkManager.shared.cinemaExtras(
            serverURL: request.serverURL, authToken: request.token, ratingKey: key, count: count, includePreRolls: preRolls)
    }
    /// Set by the controller: a failed start of the movie after its trailers.
    var onFailure: ((String) -> Void)?
    /// Set by the controller: the title ended with nothing to play next.
    var onFinished: (() -> Void)?
    var isPlayingCinemaExtra: Bool { cinemaFeature != nil }

    /// Swaps the first server-picked clip in for the movie. Any failure plays the movie.
    private func beginCinemaExtras() async {
        let count = CinemaExtras.count
        let playPreRolls = CinemaExtras.playPreRolls
        let movie = request
        guard movie.providerPlayback == nil, !movie.isLocal, queue == nil,
              CinemaExtras.applies(type: movie.item.type, startOffset: movie.startTime, inPlaylist: false,
                                   count: count, playPreRolls: playPreRolls),
              WatchTogetherSession.shared.code == nil,
              let clips = try? await fetchCinemaClips(movie, count, playPreRolls),
              let first = clips.first,
              let clip = try? await plex.upNextPlayback(for: first, quality: nil, previous: movie),
              !ended else { return }
        await plex.stopTranscode(movie)
        cinemaFeature = movie.item
        cinemaFeatureVersion = movie.item.Media.flatMap { $0.indices.contains(movie.mediaIndex) ? .source("\($0[movie.mediaIndex].id)") : nil } ?? .best
        cinemaQueue = Array(clips.dropFirst())
        request = clip
    }

    /// The next clip, or the movie after the last one. Works while a clip is still opening.
    func advanceCinemaExtras() {
        guard let feature = cinemaFeature, let version = cinemaFeatureVersion else { return }
        // A clip dropped while opening must not start over what follows.
        if player.state == .loading || player.state == .idle { player.stop() }
        if cinemaQueue.isEmpty {
            cinemaFeatureVersion = nil
            switchItem(to: feature, queueIndex: nil, featureVersion: version)
        } else {
            switchItem(to: cinemaQueue.removeFirst(), queueIndex: nil)
        }
    }

    func end() {
        WatchTogetherClient.shared.playbackClosed(self)
        ended = true
        cancellables.removeAll()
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
            advanceCinemaExtras()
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
        guard !ended, serverStopReason == nil, !isFallingBack, !triedTVConversion, !isPlayingCinemaExtra,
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
        if isPlayingCinemaExtra { return advanceCinemaExtras() }
        guard !convertForTV(refused: true) else { return }
        refusedByTV = nil
        tvCannotPlay = true
    }

    private func tvStartedStream() {
        guard !isPlayingCinemaExtra, let receiver = player.airPlay.receiver else { return }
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
    func scrubStill(at time: Double) async -> NSImage? {
        if let still = await providerPreviews.image(at: time, for: request.providerPlayback) { return NSImage(cgImage: still, size: .zero) }
        let parts = request.item.Media.flatMap { $0.indices.contains(request.mediaIndex) ? $0[request.mediaIndex] : nil }?.Part
        if !request.isLocal, !request.serverURL.isEmpty, parts?.count == 1, let partID = parts?.first?.id,
           !PlexThumbnailService.shared.isUnavailable(partId: partID) {
            if partID != thumbnailPartID { releaseThumbnails() }
            thumbnailPartID = partID
            let still = await PlexThumbnailService.shared.getThumbnail(
                partId: partID, time: time, serverURL: request.serverURL, authToken: request.token)
            if let still { return NSImage(cgImage: still, size: .zero) }
        }
        guard !isTranscoding, let frame = await player.still(atSeconds: time, maxWidth: 320) else { return nil }
        return NSImage(cgImage: frame, size: .zero)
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
            if isPlayingCinemaExtra {
                // A Skip pressed just before the end has already moved on.
                if !switchingItem { advanceCinemaExtras() }
            } else if !WatchTogetherClient.shared.blocksLocalAdvance(self) {
                // A guest waits on the last frame: the host decides what follows.
                upNext.update()
                // Nothing next: return to the page instead of the engine's cleared (black) frame.
                if nextEpisode == nil { onFinished?() }
            }
        case .failed:
            timeline.transportChanged(.other)
            // On a TV the failure is the TV's answer (`tvRefusedStream`).
            if player.airPlay.receiver != nil { return }
            if isPlayingCinemaExtra {
                if !switchingItem { advanceCinemaExtras() }
            } else {
                fallBackToTranscode()
                fallBackToOriginal(at: resumeAfterFailure)
            }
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
        guard serverStopReason == nil, !ended, !switchingItem, playbackStart.itemHasPlayed, !isPlayingCinemaExtra else { return }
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
        guard !isPlayingCinemaExtra else { return nil }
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
    func chapterStill(at seconds: TimeInterval) async -> NSImage? {
        guard !isTranscoding, let frame = await player.still(atSeconds: seconds) else { return nil }
        return NSImage(cgImage: frame, size: .zero)
    }

    func seekToChapter(_ chapter: PlexChapter) {
        guard let start = chapter.startTimeOffset else { return }
        // In a room the seek goes to everyone.
        guard !WatchTogetherClient.shared.requestSeek(to: TimeInterval(start) / 1000, from: self) else { return }
        Task { await player.seek(to: TimeInterval(start) / 1000, exact: true) }
    }

    /// A playlist entry's still, sized for a `width`-point row on a 2x screen.
    func queueArtworkURL(_ item: PlexMetadata, width: Int) -> URL? {
        plex.artworkURL(for: item, kind: item.type == "episode" ? .thumb : .backdrop,
                        width: width * 2, height: width * 2 * 9 / 16)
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
            hasNext: nextEpisode != nil && !switchingItem && !isPlayingCinemaExtra && !WatchTogetherClient.shared.blocksLocalAdvance(self),
            isVisible: !isInPictureInPicture(),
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

    /// `featureVersion` marks the movie's turn after its trailers: from the start, on that version.
    private func switchItem(to next: PlexMetadata, queueIndex: Int?, autoplayed: Bool = false,
                            featureVersion: VersionChoice? = nil) {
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
                    if let featureVersion {
                        return try await self.plex.featurePlayback(for: next, version: featureVersion, previous: previous)
                    }
                    return try await self.plex.upNextPlayback(for: next, quality: self.sessionQuality, previous: previous)
                }) else { return }
                nextRequest = prepared
            } catch {
                guard !Task.isCancelled, !ended else { return }
                guard featureVersion != nil else {
                    // A clip the server can't prepare must not hold up the movie.
                    return isPlayingCinemaExtra || cinemaFeature != nil ? advanceCinemaExtras() : nextFailed(isUpNext: isUpNext)
                }
                cinemaFeature = nil
                onFailure?(PlaybackFailure.message(for: error))
                return
            }
            guard !Task.isCancelled else { return }
            if featureVersion != nil { cinemaFeature = nil }
            let plex = plex
            let pendingReports = playbackReports.tail
            Task {
                await pendingReports?.value
                await plex.stopTranscode(previous)
            }
            guard !ended else { return }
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
            WatchTogetherClient.shared.itemChanged(self)
            switchingItem = false
            await load(startsItem: true)
        }
    }
}
