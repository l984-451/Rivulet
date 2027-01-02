// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  UniversalPlayerViewModel.swift
//  Rivulet
//
//  ViewModel managing VOD playback state
//

import SwiftUI
import Combine
import UIKit
import Sentry
import AVFoundation
import AVKit

// MARK: - Post-Video State
//
// Track memory (audio + subtitle intent, resolution, migration) lives in
// Services/Plex/Playback/TrackIntent.swift.

/// State machine for post-video summary experience
enum PostVideoState: Equatable {
    case hidden
    case loading
    case showingEpisodeSummary
}

/// Seek indicator shown briefly when user taps left/right to skip
enum SeekIndicator: Equatable {
    case forward(Int)   // seconds skipped forward
    case backward(Int)  // seconds skipped backward

    var systemImage: String {
        let base: String
        switch self {
        case .forward: base = "goforward"
        case .backward: base = "gobackward"
        }
        // SF Symbols only ships numbered variants for these magnitudes; fall
        // back to the plain glyph for anything else so we never render a
        // missing-symbol box.
        let numbered: Set<Int> = [5, 10, 15, 30, 45, 60, 75, 90]
        let magnitude = abs(seconds)
        return numbered.contains(magnitude) ? "\(base).\(magnitude)" : base
    }

    var seconds: Int {
        switch self {
        case .forward(let s), .backward(let s): return s
        }
    }
}

@MainActor
final class UniversalPlayerViewModel: ObservableObject, WatchTogetherPlayer {

    // MARK: - Published State

    @Published private(set) var playbackState: UniversalPlaybackState = .idle {
        didSet {
            // Mirror playback lifecycle onto the Sentry App Hang scope so a
            // main-thread hang during e.g. loading/buffering is attributable.
            // See RIVULET-41 and AppHangContext.
            guard playbackState != oldValue else { return }
            AppHangContext.setPlaybackState(playbackState.appHangLabel)
            reportPlaybackState(playbackState)
        }
    }
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isBuffering = false
    @Published private(set) var errorMessage: String?

    /// Touch-surface double tap zooms the picture to fill the screen (#589). Kept for the session.
    @Published var fillsScreen = false

    static let hidePlaybackControlsOnStartKey = "hidePlaybackControlsOnStart"
    static var hidePlaybackControlsOnStart: Bool {
        get { SettingsStore.bool(hidePlaybackControlsOnStartKey, default: false) }
        set { SettingsStore.setBool(hidePlaybackControlsOnStartKey, newValue) }
    }

    let startsWithControlsHidden: Bool

    @Published var showControls: Bool {
        didSet {
            // Focus mode cannot outlive visible controls.
            if !showControls { controlsFocusActive = false }
        }
    }

    /// True while the focus engine is navigating the transport bar's
    /// buttons (Subtitles/Audio/Info/Skip). While active, the SwiftUI
    /// content layer is not focusable, directional input is left to the
    /// focus engine, and controls do not auto-hide.
    @Published var controlsFocusActive = false
    /// The scrub bar itself holds focus (a subset of `controlsFocusActive`).
    var scrubberOwnsFocus = false
    // The scrub model lives in `scrub`; these mirror it for the chrome's observers.
    @Published private(set) var isScrubbing = false
    /// The clickpad ring is driving the scrub (the ring indicator in `PlayerProgressBarView`).
    @Published private(set) var wheelScrubbing = false

    /// The tiers of the pause screen (`PauseScreenView`), by time paused:
    /// `.frame` is the bare paused frame, `.info` the details over it (10 s),
    /// `.art` the title's backdrop under them (30 s), `.dimmed` the quieter,
    /// dimmer state (2 min, an OLED burn-in guard).
    enum PausePresentation: Equatable {
        case frame
        case info
        case art
        case dimmed
    }
    @Published private(set) var pausePresentation: PausePresentation = .frame

    /// True in any pause-screen tier.
    var showPausedPoster: Bool { pausePresentation != .frame }

    /// Back from the pause screen returns to the paused frame, which does not exist
    /// while the engine is torn down after a sleep: Back must leave instead (#523).
    var backReturnsToPausedFrame: Bool {
        showPausedPoster && !(aetherPlayer?.isParkedForReload ?? false)
    }

    /// Full-resolution backdrop for the pause screen: raw Plex art
    /// path with token, NOT the `/photo/:/transcode` downscale that
    /// `PlexNetworkManager.buildThumbnailURL` applies (the TV renders it at
    /// native size, full-bleed).
    var ambientBackdropURL: URL? {
        artworkURL(
            plex: {
                guard let art = metadata.art,
                      var components = URLComponents(string: "\(serverURL)\(art)") else { return nil }
                components.queryItems = (components.queryItems ?? []) + [
                    URLQueryItem(name: "X-Plex-Token", value: authToken)
                ]
                return components.url
            },
            provider: { $0.item.artwork.backdrop ?? $0.item.grandparentArtwork?.backdrop }
        )
    }

    /// Every image the player loads picks its URL here. A Plex path is
    /// server-relative and needs the server and token; a provider's art is
    /// already absolute and never gets a Plex token.
    private func artworkURL(plex: () -> URL?, provider: (ProviderPlayback) -> URL?) -> URL? {
        switch source {
        case .plex: return plex()
        case .provider(let playback): return provider(playback)
        }
    }

    /// A Plex server-relative image path with the token.
    private func plexImageURL(_ path: String?) -> URL? {
        guard let path else { return nil }
        return URL(string: "\(serverURL)\(path)?X-Plex-Token=\(authToken)")
    }

    /// Now Playing artwork: an episode shows its season or show poster.
    var nowPlayingArtworkURL: URL? {
        artworkURL(
            plex: {
                let path = metadata.type == "episode"
                    ? metadata.parentThumb ?? metadata.grandparentThumb ?? metadata.thumb
                    : metadata.thumb ?? metadata.art
                return plexImageURL(path)
            },
            provider: { $0.item.grandparentArtwork?.poster ?? $0.item.artwork.poster ?? $0.item.artwork.thumbnail }
        )
    }

    /// Title logo (clearArt) for the pause screen, resolved once per item:
    /// prefer the Plex-provided clearLogo image, falling back to TMDB's
    /// images API via the shared cache (same precedence the home hero and
    /// media detail chrome use).
    @Published private(set) var titleLogoImage: UIImage?
    private var titleLogoResolveTask: Task<Void, Never>?

    @Published var shouldDismiss = false  // Used to request player dismissal on tvOS
    @Published var compatibilityNotice: PlaybackNotice?

    // MARK: - Seek Indicator State
    /// Shows a brief indicator when user taps left/right to skip 10 seconds
    @Published var seekIndicator: SeekIndicator?
    /// A skip with the controls hidden shows AVKit's bar alone, for as long as its skip glyph.
    @Published private(set) var showsSkipBar = false

    // MARK: - Chapter Thumbnails
    private var chapterThumbnails: [Int: Data] = [:]  // index → image data

    /// Part whose BIF is currently held by PlexThumbnailService. Tracked so the
    /// outgoing item's BIF can be released on teardown and across episode swaps —
    /// a BIF holds every trickplay frame of the item, so a binge would otherwise
    /// accumulate them for the process lifetime.
    private(set) var preloadedThumbnailPartId: Int?

    /// Where scrub stills come from: the Plex server's BIF, or frames the
    /// engine decodes from the playing file.
    enum ScrubThumbnailSource { case server, engine }
    /// Jellyfin trickplay for a provider item, tried before engine frames.
    private let providerScrubPreviews = ScrubPreviewHolder()

    /// The engine decode loop. One decode runs at a time (each one seeks the
    /// file, a range request when it is remote); a scrub that moves meanwhile
    /// parks its time in `pendingEngineThumbnailTime`, the next decode.
    private var engineThumbnailTask: Task<Void, Never>?
    private var pendingEngineThumbnailTime: TimeInterval?

    // MARK: - Skip Marker State
    @Published private(set) var activeMarker: PlexMarker? {
        didSet {
            guard (activeMarker == nil) != (oldValue == nil) else { return }
            skipPillDismissed = false
            // The next marker's Skip gets its own full time, even when it follows at once.
            skipPillFadeTask?.cancel()
            skipPillFadeTask = nil
        }
    }
    @Published private(set) var showSkipButton = false
    /// Menu or the fade hid the pill for this marker or this Up Next fold; it still shows in the controls (#556).
    @Published private(set) var skipPillDismissed = false
    private var skipPillFadeTask: Task<Void, Never>?
    var skipPillFadeDelay = MarkerSkipMode.buttonFadeDelay
    private var hasSkippedIntro = false
    private var skippedCreditsIds: Set<Int> = []  // Track skipped credits by ID (can have multiple)
    private var skippedCommercialIds: Set<Int> = []  // Track skipped commercials by ID
    private var skippedRecapIds: Set<Int> = []  // Track skipped recaps by ID (IntroDB backup)
    private var hasTriggeredPostVideo = false
    /// Up Next was closed with a next episode waiting: the skip pill stands in for it, labelled "Up Next".
    @Published private(set) var upNextCollapsed = false {
        didSet { if upNextCollapsed != oldValue { skipPillDismissed = false } }
    }

    // MARK: - Auto-Skip Countdown State
    /// Current countdown value (5...4...3...2...1), 0 means no countdown active.
    /// Runs only when the matching Auto-Skip setting (Intro/Credits/Ads) is on;
    /// drives the pill's "· N" suffix and auto-skips the active marker at 0.
    @Published var skipCountdownSeconds: Int = 0
    private var skipCountdownTimer: Timer?
    private let skipCountdownDelaySeconds: Int = 5
    /// Tracks if the user cancelled the auto-skip countdown for the CURRENT
    /// marker (Menu press): keeps the manual pill up without restarting the
    /// countdown. Reset when the active marker clears or the user seeks back.
    private var userDeclinedAutoSkip = false
    @Published private(set) var scrubTime: TimeInterval = 0

    // MARK: - Post-Video State
    @Published var postVideoState: PostVideoState = .hidden
    @Published private(set) var nextEpisode: PlexMetadata?
    /// Set once the next episode has been RESOLVED EARLY for the current episode
    /// (driven by Aether's first non-nil currentAVPlayer). Guards the fetch so
    /// it runs once per episode even though currentAVPlayer re-emits on every
    /// Aether internal AVPlayer swap. Reset on episode change in playNextEpisode().
    private var nextEpisodeResolvedEarly = false
    /// A lookup for this item found no next episode. Cleared on item change.
    @Published private(set) var nextEpisodeMissing = false
    /// Guards the Up Next panel list load so it runs once per item off the
    /// first `.playing` transition. Reset on item change alongside
    /// `nextEpisodeResolvedEarly`.
    private var upNextEpisodesLoaded = false
    /// Current season's episodes (sorted by index) for the Up Next panel. When
    /// the current episode is a season finale, the next season's opener is
    /// appended so the panel can still show an up-next row. Populated by
    /// `loadUpNextEpisodes()`, hooked off `resolveNextEpisodeEarlyIfNeeded()`;
    /// cleared on episode swap in `playNextEpisode()`.
    @Published private(set) var upNextEpisodes: [PlexMetadata] = []
    /// Cast for the Insights rail panel. TMDB credits primary (headshots +
    /// character names for anything with a tmdb guid), Plex Role fallback
    /// for home media / unmatched items. Loaded once per item by the
    /// container's $itemGeneration sink; reset on item swap.
    @Published private(set) var insightsCast: [MediaPerson] = []
    /// Trivia for the Insights rail panel's Trivia section (P2a, read-only).
    /// `nil` = no trivia available (title uncovered / network failure) —
    /// the panel renders no Trivia section at all, same graceful-absent
    /// rule as `insightsCast`. Loaded in the same per-item flow as cast by
    /// `loadInsightsTrivia()`; reset on item swap.
    @Published private(set) var insightsTrivia: TitleTrivia?
    #if DEBUG
    /// Stands in for the Worker's trivia, which the simulator can't fetch.
    func debugSetInsightsTrivia(_ trivia: TitleTrivia?) { insightsTrivia = trivia }
    #endif
    /// Fact ids the Worker has auto-hidden after enough user reports.
    /// Fetched alongside trivia; empty on any failure (fail-open — showing
    /// a fact is acceptable, failing closed is not required for this list).
    @Published private(set) var suppressedTriviaIDs: Set<String> = []
    /// Item keys we've already asked the pipeline to generate this session — fire once.
    private var requestedInsightKeys: Set<String> = []
    /// Cancels the mid-playback trivia re-check on item swaps or player teardown.
    private var insightsRecheckTask: Task<Void, Never>?
    @Published var countdownSeconds: Int = 0

    /// What `countdownSeconds` started at. The one resolved copy of the
    /// autoplay setting — read it, don't re-derive it from UserDefaults.
    @Published private(set) var countdownTotalSeconds: Int = 0
    @Published var isCountdownPaused: Bool = false
    private var countdownTimer: Timer?
    /// Episodes played since the remote last started one, counting that one.
    private var episodesInARow = 1
    @Published var scrubThumbnail: UIImage?
    @Published private(set) var scrubSpeed: Int = 0  // -8...8 shuttle level (0 = not shuttling); see ShuttleGrammar
    private let scrub = PlayerScrubSession()
    @Published private(set) var audioTracks: [MediaTrack] = []
    @Published private(set) var subtitleTracks: [MediaTrack] = []
    @Published private(set) var currentAudioTrackId: Int?
    @Published private(set) var currentSubtitleTrackId: Int? {
        // Every change, whoever made it, for Send Diagnostics (#635).
        didSet {
            guard currentSubtitleTrackId != oldValue else { return }
            noteCaptions("subtitles \(describeSubtitle(oldValue)) -> \(describeSubtitle(currentSubtitleTrackId))")
        }
    }
    /// Active skip-back subtitle window, if the user is currently
    /// inside one. Cleared (without reverting) by any user-initiated
    /// absolute seek, manual subtitle-track change, or stopPlayback.
    private var replayWindow: ReplayWindowLogic?
    /// When the open window began and how many skips back it has seen, for its closing log line.
    private var replayWindowOpened: (at: Date, skips: Int)?
    /// True while a skip back shows subtitles that were off. They are temporary, so the menus keep showing Off.
    @Published private(set) var skipBackShowsSubtitles = false
    /// The subtitle the user chose, which the menus and system remotes show.
    var chosenSubtitleTrackId: Int? { skipBackShowsSubtitles ? nil : currentSubtitleTrackId }
    /// Skips back of up to this much in total show subtitles; a longer rewind is a rewind, not a missed line.
    static let skipBackSubtitleLimit: TimeInterval = 120
    /// Subtitles turned on by tvOS's Show When Muted (aether route only).
    private var captionsOnMute = CaptionsOnMuteLogic()
    private lazy var systemCaptionsOnMute = SystemCaptionsOnMute { [weak self] in self?.updateCaptionsOnMute() }
    private var compatibilityNoticeTimer: Timer?
    private nonisolated(unsafe) var userActivity: NSUserActivity?

    // MARK: - Player Instance

    /// AVPlayer used for all playback paths (direct, remuxed HLS, Plex HLS)
    @Published private(set) var player: AVPlayer?

    /// HLS manifest enricher — injects audio/subtitle track labels into the master playlist.
    /// Must be retained for the lifetime of the AVURLAsset.
    private var hlsManifestEnricher: HLSManifestEnricher?
    /// Set while the HLS origin's certificate fails system trust; see `prepareHLSRelay`.
    private var hlsRelay: HLSTrustRelay?

    /// KVO observers
    private var rateObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    // Non-isolated reference for cleanup in deinit
    private nonisolated(unsafe) var _playerForCleanup: AVPlayer?
    private nonisolated(unsafe) var _timeObserverForCleanup: Any?

    /// The VOD player: AetherEngine, surfaced through a PlayerProtocol
    /// adapter. @Published to drive internal subscriptions that rebind the
    /// underlying AVPlayer on every Aether internal reload (audio-track
    /// switch, background reopen).
    @Published private(set) var aetherPlayer: AetherPlayer?

    /// The playing item's presentation size, mirrored from `aetherPlayer` so
    /// SwiftUI actually observes it (see the subscription in the bind block).
    /// `.zero` before the first frame and on the AVPlayer/hls route.
    @Published private(set) var videoSize: CGSize = .zero

    /// Cue store for the subtitle overlay. Fed from AetherPlayer's cue/clock
    /// publishers in bindAetherPublishers(); rendered by `CaptionOverlayView`,
    /// which PlayerContainerViewController mounts above the video surface.
    let aetherSubtitleModel = SubtitleModel()
    /// The active ASS/SSA track's script, for the caption overlay's libass layer.
    @Published private(set) var assTrack: ASSTrackSource?

    /// Local content filter (VidAngel/ClearPlay-style). Mutes language found in
    /// the title's subtitle file or on screen, and skips scenes from imported
    /// MCF/EDL lists. VOD only. Fed time + active cue text from the observers
    /// below; its `isFilterMuting` output is mirrored onto the active player.
    let contentFilter = ContentFilterManager()
    /// The speech model's run over the player's audio, and the player it reads.
    private var speechTask: Task<Void, Never>?
    private weak var speechPlayer: AetherPlayer?
    /// Words the speech model heard this item, for generated subtitles.
    private var heardWords = SpokenWordStore()
    private var captionRenderer = ContentFilterManager.CaptionRenderer()
    private var generatedCueTask: Task<Void, Never>?
    /// The engine's cues, kept while generated subtitles hold the overlay.
    private var engineCues: [AetherSubtitleCue] = []
    private var muteEdgeWork: DispatchWorkItem?
    /// Subtitles the speech model writes from the dialogue (aether route only). Never in `subtitleTracks`.
    static let generatedSubtitleId = -2
    var showsGeneratedSubtitles: Bool { currentSubtitleTrackId == Self.generatedSubtitleId }
    /// The item generated subtitles were picked on; later items keep them unless they have real ones.
    private var generatedSubtitlesPickedOn: String?
    /// The subtitle menu: the title's tracks, plus generated ones on the aether route.
    var subtitleMenuTracks: [MediaTrack] {
        let generated = MediaTrack(id: Self.generatedSubtitleId, name: "English", language: "English",
                                   title: Self.generatedSubtitleStatus)
        return subtitleTracks + (offersGeneratedSubtitles ? [generated] : [])
    }
    var offersGeneratedSubtitles: Bool { aetherPlayer != nil }
    /// What the menu's On turns on: the showing track, else the saved language's full track.
    var subtitleOnTrackId: Int? {
        if let currentSubtitleTrackId { return currentSubtitleTrackId }
        let language = TrackIntentStore.effectiveSubtitleIntent.language ?? TrackLanguage.device
        let full = SubtitleIntent.track(language: language, forced: false, hearingImpaired: false, codec: nil)
        return TrackIntentResolver.resolveSubtitle(intent: full, in: subtitleTracks)?.id
            ?? subtitleTracks.first { !$0.isForced }?.id
            ?? subtitleMenuTracks.first?.id
    }
    /// The generated row's second line: the model's download until it is on disk.
    static var generatedSubtitleStatus: String {
        switch SpeechModelStore.shared.state {
        case .ready: return String(localized: "Generated")
        case .absent: return String(localized: "Generated, downloads 230 MB")
        case .downloading(let fraction): return String(localized: "Downloading \(Int(fraction * 100))%")
        case .failed: return String(localized: "Download failed, select to retry")
        }
    }
    /// Why the filter can't mute language on this title right now; nil when it can.
    @Published private(set) var contentFilterNotice: String?
    /// The subtitle track the filter is reading without showing it; the user's subtitles are off.
    @Published private(set) var silentSubtitleTrackId: Int?
    /// Reads image subtitle cues (PGS, VobSub) for the content filter.
    private let subtitleImageReader = SubtitleImageReader()
    /// False until the engine's load returns: its default-subtitle pick runs last and must not be pre-empted.
    private var aetherLoadReturned = false
    /// The load in flight has a transcode to fall back to.
    private var aetherLoadFallsBack = false

    // MARK: - Subtitle delay (OSD stepper, sticky per item)

    /// Persistence key for this item's sticky subtitle adjustments (delay and
    /// height). Shared by both, so a title carries one identity.
    var subtitleMediaKey: String { "plex:\(metadata.ratingKey ?? "unknown")" }

    /// The global subtitle height in stepper units. Published so the overlay
    /// re-renders on a step.
    @Published private(set) var subtitleHeightUnits: Int = 0

    /// Steps the global height and persists it.
    func adjustSubtitleHeight(bySteps steps: Int) {
        SubtitleAdjustments.heightUnits = subtitleHeightUnits + steps
        subtitleHeightUnits = SubtitleAdjustments.heightUnits
    }

    // MARK: - Picture Position

    /// Where a letterboxed picture sits (Settings > Playback, and the player's menu).
    @Published private(set) var picturePosition = PicturePosition.current
    /// The playing item's black bars, measured from stills while the picture is
    /// moved off centre. nil until measured, and when the frame has none.
    @Published private(set) var letterbox: LetterboxReading?
    private var letterboxTask: Task<Void, Never>?
    /// The adjustment kept for the position in use, in stepper steps (positive is up).
    @Published private(set) var pictureNudge = PictureNudge.steps(for: PicturePosition.current)
    /// The position was changed from the player's controls on this item, so a slow
    /// measurement says it is running. One started by the saved setting stays quiet.
    private var announcesLetterboxScan = false
    /// Moves the video surface for Picture Position. The player's container drives it,
    /// in the same animation as the captions.
    let videoSurfaceMover = VideoSurfaceMover()

    /// Sets the position for this and every later title.
    func setPicturePosition(_ position: PicturePosition) {
        PicturePosition.current = position
        picturePosition = position
        loadPictureNudge()
        announcesLetterboxScan = true
        if position == .center {
            // Nothing is moved, so nothing is measured. A reading borrowed from the
            // season goes too, or coming back would take it for the episode's own.
            letterboxTask?.cancel()
            letterboxTask = nil
            letterbox = nil
        } else {
            measureLetterboxIfNeeded()
        }
    }

    /// The layout the video surface and the captions share.
    func pictureLayout(in container: CGSize) -> PictureLayout {
        PictureLayout.make(container: container, videoSize: videoSize, fillsScreen: fillsScreen,
                           position: picturePosition, letterbox: letterbox, nudge: pictureNudge)
    }

    /// Whether there is a moved picture to adjust. The adjustment is kept for every
    /// title, so it is not offered where a step would show nothing.
    func canAdjustPicture(in container: CGSize) -> Bool {
        PictureLayout.movesPicture(container: container, videoSize: videoSize, fillsScreen: fillsScreen,
                                   position: picturePosition, letterbox: letterbox)
    }

    /// Steps the adjustment of the position in use and keeps it, for every title.
    func adjustPictureNudge(bySteps steps: Int) {
        guard picturePosition != .center else { return }
        pictureNudge = PictureNudge.clamped(pictureNudge + steps)
        PictureNudge.setSteps(pictureNudge, for: picturePosition)
    }

    /// The adjustment kept for the position in use.
    private func loadPictureNudge() {
        pictureNudge = PictureNudge.steps(for: picturePosition)
    }

    /// Where saved readings for the playing item go: its server, the item, and for one
    /// version of it. Two servers number their items alike, so the server is in the key.
    private var letterboxKeys: (item: String, season: String?)? {
        switch source {
        case .provider(let playback):
            let ref = playback.item.ref
            let season = playback.item.kind == .episode ? playback.item.parentRef : nil
            return ("\(ref.providerID):\(ref.itemID)|\(playback.stream.source.id)",
                    season.map { "\($0.providerID):season:\($0.itemID)" })
        case .plex:
            guard let ratingKey = metadata.ratingKey else { return nil }
            let server = "plex@\(URL(string: serverURL)?.host ?? "")"
            let season = metadata.type == "episode" ? metadata.parentRatingKey : nil
            return ("\(server):\(ratingKey)|\(playingMediaID ?? "")", season.map { "\(server):season:\($0)" })
        }
    }

    /// The measured picture for the details pane: "2.39:1", or that the frame has no
    /// bars. nil on Center, where nothing is measured, and until the measurement is in.
    var pictureSummary: String? {
        guard picturePosition != .center else { return nil }
        if let letterbox {
            let share = letterbox.picture.upperBound - letterbox.picture.lowerBound
            guard share > 0 else { return nil }
            return String(format: "%.2f:1", Double(letterbox.frameAspect / share))
        }
        guard let key = letterboxKeys?.item, let known = LetterboxReadingStore.shared.reading(for: key),
              known == nil else { return nil }
        return String(localized: "Full Frame")
    }

    /// Reads the item's black bars from scrub stills (the server's, else the engine's),
    /// once per item and only while the picture is moved. A remux codes its bars into a
    /// 16:9 frame, so its size alone does not say where the picture is.
    private func measureLetterboxIfNeeded() {
        guard picturePosition != .center, letterbox == nil, letterboxTask == nil,
              !isPlayingCinemaExtra else { return }
        let keys = letterboxKeys
        if let key = keys?.item, let known = LetterboxReadingStore.shared.reading(for: key) {
            letterbox = known
            return
        }
        // The server's stills (Plex's BIF, a provider's trickplay) are cheap, so the whole
        // film is read. An engine still is a decode: without the server's, only every few
        // are taken.
        let times = LetterboxDetector.sampleTimes(
            duration: duration, count: LetterboxDetector.denseSampleCount(duration: duration))
        guard !times.isEmpty else { return }
        // An episode starts where its season sits: a season is nearly always one shape.
        // Its own measurement still runs, and has the last word.
        var borrowed: LetterboxReading?
        if let season = keys?.season, let saved = LetterboxReadingStore.shared.reading(for: season) { borrowed = saved }
        if let borrowed { letterbox = borrowed }
        let sparseCount = LetterboxDetector.sparseSampleCount
        let sparseStride = max(1, (times.count + sparseCount - 1) / sparseCount)
        let generation = itemGeneration
        letterboxTask = Task { [weak self] in
            // Let the start of playback have the link first.
            try? await Task.sleep(for: .seconds(2))
            var samples: [LetterboxDetector.Sample] = []
            // Stills in a row the engine never gave: after two, it is not going to.
            var misses = 0
            // The engine stopped giving stills part-way: what was read is used for this
            // play, and not kept as the film's answer.
            var cutShort = false
            // Engine stills take a while. Asked for from the controls, once one shows bars,
            // say that the measurement is running.
            var announced = false
            // Whether the last still came ready from the server (Plex's BIF, a provider's
            // trickplay). The first still is always asked for, and says.
            var fromServer = true
            for (index, time) in times.enumerated() {
                // Another item, or another version of this one, is not what was being measured.
                guard let self, !Task.isCancelled, self.itemGeneration == generation,
                      self.letterboxKeys?.item == keys?.item else { return }
                if index % sparseStride != 0, !fromServer { continue }
                var image: CGImage?
                (image, fromServer) = await self.scrubStill(at: time)
                // The engine gives no still while playback needs the link (always at the
                // start): wait and ask again, and leave the link alone between stills.
                if !fromServer {
                    var waits = 0
                    while image == nil, waits < 5, misses < 2 {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled, self.itemGeneration == generation else { return }
                        (image, fromServer) = await self.scrubStill(at: time)
                        if fromServer { break }
                        waits += 1
                    }
                    misses = image == nil ? misses + 1 : 0
                    if misses >= 2 { cutShort = true }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                guard let image else { continue }
                // The decode and the row scan stay off the main actor: a film's server
                // stills are a few hundred of them back to back.
                guard let sample = await Task.detached(priority: .utility, operation: {
                    LetterboxDetector.sample(image)
                }).value else { continue }
                samples.append(sample)
                if !announced, LetterboxDetector.announcesMeasuring(
                    sample: sample, videoSize: self.videoSize, fromServer: fromServer,
                    askedInPlayer: self.announcesLetterboxScan, borrowed: borrowed != nil) {
                    announced = true
                    self.showCompatibilityNotice(
                        PlaybackNotice(title: String(localized: "Measuring for Picture Position"),
                                       symbol: "arrow.up.and.down.square"), for: 6)
                }
            }
            guard let self, !Task.isCancelled, self.itemGeneration == generation,
                  self.letterboxKeys?.item == keys?.item else { return }
            self.letterboxTask = nil
            let reading: LetterboxReading?
            switch LetterboxDetector.outcome(from: samples) {
            case .unreadable:
                // Not an answer: an episode keeps its season's place, and the next play
                // measures again.
                if announced {
                    self.showCompatibilityNotice(
                        PlaybackNotice(title: String(localized: "Couldn't Measure Picture"),
                                       symbol: "arrow.up.and.down.square"))
                }
                return
            case .fullFrame: reading = nil
            case .bars(let found): reading = found
            }
            if !cutShort, let keys {
                LetterboxReadingStore.shared.save(reading, for: keys.item)
                if let season = keys.season { LetterboxReadingStore.shared.saveSeason(reading, for: season) }
            }
            self.letterbox = reading
        }
    }

    private func resetLetterbox() {
        letterboxTask?.cancel()
        letterboxTask = nil
        letterbox = nil
        announcesLetterboxScan = false
        loadPictureNudge()
    }

    /// Current subtitle delay in seconds; positive = subtitles appear later.
    var subtitleDelaySeconds: Double { aetherSubtitleModel.delaySeconds }

    /// Steps the delay and persists it for this ratingKey, so the item reopens
    /// where the user left it. Applied to BOTH routes (the model drives the
    /// aether overlay, the manager the HLS overlay) so the stepper works
    /// wherever the item routed — and keeps working across a mid-playback
    /// route change.
    func adjustSubtitleDelay(bySteps steps: Int) {
        let raw = aetherSubtitleModel.delaySeconds + Double(steps) * SubtitleAdjustments.delayStep
        let value = SubtitleAdjustments.roundedDelay(raw)
        aetherSubtitleModel.delaySeconds = value
        SubtitleAdjustments.setDelay(value, forKey: subtitleMediaKey)
    }

    /// Loads this item's stored delay into both pipelines. Called on every
    /// playback setup, including next-episode swaps on this same instance.
    private func loadStoredSubtitleDelay() {
        let value = SubtitleAdjustments.delay(forKey: subtitleMediaKey)
        aetherSubtitleModel.delaySeconds = value
        subtitleHeightUnits = SubtitleAdjustments.heightUnits
    }

    // MARK: - Metadata

    private(set) var metadata: PlexMetadata
    /// Plex `Media.id` of the version playing, kept so a metadata refresh keeps it.
    private(set) var playingMediaID: String?
    /// That version's position in server order; Plex's transcoder picks by `mediaIndex`.
    private(set) var playingMediaServerIndex = 0
    /// True when the user picked a version; only then does Up Next hold a tier.
    private let pickedVersion: Bool
    /// This item's version rule before any quality cap: the explicit pick, or best / Up Next tier.
    private var baseVersionChoice: VersionChoice
    /// The picked file's tier, read once so Up Next can't step down episode by episode.
    private var upNextTier: Int?
    /// Bumped when `metadata` swaps to a different item (not on in-place field
    /// fills). UI caching per-item state observes this, since `metadata` is not published.
    @Published private(set) var itemGeneration = 0 {
        didSet { timeline.begin(); serverEndedPlayback = false; resetLetterbox() }
    }
    var title: String { metadata.title ?? String(localized: "Unknown") }
    var subtitle: String? {
        if metadata.type == "episode" {
            let show = metadata.grandparentTitle ?? ""
            let season = metadata.parentIndex.map { String(localized: "S\($0)") } ?? ""
            let episode = metadata.index.map { String(localized: "E\($0)") } ?? ""
            return "\(show) \(season)\(episode)"
        }
        return metadata.year.map { String($0) }
    }

    // MARK: - Private State

    private var cancellables = Set<AnyCancellable>()

    /// AetherPlayer subscriptions, kept apart so a re-bind drops the previous set
    /// (the player is reused across episodes).
    private var aetherCancellables = Set<AnyCancellable>()

    /// True from `playNextEpisode()` committing until the next item plays. An
    /// `.ended` in this window belongs to the outgoing episode (the reused
    /// player's state subject replays on re-bind); acting on it double-autoplays.
    private var isSwappingItem = false
    private var plexPlaybackSessionIdentifier = UUID().uuidString

    /// Whether the loaded item has begun playing. The end funnel acts on
    /// `.ended` only when this is true, which rejects a stale `.ended` from the
    /// outgoing item. Cleared with `itemGeneration`.
    private var currentItemHasStarted = false
    private var controlsTimer: Timer?
    /// AVKit hides its controls 8s after the last press or focus move.
    private let controlsHideDelay: TimeInterval = 8
    /// Holds the rail at a seek's target until the picture lands there. Fed by
    /// Aether's `seekEvents`; inert on the hls route, whose AVPlayer seek
    /// completion already means landed.
    private var seekHold = SeekHoldLogic()
    /// Target of a relative seek that has not returned yet, so a second quick
    /// skip builds on it instead of on a `currentTime` that has not moved.
    private var inFlightRelativeSeekTarget: TimeInterval?
    /// Bumped by every seek, so only the newest relative seek clears the
    /// in-flight target (two targets can be EQUAL when both clamp to an end).
    private var seekGeneration = 0
    private var appBecameActiveObserver: Any?
    private var appBackgroundObserver: Any?
    private var appResignActiveObserver: Any?
    /// Token for the block-based `.AVPlayerItemDidPlayToEndTime` observer.
    /// Block observers are keyed by the returned token, not by `self`, so this
    /// has to be stored to be removable.
    private var itemDidPlayToEndObserver: Any?
    private var pausedDueToAppInactive: Bool = false
    private var seekIndicatorTimer: Timer?
    private var pausedPosterTimers: [Timer] = []
    private static let pauseScreenSchedule: [(delay: TimeInterval, tier: PausePresentation)] =
        [(10, .info), (30, .art), (120, .dimmed)]
    /// Settings > Playback > Pause Screen. Off leaves the paused frame on screen.
    static let pauseScreenKey = "pauseScreen"
    static var pauseScreenEnabled: Bool { SettingsStore.bool(pauseScreenKey, default: true) }
    /// True while a rail panel is presented, so the pause screen stays off.
    /// Set by `PlayerContainerViewController`.
    var isRailPanelOpen = false {
        didSet {
            guard isRailPanelOpen != oldValue else { return }
            if isRailPanelOpen {
                cancelPausedPosterTimer()
            } else {
                // A panel suspends the controls-hide timer (see
                // `startControlsHideTimer`); closing it has to re-arm, or the
                // rail sits there forever after one Info visit.
                startControlsHideTimer()
                if playbackState == .paused { startPausedPosterTimer() }
            }
        }
    }
    private var aetherStallWatchdogTask: Task<Void, Never>?

    // MARK: - Playback Context

    let serverURL: String
    let authToken: String
    /// The item's own server, which may not be the selected one (#87).
    private var plexServer: PlexServerAddress { PlexServerAddress(address: serverURL, token: authToken) }
    private(set) var startOffset: TimeInterval?
    /// Where the item comes from. `.plex` is the legacy path; every
    /// `.provider` branch below returns before any Plex request is built.
    private(set) var source: PlaybackSource = .plex

    // MARK: - Progress Reporting

    private let plexProgressReporter: PlexProgressReporter
    @MainActor private final class PlexStopDelivery {
        var delivered = false
        var allowsReplay = false
        var requiresWatchedUpdate = false
        var pendingReport: PlexProgressReporter.TimelineReport?
    }
    private var plexStopDelivery: PlexStopDelivery?
    private var plexTimelineStopped: Bool { plexStopDelivery != nil }
    private var watchedItemGeneration: Int?
    private var plexTimelineGeneration = 0
    var heartbeatInterval: Duration {
        get { timeline.heartbeatInterval }
        set { timeline.heartbeatInterval = newValue }
    }
    private var serverEndedPlayback = false
    /// When this player reports to the server; the rule lives in RivuletCore.
    private lazy var timeline: PlaybackTimeline = {
        let timeline = PlaybackTimeline(reports: playbackReports, position: { [weak self] in self?.currentTime ?? 0 }) { [weak self] state, time in
            self?.timelineReport(state, at: time) ?? { nil }
        }
        timeline.onTerminated = { [weak self] in self?.endForServerTermination($0) }
        timeline.onDirectPlayWithdrawn = { [weak self] in self?.serverWithdrewDirectPlay($0) }
        return timeline
    }()
    /// `.provider` only: the play session's reporter. Recreated when the
    /// stream (and with it the play session) changes; nil once stopped.
    private var providerReporter: (any ProgressReporter)?
    private var providerReporterStarted = false
    private var providerIsPaused = false
    var providerReportTimeout = PlaybackReportTimeout.duration
    private let providerReportLedger = ProviderReportLedger()
    private var providerReportingKey = UUID().uuidString
    /// Playback reports run in call order: a progress must never reach the
    /// server ahead of the start it follows.
    private let playbackReports = PlaybackReportQueue()

    // MARK: - Loading Screen Images (passed from detail view for instant display)

    let loadingArtImage: UIImage?
    let loadingThumbImage: UIImage?
    /// Season/show poster fetched for Now Playing artwork (episodes only)
    private var seasonPosterImage: UIImage?

    // MARK: - Stream URL (computed once)

    @Published private(set) var streamURL: URL?
    private(set) var streamHeaders: [String: String] = [:]
    /// Single-flight guard so concurrent starts/retries don't race URL preparation.
    private var streamPreparationTask: Task<Void, Never>?
    /// Plex transcode session ID, extracted from HLS stream URL for cleanup on stop
    private var plexSessionId: String?
    private var transcodeStartWatch: Task<Void, Never>?
    /// The master playlist the last HLS preflight found ready: the panel mode
    /// (#677), and the enricher's manifest so it never refetches the URL.
    private var preflightMaster: PreflightedMaster?
    /// The current AVPlayer item has played since it loaded.
    private var avItemHasPlayed = false
    /// The Plex stream whose transcode subtitle feeds the caption overlay (hls route).
    private var transcodeSubtitleTrackId: Int?
    private var transcodeSubtitleTask: Task<Void, Never>?
    private var transcodeSubtitleTimeObserver: Any?
    private var lastTranscodeSubtitleRestart = Date.distantPast
    /// Playback startup/fallback plan for Rivulet direct-play-first policy.
    private(set) var playbackPlan: PlaybackPlan?
    /// The route serving playback right now. Starts as the plan's primary and
    /// flips on HLS fallback; `playbackPlan.primary` is what was planned.
    private var activeRoute: PlaybackRoute?
    /// Optional prebuilt HLS fallback URL/headers to reduce fallback startup latency.
    private var rivuletFallbackURL: URL?
    private var rivuletFallbackHeaders: [String: String] = [:]
    /// One-shot direct-play -> HLS fallback guards (prevents loops).
    private var hasAttemptedRivuletHLSFallback = false
    /// Why the server will not stream this item, from its decision or its answers to the HLS start.
    private var serverRefusal: ServerRefusal?
    /// What the last HLS start attempt ended on; `nil` means the server answered but had no segments yet.
    private var transcodeStartTrouble: PlayerError?
    /// HTTP status the direct-play URL gave when Aether could not open it; 404 means the file is gone.
    private var directPlayProbeStatus: Int?
    /// One-shot: the enriched HLS asset failed and we rebuilt on the plain URL.
    private var hasRetriedWithoutEnrichment = false
    private var hasRetriedWithoutDolbyVision = false
    private var isAttemptingRivuletHLSFallback = false
    /// The play session's decision refused the file: the Aether load gives way to the transcode.
    private var directPlayRefused = false

    // MARK: - Streaming Quality State

    /// The quality picked in the player; nil follows the Home or Away setting. Lives for this player session.
    private var sessionQuality: StreamingQuality?

    /// AVKit's tvOS speed set. A model lives for one item, so it starts at 1x.
    static let playbackSpeeds: [Float] = [0.5, 1, 1.25, 1.5, 2]
    private(set) var playbackSpeed: Float = 1

    func setPlaybackSpeed(_ speed: Float) {
        playbackSpeed = speed
        aetherPlayer?.playbackRate = speed
        guard let player else { return }
        player.defaultRate = speed
        if player.timeControlStatus != .paused { player.rate = speed }
    }
    /// The quality in effect: the session pick, else the Home or Away setting.
    @Published private(set) var qualityChoice: StreamingQuality = .original
    /// What is playing: the untouched file, or a transcode at a step.
    @Published private(set) var activeStreamPlan: StreamPlan = .original
    private var isHomeLocation = true
    /// Last successful probe; Up Next and menu changes reuse it for 10 minutes.
    private var lastThroughput: (kbps: Int, at: Date)?
    private var stallTracker = StallTracker()
    private var longStallTask: Task<Void, Never>?
    /// Quality and track reloads run one at a time, in order.
    private var streamWorkTask: Task<Void, Never>?
    private var isReloadingStream = false
    private var trackReloadQueued = false
    /// The picks a Plex transcode was started with, when Rivulet PUT them; seeds the HLS track ids.
    private var transcodeTrackIDs: TrackPicks?
    /// `.provider`: the version the next quality reload plays, when the cap moved off the playing one.
    private var providerTargetSourceID: String?

    /// Causal-chain diagnostics for this playback session. Carries the ORIGINAL
    /// (primary-route) failure through to whatever error finally surfaces, so a
    /// fallback failure never reports itself as the root cause. See RIVULET-19.
    private let diagnostics = PlaybackDiagnostics()

    // MARK: - Play Queue

    /// The playlist being played, by position; nil plays one title with series Up Next.
    private(set) var playQueue: PlayQueue<PlaylistEntry>?
    /// Full Plex metadata for the next item, by ratingKey. Tests stub the server here.
    var plexMetadataFetch: (_ serverURL: String, _ authToken: String, _ ratingKey: String) async throws -> PlexMetadata = {
        try await PlexNetworkManager.shared.getFullMetadata(serverURL: $0, authToken: $1, ratingKey: $2)
    }

    var chapterThumbnailFetch: @Sendable (URL) async -> Data? = {
        await ImageCacheManager.shared.imageData(for: $0)
    }
    var plexMetadataLookup: (String, String, String) async throws -> PlexMetadata = {
        try await PlexNetworkManager.shared.getMetadata(serverURL: $0, authToken: $1, ratingKey: $2, includeGuids: true)
    }
    var plexTranscodeStop: (String, String, String) async -> Void = {
        await PlexNetworkManager.shared.stopTranscodeSession(serverURL: $0, authToken: $1, sessionId: $2)
    }
    /// Runs once the stop report is answered. A server slow to show it in its hubs is covered
    /// by `PlexDataStore`'s rechecks, so nothing waits here.
    var plexPlaybackRefresh: () async -> Void = {
        NotificationCenter.default.post(name: .plexDataNeedsRefresh, object: nil)
    }
    var playbackRouteStart: (UniversalPlayerViewModel, PlaybackPlan, TimeInterval?) async throws -> Void = {
        try await $0.startWithFallback(plan: $1, startTime: $2)
    }

    // MARK: - Cinema extras (#491)

    /// The movie waiting behind the trailer or pre-roll playing now; nil otherwise.
    private var cinemaFeature: PlexMetadata?
    /// The clips still to play ahead of `cinemaFeature`.
    private var cinemaQueue: [PlexMetadata] = []
    private var cinemaFeatureVersion: VersionChoice?
    private var cinemaStopped = false
    private var hasCheckedCinemaExtras = false
    /// The movie's previous resume point belongs to it until it actually starts playing.
    private var waitingForCinemaMovieToStart = false
    /// The item that already moved on, so a skip racing the clip's end advances once.
    private var cinemaAdvancedGeneration: Int?
    private var pendingCinemaAdvanceGeneration: Int?
    /// The clips the server plays before a movie. Tests stub the server here.
    var plexCinemaExtras: (_ serverURL: String, _ authToken: String, _ ratingKey: String, _ count: Int,
                          _ includePreRolls: Bool) async throws -> [PlexMetadata] = {
        try await PlexNetworkManager.shared.cinemaExtras(serverURL: $0, authToken: $1, ratingKey: $2, count: $3, includePreRolls: $4)
    }

    var isPlayingCinemaExtra: Bool { cinemaFeature != nil }

    /// Runs once, before a movie's first load: puts the first clip in the movie's place.
    private func beginCinemaExtrasIfNeeded() async {
        guard !hasCheckedCinemaExtras else { return }
        hasCheckedCinemaExtras = true
        let count = CinemaExtras.count
        let playPreRolls = CinemaExtras.playPreRolls
        guard case .plex = source, let ratingKey = metadata.ratingKey,
              CinemaExtras.applies(type: metadata.type, startOffset: startOffset,
                                   inPlaylist: playQueue != nil, count: count, playPreRolls: playPreRolls),
              !WatchTogetherCoordinator.shared.blocksLocalAdvance(self) else { return }
        waitingForCinemaMovieToStart = true
        let stops = stopCount
        // Any failure here plays the movie: extras are never worth blocking it.
        guard let clips = try? await plexCinemaExtras(serverURL, authToken, ratingKey, count, playPreRolls),
              stops == stopCount, !Task.isCancelled, let first = clips.first else { return }
        cinemaFeature = metadata
        // Server order, or the version's index into the file list is lost on the way back.
        cinemaFeature?.Media = serverOrderedMedia
        cinemaFeatureVersion = baseVersionChoice
        cinemaQueue = Array(clips.dropFirst())
        metadata = first
        playingMediaID = nil
        playingMediaServerIndex = 0
        duration = Self.metadataDuration(first)
        resetPreparedStreamContext()
        itemGeneration += 1
    }

    /// A clip has no markers or Up Next, only its Skip, there from the moment it starts opening.
    private func offerCinemaSkip() {
        guard isPlayingCinemaExtra, activeMarker == nil else { return }
        activeMarker = PlexMarker(type: "cinemaExtra")
        showSkipButton = true
        // Keep the first frame clear while leaving Skip available in the controls.
        if startsWithControlsHidden { dismissSkipPill() }
    }

    /// The next clip, or the movie after the last one.
    private func advanceCinemaExtras() async {
        guard let cinemaFeature, !cinemaStopped, cinemaAdvancedGeneration != itemGeneration else { return }
        // A clip skipped while opening is dropped, so it neither holds up nor starts over what follows.
        if !aetherLoadReturned { aetherPlayer?.stop(resetDisplayCriteria: false) }
        guard !isSwappingItem else {
            pendingCinemaAdvanceGeneration = itemGeneration
            return
        }
        pendingCinemaAdvanceGeneration = nil
        cinemaAdvancedGeneration = itemGeneration
        activeMarker = nil
        showSkipButton = false
        if startsWithControlsHidden && !isRailPanelOpen { showControls = false }
        currentAudioTrackId = nil
        currentSubtitleTrackId = nil
        generatedSubtitlesPickedOn = nil
        nextEpisode = cinemaQueue.isEmpty ? cinemaFeature : cinemaQueue.removeFirst()
        await playNextEpisode()
    }

    // MARK: - Preloaded Next Episode Data

    private var preloadedNextStreamURL: URL?
    private var preloadedNextStreamHeaders: [String: String] = [:]
    private var preloadedNextMetadata: PlexMetadata?
    /// `.provider` only: the item behind each Up Next shim, by its ratingKey,
    /// so a chosen row plays its own `MediaItem`.
    private var providerEpisodeItems: [String: MediaItem] = [:]
    /// `.provider` only: this item's Up Next fetch, shared by every caller
    /// for one `itemGeneration`. A fetch that found nothing is dropped so the
    /// next caller asks again.
    /// One season-episode fetch per item and season, shared by the early resolve,
    /// the Up Next panel and the end-of-playback funnel. nil result = failed (not kept).
    private var plexSeasonFetch: (generation: Int, key: String, task: Task<[PlexMetadata]?, Never>)?
    private var providerUpNextFetch: (generation: Int, task: Task<(season: [MediaItem], next: MediaItem?), Never>)?
    /// `.provider` only: the next episode's prepare, keyed by its ratingKey,
    /// shared by the countdown-start prepare and the swap.
    private var nextProviderPrepare: (key: String, task: Task<ProviderPlayback?, Never>)?
    /// Shown on the post-video page when the next episode can't be prepared.
    @Published private(set) var nextEpisodeError: String?
    /// Bumped by every `stopPlayback()`, so a swap that awaited its provider
    /// can tell the player was torn down meanwhile.
    private var stopCount = 0

    // MARK: - Initialization

    /// The subtitle a reload of the same title carries: none (the saved intent decides), off, or a Plex stream id.
    enum CarriedSubtitleSelection {
        case auto
        case off
        case track(id: Int)
    }

    init(
        metadata: PlexMetadata,
        serverURL: String,
        authToken: String,
        startOffset: TimeInterval? = nil,
        playQueue: PlayQueue<PlaylistEntry>? = nil,
        loadingArtImage: UIImage? = nil,
        loadingThumbImage: UIImage? = nil,
        preferredMediaID: String? = nil,
        plexProgressReporter: PlexProgressReporter = .shared
    ) {
        // The chosen version goes first, so every `Media.first` read plays it.
        var metadata = metadata
        let selection = VersionRanking.select(preferredMediaID.map(VersionChoice.source) ?? .best,
                                              in: metadata.Media ?? [])
        if !selection.media.isEmpty { metadata.Media = selection.media }
        self.playingMediaID = selection.media.first.map { "\($0.id)" } ?? preferredMediaID
        self.playingMediaServerIndex = selection.serverIndex
        self.pickedVersion = preferredMediaID != nil
        self.baseVersionChoice = preferredMediaID.map(VersionChoice.source) ?? .best
        self.metadata = metadata
        self.serverURL = serverURL
        self.authToken = authToken
        self.plexProgressReporter = plexProgressReporter
        self.startOffset = startOffset
        self.playQueue = playQueue
        self.loadingArtImage = loadingArtImage
        self.loadingThumbImage = loadingThumbImage
        let hideControls = Self.hidePlaybackControlsOnStart
        self.startsWithControlsHidden = hideControls
        self.showControls = !hideControls
        // The server's duration until the engine reports its own, so the bar's
        // fill shows with the first times instead of a second after them.
        self.duration = Self.metadataDuration(metadata)

        let isAirPlayRoute = Self.isAirPlayOutput()
        let hasDolbyVision = metadata.hasDolbyVision

        // Get container format for logging
        let container = metadata.Media?.first?.Part?.first?.container?.lowercased() ?? ""

        let dvProfile = metadata.Media?.first?.Part?.first?.Stream?
            .first { $0.isVideo && (($0.DOVIProfile != nil) || ($0.DOVIPresent == true)) }?
            .DOVIProfile

        DiagLog.notice(.playback, "Selected: DV=\(hasDolbyVision) profile=\(dvProfile ?? -1) container=\(container) airPlay=\(isAirPlayRoute)")

        bindScrubSession()
        setupPlayer()

        addPlaybackSelectionBreadcrumb(reason: "init")
    }

    private func bindScrubSession() {
        scrub.range = { [weak self] in 0...max(0, self?.duration ?? 0) }
        scrub.position = { [weak self] in self?.currentTime ?? 0 }
        scrub.holdsWheel = { RemoteInputHandler.isRingJogging }
        scrub.onBegan = { [weak self] in self?.controlsTimer?.invalidate() }
        scrub.onScrubTimeChanged = { [weak self] in self?.loadThumbnail(for: $0) }
        scrub.$isScrubbing.assign(to: &$isScrubbing)
        scrub.$scrubTime.assign(to: &$scrubTime)
        scrub.$scrubSpeed.assign(to: &$scrubSpeed)
        scrub.$wheelScrubbing.assign(to: &$wheelScrubbing)
    }

    /// Play any `MediaProvider` item. The chrome reads a display-only
    /// `PlexMetadata` shim; stream, tracks and reporting come from the provider.
    convenience init(
        providerPlayback: ProviderPlayback,
        startOffset: TimeInterval?,
        playQueue: PlayQueue<PlaylistEntry>? = nil,
        loadingArtImage: UIImage? = nil,
        loadingThumbImage: UIImage? = nil,
        preferredMediaID: String? = nil
    ) {
        self.init(
            metadata: ProviderPlaybackMetadata.make(
                detail: providerPlayback.detail,
                source: providerPlayback.stream.source,
                extras: providerPlayback.extras
            ),
            serverURL: "",
            authToken: "",
            startOffset: startOffset,
            playQueue: playQueue,
            loadingArtImage: loadingArtImage,
            loadingThumbImage: loadingThumbImage,
            preferredMediaID: preferredMediaID
        )
        setProviderStream(providerPlayback)
        // Lets `preparedNextProviderPlayback` start any entry.
        for entry in playQueue?.entries ?? [] {
            providerEpisodeItems[entry.item.ref.itemID] = entry.item
        }
    }

    /// Store the provider's current stream and a reporter for its play
    /// session. A new stream is a new play session, so the reporter follows it.
    private func setProviderStream(_ playback: ProviderPlayback) {
        timeline.begin()
        if case .provider(let current) = source {
            providerIsPaused = providerIsPaused && current.item.ref == playback.item.ref
        } else {
            providerIsPaused = false
        }
        source = .provider(playback)
        providerReportingKey = UUID().uuidString
        providerReporter = playback.progressReporter()
        providerReporterStarted = false
        if playback.extrasPending { loadProviderMarkers(playback) }
    }

    /// Skip markers for a provider item that `prepare` left for later: fetched alongside the start
    /// and applied when they arrive, as the selected server's markers are.
    private func loadProviderMarkers(_ playback: ProviderPlayback) {
        let ref = playback.item.ref
        Task { [weak self] in
            let extras = await playback.provider.playbackExtras(for: ref, sourceID: playback.stream.source.id)
            // The source still being this item is the staleness check: an autoplay swap moves it.
            guard let self, case .provider(var current) = self.source, current.item.ref == ref else { return }
            current.extras = current.playable(extras)
            current.extrasPending = false
            self.source = .provider(current)
            let markers = ProviderPlaybackMetadata.markers(from: current.extras)
            if !markers.isEmpty { self.metadata.Marker = markers }
        }
    }

    /// The provider stream's first route. A direct-play stream goes to Aether
    /// and can fall back to a provider transcode; a transcode plays on AVPlayer
    /// with nothing behind it. nil when the provider gave no URL.
    static func initialRoutes(for stream: StreamInfo) -> (primary: PlaybackRoute, hasTranscodeFallback: Bool)? {
        guard let url = stream.source.streamURL else { return nil }
        // Plex carries its token and client profile in headers; Jellyfin and Emby carry auth in the URL.
        let headers = stream.headers.isEmpty ? nil : stream.headers
        switch stream.source.streamKind {
        case .hlsTranscode:
            return (.hls(url: url, headers: headers), false)
        case .directPlay, .progressiveTranscode:
            return (.aether(url: url, headers: headers), true)
        }
    }

    private static func metadataDuration(_ metadata: PlexMetadata) -> TimeInterval {
        metadata.duration.map { TimeInterval($0) / 1000 } ?? 0
    }

    private func setupPlayer() {
        bindPlayerState()
        observeAppLifecycle()
        observeContentFilter()
    }

    /// Mirror the content filter's mute decision onto the active player. The
    /// filter is fed active subtitle text from `applyContentFilter(at:)` on the
    /// time tick (using the on-screen cue set for whichever route is active).
    private func observeContentFilter() {
        contentFilter.$isFilterMuting
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] muting in
                self?.applyContentFilterMute(muting)
            }
            .store(in: &cancellables)

        // An image cue's words arrive after the tick that asked for them.
        subtitleImageReader.onRead = { [weak self] in
            guard let self else { return }
            self.contentFilter.subtitleLinesDidChange(self.subtitleLinesForFilter(at: self.currentTime))
        }

        // On-device speech places muted words on the audio and writes generated subtitles (aether route only).
        $aetherPlayer
            .combineLatest(contentFilter.$isEnabled.combineLatest(contentFilter.$isPaused).map { $0 && !$1 },
                           $currentSubtitleTrackId, SpeechModelStore.shared.$state)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] player, filtering, subtitle, model in
                let captions = subtitle == Self.generatedSubtitleId
                self?.syncSpeechRecognition(player: player, wanted: (filtering || captions) && model == .ready)
            }
            .store(in: &cancellables)

        // Rebuild from the original words even if no new speech arrives.
        // refreshSettings publishes isEnabled on every settings reload.
        contentFilter.$isEnabled.combineLatest(contentFilter.$isPaused)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshGeneratedCues() }
            .store(in: &cancellables)

        // Pausing, Settings, or a list or file arriving all change whether a track is read unseen.
        contentFilter.$isEnabled
            .combineLatest(contentFilter.$isPaused, contentFilter.$hasLanguageSource)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncSilentSubtitleRead() }
            .store(in: &cancellables)

        // A fresh player instance (e.g. the HLS fallback mid-item) starts
        // unmuted; re-assert the filter's current decision when either player
        // slot changes so a mute window survives the swap.
        $aetherPlayer.combineLatest($player)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] aether, avPlayer in
                guard let self, self.contentFilter.isFilterMuting else { return }
                aether?.setMuted(true)
                avPlayer?.isMuted = true
            }
            .store(in: &cancellables)
    }

    /// Silence (or restore) the active player's audio for the filter. Aether's
    /// `setMuted` persists across the engine's internal player swaps; the HLS
    /// route mutes the AVPlayer directly.
    private func applyContentFilterMute(_ muting: Bool) {
        aetherPlayer?.setMuted(muting)
        player?.isMuted = muting
    }

    /// Apply the content filter at the given playhead: seek past a scene-skip
    /// window when one is entered. Muting is handled reactively via the
    /// published `isFilterMuting`. Called from both time observers.
    private func applyContentFilter(at time: TimeInterval) {
        // Off for the item (settings are read once, in beginItem): every step below is a no-op
        // unless leftover state from an enabled item still needs clearing.
        if !contentFilter.isEnabled, silentSubtitleTrackId == nil, contentFilterNotice == nil,
           !contentFilter.isFilterMuting { return }
        // Feed the currently on-screen dialogue so language cues mute in sync.
        // Cues resolve on the sourceTime axis, honoring the subtitle delay. On
        // the HLS route only a shown text track feeds this; otherwise language
        // muting comes from the subtitle file the filter reads itself (see
        // `contentFilterItem()`).
        readSubtitleImages(at: time)
        contentFilter.subtitleLinesDidChange(subtitleLinesForFilter(at: time))
        // The delay stepper only moves what's on screen on the aether route.
        contentFilter.displayedSubtitleDidChange(
            streamKey: aetherPlayer == nil
                ? nil
                : subtitleTracks.first(where: { $0.id == currentSubtitleTrackId })?.subtitleKey,
            delay: aetherSubtitleModel.delaySeconds)
        syncSilentSubtitleRead()
        // Only the aether route gives the filter cues to read.
        let tracks = aetherPlayer == nil ? [] : subtitleTracks
        // With nothing to read, the words the speech model hears are filtered directly.
        let speechOnly = speechTask != nil && !contentFilter.hasLanguageSource
            && !tracks.contains(where: ContentFilterSources.isReadable)
        contentFilter.setSpeechOnly(speechOnly)
        let notice = !contentFilter.isEnabled || speechOnly ? nil : ContentFilterSources.languageNotice(
            hasLanguageSource: contentFilter.hasLanguageSource,
            shown: tracks.first(where: { $0.id == currentSubtitleTrackId }),
            tracks: tracks)
        if notice != contentFilterNotice { contentFilterNotice = notice }

        let skipTarget = contentFilter.timeDidUpdate(time, allowSkip: !isScrubbing)
        scheduleMuteEdge(after: time)
        guard let skipTarget else { return }
        // A window that runs to (or past) the end of the item would otherwise
        // seek beyond EOF; land just short so playback ends normally instead.
        let target = duration > 0 ? min(skipTarget, max(0, duration - 0.25)) : skipTarget
        Task { [weak self] in
            // Exact: a keyframe landing would replay the scene being skipped.
            await self?.seek(to: target, revealsControls: false, exact: true)
        }
    }

    /// Start, move or end the filter's unseen read of an embedded subtitle track.
    /// Never saves a preference: the user's subtitles stay Off.
    private func syncSilentSubtitleRead() {
        guard aetherLoadReturned || aetherPlayer == nil else { return }
        let wanted = !contentFilter.isEnabled || contentFilter.isPaused || !contentFilter.readsSubtitleText
            ? nil : ContentFilterSources.silentTrack(
                in: aetherPlayer == nil ? [] : subtitleTracks,
                shownTrackId: showsGeneratedSubtitles ? nil : currentSubtitleTrackId,
                hasLanguageSource: contentFilter.hasLanguageSource)?.id
        guard wanted != silentSubtitleTrackId else { return }
        silentSubtitleTrackId = wanted
        // A track the user has on already holds the engine's one selection.
        if currentSubtitleTrackId == nil || showsGeneratedSubtitles { aetherPlayer?.selectSubtitleTrack(id: wanted) }
    }

    /// Have the image cues around the playhead read (PGS, VobSub), ahead of
    /// time so a line's words are known before it is spoken.
    private func readSubtitleImages(at time: TimeInterval) {
        let trackId = showsGeneratedSubtitles ? silentSubtitleTrackId : currentSubtitleTrackId ?? silentSubtitleTrackId
        guard contentFilter.isEnabled, !contentFilter.isPaused, !contentFilter.hasLanguageSource,
              contentFilter.readsSubtitleText,
              let track = subtitleTracks.first(where: { $0.id == trackId }),
              ContentFilterSources.isReadable(track), !ContentFilterSources.isTextSubtitle(codec: track.codec)
        else { return subtitleImageReader.read([]) }
        let now = time - aetherSubtitleModel.delaySeconds
        subtitleImageReader.read(filterCues.compactMap { cue in
            guard cue.endTime >= now, cue.startTime <= now + 30, case .image(let image, _) = cue.body else { return nil }
            return image
        })
    }

    /// What the content filter needs to know about the current item. The
    /// subtitle file is one of Plex's external streams, fetched with the same
    /// URL shape the engine registers them with (`aetherExternalSubtitles`).
    private func contentFilterItem() -> ContentFilterItem {
        let guids = metadata.Guid?.compactMap(\.id) ?? []
        let part = metadata.Media?.first?.Part?.first
        let transcript = contentFilterTranscript()

        return ContentFilterItem(
            ratingKey: metadata.ratingKey,
            imdbID: guids.lazy.compactMap { PlexMetadata.extractImdbId(from: $0) }.first,
            tmdbID: guids.lazy.compactMap { PlexMetadata.extractTmdbId(from: $0) }.first.map { String($0) },
            tvdbID: guids.lazy.compactMap { PlexMetadata.extractTvdbId(from: $0) }.first.map { String($0) },
            fileName: part?.file.flatMap { ContentFilterItem.baseName(ofPath: $0) },
            duration: metadata.duration.map { TimeInterval($0) / 1000 },
            transcript: transcript
        )
    }

    /// The subtitle file the content filter reads for language muting.
    var contentFilterTranscriptURL: URL? { contentFilterTranscript()?.url }

    /// A Plex stream key is server-relative and takes the token; a provider
    /// sidecar's key is its own URL (see `ProviderPlaybackMetadata`), used as is.
    private func contentFilterTranscript() -> ContentFilterItem.TranscriptSource? {
        let streams = metadata.Media?.first?.Part?.first?.Stream ?? []
        guard let stream = ContentFilterSources.transcriptStream(in: streams), let key = stream.key else { return nil }
        let url: URL?
        switch source {
        case .plex:
            url = PlexSidecarURL.url(serverURL: serverURL, key: key, token: authToken, codec: stream.codec)
        case .provider:
            url = URL(string: key)
        }
        return url.map { ContentFilterItem.TranscriptSource(url: $0, format: stream.codec ?? "", streamKey: key) }
    }

    /// The subtitle lines currently on screen, as plain text, for the content
    /// filter's language matching.
    /// Cue-axis time the video shows at `hostTime`, for the libass layer's
    /// display link. nil when there is no Aether presentation timebase.
    func subtitleSourceTime(atHostTime hostTime: CFTimeInterval) -> Double? {
        if let aetherPlayer { return aetherPlayer.sourceTime(atHostTime: hostTime) }
        // hls route: the AVPlayer item's clock is media time, as the transcode's cues are.
        guard transcodeSubtitleTrackId != nil, let timebase = player?.currentItem?.timebase else { return nil }
        let host = CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000)
        let seconds = CMSyncConvertTime(host, from: CMClockGetHostTimeClock(), to: timebase).seconds
        return seconds.isFinite ? seconds : nil
    }

    // MARK: - hls route text subtitles

    /// Starts reading the transcode's text subtitle into the caption overlay, or
    /// clears it when the session carries none. Cues of the same track survive a
    /// reload: their times are media time.
    private func startTranscodeSubtitles() {
        stopTranscodeSubtitleReader()
        let trackId = currentSubtitleTrackId
        let track = trackId.flatMap { id in plexSubtitleTracksFromMetadata().first { $0.id == id } }
        guard aetherPlayer == nil, case .plex = source, case .hls = activeRoute,
              let track, ContentFilterSources.isTextSubtitle(codec: track.codec),
              let hlsURL = streamURL, let url = PlexNetworkManager.transcodeSubtitlesURL(forHLS: hlsURL) else {
            clearTranscodeSubtitles()
            return
        }
        if transcodeSubtitleTrackId != track.id {
            clearTranscodeSubtitles()
            transcodeSubtitleTrackId = track.id
        }
        var request = URLRequest(url: url)
        for (key, value) in streamHeaders { request.setValue(value, forHTTPHeaderField: key) }
        if let player {
            transcodeSubtitleTimeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main
            ) { [weak self] time in
                MainActor.assumeIsolated { self?.aetherSubtitleModel.sourceTime = time.seconds }
            }
        }
        let sessionId = plexSessionId
        transcodeSubtitleTask = Task { [weak self] in
            let gotHeader = await TranscodeSubtitleStream.read(request, onHeader: { header in
                guard let self else { return }
                if self.assTrack?.trackId != track.id || self.assTrack?.header != header {
                    self.assTrack = ASSTrackSource(trackId: track.id, header: header, fonts: [])
                }
            }, onEvent: { event in
                // ponytail: one update per line re-walks the list in the libass feed; batch if long files show it.
                self?.appendTranscodeCue(AetherSubtitleCue(id: 0, startTime: event.start, endTime: event.end,
                                                           body: .assEvents(event.line)))
            })
            guard let self, !Task.isCancelled else { return }
            // PMS closes the stream when a seek past the transcoded range restarts
            // its transcoder, and asking again then starts a second session over the
            // first. Restarting the transcode at the playhead brings a fresh stream.
            guard gotHeader, self.plexSessionId == sessionId, self.duration - self.playheadForReload > 30,
                  Date().timeIntervalSince(self.lastTranscodeSubtitleRestart) > 15 else { return }
            self.lastTranscodeSubtitleRestart = Date()
            self.reloadTranscodeForTrackChange()
        }
    }

    private func appendTranscodeCue(_ cue: AetherSubtitleCue) {
        var cues = aetherSubtitleModel.cues
        // A reloaded transcode resends lines from its own start, so it can land mid-list.
        cues.insert(cue, at: cues.lastIndex { $0.startTime <= cue.startTime }.map { $0 + 1 } ?? 0)
        aetherSubtitleModel.update(cues: cues)
    }

    private func stopTranscodeSubtitleReader() {
        transcodeSubtitleTask?.cancel()
        transcodeSubtitleTask = nil
        if let transcodeSubtitleTimeObserver, let player { player.removeTimeObserver(transcodeSubtitleTimeObserver) }
        transcodeSubtitleTimeObserver = nil
    }

    private func clearTranscodeSubtitles() {
        guard transcodeSubtitleTrackId != nil else { return }
        transcodeSubtitleTrackId = nil
        aetherSubtitleModel.update(cues: [])
        assTrack = nil
    }

    /// The cues of the track the engine reads (the overlay may be showing generated ones).
    private var filterCues: [AetherSubtitleCue] { showsGeneratedSubtitles ? engineCues : aetherSubtitleModel.cues }

    /// Cues near the playhead from the track the engine reads, on the audio's
    /// axis, so the filter knows a muted line before it is spoken.
    private func subtitleLinesForFilter(at time: TimeInterval) -> [SubtitleLine] {
        let delay = aetherSubtitleModel.delaySeconds
        return filterCues.compactMap { cue in
            let start = cue.startTime + delay, end = cue.endTime + delay
            guard end > time - 1, start < time + 6, let text = filterText(for: cue) else { return nil }
            return SubtitleLine(id: cue.id, start: start, end: end, text: text)
        }
    }

    private func filterText(for cue: AetherSubtitleCue) -> String? {
        switch cue.body {
        case .text(let string): return string
        case .styledText(let runs): return runs.map(\.text).joined()
        case .image(let image, _): return subtitleImageReader.text(for: image)
        case .assEvents(let lines):
            // Words only: the Style, Name and Effect fields and the tag
            // names would otherwise reach the profanity matcher as words.
            let text = ASSEventLine.lines(in: lines)
                .filter { !$0.isDrawing }
                .map(\.plainText)
                .joined(separator: "\n")
            return text.isEmpty ? nil : text
        }
    }

    /// Run the speech model on this player's audio while filtering wants it.
    private func syncSpeechRecognition(player: AetherPlayer?, wanted: Bool) {
        guard let player, wanted else {
            speechTask?.cancel()
            speechTask = nil
            speechPlayer = nil
            return
        }
        guard speechPlayer !== player || speechTask == nil else { return }
        speechTask?.cancel()
        speechPlayer = player
        let audio = player.playbackAudio()
        let filter = contentFilter
        speechTask = Task.detached(priority: .utility) { [weak self] in
            guard let models = await SpeechModelStore.load() else { return }
            await SpeechWordRecognizer.run(models: models, audio: audio) { [weak self] words, range in
                await filter.wordsHeard(words, covering: range)
                await self?.captionWordsHeard(words, covering: range)
            }
        }
    }

    /// On an item after the one they were picked on, generated subtitles give way to real English ones.
    private func preferRealSubtitlesOverGenerated() {
        guard showsGeneratedSubtitles, metadata.ratingKey != generatedSubtitlesPickedOn,
              let real = subtitleTracks.first(where: {
                  !$0.isForced && TrackLanguage.normalize($0.languageCode ?? $0.language) == "eng"
              }) else { return }
        selectSubtitleTrackWithoutSaving(id: real.id)
    }

    static let generatedSubtitlesFallbackKey = "generatedSubtitlesFallback"

    /// Settings → Generated Subtitles: subtitles set to Always, no track that could be in that language, English or unlabeled audio.
    private func fallBackToGeneratedSubtitles() {
        guard SettingsStore.bool(Self.generatedSubtitlesFallbackKey, default: false),
              offersGeneratedSubtitles, currentSubtitleTrackId == nil, !subtitlesPickedOff,
              TrackIntentResolver.allowsGeneratedSubtitles(intent: TrackIntentStore.effectiveSubtitleIntent,
                                                           tracks: subtitleTracks, audioLanguage: playingAudioLanguage)
        else { return }
        if case .off = carriedSubtitleSelection { return }
        selectSubtitleTrackWithoutSaving(id: Self.generatedSubtitleId)
    }

    private func captionWordsHeard(_ words: [SpokenWord], covering range: ClosedRange<Double>) {
        heardWords.add(words, covering: range)
        refreshGeneratedCues()
    }

    private func refreshGeneratedCues() {
        generatedCueTask?.cancel()
        guard showsGeneratedSubtitles else { return }
        guard !heardWords.words.isEmpty else {
            aetherSubtitleModel.update(cues: [])
            return
        }
        let filter = contentFilter.captionFilter
        generatedCueTask = Task { [weak self, captionRenderer, words = heardWords.words] in
            let lines = await captionRenderer.lines(for: words, filter: filter)
            guard !Task.isCancelled, let self, self.showsGeneratedSubtitles else { return }
            self.aetherSubtitleModel.update(cues: lines.map { line in
                AetherSubtitleCue(id: Int(line.start * 1000), startTime: line.start, endTime: line.end, body: .text(line.text))
            })
        }
    }

    /// Act on a mute edge due before the next tick at the moment it is due,
    /// read from the player's own clock, so a word is cut on time.
    private func scheduleMuteEdge(after time: TimeInterval) {
        muteEdgeWork?.cancel()
        muteEdgeWork = nil
        guard playbackState == .playing,
              let edge = contentFilter.nextMuteEdge(after: time), edge - time < 0.25 else { return }
        let now = aetherPlayer?.sourceTime(atHostTime: CACurrentMediaTime()) ?? time
        let work = DispatchWorkItem { [weak self] in self?.contentFilter.clockDidReach(edge + 0.001) }
        muteEdgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, edge - now), execute: work)
    }

    /// Clear any prepared stream state so the next startup recomputes route + URLs.
    private func resetPreparedStreamContext() {
        streamPreparationTask?.cancel()
        streamPreparationTask = nil
        streamURL = nil
        streamHeaders = [:]
        playbackPlan = nil
        activeRoute = nil
        rivuletFallbackURL = nil
        rivuletFallbackHeaders = [:]
    }

    /// Ensure stream URL preparation runs at most once for a startup attempt.
    private func ensureStreamURLPrepared(forceRefresh: Bool = false) async {
        if forceRefresh {
            resetPreparedStreamContext()
        }

        if streamURL != nil {
            return
        }

        if let task = streamPreparationTask {
            await task.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.prepareStreamURL()
        }
        streamPreparationTask = task
        await task.value

        if streamPreparationTask != nil {
            streamPreparationTask = nil
        }
    }

    /// Observe app lifecycle to pause playback when app goes to background
    /// Only pauses on actual background entry (not Control Center overlay)
    private func observeAppLifecycle() {
        // Only pause when actually entering background (home button, sleep, etc.)
        // This does NOT fire for Control Center overlay on tvOS
        appBackgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // Before the Aether early-return: a torn-down engine reports buffering
            // forever, and the watchdog must not wake it. Hopped because the
            // closure is not statically isolated.
            Task { @MainActor [weak self] in
                self?.cancelAetherStallWatchdog()
            }
            // HLS route only: AetherPlayer handles background itself, and pausing
            // here would make a watching user return paused.
            if self.aetherPlayer != nil { return }
            if self.playbackState == .playing {
                self.pausedDueToAppInactive = true
                print("[Player] App entering background — pausing")
                Task { @MainActor in
                    // Not `pause()`: going to the background is this device's business, not a room's.
                    self.activePlayer_pause()
                    self.showControlsTemporarily()
                }
            }
        }

        // The screensaver is a resign-active, not a background, so the handler
        // above misses it; stop the watchdog resuming a paused session (#247).
        appResignActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Hopped onto the main actor for the same reason as the buffering
            // observer above: delivery is already on `.main`, but the closure
            // is not statically isolated. The capture is repeated on the Task
            // rather than reusing the enclosing closure's, which would be a
            // reference to a captured var from concurrently-executing code.
            Task { @MainActor [weak self] in
                self?.cancelAetherStallWatchdog()
            }
        }

        // When returning from background, keep paused (user must manually resume)
        appBecameActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.pausedDueToAppInactive {
                self.pausedDueToAppInactive = false
            }
            // The foreground reload rebuffers by design.
            Task { @MainActor [weak self] in
                self?.stallTracker.noteSeekOrLoad(at: Date())
            }
        }
    }

    func prepareStreamURL() async {
        guard metadata.ratingKey != nil else { return }

        // Sticky per-item subtitle delay (OSD stepper).
        loadStoredSubtitleDelay()
        loadPictureNudge()

        // A provider item plays the stream its provider resolved. Returns
        // before the Plex metadata fetch and ContentRouter, both of which
        // would build Plex requests from the display shim.
        if case .provider(let playback) = source {
            prepareProviderStream(playback)
            return
        }

        // Fetch full metadata if Media array is missing (needed for info overlay display)
        // This happens when starting playback from Continue Watching or other hubs with minimal metadata
        if metadata.Media == nil || metadata.Media?.isEmpty == true {
            await fetchFullMetadataIfNeeded()
        }
        await checkVersionFilesIfNeeded()

        await decideStreamPlan()

        let routingContext = ContentRoutingContext(
            metadata: metadata,
            serverURL: URL(string: serverURL)!,
            authToken: authToken,
            playbackPolicy: .directPlayFirst,
            transcodeStep: activeStreamPlan.step
        )
        let plan = ContentRouter.plan(for: routingContext)
        playbackPlan = plan
        activeRoute = plan.primary
        rivuletFallbackURL = nil
        rivuletFallbackHeaders = [:]
        // Tag the chosen route for App Hang triage (RIVULET-41).
        AppHangContext.setPlaybackRoute(plan.primary.description)
        // Tag content shape on the global scope too, so an App Hang captured by
        // the watchdog is sliceable by resolution / HDR / codec — the dimensions
        // most correlated with mid-playback stalls. Coarse, low-cardinality.
        let hdrLabel: String
        switch metadata.hdrFormatDisplay {
        case "Dolby Vision": hdrLabel = "dolby_vision"
        case .some(let value) where !value.isEmpty: hdrLabel = "hdr"
        default: hdrLabel = "sdr"
        }
        AppHangContext.setContent(
            resolution: (metadata.Media?.first?.videoResolution ?? "unknown").lowercased(),
            hdr: hdrLabel,
            videoCodec: (metadata.primaryVideoStream?.codec ?? "unknown").lowercased(),
            bitrate: PlaybackSessionRecord.bitrateClass(kbps: metadata.primaryVideoStream?.bitrate)
        )
        // Seed the media fingerprint (codec / DV profile / audio / resume offset)
        // so EVERY playback error from here on is self-describing. Without this,
        // "playback failed" can't be told apart from "playback fails on DV P7".
        diagnostics.setMedia(
            metadata,
            route: plan.primary.description,
            startOffset: startOffset,
            isRelay: PlexRelay.isRelayURL(serverURL),
            quality: qualityChoice.rawValue,
            location: isHomeLocation ? "home" : "away"
        )
        diagnostics.step("route_selected", detail: plan.description)

        switch plan.primary {
        case .hls:
            let tracks = startingTrackSelection
            transcodeTrackIDs = tracks
            await putTrackSelection(tracks)
            if let result = buildRivuletHLSURL(offset: startOffset) {
                streamURL = result.url
                streamHeaders = result.headers
                plexSessionId = result.sessionId
            }

        case .aether(let url, let headers):
            // Aether takes the direct-play URL: the engine demuxes the
            // source itself and serves HLS-fMP4 to AVPlayer over loopback.
            streamURL = url
            streamHeaders = headers ?? rivuletDirectPlayHeaders()

            // Prepare an HLS fallback so a load failure on Aether can
            // recover via the Plex HLS transcode path.
            if plan.fallbacks.contains(where: { if case .hls = $0 { return true } else { return false } }),
               let preparedFallback = buildRivuletHLSURL(offset: startOffset) {
                rivuletFallbackURL = preparedFallback.url
                rivuletFallbackHeaders = preparedFallback.headers
                // The [Plex HLS] / hls_fallback_build lines above come from
                // THIS prebuild. No server session starts unless the URL is
                // actually fetched after "[Fallback] ... → HLS".
                print("[Player] Aether primary; HLS fallback URL prebuilt only (not playing)")
            }
        }
    }

    /// `.provider` half of `prepareStreamURL`. The provider's URL carries
    /// its own auth, so no headers. A direct-play stream gets an `.hls`
    /// fallback in the plan so `planHasHLSFallback` arms the Aether-failure
    /// fallback; its URL is a placeholder nobody reads, because the transcode
    /// is only requested from the provider when the fallback actually fires.
    private func prepareProviderStream(_ playback: ProviderPlayback) {
        rivuletFallbackURL = nil
        rivuletFallbackHeaders = [:]
        let quality = playback.quality
        qualityChoice = quality.choice
        activeStreamPlan = quality.plan
        isHomeLocation = quality.isHome
        if let throughput = quality.throughput { lastThroughput = throughput }
        stallTracker = StallTracker()
        guard let plan = Self.providerPlan(for: playback.stream),
              let url = playback.stream.source.streamURL else { return }
        playbackPlan = plan
        activeRoute = plan.primary
        streamURL = url
        streamHeaders = playback.stream.headers
        AppHangContext.setPlaybackRoute(plan.primary.description)
        diagnostics.setMedia(metadata, route: plan.primary.description, startOffset: startOffset, isRelay: false,
                             quality: quality.choice.rawValue, location: quality.isHome ? "home" : "away")
        diagnostics.step("route_selected", detail: plan.description)
    }

    private static func providerPlan(for stream: StreamInfo) -> PlaybackPlan? {
        guard let routes = initialRoutes(for: stream), let url = stream.source.streamURL else { return nil }
        return PlaybackPlan(
            policy: .directPlayFirst,
            primary: routes.primary,
            fallbacks: routes.hasTranscodeFallback ? [.hls(url: url, headers: nil)] : [],
            reasoning: ["provider stream: \(stream.source.streamKind)"]
        )
    }

    /// Determines whether audio can be safely direct-streamed on the HLS path.
    /// DTS/TrueHD should be transcoded by Plex. Multichannel AAC should be
    /// transcoded when output is AirPlay stereo.
    private static func isAudioDirectStreamCapable(_ metadata: PlexMetadata) -> Bool {
        // Try stream-level codec first, fall back to media-level
        let audioCodec: String
        let channelCount: Int
        if let audioStream = metadata.Media?.first?.Part?.first?.Stream?.first(where: { $0.isAudio }),
           let streamCodec = audioStream.codec?.lowercased() {
            audioCodec = streamCodec
            channelCount = audioStream.channels ?? 2
        } else if let mediaCodec = metadata.Media?.first?.audioCodec?.lowercased() {
            audioCodec = mediaCodec
            channelCount = metadata.Media?.first?.audioChannels ?? 2
        } else {
            // Unknown codec - prefer safety and allow server to transcode
            return false
        }

        // DTS/TrueHD must always be transcoded
        guard ["aac", "ac3", "eac3"].contains(audioCodec) else {
            return false
        }

        // AC3/EAC3 (Dolby Digital) can always be direct streamed - HomePod supports these
        if audioCodec == "ac3" || audioCodec == "eac3" {
            return true
        }

        // For AAC, check if it's multichannel AND output is AirPlay (HomePod)
        // HomePod supports Dolby Digital surround but NOT multichannel AAC
        if audioCodec == "aac" && channelCount > 2 {
            if isAirPlayOutput() {
                return false
            }
        }

        return true
    }

    /// Audio direct-stream decision for each HLS URL build path. Reads no audio
    /// route: that query can block the main thread for seconds (RIVULET-68).
    private func allowAudioDirectStreamDecision(reason: String) -> Bool {
        let allow = Self.isAudioDirectStreamCapable(metadata)
        playerDebugLog("[HLSAudioPolicy] reason=\(reason) allowAudioDirectStream=\(allow)")
        return allow
    }

    /// Per-category delivery mode for the Info sheet. Branches on the route, not
    /// on whether `aetherPlayer` exists, which is nil around startup and teardown (#245).
    /// On aether nothing is Transcode; TrueHD and DTS-HD MA are Direct Stream
    /// because the engine re-encodes them to FLAC on device.
    var streamingModeInfo: StreamingModeInfo {
        if case .aether = activeRoute {
            let audioCodec = metadata.Media?.first?.Part?.first?
                .Stream?.first(where: { $0.isAudio })?.codec
                ?? metadata.Media?.first?.audioCodec
            return StreamingModeInfo(
                video: .directPlay,
                audio: AetherAudioDelivery.isReencoded(codec: audioCodec) ? .directStream : .directPlay,
                subtitles: .directPlay
            )
        }
        return StreamingModeInfo(
            video: ContentRouter.requiresVideoTranscode(metadata: metadata) ? .transcode : .directStream,
            audio: Self.isAudioDirectStreamCapable(metadata) ? .directStream : .transcode,
            subtitles: .directPlay
        )
    }

    /// Check if the current audio output is AirPlay.
    private static func isAirPlayOutput() -> Bool {
        AudioRouteCache.current.isAirPlay
    }

    private func bindPlayerState() {
        // Nothing to bind at init — observers are set up in setupAVPlayerObservers()
        // when the player is created during startPlayback()
    }

    // MARK: - AVPlayer Observation (standard KVO)

    /// Set up KVO observers on the current AVPlayer + AVPlayerItem.
    private func setupAVPlayerObservers() {
        guard let player = player, let observedItem = player.currentItem else { return }

        // Rate changes → play/pause state
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self, weak observedItem] player, _ in
            Task { @MainActor [weak self, weak observedItem] in
                guard let self, let observedItem, self.player === player,
                      player.currentItem === observedItem else { return }
                if player.timeControlStatus == .playing {
                    self.updatePlaybackState(.playing)
                } else if player.rate == 0, self.playbackState == .playing {
                    let item = player.currentItem
                    let bufEmpty = item?.isPlaybackBufferEmpty ?? true
                    let keepUp = item?.isPlaybackLikelyToKeepUp ?? false
                    let time = String(format: "%.1f", item?.currentTime().seconds ?? 0)
                    let loaded = item?.loadedTimeRanges.first?.timeRangeValue
                    let loadedEnd = loaded.map { String(format: "%.1f", CMTimeGetSeconds($0.start) + CMTimeGetSeconds($0.duration)) } ?? "?"
                    print("[Player] rate→0 (was playing) at \(time)s bufEmpty=\(bufEmpty) keepUp=\(keepUp) tcs=\(player.timeControlStatus.rawValue) loadedTo=\(loadedEnd)s")
                    self.updatePlaybackState(.paused)
                }
            }
        }

        // Buffering detection
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self, weak observedItem] player, _ in
            Task { @MainActor [weak self, weak observedItem] in
                guard let self, let observedItem, self.player === player,
                      player.currentItem === observedItem else { return }
                let reason = player.reasonForWaitingToPlay?.rawValue ?? "none"
                switch player.timeControlStatus {
                case .waitingToPlayAtSpecifiedRate:
                    if self.playbackState != .buffering {
                        print("[Player] AVPlayer: waitingToPlay (reason=\(reason), rate=\(player.rate))")
                    }
                    self.updatePlaybackState(.buffering)
                case .playing:
                    print("[Player] AVPlayer: playing (rate=\(player.rate))")
                    self.avItemHasPlayed = true
                    self.updatePlaybackState(.playing)
                case .paused:
                    print("[Player] AVPlayer: paused (rate=\(player.rate))")
                    break  // Handled by rate observer
                @unknown default:
                    break
                }
            }
        }

        // Player item status → ready/failed
        if let item = player.currentItem {
            print("[Player] Setting up item status observer (current status: \(item.status.rawValue), item: \(item))")
            itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                let statusVal = item.status.rawValue
                print("[Player] AVPlayerItem KVO fired: status=\(statusVal) error=\(item.error?.localizedDescription ?? "nil")")
                Task { @MainActor [weak self] in
                    guard let self, self.player?.currentItem === item else { return }
                    switch item.status {
                    case .readyToPlay:
                        print("[Player] AVPlayerItem status: readyToPlay")
                        let dur = item.duration.seconds
                        if dur.isFinite { self.duration = dur }
                        self.updateTrackLists()
                        self.startTranscodeSubtitles()
                    case .failed:
                        let message = item.error?.localizedDescription ?? "Playback failed"
                        DiagLog.error(.playback, "HLS item failed: \(item.error.map(DiagLog.describe) ?? message)")
                        // Teardown races (session ending, transcode stopped
                        // server-side) land here as NSURLError -999 on
                        // `item.error`. That is not a playback failure — don't
                        // report it and don't burn the one-shot HLS fallback on
                        // an item nobody is watching any more (RIVULET-19).
                        if let itemError = item.error, isCancellationError(itemError) {
                            print("[Player] AVPlayerItem failed with cancellation — ignoring")
                            break
                        }
                        // Not reported: a retry that fails too is, with this step in its timeline.
                        if self.retryWithoutDolbyVision() { break }
                        // A transcode quality chose is the server's to fail: the file plays instead (logged, not captured).
                        var playsOriginal = false
                        if case .hls = self.activeRoute { playsOriginal = self.canPlayOriginalAfterTranscodeFailure }
                        // Recorded even when the HLS fallback rescues it.
                        let itemError = item.error ?? PlayerError.loadFailed(message)
                        // The file already answered 404: PMS starts its transcode anyway, then 404s the segments.
                        let missingFile = self.directPlayProbeStatus == 404 ? self.hlsStartFailure() : nil
                        if !playsOriginal, missingFile == nil {
                            self.diagnostics.recordPrimaryFailure(
                                itemError,
                                kind: self.classifyDirectPlayFailure(PlayerError.loadFailed(message)),
                                route: self.activeRoute?.description.lowercased() ?? "unknown"
                            )
                        }
                        // The enriched asset is a custom scheme nothing else
                        // can load, so its failure is total. The plain URL
                        // behind it already passed preflight, so rebuild on it
                        // and keep the session instead of spending the one-shot
                        // HLS fallback (or ending playback) over track labels.
                        if self.retryWithoutEnrichment() { break }
                        if playsOriginal {
                            self.recoverFromTranscodeItemFailure()
                            break
                        }
                        if self.shouldAttemptRivuletFallbackOnItemFailure() {
                            let failureKind = self.classifyDirectPlayFailure(PlayerError.loadFailed(message))
                            let resumeTime = self.currentTime
                            self.updatePlaybackState(.loading)
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                do {
                                    try await self.attemptRivuletHLSFallback(
                                        resumeTime: resumeTime,
                                        reason: "avplayer_item_failed",
                                        failureKind: failureKind
                                    )
                                    self.player?.play()
                                } catch {
                                    let technicalMessage = error.localizedDescription
                                    if let playerError = error as? PlayerError {
                                        self.errorMessage = playerError.userFacingDescription
                                    } else {
                                        self.errorMessage = PlayerError.loadFailed(message).userFacingDescription
                                    }
                                    self.updatePlaybackState(.failed((error as? PlayerError) ?? .loadFailed(technicalMessage)))
                                }
                            }
                            break
                        }
                        if let missingFile { self.diagnostics.capture(missingFile, event: "fallback_item_failed") }
                        let failure = missingFile ?? .loadFailed(message)
                        self.errorMessage = failure.userFacingDescription
                        self.updatePlaybackState(.failed(failure))
                    case .unknown:
                        print("[Player] AVPlayerItem status: unknown")
                    @unknown default:
                        break
                    }
                }
            }

            // End of playback
            if let existing = itemDidPlayToEndObserver {
                NotificationCenter.default.removeObserver(existing)
            }
            itemDidPlayToEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self, weak item] _ in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.player?.currentItem === item else { return }
                    self.updatePlaybackState(.ended)
                }
            }
        }

        // Time updates (every 0.5s)
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        let observer = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak observedItem] time in
            Task { @MainActor [weak self, weak observedItem] in
                guard let observedItem else { return }
                self?.updateAVPlayerTime(time.seconds, for: observedItem)
            }
        }
        timeObserver = observer
        _timeObserverForCleanup = observer
    }

    func updateAVPlayerTime(_ time: TimeInterval, for item: AVPlayerItem) {
        guard !isSwappingItem, player?.currentItem === item, time.isFinite, !isReloadingStream else { return }
        currentTime = time
        checkMarkers(at: time)
        tickReplayWindow(at: time)
        applyContentFilter(at: time)
    }

    /// Tear down AVPlayer observers.
    private func teardownAVPlayerObservers() {
        transcodeStartWatch?.cancel()
        stopTranscodeSubtitleReader()
        rateObservation?.invalidate()
        rateObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let itemDidPlayToEndObserver {
            NotificationCenter.default.removeObserver(itemDidPlayToEndObserver)
        }
        itemDidPlayToEndObserver = nil
    }

    /// Update playback state with side effects (controls, screensaver, post-video).
    /// When the current session last entered `.buffering`, for measuring how
    /// long a mid-playback stall lasted. nil while not buffering.
    private var bufferingStartedAt: Date?

    func updatePlaybackState(_ state: UniversalPlaybackState) {
        // A clip that fails must not stop the movie behind it.
        if case .failed = state, isPlayingCinemaExtra {
            let generation = itemGeneration
            Task {
                guard generation == itemGeneration else { return }
                await advanceCinemaExtras()
            }
            return
        }
        #if DEBUG
        if state == .playing { WatchTogetherCoordinator.shared.debugHostIfAsked(self) }
        #endif
        recordStallTransition(from: playbackState, to: state)
        trackQualityStall(from: playbackState, to: state)
        playbackState = state
        isBuffering = state == .buffering
        switch state {
        case .playing: diagnostics.noteStarted()
        case .ended: diagnostics.noteEnd(.ended, position: currentTime)
        case .failed(let error): diagnostics.noteError("failed: \(error)")
        default: break
        }

        if state == .playing {
            // Not while swapping: the reused player's CurrentValueSubject
            // replays the OUTGOING episode's `.playing` into the re-bind, and
            // taking that as "the new item started" would re-arm the funnel for
            // the old stream's EOF.
            if !isSwappingItem { currentItemHasStarted = true }
            startControlsHideTimer()
            UIApplication.shared.isIdleTimerDisabled = true
            cancelPausedPosterTimer()
        } else if state == .paused && !Self.pauseScreenEnabled {
            // Without the pause screen the controls leave after 8 s paused, as in
            // the Apple TV app, and the paused frame stays until the screensaver.
            startControlsHideTimer()
        } else {
            controlsTimer?.invalidate()
        }
        if state != .playing {
            if state == .paused || state == .ended || state == .idle {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            if state == .paused {
                startPausedPosterTimer()
                // Every pause path funnels through here: a pause the user asked for disarms the
                // stall watchdog (#247); one the engine made on its own is a stall (#572).
                if let ap = aetherPlayer, ap.intendsToPlay {
                    startAetherStallWatchdog(for: ap)
                } else {
                    cancelAetherStallWatchdog()
                }
            } else {
                cancelPausedPosterTimer()
            }
        }

        if state == .ended, currentItemHasStarted, !isSwappingItem {
            let generation = itemGeneration, stops = stopCount
            Task {
                guard generation == itemGeneration, stops == stopCount else { return }
                await finishPlayback()
            }
        }
    }

    /// Measure mid-playback rebuffering. A stall that the user waits through
    /// leaves no Sentry signal today unless it escalates to a watchdog hang;
    /// this drops a breadcrumb on buffering-exit carrying how long we stalled
    /// and at what position, so the trail before a later hang/crash shows
    /// whether playback was starving. Startup buffering (position ~0) is already
    /// covered by PlaybackDiagnostics' timeline, so it's skipped here.
    private func recordStallTransition(from previous: UniversalPlaybackState, to next: UniversalPlaybackState) {
        if next == .buffering, previous != .buffering {
            bufferingStartedAt = Date()
            return
        }
        guard previous == .buffering, next != .buffering, let startedAt = bufferingStartedAt else { return }
        bufferingStartedAt = nil

        let stallSeconds = Date().timeIntervalSince(startedAt)
        // Only report mid-playback stalls worth looking at; ignore startup and
        // sub-second rebuffers that are just normal pipeline breathing.
        guard currentTime > 1, stallSeconds >= 2 else { return }
        diagnostics.noteStall(seconds: stallSeconds)

        let crumb = Breadcrumb(level: stallSeconds >= 10 ? .warning : .info, category: "playback_stall")
        crumb.message = String(format: "Rebuffered %.1fs at %.0fs", stallSeconds, currentTime)
        crumb.data = [
            "stall_seconds": stallSeconds,
            "position_seconds": currentTime,
            "resolved_to": next.appHangLabel,
            "route": activeRoute?.description.lowercased() ?? "unknown"
        ]
        SentryBridge.addBreadcrumb(crumb)
    }

    /// The stall a user quits out of never logs "Rebuffered"; this does (#572).
    private func logStuckPlayback(_ step: String, at position: TimeInterval) {
        SentryBridge.log(.warn, "Playback stuck", attributes: [
            "step": step,
            "position_seconds": Int(position),
            "engine_paused": playbackState == .paused,
            "route": activeRoute?.description.lowercased() ?? "unknown",
        ])
    }

    // MARK: - Computed Properties

    var isPlaying: Bool {
        if let ap = aetherPlayer {
            return ap.isPlaying
        }
        return (player?.rate ?? 0) > 0
    }

    /// Log the selection decision to Sentry for debugging DV routing.
    private func addPlaybackSelectionBreadcrumb(reason: String) {
        let videoStreams = metadata.Media?.first?.Part?.first?.Stream?.filter { $0.isVideo } ?? []
        let dvStream = videoStreams.first { ($0.DOVIProfile != nil) || ($0.DOVIPresent == true) }
        let audioStream = metadata.Media?.first?.Part?.first?.Stream?.first(where: { $0.isAudio })
        let breadcrumb = Breadcrumb(level: .info, category: "playback.selection")
        breadcrumb.message = "Playback selection (\(reason))"
        breadcrumb.data = [
            "player": "avplayer",
            "has_dv": metadata.hasDolbyVision,
            "dv_profile": dvStream?.DOVIProfile ?? -1,
            "dv_bl_compat": dvStream?.DOVIBLCompatID ?? -1,
            "video_codec_id": dvStream?.codecID ?? "unknown",
            "video_codec": dvStream?.codec ?? "unknown",
            "audio_codec": audioStream?.codec ?? "unknown",
            "container": metadata.Media?.first?.container ?? "unknown",
            "allow_audio_direct_stream": allowAudioDirectStreamDecision(reason: "selection_breadcrumb")
        ]
        SentrySDK.addBreadcrumb(breadcrumb)
    }

    // MARK: - Playback Controls

    func retryPlayback() async {
        // Reset error state and retry
        serverEndedPlayback = false
        timeline.begin()
        errorMessage = nil
        playbackState = .loading
        hasAttemptedRivuletHLSFallback = false
        directPlayProbeStatus = nil
        hasRetriedWithoutEnrichment = false
        hasRetriedWithoutDolbyVision = false
        isAttemptingRivuletHLSFallback = false

        // Stop existing player before retrying
        stopPlayback()
        resetPreparedStreamContext()
        plexStopDelivery = nil

        await startPlayback()
    }

    func startPlayback() async {
        let stops = stopCount
        await beginCinemaExtrasIfNeeded()
        guard stops == stopCount, !Task.isCancelled else { return }
        offerCinemaSkip()
        // A Skip during the waits below starts the next item, which this start must not touch.
        let generation = itemGeneration
        // Overlaps the metadata fetch; it reads only artwork paths that fetch never writes.
        let seasonPoster = Task { await fetchSeasonPosterIfNeeded() }
        // Fetch detailed metadata if markers or chapters are missing
        let hasMarkers = !(metadata.Marker ?? []).isEmpty
        let hasChapters = !(metadata.Chapter ?? []).isEmpty
        let hasStreamDetails = metadata.Media?.first?.Part?.first?.Stream?.isEmpty == false
        if !hasMarkers || !hasChapters || !hasStreamDetails {
            await fetchMarkersIfNeeded()
        }
        guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { return }
        // Arm the local content filter for this item: reload settings, restore
        // any cached filter list, then refresh it and read the subtitle file.
        // After the fetch above, because both key off the file, the external
        // ids and the subtitle streams that hub items arrive without.
        contentFilter.beginItem(contentFilterItem())
        generatedCueTask?.cancel()
        captionRenderer = ContentFilterManager.CaptionRenderer()
        heardWords = SpokenWordStore()
        // A purged or never-finished speech model downloads again.
        if contentFilter.isEnabled { SpeechModelStore.shared.prepare() }

        // IntroDB backup markers (opt-in). Runs AFTER the Plex fetch above so
        // Plex stays authoritative — the backfill only adds kinds Plex didn't
        // provide. Detached so a slow/dead community DB can't delay start.
        // A provider item's markers come from its provider (in the shim).
        if case .plex = source, UserDefaults.standard.bool(forKey: "useIntroDB") {
            Task { [weak self] in
                await self?.backfillMarkersFromIntroDB()
            }
        }

        // Season/show poster for Now Playing artwork (episodes)
        await seasonPoster.value
        guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { return }

        // Resolve the title logo for the pause screen.
        fetchTitleLogoIfNeeded()

        // Aether is the only VOD engine; ContentRouter.plan() emits the
        // .aether route (or an AVPlayer fallback route) and
        // startAVPlayerPlayback() drives both.
        await startAVPlayerPlayback()
        // A clip that can't start never reaches the state funnel's error path.
        if case .failed = playbackState, generation == itemGeneration { await advanceCinemaExtras() }
    }

    // MARK: - AVPlayer Startup

    private func startAVPlayerPlayback() async {
        let stops = stopCount, generation = itemGeneration
        await ensureStreamURLPrepared()
        guard stops == stopCount, generation == itemGeneration, pendingCinemaAdvanceGeneration != generation,
              !Task.isCancelled else { return }

        guard streamURL != nil else {
            errorMessage = String(localized: "No stream URL available")
            playbackState = .failed(.invalidURL)
            return
        }
        hasAttemptedRivuletHLSFallback = false
        directPlayProbeStatus = nil
        hasRetriedWithoutEnrichment = false
        hasRetriedWithoutDolbyVision = false
        isAttemptingRivuletHLSFallback = false

        addPlaybackSelectionBreadcrumb(reason: "startAVPlayerPlayback")

        do {
            // Aether drives AVDisplayManager.preferredDisplayCriteria
            // itself, synchronously before AVPlayer.replaceCurrentItem, so
            // Rivulet's DisplayCriteriaManager stands down here to avoid
            // two writers fighting over the panel-mode handshake.

            let plan = playbackPlan ?? ContentRouter.plan(for: ContentRoutingContext(
                metadata: metadata,
                serverURL: URL(string: serverURL)!,
                authToken: authToken,
                playbackPolicy: .directPlayFirst,
                transcodeStep: activeStreamPlan.step
            ))
            if case .plex = source, let ratingKey = metadata.ratingKey, !isPlayingCinemaExtra {
                let mediaIndex: Int? = if case .aether = plan.primary { playingMediaServerIndex } else { nil }
                beginPlexPlaybackSession(ratingKey: ratingKey, mediaIndex: mediaIndex)
            }
            try await playbackRouteStart(self, plan, startOffset)
            guard stops == stopCount, generation == itemGeneration, pendingCinemaAdvanceGeneration != generation,
                  !Task.isCancelled else { return }

            if let ap = aetherPlayer {
                // Aether kicks playback through its own internal AVPlayer;
                // Rivulet's `player` is nil on this path. Just call play()
                // on the adapter and let Aether's state machine drive.
                print("[Aether] play() — adapter")
                ap.play()
            } else {
                let itemStatus = player?.currentItem?.status.rawValue ?? -1
                let bufferEmpty = player?.currentItem?.isPlaybackBufferEmpty ?? true
                let bufferFull = player?.currentItem?.isPlaybackBufferFull ?? false
                let likelyKeepUp = player?.currentItem?.isPlaybackLikelyToKeepUp ?? false
                print("[Player] play() — status=\(itemStatus) bufferEmpty=\(bufferEmpty) bufferFull=\(bufferFull) likelyKeepUp=\(likelyKeepUp)")
                player?.play()
            }

            // Index the Plex title for Siri Suggestions after cinema clips have finished.
            if case .plex = source, !isPlayingCinemaExtra {
                let activity = NSUserActivity(activityType: "com.rivulet.playMedia")
                activity.title = metadata.title
                activity.isEligibleForSearch = true
                activity.userInfo = ["ratingKey": metadata.ratingKey ?? ""]
                activity.targetContentIdentifier = "rivulet://play?ratingKey=\(metadata.ratingKey ?? "")"
                self.userActivity = activity
                activity.becomeCurrent()
            }
            if let dur = player?.currentItem?.duration.seconds, dur.isFinite {
                self.duration = dur
            }
            updateTrackLists()
            preloadThumbnails()
            measureLetterboxIfNeeded()
            startControlsHideTimer()
        } catch {
            guard stops == stopCount, generation == itemGeneration,
                  !isCancellationError(error), !Task.isCancelled else { return }
            let technicalError = error.localizedDescription
            // The same error the overlay shows, so a server's reason reaches the user as written.
            let playerError: PlayerError = (error as? PlayerError)
                ?? ServerRefusal(error: error).map { .serverRefused($0.message) }
                ?? .loadFailed(technicalError)
            errorMessage = playerError.userFacingDescription
            playbackState = .failed(playerError)

            // Route through PlaybackDiagnostics so this carries the media
            // fingerprint, the startup timeline, and any earlier primary-route
            // failure. The old inline capture reported the media title but not
            // the codec, and knew nothing about a prior Aether failure.
            diagnostics.step("avplayer_start_failed", detail: technicalError)
            diagnostics.capture(error, event: "avplayer_start_failed", extraTags: [
                "player_type": "avplayer"
            ])
        }
    }

    // MARK: - Rivulet Direct-Play-First Fallback

    /// Build standard direct-play headers for FFmpeg requests.
    private func rivuletDirectPlayHeaders() -> [String: String] {
        // A provider URL carries its own auth; no Plex header may reach it.
        if case .provider = source { return [:] }
        return [
            "X-Plex-Token": authToken,
            "X-Plex-Client-Identifier": PlexAPI.clientIdentifier,
            "X-Plex-Platform": PlexAPI.platform,
            "X-Plex-Device-Name": PlexAPI.playerTitle,
            "X-Plex-Device": PlexAPI.deviceName,
            "X-Plex-Product": PlexAPI.productName
        ]
    }

    /// Build an HLS URL and headers for Rivulet fallback at the requested offset.
    func buildRivuletHLSURL(offset: TimeInterval?) -> (url: URL, headers: [String: String], sessionId: String?)? {
        // Plex transcode only. A provider's transcode is requested from the
        // provider in `attemptRivuletHLSFallback`.
        guard case .plex = source, let ratingKey = metadata.ratingKey else { return nil }
        // Source video codec has no Apple TV decoder (e.g. MPEG-2): the
        // direct-play-shaped URL would hand back the raw file and the
        // local decoder would fail. Flip on forceVideoTranscode so the
        // URL becomes a real transcode request.
        let forceVideoTranscode = ContentRouter.requiresVideoTranscode(metadata: metadata)
        guard let result = PlexNetworkManager.shared.buildHLSDirectPlayURL(
            serverURL: serverURL,
            authToken: authToken,
            ratingKey: ratingKey,
            mediaIndex: playingMediaServerIndex,
            offsetMs: Int((offset ?? 0) * 1000),
            hasHDR: metadata.hasHDR,
            useDolbyVision: metadata.hasDolbyVision,
            forceVideoTranscode: forceVideoTranscode,
            allowAudioDirectStream: allowAudioDirectStreamDecision(reason: "rivulet_hls_fallback_build"),
            step: activeStreamPlan.step ?? fallbackStep,
            clientRendersTextSubtitles: true,
            sessionIdentifier: plexPlaybackSessionIdentifier
        ) else {
            return nil
        }
        let sessionId = URLComponents(url: result.url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "session" })?.value
        return (url: result.url, headers: result.headers, sessionId: sessionId)
    }

    private func classifyDirectPlayFailure(_ error: Error) -> DirectPlayFailureKind {
        if let playerError = error as? PlayerError {
            switch playerError {
            case .codecUnsupported:
                return .unsupportedCodec
            case .networkError, .serverUnreachable:
                return .network
            case .loadFailed(let message):
                let lower = message.lowercased()
                if lower.contains("unsupported codec") { return .unsupportedCodec }
                if lower.contains("open input") || lower.contains("stream info") ||
                    lower.contains("no codec parameters") || lower.contains("invalid stream") {
                    return .demuxInit
                }
                if lower.contains("formatdescription") || lower.contains("samplebuffer") ||
                    lower.contains("decoder") || lower.contains("decode") {
                    return .decodeInit
                }
                return .runtimeFatal
            case .invalidURL:
                return .demuxInit
            case .unknown, .serverTerminated, .serverRefused, .serverCouldNotPrepare:
                return .unknown
            case .engineFailure(let kind, _):
                // The engine already classified this. Everything below is the
                // guess we make when nobody did.
                return DirectPlayFailureKind(engineKind: kind)
            }
        }

        let lower = error.localizedDescription.lowercased()
        if lower.contains("network") || lower.contains("timed out") || lower.contains("connection") {
            return .network
        }
        if lower.contains("unsupported codec") {
            return .unsupportedCodec
        }
        return .unknown
    }

    func planHasHLSFallback(_ plan: PlaybackPlan?) -> Bool {
        guard let plan else { return false }
        return plan.fallbacks.contains { route in
            if case .hls = route { return true }
            return false
        }
    }

    /// Reloads a refused Dolby Vision copy as its HDR10, SDR or HLG base, which profile 5 lacks.
    /// Ahead of the plain URL, whose I-frame variant AVPlayer plays as a black picture.
    /// Returns true when it took over. Once per title.
    private func retryWithoutDolbyVision() -> Bool {
        guard case .plex = source, case .hls = activeRoute, metadata.hasDolbyVision,
              metadata.primaryVideoStream?.DOVIProfile != 5, !hasRetriedWithoutDolbyVision, let url = streamURL else { return false }
        hasRetriedWithoutDolbyVision = true
        let stops = stopCount, generation = itemGeneration, resumeTime = playheadForReload
        updatePlaybackState(.loading)
        Task {
            let relay = await HLSTrustRelay.start(for: url, hidesDolbyVision: true)
            guard stops == stopCount, generation == itemGeneration, streamURL == url else { return }
            diagnostics.step("hls_retry_base_layer", detail: relay == nil ? "relay failed to start" : nil)
            // Without a relay this is the plain reload, which can still play.
            if let relay { hlsRelay = relay }
            do {
                try reloadAVPlayer(url: url, allowEnrichment: relay != nil, at: resumeTime)
            } catch {
                updatePlaybackState(.failed(.loadFailed(error.localizedDescription)))
            }
        }
        return true
    }

    /// Rebuild the current item on the plain URL after an enriched HLS asset
    /// failed. Returns true when it took over, so the caller stops.
    ///
    /// At most once per session, and only while the enricher is the active asset.
    func retryWithoutEnrichment() -> Bool {
        guard let enricher = hlsManifestEnricher, !hasRetriedWithoutEnrichment else { return false }
        guard let url = streamURL else { return false }
        hasRetriedWithoutEnrichment = true

        diagnostics.step(
            "hls_enricher_retry_plain",
            detail: enricher.lastFailure ?? "item failed with enriched asset active"
        )
        do {
            try reloadAVPlayer(url: url, allowEnrichment: false, at: playheadForReload)
            return true
        } catch {
            // Nothing recoverable left; fall through to the normal failure path.
            hlsManifestEnricher = nil
            return false
        }
    }

    /// A new item starts at 0 and the playlist covers the whole title, so seek back.
    private func reloadAVPlayer(url: URL, allowEnrichment: Bool, at time: TimeInterval) throws {
        try loadAVPlayer(url: url, headers: streamHeaders, allowEnrichment: allowEnrichment, initialTime: time)
        if time > 0 { player?.seek(to: CMTime(seconds: time, preferredTimescale: 600)) }
        player?.play()
    }

    private func shouldAttemptRivuletFallbackOnItemFailure() -> Bool {
        guard planHasHLSFallback(playbackPlan) else { return false }
        guard !hasAttemptedRivuletHLSFallback, !isAttemptingRivuletHLSFallback else { return false }
        guard let current = streamURL else { return false }
        if let fallback = rivuletFallbackURL, current == fallback {
            return false
        }
        return true
    }

    /// Wait for AVPlayerItem status to leave `.unknown` during startup.
    /// Returns true when ready, false on timeout/failed/missing item.
    private func waitForCurrentItemReady(timeout: TimeInterval) async -> Bool {
        guard let item = player?.currentItem else {
            print("[Player] waitReady: no currentItem")
            return false
        }

        // Already ready
        if item.status == .readyToPlay { return true }
        if item.status == .failed { return false }

        // Use KVO continuation — wakes immediately when status changes, no polling
        return await withCheckedContinuation { continuation in
            var observation: NSKeyValueObservation?
            var timeoutTask: Task<Void, Never>?
            var resumed = false
            let lock = NSLock()

            func resume(with value: Bool) {
                lock.lock()
                guard !resumed else { lock.unlock(); return }
                resumed = true
                lock.unlock()
                observation?.invalidate()
                timeoutTask?.cancel()
                continuation.resume(returning: value)
            }

            observation = item.observe(\.status, options: [.new]) { item, _ in
                switch item.status {
                case .readyToPlay:
                    print("[Player] waitReady: readyToPlay")
                    resume(with: true)
                case .failed:
                    print("[Player] waitReady: FAILED — \(item.error?.localizedDescription ?? "unknown")")
                    resume(with: false)
                default:
                    break
                }
            }

            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let s = item.status.rawValue
                print("[Player] waitReady: TIMEOUT after \(Int(timeout))s — status=\(s) bufEmpty=\(item.isPlaybackBufferEmpty) keepUp=\(item.isPlaybackLikelyToKeepUp)")
                resume(with: false)
            }
        }
    }

    /// Load content using the appropriate path from the playback plan.
    ///
    /// Two paths:
    /// 1. **Aether** — the engine demuxes the direct-play URL itself
    /// 2. **Plex HLS** — AVPlayer opens the Plex transcode URL (primary
    ///    when no direct-play URL exists; fallback after an Aether failure)
    private func startWithFallback(plan: PlaybackPlan, startTime: TimeInterval?) async throws {
        let stops = stopCount, generation = itemGeneration
        activeRoute = plan.primary
        stallTracker.noteSeekOrLoad(at: Date())
        defer { stallTracker.noteSeekOrLoad(at: Date()) }
        switch plan.primary {
        case .hls:
            // Up Next can move a session from the file to a transcode.
            releaseAetherPlayer()
            if streamURL == nil, let builtHLS = buildRivuletHLSURL(offset: startTime) {
                streamURL = builtHLS.url
                streamHeaders = builtHLS.headers
                plexSessionId = builtHLS.sessionId
            }
            guard let hlsURL = streamURL else {
                throw PlayerError.loadFailed("Unable to build HLS URL")
            }

            // Overlaps the wait for the transcode to start.
            let chapterImages = Task { await loadChapterThumbnailsForHLS() }
            let transcodeReady = await waitForHLSTranscodeReady(url: hlsURL, headers: streamHeaders)
            guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { throw CancellationError() }
            if !transcodeReady, canPlayOriginalAfterTranscodeFailure {
                chapterImages.cancel()
                try await playOriginalAfterTranscodeFailure(
                    reason: "start", at: startTime ?? 0, tracks: transcodeTrackIDs ?? startingTrackSelection)
                return
            }
            if !transcodeReady {
                // HLS as the PRIMARY route (no direct-play URL existed), not a
                // fallback. Tagged separately from `fallback_preflight_failed`
                // so the two don't grind together in one Sentry issue: this one
                // means the server is slow, that one means Aether ALSO broke.
                let error = hlsStartFailure()
                diagnostics.step("hls_primary_preflight_failed")
                diagnostics.capture(error, event: "primary_preflight_failed", extraTags: [
                    "player_type": "avplayer"
                ])
                throw error
            }

            await chapterImages.value
            await prepareDisplay()
            guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { throw CancellationError() }
            try loadAVPlayer(url: hlsURL, headers: streamHeaders, initialTime: startTime)

            if let startTime, startTime > 0 {
                await player?.seek(to: CMTime(seconds: startTime, preferredTimescale: 600))
            }

        case .aether(let url, let headers):
            // False once the item's one switch is spent, so the file's own error is what surfaces.
            let canFallBack = planHasHLSFallback(plan) && !hasSwitchedRoute && !isStacked
            let aetherURL = plexSessionTagged(streamURL ?? url)
            let aetherHeaders = streamHeaders.isEmpty ? (headers ?? rivuletDirectPlayHeaders()) : streamHeaders
            // And from a transcode back to the file.
            releaseAVPlayer()
            do {
                let ap = aetherPlayer ?? AetherPlayer()
                aetherPlayer = ap
                ap.playbackRate = playbackSpeed
                // A load drops the engine's selection; the unseen read is chosen again from its tracks.
                aetherSubtitleModel.update(cues: [])
                silentSubtitleTrackId = nil
                aetherLoadReturned = false
                aetherLoadFallsBack = canFallBack && !isPlayingCinemaExtra
                bindAetherPublishers(ap)
                // Feed title/artwork/description to Aether's internal AVPlayerItem
                // (it makes its own item, so our native-path externalMetadata never
                // reaches it). Set before load so Aether stashes + replays it.
                ap.setExternalMetadata(buildExternalMetadata())
                // Raced against a deadline (#245): a load that never returns never
                // throws, so without one the HLS fallback never fires.
                try await runAetherLoadWithDeadline(
                    ap,
                    url: aetherURL,
                    headers: aetherHeaders,
                    startTime: startTime,
                    yieldsToRefusal: canFallBack
                )
                guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else {
                    // Leave a reused player running only when a newer item owns it and playback has not stopped.
                    if stops != stopCount || generation == itemGeneration || aetherPlayer !== ap {
                        ap.stop()
                    }
                    throw CancellationError()
                }
                aetherLoadReturned = true
                // Held back while loading; a load that returns failed anyway still says so.
                if case .failed = ap.playbackState { updatePlaybackState(ap.playbackState) }
                // An item with no subtitles publishes nothing to replace the last item's list.
                if ap.subtitleTracks.isEmpty { subtitleTracks = [] }
                // Adopts the engine's own selection, then starts the unseen read if there is none.
                updateTrackLists()
                preferRealSubtitlesOverGenerated()
                fallBackToGeneratedSubtitles()
            } catch {
                // Cancellation is not a failure: return, since a rethrow fires a
                // second failure event. The deadline error is not a cancellation
                // and must get past this guard to reach the fallback.
                if stops != stopCount || generation != itemGeneration || isCancellationError(error) || Task.isCancelled { return }
                // The server's own rule, not a fault: no failure to record or probe.
                if error is DirectPlayRefusedError {
                    try await attemptRivuletHLSFallback(
                        resumeTime: startTime ?? 0, reason: "direct_play_refused", failureKind: .network)
                    return
                }
                let kind = classifyDirectPlayFailure(error)
                // Record the original Aether failure first, so a failed fallback
                // cannot hide it (RIVULET-19).
                diagnostics.recordPrimaryFailure(
                    error,
                    kind: kind,
                    route: "aether",
                    engineKind: (error as? PlayerError)?.engineKind,
                    engineUnderlying: aetherPlayer?.lastEngineErrorUnderlying,
                    engineLogTail: aetherPlayer?.engineLogTailLines ?? []
                )
                // Not awaited: nothing may delay the HLS fallback.
                probeStreamBodyForDiagnostics(
                    url: aetherURL,
                    headers: aetherHeaders,
                    error: error,
                    kind: kind
                )
                guard canFallBack else { throw error }
                // Separate reasons so a hang (#245) and a thrown error stay separate issues.
                let reason = error is AetherLoadTimeoutPolicy.TimedOut
                    ? AetherLoadTimeoutPolicy.fallbackReason
                    : "aether_startup_load_failed"
                try await attemptRivuletHLSFallback(
                    resumeTime: startTime ?? 0,
                    reason: reason,
                    failureKind: kind
                )
                return
            }
            // Video-only: the engine has no way to carry this audio, and the server does (#464).
            if aetherPlayer?.audioIsDropped == true, canFallBack {
                try await attemptRivuletHLSFallback(
                    resumeTime: startTime ?? 0,
                    reason: "aether_audio_dropped",
                    failureKind: .unsupportedCodec
                )
            }
        }
    }

    /// Run `AetherPlayer.load` with a deadline, throwing
    /// `AetherLoadTimeoutPolicy.TimedOut` if the engine does not return in time.
    ///
    /// The task group reaps the losing child before returning. Engine teardown on
    /// timeout is left to `attemptRivuletHLSFallback`.
    private func runAetherLoadWithDeadline(
        _ ap: AetherPlayer,
        url: URL,
        headers: [String: String],
        startTime: TimeInterval?,
        yieldsToRefusal: Bool
    ) async throws {
        let deadline = AetherLoadTimeoutPolicy.startupLoadDeadline
        let hints = aetherSubtitleLanguageHintsByStreamIndex()
        let audioLanguages = aetherPreferredAudioLanguages()
        // The track `applyAudioPreference` will pick, so the engine opens on it instead of
        // switching to it mid-load (see AetherPlayer.loadFile).
        let audioStreamIndex = TrackIntentResolver.audioStreamIndex(
            ofPlexStream: startingTrackSelection.audio, in: metadata.Media?.first?.Part?.first?.Stream ?? [])
        let subtitleLanguages = aetherPreferredSubtitleLanguages()
        let externalSubtitles = aetherExternalSubtitles()
        let stackedParts = stackedParts()

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                try await ap.load(
                    url: url,
                    headers: headers,
                    startTime: startTime,
                    subtitleLanguageHintsByStreamIndex: hints,
                    preferredAudioLanguages: audioLanguages,
                    audioStreamIndex: audioStreamIndex,
                    preferredSubtitleLanguages: subtitleLanguages,
                    externalSubtitles: externalSubtitles,
                    stackedParts: stackedParts
                )
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
                // Reached only when the load is still in flight.
                DiagLog.error(.playback, "Aether load exceeded \(Int(deadline))s deadline, falling back to HLS")
                throw AetherLoadTimeoutPolicy.TimedOut(seconds: deadline)
            }
            if yieldsToRefusal {
                // ponytail: polls the flag; a continuation would need its own cancellation handling.
                group.addTask { @MainActor [weak self] in
                    while self?.directPlayRefused == false {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    throw DirectPlayRefusedError()
                }
            }

            do {
                // Waits for the first child to finish.
                try await group.next()
            } catch {
                group.cancelAll()
                throw error
            }
            group.cancelAll()
        }
    }

    /// The file URL naming this play's session, which the timeline keeps alive (`PlexPlaySessionURL`).
    private func plexSessionTagged(_ url: URL) -> URL {
        guard case .plex = source, !isPlayingCinemaExtra else { return url }
        return PlexPlaySessionURL.tag(url, session: plexPlaybackSessionIdentifier)
    }

    /// True when Plex stacks the playing version from several files (#399).
    /// Only the Aether route plays those through; a transcode would play the first file.
    private var isStacked: Bool {
        if case .provider(let playback) = source { return playback.stack != nil }
        guard case .plex = source else { return false }
        return (metadata.Media?.first?.Part?.count ?? 0) > 1
    }

    /// Every file of a stacked version with its sidecars, nil for one file.
    private func stackedParts() -> StackedParts<AetherPlayer.PartFile>? {
        if case .provider(let playback) = source, let stack = playback.stack {
            return stack.mapFiles { file in
                AetherPlayer.PartFile(url: file.url, externalSubtitles: file.sidecars.map {
                    AetherPlayer.SidecarSubtitle(
                        url: $0.url, name: $0.name, language: $0.language, isForced: $0.isForced,
                        isHearingImpaired: $0.isHearingImpaired, isDefault: $0.isDefault, formatHint: $0.formatHint)
                })
            }
        }
        guard isStacked, let parts = metadata.Media?.first?.Part, let base = URL(string: serverURL) else { return nil }
        var files: [(file: AetherPlayer.PartFile, duration: TimeInterval?)] = []
        for part in parts {
            guard let key = part.key,
                  let url = ContentRouter.directPlayURL(partKey: key, serverURL: base, authToken: authToken) else { return nil }
            files.append((AetherPlayer.PartFile(url: plexSessionTagged(url), externalSubtitles: aetherExternalSubtitles(in: part)),
                          part.duration.map { TimeInterval($0) / 1000 }))
        }
        return StackedParts(files)
    }

    /// External (sidecar) subtitle streams, registered with the engine at load.
    /// Order matches metadata stream order, which `TrackMerge` pairs on.
    func aetherExternalSubtitles(in part: PlexPart? = nil) -> [AetherPlayer.SidecarSubtitle] {
        // A provider's sidecars are its external tracks, in source order (the
        // order the shim's subtitle streams carry, which TrackMerge pairs on).
        // Their URLs are absolute and carry the provider's own auth.
        if case .provider(let playback) = source {
            return playback.stream.source.subtitleTracks.filter { !$0.isEmbedded }.compactMap { track in
                guard let url = track.externalURL else { return nil }
                return AetherPlayer.SidecarSubtitle(
                    url: url,
                    name: track.extendedTitle ?? track.title,
                    language: track.language,
                    isForced: track.isForced,
                    isHearingImpaired: track.isHearingImpaired,
                    isDefault: track.isDefault,
                    formatHint: track.codec
                )
            }
        }
        guard let streams = (part ?? metadata.Media?.first?.Part?.first)?.Stream else { return [] }
        return streams.filter { $0.isSubtitle && $0.key != nil }.compactMap { stream in
            guard let key = stream.key,
                  let url = PlexSidecarURL.url(serverURL: serverURL, key: key, token: authToken, codec: stream.codec)
            else { return nil }
            return AetherPlayer.SidecarSubtitle(
                url: url,
                name: stream.displayTitle ?? stream.extendedDisplayTitle,
                language: stream.languageCode ?? stream.language,
                isForced: stream.forced ?? false,
                isHearingImpaired: stream.hearingImpaired ?? false,
                isDefault: stream.default ?? false,
                formatHint: stream.codec
            )
        }
    }

    private func aetherSubtitleLanguageHintsByStreamIndex() -> [Int: String] {
        guard let streams = metadata.Media?.first?.Part?.first?.Stream else { return [:] }

        var hints: [Int: String] = [:]
        for stream in streams where stream.isSubtitle {
            guard let index = stream.index else { continue }
            let language = [stream.languageTag, stream.languageCode, stream.language]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty })
            if let language {
                hints[index] = language
            }
        }
        return hints
    }

    private func aetherPreferredAudioLanguages() -> [String] {
        var languages: [String] = []

        if let id = carriedAudioTrackId,
           let track = plexAudioTracksFromMetadata().first(where: { $0.id == id }) {
            languages.append(contentsOf: languageCandidates(for: track))
        }

        if let id = plexChosenAudioStreamId,
           let track = plexAudioTracksFromMetadata().first(where: { $0.id == id }) {
            languages.append(contentsOf: languageCandidates(for: track))
        }

        let audioIntent = TrackIntentStore.effectiveAudioIntent
        if audioIntent.language != TrackLanguage.original {
            languages.append(audioIntent.language)
        } else if let main = TrackIntentResolver.resolveAudio(intent: audioIntent, in: plexAudioTracksFromMetadata()) {
            languages.append(contentsOf: languageCandidates(for: main))
        }

        if let selected = plexAudioTracksFromMetadata().first(where: { $0.isDefault }) {
            languages.append(contentsOf: languageCandidates(for: selected))
        }

        return uniqueNonEmpty(languages)
    }

    private func aetherPreferredSubtitleLanguages() -> [String] {
        var languages: [String] = []

        switch carriedSubtitleSelection {
        case .track(let id):
            if let track = plexSubtitleTracksFromMetadata().first(where: { $0.id == id }) {
                languages.append(contentsOf: languageCandidates(for: track))
            }
        case .off:
            return []
        case .auto:
            break
        }

        switch TrackIntentStore.effectiveSubtitleIntent {
        case let .track(language, _, _, _) where !language.isEmpty:
            languages.append(language)
        case .off:
            break
        case .foreignAudio:
            let audio = TrackIntentResolver.resolveAudio(intent: TrackIntentStore.effectiveAudioIntent,
                                                         in: plexAudioTracksFromMetadata())
            if let track = TrackIntentResolver.resolveSubtitle(
                intent: TrackIntentStore.effectiveSubtitleIntent, in: plexSubtitleTracksFromMetadata(),
                audioLanguage: audio?.languageCode ?? audio?.language) {
                languages.append(contentsOf: languageCandidates(for: track))
            }
        case .track:
            // An intent with no usable language: fall back to the file's
            // forced/default subtitle stream.
            if let selected = plexSubtitleTracksFromMetadata()
                .first(where: { $0.isForced || $0.isDefault }) {
                languages.append(contentsOf: languageCandidates(for: selected))
            }
        }

        return uniqueNonEmpty(languages)
    }

    private func languageCandidates(for track: MediaTrack) -> [String] {
        [track.languageCode, track.language]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func uniqueNonEmpty(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    /// Subscribe to Aether's player surface so the view model's
    /// universal state (playbackState, currentTime, errors) mirrors the
    /// engine. Called whenever a fresh AetherPlayer is created in
    /// startWithFallback.
    private func bindAetherPublishers(_ player: AetherPlayer) {
        // Same instance on a next-episode swap, so drop the previous bind
        // before adding this one.
        aetherCancellables.removeAll()
        player.playbackStatePublisher
            // Binding precedes load; the replay still belongs to the outgoing item.
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                if case .failed = state, self.canFallBackToTranscodeAfterOriginalFailure {
                    self.recoverFromOriginalFailure(reason: "aether_runtime_failure")
                    return
                }
                // The load's catch falls back to the transcode: no error screen (and Try Again) over it.
                if case .failed = state, !self.aetherLoadReturned, self.aetherLoadFallsBack { return }
                if (state == .playing || state == .loading), player.isBuffering {
                    self.updatePlaybackState(.buffering)
                } else {
                    self.updatePlaybackState(state)
                }
                // Load the Up Next panel list once playback starts. The aether
                // route never publishes a backing AVPlayer, so this can't hang
                // off `$currentAVPlayer` (that path serves the hls route only).
                // Driven off `.playing` — the decode-backend-independent signal.
                if state == .playing, !self.upNextEpisodesLoaded {
                    self.upNextEpisodesLoaded = true
                    Task { await self.loadUpNextEpisodes() }
                }
            }
            .store(in: &aetherCancellables)

        // Ids are monotonic per engine instance, so a fresh player starts over.
        seekHold = SeekHoldLogic()
        inFlightRelativeSeekTarget = nil
        seekGeneration += 1
        player.seekEvents
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self else { return }
                if let time = self.seekHold.apply(event) {
                    self.currentTime = time
                }
            }
            .store(in: &aetherCancellables)

        player.timePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in self?.updateAetherTime(time) }
            .store(in: &aetherCancellables)

        bindAetherDuration(player.durationPublisher)

        player.errorPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] err in
                self?.errorMessage = err.userFacingDescription
            }
            .store(in: &aetherCancellables)

        // Subtitle overlay feed: Aether decodes cues (text and PGS/DVB
        // bitmap) and publishes them; the host renders via
        // CaptionOverlayView driven by this model. sourceTime shares
        // the engine clock tick so cue lookup can't drift from playback.
        // A reused player replays the last item's cues on subscribe.
        player.$subtitleCues
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                self.engineCues = cues
                if !self.showsGeneratedSubtitles { self.aetherSubtitleModel.update(cues: cues) }
            }
            .store(in: &aetherCancellables)

        player.$assTrack
            .receive(on: DispatchQueue.main)
            .sink { [weak self] track in self?.assTrack = track }
            .store(in: &aetherCancellables)

        // Mirrored onto the view model because AetherPlayer is not an
        // ObservableObject: a SwiftUI view reading `aetherPlayer.videoSize`
        // directly would never re-render, since `$aetherPlayer` only fires
        // when the PLAYER changes, not its properties.
        player.$videoSize
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in
                self?.videoSize = size
            }
            .store(in: &aetherCancellables)

        player.$sourceTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in
                self?.aetherSubtitleModel.sourceTime = t
            }
            .store(in: &aetherCancellables)

        // Up Next early resolve. The playhead must know the next episode
        // BEFORE the credits marker so the overlay can present without a
        // fetch stall. Guarded to run once per episode; the publisher
        // re-emits on every Aether AVPlayer swap.
        player.$currentAVPlayer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] avp in
                guard let self, avp != nil else { return }  // hls route (AVPlayer-backed) only
                Task { await self.resolveNextEpisodeEarlyIfNeeded() }
            }
            .store(in: &aetherCancellables)

        // Engine track lists. Both funnel through updateTrackLists(), which
        // merges them with Plex's streams into ONE list per type (engine index
        // as the id, Plex's forced/SDH/commentary labels folded on). Either
        // side can arrive first, so the merge re-runs on each.
        // A reused player replays the outgoing item's value; the load publishes this item's.
        player.$audioTracks
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                guard let self, !tracks.isEmpty else { return }
                self.updateTrackLists()
            }
            .store(in: &aetherCancellables)

        player.$subtitleTracks
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                guard let self, !tracks.isEmpty else { return }
                self.updateTrackLists()
            }
            .store(in: &aetherCancellables)

        player.$activeAudioTrackId
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in
                guard let self, let id else { return }
                self.currentAudioTrackId = id
            }
            .store(in: &aetherCancellables)

        player.$activeSubtitleTrackId
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in
                // Ignore engine nil: the engine clears it transiently while it
                // rebuilds the pipeline. A user turn-off does not come through here.
                // A track read unseen for the content filter is not the user's pick.
                guard let self, let id, self.silentSubtitleTrackId == nil else { return }
                // Not a pick the host holds: generated subtitles' cues, or a fresh
                // item's default after a reload. Undone, not adopted (#900).
                guard Self.adoptsEngineSubtitle(hostSelection: self.currentSubtitleTrackId,
                                                silentReadingActive: self.silentSubtitleTrackId != nil,
                                                showsGenerated: self.showsGeneratedSubtitles) else {
                    self.aetherPlayer?.selectSubtitleTrack(id: nil)
                    return
                }
                // Track ids ARE engine indices on this route (see TrackMerge) —
                // the engine's active index needs no translation.
                if id != self.currentSubtitleTrackId { self.noteCaptions("the engine reports a subtitle track active; taking it") }
                self.currentSubtitleTrackId = id
            }
            .store(in: &aetherCancellables)

        player.$isBuffering
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] buffering in
                guard let self, let player else { return }
                self.handleAetherBufferingChanged(buffering, player: player)
            }
            .store(in: &aetherCancellables)
    }

    func updateAetherTime(_ time: TimeInterval) {
        // Ignore pre-landing ticks so markers and the rail follow the accepted seek.
        guard !isSwappingItem, !seekHold.isHolding, !isReloadingStream, playbackState != .loading else { return }
        currentTime = time
        checkMarkers(at: time)
        tickReplayWindow(at: time)
        applyContentFilter(at: time)
    }

    func bindAetherDuration(_ publisher: AnyPublisher<TimeInterval, Never>) {
        publisher
            // Binding precedes load; a reused engine initially replays the outgoing item's duration.
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] duration in
                guard let self, duration.isFinite, duration > 0 else { return }
                let known = self.duration > 0
                self.duration = duration
                // An item whose metadata had no duration could not be measured at its start.
                if !known, self.isPlaying { self.measureLetterboxIfNeeded() }
            }
            .store(in: &aetherCancellables)
    }

    // MARK: - AVPlayer Creation

    /// Create an AVPlayer for a URL (direct play or HLS).
    /// - Parameter allowEnrichment: false skips `HLSManifestEnricher` and loads the
    ///   plain URL. A failure in the enricher's custom-scheme asset kills the whole
    ///   session (RIVULET-62), so `retryWithoutEnrichment` trades the labels for playback.
    func loadAVPlayer(url: URL, headers: [String: String]?, allowEnrichment: Bool = true,
                      initialTime: TimeInterval? = nil) throws {
        // A preflight of this exact URL already holds its master playlist; hand
        // it to the enricher instead of letting it refetch (RIVULET-6F, RIVULET-6G).
        let preflight = preflightMaster?.url == url ? preflightMaster : nil
        let url = avPlayerURL(url)
        // Under the relay's address when there is one, or the enricher would not know it.
        let preflightedMaster = preflight.map { PreflightedMaster(url: url, content: $0.content, contentType: $0.contentType) }
        teardownAVPlayerObservers()
        player?.pause()
        hlsManifestEnricher = nil

        let asset: AVURLAsset

        // For HLS URLs, use the manifest enricher to inject audio/subtitle track labels.
        // The enricher intercepts ONLY the master playlist (custom scheme), patches it,
        // and rewrites all sub-URLs to absolute HTTP so AVPlayer fetches them directly.
        // Plex only: the enricher is tuned to the PMS manifest and labels
        // tracks from Plex metadata, which a provider transcode need not match.
        if allowEnrichment,
           case .plex = source,
           url.path.contains("start.m3u8") || url.pathExtension == "m3u8",
           let headers = headers {
            let enricher = HLSManifestEnricher(metadata: metadata, headers: headers, originalURL: url,
                                               preflightedMaster: preflightedMaster,
                                               hidesDolbyVision: hlsRelay?.hidesDolbyVision == true)
            if let enrichedURL = enricher.enrichedURL(from: url) {
                hlsManifestEnricher = enricher
                asset = AVURLAsset(url: enrichedURL)
                asset.resourceLoader.setDelegate(enricher, queue: DispatchQueue(label: "com.rivulet.hls-enricher"))
            } else {
                var options: [String: Any] = [:]
                options["AVURLAssetHTTPHeaderFieldsKey"] = headers
                asset = AVURLAsset(url: url, options: options)
            }
        } else {
            var options: [String: Any] = [:]
            if let headers = headers, !headers.isEmpty {
                options["AVURLAssetHTTPHeaderFieldsKey"] = headers
            }
            asset = AVURLAsset(url: url, options: options)
        }

        let item = AVPlayerItem(asset: asset)
        if let initialTime { currentTime = initialTime }

        // Feed metadata to AVPlayerViewController (info panel + Now Playing)
        item.externalMetadata = buildExternalMetadata()
        if let markers = buildNavigationMarkers() {
            item.navigationMarkerGroups = markers
        }

        if let existing = player {
            existing.replaceCurrentItem(with: item)
        } else {
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.defaultRate = playbackSpeed
            player = newPlayer
            _playerForCleanup = newPlayer
        }

        setupAVPlayerObservers()
        updatePlaybackState(.loading)
        watchTranscodeStart(of: item)
    }

    /// A Plex transcode that has not played by the deadline: log why and say so (#677).
    private func watchTranscodeStart(of item: AVPlayerItem) {
        transcodeStartWatch?.cancel()
        avItemHasPlayed = false
        guard case .plex = source, let sessionId = plexSessionId else { return }
        let serverURL = serverURL, authToken = authToken
        transcodeStartWatch = Task { @MainActor [weak self] in
            try? await Task.sleep(for: TranscodeStartWatch.deadline)
            guard let self, !Task.isCancelled, let player = self.player, player.currentItem === item,
                  item.status != .failed else { return }
            let state = await TranscodeStartWatch.describe(item, player: player)
            guard !Task.isCancelled, self.player?.currentItem === item else { return }
            guard !self.avItemHasPlayed, player.timeControlStatus != .paused else {
                DiagLog.notice(.playback, "Transcode at \(TranscodeStartWatch.deadline.components.seconds) s: \(state)")
                return
            }
            let notice = await TranscodeStartWatch.report(
                serverURL: serverURL, authToken: authToken, sessionId: sessionId, playerState: state)
            guard !Task.isCancelled, self.player?.currentItem === item else { return }
            self.showCompatibilityNotice(notice, for: 10)
        }
    }

    // MARK: - AVPlayerItem Metadata

    /// Build external metadata for AVPlayerViewController info panel and Now Playing.
    private func buildExternalMetadata() -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []

        // Title
        let displayTitle: String
        if metadata.type == "episode" {
            let seasonNum = metadata.parentIndex ?? 0
            let episodeNum = metadata.index ?? 0
            let epTitle = metadata.title ?? ""
            displayTitle = String(localized: "S\(seasonNum) E\(episodeNum) · \(epTitle)")
        } else {
            displayTitle = metadata.title ?? ""
        }
        items.append(makeMetadataItem(.commonIdentifierTitle, value: displayTitle))

        // Show name (for episodes)
        if metadata.type == "episode", let showName = metadata.grandparentTitle {
            items.append(makeMetadataItem(
                .iTunesMetadataTrackSubTitle,
                value: showName
            ))
        }

        // Description
        if let summary = metadata.summary {
            items.append(makeMetadataItem(.commonIdentifierDescription, value: summary))
        }

        // Genre
        if let genres = metadata.Genre, !genres.isEmpty {
            let genreString = genres.compactMap(\.tag).joined(separator: ", ")
            if !genreString.isEmpty {
                items.append(makeMetadataItem(.quickTimeMetadataGenre, value: genreString))
            }
        }

        // Content rating
        if let rating = metadata.displayContentRating {
            items.append(makeMetadataItem(
                .iTunesMetadataContentRating,
                value: rating
            ))
        }

        // Year. commonIdentifierCreationDate is a DATE-typed key; passing a
        // bare "2025" string makes AVKit misparse it (it rendered a wrong
        // year, e.g. 2042). Hand it a real Date (Jan 1 of the year).
        if let year = metadata.year {
            var comps = DateComponents()
            comps.year = year
            comps.month = 1
            comps.day = 1
            if let date = Calendar(identifier: .gregorian).date(from: comps) {
                items.append(makeMetadataItem(.commonIdentifierCreationDate, value: date as NSDate))
            }
        }

        // Artwork — for episodes use season/show poster, for movies use poster/backdrop
        if let image = nowPlayingArtwork(),
           let jpegData = image.jpegData(compressionQuality: 0.85) {
            items.append(makeMetadataItem(.commonIdentifierArtwork, value: jpegData))
        }

        // Audio format description — helps AVPlayerViewController label the audio track
        let audioDesc = buildAudioDescription()
        if !audioDesc.isEmpty {
            items.append(makeMetadataItem(
                .quickTimeMetadataInformation,
                value: audioDesc
            ))
        }

        return items
    }

    /// Select the best artwork image for Now Playing.
    /// Episodes: season poster → show poster → episode thumb → backdrop
    /// Movies: poster (thumb) → backdrop
    private func nowPlayingArtwork() -> UIImage? {
        if metadata.type == "episode" || isLaterQueueItem {
            // Prefer season/show poster over episode screenshot for Now Playing
            if let poster = seasonPosterImage { return poster }
        }
        // The loading images are the first playlist entry's.
        return isLaterQueueItem ? nil : loadingThumbImage ?? loadingArtImage
    }

    /// A playlist item after the first: the swap replaced it, the loading images stayed.
    private var isLaterQueueItem: Bool { playQueue != nil && itemGeneration > 0 }

    /// Fetch the season or show poster for episode Now Playing artwork.
    /// Called before building external metadata so the image is ready.
    private func fetchSeasonPosterIfNeeded() async {
        let isEpisode = metadata.type == "episode"
        guard isEpisode || isLaterQueueItem else { return }
        // Never show the outgoing playlist item's poster.
        if isLaterQueueItem { seasonPosterImage = nil }

        // Try season poster first, then show poster; a later playlist movie uses its own
        let posterURL = artworkURL(
            plex: { plexImageURL(isEpisode ? metadata.parentThumb ?? metadata.grandparentThumb : metadata.thumb) },
            provider: { isEpisode ? $0.item.parentArtwork?.poster ?? $0.item.grandparentArtwork?.poster
                : $0.item.artwork.poster }
        )
        guard let url = posterURL else { return }

        // The app's image session trusts raw-IP Plex servers; URLSession.shared does not.
        let generation = itemGeneration
        guard let image = await ImageCacheManager.shared.image(for: url),
              generation == itemGeneration else { return }
        seasonPosterImage = image
    }

    /// Resolve the title logo for the pause screen:
    /// prefer the Plex-provided clearLogo image (same precedence as the
    /// home hero and media detail chrome), falling back to TMDB's images
    /// API via `TMDBLogoCache` when Plex doesn't carry one. Cancels any
    /// in-flight resolve from a previous item so an episode swap can't
    /// stomp the new item's result with a stale one.
    private func fetchTitleLogoIfNeeded() {
        titleLogoResolveTask?.cancel()
        titleLogoImage = nil

        if let url = artworkURL(
            plex: { plexImageURL(metadata.clearLogoPath) },
            provider: { $0.item.artwork.logo ?? $0.item.grandparentArtwork?.logo }
        ) {
            titleLogoResolveTask = Task { [weak self] in
                guard let image = await ImageCacheManager.shared.image(for: url) else { return }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, !Task.isCancelled else { return }
                    self.titleLogoImage = image
                }
            }
            return
        }

        // TMDB-mapped items (or episodes, which carry no logo of their own —
        // fall back to the parent show's tmdbId) resolve via the shared cache.
        // A provider episode's own ids are the episode's, so it asks for its show's.
        let providerEpisode = providerEpisode
        let knownTmdbID = providerEpisode == nil
            ? metadata.tmdbId ?? metadata.parentShowTmdbId ?? metadata.showTmdbId
            : nil
        guard providerEpisode != nil || knownTmdbID != nil else { return }
        let type: TMDBMediaType = metadata.type == "movie" ? .movie : .tv
        titleLogoResolveTask = Task { [weak self] in
            var tmdbID = knownTmdbID
            if let providerEpisode { tmdbID = await self?.providerShowTmdbID(providerEpisode) }
            guard let tmdbID, !Task.isCancelled,
                  let url = await TMDBLogoCache.shared.logoURL(tmdbId: tmdbID, type: type) else { return }
            guard !Task.isCancelled else { return }
            guard let image = await ImageCacheManager.shared.image(for: url) else { return }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.titleLogoImage = image
            }
        }
    }

    /// Build a human-readable audio description from metadata.
    private func buildAudioDescription() -> String {
        let codec = metadata.Media?.first?.audioCodec?.uppercased() ?? ""
        let channels = metadata.Media?.first?.audioChannels ?? 0

        guard !codec.isEmpty else { return "" }

        let codecName: String
        switch codec {
        case "EAC3", "EC-3": codecName = "Dolby Digital+"
        case "AC3": codecName = "Dolby Digital"
        case "AAC": codecName = "AAC"
        case "DTS": codecName = "DTS"
        case "DTS-HD", "DTSHD": codecName = "DTS-HD MA"
        case "TRUEHD", "MLP": codecName = "Dolby TrueHD"
        case "FLAC": codecName = "FLAC"
        default: codecName = codec
        }

        let channelDesc: String
        switch channels {
        case 8: channelDesc = "7.1"
        case 6: channelDesc = "5.1"
        case 2: channelDesc = String(localized: "Stereo")
        case 1: channelDesc = String(localized: "Mono")
        default: channelDesc = channels > 0 ? "\(channels)ch" : ""
        }

        if channelDesc.isEmpty {
            return codecName
        }
        return "\(codecName) \(channelDesc)"
    }

    /// The hls route's only use of chapter images is AVPlayer's navigation markers, so they load
    /// here, just before `loadAVPlayer`, and never on the Aether start path.
    private func loadChapterThumbnailsForHLS() async {
        chapterThumbnails = [:]
        guard let chapters = metadata.Chapter, !chapters.isEmpty else { return }
        let generation = itemGeneration
        await fetchChapterThumbnails(chapters: chapters)
        if generation != itemGeneration { chapterThumbnails = [:] }
    }

    /// Fetch chapter thumbnail images, three at a time, through the shared image cache
    /// (it trusts raw-IP Plex servers, which `URLSession.shared` does not).
    private func fetchChapterThumbnails(chapters: [PlexChapter]) async {
        let thumbChapters: [(index: Int, url: URL)] = chapters.compactMap { chapter in
            guard let index = chapter.index, let url = chapterThumbnailURL(chapter) else { return nil }
            return (index, url)
        }
        guard !thumbChapters.isEmpty else { return }

        let fetch = chapterThumbnailFetch
        let results = await BoundedFanOut.map(thumbChapters, width: 3) { chapter in
            (chapter.index, await fetch(chapter.url))
        }
        for (index, data) in results {
            if let data { chapterThumbnails[index] = data }
        }
    }

    /// A Plex chapter's own thumb path; a provider chapter's image from its
    /// detail (the shim numbers chapters from 1 in detail order).
    func chapterThumbnailURL(_ chapter: PlexChapter) -> URL? {
        artworkURL(
            plex: { plexImageURL(chapter.thumb) },
            provider: { playback in
                guard let index = chapter.index, playback.detail.chapters.indices.contains(index - 1) else { return nil }
                return playback.detail.chapters[index - 1].thumbnailURL
            }
        )
    }

    /// Chapter stills already made for this item, so reopening Chapters shows them at once.
    private var chapterStills: (generation: Int, images: [TimeInterval: UIImage]) = (0, [:])

    /// A still for a chapter the server has no thumb for: the BIF frame, else an engine decode.
    func chapterStill(at time: TimeInterval) async -> UIImage? {
        let generation = itemGeneration
        if chapterStills.generation == generation, let image = chapterStills.images[time] { return image }
        var (still, fromServer) = await scrubStill(at: time)
        // The engine gives no still while playback needs the link (right after a load, a seek
        // or a pause): wait and ask again. Closing the pane cancels the wait.
        var waits = 0
        while still == nil, !fromServer, waits < 10, !Task.isCancelled, itemGeneration == generation {
            try? await Task.sleep(for: .seconds(1))
            (still, fromServer) = await scrubStill(at: time)
            waits += 1
        }
        guard let image = still.map({ UIImage(cgImage: $0) }), itemGeneration == generation else { return nil }
        if chapterStills.generation != generation { chapterStills = (generation, [:]) }
        chapterStills.images[time] = image
        return image
    }

    /// A still of the item at `time`, and whether the server had it ready (a Plex BIF
    /// frame, a provider's trickplay tile) rather than the engine decoding it.
    private func scrubStill(at time: TimeInterval) async -> (image: CGImage?, fromServer: Bool) {
        if case .provider(let playback) = source,
           let still = await providerScrubPreviews.image(at: time, for: playback) {
            return (still, true)
        }
        if currentScrubThumbnailSource == .server, let partId = metadata.Media?.first?.Part?.first?.id,
           let image = await PlexThumbnailService.shared.getThumbnail(
               partId: partId, time: time, serverURL: serverURL, authToken: authToken) {
            return (image, true)
        }
        return (await engineStill(at: time), false)
    }

    /// The engine stills asked for here, one at a time: a new request cancels the decode in
    /// progress, so the letterbox scan and the chapter row would cancel each other's stills.
    private var engineStillQueue: Task<CGImage?, Never>?

    private func engineStill(at time: TimeInterval) async -> CGImage? {
        let previous = engineStillQueue
        let request = Task { [weak self] () -> CGImage? in
            _ = await previous?.value
            guard !Task.isCancelled else { return nil }
            return await self?.aetherPlayer?.scrubFrame(atSeconds: time, maxWidth: 640)
        }
        engineStillQueue = request
        return await withTaskCancellationHandler { await request.value } onCancel: { request.cancel() }
    }

    /// Build navigation markers from Plex chapters (preferred) or intro/credits markers (fallback).
    private func buildNavigationMarkers() -> [AVNavigationMarkersGroup]? {
        // Prefer real chapters from the media file (Plex returns these at metadata level, not Part level)
        let chapters = metadata.Chapter ?? []
        if !chapters.isEmpty {
            let timedGroups: [AVTimedMetadataGroup] = chapters.compactMap { chapter in
                guard let startMs = chapter.startTimeOffset,
                      let endMs = chapter.endTimeOffset else { return nil }

                let start = CMTime(value: CMTimeValue(startMs), timescale: 1000)
                let end = CMTime(value: CMTimeValue(endMs), timescale: 1000)
                let range = CMTimeRange(start: start, end: end)

                let title = chapter.tag ?? String(localized: "Chapter \(chapter.index ?? 0)")
                var items = [makeMetadataItem(.commonIdentifierTitle, value: title)]

                if let index = chapter.index, let imageData = chapterThumbnails[index] {
                    items.append(makeMetadataItem(.commonIdentifierArtwork, value: imageData))
                }

                return AVTimedMetadataGroup(items: items, timeRange: range)
            }
            if !timedGroups.isEmpty {
                return [AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: timedGroups)]
            }
        }

        // Fall back to Plex markers (intro, credits)
        guard let markers = metadata.Marker, !markers.isEmpty else { return nil }

        let timedGroups: [AVTimedMetadataGroup] = markers.compactMap { marker in
            guard let startMs = marker.startTimeOffset,
                  let endMs = marker.endTimeOffset else { return nil }

            let start = CMTime(value: CMTimeValue(startMs), timescale: 1000)
            let end = CMTime(value: CMTimeValue(endMs), timescale: 1000)
            let range = CMTimeRange(start: start, end: end)

            let titleItem = makeMetadataItem(.commonIdentifierTitle, value: marker.type?.capitalized ?? String(localized: "Marker"))
            return AVTimedMetadataGroup(items: [titleItem], timeRange: range)
        }

        guard !timedGroups.isEmpty else { return nil }
        return [AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: timedGroups)]
    }

    /// Helper to create an AVMutableMetadataItem.
    private func makeMetadataItem(_ identifier: AVMetadataIdentifier, value: Any) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as? NSCopying & NSObjectProtocol
        item.extendedLanguageTag = "und"
        return item.copy() as! AVMetadataItem
    }

    /// One-shot fallback path to Plex HLS.
    private func attemptRivuletHLSFallback(
        resumeTime: TimeInterval,
        reason: String,
        failureKind: DirectPlayFailureKind
    ) async throws {
        let stops = stopCount, generation = itemGeneration
        guard !isAttemptingRivuletHLSFallback else {
            throw PlayerError.loadFailed("HLS fallback already in progress")
        }
        guard !hasAttemptedRivuletHLSFallback else {
            throw PlayerError.loadFailed("Already attempted HLS fallback")
        }

        isAttemptingRivuletHLSFallback = true
        hasAttemptedRivuletHLSFallback = true
        defer { isAttemptingRivuletHLSFallback = false }

        DiagLog.error(.playback, "Fallback to HLS: \(failureKind.rawValue), \(reason.prefix(200))")

        let fallback: (url: URL, headers: [String: String], sessionId: String?)?
        if case .provider = source {
            fallback = try await switchToProviderTranscode(resumeTime: resumeTime).map { ($0.url, $0.headers, nil) }
        } else if resumeTime <= 0.5, let prebuiltURL = rivuletFallbackURL, !rivuletFallbackHeaders.isEmpty {
            let sessionId = URLComponents(url: prebuiltURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "session" })?.value
            fallback = (prebuiltURL, rivuletFallbackHeaders, sessionId)
        } else {
            fallback = buildRivuletHLSURL(offset: resumeTime)
        }

        guard let fallback else {
            throw PlayerError.loadFailed("Unable to build HLS fallback URL")
        }

        guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { throw CancellationError() }
        // The Aether session is torn down here, so this is the point the
        // session stops being the planned route. Tagged before the preflight:
        // a fallback that dies in preflight still died on HLS.
        transcodeTrackIDs = nil
        diagnostics.noteFellBackToHLS()
        beginHLSSwitch(to: fallback)

        diagnostics.step("hls_fallback_preflight", detail: "reason=\(reason) kind=\(failureKind.rawValue)")
        let transcodeReady = await waitForHLSTranscodeReady(url: fallback.url, headers: fallback.headers)
        guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { throw CancellationError() }
        if !transcodeReady {
            // RIVULET-19. Capture with the full causal chain: the Aether failure
            // that sent us here, plus what the server said on all 8 preflight
            // polls. Reported as `fallback_preflight_failed` — the user got
            // NOTHING, both routes died.
            let error = hlsStartFailure()
            diagnostics.step("hls_fallback_preflight_failed")
            diagnostics.capture(error, event: "fallback_preflight_failed", extraTags: [
                "fallback_reason": reason,
                "player_type": "avplayer"
            ])
            throw error
        }
        diagnostics.step("hls_fallback_preflight_ready")

        try await finishHLSSwitch(to: fallback, resumeTime: resumeTime)
        if directPlayRefused { showDirectPlayRefusedNotice() }
    }

    /// First half of moving onto an HLS URL: stops the outgoing Plex transcode and any
    /// Aether session, and points the session at the new URL. The caller preflights.
    func beginHLSSwitch(to hls: (url: URL, headers: [String: String], sessionId: String?)) {
        // The timeline keeps this id on the transcode: a re-decision must not reopen direct play under it.
        PlexNetworkManager.shared.playSessions.ended(plexPlaybackSessionIdentifier)
        stopOutgoingTranscode()
        cancelAetherStallWatchdog()
        // Left running, Aether keeps its audio under the AVPlayer and holds the
        // render surface (UniversalPlayerView switches surfaces on aetherPlayer == nil).
        releaseAetherPlayer()
        teardownAVPlayerObservers()
        player?.pause()
        streamURL = hls.url
        streamHeaders = hls.headers
        plexSessionId = hls.sessionId
        activeRoute = .hls(url: hls.url, headers: hls.headers)
        AppHangContext.setPlaybackRoute(activeRoute?.description)
        stallTracker.noteSeekOrLoad(at: Date())
    }

    /// Second half: load the preflighted URL and seek to where playback was.
    func finishHLSSwitch(to hls: (url: URL, headers: [String: String], sessionId: String?),
                         resumeTime: TimeInterval) async throws {
        let stops = stopCount, generation = itemGeneration
        try Task.checkCancellation()
        await loadChapterThumbnailsForHLS()
        await prepareDisplay()
        guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { throw CancellationError() }
        try loadAVPlayer(url: hls.url, headers: hls.headers, initialTime: resumeTime)
        if resumeTime > 0 {
            await player?.seek(to: CMTime(seconds: resumeTime, preferredTimescale: 600))
        }
        guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { throw CancellationError() }
        stallTracker.noteSeekOrLoad(at: Date())
    }

    /// A bare AVPlayer never asks for the panel's mode, and on 4K SDR with Match Dynamic Range it then
    /// plays an HDR stream as an empty track (#677). The playlist's own mode goes first, then the switch settles.
    /// Read from the playlist: on a PMS HEVC encode without CODECS the asset's own criteria did not switch the panel.
    private func prepareDisplay() async {
        guard let master = preflightMaster else { return }
        DisplayCriteriaManager.shared.configure(forMasterPlaylist: master.content)
        await DisplayCriteriaManager.shared.waitForDisplaySwitchIfNeeded()
    }

    /// Callers move to HLS, whose track ids are Plex stream ids, so the engine-indexed lists go too.
    /// The TV's mode is kept: `prepareDisplay` sets the transcode's own next. Released here, the TV was
    /// still leaving HDR when the HDR transcode loaded, and AVPlayer dropped every variant (-12642).
    /// `DisplayCriteriaManager.reset()` returns the TV to default when playback ends.
    private func releaseAetherPlayer() {
        guard let ap = aetherPlayer else { return }
        aetherCancellables.removeAll()
        ap.stop(resetDisplayCriteria: false)
        aetherPlayer = nil
        aetherSubtitleModel.update(cues: [])
        assTrack = nil
        audioTracks = []
        subtitleTracks = []
    }

    private func releaseAVPlayer() {
        guard player != nil else { return }
        teardownAVPlayerObservers()
        clearTranscodeSubtitles()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        _playerForCleanup = nil
        hlsManifestEnricher = nil
        hlsRelay = nil
    }

    /// Frees the server transcode this session was playing, if any.
    private func stopOutgoingTranscode() {
        guard case .plex = source, let sessionId = plexSessionId else { return }
        plexSessionId = nil
        stopTranscode(sessionId: sessionId)
    }

    private func stopTranscode(sessionId: String, after reports: Task<Void, Never>? = nil) {
        let serverURL = serverURL
        let authToken = authToken
        let stop = plexTranscodeStop
        Task {
            await reports?.value
            await stop(serverURL, authToken, sessionId)
        }
    }

    /// The provider's server transcode, from where playback stopped. A new
    /// play session: the old one is stopped, and the stored stream and its
    /// reporter follow the new one. Returns the URL to play with the headers its
    /// server wants (Plex's token and client profile).
    /// `maxBitrate` (bps) caps it; nil leaves the bitrate to the server.
    func switchToProviderTranscode(resumeTime: TimeInterval, maxBitrate: Int? = nil,
                                   tracks: TrackPicks = TrackPicks()) async throws -> (url: URL, headers: [String: String])? {
        guard case .provider(var playback) = source else { return nil }
        playback.stream = try await playback.provider.transcodeStream(
            for: playback.item.ref,
            sourceID: providerTargetSourceID ?? playback.stream.source.id,
            startTime: resumeTime,
            maxBitrate: maxBitrate,
            // A shim stream id is the provider's index.
            audioStreamIndex: tracks.audio,
            subtitleStreamIndex: tracks.subtitle?.providerStreamIndex
        )
        try Task.checkCancellation()
        providerTargetSourceID = nil
        playback.quality.choice = qualityChoice
        playback.quality.plan = activeStreamPlan
        await stopProviderReporter(at: resumeTime)
        setProviderStream(playback)
        return playback.stream.source.streamURL.map { ($0, playback.stream.headers) }
    }

    /// The playing version's uncapped stream as a new play session, or nil when the
    /// server would only transcode it (nothing changes then).
    private func resolveProviderOriginal(at time: TimeInterval) async throws -> PlaybackPlan? {
        guard case .provider(var playback) = source else { return nil }
        let stream = try await playback.provider.resolveStream(for: playback.item.ref,
                                                               sourceID: providerTargetSourceID ?? playback.stream.source.id)
        try Task.checkCancellation()
        guard stream.source.streamKind != .hlsTranscode, let plan = Self.providerPlan(for: stream) else { return nil }
        providerTargetSourceID = nil
        playback.stream = stream
        playback.quality.choice = qualityChoice
        playback.quality.plan = .original
        await stopProviderReporter(at: time)
        setProviderStream(playback)
        return plan
    }

    // MARK: - Streaming Quality

    /// The in-player Quality menu. Holds for the rest of this player session, Up Next included.
    func selectQuality(_ quality: StreamingQuality) {
        sessionQuality = quality
        enqueueStreamWork { vm in
            let before = vm.planSnapshot
            let tracks = vm.currentPlexTrackIDs()
            let picks = vm.currentTrackPicks
            await vm.decideStreamPlan()
            let sameVersion = vm.versionID == before.version
            guard vm.activeStreamPlan != before.plan || !sameVersion else { return }
            // Another version's stream ids mean nothing on this one, so the picks carry over by language.
            await vm.reloadStream(toOriginal: vm.activeStreamPlan == .original, reason: "quality_menu",
                                  tracks: sameVersion ? tracks : vm.plexTrackIDs(carrying: picks), restoring: before)
        }
    }

    /// Picks this item's version and plan. Probes only when Auto has no fresh measurement.
    private func decideStreamPlan() async {
        if case .provider(let playback) = source {
            await decideProviderPlan(probing: playback.quality.probeURL)
            return
        }
        let isRelay = PlexRelay.isRelayURL(serverURL)
        isHomeLocation = StreamingQuality.isHome(serverURL: serverURL)
        let setting = sessionQuality ?? StreamingQuality.setting(home: isHomeLocation)
        qualityChoice = setting
        stallTracker = StallTracker()
        let measured = QualityDecision.needsProbe(setting: setting, isRelay: isRelay) ? await throughputKbps() : nil
        let cap = QualityDecision.capKbps(setting: setting, measuredKbps: measured, isRelay: isRelay)
        applyVersion(baseVersionChoice, to: serverOrderedMedia, capKbps: cap)
        activeStreamPlan = QualityDecision.decide(setting: setting, sourceKbps: metadata.Media?.first?.sourceKbps,
                                                  measuredKbps: measured, isRelay: isRelay)
        if isStacked { activeStreamPlan = .original }
        diagnostics.step("quality_decided", detail: "setting=\(setting.rawValue) plan=\(activeStreamPlan.step?.kbps ?? 0)")
    }

    /// `.provider`: a new plan, re-picking the version under the cap the way `applyVersion` does for Plex.
    private func decideProviderPlan(probing url: URL?) async {
        guard case .provider(let playback) = source else { return }
        let setting = sessionQuality ?? StreamingQuality.setting(home: isHomeLocation)
        qualityChoice = setting
        stallTracker = StallTracker()
        // A split title plays its files as they are, on the version it started with.
        guard playback.stack == nil else { activeStreamPlan = .original; return }
        var measured: Int?
        if QualityDecision.needsProbe(setting: setting, isRelay: false) {
            let throughput = await ProviderPlayback.measure(url, reusing: lastThroughput)
            if let throughput { lastThroughput = throughput }
            measured = throughput?.kbps
        }
        let cap = QualityDecision.capKbps(setting: setting, measuredKbps: measured, isRelay: false)
        let playing = playback.stream.source
        var target = VersionRanking.choose(baseVersionChoice, from: playback.detail.mediaSources, capKbps: cap) ?? playing
        if target.id == playing.id { target = playing }
        if target.id != versionID {
            metadata = ProviderPlaybackMetadata.make(detail: playback.detail, source: target, extras: playback.extras)
        }
        providerTargetSourceID = target.id == playing.id ? nil : target.id
        // The detail's entry is the file itself, never a transcode's numbers.
        let file = playback.detail.mediaSources.first { $0.id == target.id } ?? target
        activeStreamPlan = QualityDecision.decide(setting: setting, sourceKbps: file.sourceKbps,
                                                  measuredKbps: measured, isRelay: false)
        diagnostics.step("quality_decided", detail: "setting=\(setting.rawValue) plan=\(activeStreamPlan.step?.kbps ?? 0)")
    }

    private var serverOrderedMedia: [PlexMedia] {
        Self.serverOrder(metadata.Media ?? [], playingIndex: playingMediaServerIndex)
    }

    /// Undoes `VersionRanking.select`, which moved the playing version first from `playingIndex`.
    nonisolated static func serverOrder(_ media: [PlexMedia], playingIndex: Int) -> [PlexMedia] {
        var media = media
        guard media.indices.contains(playingIndex) else { return media }
        media.insert(media.removeFirst(), at: playingIndex)
        return media
    }

    /// Link speed from a ranged read of the best version's file; nil when the probe fails.
    private func throughputKbps() async -> Int? {
        if let last = lastThroughput, Date().timeIntervalSince(last.at) < 600 { return last.kbps }
        var probe = metadata
        probe.Media = VersionRanking.select(baseVersionChoice, in: serverOrderedMedia).media
        guard let server = URL(string: serverURL),
              let direct = ContentRouter.buildDirectPlayURL(context: ContentRoutingContext(
                metadata: probe, serverURL: server, authToken: authToken)) else { return nil }
        let kbps = await ThroughputProbe.measure(
            url: direct.url, headers: rivuletDirectPlayHeaders(),
            data: { try await PlexNetworkManager.shared.openEndedData(for: $0, delegate: $1) })
        if let kbps { lastThroughput = (kbps, Date()) }
        diagnostics.step("throughput_probe", detail: kbps.map { "\($0) kbps" } ?? "failed")
        return kbps
    }

    /// Up Next may reuse a prewarmed direct URL only when nothing could turn the next item into a transcode.
    private var nextEpisodePlaysOriginal: Bool {
        guard !PlexRelay.isRelayURL(serverURL) else { return false }
        return (sessionQuality ?? StreamingQuality.setting(home: StreamingQuality.isHome(serverURL: serverURL))) == .original
    }

    /// Auto's step-down: two stalls within a minute, or one lasting 10 s. Seeks and loads never count.
    private func trackQualityStall(from previous: UniversalPlaybackState, to next: UniversalPlaybackState) {
        guard next == .buffering else {
            if previous == .buffering {
                longStallTask?.cancel()
                longStallTask = nil
            }
            return
        }
        guard previous != .buffering, qualityChoice == .auto, !isReloadingStream, !isSwappingItem else { return }
        switch stallTracker.bufferingStarted(at: Date()) {
        case .ignored:
            break
        case .stepDown:
            stepDownQuality(reason: "repeated_stalls")
        case .counted:
            longStallTask?.cancel()
            longStallTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(StallTracker.longStall))
                guard let self, !Task.isCancelled, self.playbackState == .buffering else { return }
                self.stepDownQuality(reason: "long_stall")
            }
        }
    }

    /// One ladder step below what plays, reloaded at the playhead. Never steps up.
    private func stepDownQuality(reason: String) {
        guard !isStacked else { return }
        longStallTask?.cancel()
        longStallTask = nil
        stallTracker.noteStepDown()
        // The watchdog's seek-and-kick would race the reload.
        cancelAetherStallWatchdog()
        enqueueStreamWork { vm in
            guard let step = QualityDecision.stepDown(from: vm.activeStreamPlan,
                                                      sourceKbps: vm.metadata.Media?.first?.sourceKbps) else { return }
            let before = vm.planSnapshot
            vm.activeStreamPlan = .transcode(step)
            let crumb = Breadcrumb(level: .info, category: "playback.quality")
            crumb.message = "Auto stepped down (\(reason))"
            crumb.data = ["step_kbps": step.kbps]
            SentryBridge.addBreadcrumb(crumb)
            await vm.reloadStream(toOriginal: false, reason: "quality_step_down", tracks: vm.currentPlexTrackIDs(),
                                  restoring: before)
        }
    }

    /// A transcode carries the server's selected audio and subtitle, so a new pick restarts it at the playhead.
    private func reloadTranscodeForTrackChange() {
        guard case .hls = activeRoute, player != nil, !trackReloadQueued else { return }
        trackReloadQueued = true
        enqueueStreamWork { vm in
            vm.trackReloadQueued = false
            guard vm.aetherPlayer == nil, case .hls = vm.activeRoute else { return }
            await vm.reloadStream(toOriginal: false, reason: "track_change", tracks: vm.currentPlexTrackIDs(),
                                  restoring: vm.planSnapshot)
        }
    }

    /// Cancelling the newest task cancels the whole chain. Work queued for an item that was swapped out never runs.
    @discardableResult
    func enqueueStreamWork(_ work: @escaping @MainActor (UniversalPlayerViewModel) async -> Void) -> Task<Void, Never> {
        let previous = streamWorkTask
        let stops = stopCount
        let generation = itemGeneration
        let task = Task { @MainActor [weak self] in
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            guard let self, stops == self.stopCount, generation == self.itemGeneration,
                  !Task.isCancelled else { return }
            self.isReloadingStream = true
            defer { self.isReloadingStream = false }
            await work(self)
            guard stops == self.stopCount, generation == self.itemGeneration, !Task.isCancelled else { return }
            self.isReloadingStream = false
            // A reloaded clock can stay at zero while paused; retain the accepted resume position.
            if let time = self.aetherPlayer?.currentTime ?? self.player?.currentTime().seconds, time.isFinite, time > 0 {
                self.currentTime = time
            }
            if case .plex = self.source { self.reportPlaybackState(self.playbackState) }
        }
        streamWorkTask = task
        return task
    }

    /// Reloads at the playhead on the file or on a transcode at `activeStreamPlan`'s step,
    /// keeping the paused state and the audio and subtitle picks.
    /// A provider that will not transcode leaves the old stream playing and the plan as `snapshot` had it.
    private func reloadStream(toOriginal: Bool, reason: String, tracks: TrackPicks,
                              restoring snapshot: PlanSnapshot) async {
        let resumeTime = playheadForReload
        let resume = playbackState != .paused
        diagnostics.step("quality_reload", detail: "reason=\(reason) step=\(activeStreamPlan.step?.kbps ?? 0)")
        do {
            if toOriginal {
                try await reloadOriginal(at: resumeTime, tracks: tracks)
            } else {
                try await reloadTranscode(at: resumeTime, tracks: tracks)
            }
            guard !Task.isCancelled else { return }
            if resume {
                activePlayer_play()
            } else {
                activePlayer_pause()
                updatePlaybackState(.paused)
            }
        } catch MediaProviderError.transcodeRequired {
            activeStreamPlan = snapshot.plan
            metadata = snapshot.metadata
            providerTargetSourceID = snapshot.providerTargetSourceID
            diagnostics.step("quality_reload_unsupported", detail: "reason=\(reason)")
        } catch {
            if isCancellationError(error) || Task.isCancelled { return }
            if !toOriginal, canPlayOriginalAfterTranscodeFailure {
                do {
                    try await playOriginalAfterTranscodeFailure(reason: reason, at: resumeTime, tracks: tracks)
                    guard !Task.isCancelled else { return }
                    if resume {
                        activePlayer_play()
                    } else {
                        activePlayer_pause()
                        updatePlaybackState(.paused)
                    }
                    return
                } catch {
                    if isCancellationError(error) || Task.isCancelled { return }
                    failPlayback(error, event: "quality_reload_failed", reason: reason, player: "aether")
                    return
                }
            }
            failPlayback(error, event: "quality_reload_failed", reason: reason, player: toOriginal ? "aether" : "avplayer")
        }
    }

    /// A quality-chosen transcode (Auto's step, the menu) that fails, at start or mid-play, gives way to the
    /// file at the playhead and Auto stops stepping down for this item. A relay has no file route.
    private var canPlayOriginalAfterTranscodeFailure: Bool {
        RouteFallback.playsOriginalAfterTranscodeFailure(
            plan: activeStreamPlan, hasSwitched: hasSwitchedRoute, isRelay: PlexRelay.isRelayURL(serverURL))
    }

    /// The one route switch per item, spent by the first fallback in either direction.
    private var hasSwitchedRoute: Bool { hasAttemptedRivuletHLSFallback || isAttemptingRivuletHLSFallback }

    /// The file failed after it loaded (engine failure, the stall watchdog giving up): the server transcode
    /// takes over at the playhead, once. Not for a stacked title or a trailer.
    private var canFallBackToTranscodeAfterOriginalFailure: Bool {
        aetherPlayer != nil && aetherLoadReturned && !isPlayingCinemaExtra && planHasHLSFallback(playbackPlan)
            && RouteFallback.transcodesAfterOriginalFailure(
                plan: activeStreamPlan, hasSwitched: hasSwitchedRoute, isLocal: false, isStacked: isStacked)
    }

    private func recoverFromOriginalFailure(reason: String) {
        hasAttemptedRivuletHLSFallback = true
        let time = playheadForReload
        let tracks = currentPlexTrackIDs()
        diagnostics.step("original_failed_playing_transcode", detail: reason)
        SentryBridge.log(.warn, "Original failed mid-play, playing the transcode", attributes: [
            "component": "playback", "reason": reason,
        ])
        cancelAetherStallWatchdog()
        updatePlaybackState(.loading)
        enqueueStreamWork { vm in
            do {
                try await vm.reloadTranscode(at: time, tracks: tracks)
                vm.activePlayer_play()
            } catch {
                if isCancellationError(error) || Task.isCancelled { return }
                vm.failPlayback(error, event: "midplay_fallback_failed", reason: reason, player: "avplayer")
            }
        }
    }

    private func playOriginalAfterTranscodeFailure(reason: String, at time: TimeInterval, tracks: TrackPicks) async throws {
        diagnostics.step("transcode_failed_playing_original", detail: reason)
        SentryBridge.log(.warn, "Quality transcode failed, playing the original", attributes: [
            "component": "playback", "reason": reason,
        ])
        stallTracker.stopStepping()
        activeStreamPlan = .original
        try await reloadOriginal(at: time, tracks: tracks, allowsHLSFallback: false)
    }

    /// The HLS item failed while playing; the file takes over at the playhead.
    private func recoverFromTranscodeItemFailure() {
        let time = playheadForReload
        let tracks = currentPlexTrackIDs()
        updatePlaybackState(.loading)
        enqueueStreamWork { vm in
            do {
                try await vm.playOriginalAfterTranscodeFailure(reason: "item_failed", at: time, tracks: tracks)
                vm.activePlayer_play()
            } catch {
                if isCancellationError(error) || Task.isCancelled { return }
                // Report the file's own failure, the terminal one, not the transcode
                // item's message this recovery started from.
                vm.failPlayback(error, event: "quality_reload_failed",
                                reason: "item_failed", player: "aether")
            }
        }
    }

    private func failPlayback(_ error: Error, event: String, reason: String, player: String) {
        let playerError: PlayerError = (error as? PlayerError)
            ?? ServerRefusal(error: error).map { .serverRefused($0.message) }
            ?? .loadFailed(error.localizedDescription)
        errorMessage = playerError.userFacingDescription
        updatePlaybackState(.failed(playerError))
        diagnostics.capture(error, event: event, extraTags: [
            "quality_reload_reason": reason,
            "player_type": player
        ])
    }

    /// The AVPlayer item's own clock; the periodic observer behind `currentTime` lags a fresh seek.
    private var playheadForReload: TimeInterval {
        if aetherPlayer == nil, let seconds = player?.currentTime().seconds, seconds.isFinite, seconds > 0 {
            return seconds
        }
        return currentTime
    }

    private func reloadTranscode(at time: TimeInterval, tracks: TrackPicks) async throws {
        let stops = stopCount, generation = itemGeneration
        let hls: (url: URL, headers: [String: String], sessionId: String?)
        if case .provider = source {
            guard let switched = try await switchToProviderTranscode(
                resumeTime: time, maxBitrate: activeStreamPlan.step.map { $0.kbps * 1000 }, tracks: tracks) else {
                throw PlayerError.loadFailed("Unable to start the provider transcode")
            }
            transcodeTrackIDs = tracks
            hls = (switched.url, switched.headers, nil)
        } else {
            transcodeTrackIDs = tracks
            await putTrackSelection(tracks)
            guard let built = buildRivuletHLSURL(offset: time) else {
                throw PlayerError.loadFailed("Unable to build HLS URL")
            }
            hls = built
        }
        guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { throw CancellationError() }
        beginHLSSwitch(to: hls)
        guard await waitForHLSTranscodeReady(url: hls.url, headers: hls.headers) else {
            throw hlsStartFailure()
        }
        guard stops == stopCount, generation == itemGeneration, !Task.isCancelled else { throw CancellationError() }
        try await finishHLSSwitch(to: hls, resumeTime: time)
        playbackPlan = PlaybackPlan(policy: .directPlayFirst, primary: .hls(url: hls.url, headers: hls.headers),
                                    fallbacks: [], reasoning: ["quality_reload"])
        // Reseeds in Plex stream ids from `transcodeTrackIDs`.
        audioTracks = []
        subtitleTracks = []
        updateTrackLists()
    }

    /// Back to the untouched file at `time`, through the same start a fresh play uses.
    private func reloadOriginal(at time: TimeInterval, tracks: TrackPicks, allowsHLSFallback: Bool = true) async throws {
        let plan: PlaybackPlan?
        if case .provider = source {
            plan = try await resolveProviderOriginal(at: time)
        } else {
            plan = ContentRouter.plan(for: ContentRoutingContext(
                metadata: metadata, serverURL: URL(string: serverURL)!, authToken: authToken,
                playbackPolicy: .directPlayFirst))
        }
        try Task.checkCancellation()
        guard let plan, case .aether(let url, let headers) = plan.primary else {
            // A provider that won't direct play this file serves its uncapped transcode instead.
            if case .provider = source { return try await reloadTranscode(at: time, tracks: tracks) }
            throw PlayerError.loadFailed("No direct-play URL")
        }
        stopOutgoingTranscode()
        releaseAVPlayer()
        playbackPlan = plan
        activeRoute = plan.primary
        AppHangContext.setPlaybackRoute(plan.primary.description)
        streamURL = url
        streamHeaders = headers ?? rivuletDirectPlayHeaders()
        rivuletFallbackURL = nil
        rivuletFallbackHeaders = [:]
        // A transcode that just failed is not tried again as the file's fallback.
        hasAttemptedRivuletHLSFallback = !allowsHLSFallback
        directPlayProbeStatus = nil
        // Engine ids differ from Plex ids, so the picks re-apply once the engine lists its tracks.
        carriedAudioTrackId = tracks.audio
        switch tracks.subtitle {
        case .off: carriedSubtitleSelection = .off
        case .track(let id): carriedSubtitleSelection = .track(id: id)
        case nil: carriedSubtitleSelection = .auto
        }
        hasAppliedAudioPreference = false
        hasAppliedSubtitlePreference = false
        subtitlesPickedOff = false
        audioTracks = []
        subtitleTracks = []
        aetherPlayer?.prepareForItemReplacement()
        try await startWithFallback(plan: plan, startTime: time)
    }

    /// The playing picks as server stream ids, which survive a route change.
    private func currentPlexTrackIDs() -> TrackPicks {
        guard aetherPlayer != nil else {
            return TrackPicks(audio: currentAudioTrackId, subtitle: SubtitlePick(currentSubtitleTrackId))
        }
        let audio = currentAudioTrackId.flatMap {
            TrackMerge.serverID(forEngine: $0, engine: audioTracks, server: plexAudioTracksFromMetadata())
        }
        guard let subtitleId = currentSubtitleTrackId, subtitleId != Self.generatedSubtitleId else {
            return TrackPicks(audio: audio, subtitle: .off)
        }
        // A track the server can't name leaves its choice alone.
        let subtitle = TrackMerge.serverID(forEngine: subtitleId, engine: subtitleTracks,
                                           server: plexSubtitleTracksFromMetadata())
        return TrackPicks(audio: audio, subtitle: subtitle.map(SubtitlePick.track))
    }

    /// What `applyAudioPreference` and `applySubtitlePreference` will pick on the Plex list, so a
    /// transcode starts on those tracks instead of restarting once they load. nil leaves the server's choice.
    private var startingTrackSelection: TrackPicks {
        let override = carriedAudioTrackId.flatMap { id in plexAudioTracksFromMetadata().contains { $0.id == id } ? id : nil }
        let start = TrackIntentResolver.startingPlexSelection(streams: metadata.Media?.first?.Part?.first?.Stream ?? [],
                                                              audioOverride: override)
        switch carriedSubtitleSelection {
        case .off:
            return TrackPicks(audio: start.audio, subtitle: .off)
        case .track(let id) where plexSubtitleTracksFromMetadata().contains(where: { $0.id == id }):
            return TrackPicks(audio: start.audio, subtitle: .track(id))
        default:
            return start
        }
    }

    /// The playing audio and subtitle tracks; a nil subtitle is off.
    private var currentTrackPicks: (audio: MediaTrack?, subtitle: MediaTrack?) {
        (audioTracks.first { $0.id == currentAudioTrackId },
         currentSubtitleTrackId.flatMap { id in subtitleTracks.first { $0.id == id } })
    }

    /// `picks` matched by language and kind onto the version `metadata` now carries.
    private func plexTrackIDs(carrying picks: (audio: MediaTrack?, subtitle: MediaTrack?)) -> TrackPicks {
        let audio = picks.audio.flatMap {
            TrackIntentResolver.resolveAudio(intent: AudioIntent(from: $0), in: plexAudioTracksFromMetadata())?.id
        }
        let subtitle = picks.subtitle.flatMap {
            TrackIntentResolver.resolveSubtitle(intent: SubtitleIntent(from: $0), in: plexSubtitleTracksFromMetadata())?.id
        }
        return TrackPicks(audio: audio, subtitle: SubtitlePick(subtitle))
    }

    /// What a quality reload restores when a provider will not serve the new plan.
    struct PlanSnapshot {
        let plan: StreamPlan
        let metadata: PlexMetadata
        let providerTargetSourceID: String?
        let version: String?
    }

    private var planSnapshot: PlanSnapshot {
        PlanSnapshot(plan: activeStreamPlan, metadata: metadata,
                     providerTargetSourceID: providerTargetSourceID, version: versionID)
    }

    /// The version the next reload plays: the provider's source id, else the Plex media id.
    private var versionID: String? {
        if case .provider(let playback) = source { return providerTargetSourceID ?? playback.stream.source.id }
        return playingMediaID
    }

    /// Plex reads the part's selected streams when a transcode session starts.
    private func putTrackSelection(_ tracks: TrackPicks) async {
        guard case .plex = source, let partId = metadata.Media?.first?.Part?.first?.id else { return }
        let network = PlexNetworkManager.shared
        if let audio = tracks.audio {
            await network.setSelectedAudioStream(serverURL: serverURL, authToken: authToken,
                                                 partId: partId, audioStreamID: audio)
        }
        if let subtitle = tracks.subtitle {
            await network.setSelectedSubtitleStream(serverURL: serverURL, authToken: authToken,
                                                    partId: partId, subtitleStreamID: subtitle.plexStreamID)
        }
    }

    // MARK: - RIVULET-19 Failure Probe

    /// After an aether startup failure, fetch the first bytes of the stream and record
    /// what the server returned (RIVULET-19: AVERROR_INVALIDDATA, the body is not media).
    /// Diagnostic only: runs from the aether failure catch, never awaited, swallows every
    /// error. Do not move it onto the success path. `url` is never logged.
    private func probeStreamBodyForDiagnostics(
        url: URL,
        headers: [String: String],
        error: Error,
        kind: DirectPlayFailureKind
    ) {
        // A deadline expiry is a hang, not a bad body (#245): nothing to probe.
        if error is AetherLoadTimeoutPolicy.TimedOut { return }

        Task { @MainActor [weak self] in
            guard let self else { return }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            // Short: a probe that outlives the session is useless.
            request.timeoutInterval = 5
            request.setValue(StreamBodyClassifier.probeRangeHeader, forHTTPHeaderField: "Range")
            for (key, value) in headers {
                request.addValue(value, forHTTPHeaderField: key)
            }

            guard let (data, http) = try? await StreamBodyProbe.sample(request) else { return }

            self.directPlayProbeStatus = http.statusCode
            let classification = StreamBodyClassifier.classify(data)
            let summary = StreamBodyClassifier.describe(
                status: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type"),
                classification: classification,
                byteCount: data.count
            )

            self.diagnostics.recordFailureBodyProbe(
                summary: summary,
                classification: classification.rawValue,
                status: http.statusCode,
                error: error,
                kind: kind
            )
        }
    }

    // MARK: - HLS Trust Relay

    /// AVPlayer and the preflight use system trust, so an origin the Plex API
    /// session accepts on its own rule is reached through a loopback relay (#337).
    private func prepareHLSRelay(for url: URL) async {
        // One that hides Dolby Vision serves only the title that needed it.
        if let hlsRelay, hlsRelay.localURL(for: url) != nil, !hlsRelay.hidesDolbyVision || hasRetriedWithoutDolbyVision { return }
        hlsRelay = nil
        guard await HLSTrustRelay.systemTrustRefuses(url) else { return }
        hlsRelay = await HLSTrustRelay.start(for: url)
        diagnostics.step("hls_trust_relay", detail: hlsRelay == nil ? "failed to start" : "started")
    }

    private func avPlayerURL(_ url: URL) -> URL {
        hlsRelay?.localURL(for: url) ?? url
    }

    // MARK: - HLS Transcode Preflight

    /// Wait until the transcode's manifest and at least one segment are served.
    /// Returns false if the transcode failed to start.
    private func waitForHLSTranscodeReady(url: URL, headers: [String: String]) async -> Bool {
        await prepareHLSRelay(for: url)
        // The URL callers hand to loadAVPlayer; the enricher's override is keyed on it.
        let sourceURL = url
        let url = avPlayerURL(url)
        serverRefusal = nil
        transcodeStartTrouble = nil
        preflightMaster = nil
        if let decision = await PlexNetworkManager.shared.startTranscodeDecision(hlsURL: url, headers: headers) {
            diagnostics.step("transcode_decision", detail: decision.verdict)
            if let refusal = decision.refusal {
                serverRefusal = refusal
                // The server says no, so polling for a transcode only waits.
                if refusal.blocksTranscode { return false }
            }
        }
        var lastStatus: Int?
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10

        // Add auth headers
        for (key, value) in headers {
            request.addValue(value, forHTTPHeaderField: key)
        }

        // Try up to 8 times with delays to give Plex time to start the transcode
        for attempt in 1...8 {
            lastStatus = nil
            transcodeStartTrouble = nil
            do {

                let (data, response) = try await URLSession.shared.data(for: request)

                if let httpResponse = response as? HTTPURLResponse {
                    lastStatus = httpResponse.statusCode

                    if httpResponse.statusCode == 200 && data.count > 0 {
                        if let content = String(data: data, encoding: .utf8) {
                            // Check for valid HLS manifest with actual content
                            let hasHeader = content.contains("#EXTM3U")
                            let hasVariants = content.contains(".m3u8")
                            let hasSegments = content.contains("#EXTINF")

                            if hasHeader && hasVariants {
                                // This is a master playlist - follow a variant to check for segments
                                let variant = await checkVariantPlaylist(masterContent: content, baseURL: url, headers: headers)
                                if variant == .ready {
                                    preflightMaster = PreflightedMaster(
                                        url: sourceURL,
                                        content: content,
                                        contentType: httpResponse.value(forHTTPHeaderField: "Content-Type"))
                                    diagnostics.recordPreflightAttempt(attempt, outcome: "ready (variant has segments)")
                                    return true
                                } else if case .failed(let status) = variant {
                                    // Jellyfin and Emby answer the master at once and fail here.
                                    transcodeStartTrouble = .serverCouldNotPrepare
                                    diagnostics.recordPreflightAttempt(attempt, outcome: "200 master, variant HTTP \(status)")
                                } else {
                                    // Master resolved but the variant has no #EXTINF yet:
                                    // the transcoder started but is not producing segments.
                                    // Distinct from a 404, and the likeliest RIVULET-19 shape.
                                    diagnostics.recordPreflightAttempt(attempt, outcome: "200 master, variant has NO segments (transcoder starving)")
                                }
                            } else if hasHeader && hasSegments {
                                // This is already a media playlist with segments
                                diagnostics.recordPreflightAttempt(attempt, outcome: "ready (media playlist has segments)")
                                return true
                            } else if hasHeader {
                                // Has header but no content yet
                                diagnostics.recordPreflightAttempt(attempt, outcome: "200 manifest header only, no variants/segments")
                            } else {
                                print("🎬 [HLSPreflight] Invalid manifest content")
                                // A 200 that is not a manifest is usually a Plex HTML
                                // error page. Record a prefix so we can tell.
                                let prefix = content.prefix(120).replacingOccurrences(of: "\n", with: " ")
                                diagnostics.recordPreflightAttempt(attempt, outcome: "200 but NOT a manifest: \(prefix)")
                            }
                        } else {
                            diagnostics.recordPreflightAttempt(attempt, outcome: "200 but body is not UTF-8 (\(data.count) bytes)")
                        }
                    } else if httpResponse.statusCode == 404 || httpResponse.statusCode == 503 {
                        // Transcode not started yet
                        diagnostics.recordPreflightAttempt(attempt, outcome: "HTTP \(httpResponse.statusCode) (transcode not started)")
                    } else {
                        print("🎬 [HLSPreflight] Unexpected status \(httpResponse.statusCode)")
                        diagnostics.recordPreflightAttempt(attempt, outcome: "HTTP \(httpResponse.statusCode) (unexpected)")
                    }
                }
            } catch {
                print("🎬 [HLSPreflight] Error: \(error.localizedDescription)")
                let nsError = error as NSError
                if Self.meansServerUnreachable(error) { transcodeStartTrouble = .serverUnreachable }
                diagnostics.recordPreflightAttempt(
                    attempt,
                    outcome: "transport error \(nsError.domain) code=\(nsError.code): \(error.localizedDescription)"
                )
            }

            // Wait before retrying (increasing delay: 0.5s, 1s, 1.5s, 2s, 2.5s, 3s, 3.5s, 4s)
            if attempt < 8 {
                let delay = Double(attempt) * 0.5
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }

        DiagLog.error(.playback, "HLS transcode failed to start after 8 attempts")
        // The server answered with an error each time: it refused, which is not the same as slow.
        if serverRefusal == nil, let lastStatus, lastStatus >= 400 {
            serverRefusal = ServerRefusal(reason: .transcodeRefused)
        }
        return false
    }

    /// No connection was made. A timeout is not one: a slow transcode holds its reply open.
    nonisolated static func meansServerUnreachable(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain
            && [NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet].contains(ns.code)
    }

    /// Why an HLS start failed: the server's reason when it gave one, else how the last attempt ended.
    private func hlsStartFailure() -> PlayerError {
        var refusal = serverRefusal
        // A 404 on the file, or checkFiles marking it gone: both only explain a failure that already happened.
        let fileGone = directPlayProbeStatus == 404 || metadata.Media?.first?.isMissing == true
        if refusal == nil || refusal?.reason == .transcodeRefused, fileGone {
            refusal = ServerRefusal(reason: .fileMissing)
        }
        return refusal.map { .serverRefused($0.message) }
            ?? transcodeStartTrouble
            ?? .loadFailed("HLS transcode session failed to start")
    }

    /// The first variant playlist a master names, resolved against `baseURL`.
    /// Matched on the path: a provider's variant line carries a query
    /// ("main.m3u8?ApiKey=..."); PMS's has none, so it is unaffected.
    static func firstVariantURL(inMaster masterContent: String, baseURL: URL) -> URL? {
        for line in masterContent.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // An empty line would resolve to the master itself.
            if !trimmed.isEmpty, !trimmed.hasPrefix("#"),
               let url = URL(string: trimmed, relativeTo: baseURL),
               url.path.hasSuffix(".m3u8") {
                return url.absoluteURL
            }
        }
        return nil
    }

    nonisolated enum VariantCheck: Equatable {
        case ready, noSegments
        case failed(status: Int)
    }

    /// Whether a variant playlist lists segments, or the error the server gave for it.
    nonisolated static func variantCheck(status: Int, body: Data) -> VariantCheck {
        // 404 and 503 are how a transcode that has not started yet answers.
        if status >= 400, status != 404, status != 503 { return .failed(status: status) }
        guard status == 200, let content = String(data: body, encoding: .utf8),
              content.contains("#EXTINF"),
              [".mp4", ".ts", ".m4s"].contains(where: content.contains) else { return .noSegments }
        return .ready
    }

    private func checkVariantPlaylist(masterContent: String, baseURL: URL, headers: [String: String]) async -> VariantCheck {
        guard let variant = Self.firstVariantURL(inMaster: masterContent, baseURL: baseURL) else {
            print("🎬 [HLSPreflight] No variant playlist URL found in master")
            return .noSegments
        }

        var request = URLRequest(url: variant)
        request.httpMethod = "GET"
        request.timeoutInterval = 5

        for (key, value) in headers {
            request.addValue(value, forHTTPHeaderField: key)
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .noSegments }
            return Self.variantCheck(status: http.statusCode, body: data)
        } catch {
            print("🎬 [HLSPreflight] Failed to fetch variant: \(error.localizedDescription)")
            return .noSegments
        }
    }

    func stopPlayback() {
        reportTrakt(.stopped, at: currentTime)
        if case .plex = source, !isPlayingCinemaExtra {
            sendTimeline(time: currentTime, state: "stopped", force: true)
        }
        plexStopDelivery?.allowsReplay = false
        stopCount += 1
        // A stopped item is not measured: the stills would be fetched for nobody.
        letterboxTask?.cancel()
        letterboxTask = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownSeconds = 0
        isCountdownPaused = false
        if case .failed = playbackState {
            diagnostics.noteEnd(.failed, position: currentTime)
        } else {
            diagnostics.noteEnd(.userExit, position: currentTime)
        }
        cinemaStopped = true
        pendingCinemaAdvanceGeneration = nil
        timeline.transportChanged(.other)
        streamPreparationTask?.cancel()
        streamPreparationTask = nil
        streamWorkTask?.cancel()
        longStallTask?.cancel()
        longStallTask = nil
        cancelAetherStallWatchdog()
        titleLogoResolveTask?.cancel()
        titleLogoResolveTask = nil
        clearReplayWindow(reason: "playback stopped")
        generatedCueTask?.cancel()
        captionRenderer = ContentFilterManager.CaptionRenderer()
        heardWords = SpokenWordStore()
        contentFilter.reset()
        muteEdgeWork?.cancel()
        muteEdgeWork = nil
        subtitleImageReader.read([])
        releaseThumbnailCache()
        cancelEngineThumbnail()

        // Clear the active playback route and content from the App Hang scope
        // (RIVULET-41) so a later hang off the player isn't tagged with a stale
        // route or content shape.
        AppHangContext.setPlaybackRoute(nil)
        AppHangContext.clearContent()
        bufferingStartedAt = nil

        // Unbind first: stop() zeroes the engine clock, and a 0 reaching
        // currentTime is reported to Plex and wipes the resume point (#605).
        aetherCancellables.removeAll()
        aetherPlayer?.stop()
        aetherPlayer = nil
        aetherSubtitleModel.update(cues: [])
        assTrack = nil

        teardownAVPlayerObservers()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        _playerForCleanup = nil
        hlsManifestEnricher = nil
        hlsRelay = nil

        // Stop the Plex transcode session so the server frees resources immediately.
        // Without this, switching between DV files can timeout waiting for the init segment
        // because the server is still busy with the previous transcode.
        // A provider's reporter stops its own encoding on `stopped`.
        stopOutgoingTranscode()

        controlsTimer?.invalidate()
        scrub.stopWheel()
        // The pause screen comes down through its one path (`pausePresentation`
        // back to `.frame`), so the container restores the picture and stops the
        // screen's timers however the player is left.
        cancelPausedPosterTimer()
        hideCompatibilityNotice()

        // Reset display criteria to default (allows TV to return to normal mode)
        DisplayCriteriaManager.shared.reset()

        // Re-enable screensaver
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func togglePlayPause() {
        if isPlaying {
            hidePausedPoster()
            requestPause()
            showControlsTemporarily()
        } else {
            resume()
        }
    }

    /// Resume playback (used by remote commands)
    func resume() {
        // Startup Controls Hidden also clears the controls a pause brought up.
        let hidesControls = startsWithControlsHidden && !isPlaying && !isRailPanelOpen
        pausedDueToAppInactive = false
        hidePausedPoster()
        if plexStopDelivery?.allowsReplay == true {
            reopenPlexTimeline(at: currentTime)
        }
        requestPlay()
        if hidesControls {
            showControls = false
        } else {
            showControlsTemporarily()
        }
    }

    /// Pause playback (used by remote commands)
    func pause() {
        requestPause()
        showControlsTemporarily()
    }

    // MARK: - Watch Together

    /// A room takes the press, and the SDK drives the player when the relay answers.
    private func requestPlay() {
        if !WatchTogetherCoordinator.shared.play(from: self) { activePlayer_play() }
    }

    private func requestPause() {
        if !WatchTogetherCoordinator.shared.pause(from: self) { activePlayer_pause() }
    }

    /// Set while a guest sits on the last frame waiting for the host's next title.
    private var isParkedAtEnd = false

    var syncPosition: TimeInterval {
        if let ap = aetherPlayer { return ap.precisePosition }
        return player?.currentTime().seconds ?? currentTime
    }

    var syncDuration: TimeInterval { duration }
    var syncIsBuffering: Bool { isBuffering }

    var syncIntendsToPlay: Bool {
        if let ap = aetherPlayer { return ap.intendsToPlay }
        return (player?.rate ?? 0) > 0 || isBuffering
    }

    var syncHasFrame: Bool {
        switch playbackState {
        case .playing, .paused, .buffering, .ended: true
        default: false
        }
    }

    func syncPlay() {
        hidePausedPoster()
        activePlayer_play()
    }

    func syncPause() {
        activePlayer_pause()
    }

    func syncSetRate(_ rate: Float) {
        if let ap = aetherPlayer {
            ap.playbackRate = rate
        } else if let player {
            player.defaultRate = rate
            if player.rate > 0 { player.rate = rate }
        }
    }

    func syncSeek(to time: TimeInterval) async -> TimeInterval? {
        guard let ap = aetherPlayer else {
            await player?.seek(to: CMTime(seconds: time, preferredTimescale: 600))
            return player?.currentTime().seconds
        }
        let outcomes = ap.seekEvents.map { event -> WatchTogetherSeekOutcome in
            switch event.outcome {
            case .began: .began
            case .landed(let rendered): .landed(rendered)
            case .settledElsewhere: .gaveUp
            }
        }.eraseToAnyPublisher()
        return await watchTogetherLanding(of: outcomes) { await ap.seek(to: time) }
    }

    #if DEBUG
    var debugRate: Float { aetherPlayer?.playbackRate ?? player?.rate ?? 0 }
    #endif

    func showWatchTogetherNotice(_ notice: String) {
        showCompatibilityNotice(PlaybackNotice(title: notice, symbol: "person.2.fill"))
    }

    /// Runs the normal ending for a guest that stopped waiting on a host.
    func finishParkedPlayback() {
        guard isParkedAtEnd else { return }
        isParkedAtEnd = false
        Task { await finishPlayback() }
    }

    // MARK: - Active Player Helpers

    private func activePlayer_play() {
        // Starting from a pause buffers by design, like a seek: a few quick Play/Pause
        // presses must not read as repeated stalls and step Auto down to a transcode.
        stallTracker.noteSeekOrLoad(at: Date())
        if let ap = aetherPlayer {
            ap.play()
            return
        }
        player?.play()
    }

    private func activePlayer_pause() {
        if let ap = aetherPlayer {
            ap.pause()
            return
        }
        player?.pause()
    }

    private func handleAetherBufferingChanged(_ buffering: Bool, player: AetherPlayer) {
        guard aetherPlayer === player else { return }

        if buffering {
            updatePlaybackState(.buffering)
            startAetherStallWatchdog(for: player)
        } else if playbackState == .buffering {
            // Not a disarm: the watch ends itself once the clock moves, and the engine's
            // retries flap between waiting and paused without the clock moving (#572).
            updatePlaybackState(player.playbackState)
        }
    }

    private func cancelAetherStallWatchdog() {
        aetherStallWatchdogTask?.cancel()
        aetherStallWatchdogTask = nil
    }

    /// Ticks `StuckPlaybackWatch` while a stall may be under way: a kick at 20 s, then the
    /// transcode or an error 20 s later. Ends once the clock moves while playing.
    private func startAetherStallWatchdog(for player: AetherPlayer) {
        // Re-entry must not restart the clock, or a flapping stall never reaches 20 s.
        guard aetherStallWatchdogTask == nil else { return }

        // A paused session isn't stalled, it's parked, so there is nothing to
        // recover and a recovery kick would be a restart the user never asked
        // for (issue #247).
        guard StallWatchdogPolicy.shouldArm(
            userIntendsToPlay: player.intendsToPlay,
            playbackState: playbackState
        ) else { return }

        aetherStallWatchdogTask = Task { @MainActor [weak self, weak player] in
            var watch = StuckPlaybackWatch()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let player, self.aetherPlayer === player else { return }
                switch self.playbackState {
                case .idle, .ended, .failed:
                    self.aetherStallWatchdogTask = nil
                    return
                default:
                    break
                }

                // Re-checked each tick: the user can pause or the screensaver can take the
                // display, and the kick may rebuild the whole Aether session (#247).
                let watching = StallWatchdogPolicy.shouldKick(
                    userIntendsToPlay: player.intendsToPlay,
                    playbackState: self.playbackState,
                    applicationState: UIApplication.shared.applicationState
                )
                switch watch.tick(now: Date(), position: self.currentTime, watching: watching) {
                case .moving where self.playbackState == .playing && !player.isBuffering:
                    self.aetherStallWatchdogTask = nil
                    return
                case .kick:
                    let time = self.currentTime
                    self.logStuckPlayback("kick", at: time)
                    await player.seek(to: StallWatchdogPolicy.stallKickTarget(currentTime: time))
                    player.play()
                case .giveUp:
                    self.aetherStallWatchdogTask = nil
                    self.logStuckPlayback("give_up", at: self.currentTime)
                    if self.canFallBackToTranscodeAfterOriginalFailure {
                        self.recoverFromOriginalFailure(reason: "aether_stalled")
                        return
                    }
                    let error = PlayerError.networkError("Aether playback stalled while waiting for buffered media")
                    self.errorMessage = error.userFacingDescription
                    self.updatePlaybackState(.failed(error))
                    return
                case .moving, .waiting:
                    break
                }
            }
        }
    }

    /// - Parameter revealsControls: whether the seek should surface the
    ///   transport chrome (the normal reveal-the-scrubber affordance). A marker
    ///   skip taken while the chrome is hidden passes `false` so the jump
    ///   doesn't pop the rail open.
    func seek(to time: TimeInterval, revealsControls: Bool = true, exact: Bool = false) async {
        invalidatePlexCompletion(at: time)
        reopenPlexTimeline(at: time)
        // An absolute seek (scrub commit, marker skip) supersedes any relative
        // one still in flight; the next skip starts from where this lands.
        seekGeneration += 1
        inFlightRelativeSeekTarget = nil
        stallTracker.noteSeekOrLoad(at: Date())
        diagnostics.noteSeek()
        await performSeek(to: time, exact: exact)
        stallTracker.noteSeekOrLoad(at: Date())
        if revealsControls { showControlsTemporarily() }
    }

    private func performSeek(to time: TimeInterval, exact: Bool = false) async {
        if WatchTogetherCoordinator.shared.seek(to: time, from: self) {
            // Back to back skips add up from this target until the relay's seek has begun.
            try? await Task.sleep(nanoseconds: 600_000_000)
        } else if let ap = aetherPlayer {
            await ap.seek(to: time, exact: exact)
        } else {
            await player?.seek(to: CMTime(seconds: time, preferredTimescale: 600))
        }
    }

    func seekRelative(by seconds: TimeInterval) async {
        hidePausedPoster()
        // The skip glyph shows on the press, not after the seek lands.
        let intSeconds = Int(abs(seconds))
        showSeekIndicator(seconds >= 0 ? .forward(intSeconds) : .backward(intSeconds))
        let base = inFlightRelativeSeekTarget ?? currentTime
        let targetTime = max(0, min(base + seconds, duration))
        invalidatePlexCompletion(at: targetTime)
        reopenPlexTimeline(at: targetTime)
        // Show on Skip Back covers skips back of up to `skipBackSubtitleLimit` in total; going past it ends the window.
        // A skip back at 0 moves nowhere: no tick could arm the window, so it would never close.
        if seconds < 0 { replayWindowOpened?.skips += 1 }
        if seconds < 0, targetTime < base, (replayWindow?.invokedAt ?? base) - targetTime > Self.skipBackSubtitleLimit {
            endReplayWindow(reason: "skipped back past the limit")
        } else if seconds < 0, targetTime < base, Self.systemShowsSubtitlesOnSkipBack() {
            openCaptionWindow(until: base, landing: targetTime)
        } else if seconds > 0, let window = replayWindow, targetTime >= window.invokedAt {
            // Skipped forward past the point: done, even if no tick ever armed the window.
            endReplayWindow(reason: "skipped forward past it")
        }
        inFlightRelativeSeekTarget = targetTime
        seekGeneration += 1
        let generation = seekGeneration
        stallTracker.noteSeekOrLoad(at: Date())
        await performSeek(to: targetTime)
        stallTracker.noteSeekOrLoad(at: Date())
        // Only the newest seek clears it; an older one returning late must not
        // drop the base a newer one is still building on.
        if seekGeneration == generation { inFlightRelativeSeekTarget = nil }
        // Refresh the auto-hide timer when the chrome is up; a skip never summons it.
        if showControls { showControlsTemporarily() }
    }

    /// tvOS Settings > Video and Audio > Automatic Subtitles > Show on Skip Back (default on).
    /// No public API: AVKit reads it through this libAccessibility function. Off if absent.
    static let systemShowsSubtitlesOnSkipBack: () -> Bool = {
        guard let lib = dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY),
              let sym = dlsym(lib, "_AXSAutomaticSubtitlesShowOnSkipBack") else { return { false } }
        let read = unsafeBitCast(sym, to: (@convention(c) () -> Int32).self)
        return { read() != 0 }
    }()

    /// Turns subtitles on until playback passes `point` (#329: also opened by
    /// a skip back when the system's Show on Skip Back is on). Extends an open window.
    private func openCaptionWindow(until point: TimeInterval, landing: TimeInterval) {
        if let window = replayWindow {
            replayWindow = window.extended(to: point)
        } else {
            replayWindow = ReplayWindowLogic(invokedAt: point, priorSubtitleTrackId: currentSubtitleTrackId)
            replayWindowOpened = (Date(), 1)
            let shows = currentSubtitleTrackId == nil ? preferredReplaySubtitleTrack() : nil
            noteCaptions("skip-back window opened: back \(Int(point - landing))s from \(Int(point))s, subtitles were "
                + "\(describeSubtitle(currentSubtitleTrackId)), "
                + (shows.map { "showing \(describeSubtitle($0.id))" } ?? (currentSubtitleTrackId == nil ? "no track to show" : "left as they are")))
            if let shows {
                skipBackShowsSubtitles = true
                selectSubtitleTrackWithoutSaving(id: shows.id, reloadsTranscode: false)
            }
        }
    }

    /// A full (non-forced) track in the spoken language, else any non-forced
    /// track, else the first (better to show something than nothing).
    private func preferredReplaySubtitleTrack() -> MediaTrack? {
        let full = subtitleTracks.filter { !$0.isForced }
        if let audio = audioTracks.first(where: { $0.id == currentAudioTrackId }) {
            let spoken = Set(languageCandidates(for: audio).map { $0.lowercased() })
            if let match = full.first(where: { track in
                languageCandidates(for: track).contains { spoken.contains($0.lowercased()) }
            }) { return match }
        }
        return full.first ?? subtitleTracks.first
    }

    /// Called from both the AVPlayer and Aether periodic time-observer
    /// sites alongside `checkMarkers(at:)`. Reverts the active replay
    /// window once playback passes its invocation point.
    private func tickReplayWindow(at time: TimeInterval) {
        guard let existing = replayWindow else { return }
        // Arm first: the window's backward seek happens asynchronously in a
        // Task, so a stale tick can land at/after invokedAt before the seek
        // actually takes effect. Only a tick observed below invokedAt proves
        // the seek landed; only then can a later pass back over invokedAt
        // count as a real revert trigger.
        let window = existing.observing(currentTime: time)
        replayWindow = window
        guard window.shouldRevert(currentTime: time) else { return }
        endReplayWindow(reason: "playback passed the skip point")
    }

    /// Closes the replay window and turns off the subtitles it turned on (#595).
    /// For a seek that leaves the window; a manual pick uses `clearReplayWindow`.
    func endReplayWindow(reason: String = "seek left it") {
        guard let window = replayWindow else { return }
        replayWindow = nil
        skipBackShowsSubtitles = false
        noteReplayWindowEnded(window, reason: reason, reverts: window.priorSubtitleTrackId == nil)
        if window.priorSubtitleTrackId == nil {
            selectSubtitleTrackWithoutSaving(id: nil, reloadsTranscode: false)
            updateCaptionsOnMute()
        }
    }

    /// One line for Send Diagnostics, and one fleet log per window: how it ended and how long it was open.
    private func noteReplayWindowEnded(_ window: ReplayWindowLogic, reason: String, reverts: Bool) {
        let opened = replayWindowOpened
        replayWindowOpened = nil
        let openSeconds = opened.map { Int(Date().timeIntervalSince($0.at)) } ?? -1
        noteCaptions("skip-back window ended (\(reason)) after \(openSeconds)s, skips back: \(opened?.skips ?? 0), "
            + "armed=\(window.armed), " + (reverts ? "subtitles go off" : "subtitles left as they are"))
        SentryBridge.log(.info, "Skip-back captions ended", attributes: [
            "reason": reason, "open_seconds": openSeconds, "skips": opened?.skips ?? 0,
            "armed": window.armed, "reverts": reverts, "route": aetherPlayer != nil ? "aether" : "hls",
        ])
    }

    /// A captions line in the diagnostics log. Track ids, codecs and languages only: never a title.
    private func noteCaptions(_ message: String) {
        DiagLog.notice(.playback, "[captions] \(message) @\(Int(currentTime))s")
    }

    private func describeSubtitle(_ id: Int?) -> String {
        guard let id else { return "off" }
        if id == Self.generatedSubtitleId { return "generated" }
        return Self.describeSubtitle(subtitleTracks.first { $0.id == id }, id: id)
    }

    /// "#3 srt eng" or "#5 hdmv_pgs_subtitle eng forced": what a track is, without its name.
    nonisolated static func describeSubtitle(_ track: MediaTrack?, id: Int) -> String {
        guard let track else { return "#\(id) (not in the list)" }
        return (["#\(id)", track.codec ?? "?", track.languageCode ?? "und"]
            + (track.isForced ? ["forced"] : []) + (track.isHearingImpaired ? ["sdh"] : [])
            + (track.isExternal ? ["sidecar"] : [])).joined(separator: " ")
    }

    /// Shows subtitles while tvOS's Show When Muted applies and puts the prior
    /// choice back after, unless the user picked meanwhile.
    private func updateCaptionsOnMute() {
        guard aetherPlayer != nil else { return }
        if systemCaptionsOnMute.isActive {
            let audio = audioTracks.first { $0.id == currentAudioTrackId }
            if let id = captionsOnMute.activate(
                current: subtitleTracks.first { $0.id == currentSubtitleTrackId },
                tracks: subtitleTracks,
                preferredLanguage: CaptionsOnMuteLogic.language(of: TrackIntentStore.subtitleIntent),
                audioLanguage: audio?.languageCode ?? audio?.language
            ) {
                selectSubtitleTrackWithoutSaving(id: id, reloadsTranscode: false)
            }
        } else if let restore = captionsOnMute.deactivate(currentTrackId: currentSubtitleTrackId) {
            selectSubtitleTrackWithoutSaving(id: restore, reloadsTranscode: false)
        }
    }

    /// Clears any active replay window without reverting subtitles: a manual
    /// pick, teardown, or a new item whose tracks are not the window's.
    private func clearReplayWindow(reason: String) {
        if let window = replayWindow { noteReplayWindowEnded(window, reason: reason, reverts: false) }
        replayWindow = nil
        skipBackShowsSubtitles = false
    }

    /// Publishes the skip for the bar's glyph; with the controls hidden the bar shows alone (AVKit, 3.3s).
    private func showSeekIndicator(_ indicator: SeekIndicator) {
        seekIndicatorTimer?.invalidate()
        if !showControls { showsSkipBar = true }
        seekIndicator = indicator
        seekIndicatorTimer = Timer.scheduledTimer(withTimeInterval: 3.3, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.seekIndicator = nil
                self?.showsSkipBar = false
            }
        }
    }

    // MARK: - Scrubbing

    /// Start or advance scrub speed in given direction via ShuttleGrammar:
    /// click-and-hold enters at level 1, same-direction clicks bump up to the
    /// level 8 cap, opposite-direction clicks step down then cancel. The bar
    /// shows the level as AVKit's scan glyph; rates run 8x to 1536x.
    /// - Parameter forward: true for forward, false for backward
    func scrubInDirection(forward: Bool) {
        hidePausedPoster()
        if !scrub.shuttle(forward: forward) { cancelScrub() }
    }

    func startScrubbing() {
        scrub.start()
    }

    /// Start swipe-based scrubbing (proportional, no speed acceleration)
    func startSwipeScrubbing() {
        hidePausedPoster()
        scrub.start()
    }

    /// Update scrub position by a relative amount (for swipe gestures)
    /// - Parameter seconds: Amount to seek (positive = forward, negative = backward)
    func updateSwipeScrubPosition(by seconds: TimeInterval) {
        if !scrub.isScrubbing { hidePausedPoster() }
        scrub.swipe(by: seconds)
    }

    /// Clickpad-ring rotation scrub; `seekDelta` is already converted from the rotation.
    func handleWheelScrub(by seekDelta: TimeInterval) {
        if !scrub.isScrubbing { hidePausedPoster() }
        scrub.wheel(by: seekDelta)
    }

    func updateScrubPosition(_ time: TimeInterval) {
        scrub.jump(to: time)
    }

    func scrubRelative(by seconds: TimeInterval) {
        scrub.step(by: seconds)
    }

    func commitScrub() async {
        if let target = scrub.commitTarget() {
            endReplayWindow(reason: "scrub")
            await seek(to: target)
            scrub.finish()
            scrubThumbnail = nil
            cancelEngineThumbnail()
        }
    }

    func cancelScrub() {
        scrub.cancel()
        scrubThumbnail = nil
        cancelEngineThumbnail()
        startControlsHideTimer()
    }

    static func scrubThumbnailSource(hasServerThumbnails: Bool) -> ScrubThumbnailSource {
        hasServerThumbnails ? .server : .engine
    }

    /// A Plex part keeps its BIF unless the server answered that it has none;
    /// then the engine takes over for the rest of the item. A provider item
    /// never asks PlexThumbnailService (its Part is a placeholder).
    var currentScrubThumbnailSource: ScrubThumbnailSource {
        guard case .plex = source, !isStacked, let partId = metadata.Media?.first?.Part?.first?.id else { return .engine }
        return Self.scrubThumbnailSource(
            hasServerThumbnails: !PlexThumbnailService.shared.isUnavailable(partId: partId))
    }

    private func loadThumbnail(for time: TimeInterval) {
        if case .provider(let playback) = source {
            Task {
                if let still = await providerScrubPreviews.image(at: time, for: playback) {
                    self.scrubThumbnail = UIImage(cgImage: still)
                } else {
                    self.loadEngineThumbnail(for: time)
                }
            }
            return
        }
        guard currentScrubThumbnailSource == .server else {
            loadEngineThumbnail(for: time)
            return
        }
        guard let partId = metadata.Media?.first?.Part?.first?.id else {
            print("⚠️ No part ID available for thumbnails")
            return
        }

        Task {
            let thumbnail = await PlexThumbnailService.shared.getThumbnail(
                partId: partId,
                time: time,
                serverURL: serverURL,
                authToken: authToken
            )
            // The BIF index just 404'd: this scrub, and every later one, decodes.
            if thumbnail == nil, self.currentScrubThumbnailSource == .engine {
                self.loadEngineThumbnail(for: time)
                return
            }
            self.scrubThumbnail = thumbnail.map(UIImage.init(cgImage:))
        }
    }

    /// Latest wins: while a decode runs, only the newest scrub time is kept,
    /// and the frame that comes back shows even if the scrub has moved on,
    /// since it is the nearest still there is.
    private func loadEngineThumbnail(for time: TimeInterval) {
        pendingEngineThumbnailTime = time
        guard engineThumbnailTask == nil, let player = aetherPlayer else { return }
        engineThumbnailTask = Task { [weak self] in
            while !Task.isCancelled, let self, self.isScrubbing,
                  let wanted = self.pendingEngineThumbnailTime {
                self.pendingEngineThumbnailTime = nil
                let frame = await player.scrubFrame(atSeconds: wanted)
                if !Task.isCancelled, self.isScrubbing, let frame {
                    self.scrubThumbnail = UIImage(cgImage: frame)
                }
            }
            // A cancelled loop was already replaced by cancelEngineThumbnail.
            if !Task.isCancelled { self?.engineThumbnailTask = nil }
        }
    }

    private func cancelEngineThumbnail() {
        engineThumbnailTask?.cancel()
        engineThumbnailTask = nil
        pendingEngineThumbnailTime = nil
    }

    /// Chapter start times in seconds, derived from Plex chapter metadata.
    var chapterStartTimes: [TimeInterval] {
        (metadata.Chapter ?? []).compactMap { chapter in
            chapter.startTimeOffset.map { TimeInterval($0) / 1000.0 }
        }
    }

    /// Snap the scrub position to the next chapter boundary in the
    /// direction of travel (shuttle direction; forward when idle).
    func chapterSnap() {
        guard isScrubbing else { return }
        let forward = scrubSpeed >= 0
        guard let target = ChapterNavigator.snapTarget(
            from: scrubTime, chapterStarts: chapterStartTimes, forward: forward) else { return }
        scrub.jump(to: target)
    }

    /// Preload thumbnails when playback starts
    func preloadThumbnails() {
        // The engine caches its own decodes; prefetching would only pull bytes
        // over the playback link.
        guard currentScrubThumbnailSource == .server else { return }
        if let media = metadata.Media {
            if let firstMedia = media.first, firstMedia.Part == nil {
                print("⚠️ [THUMB] No Part array in media")
            }
        } else {
            print("⚠️ [THUMB] No Media array in metadata")
        }

        guard let partId = metadata.Media?.first?.Part?.first?.id else {
            print("⚠️ No part ID available for thumbnail preload")
            return
        }
        // print("🖼️ Preloading BIF thumbnails for part \(partId)")
        preloadedThumbnailPartId = partId
        PlexThumbnailService.shared.preloadBIF(
            partId: partId,
            serverURL: serverURL,
            authToken: authToken
        )
    }

    /// Drop the outgoing item's BIF. Safe to call when nothing is cached; a
    /// later scrub re-fetches on demand.
    private func releaseThumbnailCache() {
        providerScrubPreviews.clear()
        guard let partId = preloadedThumbnailPartId else { return }
        preloadedThumbnailPartId = nil
        PlexThumbnailService.shared.clearCache(partId: partId)
    }

    // MARK: - Track Selection

    func selectAudioTrack(id: Int) {
        // Delegate the actual pipeline switch to the auto-selection helper,
        // then persist the user's explicit choice as the saved preference so
        // future playback sessions restore it.
        selectAudioTrackWithoutSaving(id: id)

        // Cinema clip picks belong to the clip. Picking the existing intent also leaves it alone.
        if !isPlayingCinemaExtra, let track = audioTracks.first(where: { $0.id == id }),
           TrackIntentResolver.resolveAudio(intent: TrackIntentStore.effectiveAudioIntent, in: audioTracks)?.id != id {
            TrackIntentStore.audioIntent = AudioIntent(from: track)
        }
        // Foreign Audio follows the new language, unless subtitles were turned off for this title.
        if case .foreignAudio = TrackIntentStore.effectiveSubtitleIntent, !subtitlesPickedOff {
            applyGlobalSubtitleIntent()
        }
    }

    /// Select audio track without saving preference (for auto-selection)
    private func selectAudioTrackWithoutSaving(id: Int) {
        if let ap = aetherPlayer {
            ap.selectAudioTrack(id: id)
            currentAudioTrackId = id
            return
        }
        let changed = id != currentAudioTrackId
        currentAudioTrackId = id
        if changed { reloadTranscodeForTrackChange() }
    }

    func selectSubtitleTrack(id: Int?) {
        // User picked a track manually: their choice wins over any active
        // replay window (no later revert-to-prior-track).
        noteCaptions("subtitle pick: \(describeSubtitle(id))")
        clearReplayWindow(reason: "subtitle pick")
        if aetherPlayer != nil, systemCaptionsOnMute.isActive { captionsOnMute.userPicked() }

        // Delegate the actual pipeline switch to the auto-selection helper,
        // then persist the user's explicit choice as the saved preference so
        // future playback sessions restore it.
        selectSubtitleTrackWithoutSaving(id: id)
        // Off holds for this title even where the saved mode would show subtitles.
        subtitlesPickedOff = id == nil

        // Generated subtitles save no preference; they carry on through this session's next items.
        guard id != Self.generatedSubtitleId else {
            generatedSubtitlesPickedOn = metadata.ratingKey
            return
        }
        guard !isPlayingCinemaExtra else { return }
        TrackIntentStore.savePick(
            id.flatMap { id in subtitleTracks.first { $0.id == id } }, audioLanguage: playingAudioLanguage)
    }

    // MARK: - Subtitle Search

    /// Whether the menu offers "Search for Subtitles": the server's rights and providers decide.
    @Published private(set) var subtitleSearchAvailable = false

    private var subtitleSearcher: (any SubtitleSearching)? {
        guard !isPlayingCinemaExtra else { return nil }
        return switch source {
        case .plex:
            metadata.ratingKey.map { PlexSubtitleSearch(serverURL: serverURL, token: authToken, ratingKey: $0) }
        case .provider(let playback):
            // A download would time against the whole title and attach to the first file.
            playback.stack == nil ? ProviderSubtitleSearch(provider: playback.provider, ref: playback.item.ref) : nil
        }
    }

    func refreshSubtitleSearchAvailability() async {
        let generation = itemGeneration
        let available = await subtitleSearcher?.isAvailable() ?? false
        guard generation == itemGeneration else { return }
        subtitleSearchAvailable = available
    }

    func searchSubtitles() async throws -> [SubtitleSearchResult] {
        let language = SubtitleSearchLanguage.alpha2(
            preferred: TrackIntentStore.effectiveSubtitleIntent.language, device: TrackLanguage.device)
        return try await subtitleSearcher?.search(language: language) ?? []
    }

    /// Downloads `result`, waits for the server to list it, then reloads at the
    /// playhead with it on. A reload re-registers every sidecar in the server's order,
    /// which `TrackMerge` pairs on; adding one to the live engine would not.
    func installSubtitle(_ result: SubtitleSearchResult) async {
        guard let searcher = subtitleSearcher else { return }
        let generation = itemGeneration
        var tracks = currentPlexTrackIDs()
        let known = Set(plexSubtitleTracksFromMetadata().map(\.id))
        showCompatibilityNotice(PlaybackNotice(title: String(localized: "Downloading Subtitles…"), symbol: "captions.bubble"))
        do {
            try await searcher.download(result)
            let arrived: MediaTrack?
            if let search = searcher as? PlexSubtitleSearch {
                arrived = try await installedPlexSubtitle(search, known: known, generation: generation)
            } else if let search = searcher as? ProviderSubtitleSearch {
                arrived = try await installedProviderSubtitle(search, known: known, generation: generation)
            } else {
                arrived = nil
            }
            guard generation == itemGeneration else { return }
            guard let arrived else {
                return showCompatibilityNotice(PlaybackNotice(title: String(localized: "Subtitles Didn't Arrive"), symbol: "captions.bubble"))
            }
            TrackIntentStore.savePick(arrived, audioLanguage: playingAudioLanguage)
            tracks.subtitle = .track(arrived.id)
            hideCompatibilityNotice()
            enqueueStreamWork { vm in
                await vm.reloadStream(toOriginal: vm.aetherPlayer != nil, reason: "subtitle_download",
                                      tracks: tracks, restoring: vm.planSnapshot)
            }
        } catch {
            if isCancellationError(error) || generation != itemGeneration { return }
            showCompatibilityNotice(PlaybackNotice(title: String(localized: "Couldn't Download Subtitles"), symbol: "captions.bubble"))
        }
    }

    /// Waits for the sidecar to show on the Plex item, then adopts the fresh version list.
    private func installedPlexSubtitle(_ search: PlexSubtitleSearch, known: Set<Int>, generation: Int) async throws -> MediaTrack? {
        let network = search.network
        for _ in 0..<SubtitleArrival.attempts {
            try await Task.sleep(for: SubtitleArrival.interval)
            let fresh = try await network.getMetadata(serverURL: serverURL, authToken: authToken, ratingKey: search.ratingKey)
            guard generation == itemGeneration else { return nil }
            let media = VersionRanking.select(playingMediaID.map(VersionChoice.source) ?? .best,
                                              in: fresh.Media ?? []).media
            guard let added = media.first?.Part?.first?.Stream?.first(where: {
                $0.isSubtitle && $0.key != nil && !known.contains($0.id)
            }) else { continue }
            metadata.Media = media
            return MediaTrack(from: added)
        }
        return nil
    }

    /// The same for a provider item: its refreshed detail replaces the playing one.
    private func installedProviderSubtitle(_ search: ProviderSubtitleSearch, known: Set<Int>, generation: Int) async throws -> MediaTrack? {
        guard case .provider(var playback) = source else { return nil }
        let sourceID = playback.stream.source.id
        guard let (detail, trackID) = try await search.detailWithNewSubtitle(sourceID: sourceID, known: known),
              generation == itemGeneration,
              let file = detail.mediaSources.first(where: { $0.id == sourceID }) ?? detail.mediaSources.first
        else { return nil }
        playback.detail = detail
        source = .provider(playback)
        metadata = ProviderPlaybackMetadata.make(detail: detail, source: file, extras: playback.extras)
        return plexSubtitleTracksFromMetadata().first { $0.id == trackID }
    }

    /// Native (AVKit) subtitle picker bridge. Track ids ARE engine indices on
    /// the aether route, so a pick from the native picker is the same value our
    /// own picker produces — just forward it.
    func selectAetherSubtitleTrackFromNativePicker(aetherTrackId: Int?) {
        guard aetherPlayer != nil else { return }
        selectSubtitleTrack(id: aetherTrackId)
    }

    /// Whether we've already applied track preferences for this playback session
    private var hasAppliedSubtitlePreference = false
    /// Off was picked for this title, before or during play: the generated
    /// fallback and Foreign Audio's re-resolve stay away.
    private var subtitlesPickedOff = false
    private var hasAppliedAudioPreference = false

    /// The playing tracks, carried through a reload of the same title as Plex stream ids.
    /// Cleared once applied, so the next item resolves from the saved intents.
    private var carriedAudioTrackId: Int?
    private var carriedSubtitleSelection: CarriedSubtitleSelection = .auto

    /// Rebuild `audioTracks` / `subtitleTracks`.
    ///
    /// On aether, `TrackMerge` folds Plex labels into the engine's tracks, so ids
    /// are engine indices. On hls, the tracks and ids are Plex's as-is.
    /// Called from the engine's track publishers too, since either side can arrive first.
    private func updateTrackLists() {
        let previousSubtitleCount = subtitleTracks.count
        let previousAudioCount = audioTracks.count
        // Fresh track ids: a mute session from the old list no longer applies.
        if previousSubtitleCount == 0 { captionsOnMute = CaptionsOnMuteLogic() }

        let plexStreams = metadata.Media?.first?.Part?.first?.Stream ?? []
        let plexAudio = plexStreams.filter { $0.isAudio }.map { MediaTrack(from: $0) }
        let plexSubs = plexStreams.filter { $0.isSubtitle }.map { MediaTrack(from: $0) }

        if let ap = aetherPlayer {
            // Engine list drives membership; Plex supplies the labels. Until the
            // engine reports (empty list), leave the current tracks alone rather
            // than publishing a Plex list whose ids the engine can't accept.
            if !ap.audioTracks.isEmpty {
                audioTracks = TrackMerge.mergeAudio(engine: ap.audioTracks, plex: plexAudio)
            }
            if !ap.subtitleTracks.isEmpty {
                subtitleTracks = TrackMerge.mergeSubtitles(engine: ap.subtitleTracks, plex: plexSubs)
            }
            // Re-read every call: the engine renumbers its tracks mid-session
            // (an audio switch rebuilds them), so its active index is authoritative.
            // Only onto a selection the host already holds (#900).
            if Self.adoptsEngineSubtitle(hostSelection: currentSubtitleTrackId,
                                         silentReadingActive: silentSubtitleTrackId != nil,
                                         showsGenerated: showsGeneratedSubtitles),
               let active = ap.activeSubtitleTrackId {
                if active != currentSubtitleTrackId { noteCaptions("track list rebuilt; taking the engine's active subtitle track") }
                currentSubtitleTrackId = active
            }
            if let active = ap.activeAudioTrackId {
                currentAudioTrackId = active
            }
        } else {
            audioTracks = plexAudio
            subtitleTracks = plexSubs

            // Plex route: seed the current ids from what the transcode was started
            // with, else from the server's stream flags.
            if previousAudioCount == 0 {
                currentAudioTrackId = transcodeTrackIDs?.audio
                    ?? plexStreams.first(where: { $0.isAudio && $0.selected == true })?.id
                    ?? plexAudio.first(where: { $0.isDefault })?.id
                    ?? plexAudio.first?.id
            }
            if previousSubtitleCount == 0 {
                if let subtitle = transcodeTrackIDs?.subtitle {
                    currentSubtitleTrackId = subtitle.trackID
                } else {
                    currentSubtitleTrackId = plexStreams.first(where: { $0.isSubtitle && $0.selected == true })?.id
                        ?? plexSubs.first(where: { $0.isForced })?.id
                        ?? plexSubs.first(where: { $0.isDefault })?.id
                }
            }
        }

        // Apply remembered intent once, when each list first has content.
        if !hasAppliedAudioPreference, !audioTracks.isEmpty, previousAudioCount == 0 {
            hasAppliedAudioPreference = true
            applyAudioPreference()
        }
        if !hasAppliedSubtitlePreference, !subtitleTracks.isEmpty, previousSubtitleCount == 0 {
            hasAppliedSubtitlePreference = true
            applySubtitlePreference()
        }
        syncSilentSubtitleRead()
        updateCaptionsOnMute()
    }

    /// The server's audio pick from the account's language, while no audio language is saved (#382).
    private var plexChosenAudioStreamId: Int? {
        TrackIntentResolver.plexChosenAudioStreamID(in: metadata.Media?.first?.Part?.first?.Stream ?? [],
                                                    hasAudioIntent: TrackIntentStore.audioIntent != nil)
    }

    /// Select the audio the load opened on (`startingTrackSelection`), mapped onto the merged list
    /// and not ranked again (#627). Selects explicitly even when the id already matches: Plex's HLS
    /// session doesn't reliably start on the persisted selection.
    private func applyAudioPreference() {
        let carried = carriedAudioTrackId != nil
        let opened = startingTrackSelection.audio.flatMap(audioTrackMatchingPlexStreamId)
        carriedAudioTrackId = nil
        if let track = TrackIntentResolver.engineAudio(opened: opened, in: audioTracks, carried: carried) {
            selectAudioTrackWithoutSaving(id: track.id)
        } else if let id = currentAudioTrackId, audioTracks.contains(where: { $0.id == id }) {
            selectAudioTrackWithoutSaving(id: id)
        }
    }

    /// Apply saved subtitle preference
    private func applySubtitlePreference() {
        // 1. The selection a reload carried; `.auto` falls through.
        switch carriedSubtitleSelection {
        case .off:
            carriedSubtitleSelection = .auto
            subtitlesPickedOff = true
            noteCaptions("at start: off carried through the reload")
            selectSubtitleTrackWithoutSaving(id: nil)
            return
        case .track(let id):
            // A Plex stream id: resolve it onto the merged list.
            carriedSubtitleSelection = .auto
            if let track = subtitleTrackMatchingPlexStreamId(id) {
                noteCaptions("at start: a track carried through the reload")
                selectSubtitleTrackWithoutSaving(id: track.id)
                return
            }
        case .auto:
            break
        }

        // Generated subtitles carry on to the next item; preferRealSubtitlesOverGenerated decides.
        guard !showsGeneratedSubtitles else { return }

        applyGlobalSubtitleIntent()
    }

    /// The playing audio track's language, for Foreign Audio.
    private var playingAudioLanguage: String? {
        let audio = audioTracks.first { $0.id == currentAudioTrackId }
        return audio?.languageCode ?? audio?.language
    }

    private func applyGlobalSubtitleIntent() {
        // 2. Global subtitle intent, read only: no match means off for this
        //    title, and the stored intent is kept. Only a user pick writes it.
        let match = TrackIntentResolver.resolveSubtitle(intent: TrackIntentStore.effectiveSubtitleIntent,
                                                        in: subtitleTracks, audioLanguage: playingAudioLanguage)
        noteCaptions("saved choice \(TrackIntentStore.effectiveSubtitleIntent), audio \(playingAudioLanguage ?? "und"): "
            + (match.map { describeSubtitle($0.id) } ?? "off"))
        selectSubtitleTrackWithoutSaving(id: match?.id)
    }

    /// Select a subtitle track without persisting intent (auto-selection).
    ///
    /// No id translation: on the aether route `subtitleTracks` ids ARE engine
    /// stream indices (see `TrackMerge`), so the id dispatches straight through.
    /// `reloadsTranscode` false keeps a transient change (the replay window) from restarting a transcode.
    private func selectSubtitleTrackWithoutSaving(id: Int?, reloadsTranscode: Bool = true) {
        let generated = id == Self.generatedSubtitleId
        let wasGenerated = showsGeneratedSubtitles
        if generated || wasGenerated && id == nil {
            // The engine's one selection stays with the filter's unseen read; only a shown track leaves it.
            if !wasGenerated, currentSubtitleTrackId != nil { aetherPlayer?.selectSubtitleTrack(id: nil) }
        } else {
            aetherPlayer?.selectSubtitleTrack(id: id)
        }
        let changed = id != currentSubtitleTrackId
        currentSubtitleTrackId = id
        if generated {
            SpeechModelStore.shared.prepare()
            if !wasGenerated { aetherSubtitleModel.update(cues: []) }
            refreshGeneratedCues()
        } else if wasGenerated {
            generatedCueTask?.cancel()
            aetherSubtitleModel.update(cues: engineCues)
        }
        syncSilentSubtitleRead()
        if changed, reloadsTranscode, aetherPlayer == nil {
            // The old track's captions go now, not when the reloaded transcode is ready.
            stopTranscodeSubtitleReader()
            clearTranscodeSubtitles()
            reloadTranscodeForTrackChange()
        }
    }

    /// Whether a subtitle track the engine reports active is adopted into the host's
    /// current selection. The engine renumbers its tracks mid-session (an audio switch
    /// rebuilds them), so its active index is authoritative, but only onto a pick the
    /// host already holds: a pick appearing while the host holds none is a reload's
    /// default legible selection, and adopting it is what switched subtitles on by
    /// themselves after a stall recovery (#900).
    nonisolated static func adoptsEngineSubtitle(hostSelection: Int?,
                                                 silentReadingActive: Bool,
                                                 showsGenerated: Bool) -> Bool {
        hostSelection != nil && !silentReadingActive && !showsGenerated
    }

    private func plexAudioTracksFromMetadata() -> [MediaTrack] {
        metadata.Media?.first?.Part?.first?.Stream?
            .filter { $0.isAudio }
            .map { MediaTrack(from: $0) } ?? []
    }

    private func plexSubtitleTracksFromMetadata() -> [MediaTrack] {
        metadata.Media?.first?.Part?.first?.Stream?
            .filter { $0.isSubtitle }
            .map { MediaTrack(from: $0) } ?? []
    }

    // MARK: - Plex stream id -> merged track
    //
    // Carried picks and Plex's `selected` flag speak Plex stream ids. On
    // aether, join on the container stream index; sidecars pair by order.

    private func audioTrackMatchingPlexStreamId(_ id: Int) -> MediaTrack? {
        // HLS route: the merged list IS the Plex list, so the id matches directly.
        guard aetherPlayer != nil else {
            return audioTracks.first { $0.id == id }
        }
        // Aether route: join on the container stream index, the key both sides
        // carry (see TrackMerge).
        guard let streamIndex = plexAudioTracksFromMetadata()
            .first(where: { $0.id == id })?.streamIndex else { return nil }
        return audioTracks.first { $0.streamIndex == streamIndex }
    }

    private func subtitleTrackMatchingPlexStreamId(_ id: Int) -> MediaTrack? {
        guard aetherPlayer != nil else {
            return subtitleTracks.first { $0.id == id }
        }
        return TrackMerge.engineTrack(forServer: id, engine: subtitleTracks, server: plexSubtitleTracksFromMetadata())
    }

    // MARK: - Controls Visibility

    func showControlsTemporarily() {
        showControls = true
        startControlsHideTimer()
        hidePausedPoster()
    }

    /// Enter transport-control focus mode. Called on every focus landing in the
    /// rail, so it also restarts the auto-hide timer.
    func enterControlsFocus() {
        guard showControls, !isScrubbing, postVideoState == .hidden else { return }
        controlsFocusActive = true
        startControlsHideTimer()
    }

    /// Leave transport-control focus mode; controls stay visible and
    /// the auto-hide timer restarts.
    func exitControlsFocus() {
        guard controlsFocusActive else { return }
        controlsFocusActive = false
        startControlsHideTimer()
    }

    private func startControlsHideTimer() {
        // Only an open rail panel suspends auto-hide. Do not gate on
        // `controlsFocusActive`: it is true whenever the rail is up (#277).
        guard !isRailPanelOpen else { return }
        controlsTimer?.invalidate()
        controlsTimer = Timer.scheduledTimer(withTimeInterval: controlsHideDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            let mayHide = self.playbackState == .playing
                || (self.playbackState == .paused && !Self.pauseScreenEnabled && !self.isScrubbing)
            Task { @MainActor [weak self] in
                guard let self, mayHide else { return }
                // Re-check at FIRE time: a panel can open after the timer was
                // already armed. The arm-time guard alone leaves that timer running.
                guard !self.isRailPanelOpen else { return }
                withAnimation(.easeOut(duration: 0.3)) {
                    self.showControls = false
                }
            }
        }
    }

    // MARK: - Compatibility Notice

    private func showCompatibilityNotice(_ notice: PlaybackNotice, for seconds: TimeInterval = 5) {
        compatibilityNotice = notice
        compatibilityNoticeTimer?.invalidate()
        compatibilityNoticeTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.compatibilityNotice = nil
        }
    }

    private func hideCompatibilityNotice() {
        compatibilityNoticeTimer?.invalidate()
        compatibilityNoticeTimer = nil
        compatibilityNotice = nil
    }

    // MARK: - Paused Poster Timer

    /// Arms the pause screen's tiers (`pauseScreenSchedule`). No-ops while a rail
    /// panel is open (`isRailPanelOpen`): the pause screen is full-screen and
    /// would show through/around the panel.
    private func startPausedPosterTimer() {
        guard !isRailPanelOpen, Self.pauseScreenEnabled else { return }
        pausedPosterTimers.forEach { $0.invalidate() }
        pausedPosterTimers = Self.pauseScreenSchedule.map { step in
            Timer.scheduledTimer(withTimeInterval: step.delay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.playbackState == .paused, !self.isRailPanelOpen else { return }
                    self.pausePresentation = step.tier
                    // The rail goes unfocusable under the pause screen; hand focus back to
                    // the content anchor so arrows and Select still reach the player.
                    self.controlsFocusActive = false
                }
            }
        }
    }

    /// Cancel the pause-screen timers and drop back to the live frame.
    private func cancelPausedPosterTimer() {
        pausedPosterTimers.forEach { $0.invalidate() }
        pausedPosterTimers = []
        if pausePresentation != .frame { pausePresentation = .frame }
    }

    /// Any control input drops the pause screen; while paused, its timer restarts from now.
    func hidePausedPoster() {
        cancelPausedPosterTimer()
        if playbackState == .paused { startPausedPosterTimer() }
    }

    /// Back from the pause screen: the bare paused frame, and the pause screen
    /// stays down until playback resumes and pauses again.
    func dismissPauseScreen() {
        cancelPausedPosterTimer()
    }

    // MARK: - Marker Detection & Skipping

    /// How many seconds before a marker to show the skip button
    private let markerPreviewTime: TimeInterval = 5.0

    /// Check if current time is within a marker range (or approaching one)
    /// Also triggers post-video summary at credits marker or 45s before end
    func checkMarkers(at time: TimeInterval) {
        // Don't check while scrubbing or if post-video already showing
        guard !isScrubbing, postVideoState == .hidden else { return }

        if isPlayingCinemaExtra {
            offerCinemaSkip()
            return
        }

        // Check recap markers first — a recap precedes the intro in an
        // episode. These exist only via the IntroDB backup (Plex never emits
        // recap), so this loop is a no-op unless the backfill added one.
        for recap in metadata.recapMarkers {
            guard let recapId = recap.id else { continue }
            guard recap.endTimeSeconds > recap.startTimeSeconds else { continue }

            let previewStart = max(0, recap.startTimeSeconds - markerPreviewTime)

            // Reset skip flag if the user rewound before the marker (same
            // starts-at-0 special case as the intro marker below).
            if skippedRecapIds.contains(recapId) {
                if time < previewStart {
                    skippedRecapIds.remove(recapId)
                } else if previewStart == 0 && time < recap.startTimeSeconds + 1.0 && activeMarker == nil {
                    skippedRecapIds.remove(recapId)
                }
            }

            if time >= previewStart && time < recap.endTimeSeconds {
                releaseActiveMarker(unlessItIs: recap)
                handleRecapMarkerActive(recap, currentTime: time)
                return
            }
        }

        // Check intro marker (show 5 seconds early)
        if let intro = metadata.introMarker {
            // Skip malformed markers where end time is not after start time
            guard intro.endTimeSeconds > intro.startTimeSeconds else {
                // Invalid marker data - skip this check
                return
            }

            let previewStart = max(0, intro.startTimeSeconds - markerPreviewTime)

            // Reset skip flag if user rewound before the marker preview window.
            // Special case: when intro starts at 0 (previewStart is also 0), we reset if:
            // 1. User is at the very beginning (within 1 second of start), AND
            // 2. We've already left the marker region (activeMarker is nil)
            // This allows re-triggering after seeking back without causing repeated skips
            // during initial playback.
            if hasSkippedIntro || userDeclinedAutoSkip {
                if time < previewStart {
                    hasSkippedIntro = false
                    userDeclinedAutoSkip = false
                    // Cancel any running countdown
                    cancelSkipCountdownTimer()
                } else if previewStart == 0 && time < intro.startTimeSeconds + 1.0 && activeMarker == nil {
                    hasSkippedIntro = false
                    userDeclinedAutoSkip = false
                    cancelSkipCountdownTimer()
                }
            }

            if time >= previewStart && time < intro.endTimeSeconds {
                releaseActiveMarker(unlessItIs: intro)
                handleMarkerActive(intro, isIntro: true, currentTime: time)
                return
            }
        }

        // Check credits markers - can have multiple (e.g., mid-credits and post-credits)
        // Trigger post-video when the Up Next credits marker starts
        let upNextCredits = PlexPlaybackMarkers.upNextCredits(metadata.creditsMarkers, duration: duration)
        for credits in metadata.creditsMarkers {
            guard let creditsId = credits.id else { continue }

            // Skip malformed markers
            guard credits.endTimeSeconds > credits.startTimeSeconds else { continue }

            let previewStart = max(0, credits.startTimeSeconds - markerPreviewTime)
            let creditsAreValid = PlexPlaybackMarkers.readsAsEndCredits(credits, duration: duration)

            // Reset skip flag if user rewound before the marker
            if skippedCreditsIds.contains(creditsId) {
                if time < previewStart {
                    skippedCreditsIds.remove(creditsId)
                } else if previewStart == 0 && time < credits.startTimeSeconds + 1.0 && activeMarker == nil {
                    skippedCreditsIds.remove(creditsId)
                }
            }

            // Reset post-video trigger if rewound before the Up Next credits
            if let upNextCredits,
               time < max(0, upNextCredits.startTimeSeconds - markerPreviewTime) {
                if hasTriggeredPostVideo { hasTriggeredPostVideo = false }
                if upNextCollapsed { upNextCollapsed = false }
            }

            // Show skip button from the exact credits marker start (no 5s
            // preview lead-in) through the end of the credits — consistent with
            // the native Up Next card, which presents at the marker start. Only
            // show if the credits marker is in a valid position.
            if creditsAreValid && time >= credits.startTimeSeconds && time < credits.endTimeSeconds {
                releaseActiveMarker(unlessItIs: credits)
                handleCreditsMarkerActive(credits, currentTime: time)

                // Trigger post-video summary when FIRST credits marker actually starts
                // (skip button will be hidden by UI when postVideoState != .hidden)
                if credits.id == upNextCredits?.id, opensUpNextAtCredits,
                   time >= credits.startTimeSeconds && !hasTriggeredPostVideo {
                    hasTriggeredPostVideo = true
                    triggerPostVideoTransition()
                }
                if !opensUpNextAtCredits { triggerUpNextBeforeEndIfDue(at: time) }
                return
            }
        }

        // Check commercial markers
        for commercial in metadata.commercialMarkers {
            guard let commercialId = commercial.id else { continue }

            // Skip malformed markers
            guard commercial.endTimeSeconds > commercial.startTimeSeconds else { continue }

            let previewStart = max(0, commercial.startTimeSeconds - markerPreviewTime)

            // Reset skip flag if user rewound before the marker
            // Same special case handling for commercials starting at 0 as intro markers
            if skippedCommercialIds.contains(commercialId) {
                if time < previewStart {
                    skippedCommercialIds.remove(commercialId)
                } else if previewStart == 0 && time < commercial.startTimeSeconds + 1.0 && activeMarker == nil {
                    skippedCommercialIds.remove(commercialId)
                }
            }

            if time >= previewStart && time < commercial.endTimeSeconds {
                releaseActiveMarker(unlessItIs: commercial)
                handleCommercialMarkerActive(commercial, currentTime: time)
                return
            }
        }

        // No credits markers, or credits that play out (#592): Up Next opens one countdown before
        // the end, so autoplay lands at the end. Countdown off opens it at the end. At least 85%
        // watched, for short videos.
        if metadata.creditsMarkers.isEmpty || !opensUpNextAtCredits,
           triggerUpNextBeforeEndIfDue(at: time) {
            return
        }

        // No active marker: clear the pill and reset the per-marker auto-skip
        // decline/countdown so the next marker starts fresh.
        if activeMarker != nil {
            activeMarker = nil
            showSkipButton = false
            userDeclinedAutoSkip = false
            cancelSkipCountdownTimer()
        }
    }

    /// Playback ran from one marker straight into the next: an intro's lead-in starts
    /// before the recap ends, so no tick lands between them to clear the pill. Drop the
    /// old marker (and its countdown) so the new one can take the pill. If the new marker's
    /// handler then shows nothing (kind off, already skipped), the pill simply goes away.
    /// Compares type and start as well as id: backfilled markers share one id per kind.
    private func releaseActiveMarker(unlessItIs marker: PlexMarker) {
        guard let active = activeMarker, !isPlayingCinemaExtra,
              active.type != marker.type || active.id != marker.id
                || active.startTimeOffset != marker.startTimeOffset else { return }
        activeMarker = nil
        showSkipButton = false
        userDeclinedAutoSkip = false
        cancelSkipCountdownTimer()
    }

    /// Handle when playback enters an intro marker range (or preview window)
    /// Auto-skip only triggers when actually inside the marker (at or past startTimeSeconds),
    /// not during the 5-second preview window before the marker starts.
    /// When auto-skip is enabled, shows a countdown to give user a chance to cancel.
    private func handleMarkerActive(_ marker: PlexMarker, isIntro: Bool, currentTime: TimeInterval) {
        // Off in Settings: no pill and no auto-skip (#381).
        let mode = MarkerSkipMode.current(for: "intro")
        guard mode != .off else { return }
        let autoSkipIntro = mode == .automatic

        // Only auto-skip when actually inside the marker (not during preview window)
        // This ensures we use Plex's exact marker timing and don't cut off content
        let insideMarker = currentTime >= marker.startTimeSeconds

        // Auto-skip with a visible countdown when the setting is on. Show the
        // pill first so the countdown has something to render "· N" onto.
        if isIntro && autoSkipIntro && !hasSkippedIntro && insideMarker && !userDeclinedAutoSkip {
            if activeMarker == nil {
                activeMarker = marker
                showSkipButton = true
            }
            if skipCountdownTimer == nil && skipCountdownSeconds == 0 {
                startSkipCountdown(for: marker)
            }
            return
        }

        // Show skip button if not already skipped
        if !hasSkippedIntro && activeMarker == nil {
            activeMarker = marker
            showSkipButton = true
        }
    }

    /// Start the auto-skip countdown for `marker`. Shared by intro/credits/ads;
    /// at 0 it funnels through `skipMarker` (which marks the right skipped set
    /// per type). The pill shows a live "· N" suffix while this runs.
    private func startSkipCountdown(for marker: PlexMarker) {
        skipCountdownSeconds = skipCountdownDelaySeconds

        skipCountdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self = self else {
                    timer.invalidate()
                    return
                }

                self.skipCountdownSeconds -= 1

                if self.skipCountdownSeconds <= 0 {
                    timer.invalidate()
                    self.skipCountdownTimer = nil
                    self.skipCountdownSeconds = 0
                    await self.skipMarker(marker)
                }
            }
        }
    }

    /// Tear down the countdown timer without marking the marker declined —
    /// used by seek-back resets and when the active marker clears.
    private func cancelSkipCountdownTimer() {
        skipCountdownTimer?.invalidate()
        skipCountdownTimer = nil
        skipCountdownSeconds = 0
    }

    /// Menu on the floating pill: hide it until the next marker; the controls still offer it.
    func dismissSkipPill() {
        skipPillDismissed = true
    }

    /// Fades a floating Skip after a while (#768). An auto-skip countdown and Up Next's pill stay.
    /// Called whenever the chrome is re-evaluated, so a running timer is left alone.
    func updateSkipPillFade() {
        guard skipPillOwnsFocus, playbackState != .loading, !upNextCollapsed, skipCountdownSeconds == 0,
              !UIAccessibility.isVoiceOverRunning else {
            skipPillFadeTask?.cancel()
            skipPillFadeTask = nil
            return
        }
        guard skipPillFadeTask == nil else { return }
        skipPillFadeTask = Task { [weak self, skipPillFadeDelay] in
            try? await Task.sleep(for: skipPillFadeDelay)
            guard !Task.isCancelled, let self else { return }
            self.skipPillFadeTask = nil
            self.dismissSkipPill()
        }
    }

    /// Cancel the auto-skip countdown (user pressed Menu during the countdown).
    /// Leaves the manual pill up but declines auto-skip for the current marker.
    func cancelSkipCountdown() {
        guard skipCountdownTimer != nil || skipCountdownSeconds > 0 else { return }

        cancelSkipCountdownTimer()
        userDeclinedAutoSkip = true  // Don't restart the countdown for this marker
    }

    /// Handle when playback enters a credits marker range (or preview window)
    /// Auto-skip only triggers when actually inside the marker (at or past startTimeSeconds).
    private func handleCreditsMarkerActive(_ marker: PlexMarker, currentTime: TimeInterval) {
        // The pill is Up Next's while it's folded there; no credits skip or auto-skip.
        guard let creditsId = marker.id, !upNextCollapsed else { return }

        guard CreditsBehavior.current().showsSkipPill else { return }

        // Credits never auto-skip; the pill is manual.
        if !skippedCreditsIds.contains(creditsId) && activeMarker == nil {
            activeMarker = marker
            showSkipButton = true
        }
    }

    /// Handle when playback enters a recap marker range (or preview window).
    /// Recap markers come from the IntroDB backup; same behaviour as the
    /// other marker kinds.
    private func handleRecapMarkerActive(_ marker: PlexMarker, currentTime: TimeInterval) {
        guard let recapId = marker.id else { return }

        let mode = MarkerSkipMode.current(for: "recap")
        guard mode != .off else { return }
        let autoSkipRecap = mode == .automatic

        // Only auto-skip when actually inside the marker (not during preview window)
        let insideMarker = currentTime >= marker.startTimeSeconds

        // Auto-skip with a visible countdown when the setting is on.
        if autoSkipRecap && !skippedRecapIds.contains(recapId) && insideMarker && !userDeclinedAutoSkip {
            if activeMarker == nil {
                activeMarker = marker
                showSkipButton = true
            }
            if skipCountdownTimer == nil && skipCountdownSeconds == 0 {
                startSkipCountdown(for: marker)
            }
            return
        }

        // Show skip button if not already skipped
        if !skippedRecapIds.contains(recapId) && activeMarker == nil {
            activeMarker = marker
            showSkipButton = true
        }
    }

    /// Handle when playback enters a commercial marker range (or preview window)
    /// Auto-skip only triggers when actually inside the marker (at or past startTimeSeconds).
    private func handleCommercialMarkerActive(_ marker: PlexMarker, currentTime: TimeInterval) {
        guard let commercialId = marker.id else { return }

        let mode = MarkerSkipMode.current(for: "commercial")
        guard mode != .off else { return }
        let autoSkipAds = mode == .automatic

        // Only auto-skip when actually inside the marker (not during preview window)
        let insideMarker = currentTime >= marker.startTimeSeconds

        // Auto-skip with a visible countdown when the setting is on.
        if autoSkipAds && !skippedCommercialIds.contains(commercialId) && insideMarker && !userDeclinedAutoSkip {
            if activeMarker == nil {
                activeMarker = marker
                showSkipButton = true
            }
            if skipCountdownTimer == nil && skipCountdownSeconds == 0 {
                startSkipCountdown(for: marker)
            }
            return
        }

        // Show skip button if not already skipped
        if !skippedCommercialIds.contains(commercialId) && activeMarker == nil {
            activeMarker = marker
            showSkipButton = true
        }
    }

    /// The pill is up: a marker is active, or Up Next is folded into it.
    var showsSkipPill: Bool { showSkipButton || upNextCollapsed }

    /// Skip to end of current marker (called from UI skip button)
    func skipActiveMarker() async {
        guard let marker = activeMarker else { return }
        await skipMarker(marker)
    }

    /// Skip to end of a specific marker
    private func skipMarker(_ marker: PlexMarker) async {
        if isPlayingCinemaExtra {
            await advanceCinemaExtras()
            return
        }
        // Stop any running auto-skip countdown — this funnels both the manual
        // skip (user clicked the pill) and the countdown reaching 0.
        cancelSkipCountdownTimer()
        // Mark as skipped to prevent re-showing button if user seeks back
        if marker.isIntro {
            hasSkippedIntro = true
        } else if marker.isCredits, let creditsId = marker.id {
            skippedCreditsIds.insert(creditsId)
        } else if marker.isCommercial, let commercialId = marker.id {
            skippedCommercialIds.insert(commercialId)
        } else if marker.isRecap, let recapId = marker.id {
            skippedRecapIds.insert(recapId)
        }

        // A marker skip leaves the replay window like any absolute seek.
        endReplayWindow(reason: "marker skip")

        switch MarkerSkipPolicy.outcome(
            isCredits: marker.isCredits,
            markerEnd: marker.endTimeSeconds,
            duration: duration
        ) {
        case .finish:
            // Credits run to the file end, so finish instead of seeking: the
            // engine turns a seek into its end epsilon into `.paused` and never
            // sends `.ended`, which would park the player on the last frame.
            activeMarker = nil
            showSkipButton = false
            activePlayer_pause()
            await finishPlayback()

        case .seek(let target):
            // Intro / recap / ad, or a credits marker that ends mid-stream:
            // ordinary seek, clamped just inside the media.
            // Preserve the chrome state across the skip: if the controls were
            // hidden (the pill owned focus), the jump must NOT pop the rail open;
            // if they were already up, keep them up.
            await seek(to: target, revealsControls: showControls, exact: true)

            // Hide button
            activeMarker = nil
            showSkipButton = false
        }
    }

    /// Label for current skip button
    var skipButtonLabel: String {
        if upNextCollapsed { return String(localized: "Up Next") }
        guard let marker = activeMarker else { return String(localized: "Skip") }
        if isPlayingCinemaExtra {
            return metadata.isCinemaTrailer ? String(localized: "Skip Trailer") : String(localized: "Skip Pre-Roll")
        } else if marker.isIntro {
            return String(localized: "Skip Intro")
        } else if marker.isCredits {
            return String(localized: "Skip Credits")
        } else if marker.isCommercial {
            return String(localized: "Skip Ad")
        } else if marker.isRecap {
            return String(localized: "Skip Recap")
        }
        return String(localized: "Skip")
    }

    /// Pill title. The auto-skip countdown is shown as a left-to-right fill
    /// sweep on the pill (SkipPillButton.beginFill, driven by
    /// PlayerContainerViewController from `skipCountdownSeconds`), not as a
    /// "· N" text suffix — so this is always just the base label.
    var skipButtonDisplayLabel: String {
        skipButtonLabel
    }

    /// True when the skip pill is the lone on-screen affordance — chrome
    /// hidden, not scrubbing, no post-video, live video frame — and should
    /// own focus so a single Select jumps forward. Mirrors
    /// `controlsFocusActive`: while true the SwiftUI content layer releases
    /// focus and `PlayerContainerViewController` routes it to the pill.
    var skipPillOwnsFocus: Bool {
        showsSkipPill
            && !skipPillDismissed
            && !showControls
            && !isScrubbing
            && postVideoState == .hidden
            && pausePresentation == .frame
    }

    /// Puts the chosen version of a server-ordered `Media` array first and records it.
    private func applyVersion(_ choice: VersionChoice, to media: [PlexMedia]?, capKbps: Int? = nil) {
        guard let media, !media.isEmpty else { return }
        let selection = VersionRanking.select(choice, in: media, capKbps: capKbps)
        let playing = playingMediaID
        metadata.Media = selection.media
        playingMediaID = selection.media.first.map { "\($0.id)" }
        // Another version is another file, with its own bars: its start measures it.
        if let playing, playing != playingMediaID { resetLetterbox() }
        playingMediaServerIndex = selection.serverIndex
    }

    private var currentVersionChoice: VersionChoice {
        playingMediaID.map(VersionChoice.source) ?? upNextTier.map(VersionChoice.matchingTier) ?? .best
    }

    /// Up Next plays each episode's best file unless the user picked one; then it keeps that tier.
    func upNextVersionChoice() -> VersionChoice {
        guard pickedVersion else { return .best }
        if upNextTier == nil { upNextTier = playingTier }
        return upNextTier.map(VersionChoice.matchingTier) ?? .best
    }

    /// Resolution tier of the version playing, for Up Next.
    private var playingTier: Int {
        if case .provider(let playback) = source { return VersionRanking.key(playback.stream.source).tier }
        return metadata.Media?.first.map { VersionRanking.key($0).tier } ?? 0
    }

    /// Fetch detailed metadata with markers if not already present
    private func fetchMarkersIfNeeded() async {
        // A provider item's shim already carries markers, chapters and streams.
        guard case .plex = source, let ratingKey = metadata.ratingKey else {
            return
        }

        do {
            let detailedMetadata = try await plexMetadataFetch(serverURL, authToken, ratingKey)
            guard metadata.ratingKey == ratingKey else { return }

            // Update metadata with markers from detailed fetch
            if let markers = detailedMetadata.Marker, !markers.isEmpty {
                metadata.Marker = markers
            }

            // Update chapters (Plex returns these at metadata level, not inside Part)
            if let chapters = detailedMetadata.Chapter, !chapters.isEmpty {
                metadata.Chapter = chapters
            }

            // Update Media (includes Part with stream details)
            // Hub items often lack Part/Stream data
            if let media = detailedMetadata.Media, !media.isEmpty {
                applyVersion(currentVersionChoice, to: media)
            }

            // Fill in missing display info (summary, genres, etc.)
            if metadata.summary == nil { metadata.summary = detailedMetadata.summary }
            if metadata.Genre == nil { metadata.Genre = detailedMetadata.Genre }
            if metadata.contentRating == nil { metadata.contentRating = detailedMetadata.contentRating }
            // External ids (imdb://, tmdb://): the content filter can key its
            // list lookup on them, and hub items arrive without them.
            if metadata.Guid == nil { metadata.Guid = detailedMetadata.Guid }
        } catch {
            print("⏭️ [Skip] Failed to fetch detailed metadata: \(error)")
        }
    }

    /// Adds IntroDB backup markers for kinds Plex didn't provide. Episodes
    /// only (the lookup keys on the show's IMDB id + season/episode). Plex is
    /// authoritative: a kind Plex already emitted is never replaced. Gated by
    /// the "useIntroDB" opt-in at the call site.
    private func backfillMarkersFromIntroDB() async {
        guard metadata.type == "episode",
              let season = metadata.parentIndex,
              let episode = metadata.index else { return }

        let presentKinds = Set((metadata.Marker ?? []).compactMap(\.type))
        let missingKinds = ["intro", "recap", "credits"].filter { !presentKinds.contains($0) }
        guard !missingKinds.isEmpty else { return }

        guard let imdbID = await showIMDBID() else { return }

        let generation = itemGeneration
        let backup = await IntroDBClient().markers(imdbID: imdbID, season: season, episode: episode,
                                                   duration: metadata.duration.map { TimeInterval($0) / 1000 })
        guard generation == itemGeneration else { return }  // item swapped mid-fetch

        let extras = backup.filter { marker in
            guard let type = marker.type else { return false }
            return missingKinds.contains(type)
        }
        guard !extras.isEmpty else { return }
        metadata.Marker = (metadata.Marker ?? []) + extras
    }

    /// The show's IMDB id (e.g. "tt0903747"), resolved from the show-level
    /// metadata's external guids.
    private func showIMDBID() async -> String? {
        guard let showKey = metadata.grandparentRatingKey else { return nil }
        guard let show = try? await PlexNetworkManager.shared.getMetadata(
            serverURL: serverURL,
            authToken: authToken,
            ratingKey: showKey,
            includeGuids: true
        ) else { return nil }
        return show.Guid?
            .compactMap(\.id)
            .first { $0.hasPrefix("imdb://") }?
            .replacingOccurrences(of: "imdb://", with: "")
    }

    // MARK: - Post-Video Handling

    /// Opens Up Next one countdown before the end once 85% is watched; a rewind well before re-arms it.
    @discardableResult
    private func triggerUpNextBeforeEndIfDue(at time: TimeInterval) -> Bool {
        guard duration > 60 else { return false }
        let triggerTime = duration - TimeInterval(autoplayCountdownSetting)
        if time < triggerTime - 10 && hasTriggeredPostVideo {
            hasTriggeredPostVideo = false
            upNextCollapsed = false
        }
        guard time >= triggerTime, time >= duration * 0.85, !hasTriggeredPostVideo else { return false }
        hasTriggeredPostVideo = true
        triggerPostVideoTransition()
        return true
    }

    /// Up Next opens at the credits only for the "Up Next" choice; movies and playlists keep their own path.
    private var opensUpNextAtCredits: Bool {
        playQueue != nil || metadata.type != "episode" || CreditsBehavior.current().showsUpNextAtCredits
    }

    /// Resolve the next episode EARLY (as soon as Aether's AVPlayer is
    /// available) so it's ready by the time handlePlaybackEnded() presents the
    /// EpisodeSummaryOverlay, rather than fetching only at end-of-episode. Runs
    /// once per episode; later currentAVPlayer re-emissions are no-ops.
    private func resolveNextEpisodeEarlyIfNeeded() async {
        guard playQueue == nil, metadata.type == "episode" else { return }
        guard !nextEpisodeResolvedEarly else { return }
        nextEpisodeResolvedEarly = true

        let generation = itemGeneration
        if metadata.parentRatingKey == nil || metadata.index == nil {
            await fetchFullMetadataIfNeeded()
        }
        let next = await fetchNextEpisode()
        guard let next else {
            if generation == itemGeneration { nextEpisodeMissing = true }
            return
        }
        nextEpisode = next
        Task { await preloadNextEpisode() }
        Task { await loadUpNextEpisodes() }
    }

    /// At the credits boundary (or one countdown from the end): enter the Up Next flow.
    private func triggerPostVideoTransition() {
        if WatchTogetherCoordinator.shared.blocksLocalAdvance(self) {
            Task { await markCurrentAsWatched() }
            return
        }
        let generation = itemGeneration, stops = stopCount, timeline = plexTimelineGeneration
        Task {
            guard generation == itemGeneration, stops == stopCount, timeline == plexTimelineGeneration else { return }
            await handlePlaybackEnded()
        }
    }

    /// Ends the play session at EOF or a final-credits skip, keeping the player
    /// available for replay while Up Next is shown. Exits when nothing follows (#264).
    /// Do not fold this into
    /// `handlePlaybackEnded()`: its other caller runs mid-credits and must not exit.
    func finishPlayback() async {
        guard !isSwappingItem else { return }
        if isPlayingCinemaExtra {
            await advanceCinemaExtras()
            return
        }
        // The host decides what follows: the room's next title replaces this player.
        if WatchTogetherCoordinator.shared.blocksLocalAdvance(self) {
            isParkedAtEnd = true
            await markCurrentAsWatched()
            return
        }
        let generation = itemGeneration, stops = stopCount, timeline = plexTimelineGeneration
        if case .plex = source {
            let firstFinish = plexStopDelivery?.allowsReplay != true
            sendTimeline(time: currentTime, state: "stopped", force: true)
            plexStopDelivery?.allowsReplay = true
            if firstFinish { enqueuePlexWatchedReport(force: true) }
            await handlePlaybackEnded(reportsWatched: false)
        } else {
            await handlePlaybackEnded()
        }
        guard generation == itemGeneration, stops == stopCount, timeline == plexTimelineGeneration else { return }
        if postVideoState == .hidden {
            shouldDismiss = true
        }
    }

    func handlePlaybackEnded(reportsWatched: Bool = true) async {
        let isEpisode = metadata.type == "episode"
        // This funnel ends ONE item, and it awaits twice before it commits any
        // state. A swap landing in either gap would otherwise write the
        // outgoing episode's ending onto the incoming one — mark it watched at
        // ~0s and open Up Next for the episode after it.
        let generation = itemGeneration, stops = stopCount, timeline = plexTimelineGeneration

        // Don't re-enter if already showing post-video
        guard postVideoState == .hidden else { return }

        // Movies: no Up Next, just mark watched. A playlist's next entry follows any type.
        // Countdown Off with Credits not Up Next: the episode ends like a movie (#653).
        let endsWithoutUpNext = autoplayCountdownSetting == 0 && !CreditsBehavior.current().showsUpNextAtCredits
        guard playQueue != nil || (isEpisode && !endsWithoutUpNext) else {
            if reportsWatched { await markCurrentAsWatched() }
            return
        }

        // Marked beside the page, so Up Next opens at the credits rather than after
        // the server's replies. A folded Up Next was marked when it first opened.
        if reportsWatched && !upNextCollapsed {
            Task {
                guard generation == self.itemGeneration, stops == self.stopCount, timeline == self.plexTimelineGeneration else { return }
                await self.markCurrentAsWatched()
            }
        }
        upNextCollapsed = false
        postVideoState = .loading

        // TV Show: Only show PostVideo if there's a next episode

        // If parent metadata is missing (e.g., from Continue Watching), fetch full metadata first
        if playQueue == nil, metadata.parentRatingKey == nil || metadata.index == nil {
            await fetchFullMetadataIfNeeded()
        }

        // Fetch next episode
        // Already resolved early (or folded Up Next): no second lookup.
        let resolvedNext: PlexMetadata?
        if playQueue == nil, let known = nextEpisode { resolvedNext = known } else { resolvedNext = await fetchNextEpisode() }
        guard generation == itemGeneration, stops == stopCount, timeline == plexTimelineGeneration else { return }
        nextEpisode = resolvedNext

        // No next episode: Skip PostVideo - just let the video play through
        guard nextEpisode != nil else {
            nextEpisodeMissing = true
            postVideoState = .hidden
            return
        }

        postVideoState = .showingEpisodeSummary

        // Start countdown and preload
        startAutoplayCountdown()
        // Preload next episode in background for instant playback. A provider
        // episode is prepared now, so a failure shows before the countdown fires.
        Task {
            if case .provider = source, let next = nextEpisode {
                if let prepared = await preparedNextProviderPlayback(for: next) {
                    Self.prewarmProviderStream(prepared.stream)
                }
            } else {
                await preloadNextEpisode()
            }
        }
    }

    /// Hub metadata lists every version but not `checkFiles`, so a version whose file is gone
    /// looks playable and can be picked (#645). Re-picks from full metadata when it matters.
    private func checkVersionFilesIfNeeded() async {
        guard case .plex = source, let ratingKey = metadata.ratingKey,
              let media = metadata.Media, media.count > 1,
              !media.contains(where: { $0.Part?.contains { $0.exists != nil } == true }),
              let full = try? await plexMetadataFetch(serverURL, authToken, ratingKey) else { return }
        applyVersion(baseVersionChoice, to: full.Media)
    }

    /// Fetch full metadata if parent keys or Media info are missing (e.g., from Continue Watching)
    private func fetchFullMetadataIfNeeded() async {
        // Plex metadata endpoint; a provider item's ratingKey is not a Plex key.
        guard case .plex = source, let ratingKey = metadata.ratingKey else {
            return
        }

        do {
            let fullMetadata = try await plexMetadataLookup(serverURL, authToken, ratingKey)

            // Update our metadata with the parent keys
            if metadata.parentRatingKey == nil {
                metadata.parentRatingKey = fullMetadata.parentRatingKey
            }
            if metadata.grandparentRatingKey == nil {
                metadata.grandparentRatingKey = fullMetadata.grandparentRatingKey
            }
            if metadata.parentIndex == nil {
                metadata.parentIndex = fullMetadata.parentIndex
            }
            if metadata.grandparentTitle == nil {
                metadata.grandparentTitle = fullMetadata.grandparentTitle
            }
            if metadata.index == nil {
                metadata.index = fullMetadata.index
            }

            // Update Media array if missing (needed for info overlay display)
            if metadata.Media == nil || metadata.Media?.isEmpty == true {
                applyVersion(currentVersionChoice, to: fullMetadata.Media)
            }

            // Carry over external-id guids (fetched via includeGuids=1) so
            // Insights can resolve a show TMDB id. The lightweight metadata the
            // player starts with (e.g. from a hub) usually lacks these.
            if metadata.grandparentGuid == nil {
                metadata.grandparentGuid = fullMetadata.grandparentGuid
            }
            if metadata.parentGuid == nil {
                metadata.parentGuid = fullMetadata.parentGuid
            }
            if metadata.guid == nil {
                metadata.guid = fullMetadata.guid
            }
            if metadata.Guid == nil || metadata.Guid?.isEmpty == true {
                metadata.Guid = fullMetadata.Guid
            }

        } catch {
            print("🎬 [Metadata] Failed to fetch full metadata: \(error)")
        }
    }

    /// Load the current season's episode list for the Up Next panel, sorted
    /// by index. When the current episode is the season finale, appends the
    /// next season's opener (via `fetchNextEpisode()`) so the panel still has
    /// an up-next row to show. No-ops (clears to []) for non-episode content
    /// or on any fetch failure.
    func loadUpNextEpisodes() async {
        let generation = itemGeneration
        guard playQueue == nil else { return }
        guard metadata.type == "episode" else {
            upNextEpisodes = []
            return
        }
        if case .provider(let playback) = source {
            let upNext = await providerUpNext(playback)
            guard generation == itemGeneration else { return }
            var episodes = upNext.season
            // Season finale: the next season's opener is the up-next row.
            if let next = upNext.next, next.parentRef != playback.detail.item.parentRef {
                episodes.append(next)
            }
            upNextEpisodes = episodes.map(ProviderPlaybackMetadata.listing(item:))
            return
        }
        if metadata.parentRatingKey == nil || metadata.index == nil {
            await fetchFullMetadataIfNeeded()
        }
        guard let seasonKey = metadata.parentRatingKey else {
            upNextEpisodes = []
            return
        }
        guard var episodes = await plexSeasonChildren(seasonKey)?
            .filter({ $0.index != nil })
            .sorted(by: { ($0.index ?? 0) < ($1.index ?? 0) }) else {
            guard generation == itemGeneration else { return }
            upNextEpisodes = []
            return
        }
        // Season finale: surface the next season's opener as the up-next row.
        if episodes.last?.ratingKey == metadata.ratingKey {
            let resolved: PlexMetadata?
            if let known = nextEpisode { resolved = known } else { resolved = await fetchNextEpisode() }
            if let next = resolved, next.parentRatingKey != metadata.parentRatingKey {
                episodes.append(next)
            }
        }
        guard generation == itemGeneration else { return }
        upNextEpisodes = episodes
    }

    /// Load cast for the Insights rail panel. TMDB credits are primary
    /// (headshots + character names) when the item resolves to a TMDB id;
    /// falls back to Plex `Role` data (own metadata, then the show's, for
    /// episodes) when TMDB has nothing. On Plex, TMDB's cast is published
    /// at once and again with each person's Discover key from those roles.
    /// No-ops to [] if neither source has cast.
    func loadInsightsCast() async {
        let generation = itemGeneration
        let isMovie = metadata.type == "movie"
        let tmdbId = await insightsTmdbID()
        guard generation == itemGeneration else { return }

        var people: [MediaPerson] = []

        if let tmdbId {
            if metadata.type == "episode",
               let season = metadata.parentIndex, let episode = metadata.index,
               let episodeCast = await TMDBClient.shared.episodeCastCredits(
                   showTmdbId: tmdbId, season: season, episode: episode) {
                people = InsightsCastMapper.mediaPeople(fromTMDB: episodeCast, titleTmdbId: tmdbId, titleIsMovie: false)
            } else {
                let credits = await TMDBClient.shared.castCredits(tmdbId: tmdbId, type: isMovie ? .movie : .tv)
                people = InsightsCastMapper.mediaPeople(fromTMDB: credits, titleTmdbId: tmdbId, titleIsMovie: isMovie)
            }
        }

        if case .plex = source {
            // TMDB's cast shows now; the server's person keys (Known For needs one) follow.
            if !people.isEmpty {
                guard generation == itemGeneration else { return }
                insightsCast = people
            }
            // Hub items carry a truncated Role list (3 on Continue Watching).
            let roles = await insightsFullMetadata()?.Role ?? metadata.Role ?? []
            // An episode asks for the show's roles only when its own leave it short.
            func showRoles() async -> [PlexRole] {
                guard metadata.type == "episode", let showKey = metadata.grandparentRatingKey else { return [] }
                return (try? await PlexNetworkManager.shared.getFullMetadata(
                    serverURL: serverURL, authToken: authToken, ratingKey: showKey))?.Role ?? []
            }
            if people.isEmpty {
                // Plex Role fallback: the item's own roles, then (episodes) the show's.
                people = InsightsCastMapper.mediaPeople(
                    fromPlexRoles: roles.isEmpty ? await showRoles() : roles, serverURL: serverURL,
                    authToken: authToken, titleTmdbId: tmdbId, titleIsMovie: isMovie)
            } else {
                people = InsightsCastMapper.addingPlexKeys(to: people, from: roles)
                if people.contains(where: { $0.tagKey == nil }) {
                    people = InsightsCastMapper.addingPlexKeys(to: people, from: await showRoles())
                }
            }
        }

        // Jellyfin and Emby fallback: the server's own cast, from the detail playback already holds,
        // then (episodes) the show's, from the series detail the TMDB id lookup fetched.
        if people.isEmpty, case .provider(let playback) = source {
            people = playback.detail.cast
            if people.isEmpty, metadata.type == "episode" {
                people = await providerShowDetail(playback)?.cast ?? []
            }
        }

        guard generation == itemGeneration, insightsCast != people else { return }
        insightsCast = people
    }

    /// Load trivia for the Insights panel, with the same tmdb id resolution as
    /// `loadInsightsCast()`. Every failure reads as no trivia.
    func loadInsightsTrivia() async {
        let generation = itemGeneration
        let tmdbId = await insightsTmdbID()
        guard generation == itemGeneration else { return }

        guard let tmdbId else {
            guard generation == itemGeneration else { return }
            insightsTrivia = nil
            suppressedTriviaIDs = []
            return
        }

        let season = metadata.type == "episode" ? metadata.parentIndex : nil
        let episode = metadata.type == "episode" ? metadata.index : nil
        let requestType = (metadata.type == "episode" || metadata.type == "show" || metadata.type == "season")
            ? "tv" : "movie"

        // Resolve the primary result using the 404-vs-error-aware API so we can
        // tell "genuinely uncovered" (safe to trigger generation) apart from a
        // transient network hiccup (never trigger; just retry naturally later).
        var primary: TriviaFetchResult = .unavailable
        switch metadata.type {
        case "episode":
            if let season, let episode {
                primary = await InsightsTriviaClient.shared.episodeTriviaResult(
                    showTmdbId: tmdbId, season: season, episode: episode)
            }
        case "show", "season":
            primary = await InsightsTriviaClient.shared.showTriviaResult(showTmdbId: tmdbId)
        default:
            primary = await InsightsTriviaClient.shared.movieTriviaResult(tmdbId: tmdbId)
        }

        var trivia: TitleTrivia?
        if case .found(let t) = primary, !t.isTombstone {
            trivia = t
        } else {
            // Uncovered (tombstone) or genuinely missing. For episodes, fall
            // back to the show's overall trivia — production/casting facts
            // are still relevant to the viewer even without episode-specific
            // coverage yet.
            if metadata.type == "episode",
               case .found(let showTrivia) = await InsightsTriviaClient.shared.showTriviaResult(showTmdbId: tmdbId),
               !showTrivia.isTombstone {
                trivia = showTrivia
            }
            // Only a genuine 404 warrants asking the pipeline to generate —
            // a tombstone is a definitive "nothing to share" (never
            // re-request it) and a network failure should retry naturally
            // later, never fire a request (Global Constraints).
            if case .notFound = primary {
                triggerGenerationIfNeeded(type: requestType, tmdbId: tmdbId, season: season, episode: episode)
                scheduleInsightsRecheck(type: requestType, tmdbId: tmdbId, season: season, episode: episode)
            }
        }
        let suppressed = await InsightsTriviaClient.shared.suppressedFactIDs()

        guard generation == itemGeneration else { return }
        insightsTrivia = trivia
        suppressedTriviaIDs = suppressed
    }

    /// The TMDB id both Insights sections describe: an episode's SHOW (never the
    /// episode's own guid, which some agents set wrongly), else the item. Hub
    /// items (Continue Watching) arrive without Guid, so a miss reads full metadata.
    private func insightsTmdbID() async -> Int? {
        if let providerEpisode { return await providerShowTmdbID(providerEpisode) }
        if metadata.type == "episode" {
            if let id = metadata.parentShowTmdbId ?? metadata.showTmdbId { return id }
            return await InsightsShowIDResolver.shared.resolve(await resolveShowExternalIDs())
        }
        if let id = metadata.tmdbId { return id }
        return await insightsFullMetadata()?.tmdbId
    }

    /// One full-metadata fetch per item, shared by the cast and trivia loads.
    private var insightsFullMetadataTask: (generation: Int, task: Task<PlexMetadata?, Never>)?

    private func insightsFullMetadata() async -> PlexMetadata? {
        guard case .plex = source, let key = metadata.ratingKey else { return nil }
        if let cached = insightsFullMetadataTask, cached.generation == itemGeneration {
            return await cached.task.value
        }
        let (url, token) = (serverURL, authToken)
        let task = Task {
            try? await PlexNetworkManager.shared.getFullMetadata(serverURL: url, authToken: token, ratingKey: key)
        }
        insightsFullMetadataTask = (itemGeneration, task)
        return await task.value
    }

    /// `.provider` episodes only: the playback, since an episode's own ids are
    /// the episode's and its show's come from the series.
    private var providerEpisode: ProviderPlayback? {
        guard case .provider(let playback) = source, metadata.type == "episode" else { return nil }
        return playback
    }

    /// `.provider` only: the series detail (ids and cast), fetched once per show.
    private var providerShow: (show: MediaItemRef, task: Task<MediaItemDetail?, Never>)?

    /// A provider episode's series detail; nil when the episode has no show or the fetch fails.
    private func providerShowDetail(_ playback: ProviderPlayback) async -> MediaItemDetail? {
        guard let show = playback.item.grandparentRef else { return nil }
        if let cached = providerShow, cached.show == show { return await cached.task.value }
        let provider = playback.provider
        let task = Task { try? await provider.fullDetail(for: show) }
        providerShow = (show, task)
        return await task.value
    }

    /// A provider episode's show TMDB id: the series' own, else resolved from
    /// its tvdb or imdb id. nil when the episode has no show.
    func providerShowTmdbID(_ playback: ProviderPlayback) async -> Int? {
        guard playback.item.grandparentRef != nil else { return nil }
        let ids = await providerShowDetail(playback)?.externalIDs ?? [:]
        return await InsightsShowIDResolver.shared.resolve(ShowExternalIDs(
            tmdb: ids["tmdb"].flatMap { Int($0) },
            tvdb: ids["tvdb"].flatMap { Int($0) },
            imdb: ids["imdb"]
        ))
    }

    /// Gather the show's external ids for an episode. Uses guids already on the
    /// current metadata if present; otherwise fetches the show's metadata (by
    /// grandparentRatingKey, with includeGuids) so a lightweight episode payload
    /// (e.g. from a hub, which carries no guids) still resolves. Best-effort:
    /// returns whatever ids it can find, possibly empty.
    private func resolveShowExternalIDs() async -> ShowExternalIDs {
        let inHand = metadata.showExternalIDs
        if inHand.tmdb != nil || inHand.tvdb != nil || inHand.imdb != nil {
            return inHand
        }
        guard let showKey = metadata.grandparentRatingKey else { return inHand }
        guard let showMeta = try? await PlexNetworkManager.shared.getMetadata(
            serverURL: serverURL, authToken: authToken, ratingKey: showKey, includeGuids: true
        ) else { return inHand }
        // The show payload's own guid/Guid array carries the show's external ids.
        var tmdb = showMeta.guid.flatMap(PlexMetadata.extractTmdbId)
        var tvdb = showMeta.guid.flatMap(PlexMetadata.extractTvdbId)
        var imdb = showMeta.guid.flatMap(PlexMetadata.extractImdbId)
        for g in (showMeta.Guid?.compactMap { $0.id } ?? []) {
            if tmdb == nil { tmdb = PlexMetadata.extractTmdbId(from: g) }
            if tvdb == nil { tvdb = PlexMetadata.extractTvdbId(from: g) }
            if imdb == nil { imdb = PlexMetadata.extractImdbId(from: g) }
        }
        return ShowExternalIDs(tmdb: tmdb, tvdb: tvdb, imdb: imdb)
    }

    /// Fire a one-shot generation request to the pipeline for a title/episode
    /// that returned a genuine 404. Deduped per item-key for the life of this
    /// view model (session) — never re-fires for the same key even across
    /// multiple `loadInsightsTrivia()` calls (e.g. re-entering the panel).
    private func triggerGenerationIfNeeded(type: String, tmdbId: Int, season: Int?, episode: Int?) {
        let key = season != nil && episode != nil
            ? "tv:\(tmdbId):S\(season!)E\(episode!)"
            : "\(type == "movie" ? "movie" : "tv"):\(tmdbId)"
        guard !requestedInsightKeys.contains(key) else { return }
        requestedInsightKeys.insert(key)
        // For an episode the generation title must be the SHOW title, not the
        // episode name (the pipeline searches Wikipedia/Fandom by show). Use
        // grandparentTitle for episodes; fall back to the item title otherwise.
        let requestTitle = (metadata.type == "episode"
            ? (metadata.grandparentTitle ?? metadata.title)
            : metadata.title) ?? ""
        let req = InsightsGenerationRequest(
            type: type == "movie" ? "movie" : "tv", tmdbId: tmdbId,
            season: season, episode: episode,
            title: requestTitle, year: metadata.year)
        Task { await InsightsTriviaClient.shared.requestGeneration(req) }
    }

    /// Back-off for the mid-playback trivia re-check: a quick first probe, then
    /// every ~2 min out to ~20 min, since a cold title can take 10 to 15 min to generate.
    private static let insightsRecheckDelays: [Int] = [20] + Array(repeating: 120, count: 10)

    private func scheduleInsightsRecheck(type: String, tmdbId: Int, season: Int?, episode: Int?) {
        insightsRecheckTask?.cancel()
        let generation = itemGeneration
        insightsRecheckTask = Task { [weak self] in
            for delay in Self.insightsRecheckDelays {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.itemGeneration == generation else { return }
                let result: TriviaFetchResult
                if let season, let episode {
                    result = await InsightsTriviaClient.shared.episodeTriviaResult(
                        showTmdbId: tmdbId, season: season, episode: episode)
                } else if type == "tv" {
                    result = await InsightsTriviaClient.shared.showTriviaResult(showTmdbId: tmdbId)
                } else {
                    result = await InsightsTriviaClient.shared.movieTriviaResult(tmdbId: tmdbId)
                }
                if case .found(let t) = result {
                    await MainActor.run {
                        guard self.itemGeneration == generation else { return }
                        if !t.isTombstone { self.insightsTrivia = t }
                    }
                    return // covered or tombstone: done either way
                }
            }
        }
    }

    /// `.provider` half of the next-episode lookup: the current season's
    /// episodes in order, and the episode after the current one. Every item
    /// returned is registered so its shim maps back to it.
    private func providerUpNext(_ playback: ProviderPlayback) async -> (season: [MediaItem], next: MediaItem?) {
        let generation = itemGeneration
        let task: Task<(season: [MediaItem], next: MediaItem?), Never>
        if let fetch = providerUpNextFetch, fetch.generation == generation {
            task = fetch.task
        } else {
            task = Task { await EpisodePicker.upNext(after: playback.detail.item, provider: playback.provider) }
            providerUpNextFetch = (generation, task)
        }
        let result = await task.value
        if result.season.isEmpty, providerUpNextFetch?.generation == generation {
            providerUpNextFetch = nil
        }
        for item in result.season + [result.next].compactMap({ $0 }) {
            providerEpisodeItems[item.ref.itemID] = item
        }
        return result
    }

    /// A playlist row's still: an episode's frame, otherwise the backdrop.
    static func queueThumbnailURL(for item: MediaItem) -> URL? {
        item.kind == .episode ? item.artwork.thumbnail ?? item.artwork.backdrop
            : item.artwork.backdrop ?? item.artwork.thumbnail
    }

    /// Up Next thumbnail for a provider episode's shim, from its own artwork.
    /// nil on the Plex path, where the views build the Plex URL.
    func providerThumbnailURL(for episode: PlexMetadata) -> URL? {
        // A playlist entry is a listing shell on both sources: its art is the item's.
        if let key = episode.ratingKey,
           let item = playQueue?.entries.first(where: { $0.item.ref.itemID == key })?.item {
            return Self.queueThumbnailURL(for: item)
        }
        guard case .provider = source, let key = episode.ratingKey,
              let item = providerEpisodeItems[key] else { return nil }
        return item.artwork.thumbnail ?? item.artwork.backdrop
    }

    /// The season's episodes, one request per item however many callers ask.
    private func plexSeasonChildren(_ seasonKey: String) async -> [PlexMetadata]? {
        let generation = itemGeneration
        let task: Task<[PlexMetadata]?, Never>
        if let fetch = plexSeasonFetch, fetch.generation == generation, fetch.key == seasonKey {
            task = fetch.task
        } else {
            let (serverURL, authToken) = (serverURL, authToken)
            task = Task {
                try? await PlexNetworkManager.shared.getChildren(
                    serverURL: serverURL, authToken: authToken, ratingKey: seasonKey)
            }
            plexSeasonFetch = (generation, seasonKey, task)
        }
        let result = await task.value
        if result == nil, plexSeasonFetch?.generation == generation, plexSeasonFetch?.key == seasonKey {
            plexSeasonFetch = nil
        }
        return result
    }

    /// Fetch the next episode for TV shows
    func fetchNextEpisode() async -> PlexMetadata? {
        // A playlist plays its next entry, any type. No side effects: the swap advances.
        if let playQueue {
            return playQueue.next.map { ProviderPlaybackMetadata.listing(item: $0.item) }
        }
        if case .provider(let playback) = source {
            return await providerUpNext(playback).next.map(ProviderPlaybackMetadata.listing(item:))
        }

        // Check if next episode was prefetched
        // The cache holds the selected server's ratingKeys; another server's can collide.
        if let ratingKey = metadata.ratingKey, PlexAuthManager.shared.selectedServerURL == serverURL,
           let cached = PlexDataStore.shared.getCachedNextEpisode(for: ratingKey) {
            return cached
        }

        guard let seasonKey = metadata.parentRatingKey,
              let currentIndex = metadata.index else {
            print("🎬 [PostVideo] FAILED: No season key or episode index")
            return nil
        }

        let networkManager = PlexNetworkManager.shared

        do {
            // Get all episodes in current season
            guard let episodes = await plexSeasonChildren(seasonKey) else {
                print("🎬 [PostVideo] Failed to fetch next episode: season request failed")
                return nil
            }

            // Sort episodes by index and find the next one after current
            let sortedEpisodes = episodes
                .filter { $0.index != nil }
                .sorted { ($0.index ?? 0) < ($1.index ?? 0) }

            // Find episodes with index greater than current, take the first one
            if let nextEp = sortedEpisodes.first(where: { ($0.index ?? 0) > currentIndex }) {
                return nextEp
            }

            // End of season - try next season
            guard let showKey = metadata.grandparentRatingKey,
                  let seasonIndex = metadata.parentIndex else {
                return nil
            }

            let seasons = try await networkManager.getChildren(
                serverURL: serverURL,
                authToken: authToken,
                ratingKey: showKey
            )

            // Sort seasons by index and find the next one after current
            let sortedSeasons = seasons
                .filter { $0.index != nil }
                .sorted { ($0.index ?? 0) < ($1.index ?? 0) }

            guard let nextSeason = sortedSeasons.first(where: { ($0.index ?? 0) > seasonIndex }),
                  let nextSeasonKey = nextSeason.ratingKey else {
                return nil
            }

            let nextSeasonEpisodes = try await networkManager.getChildren(
                serverURL: serverURL,
                authToken: authToken,
                ratingKey: nextSeasonKey
            )

            // Get first episode of next season (sorted by index)
            let sortedNextSeasonEps = nextSeasonEpisodes
                .filter { $0.index != nil }
                .sorted { ($0.index ?? 0) < ($1.index ?? 0) }

            if let firstEp = sortedNextSeasonEps.first {
                return firstEp
            }

            return nil
        } catch {
            print("🎬 [PostVideo] Failed to fetch next episode: \(error)")
            return nil
        }
    }

    /// Start autoplay countdown timer
    /// The Countdown setting in seconds: 5 when unset, 0 when off.
    private var autoplayCountdownSetting: Int {
        UserDefaults.standard.object(forKey: "autoplayCountdown") == nil
            ? AutoplayCountdown.fiveSeconds.rawValue
            : UserDefaults.standard.integer(forKey: "autoplayCountdown")
    }

    func startAutoplayCountdown() {
        let countdownSetting = autoplayCountdownSetting

        // 0 means disabled
        guard countdownSetting > 0 else {
            return
        }
        // Autoplay Limit: past it, Up Next waits for the remote.
        guard AutoplayLimit.current.allowsAutoplay(afterEpisodesInARow: episodesInARow) else { return }

        countdownSeconds = countdownSetting
        // The ring draws remaining/total, so it needs the RESOLVED setting.
        // Re-reading the raw default at the ring is what broke it:
        // `integer(forKey:)` answers 0 for a key nobody has written, and
        // nothing writes this one until the user visits the picker — so on a
        // default install the arc trimmed to zero and never moved.
        countdownTotalSeconds = countdownSetting
        isCountdownPaused = false

        countdownTimer?.invalidate()
        let generation = itemGeneration, stops = stopCount
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.itemGeneration, stops == self.stopCount,
                      self.countdownTimer?.isValid == true else { return }
                guard !self.isCountdownPaused else { return }

                self.countdownSeconds -= 1

                if self.countdownSeconds <= 0 {
                    self.countdownTimer?.invalidate()
                    await self.playNextEpisode(autoplayed: true)
                }
            }
        }
    }

    /// Preload the next episode's stream URL and metadata for instant playback
    private func preloadNextEpisode() async {
        // Plex only: a provider episode is prepared at the credits
        // (`preparedNextProviderPlayback`) and warmed by `prewarmProviderStream`.
        guard case .plex = source else { return }
        guard let next = nextEpisode, let ratingKey = next.ratingKey else { return }

        let networkManager = PlexNetworkManager.shared

        // Fetch full metadata with markers
        do {
            let fullMetadata = try await plexMetadataFetch(serverURL, authToken, ratingKey)
            preloadedNextMetadata = fullMetadata
        } catch {
            print("🎬 [Preload] Failed to fetch metadata: \(error)")
            preloadedNextMetadata = next
        }

        // A transcode would never read the warmed bytes.
        guard nextEpisodePlaysOriginal else { return }

        // Build stream URL for next episode, from the same choice the swap makes,
        // so the warmed URL is the file that plays.
        let metadata = preloadedNextMetadata ?? next
        let nextMedia = VersionRanking.select(upNextVersionChoice(), in: metadata.Media ?? []).media.first
        if let partKey = nextMedia?.Part?.first?.key {
            preloadedNextStreamURL = networkManager.buildPlaybackDirectPlayURL(
                serverURL: serverURL,
                authToken: authToken,
                partKey: partKey
            )
            // Must be the SAME builder the load uses: these headers are the
            // prewarm adoption key below, and a hand-copied duplicate that
            // drifts from `rivuletDirectPlayHeaders()` warms bytes the load
            // then refuses to take, silently and with no symptom but a slow
            // start.
            preloadedNextStreamHeaders = rivuletDirectPlayHeaders()
            if let preloadedURL = preloadedNextStreamURL {
                let headers = preloadedNextStreamHeaders
                Task(priority: .utility) {
                    // Warms the opening bytes; the next `load()` of this exact
                    // URL and headers reads them from memory.
                    await AetherPlayer.prewarm(url: preloadedURL, headers: headers)
                }
            }
        }
    }

    /// Warms the opening bytes of a prepared Jellyfin or Emby episode, as `preloadNextEpisode`
    /// does for Plex, so the swap's `load()` reads them from memory. Only a stream that goes to
    /// Aether, with the route's own URL and headers: they are the prewarm's adoption key, and a
    /// transcode would never read the bytes.
    static func prewarmProviderStream(_ stream: StreamInfo) {
        guard case .aether(let url, let headers)? = initialRoutes(for: stream)?.primary else { return }
        let httpHeaders = headers ?? [:]
        Task(priority: .utility) { await AetherPlayer.prewarm(url: url, headers: httpHeaders) }
    }

    /// Clear preloaded data
    private func clearPreloadedData() {
        preloadedNextStreamURL = nil
        preloadedNextStreamHeaders = [:]
        preloadedNextMetadata = nil
        nextProviderPrepare = nil
        nextEpisodeError = nil
    }

    /// `.provider` only: the next episode's playback. One prepare per target,
    /// shared by the countdown start and the swap; a failure is shown and
    /// forgotten, so Play Now asks again.
    @discardableResult
    private func preparedNextProviderPlayback(for next: PlexMetadata) async -> ProviderPlayback? {
        guard case .provider(let playback) = source else { return nil }
        let generation = itemGeneration
        let key = next.ratingKey ?? ""
        let task: Task<ProviderPlayback?, Never>
        if let pending = nextProviderPrepare, pending.key == key {
            task = pending.task
        } else if let item = providerEpisodeItems[key] {
            let provider = playback.provider
            let version = upNextVersionChoice()
            let quality = sessionQuality
            let throughput = lastThroughput
            task = Task {
                do {
                    return try await ProviderPlayback.prepare(item: item, provider: provider, version: version,
                                                              quality: quality, throughput: throughput,
                                                              awaitingExtras: false)
                } catch {
                    print("🎬 [PostVideo] Next provider episode failed to prepare: \(error)")
                    return nil
                }
            }
            nextProviderPrepare = (key, task)
        } else {
            showNextEpisodeError()
            return nil
        }
        let prepared = await task.value
        guard generation == itemGeneration else { return nil }
        if prepared == nil {
            if nextProviderPrepare?.key == key { nextProviderPrepare = nil }
            showNextEpisodeError()
        }
        return prepared
    }

    /// Stops the countdown and says why. The post-video page shows it; with
    /// no page up (a pick from the Up Next panel) it shows as a notice.
    private func showNextEpisodeError() {
        let message = playQueue == nil ? String(localized: "Couldn't load the next episode.") : String(localized: "Couldn't load the next item.")
        nextEpisodeError = message
        cancelCountdown()
        if postVideoState == .hidden { showCompatibilityNotice(PlaybackNotice(title: message, symbol: "exclamationmark.circle")) }
    }

    /// Cancel countdown but stay on summary
    func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        isCountdownPaused = true
    }

    /// Play a specific episode from the Up Next panel. Reuses the full
    /// playNextEpisode() reset path (filmstrip/replay/marker/generation reset)
    /// by substituting the target as the resolved next episode. Note this
    /// still marks the CURRENT episode watched — same semantics as advancing
    /// normally, even when jumping ahead or back within the season.
    func playEpisode(_ episode: PlexMetadata) async {
        // A playlist pick goes by position, through `playQueueEntry(at:)`.
        guard playQueue == nil, episode.ratingKey != metadata.ratingKey else { return }
        // Any in-flight preload was for the previously-resolved `nextEpisode`,
        // not this target — discard it so playNextEpisode() doesn't splice in
        // the wrong episode's metadata/stream URL.
        preloadedNextMetadata = nil
        preloadedNextStreamURL = nil
        preloadedNextStreamHeaders = [:]
        nextEpisode = episode
        await playNextEpisode()
    }

    /// Plays the playlist entry at `index`, by position, so a repeated title still plays.
    func playQueueEntry(at index: Int) async {
        guard let playQueue, playQueue.entries.indices.contains(index), index != playQueue.index else { return }
        preloadedNextMetadata = nil
        preloadedNextStreamURL = nil
        preloadedNextStreamHeaders = [:]
        nextEpisode = ProviderPlaybackMetadata.listing(item: playQueue.entries[index].item)
        await playNextEpisode(queueIndex: index)
    }

    /// Whether something may follow this item: a playlist's next entry, or for an episode the
    /// next one, assumed until a lookup finds none. Not every route resolves it early (the `hls`
    /// route never does), so waiting for the resolve would leave Siri's "next episode" off.
    var hasNextItem: Bool {
        if let playQueue { return playQueue.next != nil }
        if nextEpisode != nil { return true }
        return metadata.type == "episode" && !isPlayingCinemaExtra && !nextEpisodeMissing
    }

    /// Siri's "next episode" (the system's next-track command), from anywhere in the episode:
    /// plays what Up Next would, resolving it first when that hasn't happened yet. Before the
    /// credits the episode it leaves stays resumable, as a playlist pick does.
    func skipToNextItem() async {
        guard !isSwappingItem else { return }
        if let playQueue {
            // By position: a pick that failed can leave `nextEpisode` on another entry.
            guard let entry = playQueue.next else { return }
            nextEpisode = ProviderPlaybackMetadata.listing(item: entry.item)
        } else if nextEpisode == nil {
            guard metadata.type == "episode", !isPlayingCinemaExtra else { return }
            let generation = itemGeneration
            if metadata.parentRatingKey == nil || metadata.index == nil {
                await fetchFullMetadataIfNeeded()
            }
            let next = await fetchNextEpisode()
            guard generation == itemGeneration, !isSwappingItem else { return }
            guard let next else {
                nextEpisodeMissing = true
                return
            }
            nextEpisode = next
        }
        await playNextEpisode(skipped: true)
    }

    /// Play the next episode. `autoplayed` is the countdown running out; any
    /// other start comes from the remote and begins a new run.
    /// `queueIndex` is a playlist jump; nil moves a playlist on by one. `skipped` is Siri's
    /// "next episode": like a jump, it leaves an item it didn't reach the end of resumable.
    func playNextEpisode(autoplayed: Bool = false, queueIndex: Int? = nil, skipped: Bool = false) async {
        guard let next = nextEpisode else { return }
        if WatchTogetherCoordinator.shared.blocksLocalAdvance(self) {
            showCompatibilityNotice(PlaybackNotice(title: String(localized: "Only the host can change what's playing."), symbol: "person.2.fill"))
            return
        }
        // A provider swap awaits its provider first, so a second call (the
        // countdown and a Play Now press) must not start another one.
        guard !isSwappingItem else { return }
        let stops = stopCount

        // Everything below runs while the OUTGOING episode is still playing.
        // See `isSwappingItem`.
        isSwappingItem = true
        defer { isSwappingItem = false }

        // A provider episode's stream comes before anything is torn down: if
        // the provider can't serve it, the current episode plays on.
        var nextProviderPlayback: ProviderPlayback?
        // Plex playlist target's metadata, held locally: a preload for another entry can land at any await.
        var queuePlexMetadata: PlexMetadata?
        if case .provider = source {
            nextEpisodeError = nil
            let stops = stopCount
            guard let prepared = await preparedNextProviderPlayback(for: next) else { return }
            // The player was closed while the provider answered.
            guard stops == stopCount else { return }
            nextProviderPlayback = prepared
        } else if playQueue != nil, let key = next.ratingKey {
            if let preloaded = preloadedNextMetadata, preloaded.ratingKey == key, preloaded.Media?.isEmpty == false {
                queuePlexMetadata = preloaded
            } else {
                let stops = stopCount
                let fetched = try? await plexMetadataFetch(serverURL, authToken, key)
                guard stops == stopCount else { return }
                guard let fetched, fetched.Media?.isEmpty == false else { return showNextEpisodeError() }
                queuePlexMetadata = fetched
            }
        }

        // A step-down or track reload for the outgoing episode must not land on the next one.
        streamWorkTask?.cancel()
        longStallTask?.cancel()
        longStallTask = nil

        // A playlist pick or a skip before the credits leaves the item resumable: stopped at the playhead, not watched.
        let reachedEnd = (queueIndex == nil && !skipped) || hasTriggeredPostVideo || postVideoState != .hidden
        if case .provider = source {
            await stopProviderReporter(at: currentTime)
            guard stops == stopCount else { return }
            if reachedEnd { await markCurrentAsWatched() }
            guard stops == stopCount else { return }
        } else if !isPlayingCinemaExtra {
            sendTimeline(time: currentTime, state: "stopped", force: true)
            let delivery = plexStopDelivery, wasWatched = watchedItemGeneration == itemGeneration
            let restoreWatched = reachedEnd || wasWatched || delivery?.requiresWatchedUpdate == true
            let ratingKey = metadata.ratingKey, reporter = plexProgressReporter, server = plexServer
            let playsBefore = metadata.viewCount ?? 0
            playbackReports.enqueue {
                guard let ratingKey else { return }
                if restoreWatched, !wasWatched || delivery?.requiresWatchedUpdate == true {
                    let marked = await reporter.markAsWatched(ratingKey: ratingKey, playsBefore: playsBefore, server: server)
                    delivery?.requiresWatchedUpdate = !marked
                }
                if let pending = delivery?.pendingReport {
                    await reporter.retryStoppedReport(pending, ratingKey: ratingKey,
                                                      server: server, restoreWatched: restoreWatched, playsBefore: playsBefore)
                }
            }
        }
        let outgoingReports = playbackReports.tail

        // Stop countdown and reset all countdown state
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownSeconds = 0
        isCountdownPaused = false
        episodesInARow = autoplayed ? episodesInARow + 1 : 1

        upNextCollapsed = false
        postVideoState = .hidden

        if let nextProviderPlayback {
            // Source, display shim and reporter move together; the outgoing
            // reporter was stopped above.
            metadata = ProviderPlaybackMetadata.make(
                detail: nextProviderPlayback.detail,
                source: nextProviderPlayback.stream.source,
                extras: nextProviderPlayback.extras
            )
            setProviderStream(nextProviderPlayback)
        } else {
            // Preloaded metadata has markers. Choose before the swap: the choice may read the outgoing file.
            let version = cinemaFeatureVersion ?? upNextVersionChoice()
            metadata = queuePlexMetadata ?? preloadedNextMetadata ?? next
            // The movie's turn: from here timeline, watched state and Up Next apply again.
            if metadata.ratingKey == cinemaFeature?.ratingKey {
                cinemaFeature = nil
                cinemaFeatureVersion = nil
            }
            playingMediaID = nil
            playingMediaServerIndex = 0
            baseVersionChoice = version
            applyVersion(version, to: metadata.Media)
        }
        duration = Self.metadataDuration(metadata)
        plexPlaybackSessionIdentifier = UUID().uuidString
        plexStopDelivery = nil
        // metadata isn't @Published (its ratingKey is the only identity
        // signal), so bump this explicitly for anything that caches
        // per-item state and needs to reset across the swap.
        itemGeneration += 1
        // An Off picked on the last title does not carry over (#432).
        subtitlesPickedOff = false
        if let queueIndex { playQueue?.jump(to: queueIndex) } else { playQueue?.advance() }
        providerTargetSourceID = nil
        // Work queued for the outgoing item never runs, so nothing else clears this.
        trackReloadQueued = false
        // Nothing has played on the new item yet, so nothing can have ended.
        currentItemHasStarted = false
        // Clear stale Up Next rows from the outgoing episode's season; the
        // resolve-early hook repopulates them for the new episode.
        upNextEpisodes = []
        // Clear the outgoing item's cast; the container's $itemGeneration
        // sink reloads it for the new episode.
        insightsCast = []
        // Same for trivia — the container's $itemGeneration sink reloads
        // it for the new episode via loadInsightsTrivia().
        insightsTrivia = nil
        suppressedTriviaIDs = []
        // Cancel any in-flight re-check for the outgoing item; loadInsightsTrivia()
        // schedules a fresh one for the new item if needed.
        insightsRecheckTask?.cancel()
        insightsRecheckTask = nil
        // Release the outgoing episode's BIF; preloadThumbnails() loads the new
        // one. Without this a binge retains every episode's trickplay frames.
        releaseThumbnailCache()

        // Re-resolve the title logo for the new episode.
        fetchTitleLogoIfNeeded()

        // A series episode starts at 0; a playlist entry at its own resume point.
        startOffset = playQueue == nil ? nil : ProviderPlayer.plexStartOffset(metadata, fromBeginning: false)
        currentTime = startOffset ?? 0

        // Reset skip tracking for new episode — but keep hasTriggeredPostVideo = true
        // until after startPlayback() completes. The old time observer can emit stale
        // time values (from the previous episode's position) during the async transition.
        // If hasTriggeredPostVideo were false, checkMarkers could immediately re-trigger
        // post-video using the stale time against the new episode's credits markers.
        hasSkippedIntro = false
        skippedCreditsIds.removeAll()
        skippedCommercialIds.removeAll()
        skippedRecapIds.removeAll()
        // checkMarkers pauses under the Up Next card, so the outgoing credits marker
        // would keep the pill on the new episode and skip its credits on a press.
        activeMarker = nil
        showSkipButton = false
        offerCinemaSkip()

        // Clear any replay window left open from the previous episode — its
        // invokedAt is a timestamp on episode N's timeline, meaningless (and
        // dangerously coincidental) on episode N+1's, and would otherwise
        // silently revert subtitles mid-scene with no relationship to any
        // action the user took in the new episode.
        clearReplayWindow(reason: "next item")

        // Reset auto-skip countdown state
        cancelSkipCountdownTimer()
        userDeclinedAutoSkip = false
        nextEpisode = nil
        chapterThumbnails = [:]

        // New episode: allow the early next-episode resolve to run again.
        nextEpisodeResolvedEarly = false
        nextEpisodeMissing = false
        upNextEpisodesLoaded = false

        // Ensure next episode has required metadata for subsequent next-up detection
        if metadata.parentRatingKey == nil || metadata.index == nil {
            await fetchFullMetadataIfNeeded()
        }
        guard stops == stopCount, !Task.isCancelled else { return }

        // New metadata requires a fresh route/URL plan unless a preloaded URL is provided.
        resetPreparedStreamContext()
        // Stopped only once the new item has replaced it, so the old item never fails mid-swap.
        let outgoingTranscode = plexSessionId
        plexSessionId = nil
        defer { if let outgoingTranscode { stopTranscode(sessionId: outgoingTranscode, after: outgoingReports) } }

        // Use preloaded stream URL if available, otherwise prepare fresh
        // The warmed URL is written with its metadata, so a matching key means it is this item's file.
        if let preloadedURL = preloadedNextStreamURL, nextEpisodePlaysOriginal,
           preloadedNextMetadata?.ratingKey == metadata.ratingKey {
            streamURL = preloadedURL
            streamHeaders = preloadedNextStreamHeaders
            qualityChoice = .original
            activeStreamPlan = .original
            stallTracker = StallTracker()
        } else {
            await ensureStreamURLPrepared()
        }
        guard stops == stopCount, !Task.isCancelled else { return }

        // Clear preloaded data
        clearPreloadedData()

        // The track intent resolves again on the new item (#445).
        hasAppliedAudioPreference = false
        hasAppliedSubtitlePreference = false
        audioTracks = []
        subtitleTracks = []

        // The swap reuses this AetherPlayer, so the engine replaces the item on
        // a layer that is already on screen. Without this the outgoing item is
        // detached before the incoming one is ready and the viewer sees a black
        // frame between episodes. The request is consumed by the load inside
        // startPlayback().
        aetherPlayer?.prepareForItemReplacement()

        // Start playback — new time observer starts with time ≈ 0 after this returns
        await startPlayback()
        guard stops == stopCount, !Task.isCancelled else { return }
        isSwappingItem = false
        reportPlaybackState(playbackState)

        // Safe to allow post-video detection now: the old time observer has been
        // replaced and time values reflect the new episode's actual position.
        hasTriggeredPostVideo = false
        // Loading may return before the new transport rolls; only a real start arms the end funnel.
        currentItemHasStarted = playbackState == .playing
        if pendingCinemaAdvanceGeneration == itemGeneration {
            pendingCinemaAdvanceGeneration = nil
            await advanceCinemaExtras()
        }
    }

    /// Dismiss post-video overlay and return to fullscreen video
    /// Note: Does NOT reset hasTriggeredPostVideo - that prevents re-triggering while still in the credits.
    /// The flag is only reset when seeking backwards past the trigger point or starting new content.
    func dismissPostVideo() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        upNextCollapsed = false
        postVideoState = .hidden
        nextEpisode = nil
        countdownSeconds = 0
        isCountdownPaused = false
        // Don't reset hasTriggeredPostVideo here - prevents immediate re-trigger
        clearPreloadedData()
    }

    /// Back or Dismiss on Up Next. With a next episode the page folds into the pill and the
    /// credits play on; the next episode and its preload stay. Otherwise it closes.
    func closePostVideo() {
        guard postVideoState == .showingEpisodeSummary, nextEpisode != nil else {
            dismissPostVideo()
            return
        }
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownSeconds = 0
        isCountdownPaused = false
        cancelSkipCountdownTimer()
        // Before the state: the container reads it when the page leaves.
        upNextCollapsed = true
        postVideoState = .hidden
    }

    /// The Up Next pill: the page comes back, with no countdown (the viewer asked for it).
    func reopenUpNext() {
        guard upNextCollapsed, nextEpisode != nil else { return }
        upNextCollapsed = false
        postVideoState = .showingEpisodeSummary
    }

    // MARK: - Navigation

    /// Navigate to the current episode's season
    func navigateToSeason() {
        guard let seasonKey = metadata.parentRatingKey else { return }
        stopPlayback()
        dismissPostVideo()
        NotificationCenter.default.post(
            name: .navigateToContent,
            object: nil,
            userInfo: ["ratingKey": seasonKey, "type": "season"]
        )
    }

    /// Navigate to the current episode's show
    func navigateToShow() {
        guard let showKey = metadata.grandparentRatingKey else { return }
        stopPlayback()
        dismissPostVideo()
        NotificationCenter.default.post(
            name: .navigateToContent,
            object: nil,
            userInfo: ["ratingKey": showKey, "type": "show"]
        )
    }

    // MARK: - Progress Tracking

    func reportPlaybackProgress(time: TimeInterval, force: Bool = false) {
        guard !isPlayingCinemaExtra, !isSwappingItem else { return }
        timeline.tick(time, force: force)
    }

    private func reportTrakt(_ state: PlaybackTimeline.State, at time: TimeInterval) {
        switch source {
        case .provider(let playback):
            TraktScrobbler.shared.report(playback.item, detail: playback.detail, provider: playback.provider,
                                         state: state, at: time, duration: duration)
        case .plex:
            let serverURL = serverURL, token = authToken, showKey = metadata.grandparentRatingKey
            let providerID = TraktScrobbler.shared.plexProviderID(for: serverURL)
            TraktScrobbler.shared.report(metadata, server: .plex, providerID: providerID, state: state, at: time) {
                guard let showKey, !serverURL.isEmpty, let show = try? await PlexNetworkManager.shared.getMetadata(
                    serverURL: serverURL, authToken: token, ratingKey: showKey, includeGuids: true) else { return [:] }
                return TraktScrobbleItem.ids(guids: (show.Guid ?? []).compactMap(\.id) + [show.guid].compactMap { $0 })
            }
        }
    }

    private func timelineReport(_ state: PlaybackTimeline.State, at time: TimeInterval) -> @MainActor () async -> ServerSessionChange? {
        reportTrakt(state, at: time)
        if case .provider = source {
            let reportState: String
            switch state {
            case .playing:
                reportState = providerReporterStarted ? "playing" : "start"
                providerReporterStarted = true
                providerIsPaused = false
            case .paused:
                providerIsPaused = true
                providerReporterStarted = true
                reportState = "paused"
            case .buffering:
                providerReporterStarted = true
                reportState = providerIsPaused ? "paused" : "playing"
            case .stopped: reportState = "stopped"
            }
            let report = prepareProviderReport(reportState, at: time)
            if state == .stopped {
                providerReporter = nil
                providerReporterStarted = false
            }
            return report ?? { nil }
        }
        return preparePlexReport(time: time, state: state.rawValue, force: true) ?? { nil }
    }

    @discardableResult
    private func sendTimeline(time: TimeInterval, state: String, force: Bool) -> Task<Void, Never>? {
        guard let report = preparePlexReport(time: time, state: state, force: force) else { return playbackReports.tail }
        return timeline.enqueue(report)
    }

    private func preparePlexReport(time: TimeInterval, state: String, force: Bool) -> (@MainActor @Sendable () async -> ServerSessionChange?)? {
        guard !isPlayingCinemaExtra, !waitingForCinemaMovieToStart, !serverEndedPlayback else { return nil }
        if state == "stopped" {
            if plexStopDelivery == nil { plexStopDelivery = PlexStopDelivery() }
            timeline.close()
        } else if plexTimelineStopped || (isReloadingStream && state != "buffering") {
            return nil
        }
        let stopDelivery = state == "stopped" ? plexStopDelivery : nil
        guard stopDelivery?.delivered != true else { return nil }
        let generation = itemGeneration
        let wasWatched = watchedItemGeneration == generation || stopDelivery?.requiresWatchedUpdate == true
        let ratingKey = metadata.ratingKey ?? "", duration = duration, server = plexServer
        let sessionIdentifier = plexPlaybackSessionIdentifier
        let reporter = plexProgressReporter
        return {
            guard stopDelivery?.delivered != true else { return nil }
            let result: PlexProgressReporter.ProgressResult
            if let pending = stopDelivery?.pendingReport {
                result = await reporter.send(pending)
            } else {
                result = await reporter.reportProgress(
                    ratingKey: ratingKey, time: time, duration: duration, state: state,
                    forceReport: force, sessionIdentifier: sessionIdentifier, server: server)
            }
            if case .failed(let pending) = result { stopDelivery?.pendingReport = pending }
            guard case .sent(let change) = result else { return nil }
            stopDelivery?.delivered = true
            stopDelivery?.pendingReport = nil
            if state == "stopped" { stopDelivery?.requiresWatchedUpdate = wasWatched }
            return change
        }
    }

    private var plexCompletionBoundary: TimeInterval {
        if let credits = PlexPlaybackMarkers.upNextCredits(metadata.creditsMarkers, duration: duration) {
            return credits.startTimeSeconds
        }
        if metadata.creditsMarkers.isEmpty, duration > 60, opensUpNextAtCredits {
            return max(duration - TimeInterval(autoplayCountdownSetting), duration * 0.85)
        }
        return duration * WatchProgressPolicy.completionThreshold
    }

    private func invalidatePlexCompletion(at time: TimeInterval) {
        guard case .plex = source, !plexTimelineStopped,
              watchedItemGeneration == itemGeneration, time.isFinite, duration > 0,
              time < plexCompletionBoundary else { return }
        watchedItemGeneration = nil
        hasTriggeredPostVideo = false
        upNextCollapsed = false
        plexTimelineGeneration += 1
    }

    func reopenPlexTimeline(at time: TimeInterval) {
        guard case .plex = source, plexTimelineStopped,
              playbackState == .ended || plexStopDelivery?.allowsReplay == true,
              !isSwappingItem, !shouldDismiss, time < duration,
              aetherPlayer != nil || player != nil else { return }
        if case .failed = playbackState { return }
        guard let ratingKey = metadata.ratingKey else { return }
        sendTimeline(time: currentTime, state: "stopped", force: true)
        plexTimelineGeneration += 1
        if time < plexCompletionBoundary {
            watchedItemGeneration = nil
            hasTriggeredPostVideo = false
            upNextCollapsed = false
        } else if plexStopDelivery?.requiresWatchedUpdate == true {
            watchedItemGeneration = itemGeneration
        }
        plexStopDelivery = nil
        let mediaIndex: Int?
        if case .aether = activeRoute {
            // The same session: the engine's file reads still name it, and under a new id they
            // were an untracked session Plex timed out every few minutes (#880, PMS 1.43.6).
            rivuletFallbackURL = nil
            rivuletFallbackHeaders = [:]
            mediaIndex = playingMediaServerIndex
        } else {
            mediaIndex = nil
        }
        timeline.begin()
        beginPlexPlaybackSession(ratingKey: ratingKey, mediaIndex: mediaIndex, resetReporting: true)
    }

    private func beginPlexPlaybackSession(ratingKey: String, mediaIndex: Int?, resetReporting: Bool = false) {
        let sessionIdentifier = plexPlaybackSessionIdentifier
        let reporter = plexProgressReporter, server = plexServer
        let generation = itemGeneration
        directPlayRefused = false
        playbackReports.enqueue { [weak self] in
            let refused = await reporter.beginPlaybackSession(
                ratingKey: ratingKey, mediaIndex: mediaIndex,
                sessionIdentifier: sessionIdentifier, resetReporting: resetReporting, server: server)
            if refused { self?.serverRefusedDirectPlay(generation: generation) }
        }
    }

    /// The decision arrived saying no. A load still racing it gives way (`runAetherLoadWithDeadline`);
    /// a fallback that already finished gets its notice now.
    private func serverRefusedDirectPlay(generation: Int) {
        guard generation == itemGeneration else { return }
        directPlayRefused = true
        diagnostics.step("direct_play_refused")
        if hasAttemptedRivuletHLSFallback, !isAttemptingRivuletHLSFallback { showDirectPlayRefusedNotice() }
    }

    private func showDirectPlayRefusedNotice() {
        showCompatibilityNotice(ServerRefusal.directPlayRefusedNotice(convertingTo: fallbackStep), for: 7)
    }

    /// What the transcode asks for when it stands in for the file, from the user's quality setting.
    private var fallbackStep: QualityStep? {
        QualityDecision.fallbackStep(setting: qualityChoice, measuredKbps: lastThroughput?.kbps)
    }

    /// The server took back direct play mid-play (#572): its transcode carries on from the playhead.
    private func serverWithdrewDirectPlay(_ reason: String) {
        guard canFallBackToTranscodeAfterOriginalFailure else { return endForServerTermination(reason) }
        recoverFromOriginalFailure(reason: "direct_play_withdrawn")
        showDirectPlayRefusedNotice()
    }

    /// The server stopped this stream (dashboard Stop, paused too long): stop and show its reason (#403).
    private func endForServerTermination(_ reason: String) {
        if case .failed = playbackState { return }
        serverEndedPlayback = true
        timeline.close()
        DiagLog.notice(.playback, "Plex server terminated the session")
        stopPlayback()
        errorMessage = reason
        updatePlaybackState(.failed(.serverTerminated(reason)))
    }

    /// A playback state change, as the timeline sees it.
    func reportPlaybackState(_ newState: UniversalPlaybackState) {
        guard !isPlayingCinemaExtra, !serverEndedPlayback, !isSwappingItem else { return }
        if case .plex = source, plexTimelineStopped { return }
        if case .provider = source, providerReporter == nil { return }
        switch newState {
        case .playing:
            waitingForCinemaMovieToStart = false
            timeline.transportChanged(.playing)
        case .paused: timeline.transportChanged(.paused, hasStarted: currentItemHasStarted)
        case .buffering, .loading:
            guard currentItemHasStarted || providerReporterStarted else { return }
            timeline.transportChanged(.buffering, hasStarted: true)
        case .ended:
            if currentItemHasStarted || providerReporterStarted { timeline.stop(at: currentTime) }
        default: timeline.transportChanged(.other)
        }
    }

    /// Final report when the player goes away: stopped, watched past 90%,
    /// then a refresh so the surfaces repaint.
    func reportFinalProgress() async {
        await reportFinalProgress(time: currentTime, duration: duration)
    }

    func reportFinalProgress(time: TimeInterval, duration: TimeInterval) async {
        guard !isPlayingCinemaExtra, !waitingForCinemaMovieToStart else { return }
        // The server ended the session: nothing to report, but its watch state may have moved.
        guard !serverEndedPlayback else {
            await TraktScrobbler.shared.drain()
            NotificationCenter.default.post(name: .plexDataNeedsRefresh, object: nil)
            return
        }
        if case .provider(let playback) = source {
            await stopProviderReporter(at: time)
            if duration > 0 && time / duration > 0.9 {
                try? await PlaybackReportTimeout.run(for: providerReportTimeout) {
                    try await playback.provider.markPlayed(playback.item.ref)
                }
            }
            await TraktScrobbler.shared.drain()
            NotificationCenter.default.post(name: .plexDataNeedsRefresh, object: nil)
            return
        }

        let generation = itemGeneration, timeline = plexTimelineGeneration
        let wasWatched = watchedItemGeneration == generation || plexStopDelivery?.requiresWatchedUpdate == true
        let restoreWatched = wasWatched || (duration > 0 && time / duration > 0.9)
        let ratingKey = metadata.ratingKey, server = plexServer, playsBefore = metadata.viewCount ?? 0
        let stopped = sendTimeline(time: time, state: "stopped", force: true)
        let delivery = plexStopDelivery
        await stopped?.value
        await TraktScrobbler.shared.drain()
        guard generation == itemGeneration, timeline == plexTimelineGeneration else { return }
        if restoreWatched { await markCurrentAsWatched() }
        if let pending = delivery?.pendingReport, let ratingKey {
            await plexProgressReporter.retryStoppedReport(pending, ratingKey: ratingKey,
                                                          server: server, restoreWatched: restoreWatched, playsBefore: playsBefore)
        }

        await plexPlaybackRefresh()
    }

    /// Send `stopped` once for the current play session, even if it never
    /// started: the provider ends its encoding on it.
    private func stopProviderReporter(at position: TimeInterval) async {
        await enqueueProviderStop(at: position)?.value
    }

    @discardableResult
    private func enqueueProviderStop(at position: TimeInterval) -> Task<Void, Never>? {
        timeline.close()
        let report = prepareProviderReport("stopped", at: position)
        providerReporter = nil
        providerReporterStarted = false
        guard let report else { return playbackReports.tail }
        return playbackReports.enqueue { _ = await report() }
    }

    private func prepareProviderReport(_ state: String, at position: TimeInterval) -> (@MainActor @Sendable () async -> ServerSessionChange?)? {
        guard let reporter = providerReporter else { return nil }
        let ledger = providerReportLedger, key = providerReportingKey, timeout = providerReportTimeout
        return {
            try? await PlaybackReportTimeout.run(for: timeout) { @MainActor in
                switch state {
                case "start": await ledger.open(key, make: { reporter }, position: position)
                case "stopped": await ledger.stop(key, make: { reporter }, fallback: position, finalPosition: position)
                default: await ledger.report(key, make: { reporter }, state: state, time: position)
                }
            }
            return nil
        }
    }

    /// Mark current content as watched (for use before transitioning to next episode)
    func markCurrentAsWatched() async {
        guard !isPlayingCinemaExtra, !waitingForCinemaMovieToStart else { return }
        // A provider session stays open: this runs at the credits while the
        // video keeps playing, and `stopped` would end the server session
        // (and a transcode) under it. `.ended`, exit and the swap stop it.
        if case .provider(let playback) = source {
            try? await PlaybackReportTimeout.run(for: providerReportTimeout) {
                try await playback.provider.markPlayed(playback.item.ref)
            }
            NotificationCenter.default.post(name: .plexDataNeedsRefresh, object: nil)
            return
        }
        await enqueuePlexWatchedReport()?.value
    }

    @discardableResult
    private func enqueuePlexWatchedReport(force: Bool = false) -> Task<Void, Never>? {
        guard let ratingKey = metadata.ratingKey, !ratingKey.isEmpty else { return playbackReports.tail }
        guard force || watchedItemGeneration != itemGeneration || plexStopDelivery?.requiresWatchedUpdate == true else {
            return playbackReports.tail
        }
        watchedItemGeneration = itemGeneration
        plexStopDelivery?.requiresWatchedUpdate = false
        let server = plexServer, reporter = plexProgressReporter, generation = itemGeneration
        let timeline = plexTimelineGeneration, stopDelivery = plexStopDelivery, playsBefore = metadata.viewCount ?? 0
        return playbackReports.enqueue { [weak self] in
            let marked = await reporter.markAsWatched(ratingKey: ratingKey, playsBefore: playsBefore, server: server)
            stopDelivery?.requiresWatchedUpdate = !marked
            if !marked, self?.watchedItemGeneration == generation, self?.plexTimelineGeneration == timeline {
                self?.watchedItemGeneration = nil
            }
        }
    }

    // MARK: - Cleanup

    deinit {
        // Clean up AVPlayer time observer (must happen synchronously in deinit)
        if let timeObserver = _timeObserverForCleanup, let player = _playerForCleanup {
            player.removeTimeObserver(timeObserver)
        }

        controlsTimer?.invalidate()
        countdownTimer?.invalidate()
        seekIndicatorTimer?.invalidate()
        skipCountdownTimer?.invalidate()
        aetherStallWatchdogTask?.cancel()
        insightsRecheckTask?.cancel()
        if let observer = appBackgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = appBecameActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = appResignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = itemDidPlayToEndObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        // Clean up Siri user activity
        userActivity?.resignCurrent()
        userActivity?.invalidate()

        // Ensure screensaver is re-enabled when player is deallocated
        Task { @MainActor in
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

// MARK: - Navigation Notifications

extension Notification.Name {
    /// Posted when player requests navigation to a specific content item
    /// userInfo contains: "ratingKey" (String), "type" (String: "show", "season", "movie")
    static let navigateToContent = Notification.Name("navigateToContent")
}

/// The server's decision refused the file while Aether was still opening it.
private struct DirectPlayRefusedError: Error {}
