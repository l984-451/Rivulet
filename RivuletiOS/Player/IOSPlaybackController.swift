// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import AVKit
import Combine
import SwiftUI
import UIKit

/// One playing item: what the full-screen player shows and what the system
/// controls drive. Plex VOD and Live TV each provide one.
@MainActor
protocol IOSPlaybackSession: AnyObject {
    var player: AetherPlayer { get }
    var nowPlayingItem: IOSNowPlaying.Item { get }
    /// Set by the controller; call it when `nowPlayingItem` changes (next episode, channel switch).
    var onItemChange: (() -> Void)? { get set }
    func begin() async
    /// Final reporting. The controller stops the player afterwards.
    func end()
    func screen(_ controller: IOSPlaybackController) -> AnyView
}

/// App-level owner of the active player, Picture in Picture and Now Playing,
/// so PiP outlives the full-screen view. Starting PiP dismisses the player,
/// PiP's restore button re-presents it, and closing PiP ends playback.
@MainActor
final class IOSPlaybackController: NSObject, ObservableObject {
    /// One for the app: the phone's screens and the CarPlay scene start the same player.
    static let shared = IOSPlaybackController()

    @Published var isPresented = false {
        didSet { updateExternalScreen() }
    }
    /// True while an external screen has the picture and the device shows only the controls.
    @Published private(set) var isOnExternalScreen = false {
        didSet { session?.player.setScreenMirrored(isOnExternalScreen) }
    }
    /// The one window showing the player, by scene id. nil while there is none (CarPlay).
    @Published private(set) var playerWindow: String?
    /// The window last touched: the one where Play was pressed.
    var touchedWindow: String?
    @Published private(set) var session: (any IOSPlaybackSession)?
    @Published private(set) var isPictureInPicturePossible = false
    @Published private(set) var isPictureInPictureActive = false
    /// True while a play is preparing; a second press in that window is ignored.
    @Published private(set) var isPreparing = false
    /// Why the last play failed, for the host's alert.
    @Published var playbackError: String? {
        didSet { if playbackError != nil { errorWindow = pickWindow() } }
    }
    private(set) var errorWindow: String?

    /// Needed by Plex sessions; set at launch, because CarPlay can start the app with no window.
    weak var plex: PlexSession?

    /// The engine surface, kept here so it survives the view while PiP runs.
    private(set) var surface: UIView?
    private var pip: AVPictureInPictureController?
    private var pipUsesSampleBuffer = false
    private var pipPossibleObservation: AnyCancellable?
    private var isRestoring = false
    private let history = PlaybackHistoryRecorder()
    private let nowPlaying = IOSNowPlaying()
    private var cancellables = Set<AnyCancellable>()
    private var windowClosing: AnyCancellable?
    private weak var externalScene: UIWindowScene?
    private var externalWindow: UIWindow?

    private override init() {
        super.init()
        windowClosing = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
            .compactMap { ($0.object as? UIWindowScene)?.session.persistentIdentifier }
            .sink { [weak self] in self?.windowClosed($0) }
    }

    // MARK: - Caller API

    /// Plays a Plex item full screen; a playlist's `queue` replaces Up Next. A caller that loaded
    /// first passes the `window` Play was pressed in: another may have been touched since.
    func play(_ request: PlexPlaybackRequest, queue: PlayQueue<PlexMetadata>? = nil, in window: String? = nil) {
        guard let plex else { return }
        start(IOSPlexPlayback(request: request, plex: plex, queue: queue), in: window)
    }

    func setPreparing(_ preparing: Bool) { isPreparing = preparing }

    func fail(_ message: String, in window: String?) {
        playbackError = message
        errorWindow = pickWindow(window)
    }

    func start(_ newSession: any IOSPlaybackSession, in window: String? = nil) {
        end()
        // Music yields to a film and does not start over one (`MusicQueue.videoOwnsNowPlaying`).
        NotificationCenter.default.post(name: .plexPlaybackStarted, object: nil)
        session = newSession
        history.begin(kind: Self.historyKind(newSession))
        let player = newSession.player
        let surface = AetherPlayer.makeRenderSurface()
        player.bind(surface: surface)
        self.surface = surface
        // A Live session's item changes with each programme; only Plex's next item is a new play.
        let itemIsPlay = newSession is IOSPlexPlayback
        newSession.onItemChange = { [weak self] in
            if itemIsPlay, (self?.session as? IOSPlexPlayback)?.cinemaClip == nil { self?.history.begin(kind: "vod") }
            self?.startNowPlaying()
        }
        observe(player)
        (newSession as? IOSPlexPlayback)?.$nextEpisode
            .sink { [weak self] in self?.nowPlaying.hasNext = $0 != nil }
            .store(in: &cancellables)
        startNowPlaying()
        playerWindow = pickWindow(window)
        isPresented = true
        Task { await newSession.begin() }
    }

    // MARK: - Windows

    private var windowScenes: [UIWindowScene] {
        UIApplication.shared.appScenes
    }

    private var playerWindowIsOpen: Bool {
        windowScenes.contains { $0.session.persistentIdentifier == playerWindow }
    }

    private func pickWindow(_ pressed: String? = nil) -> String? {
        let onScreen = windowScenes.filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        return PlaybackWindow.pick(touched: pressed ?? touchedWindow,
                                   onScreen: onScreen.map(\.session.persistentIdentifier),
                                   connected: windowScenes.map(\.session.persistentIdentifier))
    }

    /// A window opened: it takes a player that has none.
    func windowOpened(_ id: String) {
        if !playerWindowIsOpen { playerWindow = id }
    }

    /// The player's own window closed with others still open: the video goes with it.
    private func windowClosed(_ id: String) {
        guard id == playerWindow, isPresented, !isPictureInPictureActive,
              windowScenes.contains(where: { $0.session.persistentIdentifier != id }) else { return }
        close()
    }

    /// Close button: ends playback and leaves the screen.
    func close() {
        end()
        isPresented = false
    }

    /// Swipe down: keep playing in PiP when possible, otherwise close.
    func dismissGesture() {
        if session?.player.state == .playing, isPictureInPicturePossible {
            startPictureInPicture()
        } else {
            close()
        }
    }

    func startPictureInPicture() {
        pip?.startPictureInPicture()
    }

    /// Ends the session: final reports, player stop, PiP and Now Playing torn down.
    func end() {
        guard let session else { return }
        NotificationCenter.default.post(name: .plexPlaybackStopped, object: nil)
        history.end(.userExit, position: session.player.currentTime)
        session.end()
        if let surface { session.player.unbind(surface: surface) }
        session.player.stop()
        surface = nil
        pip?.stopPictureInPicture()
        pip?.delegate = nil
        pip = nil
        pipPossibleObservation = nil
        isPictureInPicturePossible = false
        isPictureInPictureActive = false
        nowPlaying.stop()
        cancellables.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
        self.session = nil
        updateExternalScreen()
    }

    /// The full-screen cover went away without the close button (PiP start excluded).
    /// A window whose player moved to another window has nothing to end.
    func presentationDismissed(in window: String?) {
        if window == playerWindow, !isPictureInPictureActive { end() }
    }

    // MARK: - External screen

    func externalScreenConnected(_ scene: UIWindowScene) {
        externalScene = scene
        updateExternalScreen()
    }

    func externalScreenDisconnected(_ scene: UIScene) {
        guard scene === externalScene else { return }
        externalScene = nil
        updateExternalScreen()
    }

    /// Gives the picture to the external screen while the player is open. With no window there, iOS mirrors.
    private func updateExternalScreen() {
        guard let externalScene, let session, let surface, isPresented else {
            guard externalWindow != nil else { return }
            externalWindow?.isHidden = true
            externalWindow = nil
            isOnExternalScreen = false
            return
        }
        guard externalWindow == nil else { return }
        isOnExternalScreen = true
        let window = UIWindow(windowScene: externalScene)
        window.rootViewController = UIHostingController(
            rootView: IOSPlayerPicture(player: session.player, surface: surface, isExternal: true).ignoresSafeArea().background(.black))
        externalWindow = window
        window.isHidden = false
    }

    // MARK: - Observation

    private static func historyKind(_ session: any IOSPlaybackSession) -> String {
        session is IOSLivePlayback ? "live" : "vod"
    }

    private func observe(_ player: AetherPlayer) {
        player.$state
            .removeDuplicates()
            .filter { [weak self] _ in (self?.session as? IOSPlexPlayback)?.cinemaClip == nil }
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player = player] state in
                guard let self, let player else { return }
                switch state {
                case .playing: self.history.started(player.detailsHost)
                case .failed(let reason): self.history.failed(reason, position: player.currentTime)
                case .ended: self.history.end(.ended, position: player.currentTime)
                default: break
                }
            }
            .store(in: &cancellables)
        player.$isStalled
            .removeDuplicates()
            .filter { [weak self] _ in (self?.session as? IOSPlexPlayback)?.cinemaClip == nil }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.history.stalled($0) }
            .store(in: &cancellables)

        player.$pictureInPictureSource
            .sink { [weak self] source in self?.updatePictureInPicture(source) }
            .store(in: &cancellables)

        // Now Playing and the idle timer follow transport changes, not clock ticks.
        Publishers.Merge4(
            player.$state.map { _ in () },
            player.$rate.map { _ in () },
            player.$pendingSeekTarget.map { _ in () },
            player.$duration.map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.transportChanged() }
        .store(in: &cancellables)
    }

    private func transportChanged() {
        guard let player = session?.player else { return }
        let playing = player.state == .playing
        UIApplication.shared.isIdleTimerDisabled = playing
        nowPlaying.update(
            elapsed: player.pendingSeekTarget ?? player.currentTime,
            duration: player.duration,
            rate: playing ? player.rate : 0
        )
        // Sample-buffer PiP re-reads paused state and range only when told.
        if let pip, pip.contentSource?.sampleBufferDisplayLayer != nil { pip.invalidatePlaybackState() }
    }

    private func startNowPlaying() {
        guard let session else { return }
        let defaults = UserDefaults.standard
        let back = Double(defaults.object(forKey: SkipLengthKeys.back) as? Int ?? 10)
        let forward = Double(defaults.object(forKey: SkipLengthKeys.forward) as? Int ?? 30)
        let item = session.nowPlayingItem
        nowPlaying.start(
            item,
            commands: IOSNowPlaying.Commands(
                play: { [weak self] in self?.session.map(IOSWatchTogether.play) },
                pause: { [weak self] in self?.session.map(IOSWatchTogether.pause) },
                skip: { [weak self] seconds in self?.session.map { IOSWatchTogether.skip($0, by: seconds) } },
                seek: item.isLive ? nil : { [weak self] time in self?.session.map { IOSWatchTogether.seek($0, to: time) } },
                next: item.isLive ? nil : { [weak self] in (self?.session as? IOSPlexPlayback)?.playNext() }
            ),
            skipBackward: back,
            skipForward: forward
        )
        transportChanged()
    }

    // MARK: - Picture in Picture

    private func updatePictureInPicture(_ source: AVPictureInPictureController.ContentSource?) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        applyPictureInPictureSource(source)
    }

    /// AVKit's layer view is fixed by the first source's kind, so a kind change builds a new controller.
    private func applyPictureInPictureSource(_ source: AVPictureInPictureController.ContentSource?) {
        let isSampleBuffer = source?.sampleBufferDisplayLayer != nil
        if let pip {
            if source != nil, isSampleBuffer != pipUsesSampleBuffer {
                // Mid-PiP the swap waits for DidStop, which applies the current source again.
                guard !isPictureInPictureActive, !pip.isPictureInPictureActive else { return }
                pip.delegate = nil
                pipPossibleObservation = nil
                self.pip = nil
            } else {
                // Keep a live window through the teardown's transient nil; a new layer replaces a dead one.
                if source != nil || !pip.isPictureInPictureActive { pip.contentSource = source }
                return
            }
        }
        guard let source else { return }
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        pipPossibleObservation = controller.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isPictureInPicturePossible = $0 }
        pip = controller
        pipUsesSampleBuffer = isSampleBuffer
    }
}

extension IOSPlaybackController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isPictureInPictureActive = true
        session?.player.setPictureInPictureActive(true)
        isPresented = false
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        isRestoring = true
        guard !isPresented else {
            completionHandler(true)
            return
        }
        // The window it left may have closed meanwhile.
        if !playerWindowIsOpen { playerWindow = pickWindow() }
        isPresented = true
        // Let the cover finish presenting so the window animates into it.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            completionHandler(true)
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isPictureInPictureActive = false
        session?.player.setPictureInPictureActive(false)
        // Re-apply anything withheld while the window was up.
        applyPictureInPictureSource(session?.player.pictureInPictureSource)
        defer { isRestoring = false }
        guard !isRestoring else { return }
        // The window's close button: end playback, or pause if the player is still on screen.
        if !isPresented {
            end()
        } else {
            session?.player.pause()
        }
    }
}

extension View {
    /// Applied once at the app root: presents the controller's player full screen.
    func iosPlaybackHost(_ controller: IOSPlaybackController) -> some View {
        modifier(IOSPlaybackHost(controller: controller))
    }
}

private struct IOSPlaybackHost: ViewModifier {
    @ObservedObject var controller: IOSPlaybackController
    /// This window, by scene id; nil until it is on screen.
    @State private var window: String?

    private var showsPlayer: Bool { window != nil && controller.playerWindow == window }

    func body(content: Content) -> some View {
        content
            .environmentObject(controller)
            .background(IOSPlaybackWindowReader(
                found: { id in
                    window = id
                    controller.windowOpened(id)
                },
                touched: { controller.touchedWindow = $0 }))
            .alert(
                "Couldn't Play",
                isPresented: Binding(
                    get: { controller.playbackError != nil && (controller.errorWindow == nil || controller.errorWindow == window) },
                    set: { if !$0 { controller.playbackError = nil } }),
                actions: { Button("OK") {} },
                message: { Text(controller.playbackError ?? "") }
            )
            .fullScreenCover(
                isPresented: Binding(get: { controller.isPresented && showsPlayer },
                                     set: { if !$0, showsPlayer { controller.isPresented = false } }),
                onDismiss: { controller.presentationDismissed(in: window) },
                content: {
                    // Only here: a cover on its way out must not take the picture from the new window.
                    if showsPlayer, let session = controller.session {
                        session.screen(controller)
                            .background(IOSExternalScreenRequest())
                    }
                })
    }
}

/// The engine surface, re-parented into whichever screen is showing it.
struct IOSPlayerSurface: UIViewRepresentable {
    let surface: UIView?
    var isExternal = false

    final class Container: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            subviews.forEach { $0.frame = bounds }
        }
    }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        container.backgroundColor = .black
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        // A screen on its way out updates once more; it must not take the picture back.
        guard IOSPlaybackController.shared.isOnExternalScreen == isExternal,
              let surface, surface.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        container.addSubview(surface)
        container.setNeedsLayout()
    }
}
