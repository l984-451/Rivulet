// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  LiveTVAetherPlayerViewController.swift
//  Rivulet
//
//  Live TV player on the VOD glass rail (no AVKit), fed from guide data. With no
//  AVKit the engine activates the audio session itself.
//  Transport (#316): the engine keeps a rewind window, so Left/Right skip and
//  Play/Pause pauses. Play/Pause goes through VOD's deduping coordinator because
//  one click can arrive as a press and as a remote command.
//  Routing (`AetherPlayer.loadLive`): plain HLS plays natively in AVPlayer, raw TS
//  and Plex tuned sessions go through engine demux. Failure ladder, each stage on a
//  re-resolved URL: 0 primary, 1 engine demux, 2 bare AVPlayer on an AVPlayerLayer.
//

import AVKit
import AetherEngine
import Combine
import MediaPlayer
import UIKit

final class LiveTVAetherPlayerViewController: UIViewController {

    /// The channel on screen. A `var` because the OSD channel list switches
    /// channels IN PLACE (`switchChannel`) rather than by presenting a new
    /// player — see that method for why.
    private var channel: UnifiedChannel

    private var aetherPlayer: AetherPlayer?

    /// How far this session's edge trails live: nonzero only after a join at
    /// the start of a recording in progress (#444), which then plays at 1x.
    private var liveLag: TimeInterval = 0
    /// The next join is Go Live from such a session: no question, the edge.
    private var joinsLiveWithoutAsking = false
    /// The recording this session plays from (Start from Beginning), and where it was loaded.
    private var recordingStart: LiveRecordingStart?

    /// Engine render surface — the only correct way to display Aether video.
    private let engineSurfaceView = AetherPlayerView()

    /// Shown until the first frame plays; the engine spins up demux + decode
    /// before any picture, so give the user something in the meantime.
    private let loadingSpinner = LiveJoinSpinner(style: .large)

    /// The programme's guide artwork and summary behind the spinner while joining.
    private let joinBackdrop = LiveJoinBackdropView()

    private let subtitleModel = SubtitleModel()
    private var subtitleOverlay: CaptionOverlayView?
    private var captionStyle: CaptionStyle = CaptionAppearance.current()
    private var cancellables = Set<AnyCancellable>()
    /// Subtitles turned on by tvOS's Show When Muted.
    private var captionsOnMute = CaptionsOnMuteLogic()
    private lazy var systemCaptionsOnMute = SystemCaptionsOnMute { [weak self] in self?.updateCaptionsOnMute() }
    /// The channel the system's Closed Captions + SDH last turned captions on for.
    private var systemCaptionsChannelId: String?

    /// Last-resort AVPlayer (fallback stage 2) rendered on its own layer.
    private var lastResortPlayer: AVPlayer?
    private var lastResortLayer: AVPlayerLayer?

    /// The double tap's zoom: the picture fills the screen (#589).
    private var fillsScreen = false

    /// Escalating recovery for playback failures (a Plex session can die
    /// server-side after load): 0 = primary, 1 = fresh URL + engine demux,
    /// 2 = fresh URL + bare AVPlayer.
    private var fallbackStage = 0
    private var isFallbackInFlight = false

    /// Automatic retunes after the engine gives up on a source, capped within a
    /// recent window. A channel change starts a fresh budget.
    private var retuneBudget = LiveRetuneBudget()
    /// The scheduled or running automatic retune, until its join finishes.
    private var retuneTask: Task<Void, Never>?
    /// A source reset that arrived while that retune was joining.
    private var retunePending = false

    /// Plex releases a tuned /livetv/sessions grab unless the client reports
    /// a timeline periodically (300s rolling stop-grab timer server-side).
    /// A `var` because a handed-off session brings its own (see
    /// `detachSession()`).
    private var liveKeepalive = PlexLiveTimelineKeepalive()

    /// A running session to adopt instead of joining, consumed by the first
    /// `startPlayback()`.
    private var pendingAdoption: LiveTVSessionHandoff?

    /// The in-flight stream resolve/load (and its fallback retries). Held so it
    /// can be cancelled on dismissal — otherwise a slow Plex tune could finish
    /// after teardown and spin a new player/keep-alive on an off-screen VC.
    private var streamLoadTask: Task<Void, Never>?
    /// The join's one early check for a direct source out of connections.
    private var busyCheckTask: Task<Void, Never>?
    private var watchCreditTask: Task<Void, Never>?
    /// Asks Dispatcharr whether this channel has other streams to switch to.
    private var streamChoicesTask: Task<Void, Never>?

    /// Measures time-to-first-frame for the in-flight join, split into handshake
    /// / engine load / holdback fill. One per load attempt; a fallback retry
    /// starts a fresh one so each attempt is measured separately.
    private var joinTelemetry: LiveJoinTelemetry?

    // MARK: Subtitle delay and height (OSD steppers, sticky per channel)

    /// User subtitle delay for THIS channel. Engine-cue paths apply it through
    /// SubtitleModel.delaySeconds. The native-legible (remote WebVTT) path is
    /// event-driven with timeless cues, so a POSITIVE delay there is applied
    /// by scheduling the model update instead; a NEGATIVE delay can't pre-show
    /// cues that haven't arrived yet, so it's treated as 0 on that path.
    private var subtitleDelaySeconds: Double = 0

    /// This channel's height adjustment, in stepper units. Re-read on every
    /// channel switch so a switch picks up the incoming channel's own value.
    private var subtitleHeightUnits: Int = 0

    private var subtitleMediaKey: String { "live:\(channel.id)" }

    // MARK: Native HLS legible subtitles (remote WebVTT renditions)
    //
    // On nativeRemoteHLS the engine never demuxes and a bare AVPlayerLayer paints
    // no legible content, so cues come out of an AVPlayerItemLegibleOutput.

    /// Whether this session took the `nativeRemoteHLS` bypass. Branch on this, not
    /// on an empty engine track list: since AE#154 the engine publishes the bypass
    /// item's legible options as `subtitleTracks`.
    private var isNativeHLSRoute = false

    /// True when AVPlayer plays the remote playlist itself, so its legible
    /// renditions are ours. Checked on the item URL because the engine can move a
    /// bypass session onto its loopback mid-load (#168), and then it publishes cues.
    private var isPlayingRemoteHLSDirectly: Bool {
        guard isNativeHLSRoute, let item = aetherPlayer?.currentAVPlayer?.currentItem
        else { return false }
        return Self.isRemoteItem(item)
    }

    /// The loopback item is served by the engine's local HTTP server; a bypass
    /// item points at the origin.
    private static func isRemoteItem(_ item: AVPlayerItem) -> Bool {
        guard let asset = item.asset as? AVURLAsset else { return false }
        switch asset.url.host?.lowercased() {
        case "127.0.0.1", "localhost", "::1", nil: return false
        default: return true
        }
    }

    private var nativeLegibleGroup: AVMediaSelectionGroup?
    private var nativeLegibleOutput: AVPlayerItemLegibleOutput?
    private var nativeLegibleBridge: LegibleOutputBridge?
    /// The item the output is attached to. The failure ladder re-resolves the
    /// URL and builds a NEW item; without this the output stays bound to the
    /// dead one and subtitles silently stop.
    private weak var nativeLegibleItem: AVPlayerItem?
    private var nativeLegibleActive = false
    /// Lines currently on screen. Roll-up WebVTT re-delivers the same block
    /// every segment; re-emitting it would churn the cue identities.
    private var lastNativeLegibleLines: [StyledLine] = []
    /// Deferred clear: roll-up streams emit an EMPTY legible event at every
    /// cue boundary, and clearing on the spot blinks the overlay between cues.
    private var nativeLegibleClearWorkItem: DispatchWorkItem?
    /// Held outside `cancellables` so the `$currentAVPlayer` sink can replace it
    /// when the player is swapped.
    private var nativeItemObservation: AnyCancellable?

    /// Push-delegate shim: `AVPlayerItemLegibleOutput.setDelegate` does not
    /// retain, so the VC holds this.
    private final class LegibleOutputBridge: NSObject, AVPlayerItemLegibleOutputPushDelegate {
        let onStrings: ([NSAttributedString], CMTime) -> Void
        init(onStrings: @escaping ([NSAttributedString], CMTime) -> Void) {
            self.onStrings = onStrings
        }
        func legibleOutput(_ output: AVPlayerItemLegibleOutput,
                           didOutputAttributedStrings strings: [NSAttributedString],
                           nativeSampleBuffers nativeSamples: [Any],
                           forItemTime itemTime: CMTime) {
            onStrings(strings, itemTime)
        }
    }

    // MARK: Chrome state

    /// The glass rail shared with VOD (Up Next and Insights hidden: they mean
    /// nothing on a broadcast), with the live-only buttons shown.
    private let railView = PlayerRailView()
    /// The SAME scrubber component VOD uses (same assets + spot in the rail),
    /// but driven non-seekably: it shows the current programme's air window
    /// (start/end wall-clock at the edges, current time on the playhead) with
    /// no scrub interaction. Fades with the rail.
    private let progressBar = PlayerProgressBarView()
    /// The bar's focus stop, as on VOD: it carries Up and Down between the
    /// pills and the tool buttons, and Left/Right skip.
    private let scrubberProxy = ScrubberFocusProxyView()
    private var descriptionOverlay: PlayerDescriptionOverlayView?
    private var railVisible = false
    private var activePanel: PlayerRailPanelView?
    private weak var lastPanelSource: UIView?
    /// The pill whose tab the open pane shows.
    private weak var openPanePill: PlayerInfoPillButton?
    private var autoHideTimer: Timer?
    private var programInfoTimer: Timer?

    /// The one reading of the remote, shared with VOD. Presses, taps, swipes, holds and the
    /// content anchor that holds focus while no chrome control does.
    private lazy var remoteInput: PlayerRemoteInput = {
        let input = PlayerRemoteInput(coordinator: inputCoordinator)
        input.host = self
        return input
    }()

    /// The channel list a right swipe brings in over the picture.
    private var channelSidebar: LiveChannelSidebarView?

    /// One front door for transport input. A Play/Pause can reach this VC as a
    /// press and ALSO as a system remote command for the same click; both go
    /// through here and it dedupes them, so the stream toggles once.
    private let inputCoordinator = PlaybackInputCoordinator()

    /// The rail's own controls hold focus (not the content anchor): set by an Up or Down from
    /// the picture or a click, cleared when the rail hides.
    private var controlsFocusMode = false
    /// Whether the rail was up before the content Up/Down that is being handled.
    private var railWasUpAtVerticalPress = false

    /// The viewer's own pause. Kept apart from engine state: a paused live
    /// session keeps buffering, and the timeline stays up while paused.
    private var isUserPaused = false

    /// A live-only source (no rewind window) resumes at its edge once a pause
    /// has left it this far behind. Matches the engine's old snap rule (#926).
    private static let liveOnlyResumeSnapSeconds: TimeInterval = 45

    /// Scrubbing the rewind window, on the engine's session axis. Same model as VOD's.
    private let scrub = PlayerScrubSession()
    private var scrubObservation: AnyCancellable?
    /// Skips while playing stack here and land as one seek once the presses
    /// settle: AVPlayer cancelling its segment loads for every superseded
    /// seek is what takes a live item down under a held button. Re-attached
    /// to each session's player.
    private let windowSeeker = LiveWindowSeekController()

    /// The preview the next fetch is for; see `requestScrubThumbnail`.
    private var thumbnailWanted: Double?
    /// The engine's frame at the preview, decoded from what it already holds.
    private var scrubThumbnail: UIImage?
    private var scrubThumbnailTask: Task<Void, Never>?

    /// Timeline without the rail: the programme bar and live badge, shown for
    /// a skip or a pause. Focus stays on the content anchor, so Left/Right keep
    /// skipping instead of walking the rail buttons.
    private var timelineVisible = false
    private var timelineHideTimer: Timer?
    /// Refreshes the bar and badge once a second while either is on screen.
    private var timelineTicker: Timer?
    private let timeshiftBadge = LiveTimeshiftBadgeView()
    private let noticeView = LiveNoticeView()
    private let timelineScrim = ChromeScrimView()

    /// Called once when the player is dismissed, with the channel on screen at
    /// that moment (the viewer may have changed channels in the player), so
    /// the guide can put focus back on it.
    var onDismiss: ((UnifiedChannel) -> Void)?

    /// The channel currently playing.
    var playingChannel: UnifiedChannel { channel }

    /// Back with the chrome down keeps the channel going somewhere else (the
    /// guide's corner) instead of stopping it, when the host offers a place.
    /// The session is handed over running; the player then closes.
    var onMinimize: ((LiveTVSessionHandoff) -> Void)?

    /// Multiview from the rail: the running session moves into the first
    /// tile. The host presents multiview once this player has closed.
    var onOpenMultiview: ((LiveTVSessionHandoff) -> Void)?

    /// The Scores pane's leading "Watch with Scores" card; hidden while nil.
    var onWatchWithScores: (() -> Void)?

    /// The guide's embedded preview box, in window coordinates, when the
    /// player was opened from the Live TV guide. The entry transition grows
    /// the player out of this rect; Back collapses it back into it, so the
    /// picture lands exactly where the guide's box is. Nil for other hosts
    /// (browse page, multiview), which keep their stock presentation.
    var entryZoomRect: CGRect?
    /// Guards the entry collapse so the zoom transform is applied exactly
    /// once, after the view has real bounds (see `collapseForEntryZoom`).
    private var hasCollapsedForEntry = false
    /// Guards the entry grow so the zoom-out animation starts exactly once,
    /// from the first non-trivial state (see `growFromEntryZoom`).
    private var hasGrownForEntry = false
    /// Guards the Back path so a second Menu press mid-zoom cannot run the
    /// exit twice.
    private var isLeavingPlayer = false
    /// Overlay mode: the view controller whose view stays mounted beneath the
    /// player (the guide). When set, the player's view is added straight to
    /// the window as a layer on top of the live guide rather than being
    /// presented modally, so both zoom transitions composite over the guide
    /// instead of a black window background. Nil in modal mode.
    private weak var overlayHost: UIViewController?
    /// Keeps the player alive while it is mounted as an overlay: nothing else
    /// retains it (there is no modal presentation stack), and the view alone
    /// would outlive the controller.
    private var overlaySelfRetainer: LiveTVAetherPlayerViewController?
    /// The container the overlay player view mounts in while it is an overlay:
    /// a plain sibling of the host view on the window, kept interactive even
    /// while the host is inert. It deliberately does NOT splice the responder
    /// chain. UIKit already wires this controller's root view to the controller
    /// (`view.next` → vc), so presses reach `pressesBegan` through that wiring
    /// alone; a manual `bridge.next` → vc link on top of UIKit's own
    /// `vc.next` → bridge (the view's superview) closes a vc ↔ bridge cycle and
    /// the next responder-chain walk recurses until the stack overflows.
    private var overlayBridge: UIView?

    /// The scoreboard game the programme on screen shows, kept by `updateRailContent`.
    private(set) var matchedGame: (league: League, game: ScoreGame)?
    private var scoresObservation: AnyCancellable?
    /// Built once and reused: a board is up to ~60 cards, too slow to rebuild on every visit.
    private var scoresPane: LiveScoresPaneView?

    init(channel: UnifiedChannel, adopting session: LiveTVSessionHandoff? = nil) {
        self.channel = session?.channel ?? channel
        self.pendingAdoption = session
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    #if DEBUG
    /// The live player on screen, for DEBUG launch hooks.
    static weak var debugCurrent: LiveTVAetherPlayerViewController?
    func debugHiddenDirection(up: Bool) { remoteInput.handleContentVertical(up: up) }
    func debugHideRail() { hideRail() }
    func debugPresent(_ name: String) { name == "info" ? presentInfoPanel() : openChannelsFromRail() }
    func debugMenu() { remoteInput.handleMenuPress() }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        #if DEBUG
        Self.debugCurrent = self
        #endif
        view.backgroundColor = .black

        engineSurfaceView.frame = view.bounds
        engineSurfaceView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(engineSurfaceView)

        joinBackdrop.frame = view.bounds
        joinBackdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(joinBackdrop)
        loadingSpinner.onChange = { [weak self] spinning in
            guard let self else { return }
            if spinning {
                self.joinBackdrop.show(LiveJoinBackdropContent.make(
                    program: LiveTVDataStore.shared.getCurrentProgram(for: self.channel)))
            } else {
                self.joinBackdrop.hide()
            }
        }
        loadingSpinner.color = .white
        loadingSpinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingSpinner)
        NSLayoutConstraint.activate([
            loadingSpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingSpinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        loadingSpinner.startAnimating()

        // ORDER MATTERS: the overlay must be added BEFORE setupChrome, so the
        // rail and progress bar sit in front of it and captions slide up
        // behind the chrome rather than over it. Same z-order as VOD.
        mountSubtitleOverlay()
        observeCaptionAppearance()
        setupChrome()
        bindScrubSession()

        inputCoordinator.target = self
        NowPlayingService.shared.attachLive(inputCoordinator: inputCoordinator)
        MusicQueue.shared.liveTVSessionBegan(ObjectIdentifier(self))
        // Live TV is watched lean-back for long stretches with no input; the
        // screensaver must not take over mid-programme.
        UIApplication.shared.isIdleTimerDisabled = true

        // Backgrounding or sleep ends the session: the engine tears its
        // pipeline down and the tune expires, so resuming only showed black (#390).
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil)

        startPlayback()

        // What is already set to record, for the rail's record button.
        Task { @MainActor [weak self] in
            await LiveTVDataStore.shared.refreshScheduledRecordings()
            self?.updateRailContent()
        }
    }

    /// Builds the player for `channel` and starts the join. Called on load and
    /// again for every in-place channel switch, so it must assume NOTHING is
    /// left over from a previous session except a kept, stopped player —
    /// `teardownPlaybackSession()` is the matching half.
    private func startPlayback() {
        loadingSpinner.startAnimating()
        isUserPaused = false

        // Sticky per-channel subtitle delay (OSD stepper). Re-read per channel:
        // the key is derived from the channel id.
        subtitleDelaySeconds = SubtitleAdjustments.delay(forKey: subtitleMediaKey)
        subtitleHeightUnits = SubtitleAdjustments.heightUnits
        subtitleModel.delaySeconds = subtitleDelaySeconds

        let adopted = pendingAdoption
        pendingAdoption = nil
        let aether = adopted?.player ?? aetherPlayer ?? AetherPlayer()
        if let adopted {
            liveKeepalive = adopted.keepalive
            isNativeHLSRoute = adopted.isNativeHLSRoute
            recordingStart = adopted.recordingStart
            liveLag = adopted.liveLag
        }
        if aetherPlayer !== aether {
            aetherPlayer = aether
            aether.bind(view: engineSurfaceView)
        }
        aether.fillsScreen = fillsScreen
        windowSeeker.attach(LiveWindowSeekController.Player(
            window: { [weak aether] in
                guard let shift = aether?.liveTimeshift, let range = shift.seekableRange else { return nil }
                return LiveSeekableWindow(lowerBound: range.lowerBound, upperBound: shift.edgeTime)
            },
            position: { [weak aether] in aether?.liveTimeshift.playhead ?? 0 },
            seek: { [weak self] in await self?.seekLive(to: $0) },
            seekToLiveEdge: { [weak self] in await self?.seekToLiveEdge() },
            play: { [weak aether] in aether?.play() },
            isUserPaused: { [weak self] in self?.isUserPaused ?? false },
            reach: { [weak self] in
                guard let self, let start = self.recordingStart else { return (0, 0) }
                return start.reach(lag: self.liveLag)
            }
        ))
        windowSeeker.onChange = { [weak self] in self?.stagedSeekChanged() }
        checkStreamChoices()
        bindAetherSubtitles(aether)
        captionsOnMute = CaptionsOnMuteLogic()
        aether.$subtitleTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applySystemCaptions()
                self?.updateCaptionsOnMute()
            }
            .store(in: &cancellables)
        bindNativeLegibleAttachment(aether)

        aether.playbackStatePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                switch state {
                case .playing:
                    self.updateRailContent()
                case .failed(let error):
                    self.finishJoinTelemetry { $0.failed(reason: "state_failed") }
                    guard !self.isFallbackInFlight else { return }
                    self.advanceFallback(after: error)
                default:
                    break
                }
            }
            .store(in: &cancellables)

        // The join ends when the picture is up, not at `.playing`, which the
        // software path reports before any frame exists (#323). Telemetry ends
        // on the same edge, so it measures what the viewer waits for.
        aether.hasPresented
            .receive(on: DispatchQueue.main)
            .filter { $0 }
            .sink { [weak self] _ in
                guard let self else { return }
                self.loadingSpinner.stopAnimating()
                self.finishJoinTelemetry { $0.joined(codec: self.aetherPlayer?.sourceVideoCodecName) }
            }
            .store(in: &cancellables)

        // The engine parked a source it cannot revive (a transcode that
        // respawned from byte 0, a frozen playlist). Only a fresh URL and a new
        // load bring it back, which for Plex means a new tune.
        aether.liveSourceResets
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rejoinAfterSourceReset() }
            .store(in: &cancellables)

        // Keep the rail's audio meta line current as the engine reports tracks.
        aether.$audioTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateRailContent() }
            .store(in: &cancellables)
        // The tracks for Control Center and the TV Remote app, engine demux only (as the panels).
        Publishers.CombineLatest4(aether.$audioTracks, aether.$subtitleTracks,
                                  aether.$activeAudioTrackId, aether.$activeSubtitleTrackId)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] audio, subtitles, audioId, subtitleId in
                guard let self else { return }
                let engineSubtitles = self.isPlayingRemoteHLSDirectly ? [] : subtitles
                NowPlayingService.shared.updateLiveTracks(
                    audio: audio, subtitles: engineSubtitles, audioId: audioId, subtitleId: subtitleId
                ) { [weak self] type, id in
                    guard let self, let aether = self.aetherPlayer else { return }
                    if type == .audible {
                        if let id { aether.selectAudioTrack(id: id) }
                        self.updateRailContent()
                    } else {
                        if self.systemCaptionsOnMute.isActive { self.captionsOnMute.userPicked() }
                        aether.selectSubtitleTrack(id: id)
                    }
                }
            }
            .store(in: &cancellables)
        // And the Record button, the moment a recording is set or cancelled.
        LiveTVDataStore.shared.$scheduledRecordings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateRailContent() }
            .store(in: &cancellables)

        if adopted != nil {
            // Already joined elsewhere and still running: this surface only
            // takes over the picture. No resolve, no tune, no load.
            loadingSpinner.stopAnimating()
            if !aether.intendsToPlay { aether.play() }
            didStartPlaying()
            updateRailContent()
            return
        }

        streamLoadTask = Task { @MainActor in
            // Resolve performs the Plex tune step for cloud-EPG/DVB channels;
            // other sources pass straight through.
            joinTelemetry = LiveJoinTelemetry()
            let resolved: URL?
            let recordingStart: LiveRecordingStart?
            do {
                (resolved, recordingStart) = try await LiveResolveTiming.$begin.withValue(joinTelemetry?.phaseHook) {
                    try await LiveTVDataStore.shared.resolveStreamURLAndRecordingStart(for: channel)
                }
            } catch {
                if Task.isCancelled { finishJoinTelemetry { $0.abandoned() }; return }
                finishJoinTelemetry { $0.failed(reason: "resolve_failed") }
                await endJoin(notice: Self.notice(forResolveError: error))
                return
            }
            if Task.isCancelled {
                if let resolved { PlexLiveTimelineKeepalive.release(resolved, sourceID: channel.sourceId) }
                finishJoinTelemetry { $0.abandoned() }
                return
            }
            guard let url = resolved else {
                finishJoinTelemetry { $0.failed(reason: "resolve_failed") }
                await endJoin(notice: Self.noStreamNotice)
                return
            }
            // Raw tuned-session HLS must go through the engine demuxer:
            // AVPlayer's native HLS path can't decode broadcast mp2 audio
            // or the DVB/teletext subtitles that direct play preserves.
            let forceEngineDemux = url.path.hasPrefix("/livetv/sessions/")
            let route = AetherPlayer.liveRoute(for: url, forceEngineDemux: forceEngineDemux)
            isNativeHLSRoute = route == .nativeHLS
            joinTelemetry?.resolveFinished(url: url, route: route)
            startLiveSessionKeepAlive(for: url)
            if channel.sourceType != .plex { startEarlyBusyCheck(for: url) }
            let asksForStart = !joinsLiveWithoutAsking
            joinsLiveWithoutAsking = false
            var fromStart: LiveRecordingStart?
            if asksForStart, let recordingStart, await askStartsFromBeginning(recordingStart.recording) {
                fromStart = recordingStart
            }
            if Task.isCancelled { finishJoinTelemetry { $0.abandoned() }; return }
            self.recordingStart = fromStart
            liveLag = fromStart?.lag(at: Date()) ?? 0
            do {
                try await aether.loadLive(
                    url: fromStart?.url ?? url,
                    headers: LiveTVClientIdentity.streamHeaders(for: channel),
                    forceEngineDemux: forceEngineDemux,
                    joinsAtRecordingStart: fromStart != nil
                )
                busyCheckTask?.cancel()  // the source opened, so it had a connection
                if Task.isCancelled { finishJoinTelemetry { $0.abandoned() }; return }
                joinTelemetry?.loadFinished(videoRoute: aether.videoRouteName)
                aether.play()
                didStartPlaying()
            } catch {
                if Task.isCancelled { finishJoinTelemetry { $0.abandoned() }; return }
                finishJoinTelemetry { $0.failed(reason: "engine_load_failed") }
                // The state sink may already have started the ladder on this failure.
                if !isFallbackInFlight { self.advanceFallback(after: error) }
            }
        }
    }

    /// Leaves the player so the host screen is what the user returns to. The
    /// normal dismissal path (`viewDidDisappear`) releases the tuner.
    @objc func appDidEnterBackground() {
        guard presentingViewController != nil || overlayHost != nil, !isBeingDismissed else { return }
        dismissPlayer(animated: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Start collapsed over the guide's embedded preview box; the grow back
        // to full screen plays from the first non-trivial state (see
        // `collapseForEntryZoom`). Applied as early as possible, so the grow
        // never flashes its untransformed state.
        collapseForEntryZoom()
    }

    /// Applies the entry's collapsed zoom transform exactly once, as soon as
    /// the view has bounds worth measuring against.
    private func collapseForEntryZoom() {
        guard entryZoomRect != nil, !hasCollapsedForEntry,
              view.bounds.width > 0, view.bounds.height > 0 else { return }
        hasCollapsedForEntry = true
        view.transform = Self.zoomTransform(for: view, into: entryZoomRect!)
        growFromEntryZoom()
    }

    /// Plays the entry grow (collapsed → full screen) exactly once. Driven
    /// from whichever lifecycle point first holds the collapsed state: with an
    /// `animated: false` presentation, `viewDidAppear` can run before the
    /// view's first layout pass, when bounds are still zero — animating then
    /// would be identity→identity, a silent no-op, and the collapse applied
    /// later in layout would never grow. Starting the grow from the collapse
    /// itself covers both orderings.
    private func growFromEntryZoom() {
        guard entryZoomRect != nil, hasCollapsedForEntry, !hasGrownForEntry else { return }
        hasGrownForEntry = true
        UIView.animate(withDuration: 0.45, delay: 0, options: .curveEaseOut) {
            self.view.transform = .identity
        } completion: { _ in
            self.view.transform = .identity
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Multiview's full-screen hand-off left a cover behind this screen.
        LiveHandoffCover.hide(in: view.window)
        remoteInput.start()
        // No-op when the collapse already started the grow; covers the order
        // where the transform landed in `viewWillAppear` instead.
        growFromEntryZoom()
    }

    /// The transform that lays the view's untransformed frame over `rect`
    /// (window coordinates) — the same mapping `PostVideoOverlayView.fitting`
    /// uses for its grow/shrink morphs.
    private static func zoomTransform(for view: UIView, into rect: CGRect) -> CGAffineTransform {
        guard view.bounds.width > 0, view.bounds.height > 0,
              rect.width > 0, rect.height > 0 else { return .identity }
        return CGAffineTransform(translationX: rect.midX - view.center.x,
                                y: rect.midY - view.center.y)
            .scaledBy(x: rect.width / view.bounds.width,
                      y: rect.height / view.bounds.height)
    }

    // Safety net: a dismissal the guard below misses must not leave Music stood down.
    deinit {
        let session = ObjectIdentifier(self)
        Task { @MainActor in MusicQueue.shared.liveTVSessionEnded(session) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        remoteInput.stop()
        guard isBeingDismissed || isMovingFromParent else { return }
        performDepartureTeardown()
    }

    /// Everything a player exit does for the app: end the session, drop every
    /// chrome layer, tell the host which channel ended up on screen. Shared by
    /// the modal dismissal path (`viewDidDisappear`) and the overlay removal
    /// path (`removeOverlay`).
    private func performDepartureTeardown() {
        cancelRetune()
        teardownPlaybackSession()
        autoHideTimer?.invalidate()
        autoHideTimer = nil
        programInfoTimer?.invalidate()
        programInfoTimer = nil
        activePanel?.dismissPanel()
        activePanel = nil
        subtitleOverlay?.removeFromSuperview()
        subtitleOverlay = nil
        NotificationCenter.default.removeObserver(
            self,
            name: CaptionAppearance.changedNotification,
            object: nil
        )
        timelineHideTimer?.invalidate()
        timelineHideTimer = nil
        stopTimelineTicker()
        NowPlayingService.shared.detachLive(inputCoordinator: inputCoordinator)
        MusicQueue.shared.liveTVSessionEnded(ObjectIdentifier(self))
        inputCoordinator.invalidate()
        UIApplication.shared.isIdleTimerDisabled = false
        onDismiss?(channel)
    }

    // MARK: - Overlay mode

    /// Mounts the player as a live layer on top of `host` (the guide) inside
    /// the same window, instead of a modal presentation. The guide stays
    /// mounted underneath and keeps refreshing, so both zoom transitions
    /// composite over live content rather than over a black window background.
    ///
    /// The host's interactivity is switched off while the overlay is up so the
    /// focus engine stops handing presses to the guide beneath; interaction is
    /// restored on removal. Presses still reach this controller's `pressesBegan`
    /// through UIKit's own root-view wiring (`view.next` → vc), not a manual
    /// splice — see `overlayBridge`.
    func presentAsOverlay(on host: UIViewController) {
        guard overlayHost == nil else { return }
        overlayHost = host
        overlaySelfRetainer = self
        host.view.isUserInteractionEnabled = false
        let containerView: UIView = host.view.window ?? host.view
        // The bridge is a plain sibling of the host view on the window, so it
        // stays interactive even while the host is inert. It must NOT splice the
        // responder chain: UIKit already wires this controller's root view to the
        // controller (`view.next` → vc), so presses reach `pressesBegan` through
        // that wiring alone. A manual `bridge.next` → vc link on top of UIKit's
        // own `vc.next` → bridge (the superview) closes a vc ↔ bridge cycle and
        // the next responder-chain walk overflows the stack.
        let bridge = UIView(frame: containerView.bounds)
        bridge.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlayBridge = bridge
        containerView.addSubview(bridge)
        view.frame = bridge.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bridge.addSubview(view)
        // Pull focus out of the (now inert) guide and into this player.
        bridge.setNeedsFocusUpdate()
        bridge.updateFocusIfNeeded()
        // Take first refusal on the Menu button while the overlay is up: there is
        // no modal presentation for the system's Menu-dismiss gesture to act on,
        // so without this the press falls through to the guide/root shell behind.
        MenuPressInterceptor.register(self)
        // Manual containment: run the same viewWillAppear/viewDidAppear path a
        // presentation would, so the entry zoom, input start and the handoff
        // cover all behave identically.
        beginAppearanceTransition(true, animated: false)
        endAppearanceTransition()
    }

    /// Tears down the overlay mount: drops the layer, restores the host and
    /// runs the same departure teardown a modal dismissal would.
    private func removeOverlay(from host: UIViewController, completion: (() -> Void)? = nil) {
        overlayHost = nil
        overlaySelfRetainer = nil
        MenuPressInterceptor.resign(self)
        host.view.isUserInteractionEnabled = true
        beginAppearanceTransition(false, animated: false)
        view.removeFromSuperview()
        overlayBridge?.removeFromSuperview()
        overlayBridge = nil
        endAppearanceTransition()
        remoteInput.stop()
        performDepartureTeardown()
        completion?()
    }

    /// Leaves the player entirely, past every chrome layer. The layered
    /// `dismiss(animated:)` override below peels one layer per Menu press, so
    /// a programmatic exit clears the layers first.
    private func dismissPlayer(animated: Bool = true, completion: (() -> Void)? = nil) {
        activePanel?.dismissPanel()
        activePanel = nil
        railVisible = false
        timelineVisible = false
        if overlayHost != nil {
            // Overlay mode: there is no modal presentation to dismiss; route
            // through the leave path that removes the overlay layer.
            leavePlayerNow(animated: animated, completion: completion)
            return
        }
        super.dismiss(animated: animated, completion: completion)
    }

    /// Carry the running channel into multiview as its first tile. `open`
    /// replaces `onOpenMultiview` (the host's "Watch with Scores").
    func openMultiview(with open: ((LiveTVSessionHandoff) -> Void)? = nil) {
        guard let onOpenMultiview = open ?? onOpenMultiview, let session = detachSession() else { return }
        // No dismiss animation: multiview opens with this picture full screen
        // and shrinks it into its tile, so the screen behind never shows.
        LiveHandoffCover.show(under: self)
        dismissPlayer(animated: false) {
            onOpenMultiview(session)
        }
    }

    /// A whole new join on the same channel, after the engine gave up on the
    /// source. Not counted against the fallback ladder: the source died, the
    /// route did not fail.
    ///
    /// Every Plex retune grabs a tuner again, so they are bounded: one at a
    /// time, spaced, and capped within a few minutes. A source that keeps dying
    /// ends in the failure notice instead of a tune loop.
    private func rejoinAfterSourceReset() {
        guard !isFallbackInFlight, !isBeingDismissed else { return }
        guard retuneTask == nil else { retunePending = true; return }
        // Let the dead session go now: its tuner is free while this waits,
        // and its player can't start the fallback ladder alongside.
        teardownPlaybackSession(keepingPlayer: true)
        guard let delay = retuneBudget.reserve(now: ProcessInfo.processInfo.systemUptime) else {
            streamLoadTask = Task { @MainActor in await self.endJoin(notice: Self.sourceLostNotice) }
            return
        }
        loadingSpinner.startAnimating()
        retuneTask = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled else { return }
            self.retunePending = false
            self.startPlayback()
            await self.streamLoadTask?.value
            guard !Task.isCancelled else { return }
            self.retuneTask = nil
            if self.retunePending {
                self.retunePending = false
                self.rejoinAfterSourceReset()
            }
        }
    }

    private func cancelRetune() {
        retuneTask?.cancel()
        retuneTask = nil
        retunePending = false
    }

    /// Hands the running session to another surface without stopping it: no
    /// re-tune, no gap in the picture. Everything this player hooked onto the
    /// session is unhooked, and the player is left with nothing to tear down.
    /// nil while there is no engine session to hand over (still joining, or
    /// on the last-resort AVPlayer).
    private func detachSession() -> LiveTVSessionHandoff? {
        guard let aether = aetherPlayer, lastResortPlayer == nil, !isJoining else { return nil }
        endScrub()
        streamLoadTask?.cancel()
        streamLoadTask = nil
        finishJoinTelemetry { $0.abandoned() }
        // The A/V measurement is of a fullscreen join. After the handoff other
        // engines may run, and their lines would read as this one's.
        aether.finishAVCapture()
        cancellables.removeAll()
        nativeItemObservation = nil
        nativeLegibleActive = false
        if let output = nativeLegibleOutput, let item = nativeLegibleItem {
            item.remove(output)
        }
        nativeLegibleOutput = nil
        nativeLegibleBridge = nil
        nativeLegibleItem = nil
        nativeLegibleGroup = nil
        resetNativeLegibleState()
        subtitleModel.update(cues: [])
        NSLog("VC UNBIND F id=\(ObjectIdentifier(engineSurfaceView).hashValue)")
        aether.unbind(view: engineSurfaceView)
        // The next surface (a multiview tile) fits its picture.
        aether.fillsScreen = false

        let handoff = LiveTVSessionHandoff(channel: channel, player: aether,
                                           keepalive: liveKeepalive, isNativeHLSRoute: isNativeHLSRoute,
                                           recordingStart: recordingStart, liveLag: liveLag)
        aetherPlayer = nil
        // The handed-off session keeps its keepalive; teardown stops this one.
        liveKeepalive = PlexLiveTimelineKeepalive()
        isNativeHLSRoute = false
        return handoff
    }

    /// True between the start of a join and the first frame: the engine is
    /// still loading, so there is nothing yet worth handing over.
    private var isJoining: Bool { loadingSpinner.isAnimating }

    /// Unwinds everything `startPlayback()` set up, leaving the VC's chrome
    /// (rail, overlay host, observers) intact. Used both by dismissal and by
    /// an in-place channel switch, so the two can never drift apart.
    private func didStartPlaying() {
        watchCreditTask?.cancel()
        watchCreditTask = LiveTVDataStore.shared.beganWatching(channel)
    }

    private func teardownPlaybackSession(keepingPlayer: Bool = false) {
        liveLag = 0
        recordingStart = nil
        endScrub()
        // The fetch belongs to the outgoing player.
        scrubThumbnailTask?.cancel()
        scrubThumbnailTask = nil
        thumbnailWanted = nil
        scrubThumbnail = nil
        windowSeeker.reset()
        streamLoadTask?.cancel()
        streamLoadTask = nil
        busyCheckTask?.cancel()
        busyCheckTask = nil
        watchCreditTask?.cancel()
        watchCreditTask = nil
        streamChoicesTask?.cancel()
        streamChoicesTask = nil
        railView.setQualityAvailable(false)
        // Backing out before first frame still ends the transaction. An
        // unfinished one would otherwise hang until the SDK times it out and
        // land as a bogus outlier.
        finishJoinTelemetry { $0.abandoned() }
        stopLiveSessionKeepAlive()
        lastResortPlayer?.pause()
        lastResortPlayer = nil
        lastResortLayer?.removeFromSuperlayer()
        lastResortLayer = nil
        nativeLegibleActive = false
        if let output = nativeLegibleOutput, let item = nativeLegibleItem {
            item.remove(output)
        }
        nativeLegibleOutput = nil
        nativeLegibleBridge = nil
        nativeLegibleItem = nil
        nativeLegibleGroup = nil
        isNativeHLSRoute = false
        nativeItemObservation = nil
        resetNativeLegibleState()
        // Drop the outgoing channel's cues: on a switch the overlay would
        // otherwise keep painting them until the new session publishes.
        subtitleModel.update(cues: [])
        if keepingPlayer {
            // The next join loads on this engine, which skips the display
            // mode write when the format is unchanged (#419).
            aetherPlayer?.stop(resetDisplayCriteria: false)
        } else {
            aetherPlayer?.stop()
            aetherPlayer?.unbind(view: engineSurfaceView)
            aetherPlayer = nil
        }
        // Every subscription in this set is bound to the player built by
        // startPlayback(); a stale one would feed the next session's UI from
        // the dead player.
        cancellables.removeAll()
        // Fallback ladder is per-session: a new channel starts at the top.
        fallbackStage = 0
        isFallbackInFlight = false
    }

    // MARK: - Chrome (glass rail + panels)

    private func setupChrome() {
        // The content anchor: above the video, captions and join cover, below the scrim and
        // every control (the engine's occlusion test is geometric).
        remoteInput.install(in: view, above: nil)

        // AVKit's control dimming, behind the rail and the timeline, below the anchor.
        timelineScrim.isHidden = true
        timelineScrim.alpha = 0
        timelineScrim.isUserInteractionEnabled = false
        view.insertSubview(timelineScrim, belowSubview: remoteInput.contentAnchor)
        timelineScrim.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            timelineScrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            timelineScrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            timelineScrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            timelineScrim.topAnchor.constraint(equalTo: view.topAnchor),
        ])

        railView.alpha = 0
        view.addSubview(railView)
        railView.translatesAutoresizingMaskIntoConstraints = false
        progressBar.alpha = 0
        view.addSubview(progressBar)
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        // The Up Next button is the channel list on live (see
        // setChannelListAvailable).
        railView.setChannelListAvailable(true)
        railView.setInsightsAvailable(false)
        railView.setLoading(false)
        railView.onMultiview = { [weak self] in self?.openMultiview() }
        railView.setMultiviewAvailable(onOpenMultiview != nil)
        NSLayoutConstraint.activate([
            railView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            railView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            railView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            railView.heightAnchor.constraint(equalToConstant: PlayerRailView.railHeight),

            // Programme bar where VOD (and AVKit) put the scrubber.
            progressBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PlayerRailView.sideInset),
            progressBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -PlayerRailView.sideInset),
            progressBar.topAnchor.constraint(equalTo: railView.topAnchor, constant: PlayerRailView.barTop),
        ])
        railView.installPillEntryGuide(on: progressBar)

        view.addSubview(scrubberProxy)
        scrubberProxy.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scrubberProxy.leadingAnchor.constraint(equalTo: progressBar.leadingAnchor),
            scrubberProxy.trailingAnchor.constraint(equalTo: progressBar.trailingAnchor),
            scrubberProxy.topAnchor.constraint(equalTo: progressBar.topAnchor, constant: -8),
            scrubberProxy.bottomAnchor.constraint(equalTo: progressBar.topAnchor, constant: 56),
        ])
        railView.scrubberFocusProxy = scrubberProxy
        remoteInput.wire(scrubberProxy: scrubberProxy)
        // Where the picture sits relative to live. Right-aligned just above the
        // track, which keeps it below the rail's button row.
        timeshiftBadge.isHidden = true
        timeshiftBadge.alpha = 0
        view.addSubview(timeshiftBadge)
        timeshiftBadge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            timeshiftBadge.trailingAnchor.constraint(equalTo: progressBar.trailingAnchor),
            timeshiftBadge.bottomAnchor.constraint(equalTo: progressBar.topAnchor, constant: -10),
        ])

        // Top of the picture, clear of every focus target below.
        view.addSubview(noticeView)
        noticeView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            noticeView.topAnchor.constraint(equalTo: view.topAnchor, constant: 60),
            noticeView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        ])

        railView.onSubtitles = { [weak self] in self?.presentSubtitlePanel() }
        railView.onSubtitlesHold = { [weak self] in self?.toggleSubtitles() }
        railView.onAudio = { [weak self] in self?.presentAudioPanel() }
        railView.onQuality = { [weak self] in self?.presentStreamPanel() }
        railView.onInfo = { [weak self] in self?.presentInfoPanel() }
        railView.onUpNext = { [weak self] in self?.openChannelsFromRail() }
        railView.onScores = { [weak self] in self?.presentScoresPanel() }
        railView.onDetails = { [weak self] in self?.presentDetailsPanel() }
        railView.setDetailsAvailable(true)
        // Moving across the pills while a pane is open switches its tab.
        railView.onPillFocused = { [weak self] pill in
            guard let self, self.activePanel?.isPane == true, pill !== self.openPanePill else { return }
            if pill === self.railView.infoButton { self.presentInfoPanel() }
            if pill === self.railView.scoresButton { self.presentScoresPanel() }
            if pill === self.railView.detailsButton { self.presentDetailsPanel() }
        }
        railView.onGoLive = { [weak self] in self?.goLive() }
        railView.onRecord = { [weak self] in self?.presentRecordPanel() }

        updateRailContent()
        // A scores fetch landing can bring the Scores pill up.
        scoresObservation = ScoreboardPoller.shared.$boards
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateRailContent() }

        // The guide's "current programme" rolls over on its own clock.
        programInfoTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateRailContent()
                self?.channelSidebar?.refreshPrograms()
            }
        }
    }

    /// Whether the rail last showed "behind live" (Go Live, the offset badge).
    private var showsBehindLive = false

    /// Behind live once half a minute back, and live again only within ten
    /// seconds of the edge, so a stream hovering near either line never
    /// flips the rail back and forth.
    nonisolated static func isBehindLive(behindSeconds: Double, wasBehind: Bool) -> Bool {
        wasBehind ? behindSeconds > 10 : behindSeconds >= 30
    }

    /// Rail metadata from GUIDE data: programme title, channel line, air
    /// window, and the engine's current audio track. Timeshift-aware: a viewer
    /// behind live is watching the past, so the programme, the bar and the
    /// clock label describe the picture on screen, not the wall clock.
    /// The rewind-window timeline: the programme on air now, plus the earlier
    /// programmes the window reaches into.
    private func windowTimelineLayout(now: Date, windowSeconds: Double, behind: Double) -> LiveTimelineLayout? {
        let store = LiveTVDataStore.shared
        let onAir = store.program(for: channel, at: now) ?? store.getCurrentProgram(for: channel)
        let earlier = onAir.map {
            store.getPrograms(for: channel,
                              startDate: now.addingTimeInterval(-LiveTimelineLayout.maximumLookback),
                              endDate: $0.startTime)
        } ?? []
        return LiveTimelineLayout(now: now, program: onAir, earlierPrograms: earlier,
                                  seekWindowSeconds: windowSeconds, behindLiveSeconds: behind)
    }

    private func updateRailContent() {
        let store = LiveTVDataStore.shared
        let shift = aetherPlayer?.liveTimeshift ?? AetherPlayer.LiveTimeshift.idle
        let hasRewindWindow = shift.seekableRange != nil
        let behind = hasRewindWindow ? max(0, shift.behindLiveSeconds) : 0
        // A session joined at a recording's start runs behind live by `liveLag`.
        let now = Date().addingTimeInterval(-liveLag)
        let onScreenAt = now.addingTimeInterval(-behind)
        // Scrubbing: the clock time Play would resume at, and the programme
        // airing then, which is what the bar and title describe. Skips still
        // settling show the same way, at where they will land.
        let scrubAt = previewTarget(in: shift).map { now.addingTimeInterval(-(shift.edgeTime - $0)) }
        let current = store.program(for: channel, at: scrubAt ?? onScreenAt) ?? store.getCurrentProgram(for: channel)

        let eyebrow = [channel.channelNumber.map(String.init), channel.name]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        railView.setTitle(current?.title ?? channel.name, eyebrow: eyebrow.isEmpty ? nil : eyebrow)

        // Not the engine's `isAtLiveEdge` (one segment): streams drift that
        // far on their own, and Go Live bounced in and out, shifting the rail.
        let isBehindLive = liveLag > 0 || (hasRewindWindow
            && Self.isBehindLive(behindSeconds: behind, wasBehind: showsBehindLive))
        showsBehindLive = isBehindLive

        // Programme progress bar: the show's air window, the playhead at the
        // picture on screen, and (when timeshifted) the buffered stretch up to
        // now. With a rewind window reaching past the programme's start, the
        // bar reaches back over it (at most four hours), cut at the earlier
        // programmes it covers, with the reachable part filled. Hidden with
        // neither guide data nor a window to measure.
        if let range = shift.seekableRange,
           let layout = windowTimelineLayout(now: now, windowSeconds: shift.edgeTime - range.lowerBound,
                                             behind: behind) {
            let span = layout.end.timeIntervalSince(layout.start)
            func date(_ fraction: Double) -> Date { layout.start.addingTimeInterval(span * fraction) }
            progressBar.isHidden = false
            progressBar.updateLiveTimeline(
                startTime: layout.start,
                currentTime: onScreenAt,
                endTime: layout.end,
                liveEdgeTime: isBehindLive ? now : nil,
                scrubTime: scrubAt,
                scrubThumbnail: scrubAt == nil ? nil : scrubThumbnail,
                seekableStart: layout.seekableStart.map(date),
                sectionBoundaries: layout.boundaries.map(date),
                scanLevel: scrub.scrubSpeed,
                isWheelScrubbing: scrub.wheelScrubbing
            )
        } else if let current, current.endTime > current.startTime {
            progressBar.isHidden = false
            progressBar.updateLiveTimeline(
                startTime: current.startTime,
                currentTime: onScreenAt,
                endTime: current.endTime,
                liveEdgeTime: isBehindLive ? now : nil,
                scrubTime: scrubAt,
                scrubThumbnail: scrubAt == nil ? nil : scrubThumbnail,
                scanLevel: scrub.scrubSpeed,
                isWheelScrubbing: scrub.wheelScrubbing
            )
        } else {
            progressBar.isHidden = true
        }
        updateScrubberFocus()

        timeshiftBadge.update(behindLiveSeconds: behind + liveLag, isLive: !isBehindLive, isPaused: isUserPaused)
        railView.setGoLiveAvailable(isBehindLive)
        railView.setRecordState(
            available: store.canRecord(channel) && current != nil,
            isRecording: current.map { store.activeRecording(for: $0) != nil } ?? false
        )
        updateScoresMatch(current)


        NowPlayingService.shared.updateLive(
            title: current?.title ?? channel.name,
            channelName: channel.name,
            isPlaying: !isUserPaused,
            artworkURL: current?.posterURL ?? current?.landscapeURL ?? current?.iconURL ?? channel.logoURL,
            onScreenAt: onScreenAt
        )
    }

    /// Matches the programme on screen to a game, fetching scores when it might be one.
    private func updateScoresMatch(_ program: UnifiedProgram?) {
        let poller = ScoreboardPoller.shared
        if let program, GameMatcher.mightBeGame(program) {
            Task { await poller.refreshIfStale(maxAge: 300) }
            matchedGame = GameMatcher.game(for: program, channel: channel, in: poller.boards)
            LiveScoresPaneView.noteWatched(matchedGame?.game.id)
        } else {
            matchedGame = nil
        }
        railView.setScoresAvailable(matchedGame != nil)
    }

    private func showRail() {
        guard !railVisible else { return }
        railVisible = true
        updateScrubberFocus()
        timelineHideTimer?.invalidate()
        timelineHideTimer = nil
        updateRailContent()
        setTimelineElementsVisible(true)
        UIView.animate(withDuration: 0.25) {
            self.railView.alpha = 1
        }
        syncSubtitleOverlay(animated: true)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        restartAutoHide()
    }

    private func hideRail() {
        guard railVisible else { return }
        railVisible = false
        controlsFocusMode = false
        updateScrubberFocus()
        autoHideTimer?.invalidate()
        autoHideTimer = nil
        railView.resetFocusMemory()
        UIView.animate(withDuration: 0.2) {
            self.railView.alpha = 0
        }
        // A paused picture keeps its timeline: it is the only sign the stream
        // is paused rather than frozen.
        if isUserPaused {
            timelineVisible = true
            UIView.animate(withDuration: 0.2) { self.timeshiftBadge.alpha = 1 }
        } else {
            setTimelineElementsVisible(false)
        }
        syncSubtitleOverlay(animated: true)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// The bar takes focus only while the rail is up with nothing over it; the content
    /// anchor holds it whenever no control and no overlay does.
    private func updateScrubberFocus() {
        scrubberProxy.isFocusEnabled = railVisible && activePanel == nil
            && descriptionOverlay == nil && !progressBar.isHidden
        remoteInput.contentAnchor.isFocusEnabled = !controlsFocusMode && activePanel == nil
            && descriptionOverlay == nil && channelSidebar == nil
    }

    /// Chrome auto-hides after a few idle seconds, same spirit as the VOD
    /// container. Any focus movement inside the rail restarts the clock; an
    /// open menu suspends it. An untouched info pane closes from the pills (#411).
    private func restartAutoHide() {
        autoHideTimer?.invalidate()
        autoHideTimer = nil
        // No timer while focus is inside a pane's content; the pills close it after 8s.
        let focused = UIFocusSystem.focusSystem(for: view)?.focusedItem as? UIView
        let inPane = activePanel.map { $0.isPane && focused?.isDescendant(of: $0) == true } ?? false
        if inPane { return }
        autoHideTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.descriptionOverlay == nil, !self.scrub.isScrubbing else { return }
                if let pane = self.activePanel, pane.isPane {
                    pane.dismissPanel()
                } else if self.activePanel != nil {
                    return
                }
                guard !self.isUserPaused else { return }
                self.hideRail()
            }
        }
    }

    // MARK: - Timeline (without the rail)

    /// The programme bar, the live badge and the scrim behind them. Shown with
    /// the rail, and on their own for a skip or a pause.
    private func setTimelineElementsVisible(_ visible: Bool) {
        if visible {
            [timelineScrim, timeshiftBadge].forEach { $0.isHidden = false }
            startTimelineTicker()
        } else {
            stopTimelineTicker()
        }
        UIView.animate(withDuration: visible ? 0.25 : 0.2, animations: {
            self.progressBar.alpha = visible ? 1 : 0
            self.timeshiftBadge.alpha = visible ? 1 : 0
            self.timelineScrim.alpha = visible ? 1 : 0
        }, completion: { _ in
            // Hidden, not just transparent: nothing may sit over a focus
            // target at alpha 0 and still count in the occlusion test.
            guard !visible, !self.timelineVisible, !self.railVisible else { return }
            self.timelineScrim.isHidden = true
            self.timeshiftBadge.isHidden = true
        })
        if !visible { timelineVisible = false }
    }

    /// Bring the timeline up without the rail and without moving focus, then
    /// let it go again after a few seconds unless the stream is paused. With
    /// the rail already up this only refreshes it.
    private func flashTimeline() {
        updateRailContent()
        // The chrome comes up whole, as VOD's does, never the bar alone.
        if descriptionOverlay == nil {
            showRail()
        }
        if railVisible {
            restartAutoHide()
            return
        }
        if !timelineVisible {
            timelineVisible = true
            setTimelineElementsVisible(true)
            syncSubtitleOverlay(animated: true)
        }
        timelineHideTimer?.invalidate()
        timelineHideTimer = nil
        guard !isUserPaused else { return }
        timelineHideTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.hideTimeline() }
        }
    }

    private func hideTimeline() {
        timelineHideTimer?.invalidate()
        timelineHideTimer = nil
        guard timelineVisible, !railVisible else { return }
        setTimelineElementsVisible(false)
        syncSubtitleOverlay(animated: true)
    }

    private func startTimelineTicker() {
        guard timelineTicker == nil else { return }
        timelineTicker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateRailContent() }
        }
    }

    private func stopTimelineTicker() {
        timelineTicker?.invalidate()
        timelineTicker = nil
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let channelSidebar { return [channelSidebar] }
        if let descriptionOverlay { return [descriptionOverlay] }
        // A pane leaves focus on its pill, as AVKit's tabs do.
        if let activePanel { return activePanel.isPane ? [railView] : [activePanel] }
        return controlsFocusMode && railVisible ? [railView] : [remoteInput.contentAnchor]
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if let next = context.nextFocusedView {
            progressBar.setFocusDimmed(next !== scrubberProxy && next.isDescendant(of: railView), coordinator: coordinator)
        }
        if activePanel?.isPane == true {
            restartAutoHide()
        } else if railVisible, activePanel == nil,
           let next = context.nextFocusedView, next.isDescendant(of: railView) {
            restartAutoHide()
        }
    }

    // MARK: - Panels

    private func presentPanel(content: UIView, width: CGFloat) {
        guard activePanel == nil else { return }
        autoHideTimer?.invalidate()
        autoHideTimer = nil
        let panel = PlayerRailPanelView.present(
            content: content,
            width: width,
            in: view,
            aboveRail: railView,
            towards: panelSourceButton()
        )
        panel.onDismiss = { [weak self] in
            guard let self else { return }
            self.activePanel = nil
            self.updateScrubberFocus()
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            self.restartAutoHide()
        }
        // Focus inside the panel: it owns Menu itself, so block the system's echo dismiss.
        panel.onMenuHandled = { [weak self] in self?.remoteInput.blockDismissTemporarily() }
        activePanel = panel
        updateScrubberFocus()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// Opens AVKit's info pane from a pill below the bar, or switches an open
    /// one to it. The programme bar gives way while it is up.
    private func presentPane(content: UIView, pill: PlayerInfoPillButton) {
        let openPane = activePanel?.isPane == true ? activePanel : nil
        guard openPane != nil || activePanel == nil else { return }
        restartAutoHide()
        let panel = PlayerRailPanelView.presentPane(
            content: content, cardWidth: nil, in: view, rail: railView, pill: pill,
            riders: [progressBar, timeshiftBadge], replacing: openPane)
        railView.setSelectedPill(pill)
        openPanePill = pill
        panel.onDismiss = { [weak self, weak panel] in
            guard let self, self.activePanel === panel else { return }
            self.activePanel = nil
            self.openPanePill = nil
            self.railView.setSelectedPill(nil)
            // AVKit returns focus to the bar when a pane closes.
            self.railView.resetFocusMemory()
            self.updateScrubberFocus()
            let barVisible = self.railVisible || self.timelineVisible
            UIView.animate(withDuration: 0.25) {
                self.progressBar.alpha = barVisible ? 1 : 0
                self.timeshiftBadge.alpha = barVisible ? 1 : 0
            }
            self.syncSubtitleOverlay(animated: true)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            self.restartAutoHide()
        }
        panel.onMenuHandled = { [weak self] in self?.remoteInput.blockDismissTemporarily() }
        activePanel = panel
        syncSubtitleOverlay(animated: true)
        updateScrubberFocus()
        UIView.animate(withDuration: 0.167) {
            self.progressBar.alpha = 0
            self.timeshiftBadge.alpha = 0
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// The rail button a popup grows from: the one just pressed, which holds
    /// focus. A follow-up popup (a recording error) reuses the last one.
    private func panelSourceButton() -> UIView {
        if let focused = UIFocusSystem.focusSystem(for: view)?.focusedItem as? UIView,
           focused !== railView, focused.isDescendant(of: railView) {
            lastPanelSource = focused
            return focused
        }
        return lastPanelSource ?? railView
    }

    private func presentSubtitlePanel() {
        guard let aether = aetherPlayer else { return }

        // Engine demux path: tracks come from the engine, and so do cues.
        // Never taken on the bypass, where the engine's published tracks are
        // AE#154 mirrors of AVPlayer's legible options and selecting one hands
        // rendering to AVPlayerLayer instead of our overlay.
        if !isPlayingRemoteHLSDirectly, !aether.subtitleTracks.isEmpty {
            var steppers = subtitleAdjustmentSteppers()
            if aether.subtitleTracks.contains(where: { ($0.codec ?? "").lowercased().contains("teletext") }) {
                steppers.append(teletextPageStepper())
            }
            let tracks = aether.subtitleTracks
            let list = CardTrackListView.subtitleMenu(
                tracks: tracks,
                selectedTrackId: aether.currentSubtitleTrackId,
                onTrackId: aether.currentSubtitleTrackId ?? (tracks.first { !$0.isForced } ?? tracks.first)?.id,
                steppers: steppers
            ) { [weak self] trackId in
                guard let self else { return }
                if self.systemCaptionsOnMute.isActive { self.captionsOnMute.userPicked() }
                self.aetherPlayer?.selectSubtitleTrack(id: trackId)
                self.activePanel?.dismissPanel()
            }
            presentPanel(content: list, width: 520)
            return
        }

        // nativeRemoteHLS path: the engine never demuxes, so list the REMOTE
        // playlist's WebVTT renditions out of AVPlayer's legible group.
        guard let item = aether.currentAVPlayer?.currentItem else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  !group.options.isEmpty else { return }
            self.nativeLegibleGroup = group

            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            let selectedIndex = selected.flatMap { group.options.firstIndex(of: $0) }
            let tracks = group.options.enumerated().map { index, option in
                MediaTrack(
                    id: index,
                    name: option.displayName,
                    language: option.locale.map { Locale.current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier },
                    languageCode: option.locale?.identifier,
                    codec: "webvtt"
                )
            }
            let list = CardTrackListView.subtitleMenu(
                tracks: tracks,
                selectedTrackId: selectedIndex,
                onTrackId: selectedIndex ?? tracks.first?.id,
                steppers: self.subtitleAdjustmentSteppers()
            ) { [weak self] trackId in
                self?.selectNativeLegible(trackId)
                self?.activePanel?.dismissPanel()
            }
            self.presentPanel(content: list, width: 520)
        }
    }

    /// Closed Captions + SDH turns captions on once per channel, as AVKit does; turning them off sticks.
    private func applySystemCaptions() {
        guard SystemMediaAccessibility.captionsAlwaysOn, systemCaptionsChannelId != channel.id,
              let aether = aetherPlayer, !isPlayingRemoteHLSDirectly, !aether.subtitleTracks.isEmpty else { return }
        systemCaptionsChannelId = channel.id
        guard aether.currentSubtitleTrackId == nil,
              let track = TrackIntentResolver.resolveSubtitle(intent: TrackIntentStore.effectiveSubtitleIntent,
                                                              in: aether.subtitleTracks) else { return }
        aether.selectSubtitleTrack(id: track.id)
    }

    /// AVKit's hold on Subtitles: off if showing, else the first full track. Engine-demuxed channels only.
    private func toggleSubtitles() {
        guard let aether = aetherPlayer, !aether.subtitleTracks.isEmpty else { return }
        if systemCaptionsOnMute.isActive { captionsOnMute.userPicked() }
        if aether.currentSubtitleTrackId != nil {
            aether.selectSubtitleTrack(id: nil)
            railView.showNote(String(localized: "Subtitles off"))
        } else if let track = aether.subtitleTracks.first(where: { !$0.isForced }) ?? aether.subtitleTracks.first {
            aether.selectSubtitleTrack(id: track.id)
            railView.showNote(String(localized: "Subtitles on"))
        }
    }

    private func presentAudioPanel() {
        guard let aether = aetherPlayer else { return }

        // Engine demux path: tracks come from the engine.
        if !aether.audioTracks.isEmpty {
            let list = CardTrackListView.audioMenu(
                tracks: aether.audioTracks,
                selectedTrackId: aether.currentAudioTrackId,
                syncing: aether
            ) { [weak self] trackId in
                if let trackId { self?.aetherPlayer?.selectAudioTrack(id: trackId) }
                self?.activePanel?.dismissPanel()
                self?.updateRailContent()
            }
            presentPanel(content: list, width: 520)
            return
        }

        // nativeRemoteHLS path: list AVPlayer's audible media selection.
        guard let item = aether.currentAVPlayer?.currentItem else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
                  !group.options.isEmpty else { return }

            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            let selectedIndex = selected.flatMap { group.options.firstIndex(of: $0) }
            let tracks = group.options.enumerated().map { index, option in
                MediaTrack(
                    id: index,
                    name: option.displayName,
                    language: option.locale.map { Locale.current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier },
                    languageCode: option.locale?.identifier
                )
            }
            let list = CardTrackListView.audioMenu(
                tracks: tracks,
                selectedTrackId: selectedIndex
            ) { [weak self] trackId in
                if let trackId, trackId < group.options.count {
                    item.select(group.options[trackId], in: group)
                }
                self?.activePanel?.dismissPanel()
                self?.updateRailContent()
            }
            self.presentPanel(content: list, width: 520)
        }
    }

    // MARK: - Dispatcharr streams (#369)

    /// Shows the stream button when Dispatcharr lists more than one stream for
    /// the channel and the key may switch them (admin only, else 403).
    private func checkStreamChoices() {
        streamChoicesTask?.cancel()
        railView.setQualityAvailable(false)
        guard let target = LiveTVDataStore.shared.dispatcharrChannel(for: channel) else { return }
        streamChoicesTask = Task { @MainActor [weak self] in
            guard let choices = try? await target.service.channelStreams(channelUUID: target.uuid),
                  !Task.isCancelled else { return }
            self?.railView.setQualityAvailable(choices.streams.count > 1)
        }
    }

    /// Lists the channel's streams, fetched fresh so a failover since the join
    /// shows. A switch moves everyone watching this channel on the server.
    private func presentStreamPanel() {
        guard let target = LiveTVDataStore.shared.dispatcharrChannel(for: channel) else { return }
        Task { @MainActor [weak self] in
            guard let choices = try? await target.service.channelStreams(channelUUID: target.uuid),
                  let self, self.activePanel == nil else { return }
            let rows = choices.streams.map { stream in
                CardTrackListView.Row(title: stream.name, subtitle: choices.detail(for: stream),
                                      trackId: stream.id, isSelected: stream.id == choices.currentStreamID)
            }
            let list = CardTrackListView(header: String(localized: "Stream"), rows: rows) { [weak self] streamID in
                self?.activePanel?.dismissPanel()
                guard let streamID, streamID != choices.currentStreamID,
                      let stream = choices.streams.first(where: { $0.id == streamID }) else { return }
                // Dispatcharr swaps the source under the open connection: no reload
                // shows it, and the new picture arrives after a few seconds.
                let label = choices.detail(for: stream) ?? stream.name
                self?.noticeView.show(String(localized: "Switching to \(label)…"), for: 30)
                Task { @MainActor [weak self] in
                    do {
                        try await target.service.switchStream(channelUUID: target.uuid, to: streamID)
                        self?.noticeView.show(String(localized: "Switched to \(label)."))
                    } catch {
                        self?.noticeView.show(String(localized: "Couldn't switch streams."))
                    }
                }
            }
            self.presentPanel(content: list, width: 520)
        }
    }

    // MARK: - Native legible (remote WebVTT) rendering

    /// Select (or clear, with nil) a remote WebVTT rendition and attach the
    /// legible output that feeds its cues to our overlay — an AVPlayerLayer
    /// does not paint legible content on its own.
    private func selectNativeLegible(_ index: Int?) {
        guard let aether = aetherPlayer,
              let item = aether.currentAVPlayer?.currentItem,
              let group = nativeLegibleGroup else { return }

        if let index, index < group.options.count {
            ensureNativeLegibleOutput(on: item)
            nativeLegibleActive = true
            item.select(group.options[index], in: group)
        } else {
            nativeLegibleActive = false
            item.select(nil, in: group)
            resetNativeLegibleState()
            subtitleModel.update(cues: [])
        }
    }

    /// Attach the legible output to every native item as soon as it exists.
    /// Do not attach once after `loadLive` or wait for a selection: the item is
    /// ready several seconds after `load` returns (device: t+4.5s), and a late
    /// attach loses to AVFoundation's automatic selection, which stays on so the
    /// system caption preference and `loadLive`'s languages apply.
    private func bindNativeLegibleAttachment(_ aether: AetherPlayer) {
        aether.$currentAVPlayer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] player in
                guard let self, let player else { return }
                // Aether swaps the item under us (retune, #93 item-death
                // revive), and each new item needs its own output.
                self.nativeItemObservation = player.publisher(for: \.currentItem)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] item in
                        guard let self, let item else { return }
                        self.attachNativeLegible(to: item)
                    }
            }
            .store(in: &cancellables)
    }

    private func attachNativeLegible(to item: AVPlayerItem) {
        guard isNativeHLSRoute, Self.isRemoteItem(item), nativeLegibleItem !== item else { return }

        // Attach before readiness: AVFoundation selects around `readyToPlay` and
        // renders natively from the first cue, and `suppressesPlayerRendering`
        // covers options selected later, so attaching early is free.
        ensureNativeLegibleOutput(on: item)
        nativeLegibleActive = true

        Task { @MainActor [weak self] in
            // The group, which needs a loaded asset, only feeds the subtitle
            // panel's list. Cue delivery does not wait for it.
            guard await Self.itemBecameReady(item) else { return }
            guard let self,
                  self.isNativeHLSRoute,
                  self.nativeLegibleItem === item,
                  item === self.aetherPlayer?.currentAVPlayer?.currentItem else { return }

            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  !group.options.isEmpty, self.nativeLegibleItem === item else { return }
            self.nativeLegibleGroup = group
        }
    }

    /// Resolves true once `item` is playable, false if it fails first.
    private static func itemBecameReady(_ item: AVPlayerItem) async -> Bool {
        if item.status != .unknown { return item.status == .readyToPlay }
        for await status in item.publisher(for: \.status).values where status != .unknown {
            return status == .readyToPlay
        }
        return false
    }

    private func resetNativeLegibleState() {
        nativeLegibleClearWorkItem?.cancel()
        nativeLegibleClearWorkItem = nil
        lastNativeLegibleLines = []
    }

    private func ensureNativeLegibleOutput(on item: AVPlayerItem) {
        // Re-attach when the item changed under us (failure-ladder retune).
        guard nativeLegibleOutput == nil || nativeLegibleItem !== item else { return }
        if let existing = nativeLegibleOutput, let oldItem = nativeLegibleItem {
            oldItem.remove(existing)
        }
        resetNativeLegibleState()

        let bridge = LegibleOutputBridge { [weak self] strings, itemTime in
            self?.handleNativeLegible(strings: strings, at: itemTime)
        }
        let output = AVPlayerItemLegibleOutput()
        // The engine surface hosts a real AVPlayerLayer here, which paints
        // selected legible content itself: without this, double captions.
        output.suppressesPlayerRendering = true
        // `.default` bakes the user's caption style into every run and defeats
        // the Video Override gate; this way a colour is present only if the
        // WebVTT set one.
        output.textStylingResolution = .sourceAndRulesOnly
        output.setDelegate(bridge, queue: .main)
        item.add(output)
        nativeLegibleBridge = bridge
        nativeLegibleOutput = output
        nativeLegibleItem = item
    }

    /// Each event replaces the on-screen text until the next one. Empty events
    /// fire at every cue boundary, so the clear waits ~0.5s; identical
    /// re-emissions are ignored. Cues are timeless because itemTime is on the
    /// item's axis and SubtitleModel runs on the engine's sourceTime.
    private func handleNativeLegible(strings: [NSAttributedString], at itemTime: CMTime) {
        let lines = strings.compactMap(Self.styledLine(from:))

        if lines.isEmpty {
            guard nativeLegibleClearWorkItem == nil, !lastNativeLegibleLines.isEmpty else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.nativeLegibleClearWorkItem = nil
                self.lastNativeLegibleLines = []
                self.applyNativeLegible(cues: [])
            }
            nativeLegibleClearWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
            return
        }

        // Real text cancels any pending boundary clear.
        nativeLegibleClearWorkItem?.cancel()
        nativeLegibleClearWorkItem = nil

        guard lines != lastNativeLegibleLines else { return }
        lastNativeLegibleLines = lines

        let cues = lines.enumerated().map { index, line -> AetherSubtitleCue in
            AetherSubtitleCue(
                id: index,
                startTime: 0,
                endTime: .greatestFiniteMagnitude,
                body: .styledText(line.runs),
                placement: line.placement
            )
        }
        applyNativeLegible(cues: cues)
    }

    /// Pushes a native-legible model update, honouring a POSITIVE per-channel
    /// delay by deferring it. These cues are timeless, so the model's clock
    /// can't shift them — a constant deadline preserves event order, and a
    /// negative delay is treated as 0 (can't pre-show cues not yet delivered).
    private func applyNativeLegible(cues: [AetherSubtitleCue]) {
        let delay = max(0, subtitleDelaySeconds)
        if delay == 0 {
            subtitleModel.update(cues: cues)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.nativeLegibleActive else { return }
                self.subtitleModel.update(cues: cues)
            }
        }
    }

    // MARK: - Subtitle adjustment steppers

    /// The Delay + Height steppers shared by both subtitle-panel branches
    /// (engine tracks and native legible renditions).
    private func subtitleAdjustmentSteppers() -> [CardStepperConfig] {
        [
            CardStepperConfig(
                title: "Delay",
                value: { [weak self] in SubtitleAdjustments.formattedDelay(self?.subtitleDelaySeconds ?? 0) },
                onStep: { [weak self] step in self?.adjustSubtitleDelay(bySteps: step) }),
            CardStepperConfig(
                title: "Height",
                value: { [weak self] in
                    SubtitleAdjustments.formattedHeight(self?.subtitleHeightUnits ?? 0)
                },
                onStep: { [weak self] step in self?.adjustSubtitleHeight(bySteps: step) }),
        ]
    }

    /// Teletext captions live on a page, and not every broadcaster flags
    /// theirs, so auto-detect can come up empty. Steps through the pages
    /// captions are commonly carried on; the engine re-decodes immediately.
    private static let teletextPages: [Int?] = [nil, 801, 888, 777, 150, 199]

    private func teletextPageStepper() -> CardStepperConfig {
        CardStepperConfig(
            title: "Teletext Page",
            value: { [weak self] in
                guard let page = self?.aetherPlayer?.teletextPage else { return String(localized: "Auto") }
                return String(page)
            },
            onStep: { [weak self] step in
                guard let aether = self?.aetherPlayer else { return }
                let pages = Self.teletextPages
                let index = pages.firstIndex(of: aether.teletextPage) ?? 0
                let next = (index + step % pages.count + pages.count) % pages.count
                aether.setTeletextPage(pages[next])
            })
    }

    /// Steps the global subtitle height, applies it live, and persists it.
    private func adjustSubtitleHeight(bySteps steps: Int) {
        SubtitleAdjustments.heightUnits = subtitleHeightUnits + steps
        subtitleHeightUnits = SubtitleAdjustments.heightUnits
        syncSubtitleOverlay()
    }

    /// Steps this channel's subtitle delay, applies it live, and persists it.
    private func adjustSubtitleDelay(bySteps steps: Int) {
        let raw = subtitleDelaySeconds + Double(steps) * SubtitleAdjustments.delayStep
        subtitleDelaySeconds = SubtitleAdjustments.roundedDelay(raw)
        subtitleModel.delaySeconds = subtitleDelaySeconds
        SubtitleAdjustments.setDelay(subtitleDelaySeconds, forKey: subtitleMediaKey)
    }

    /// One legible-output attributed string: its styled runs plus the
    /// placement the cue asked for.
    struct StyledLine: Equatable {
        let runs: [AetherSubtitleCue.StyledRun]
        var placement: AetherSubtitleCue.TextPlacement?
    }

    /// Converts a legible-output attributed string into styled runs, the only
    /// source of styling on the remote-HLS path since the engine never sees the
    /// rendition. Whitespace-only strings return nil; edges are trimmed.
    static func styledLine(from attr: NSAttributedString) -> StyledLine? {
        guard !attr.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let colorKey = NSAttributedString.Key(kCMTextMarkupAttribute_ForegroundColorARGB as String)
        let backgroundKey = NSAttributedString.Key(kCMTextMarkupAttribute_CharacterBackgroundColorARGB as String)
        let boldKey = NSAttributedString.Key(kCMTextMarkupAttribute_BoldStyle as String)
        let italicKey = NSAttributedString.Key(kCMTextMarkupAttribute_ItalicStyle as String)
        let underlineKey = NSAttributedString.Key(kCMTextMarkupAttribute_UnderlineStyle as String)
        let faceKey = NSAttributedString.Key(kCMTextMarkupAttribute_FontFamilyName as String)
        let sizeKey = NSAttributedString.Key(kCMTextMarkupAttribute_RelativeFontSize as String)

        let ns = attr.string as NSString
        var runs: [AetherSubtitleCue.StyledRun] = []
        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length)) { attrs, range, _ in
            let text = ns.substring(with: range)
            var color: UIColor?
            if let argb = attrs[colorKey] as? [NSNumber], argb.count == 4 {
                color = UIColor(red: CGFloat(argb[1].doubleValue),
                                green: CGFloat(argb[2].doubleValue),
                                blue: CGFloat(argb[3].doubleValue),
                                alpha: CGFloat(argb[0].doubleValue))
            }
            var backgroundColor: UIColor?
            if let argb = attrs[backgroundKey] as? [NSNumber], argb.count == 4 {
                backgroundColor = UIColor(red: CGFloat(argb[1].doubleValue),
                                          green: CGFloat(argb[2].doubleValue),
                                          blue: CGFloat(argb[3].doubleValue),
                                          alpha: CGFloat(argb[0].doubleValue))
            }
            // Relative size is a PERCENTAGE of the default cue size; the
            // renderer wants ASS play-resolution points, so convert through
            // the same nominal 16pt the engine's synthesised lines use.
            var fontSize: Int?
            if let percent = (attrs[sizeKey] as? NSNumber)?.doubleValue,
               percent > 0, abs(percent - 100) > 0.5 {
                fontSize = Int((percent / 100 * 16).rounded())
            }
            runs.append(AetherSubtitleCue.StyledRun(
                text: text,
                color: color,
                backgroundColor: backgroundColor,
                isBold: (attrs[boldKey] as? NSNumber)?.boolValue ?? false,
                isItalic: (attrs[italicKey] as? NSNumber)?.boolValue ?? false,
                isUnderlined: (attrs[underlineKey] as? NSNumber)?.boolValue ?? false,
                fontName: attrs[faceKey] as? String,
                fontSize: fontSize
            ))
        }

        if var first = runs.first {
            first.text = String(first.text.drop(while: \.isWhitespace))
            runs[0] = first
        }
        if var last = runs.last {
            while let c = last.text.last, c.isWhitespace { last.text.removeLast() }
            runs[runs.count - 1] = last
        }
        runs.removeAll { $0.text.isEmpty }
        guard !runs.isEmpty else { return nil }

        return StyledLine(runs: runs, placement: cuePlacement(from: attr))
    }

    /// Maps WebVTT `line`/`position`/`align` (read at index 0) onto the engine's
    /// ASS numpad model, anchored to the nearer frame edge as the engine does.
    /// The spec's top anchor would hang a two-line cue off the bottom at 90%.
    /// nil when the cue asked for nothing.
    private static func cuePlacement(from attr: NSAttributedString) -> AetherSubtitleCue.TextPlacement? {
        guard attr.length > 0 else { return nil }
        let attrs = attr.attributes(at: 0, effectiveRange: nil)
        let lineKey = NSAttributedString.Key(
            kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection as String)
        let posKey = NSAttributedString.Key(
            kCMTextMarkupAttribute_TextPositionPercentageRelativeToWritingDirection as String)
        let alignKey = NSAttributedString.Key(kCMTextMarkupAttribute_Alignment as String)

        let linePercent = (attrs[lineKey] as? NSNumber)?.doubleValue
        let posPercent = (attrs[posKey] as? NSNumber)?.doubleValue
        let alignment = attrs[alignKey] as? String
        guard linePercent != nil || posPercent != nil || alignment != nil else { return nil }

        // Column: 0 left, 1 centre, 2 right.
        var col = 1
        if let alignment {
            if alignment == (kCMTextMarkupAlignmentType_Start as String)
                || alignment == (kCMTextMarkupAlignmentType_Left as String) {
                col = 0
            } else if alignment == (kCMTextMarkupAlignmentType_End as String)
                || alignment == (kCMTextMarkupAlignmentType_Right as String) {
                col = 2
            }
        }

        // Row: numpad 0 bottom, 1 middle, 2 top. Without a line the cue keeps
        // only its column, so it stays in the default band horizontally
        // placed — an anchor point needs both axes to mean anything.
        guard let linePercent else {
            return AetherSubtitleCue.TextPlacement(alignment: col + 1, position: nil)
        }
        let y = min(max(linePercent / 100, 0), 1)
        let row = y < 0.34 ? 2 : (y < 0.67 ? 1 : 0)

        let x = posPercent.map { min(max($0 / 100, 0), 1) } ?? 0.5
        return AetherSubtitleCue.TextPlacement(
            alignment: row * 3 + col + 1,
            position: CGPoint(x: x, y: y)
        )
    }

    /// Switches channels in place; the VC, chrome and render surface survive.
    /// Do not dismiss and re-present: the presenting SwiftUI host is out of the
    /// window while the player covers it, so a new player never appears.
    private func switchChannel(to newChannel: UnifiedChannel) {
        closeChannelSidebar()
        guard newChannel.id != channel.id else { return }
        cancelRetune()
        retuneBudget = LiveRetuneBudget()
        teardownPlaybackSession(keepingPlayer: true)
        channel = newChannel
        // Rail must not keep showing the old channel's programme while the
        // new one resolves.
        updateRailContent()
        startPlayback()
    }

    // MARK: - Channel list (right swipe)

    /// The Channels pill: clears the controls, then opens the list over the bare
    /// picture. The way in for remotes with no touch surface.
    private func openChannelsFromRail() {
        guard channelSidebar == nil else { return }
        activePanel?.dismissPanel()
        hideRail()
        openChannelSidebar()
    }

    /// Brings the channel list in from the left, over the picture, with focus
    /// on the playing channel. The callers see to the controls being down.
    private func openChannelSidebar() {
        guard channelSidebar == nil else { return }
        let store = LiveTVDataStore.shared
        let sections = LiveChannelSections.sections(
            of: store.channels, favorites: store.favorites(in: store.channels),
            sourceOrder: store.sources.map(\.id))
        guard !sections.isEmpty else { return }

        let sidebar = LiveChannelSidebarView(sections: sections, currentChannelId: channel.id,
                                             programProvider: { store.getCurrentProgram(for: $0) },
                                             guideProvider: { store.epg[$0.id] ?? [] })
        sidebar.onSelect = { [weak self] selected in self?.switchChannel(to: selected) }
        sidebar.onClose = { [weak self] in self?.closeChannelSidebar() }
        // A programme in the schedule opens the guide's own programme menu.
        sidebar.onProgramSelected = { [weak self] program, programChannel, frame in
            guard let self else { return }
            LiveProgramMenu.present(program: program, channel: programChannel, from: self, sourceFrame: frame,
                                    onWatch: { [weak self] in self?.switchChannel(to: $0) })
        }
        // Topmost, so the full-screen content anchor never sits over its rows.
        view.addSubview(sidebar)
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        let inset = LiveChannelSidebarView.Metrics.inset
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            sidebar.topAnchor.constraint(equalTo: view.topAnchor, constant: inset),
            // No width: the list sets its own, wider while its groups are up.
            sidebar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -inset),
        ])
        view.layoutIfNeeded()
        sidebar.alpha = 0
        sidebar.transform = CGAffineTransform(translationX: -60, y: 0)

        channelSidebar = sidebar
        updateScrubberFocus()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseOut) {
            sidebar.alpha = 1
            sidebar.transform = .identity
        }
    }

    private func closeChannelSidebar() {
        guard let sidebar = channelSidebar else { return }
        channelSidebar = nil
        // Unfocusable at once, so focus returns to the picture while it fades.
        sidebar.isUserInteractionEnabled = false
        updateScrubberFocus()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseIn, animations: {
            sidebar.alpha = 0
            sidebar.transform = CGAffineTransform(translationX: -60, y: 0)
        }, completion: { _ in sidebar.removeFromSuperview() })
    }

    // MARK: - Recording

    /// Start from Beginning or Watch Live, for a recording in progress (#444).
    /// Menu answers Watch Live.
    private func askStartsFromBeginning(_ recording: LiveTVScheduledRecording) async -> Bool {
        let question = LiveStartQuestion(recording: recording)
        let alert = UIAlertController(title: String(localized: "Recording in Progress"),
                                      message: recording.title, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Start from Beginning"), style: .default) { _ in
            question.answer(startsFromBeginning: true)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Watch Live"), style: .cancel) { _ in
            question.answer(startsFromBeginning: false)
        })
        let startsFromBeginning = await question.ask { present(alert, animated: true) }
        // Cancelled while asking (Back, background): the alert is still up.
        if alert.presentingViewController != nil, !alert.isBeingDismissed { alert.dismiss(animated: false) }
        return startsFromBeginning
    }

    /// The programme on screen right now (behind live, that is an earlier one).
    private func programOnScreen() -> UnifiedProgram? {
        let store = LiveTVDataStore.shared
        let shift = aetherPlayer?.liveTimeshift ?? AetherPlayer.LiveTimeshift.idle
        let behind = shift.seekableRange == nil ? 0 : max(0, shift.behindLiveSeconds)
        return store.program(for: channel, at: Date().addingTimeInterval(-behind - liveLag))
            ?? store.getCurrentProgram(for: channel)
    }

    /// Record the programme on screen, or cancel its recording, in the rail's
    /// own panel rather than a modal over the player.
    private func presentRecordPanel() {
        let store = LiveTVDataStore.shared
        guard let program = programOnScreen(), store.canRecord(channel) else { return }
        let channel = self.channel

        if let recording = store.activeRecording(for: program) {
            var rows = [CardTrackListView.Row(title: String(localized: "Cancel Recording"), subtitle: program.title,
                                              trackId: 0, isSelected: false)]
            if recording.ruleIsSeries {
                rows.append(CardTrackListView.Row(title: String(localized: "Cancel Series"), subtitle: String(localized: "Stop recording \(recording.title)"),
                                                  trackId: 1, isSelected: false))
            }
            let list = CardTrackListView(header: String(localized: "Recording"), rows: rows) { [weak self] choice in
                self?.activePanel?.dismissPanel()
                Task { @MainActor [weak self] in
                    do {
                        if choice == 1 {
                            try await store.cancelSeries(of: recording)
                        } else {
                            try await store.cancel(recording)
                        }
                    } catch {
                        self?.presentMessagePanel(title: "Couldn't Cancel", message: error.localizedDescription)
                    }
                    self?.updateRailContent()
                }
            }
            presentPanel(content: list, width: 520)
            return
        }

        Task { @MainActor [weak self] in
            let options: [LiveTVRecordOption]
            do {
                options = try await store.recordOptions(for: program, on: channel)
            } catch {
                self?.presentMessagePanel(title: "Can't Record", message: error.localizedDescription)
                return
            }
            guard let self, self.channel.id == channel.id else { return }
            guard !options.isEmpty else {
                self.presentMessagePanel(title: "Can't Record",
                                         message: String(localized: "The server offered no way to record this programme."))
                return
            }
            let rows = options.enumerated().map { index, option in
                CardTrackListView.Row(title: option.title, subtitle: nil, trackId: index, isSelected: false)
            }
            let list = CardTrackListView(header: program.title, rows: rows) { [weak self] choice in
                self?.activePanel?.dismissPanel()
                guard let choice, choice < options.count else { return }
                Task { @MainActor [weak self] in
                    do {
                        try await store.record(options[choice], program: program, on: channel)
                    } catch {
                        self?.presentMessagePanel(title: "Couldn't Record", message: error.localizedDescription)
                    }
                    self?.updateRailContent()
                }
            }
            self.presentPanel(content: list, width: 560)
        }
    }

    /// A one-row panel that says what went wrong; selecting it closes it.
    private func presentMessagePanel(title: String.LocalizationValue, message: String) {
        guard activePanel == nil else { return }
        let list = CardTrackListView(
            header: String(localized: title),
            rows: [CardTrackListView.Row(title: String(localized: "OK"), subtitle: message, trackId: 0, isSelected: false)]
        ) { [weak self] _ in
            self?.activePanel?.dismissPanel()
        }
        presentPanel(content: list, width: 560)
    }

    /// VOD's Info card, fed from the guide: the programme on now, its
    /// summary, the channel and air time, and what's on next.
    private func presentInfoPanel() {
        let store = LiveTVDataStore.shared
        let current = store.getCurrentProgram(for: channel)
        let next = store.getNextProgram(for: channel)
        let channelLine = [channel.channelNumber.map(String.init), channel.name]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        var meta = [channelLine]
        if let current {
            meta.append(Self.airTime(current.startTime, current.endTime))
            if let year = current.year { meta.append(String(year)) }
        }
        if let next {
            meta.append(String(localized: "Next: \(next.title) at \(Self.timeFormatter.string(from: next.startTime))"))
        }
        let card = PlayerInfoCardView(content: .init(
            posterURL: current?.posterURL ?? channel.logoURL,
            title: current?.title ?? channel.name,
            summary: current?.description,
            badges: [current?.contentRating].compactMap { $0 },
            metaLine: meta.filter { !$0.isEmpty },
            posterFits: current?.posterURL == nil,
            showsFromBeginning: false))
        card.onExpandSummary = { [weak self] _ in
            self?.presentDescription(current?.description ?? "")
        }
        presentPane(content: card, pill: railView.infoButton)
    }

    /// Today's scores, opened on the league of the game on screen.
    private func presentScoresPanel() {
        guard let matchedGame else { return }
        if let pane = scoresPane {
            if pane.currentGameID != matchedGame.game.id {
                pane.setCurrentGame(matchedGame.game.id, league: matchedGame.league)
            }
            presentPane(content: pane, pill: railView.scoresButton)
            return
        }
        let store = LiveTVDataStore.shared
        let watchWithScores = onWatchWithScores.map { action in
            { [weak self] in
                self?.activePanel?.dismissPanel()
                action()
            }
        }
        let pane = LiveScoresPaneView(
            league: matchedGame.league,
            currentGameID: matchedGame.game.id,
            channelsAiring: { games in
                GameMatcher.channels(airing: games, channels: store.channels,
                                     current: { store.getCurrentProgram(for: $0) })
            },
            onSelect: { [weak self] selected in
                self?.activePanel?.dismissPanel()
                self?.switchChannel(to: selected)
            },
            onWatchWithScores: watchWithScores)
        scoresPane = pane
        presentPane(content: pane, pill: railView.scoresButton)
    }

    /// Source facts plus the engine's live stats. No stream URL: IPTV ones embed credentials.
    private func presentDetailsPanel() {
        var source = [PlayerDetailsPaneView.Row(label: String(localized: "Channel"), value: [channel.channelNumber.map { "\($0)" }, channel.name].compactMap { $0 }.joined(separator: " "))]
        source.append(.init(label: String(localized: "Provider"), value: channel.sourceType.displayName))
        let route = lastResortPlayer != nil ? "AVPlayer" : isNativeHLSRoute ? "HLS" : "AetherEngine"
        source.append(.init(label: String(localized: "Route"), value: route))
        let stats: (() -> AetherAdvancedStats?)? = aetherPlayer.map { player in { player.advancedStats() } }
        let pane = PlayerDetailsPaneView(
            media: [.init(title: String(localized: "SOURCE"), rows: source)], statsProvider: stats)
        presentPane(content: pane, pill: railView.detailsButton)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    private static func airTime(_ start: Date, _ end: Date) -> String {
        "\(timeFormatter.string(from: start)) – \(timeFormatter.string(from: end))"
    }

    // MARK: - Full description

    /// AVKit puts the controls away and shows the whole summary over a dim.
    private func presentDescription(_ text: String) {
        guard descriptionOverlay == nil else { return }
        activePanel?.dismissPanel()
        hideRail()
        let overlay = PlayerDescriptionOverlayView(text: text)
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlay)
        descriptionOverlay = overlay
        updateScrubberFocus()
        overlay.fadeIn()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func dismissDescription() {
        guard let overlay = descriptionOverlay else { return }
        descriptionOverlay = nil
        overlay.fadeOut { [weak self] in
            overlay.removeFromSuperview()
            self?.updateScrubberFocus()
            self?.setNeedsFocusUpdate()
            self?.updateFocusIfNeeded()
        }
    }

    // MARK: - Remote handling
    // Every press goes to `PlayerRemoteInput`, the same reading VOD uses. Live keeps its
    // channel keys and its own layers (the host hooks below).

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presentedViewController == nil else { super.pressesBegan(presses, with: event); return }
        if activePanel?.isPane == true { restartAutoHide() }
        for press in presses {
            // The channel keys some IR and HDMI-CEC remotes carry.
            if press.type == .pageUp { zapChannel(by: 1); return }
            if press.type == .pageDown { zapChannel(by: -1); return }
        }
        if remoteInput.pressesBegan(presses) { return }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // A key taken at began must not reach the system as a second one in its ended phase.
        guard presentedViewController == nil else { super.pressesEnded(presses, with: event); return }
        for press in presses where press.type == .pageUp || press.type == .pageDown { return }
        if remoteInput.pressesEnded(presses) { return }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if remoteInput.pressesCancelled(presses) { return }
        super.pressesCancelled(presses, with: event)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if remoteInput.pressesChanged(presses) { return }
        super.pressesChanged(presses, with: event)
    }

    /// tvOS also runs a Menu press on a presented modal through a system gesture that calls
    /// `dismiss(animated:)` here. The press has already peeled a layer, so that echo is
    /// swallowed; a dismiss with no press behind it peels one layer or leaves.
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        // Something presented over the player (an alert) dismissing itself routes here too.
        if presentedViewController != nil {
            super.dismiss(animated: flag, completion: completion)
            return
        }
        if remoteInput.consumesDismissEcho() || remoteInput.peelForSystemDismiss() {
            completion?()
            return
        }
        leavePlayer(animated: flag, completion: completion)
    }

    /// Leaving: hand the channel to the host's corner player when it keeps
    /// one (issue #318), so it goes on playing with its audio. When the guide
    /// gave us an `entryZoomRect`, the exit is the entry's opposite: the
    /// player collapses back into the embedded preview box first, so the
    /// picture lands exactly where the box is when the engine re-binds.
    private func leavePlayer(animated: Bool = true, completion: (() -> Void)? = nil) {
        guard !isLeavingPlayer else { completion?(); return }
        isLeavingPlayer = true
        if let rect = entryZoomRect {
            UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseIn, animations: {
                self.view.transform = Self.zoomTransform(for: self.view, into: rect)
            }, completion: { [weak self] _ in
                // Stay collapsed while dismissing: resetting the transform to
                // identity first snaps the player full screen for a frame
                // before the dismissal lands — that flash is the exit's
                // flicker. The collapsed state is already exactly where the
                // embedded box is, so dismiss from here directly.
                self?.leavePlayerNow(animated: false, completion: completion)
            })
            return
        }
        leavePlayerNow(animated: animated, completion: completion)
    }

    private func leavePlayerNow(animated: Bool = true, completion: (() -> Void)? = nil) {
        if let onMinimize, let session = detachSession() {
            onMinimize(session)
        }
        if let host = overlayHost {
            removeOverlay(from: host, completion: completion)
            return
        }
        super.dismiss(animated: animated, completion: completion)
    }

    // MARK: - Transport

    private func pausePlayback() {
        guard !isUserPaused else { return }
        endScrub()
        windowSeeker.cancelPending()
        isUserPaused = true
        if let lastResortPlayer {
            lastResortPlayer.pause()
        } else {
            aetherPlayer?.pause()
        }
        // The timeline stays up for as long as the stream is paused.
        autoHideTimer?.invalidate()
        autoHideTimer = nil
        flashTimeline()
    }

    /// The engine defers the live resume clamp to the host (#926), so only a
    /// resume from a real pause runs it; a tune's first play() moves nothing.
    private func resumePlayback() {
        guard isUserPaused else { return }
        isUserPaused = false
        if let lastResortPlayer {
            lastResortPlayer.play()
        } else {
            // A pause can outlast the rewind window: a position it evicted
            // moves to the oldest retained point, and a live-only source
            // resumes at its edge when far enough behind. Say so, or the move
            // reads as a skip that nobody asked for.
            var skipped = windowSeeker.clampResumeIntoWindow()
            if skipped == 0, let shift = aetherPlayer?.liveTimeshift,
               shift.seekableRange == nil,
               shift.behindLiveSeconds > Self.liveOnlyResumeSnapSeconds {
                skipped = shift.behindLiveSeconds
                Task { @MainActor [weak self] in await self?.seekToLiveEdge() }
            }
            aetherPlayer?.play()
            if skipped >= 1 {
                let minutes = Int((skipped / 60).rounded())
                let seconds = Int(skipped.rounded())
                noticeView.show(minutes >= 1
                    ? String(localized: "Jumped ahead \(minutes) min. The pause ran past what the rewind buffer holds.")
                    : String(localized: "Jumped ahead \(seconds) sec. The pause ran past what the rewind buffer holds."))
            }
        }
        flashTimeline()
    }

    private func togglePlayPause() {
        isUserPaused ? resumePlayback() : pausePlayback()
    }

    /// Skip within the engine's rewind window, clamped to it; forward stops at
    /// live. Shows where that landed either way, so a skip with nothing to skip
    /// into (a source with no window) still answers the press.
    private func skip(by seconds: TimeInterval) {
        if aetherPlayer != nil, lastResortPlayer == nil {
            windowSeeker.step(by: seconds)
        }
        flashTimeline()
    }

    /// Where stacked skips will land, while they settle (nil otherwise).
    private var stagedSkipTarget: Double? {
        if case .position(let target) = windowSeeker.pendingRequest { return target }
        return nil
    }

    /// The bar follows the staged skip at once, with a frame from where it
    /// lands, rather than the playhead still on its way there.
    private func stagedSeekChanged() {
        requestScrubThumbnail()
        updateRailContent()
    }

    /// Where the bar previews, on the session axis: a scrub, or skips still
    /// settling. nil when neither is up.
    private func previewTarget(in shift: AetherPlayer.LiveTimeshift) -> Double? {
        scrub.isScrubbing ? scrub.scrubTime : stagedSkipTarget
    }

    /// A seek on the session axis. The engine fetches a recording's backlog at 1x, so a target
    /// past what it holds (or before where this join began) reloads the recording there.
    private func seekLive(to target: Double) async {
        guard let aether = aetherPlayer else { return }
        let shift = aether.liveTimeshift
        if let start = recordingStart, liveLag > 0, let range = shift.seekableRange,
           let offset = start.rejoinOffset(
               forSessionPosition: target,
               in: LiveSeekableWindow(lowerBound: range.lowerBound, upperBound: shift.edgeTime),
               edgeWall: Date().addingTimeInterval(-liveLag)) {
            await reloadRecording(start.joining(atOffset: offset), on: aether)
            return
        }
        await aether.seekLive(to: target)
    }

    /// Loads the same recorder session from a later (or earlier) offset. The tune and its
    /// keepalive stay, so a skip costs one playlist fetch, not a re-tune.
    private func reloadRecording(_ start: LiveRecordingStart, on aether: AetherPlayer) async {
        recordingStart = start
        liveLag = start.lag(at: Date())
        do {
            try await aether.loadLive(url: start.url, headers: LiveTVClientIdentity.streamHeaders(for: channel),
                                      forceEngineDemux: true, joinsAtRecordingStart: true)
            if !isUserPaused { aether.play() }
        } catch {
            if !isFallbackInFlight { advanceFallback(after: error) }
        }
        updateRailContent()
    }

    /// The controller's far end. Behind a recording's head, live is the recording's head.
    private func seekToLiveEdge() async {
        guard let aether = aetherPlayer else { return }
        if liveLag > 0, let start = recordingStart {
            await reloadAtLive(start, on: aether)
        } else {
            await aether.seekToLiveEdge()
        }
    }

    /// The same recorder session joined at its head, which is live: no re-tune.
    private func reloadAtLive(_ start: LiveRecordingStart, on aether: AetherPlayer) async {
        let head = start.joining(atOffset: Date().timeIntervalSince(start.firstSegmentAired) - LiveRecordingStart.headMargin)
        recordingStart = nil
        liveLag = 0
        windowSeeker.cancelPending()
        do {
            try await aether.loadLive(url: head.url, headers: LiveTVClientIdentity.streamHeaders(for: channel),
                                      forceEngineDemux: true, joinsAtRecordingStart: false)
            if !isUserPaused { aether.play() }
        } catch {
            if !isFallbackInFlight { advanceFallback(after: error) }
        }
        updateRailContent()
    }

    private func goLive() {
        guard let aether = aetherPlayer else { return }
        if liveLag > 0, let start = recordingStart {
            Task { await reloadAtLive(start, on: aether) }
            return
        }
        if liveLag > 0 {
            // A session joined at a recording's start only reaches its own edge; live is a new join.
            joinsLiveWithoutAsking = true
            cancelRetune()
            teardownPlaybackSession(keepingPlayer: true)
            updateRailContent()
            startPlayback()
            return
        }
        endScrub()
        windowSeeker.cancelPending()
        if isUserPaused { resumePlayback() }
        Task { @MainActor [weak self] in
            await aether.seekToLiveEdge()
            self?.updateRailContent()
        }
    }

    // MARK: - Scrub (the shared session over the rewind window)

    /// What a scrub may reach, on the session axis: the engine's window, widened by the
    /// reach a recording joined from its start offers. nil with nothing to scrub (no
    /// rewind window, or the last-resort player).
    private var scrubWindow: ClosedRange<TimeInterval>? {
        guard lastResortPlayer == nil, let shift = aetherPlayer?.liveTimeshift,
              let range = shift.seekableRange else { return nil }
        let reach = recordingStart.map { $0.reach(lag: liveLag) } ?? (0, 0)
        return LiveSeekableWindow(lowerBound: range.lowerBound, upperBound: shift.edgeTime)
            .scrubRange(reach: reach)
    }

    private func bindScrubSession() {
        scrub.range = { [weak self] in self?.scrubWindow ?? 0...0 }
        scrub.position = { [weak self] in self?.aetherPlayer?.liveTimeshift.playhead ?? 0 }
        scrub.holdsWheel = { RemoteInputHandler.isRingJogging }
        scrub.onBegan = { [weak self] in
            self?.autoHideTimer?.invalidate()
            self?.autoHideTimer = nil
        }
        scrub.onScrubTimeChanged = { [weak self] _ in
            self?.requestScrubThumbnail()
            self?.updateRailContent()
        }
        // The wheel indicator and scan glyph follow the session's own state.
        scrubObservation = Publishers.Merge(scrub.$wheelScrubbing.map { _ in }, scrub.$scrubSpeed.map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateRailContent() }
    }

    /// Shuttle one level in a direction; the grammar reaching zero ends the scrub.
    private func shuttleScrub(forward: Bool) {
        guard scrubWindow != nil else { return }
        if !scrub.shuttle(forward: forward) { cancelScrub() }
        keepScrubControlsUp()
    }

    /// A scrub keeps the controls up, without a second bar refresh per sample.
    private func keepScrubControlsUp() {
        if railVisible { restartAutoHide() } else { flashTimeline() }
    }

    /// Select or Play on a scrub: seek to the target through the live seek path, then play.
    private func commitScrub() {
        guard let target = scrub.commitTarget() else { return }
        RemoteInputHandler.active?.reset()
        isUserPaused = false
        windowSeeker.cancelPending()
        flashTimeline()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.seekLive(to: target)
            self.aetherPlayer?.play()
            self.scrub.finish()
            self.requestScrubThumbnail()
            self.updateRailContent()
            if self.railVisible { self.restartAutoHide() }
        }
    }

    /// Fetches the frame for wherever the preview is now. A fetch in flight
    /// runs to completion, and the next one starts from wherever the preview
    /// has moved to by then.
    private func requestScrubThumbnail() {
        guard let shift = aetherPlayer?.liveTimeshift, let target = previewTarget(in: shift) else {
            // The preview is gone: the fetch in flight finishes, unshown.
            thumbnailWanted = nil
            scrubThumbnail = nil
            aetherPlayer?.releaseScrubDecoders()
            return
        }
        thumbnailWanted = target
        guard scrubThumbnailTask == nil, let aether = aetherPlayer else { return }
        scrubThumbnailTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, let target = self.thumbnailWanted {
                self.thumbnailWanted = nil
                let frame = await aether.liveThumbnail(atSessionSeconds: target, maxWidth: 576)
                guard !Task.isCancelled else { return }
                if let frame, self.previewTarget(in: aether.liveTimeshift) != nil {
                    self.scrubThumbnail = UIImage(cgImage: frame)
                    self.updateRailContent()
                }
            }
            self?.scrubThumbnailTask = nil
        }
    }

    private func endScrub() {
        scrub.cancel()
        // Any fetch in flight finishes unshown (see `requestScrubThumbnail`).
        requestScrubThumbnail()
    }

    /// Next or previous channel in guide order, wrapping at the ends.
    private func zapChannel(by offset: Int) {
        let channels = LiveTVDataStore.shared.channels
        guard !channels.isEmpty,
              let index = channels.firstIndex(where: { $0.id == channel.id }) else { return }
        let next = channels[(index + offset % channels.count + channels.count) % channels.count]
        switchChannel(to: next)
        flashTimeline()
    }

    // MARK: - Failure ladder

    /// Move to the next recovery stage. Each stage re-resolves the stream URL
    /// so Plex channels get a FRESH tune/session (a dead session keeps
    /// erroring). Non-Plex URLs re-resolve unchanged.
    /// Terminates the in-flight join measurement and clears it, so no later
    /// state change can reopen or double-report the same join. `LiveJoinTelemetry`
    /// is itself idempotent; clearing the reference here is what keeps a
    /// fallback retry's fresh instance from being confused with this one.
    private func finishJoinTelemetry(_ terminate: (LiveJoinTelemetry) -> Void) {
        guard let telemetry = joinTelemetry else { return }
        joinTelemetry = nil
        terminate(telemetry)
    }

    /// Ends a join that cannot succeed. With a notice, it stays up long enough
    /// to read before the player closes; without one the player closes at once.
    private func endJoin(notice: String?) async {
        guard let notice else { dismissPlayer(); return }
        loadingSpinner.stopAnimating()
        noticeView.show(notice, for: 5)
        try? await Task.sleep(for: .seconds(5))
        if !Task.isCancelled { dismissPlayer() }
    }

    /// Plex answers a tune with no free tuner the same way as other tuner
    /// faults, so busy is the likely reason, not a certain one.
    static func notice(forResolveError error: Error) -> String {
        if error is PlexLiveTuneError { return String(localized: "Couldn't tune this channel. All tuners may be busy.") }
        if let live = error as? LiveTVProviderError, case .tunersBusy = live, let text = live.errorDescription { return text }
        return (error as? TvheadendError)?.errorDescription ?? String(localized: "Couldn't tune this channel.")
    }

    private static let noStreamNotice = String(localized: "This channel has no stream.")
    private static let unplayableNotice = String(localized: "This channel couldn't be played.")

    private static let tunersBusyNotice = String(localized: "All tuners are busy. Stop another stream and try again.")
    private static let sourceLostNotice = String(localized: "Lost this channel's signal.")

    /// A direct source with no free connection refuses in about 3 s, but the
    /// engine retries for about 50 s before it gives up. So a load that has
    /// not opened the source after 4 s asks it once. Gated on the load, not on
    /// first frame: a healthy join is still filling its holdback then, and a
    /// second GET is what some single-connection providers answer by dropping
    /// the first. A free source answers with stream bytes, dropped at once.
    private func startEarlyBusyCheck(for url: URL) {
        busyCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled else { return }
            let headers = LiveTVClientIdentity.streamHeaders(for: self.channel)
            guard await LiveTunerBusy.sourceIsBusy(url, headers: headers), !Task.isCancelled else { return }
            self.streamLoadTask?.cancel()
            self.streamLoadTask = nil
            self.aetherPlayer?.stop()
            self.finishJoinTelemetry { $0.failed(reason: "tuner_busy") }
            await self.endJoin(notice: Self.tunersBusyNotice)
        }
    }

    private func advanceFallback(after failure: Error? = nil) {
        // From here the ladder's own check below owns the busy question.
        busyCheckTask?.cancel()
        fallbackStage += 1
        guard fallbackStage <= 2 else {
            streamLoadTask = Task { @MainActor in await self.endJoin(notice: Self.unplayableNotice) }
            return
        }
        let stage = fallbackStage

        isFallbackInFlight = true
        loadingSpinner.startAnimating()
        streamLoadTask = Task { @MainActor in
            defer { isFallbackInFlight = false }
            let resolved: URL?
            do {
                resolved = try await LiveTVDataStore.shared.resolveStreamURL(for: channel)
            } catch {
                if !Task.isCancelled { await endJoin(notice: Self.notice(forResolveError: error)) }
                return
            }
            if Task.isCancelled {
                if let resolved { PlexLiveTimelineKeepalive.release(resolved, sourceID: channel.sourceId) }
                return
            }
            guard let freshURL = resolved else { await endJoin(notice: Self.noStreamNotice); return }
            // A raw source that never opened may be out of connections. Every
            // rung below would meet the same refusal, so ask once and stop.
            // The engine reports a 503 on a live open as the source never
            // opening; a typed 503 would arrive as rate limiting.
            let kind = (failure as? PlayerError)?.engineKind
            if channel.sourceType != .plex,
               kind == EngineFailureKind.liveSourceUnavailable || kind == EngineFailureKind.sourceRateLimited,
               await LiveTunerBusy.sourceIsBusy(freshURL, headers: LiveTVClientIdentity.streamHeaders(for: channel)) {
                if !Task.isCancelled { await endJoin(notice: Self.tunersBusyNotice) }
                return
            }
            startLiveSessionKeepAlive(for: freshURL)

            if stage == 1 {
                // Retry through the engine demuxer, with Plex dropping to
                // directPlay=0. A playlist goes through HLSLiveIngestReader, which
                // reads a TS stream AVPlayer refused (#770) and opens anything else natively.
                let retryURL = Self.forcingDirectStream(freshURL)
                do {
                    aetherPlayer?.stop()
                    try await aetherPlayer?.loadLive(url: retryURL,
                                                     headers: LiveTVClientIdentity.streamHeaders(for: channel),
                                                     forceEngineDemux: true)
                    if Task.isCancelled { return }
                    aetherPlayer?.play()
                    didStartPlaying()
                } catch {
                    if Task.isCancelled { return }
                    advanceFallback(after: error)
                }
            } else {
                // Last resort: bare AVPlayer on its own layer (engine is done).
                if Task.isCancelled { return }
                aetherPlayer?.stop()
                aetherPlayer?.unbind(view: engineSurfaceView)
                aetherPlayer = nil

                let avPlayer = AVPlayer(url: freshURL)
                let layer = AVPlayerLayer(player: avPlayer)
                layer.frame = view.bounds
                layer.videoGravity = fillsScreen ? .resizeAspectFill : .resizeAspect
                view.layer.insertSublayer(layer, at: 0)
                lastResortPlayer = avPlayer
                lastResortLayer = layer
                avPlayer.play()
                // Nothing else watches this player: a stream it can't open would sit black.
                let deadline = ContinuousClock.now + .seconds(30)
                while avPlayer.currentItem?.status != .readyToPlay, !Task.isCancelled {
                    if avPlayer.currentItem?.status == .failed || ContinuousClock.now >= deadline {
                        await endJoin(notice: Self.unplayableNotice)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                loadingSpinner.stopAnimating()
            }
        }
    }

    /// Rewrite `directPlay=1` → `0` on Plex universal-transcode URLs so the
    /// retry runs as a direct-stream remux. URLs without that query item
    /// (IPTV, HDHomeRun raw TS) pass through untouched.
    private static func forcingDirectStream(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var items = components.queryItems,
              let index = items.firstIndex(where: { $0.name == "directPlay" }) else {
            return url
        }
        items[index] = URLQueryItem(name: "directPlay", value: "0")
        components.queryItems = items
        // Reassigning queryItems decodes the client profile's %2B clause
        // separators back to raw '+', which PMS reads as spaces. Visible in the
        // wild: a retry URL logged with ')+add-' where the first attempt had
        // ')%2Badd-'. See PlexLiveTVChannel.finalizedLiveURL.
        return PlexLiveTVChannel.finalizedLiveURL(components) ?? url
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        lastResortLayer?.frame = view.bounds
        // The entry collapse needs a laid-out view; viewWillAppear can run
        // while the presented view still has zero bounds — then the zoom
        // transform collapses to identity and the entry grow animation is a
        // silent no-op. The first layout pass is the earliest point with real
        // bounds that is still off screen, so apply the collapse here too.
        collapseForEntryZoom()
    }

    // MARK: - Live session keepalive (Plex tuner grabs)

    private func startLiveSessionKeepAlive(for url: URL) {
        liveKeepalive.start(url: url, sourceID: channel.sourceId)
    }

    private func stopLiveSessionKeepAlive() {
        liveKeepalive.stop()
    }

    // MARK: - Subtitle overlay (same overlay as Aether VOD)

    private func mountSubtitleOverlay() {
        // A plain subview: a hosting controller applies the ~60pt title-safe
        // inset, which pushes every caption margin that much too high.
        let overlay = CaptionOverlayView(
            model: subtitleModel,
            style: captionStyle,
            controlsVisible: railVisible,
            // Broadcast is usually 16:9, but a 4:3 or 2.39:1 channel gets its
            // captions on the picture rather than in the pillar/letterbox.
            videoSize: aetherPlayer?.videoSize ?? .zero,
            heightUnits: subtitleHeightUnits
        )
        // Added here, below the chrome — see the call site in viewDidLoad.
        view.addSubview(overlay)
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        subtitleOverlay = overlay
    }

    /// Pushes the controller's current caption inputs into the overlay.
    ///
    /// `animated` is the rail-driven lift ONLY: the captions slide out of the
    /// rail's way on the same 0.25s ease-in-out the rail fades on, so the two
    /// travel together. Content-driven updates (a new video size, a
    /// caption-settings change) stay instant — animating a caption's geometry
    /// because the user changed their font size would be noise.
    private func syncSubtitleOverlay(animated: Bool = false) {
        guard let overlay = subtitleOverlay else { return }
        overlay.style = captionStyle
        // Broadcast is usually 16:9, but a 4:3 or 2.39:1 channel gets its
        // captions on the picture rather than in the pillar/letterbox.
        overlay.videoSize = aetherPlayer?.videoSize ?? .zero
        overlay.fillsScreen = fillsScreen
        overlay.heightUnits = subtitleHeightUnits
        let pane = activePanel?.isPane == true
        if overlay.paneOpen != pane {
            overlay.paneOpen = pane
            if animated { UIView.animate(withDuration: 0.25) { overlay.layoutIfNeeded() } }
        }
        overlay.setControlsVisible(railVisible || timelineVisible, animated: animated)
    }

    /// Shows subtitles while tvOS's Show When Muted applies, then puts the prior
    /// choice back. Engine demux only: bypass captions belong to AVPlayer.
    private func updateCaptionsOnMute() {
        guard let aether = aetherPlayer, !isPlayingRemoteHLSDirectly else { return }
        if systemCaptionsOnMute.isActive {
            let audio = aether.audioTracks.first { $0.id == aether.currentAudioTrackId }
            if let id = captionsOnMute.activate(
                current: aether.subtitleTracks.first { $0.id == aether.currentSubtitleTrackId },
                tracks: aether.subtitleTracks,
                preferredLanguage: CaptionsOnMuteLogic.language(of: TrackIntentStore.subtitleIntent),
                audioLanguage: audio?.languageCode ?? audio?.language
            ) {
                aether.selectSubtitleTrack(id: id)
            }
        } else if let restore = captionsOnMute.deactivate(currentTrackId: aether.currentSubtitleTrackId) {
            aether.selectSubtitleTrack(id: restore)
        }
    }

    private func bindAetherSubtitles(_ aether: AetherPlayer) {
        aether.$subtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                // While a native legible (remote WebVTT) selection drives the
                // overlay, an empty engine publish must not wipe its cues: the
                // engine has no cues of its own on the bypass. Keyed off the
                // publish being empty rather than the route, so a #168 reroute
                // onto the loopback (where it really does demux) still lands.
                if self.nativeLegibleActive && cues.isEmpty { return }
                self.subtitleModel.update(cues: cues)
            }
            .store(in: &cancellables)

        // The overlay is a rebuilt-on-demand root view, so a videoSize change
        // has to force a rebuild — nothing observes the player from SwiftUI.
        aether.$videoSize
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncSubtitleOverlay() }
            .store(in: &cancellables)

        aether.$sourceTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in self?.subtitleModel.sourceTime = time }
            .store(in: &cancellables)
    }

    // MARK: - Caption appearance

    private func observeCaptionAppearance() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(captionAppearanceDidChange),
            name: CaptionAppearance.changedNotification,
            object: nil
        )
    }

    @objc private func captionAppearanceDidChange() {
        captionStyle = CaptionAppearance.current()
        syncSubtitleOverlay()
    }
}

// MARK: - Transport input

extension LiveTVAetherPlayerViewController: PlaybackInputTarget {
    /// While a scrub is up every seek moves its preview; otherwise each is a discrete skip.
    var isScrubbingForInput: Bool { scrub.isScrubbing }

    /// Follows VOD's target action by action; Live differs in how it seeks and in what it has to scrub.
    func handleInputAction(_ action: PlaybackInputAction, source: PlaybackInputSource) {
        switch action {
        case .play:
            if scrub.isScrubbing { commitScrub() } else { resumePlayback() }
        case .pause:
            if scrub.isScrubbing { commitScrub() } else { pausePlayback() }
        case .playPause:
            if scrub.isScrubbing { commitScrub() } else { togglePlayPause() }

        case .seekRelative(let seconds):
            if scrub.isScrubbing && scrub.scrubSpeed != 0 && source != .mpRemoteCommand {
                // Active shuttle: a click bumps the level, as a hold does.
                shuttleScrub(forward: seconds > 0)
            } else if scrub.isScrubbing {
                scrub.swipe(by: seconds)
                keepScrubControlsUp()
            } else {
                skip(by: seconds)
            }

        case .scrubNudge(let forward):
            shuttleScrub(forward: forward)

        case .scrubRelative(let seconds):
            guard scrubWindow != nil else { return }
            if source == .siriMicroGamepad {
                scrub.wheel(by: seconds)
            } else {
                scrub.swipe(by: seconds)
            }
            keepScrubControlsUp()

        case .scrubCommit:
            guard scrub.isScrubbing else { return }
            commitScrub()

        case .scrubCancel:
            guard scrub.isScrubbing else { return }
            cancelScrub()

        case .showInfo:
            flashTimeline()

        case .back:
            if scrub.isScrubbing {
                cancelScrub()
            } else if !peelChromeLayer() {
                leavePlayer()
            }

        case .stepSeek, .jumpSeek, .seekAbsolute:
            // Steps arrive as `seekRelative`; absolute positions (Control Center) mean
            // nothing on a live stream's wall-clock bar.
            break
        }
    }
}

// MARK: - PlayerRemoteInputHost

extension LiveTVAetherPlayerViewController: PlayerRemoteInputHost {
    var isScrubbing: Bool { scrub.isScrubbing }
    var scrubSpeed: Int { scrub.scrubSpeed }
    /// A full swipe covers the rewind window.
    var scrubSpan: TimeInterval { scrubWindow.map { $0.upperBound - $0.lowerBound } ?? 0 }
    var isPaused: Bool { isUserPaused }
    var postVideoUp: Bool { false }
    var playbackFailed: Bool { false }
    var descriptionUp: Bool { descriptionOverlay != nil }
    var controlsVisible: Bool { railVisible }
    var controlsFocusActive: Bool { controlsFocusMode }
    var controlsOwnFocus: Bool { controlsFocusMode || activePanel != nil }
    var scrubberFocused: Bool { scrubberProxy.isFocused }
    var scrubberOwnsFocus: Bool { scrubberProxy.isFocused }
    var panelOwnsPresses: Bool { activePanel?.window != nil }

    func showControlsTemporarily() {
        guard channelSidebar == nil else { return }
        flashTimeline()
    }
    func hideControls() { hideRail() }

    /// The bar already reads in clock times, so there is nothing to toggle.
    func toggleClockTimes() {}

    func toggleFill() {
        fillsScreen.toggle()
        aetherPlayer?.fillsScreen = fillsScreen
        lastResortLayer?.videoGravity = fillsScreen ? .resizeAspectFill : .resizeAspect
        syncSubtitleOverlay()
    }

    func cancelScrub() {
        scrub.cancel()
        RemoteInputHandler.active?.reset()
        requestScrubThumbnail()
        updateRailContent()
        if railVisible { restartAutoHide() }
    }

    func scrubInDirection(forward: Bool) { shuttleScrub(forward: forward) }

    func contentVerticalBegan() { railWasUpAtVerticalPress = railVisible }

    func focusControls(on landing: PlayerControlsLanding) {
        flashTimeline()
        updateScrubberFocus()
        switch landing {
        case .scrubber:
            // AVKit lands a click on the bar; with nothing to focus there the rail stays up.
            guard scrubberProxy.isFocusEnabled else { return }
            railView.resetFocusMemory()
        case .firstTool:
            if let tool = railView.firstToolButton { railView.setFocusLanding(tool) }
        case .infoPane:
            railView.setFocusLanding(railView.infoButton)
            if !railWasUpAtVerticalPress { presentInfoPanel() }
        }
        controlsFocusMode = true
        updateScrubberFocus()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// A Right swipe on the bare picture opens the channel list.
    var swipeOpensSideList: Bool {
        channelSidebar == nil && !railVisible && activePanel == nil && descriptionOverlay == nil
            && !scrub.isScrubbing && !LiveTVDataStore.shared.channels.isEmpty
    }

    func openSideList() { openChannelSidebar() }

    func closeDescription() { dismissDescription() }
    func exitPlayer() { dismissPlayer() }

    /// The list steps back one column per Menu, then closes. Only a system dismiss closes the
    /// description here; a Menu press closed it already.
    func closeHostLayer(for source: PlayerBackSource) -> Bool {
        if let channelSidebar {
            if !channelSidebar.handleMenu() { closeChannelSidebar() }
            return true
        }
        guard source == .systemDismiss, descriptionOverlay != nil else { return false }
        dismissDescription()
        return true
    }

    func closeOpenPanel(for source: PlayerBackSource) -> Bool {
        guard let panel = activePanel else { return false }
        switch source {
        case .menuPress:
            guard panel.window != nil else { return false }
            if !panel.contentHandlesMenuPress() { panel.dismissPanel() }
        case .systemDismiss:
            panel.dismissPanel()
        }
        return true
    }

    /// Menu closes the rail, then the lone timeline; false when neither is up.
    func peelChromeLayer() -> Bool {
        if railVisible {
            hideRail()
        } else if timelineVisible {
            hideTimeline()
        } else {
            return false
        }
        return true
    }

    var backClosesChrome: Bool { scrub.isScrubbing || railVisible || timelineVisible }
}

extension LiveTVAetherPlayerViewController: MenuBackHandling {
    /// While the player is an overlay (not a presented modal), the system's
    /// Menu-dismiss gesture has nothing to dismiss, so Menu would fall through
    /// to the guide/root shell behind it. Take first refusal and collapse back
    /// into the embedded preview — the same exit a modal dismissal runs. A panel
    /// presented over the player keeps Menu for itself, so it is left alone.
    func handleMenuBack() -> Bool {
        guard overlayHost != nil, presentedViewController == nil else { return false }
        leavePlayer(animated: true)
        return true
    }
}

/// How many automatic retunes a channel may make, and how far apart. Each
/// Plex retune grabs a tuner again, so a source that keeps dying has to end
/// in the failure notice, not a tune loop. The cap counts a recent window,
/// not the whole viewing: a game watched for hours over a stream that drops
/// once an hour keeps recovering.
struct LiveRetuneBudget {
    static let maxRetunes = 3
    static let spacing: TimeInterval = 20
    static let window: TimeInterval = 300

    private var starts: [TimeInterval] = []

    /// Books the next retune: seconds to wait before starting it, or nil when
    /// `maxRetunes` already started within the last `window`.
    mutating func reserve(now: TimeInterval) -> TimeInterval? {
        starts.removeAll { $0 <= now - Self.window }
        guard starts.count < Self.maxRetunes else { return nil }
        let start = starts.last.map { max(now, $0 + Self.spacing) } ?? now
        starts.append(start)
        return start - now
    }
}
