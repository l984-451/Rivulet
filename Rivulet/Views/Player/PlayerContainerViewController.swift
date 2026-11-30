// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlayerContainerViewController.swift
//  Rivulet
//
//  UIViewController wrapper for video player that intercepts Menu button on tvOS.
//  This bypasses SwiftUI's fullScreenCover gesture handling to give us full control.
//

import SwiftUI
import UIKit
import Combine


/// Container view controller that hosts the SwiftUI player view and intercepts button presses.
/// This allows us to handle Menu button presses before SwiftUI dismisses the player.
class PlayerContainerViewController: UIViewController {

    // MARK: - Properties

    private var hostingController: UIHostingController<AnyView>?
    private var rail: PlayerRailView?
    private var progressBar: PlayerProgressBarView?
    private var scrubberProxy: ScrubberFocusProxyView?
    private var skipPill: SkipPillButton?
    /// The pill's two homes: bottom right over the video, or in the rail's tool row (#556).
    private var floatingPillConstraints: [NSLayoutConstraint] = []
    private var railPillConstraints: [NSLayoutConstraint] = []
    private var pausedDimView: UIView?
    private var chromeScrim = ChromeScrimView()
    private var captionOverlay: CaptionOverlayView?
    /// Passing notes, top right (subtitle downloads, a server converting the file).
    private var noticeCard: PlayerNoticeCardView?
    /// The pause screen (10 s and 2 min paused). Written only by `applyPauseScreen`.
    private var pauseScreen: PauseScreenView?
    /// Insights raised over the pause screen from its hint.
    private var pauseInsights: PauseInsightsView?
    private var cancellables = Set<AnyCancellable>()
    /// The one floating panel shared by CC, audio, info and Up Next.
    private var activeRailPanel: PlayerRailPanelView?
    /// Closes an untouched info pane, as AVKit does after 8s, playing or paused (#411).
    private var paneIdleTimer: Timer?
    /// The open subtitle menu, and the speech model's download shown on its generated row.
    private weak var subtitleList: CardTrackListView?
    private var generatedSubtitleProgress: AnyCancellable?
    private var subtitleSearchTask: Task<Void, Never>?

    /// Previous `railVisible`, so `applyChromeVisibility()` can spot the rail
    /// APPEARING and start every appearance on the scrubber.
    private var railWasVisible = false
    /// Last `$upNextEpisodes` emission, read by the Up Next panel and the rail button.
    private var upNextEpisodesCache: [PlexMetadata] = []

    /// The end-of-episode Up Next page. Built on first use and added above
    /// every other chrome layer while `postVideoState != .hidden`; removed
    /// (not just hidden) when it goes away so its buttons cannot hold focus.
    private var postVideoOverlay: PostVideoOverlayView?
    /// Darkens the video behind the Up Next card, as `chromeScrim` does behind the rail.
    private var postVideoScrim: SideScrimView?
    /// The Up Next pill's frame when it was selected: the page grows back out of it.
    private var upNextGrowOrigin: CGRect?
    /// Snapshot of the last `$insightsCast` emission, read when the rail's
    /// Insights panel is presented.
    private var insightsCastCache: [MediaPerson] = []
    /// Snapshot of the last `$insightsTrivia`/`$suppressedTriviaIDs` emission,
    /// read when the rail's Insights panel is presented (P2a).
    private var insightsTriviaCache: TitleTrivia?
    private var suppressedTriviaIDsCache: Set<String> = []

    /// Opaque black plate that covers the whole player while it fades out on
    /// exit. Created lazily on the first exit and never removed, since the
    /// controller is being torn down anyway.
    private var exitFadeView: UIView?
    /// Strong reference to the exit fade's animator. A `UIViewPropertyAnimator`
    /// is not retained by the run loop until it starts, and a paused one aborts
    /// outright if it is released, so it has to be owned here for the duration.
    private var exitFadeAnimator: UIViewPropertyAnimator?
    /// True from the moment the exit fade starts until the dismissal is handed
    /// to `super`. The dismiss override can be re-entered (the system's Menu
    /// gesture echoes one in, and `$shouldDismiss` can fire alongside it), and
    /// without this a second call would restart the fade from black or strand
    /// the player behind a fully opaque plate.
    private var isFadingOut = false

    /// The remote's one reading: presses, clicks, taps, swipes, the content anchor.
    private let remoteInput: PlayerRemoteInput
    /// Touch twin for the floating skip pill's Up/Down (see `skipPillVertical`).
    private var skipPillSwipeBinding: DirectionalInputBinding?
    private var contentAnchor: ContentFocusAnchorView { remoteInput.contentAnchor }
    /// The rail's state at the last content Up/Down, read before that press brings the chrome up.
    private var railWasUpAtVerticalPress = false

    /// Reference to the player view model for handling Menu button logic
    weak var viewModel: UniversalPlayerViewModel?

    /// Callback when player is dismissed (to update SwiftUI state)
    var onDismiss: (() -> Void)?

    // MARK: - Initialization

    init<Content: View>(
        rootView: Content,
        viewModel: UniversalPlayerViewModel? = nil,
        inputCoordinator: PlaybackInputCoordinator
    ) {
        self.viewModel = viewModel
        self.remoteInput = PlayerRemoteInput(coordinator: inputCoordinator)
        super.init(nibName: nil, bundle: nil)
        remoteInput.host = self

        self.modalPresentationStyle = .fullScreen
        // State the transition explicitly, like every other modal in the app
        // (InfoPopup, ConfirmationPopup, PreviewCarousel, TextEntry), instead of
        // inheriting the UIKit default. Housekeeping, NOT a visual change: on
        // tvOS this renders indistinguishably from the default, so do not credit
        // any transition polish to this line or reach for it as one. The only
        // exit that looks different is the display-handshake one, and that is the
        // fade below.
        self.modalTransitionStyle = .crossDissolve

        let hosting = UIHostingController(rootView: AnyView(rootView))
        hosting.view.backgroundColor = .black
        self.hostingController = hosting
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        if let hosting = hostingController {
            addChild(hosting)
            view.addSubview(hosting.view)
            hosting.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
                hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            hosting.didMove(toParent: self)
        }

        #if DEBUG
        Self.debugCurrent = self
        #endif

        // Created here so it exists before any chrome binding runs; restacked
        // just below the rail once the chrome is built (see below).
        remoteInput.install(in: view, above: hostingController?.view)

        // Captions sit directly above the video and BELOW every chrome layer
        // added afterwards, so the rail can never be drawn behind them. A plain
        // subview rather than a hosting controller, which matters beyond tidiness:
        // a hosting controller applies the tvOS ~60pt title-safe inset to its
        // content, which would shrink the box every caption margin is measured
        // against.
        if let vm = viewModel {
            let overlay = CaptionOverlayView(
                model: vm.aetherSubtitleModel,
                style: CaptionAppearance.current(),
                videoSize: vm.videoSize,
                heightUnits: vm.subtitleHeightUnits
            )
            overlay.frame = view.bounds
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.assTrack = vm.assTrack
            overlay.sourceClock = { [weak vm] hostTime in vm?.subtitleSourceTime(atHostTime: hostTime) }
            view.addSubview(overlay)
            captionOverlay = overlay
        }

        if let vm = viewModel {
            chromeScrim.isUserInteractionEnabled = false

            // Full-frame pause dim sits just above the video, below every
            // other chrome layer (z-order bottom-up: scrim, dim, rail,
            // progress bar, skip pill, loading label).
            let dim = UIView()
            dim.backgroundColor = UIColor.black.withAlphaComponent(0.28)
            dim.alpha = 0
            dim.isUserInteractionEnabled = false

            let railView = PlayerRailView()
            let bar = PlayerProgressBarView()
            let proxy = ScrubberFocusProxyView()
            let pill = SkipPillButton()
            // Alpha-driven visibility (see applyChromeVisibility): alpha 0 also
            // makes the pill non-focusable, so it can't steal focus while hidden.
            pill.alpha = 0
            pill.onSelect = { [weak self] in
                guard let self, let vm = self.viewModel else { return }
                if vm.upNextCollapsed {
                    self.upNextGrowOrigin = self.skipPill?.frame
                    vm.reopenUpNext()
                } else {
                    Task { await vm.skipActiveMarker() }
                }
            }
            // Up/Down while the pill owns focus bring the controls up (`skipPillVertical`);
            // with the chrome up the engine moves focus.
            pill.onDirectionalPress = { [weak self] type in
                guard let self, let vm = self.viewModel else { return false }
                if vm.showControls { return false }
                self.skipPillVertical(up: type == .upArrow)
                return true
            }
            // The press's touch twin, on the same predicate; never mid-scrub, click or ring jog.
            skipPillSwipeBinding = DirectionalInputBinding(
                gatedSwipesOn: pill,
                directions: [.up, .down],
                shouldHandle: { [weak self, weak pill] _ in
                    guard let self, let vm = self.viewModel, pill?.isFocused == true else { return false }
                    return !vm.showControls && !self.remoteInput.swipeScrubEntered
                        && !RemoteInputHandler.isClickpadDown && !RemoteInputHandler.isRingJogging
                },
                onSwipe: { [weak self] direction in
                    guard let self else { return }
                    self.remoteInput.markTouchSpent()
                    self.skipPillVertical(up: direction == .up)
                }
            )

            [chromeScrim, dim, railView, bar, proxy, pill].forEach {
                view.addSubview($0)
                $0.translatesAutoresizingMaskIntoConstraints = false
            }
            // Z-order bottom-up, explicit (subview-add order above already
            // matches, but state this is intentional, not incidental).
            view.bringSubviewToFront(chromeScrim)
            view.bringSubviewToFront(dim)
            view.bringSubviewToFront(railView)
            view.bringSubviewToFront(bar)
            view.bringSubviewToFront(proxy)
            view.bringSubviewToFront(pill)

            NSLayoutConstraint.activate([
                chromeScrim.topAnchor.constraint(equalTo: view.topAnchor),
                chromeScrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                chromeScrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                chromeScrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),

                dim.topAnchor.constraint(equalTo: view.topAnchor),
                dim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                dim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                dim.bottomAnchor.constraint(equalTo: view.bottomAnchor),

                // Rail: the screen's bottom band, edge to edge (AVKit's layout).
                railView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                railView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                railView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                railView.heightAnchor.constraint(equalToConstant: PlayerRailView.railHeight),

                // Scrubber: a sibling laid over the rail where AVKit puts its
                // bar. It never moves, scrubbing or not.
                bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PlayerRailView.sideInset),
                bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -PlayerRailView.sideInset),
                bar.topAnchor.constraint(equalTo: railView.topAnchor, constant: PlayerRailView.barTop),

                // Invisible focus proxy: geometrically below the button
                // cluster (leading/trailing match the bar's; top/bottom pad
                // 8pt around it) so the focus engine's downward search from
                // ANY cluster button lands here rather than settling on a
                // same-row cone candidate (the bug this proxy fixes). The
                // bar itself is the visible indicator — this view draws
                // nothing.
                proxy.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
                proxy.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
                // Track and time labels only: the bar view reserves space below
                // for the ring-jog label drop, and a proxy reaching into the pill
                // row would leave Down with no pill "below" it.
                proxy.topAnchor.constraint(equalTo: bar.topAnchor, constant: -8),
                proxy.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: 56),

            ])
            // Skip pill: AVKit's contextual-action spot, bottom right, while the
            // controls are hidden; with them up it sits in the rail's tool row.
            floatingPillConstraints = [
                pill.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -11),
                pill.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -56),
            ]
            let slotWidth = railView.skipPillSlot.widthAnchor.constraint(equalTo: pill.widthAnchor)
            // Below the pill's compression resistance (750): the stack view zeroes a
            // hidden slot's width, and at a tie the solver squashed the pill to 0 (#583).
            slotWidth.priority = .defaultHigh - 1
            slotWidth.isActive = true
            railPillConstraints = [
                pill.centerXAnchor.constraint(equalTo: railView.skipPillSlot.centerXAnchor),
                pill.centerYAnchor.constraint(equalTo: railView.skipPillSlot.centerYAnchor),
            ]
            NSLayoutConstraint.activate(floatingPillConstraints)
            // The proxy is a sibling of the rail, so the rail can't reach it
            // through the view tree — hand it over so its preferredFocus can
            // make the scrubber the first landing.
            railView.scrubberFocusProxy = proxy
            railView.installPillEntryGuide(on: bar)

            // The content anchor sits above the video, captions and full-frame
            // scrims and below every control. Nothing full-screen may sit over
            // a focus item (the engine's occlusion test is geometric), and the
            // anchor must not sit over any control for the same reason.
            view.insertSubview(contentAnchor, belowSubview: railView)

            // The pause screen covers the video and captions and stays below the
            // anchor: full-screen, so above it the anchor could not take focus.
            let pause = PauseScreenView(frame: view.bounds)
            pause.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            pause.progress = { [weak vm] in (vm?.currentTime ?? 0, vm?.duration ?? 0) }
            view.insertSubview(pause, belowSubview: contentAnchor)
            pauseScreen = pause

            rail = railView
            progressBar = bar
            scrubberProxy = proxy
            skipPill = pill
            pausedDimView = dim

            bindChrome(to: vm)
        }

        // Every press is handled in pressesBegan/Ended (forwarded to `remoteInput`),
        // not by gesture recognizers: a recognizer on this view did not reliably see
        // arrow presses while SwiftUI held focus, and once a UIKit view holds focus
        // it races that view's own press handling.

        // Observe viewModel's shouldDismiss property for programmatic dismissal
        viewModel?.$shouldDismiss
            .receive(on: DispatchQueue.main)
            .sink { [weak self] shouldDismiss in
                if shouldDismiss {
                    self?.dismissPlayer()
                }
            }
            .store(in: &cancellables)

    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Fallback press target for when NOTHING holds focus. Presses go to
        // the focused view and bubble up the responder chain; the first
        // responder only receives them directly in the focusless case.
        becomeFirstResponder()
        remoteInput.start()
    }

    override var canBecomeFirstResponder: Bool {
        return true
    }

    /// Focus routing for the UIKit transport layer. Controls-focus mode
    /// prefers the rail (its own preferred-focus handles which button
    /// lands, remembering the last-focused control).
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        // Post-video owns the screen while it is up, so it owns focus. Without
        // this the engine kept resolving into the chrome (or nowhere) and the
        // page rendered with no button focused.
        if let overlay = postVideoOverlay, overlay.superview != nil {
            return [overlay]
        }
        if let descriptionOverlay { return [descriptionOverlay] }
        if let panel = activeRailPanel, panel.window != nil {
            // A pane leaves focus on its pill, as AVKit's tabs do; Down enters it.
            if panel.isPane, let rail { return [rail] }
            return [panel]
        }
        // The SwiftUI error overlay (its own default focus picks the button).
        if viewModel?.playbackState.isFailed == true, let hostingController {
            return [hostingController]
        }
        // Chrome hidden + a skip marker up: the pill is the lone affordance, so
        // it owns focus and a single Select jumps forward. (Ownership is false
        // whenever the rail/panel is up, so this never fights the checks above.)
        if let pauseInsights { return [pauseInsights] }
        if viewModel?.skipPillOwnsFocus == true, let skipPill {
            return [skipPill]
        }
        if viewModel?.controlsFocusActive == true, let rail {
            return [rail]
        }
        // Everything else is the content state. Falls through to the hosting
        // view only when the anchor is gated off, i.e. the error overlay.
        if contentAnchor.canBecomeFocused {
            return [contentAnchor]
        }
        return super.preferredFocusEnvironments
    }

    /// Override dismiss to intercept system-triggered dismissals (e.g., from Menu button)
    /// and only allow dismissal when we've explicitly decided to dismiss.
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        // Already fading out: this is a re-entrant call (the system's Menu
        // gesture echo, or `$shouldDismiss` firing alongside a press we already
        // acted on). Swallow it so the fade runs once and its completion stays
        // the sole owner of the actual dismissal.
        if isFadingOut { return }

        // If we just handled a menu action that closed something, block this dismiss
        if remoteInput.consumesDismissEcho() { return }

        // Something to close first (the order is `PlayerRemoteInput.peelForSystemDismiss`)
        if remoteInput.peelForSystemDismiss() { return }

        // Nothing to close, allow normal dismiss
        fadeOutThenDismiss(animated: flag, completion: completion)
    }

    // MARK: - Exit Fade

    /// Exit fade to black. It masks the HDMI renegotiation Match Content triggers
    /// when display criteria go back to nil, which blacks many TVs out for about a
    /// second (#249). Under ~0.3s reads as a stutter, over ~0.5s feels unresponsive.
    private static let exitFadeDuration: TimeInterval = 0.4

    /// Fade the player to black, then hand the dismissal to `super`. Cuts straight
    /// out when no HDMI handshake is coming.
    private func fadeOutThenDismiss(animated flag: Bool, completion: (() -> Void)?) {
        isFadingOut = true

        // Reset display criteria at the start of the fade so the HDMI handshake
        // runs behind it. Without this the engine drops them in `engine.stop()`,
        // after the dismissal, and the fade masks nothing. Do not gate it.
        let handshakeIncoming = DisplayCriteriaManager.shared.reset()

        // No criteria were set (Match Content off, or the panel was never
        // programmed), so there is nothing to mask. The simulator always lands here.
        guard handshakeIncoming else {
            performSuperDismiss(animated: flag, completion: completion)
            return
        }

        let cover = exitFadeView ?? makeExitFadeView()
        cover.alpha = 0
        view.bringSubviewToFront(cover)

        // One clock. The whole exit is this single animator's alpha ramp; there
        // is no second CA animation and no other layer moving alongside it.
        let animator = UIViewPropertyAnimator(duration: Self.exitFadeDuration, curve: .easeOut) {
            cover.alpha = 1
        }
        animator.addCompletion { [weak self] _ in
            guard let self else { return }
            self.exitFadeAnimator = nil
            self.performSuperDismiss(animated: flag, completion: completion)
        }
        exitFadeAnimator = animator
        animator.startAnimation()
    }

    /// Lets the fade's weak-self closure reach `super.dismiss`.
    private func performSuperDismiss(animated flag: Bool, completion: (() -> Void)?) {
        super.dismiss(animated: flag, completion: completion)
    }

    /// Full-bleed opaque black plate for the exit fade. Non-interactive and
    /// non-focusable so it cannot pull focus off the chrome while the fade runs
    /// (the player is on its way out, and a focus move here would be visible as
    /// a chrome state change under the fade).
    private func makeExitFadeView() -> UIView {
        let cover = UIView()
        cover.backgroundColor = .black
        cover.isUserInteractionEnabled = false
        cover.isOpaque = true
        cover.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cover)
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: view.topAnchor),
            cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            cover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // Lay the plate out now so its first animated frame is already
        // full-bleed rather than zero-sized.
        view.layoutIfNeeded()
        exitFadeView = cover
        return cover
    }

    deinit {
        // A running UIViewPropertyAnimator aborts on release, so stop it first.
        if let animator = exitFadeAnimator, animator.state != .inactive {
            animator.stopAnimation(true)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Safety net for an exit that never stops the view model (`stopPlayback`
        // otherwise brings the pause screen down through `applyPauseScreen`).
        pauseScreen?.hide()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        remoteInput.stop()

        // Notify when dismissed
        if isBeingDismissed || isMovingFromParent {
            onDismiss?()
        }
    }

    // MARK: - Press forwarding
    // Every press goes to `PlayerRemoteInput`, the one reading of the remote (see its header).

    /// False until the first `.playing` of the current load; gates the
    /// paused presentation so a transient startup `.paused` never flashes
    /// "Paused" chrome before playback has begun.
    private var hasPlayedSinceLoad = false

    /// Last-seen value of `viewModel.skipPillOwnsFocus`, so a change can
    /// trigger a focus re-resolution toward/away from the pill exactly once.
    private var lastSkipPillOwnsFocus = false
    /// The pause screen was up on the last chrome pass; its arrival sets the fade's clock.
    private var lastAmbient = false

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        restartPaneIdleTimer()
        if remoteInput.pressesBegan(presses) { return }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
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

    /// Up/Down from the floating skip pill bring the controls up in one move:
    /// Up keeps focus on the pill in its tool-row slot, Down lands on the scrubber.
    private func skipPillVertical(up: Bool) {
        guard let vm = viewModel else { return }
        vm.showControlsTemporarily()
        guard up, let skipPill else { landOnScrubber(); return }
        applyChromeVisibility()
        rail?.setFocusLanding(skipPill)
        vm.enterControlsFocus()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func dismissPlayer() {
        // This is the decided exit: the override's "is there a panel to close
        // first" checks have already been made by the caller, so route straight
        // to the fade, which ends in super.dismiss and bypasses them.
        guard !isFadingOut else { return }
        fadeOutThenDismiss(animated: true) { [weak self] in
            self?.onDismiss?()
        }
    }

    // MARK: - Chrome Bindings

    private func bindChrome(to vm: UniversalPlayerViewModel) {
        guard let rail, progressBar != nil else { return }

        // Static metadata (re-applied on episode advance via itemGeneration).
        applyRailMetadata(vm: vm)

        // Scrubber focus proxy: an invisible view below the rail's buttons, so a
        // Down from any of them lands here. `remoteInput` owns its Left/Right/Select.
        if let scrubberProxy { remoteInput.wire(scrubberProxy: scrubberProxy) }

        vm.$itemGeneration
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak vm] _ in
                self?.progressBar?.resetFilmstrip()
                if let vm { self?.applyRailMetadata(vm: vm) }
                // An open Playlist pane marks the old position; it rebuilds on the next open.
                if vm?.playQueue != nil, self?.openPaneTab == .upNext { self?.activeRailPanel?.dismissPanel() }
            }
            .store(in: &cancellables)

        vm.$currentTime
            .combineLatest(vm.$duration, vm.$isScrubbing, vm.$scrubTime)
            .combineLatest(vm.$wheelScrubbing.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak vm] combined, isWheelScrubbing in
                let (currentTime, duration, isScrubbing, scrubTime) = combined
                guard let self, let vm else { return }
                self.progressBar?.setRingFinger(RemoteInputHandler.ringFingerPosition)
                self.progressBar?.update(
                    currentTime: currentTime, duration: duration,
                    isScrubbing: isScrubbing, scrubTime: scrubTime,
                    scanLevel: vm.scrubSpeed,
                    scrubThumbnail: vm.scrubThumbnail,
                    markers: vm.metadata.allMarkers,
                    chapters: vm.metadata.Chapter ?? [],
                    isWheelScrubbing: isWheelScrubbing
                )
                // Scrubbing hides the rail and skip pill; scrubber and
                // scrim stay (design mock state 2). The bar itself keeps
                // its rest geometry — no inset swap.
                self.applyChromeVisibility()
            }
            .store(in: &cancellables)

        vm.$showControls
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyChromeVisibility() }
            .store(in: &cancellables)

        // Every skip shows AVKit's glyph beside the time, on the full chrome or the bar alone.
        vm.$seekIndicator
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] indicator in self?.progressBar?.showSkipIndicator(indicator) }
            .store(in: &cancellables)
        vm.$showsSkipBar
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyChromeVisibility() }
            .store(in: &cancellables)
        vm.$compatibilityNotice
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notice in self?.showNotice(notice) }
            .store(in: &cancellables)

        // Caption inputs. The overlay measures against the picture, so a new
        // aspect ratio has to reach it; the height stepper is per-title and can
        // change mid-playback.
        vm.$videoSize
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in self?.captionOverlay?.videoSize = size }
            .store(in: &cancellables)

        vm.$fillsScreen
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fills in self?.captionOverlay?.fillsScreen = fills }
            .store(in: &cancellables)

        vm.$subtitleHeightUnits
            .receive(on: DispatchQueue.main)
            .sink { [weak self] units in self?.captionOverlay?.heightUnits = units }
            .store(in: &cancellables)

        // Picture Position moves the video surface, and the captions with it, in one
        // animation. Both place against the same PictureLayout.
        Publishers.CombineLatest4(vm.$picturePosition, vm.$letterbox, vm.$pictureNudge, vm.$videoSize)
            .combineLatest(vm.$fillsScreen)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak vm] picture, fillsScreen in
                guard let self, let vm else { return }
                let (position, letterbox, nudge, videoSize) = picture
                let overlay = self.captionOverlay
                overlay?.picturePosition = position
                overlay?.letterbox = letterbox
                overlay?.pictureNudge = nudge
                let shift = PictureLayout.make(container: self.view.bounds.size, videoSize: videoSize,
                                               fillsScreen: fillsScreen, position: position,
                                               letterbox: letterbox, nudge: nudge).shift
                UIView.animate(withDuration: 0.4, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                    overlay?.layoutIfNeeded()
                    vm.videoSurfaceMover.set(shift: shift)
                }
            }
            .store(in: &cancellables)

        // ASS/SSA track script for the overlay's libass layer.
        vm.$assTrack
            .receive(on: DispatchQueue.main)
            .sink { [weak self] track in self?.captionOverlay?.assTrack = track }
            .store(in: &cancellables)

        // A track the content filter reads unseen draws nothing: subtitles are Off or generated.
        vm.$silentSubtitleTrackId
            .combineLatest(vm.$currentSubtitleTrackId)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] silent, shown in
                self?.captionOverlay?.isHidden = silent != nil && shown != UniversalPlayerViewModel.generatedSubtitleId
            }
            .store(in: &cancellables)

        NotificationCenter.default
            .publisher(for: CaptionAppearance.changedNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.captionOverlay?.style = CaptionAppearance.current() }
            .store(in: &cancellables)

        // The pause screen: the whole chrome yields to it.
        vm.$pausePresentation
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyChromeVisibility()
                self?.applyPauseScreen()
            }
            .store(in: &cancellables)

        // A logo that resolves after the pause screen is up.
        vm.$titleLogoImage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] image in self?.pauseScreen?.setLogo(image) }
            .store(in: &cancellables)

        // A paused return from sleep leaves the engine torn down (no frame, #523).
        // AetherPlayer publishes that state; the current player's publisher is
        // followed across item swaps, and no player means not parked.
        vm.$aetherPlayer
            .map { player -> AnyPublisher<Bool, Never> in
                player?.isParkedForReloadPublisher ?? Just(false).eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyPauseScreen() }
            .store(in: &cancellables)

        vm.$playbackState
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak vm] state in
                guard let self, let vm else { return }
                let loading = state == .loading || state == .idle
                // Startup can pass through a split-second .paused before
                // the first .playing; the paused presentation (indicator,
                // dims) must not flash for it. Only a pause AFTER playback
                // has actually begun counts; a new load resets the gate.
                if state == .playing {
                    self.hasPlayedSinceLoad = true
                } else if loading {
                    self.hasPlayedSinceLoad = false
                }
                self.rail?.setLoading(loading)
                self.progressBar?.setSkeleton(loading)
                self.progressBar?.setPausedDim(state == .paused && self.hasPlayedSinceLoad)

                self.applyChromeVisibility()
            }
            .store(in: &cancellables)

        // Pill title + visibility + focus-ownership all react to the skip
        // button toggling and to the live countdown ticking.
        vm.$showSkipButton
            .combineLatest(vm.$skipCountdownSeconds, vm.$upNextCollapsed, vm.$skipPillDismissed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshSkipPill() }
            .store(in: &cancellables)

        // Post-video takes its own focus layer and hides the pill; keep the
        // pill's visibility/ownership in sync when it appears or dismisses.
        vm.$postVideoState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.applyPauseScreen()
                // Order follows focus: mount the page BEFORE the chrome gives up
                // focus, and restore the chrome (re-enabling the content anchor)
                // BEFORE the page is removed, so each focus update runs while its
                // target can take focus.
                if state != .hidden {
                    self?.applyPostVideoState(state)
                    self?.applyChromeVisibility()
                } else {
                    // Also takes the pill's label, held while the page was up.
                    self?.refreshSkipPill()
                    self?.applyPostVideoState(state)
                }
            }
            .store(in: &cancellables)

        // The page's live parts: the countdown ring and the Play Next / Play
        // Now title both key off the countdown.
        vm.$countdownSeconds
            .combineLatest(vm.$isCountdownPaused, vm.$nextEpisode, vm.$nextEpisodeError)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshPostVideoContent() }
            .store(in: &cancellables)

        vm.$subtitleTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak rail, weak vm] tracks in
                // Port of the old card binding: same enabled-look, applied
                // to the rail's subtitles button now.
                rail?.subtitlesButton.alpha = tracks.isEmpty && !(vm?.offersGeneratedSubtitles ?? false) ? 0.4 : 1
            }
            .store(in: &cancellables)

        vm.$upNextEpisodes
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak vm] episodes in
                guard let self, let vm else { return }
                self.upNextEpisodesCache = episodes
                if let queue = vm.playQueue {
                    // A playlist of any type gets the pane, titled for what it lists.
                    self.rail?.upNextButton.setTitle(String(localized: "Playlist"))
                    self.rail?.setUpNextAvailable(queue.entries.count > 1)
                } else {
                    self.rail?.setUpNextAvailable(!episodes.isEmpty && vm.metadata.type == "episode")
                }
                // The open Up Next panel is reading a snapshot of the old
                // list — a fresh instance is built per presentation, so
                // there's no way to refresh it in place. Dismiss rather
                // than leave a stale list on screen; doesn't touch the
                // CC/audio/info panels, which don't key off this publisher.
                if self.openPaneTab == .upNext {
                    self.activeRailPanel?.dismissPanel()
                }
            }
            .store(in: &cancellables)

        vm.$insightsCast
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cast in
                guard let self else { return }
                self.insightsCastCache = cast
                self.updateInsightsAvailability()
            }
            .store(in: &cancellables)

        vm.$insightsTrivia
            .combineLatest(vm.$suppressedTriviaIDs)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] trivia, suppressed in
                guard let self else { return }
                self.insightsTriviaCache = trivia
                self.suppressedTriviaIDsCache = suppressed
                self.updateInsightsAvailability()
            }
            .store(in: &cancellables)

        // Kick the cast + trivia loads per item. @Published replays the
        // current value on subscribe, so this also fires once at bind time
        // for the first item.
        vm.$itemGeneration
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak vm] _ in
                Task { await vm?.loadInsightsCast() }
                Task { await vm?.loadInsightsTrivia() }
                Task { await vm?.refreshSubtitleSearchAvailability() }
            }
            .store(in: &cancellables)

        vm.$controlsFocusActive
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                guard let self else { return }
                // The scrubber proxy is the rail's FIRST landing, and its
                // `canBecomeFocused` is gated on `controlsFocusActive` — which
                // has only just flipped. Refresh that gate BEFORE resolving
                // focus, or the engine polls a still-unfocusable proxy and the
                // rail falls through to the subtitles button.
                self.applyChromeVisibility()
                // Leaving controls-focus ends this visit to the rail, so the
                // next one starts on the scrubber again rather than on whatever
                // button happened to be focused when the user backed out.
                if !active { self.rail?.resetFocusMemory() }
                self.setNeedsFocusUpdate()
                self.updateFocusIfNeeded()
            }
            .store(in: &cancellables)

        // Rail actions. (No play/pause control, no skip-back — the remote owns seeking.)
        rail.onSubtitles = { [weak self] in
            guard let self, let vm = self.viewModel else { return }
            let list = CardTrackListView.subtitleMenu(
                    tracks: vm.subtitleMenuTracks,
                    selectedTrackId: vm.chosenSubtitleTrackId, onTrackId: vm.subtitleOnTrackId,
                    actions: vm.subtitleSearchAvailable ? [
                        CardActionConfig(title: String(localized: "Search for Subtitles")) { [weak self] row in
                            self?.searchSubtitles(from: row)
                        },
                    ] : [],
                    steppers: [
                        // Delay: sticky per movie/episode (ratingKey).
                        CardStepperConfig(
                            title: "Delay",
                            value: { [weak vm] in SubtitleAdjustments.formattedDelay(vm?.subtitleDelaySeconds ?? 0) },
                            onStep: { [weak vm] step in vm?.adjustSubtitleDelay(bySteps: step) }),
                        // Height: one global setting (#461).
                        CardStepperConfig(
                            title: "Height",
                            value: { [weak vm] in
                                SubtitleAdjustments.formattedHeight(vm?.subtitleHeightUnits ?? 0)
                            },
                            onStep: { [weak vm] step in vm?.adjustSubtitleHeight(bySteps: step) }),
                    ],
                    onSelect: { [weak vm, weak self] id in
                        vm?.selectSubtitleTrack(id: id)
                        // Generated subtitles picked before the model is on disk: stay to show the download.
                        if id == UniversalPlayerViewModel.generatedSubtitleId, SpeechModelStore.shared.state != .ready {
                            self?.subtitleList?.checkTrack(id)
                        } else {
                            self?.activeRailPanel?.dismissPanel()
                        }
                    })
            self.subtitleList = list
            self.generatedSubtitleProgress = SpeechModelStore.shared.$state
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak list] _ in
                    list?.updateTrack(UniversalPlayerViewModel.generatedSubtitleId,
                                      subtitle: UniversalPlayerViewModel.generatedSubtitleStatus)
                }
            self.presentRailPanel(content: list, width: CardTrackListView.menuWidth, from: rail.subtitlesButton)
        }
        rail.onSubtitlesHold = { [weak self] in
            guard let self, let vm = self.viewModel else { return }
            if vm.chosenSubtitleTrackId != nil {
                vm.selectSubtitleTrack(id: nil)
                self.rail?.showNote(String(localized: "Subtitles off"))
            } else if let id = vm.subtitleOnTrackId,
                      // A hold never starts the generated model's download.
                      id != UniversalPlayerViewModel.generatedSubtitleId || SpeechModelStore.shared.state == .ready {
                vm.selectSubtitleTrack(id: id)
                self.rail?.showNote(String(localized: "Subtitles on"))
            }
        }
        rail.onAudio = { [weak self] in
            guard let self, let vm = self.viewModel else { return }
            self.presentRailPanel(
                content: CardTrackListView.audioMenu(
                    tracks: vm.audioTracks, selectedTrackId: vm.currentAudioTrackId,
                    syncing: vm.aetherPlayer,
                    onSelect: { [weak vm, weak self] id in
                        if let id { vm?.selectAudioTrack(id: id) }
                        self?.activeRailPanel?.dismissPanel()
                    }),
                width: CardTrackListView.menuWidth, from: rail.audioButton)
        }
        // The pills below the bar open AVKit's info pane; moving across them
        // while it is open switches the tab.
        rail.onInfo = { [weak self] in self?.presentPane(.info) }
        rail.onChapters = { [weak self] in self?.presentPane(.chapters) }
        rail.onUpNext = { [weak self] in self?.presentPane(.upNext) }
        rail.onInsights = { [weak self] in self?.presentPane(.insights) }
        rail.onDetails = { [weak self] in self?.presentPane(.details) }
        rail.onPlaybackOptions = { [weak self] in self?.presentPane(.playbackOptions) }
        rail.onPillFocused = { [weak self] pill in
            guard let self, self.activeRailPanel?.isPane == true,
                  let tab = self.paneTab(for: pill), tab != self.openPaneTab else { return }
            self.presentPane(tab)
        }
        rail.setChaptersAvailable(!(vm.metadata.Chapter ?? []).isEmpty)
        rail.setDetailsAvailable(true)
        rail.setPlaybackOptionsAvailable(true)
        // The Quality card follows the pick: the stream plan settles after the menu closes.
        vm.$qualityChoice.combineLatest(vm.$activeStreamPlan)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshQualityCard() }
            .store(in: &cancellables)
        vm.$picturePosition.combineLatest(vm.$pictureNudge)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshPictureCard() }
            .store(in: &cancellables)

        // Content filter: present only while filtering is on in Settings, so
        // nobody who doesn't use it pays a rail slot for it. Its menu pauses it
        // for this title (the next one is filtered again); the glyph is filled
        // while filtering and outlined while paused or with nothing to act on.
        rail.onFilter = { [weak self] in
            guard let self, let vm = self.viewModel else { return }
            let filter = vm.contentFilter
            self.presentRailPanel(
                content: CardTrackListView(header: String(localized: "Content Filter"), rows: [
                    .init(title: String(localized: "Filtering On"), subtitle: vm.contentFilterNotice, trackId: 0, isSelected: !filter.isPaused),
                    .init(title: String(localized: "Pause for This Title"), subtitle: nil, trackId: 1, isSelected: filter.isPaused),
                ], onSelect: { [weak self, weak filter] choice in
                    filter?.setPaused(choice == 1)
                    self?.activeRailPanel?.dismissPanel()
                }),
                width: CardTrackListView.menuWidth, from: rail.filterButton)
        }
        rail.setWatchTogetherAvailable(true)
        rail.onWatchTogether = { [weak self] in self?.presentWatchTogetherMenu() }
        WatchTogetherSession.shared.$code
            .receive(on: DispatchQueue.main)
            .sink { [weak rail] code in rail?.setWatchTogetherActive(code != nil) }
            .store(in: &cancellables)
        vm.contentFilter.$isEnabled
            .combineLatest(vm.contentFilter.$isPaused, vm.$contentFilterNotice, vm.contentFilter.$hasSceneSkips)
            .receive(on: DispatchQueue.main)
            .sink { [weak rail] enabled, paused, notice, skips in
                // A restricted profile cannot pause the filter its owner set.
                rail?.setFilterAvailable(enabled && !PlexUserProfileManager.shared.isRestrictedProfile)
                rail?.setFilterActive(!paused && (notice == nil || skips))
            }
            .store(in: &cancellables)
    }

    /// Outside a room, the one row that opens one. Inside, the code to share and who's here.
    private func presentWatchTogetherMenu() {
        guard let vm = viewModel, let rail else { return }
        let session = WatchTogetherSession.shared
        let leave = 1
        var rows: [CardTrackListView.Row]
        if let code = session.code {
            rows = [.init(title: code, subtitle: String(localized: "Room Code"), trackId: 0, isSelected: false)]
            rows += session.members.map {
                .init(title: $0.name, subtitle: Self.memberStatus($0), trackId: 0, isSelected: false)
            }
            rows.append(.init(title: String(localized: "Leave Room"), subtitle: nil, trackId: leave, isSelected: false))
        } else {
            rows = [.init(title: String(localized: "Start a Room"), subtitle: String(localized: "Get a code to share"),
                          trackId: 2, isSelected: false)]
        }
        presentRailPanel(
            content: CardTrackListView(header: String(localized: "Watch Together"), rows: rows, onSelect: { [weak self, weak vm] choice in
                self?.activeRailPanel?.dismissPanel()
                guard let vm else { return }
                if choice == leave {
                    session.leave()
                } else if choice == 2 {
                    Task { @MainActor [weak self] in
                        do {
                            try await WatchTogetherCoordinator.shared.host(from: vm)
                            self?.presentWatchTogetherMenu()
                        } catch {
                            vm.showWatchTogetherNotice(String(localized: "Couldn't start a room."))
                        }
                    }
                }
            }),
            width: CardTrackListView.menuWidth, from: rail.watchTogetherButton)
    }

    private static func memberStatus(_ member: WatchTogetherSession.Member) -> String {
        let status = switch member.status {
        case .watching: String(localized: "Ready")
        case .loading: String(localized: "Loading")
        case .buffering: String(localized: "Buffering")
        case .away: String(localized: "Away")
        case .noCopy: String(localized: "Doesn't have this title")
        }
        return member.isHost ? String(localized: "Host • \(status)") : status
    }

    /// Whether the Insights panel has anything to show: a non-empty cast
    /// list, or at least one trivia fact left after the suppression filter. Either section alone is enough to surface the
    /// rail button; both empty means fully graceful-absent (no button).
    private var insightsButtonShouldBeAvailable: Bool {
        if !insightsCastCache.isEmpty { return true }
        guard let trivia = insightsTriviaCache else { return false }
        return !trivia.visibleFacts(suppressed: suppressedTriviaIDsCache).isEmpty
    }

    /// The pause screen offers Insights only for trivia, never for a cast list alone.
    private var pauseInsightsAvailable: Bool {
        guard let trivia = insightsTriviaCache else { return false }
        return !trivia.visibleFacts(suppressed: suppressedTriviaIDsCache).isEmpty
    }

    /// Re-derives the rail's Insights button visibility from the current
    /// cast + trivia snapshots. Called from both the `$insightsCast` and
    /// `$insightsTrivia` sinks since either can flip the combined
    /// availability independently of the other.
    private func updateInsightsAvailability() {
        rail?.setInsightsAvailable(insightsButtonShouldBeAvailable)
        pauseScreen?.setInsightsAvailable(pauseInsightsAvailable)
    }

    /// Shared presenter for the rail panels; presenting one dismisses the last.
    /// Refuses while the rail is hidden or mid-scrub. Returns whether it presented.
    @discardableResult
    private func presentRailPanel(content: UIView, width: CGFloat, from button: UIView) -> Bool {
        guard let rail, rail.alpha > 0.5, viewModel?.isScrubbing != true else { return false }
        activeRailPanel?.dismissPanel()
        let panel = PlayerRailPanelView.present(content: content, width: width,
                                                in: view, aboveRail: rail, towards: button)
        adoptRailPanel(panel)
        return true
    }

    // MARK: - Subtitle search

    /// Searches while the Subtitles menu stays up, then swaps in the results,
    /// unless that menu was closed meanwhile.
    private func searchSubtitles(from row: CardTrackRowButton) {
        guard let vm = viewModel, subtitleSearchTask == nil else { return }
        let origin = activeRailPanel
        row.setTitle(String(localized: "Searching…"))
        subtitleSearchTask = Task { [weak self, weak vm, weak row] in
            let results = try? await vm?.searchSubtitles()
            guard let self else { return }
            self.subtitleSearchTask = nil
            row?.setTitle(String(localized: "Search for Subtitles"))
            guard let vm, let origin, self.activeRailPanel === origin else { return }
            let found = results ?? []
            let rows = found.isEmpty
                ? [CardTrackListView.Row(title: results == nil ? String(localized: "Search Failed") : String(localized: "No Subtitles Found"),
                                         subtitle: nil, trackId: nil, isSelected: false)]
                : found.enumerated().map { index, result in
                    CardTrackListView.Row(title: result.displayTitle, subtitle: result.detail,
                                          trackId: index, isSelected: false)
                }
            _ = self.presentRailPanel(
                content: CardTrackListView(header: String(localized: "Search Results"), rows: rows, onSelect: { [weak vm, weak self] index in
                    self?.activeRailPanel?.dismissPanel()
                    guard let index, let vm else { return }
                    Task { await vm.installSubtitle(found[index]) }
                }),
                width: CardTrackListView.menuWidth, from: self.rail?.subtitlesButton ?? self.view)
        }
    }

    // MARK: - Full description

    private var descriptionOverlay: PlayerDescriptionOverlayView?

    /// AVKit puts the controls away and shows the whole summary over a dim.
    private func presentDescription(_ text: String) {
        guard let vm = viewModel, descriptionOverlay == nil else { return }
        let overlay = PlayerDescriptionOverlayView(text: text)
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlay)
        descriptionOverlay = overlay
        // Holds the paused poster and the remote's seek path, as a panel does.
        vm.isRailPanelOpen = true
        vm.showControls = false
        overlay.fadeIn()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func dismissDescription() {
        guard let overlay = descriptionOverlay else { return }
        descriptionOverlay = nil
        viewModel?.isRailPanelOpen = activeRailPanel != nil
        overlay.fadeOut { [weak self] in
            overlay.removeFromSuperview()
            self?.setNeedsFocusUpdate()
            self?.updateFocusIfNeeded()
        }
    }

    // MARK: - Info pane

    enum PaneTab: String { case info, chapters, upNext, insights, details, playbackOptions }

    #if DEBUG
    /// The live player, for DEBUG launch hooks (RIVULET_AUTOPLAY_PANE).
    static weak var debugCurrent: PlayerContainerViewController?

    func debugMenu() { remoteInput.handleMenuPress() }
    func debugHideChrome() { viewModel?.showControls = false }
    func debugResume() { viewModel?.resume() }
    func debugContentVertical(up: Bool) { remoteInput.handleContentVertical(up: up) }

    func debugPresentPane(_ name: String) {
        if name == "watchTogether" { return presentWatchTogetherMenu() }
        guard let tab = PaneTab(rawValue: name) else { return }
        presentPane(tab)
        if let pill = pill(for: tab) { rail?.setFocusLanding(pill) }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }
    #endif

    /// The tab the open pane shows, nil when no pane is open.
    private var openPaneTab: PaneTab?

    private func paneTab(for pill: PlayerInfoPillButton) -> PaneTab? {
        guard let rail else { return nil }
        switch pill {
        case rail.infoButton: return .info
        case rail.chaptersButton: return .chapters
        case rail.upNextButton: return .upNext
        case rail.insightsButton: return .insights
        case rail.detailsButton: return .details
        case rail.playbackOptionsButton: return .playbackOptions
        default: return nil
        }
    }

    private func pill(for tab: PaneTab) -> PlayerInfoPillButton? {
        switch tab {
        case .info: return rail?.infoButton
        case .chapters: return rail?.chaptersButton
        case .upNext: return rail?.upNextButton
        case .insights: return rail?.insightsButton
        case .details: return rail?.detailsButton
        case .playbackOptions: return rail?.playbackOptionsButton
        }
    }

    /// Opens AVKit's info pane on `tab`, or switches an open one to it.
    private func presentPane(_ tab: PaneTab) {
        guard let rail, let vm = viewModel, let content = paneContent(tab, vm: vm) else { return }
        let openPane = activeRailPanel?.isPane == true ? activeRailPanel : nil
        if openPane == nil {
            guard rail.alpha > 0.5, !vm.isScrubbing else { return }
            activeRailPanel?.dismissPanel()
        }
        guard let tabPill = pill(for: tab) else { return }
        // Insights' sub-tabs go on the pill row; Up from its content returns to the shown one.
        let insights = content.view as? InsightsPanelContainerView
        let subTabs = insights.map { $0.availableTabs.count > 1 ? $0.availableTabs : [] } ?? []
        let selectedSubTab = insights.flatMap { $0.availableTabs.firstIndex(of: $0.currentTab) } ?? 0
        weak var panelRef: PlayerRailPanelView?
        rail.setInsightsTabs(subTabs.map(\.title), selected: selectedSubTab) { [weak insights, weak rail] index in
            guard let insights, insights.availableTabs.indices.contains(index) else { return }
            insights.select(insights.availableTabs[index])
            if let tab = rail?.insightsTab(at: index) { panelRef?.setReturnTarget(tab) }
        }
        let panel = PlayerRailPanelView.presentPane(
            content: content.view, cardWidth: content.cardWidth, in: view, rail: rail,
            pill: rail.insightsTab(at: selectedSubTab) ?? tabPill,
            riders: [progressBar].compactMap { $0 }, replacing: openPane)
        panelRef = panel
        openPaneTab = tab
        rail.setSelectedPill(tabPill)
        (content.view as? PlayerCardRowView)?.scrollToCurrent()
        adoptRailPanel(panel)
    }

    private func paneContent(_ tab: PaneTab, vm: UniversalPlayerViewModel) -> (view: UIView, cardWidth: CGFloat?)? {
        switch tab {
        case .info:
            let meta = vm.metadata
            var badges: [String] = []
            if let rating = meta.displayContentRating { badges.append(rating) }
            // No SD badge: Apple's TV app has none.
            switch meta.Media?.first?.videoResolution?.lowercased() {
            case "4k", "2160": badges.append("4K")
            case "1080", "720": badges.append("HD")
            default: break
            }
            if meta.hasDolbyVision { badges.append("Dolby Vision") } else if meta.hasHDR { badges.append("HDR") }
            if !vm.subtitleTracks.isEmpty { badges.append("CC") }
            let card = PlayerInfoCardView(content: .init(
                posterURL: vm.nowPlayingArtworkURL,
                title: meta.type == "episode" ? (meta.grandparentTitle ?? vm.title) : vm.title,
                summary: meta.summary,
                genre: meta.Genre?.first?.tag,
                runtimeMinutes: meta.duration.map { $0 / 60000 },
                badges: badges))
            card.onFromBeginning = { [weak self, weak vm] in
                self?.activeRailPanel?.dismissPanel()
                vm?.endReplayWindow(reason: "from beginning")
                Task {
                    await vm?.seek(to: 0)
                    vm?.resume()
                }
            }
            card.onExpandSummary = { [weak self, weak vm] _ in
                guard let vm else { return }
                self?.presentDescription(vm.metadata.summary ?? "")
            }
            return (card, nil)

        case .chapters:
            let chapters = vm.metadata.Chapter ?? []
            guard !chapters.isEmpty else { return nil }
            let now = vm.currentTime
            let cards = chapters.enumerated().map { index, chapter -> PlayerCardRowView.Card in
                let start = TimeInterval(chapter.startTimeOffset ?? 0) / 1000
                let end = chapter.endTimeOffset.map { TimeInterval($0) / 1000 } ?? .infinity
                let watching = now >= start && now < end
                return PlayerCardRowView.Card(
                    imageURL: vm.chapterThumbnailURL(chapter),
                    stillLoader: { [weak vm] in await vm?.chapterStill(at: start) },
                    eyebrow: watching ? String(localized: "Watching") : nil,
                    title: chapter.tag ?? String(localized: "Chapter \(index + 1)"),
                    isCurrent: watching,
                    onSelect: { [weak self, weak vm] in
                        self?.activeRailPanel?.dismissPanel()
                        vm?.endReplayWindow(reason: "chapter pick")
                        Task { await vm?.seek(to: start, exact: true) }
                    })
            }
            let row = PlayerCardRowView(cards: cards)
            return (row, nil)

        case .upNext:
            if let queue = vm.playQueue { return (playlistRow(queue, vm: vm), nil) }
            guard !upNextEpisodesCache.isEmpty else { return nil }
            let currentKey = vm.metadata.ratingKey
            let episodes = upNextEpisodesCache
            let cards = episodes.map { episode -> PlayerCardRowView.Card in
                let state = UpNextRowState.state(for: episode, in: episodes, currentRatingKey: currentKey)
                let isCurrent = state == .nowPlaying
                let eyebrow: String? = switch state {
                case .nowPlaying: String(localized: "Watching")
                case .upNext: String(localized: "Up Next")
                case .watched: String(localized: "Watched")
                case .future: episode.index.map { String(localized: "Episode \($0)") }
                }
                let thumb = vm.providerThumbnailURL(for: episode) ?? episode.thumb.flatMap {
                    PlexNetworkManager.shared.buildThumbnailURL(
                        serverURL: vm.serverURL, authToken: vm.authToken, thumbPath: $0, width: 640, height: 360)
                }
                return PlayerCardRowView.Card(
                    imageURL: thumb,
                    eyebrow: eyebrow,
                    title: episode.title ?? String(localized: "Episode"),
                    isCurrent: isCurrent,
                    onSelect: { [weak self, weak vm] in
                        self?.activeRailPanel?.dismissPanel()
                        guard !isCurrent else { return }
                        vm?.exitControlsFocus()
                        Task { await vm?.playEpisode(episode) }
                    })
            }
            return (PlayerCardRowView(cards: cards), nil)

        case .insights:
            guard insightsButtonShouldBeAvailable else { return nil }
            let insights = InsightsPanelContainerView(
                cast: insightsCastCache,
                trivia: insightsTriviaCache,
                suppressedTriviaIDs: suppressedTriviaIDsCache)
            insights.onReadBio = { [weak self] in self?.presentDescription($0) }
            return (insights, nil)

        case .details:
            // Live stats exist only on the aether route (an AetherPlayer is present).
            let statsProvider: (() -> AetherAdvancedStats?)? =
                vm.aetherPlayer != nil ? { [weak vm] in vm?.aetherPlayer?.advancedStats() } : nil
            let details = PlayerDetailsPaneView(
                media: PlayerDetailsPaneView.mediaSections(metadata: vm.metadata, modes: vm.streamingModeInfo,
                                                           dolbyVision: vm.aetherPlayer?.dolbyVisionPlayback,
                                                           enhancementLayer: vm.aetherPlayer?.dolbyVisionEnhancementLayer,
                                                           profile7Mode: vm.aetherPlayer?.dolbyVisionProfile7Mode,
                                                           enhanceDialogue: SystemAudioAdjustment.dialogueSummary,
                                                           upscale: vm.aetherPlayer?.upscaleSummary,
                                                           picture: vm.pictureSummary),
                statsProvider: statsProvider)
            return (details, nil)

        case .playbackOptions:
            // One card per setting; a new setting is one more entry here and one menu builder below.
            let quality = Self.qualityCardText(vm)
            let picture = Self.pictureCardText(vm)
            let row = PlayerCardRowView(cards: [
                .init(title: String(localized: "Speed"), value: Self.speedLabel(vm.playbackSpeed),
                      isCurrent: playbackCard == 0, onSelect: { [weak self] in self?.openPlaybackMenu(card: 0) }),
                .init(title: String(localized: "Quality"), value: quality.value, detail: quality.detail,
                      isCurrent: playbackCard == 1, onSelect: { [weak self] in self?.openPlaybackMenu(card: 1) }),
                .init(title: String(localized: "Picture"), value: picture.value, detail: picture.detail,
                      isCurrent: playbackCard == 2, onSelect: { [weak self] in self?.openPlaybackMenu(card: 2) }),
            ])
            playbackOptionsRow = row
            return (row, nil)
        }
    }

    // MARK: - Playback Options

    /// The card whose menu was last open; Down from the pill lands on it.
    private var playbackCard = 0
    private weak var playbackOptionsRow: PlayerCardRowView?

    private static func speedLabel(_ speed: Float) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2))) + "x"
    }

    /// Auto also says what it is playing.
    private static func qualityCardText(_ vm: UniversalPlayerViewModel) -> (value: String, detail: String?) {
        (vm.qualityChoice.label, vm.qualityChoice == .auto ? qualityPlaying(vm) : nil)
    }

    private static func qualityPlaying(_ vm: UniversalPlayerViewModel) -> String {
        String(localized: "Playing \(vm.activeStreamPlan.step?.label ?? String(localized: "Original"))")
    }

    private func refreshQualityCard() {
        guard let vm = viewModel, let row = playbackOptionsRow, openPaneTab == .playbackOptions else { return }
        let text = Self.qualityCardText(vm)
        row.setValue(text.value, detail: text.detail, at: 1)
    }

    /// The position, and the adjustment on it when there is one.
    private static func pictureCardText(_ vm: UniversalPlayerViewModel) -> (value: String, detail: String?) {
        (vm.picturePosition.title, vm.picturePosition != .center && vm.pictureNudge != 0
            ? PictureNudge.formatted(vm.pictureNudge) : nil)
    }

    private func refreshPictureCard() {
        guard let vm = viewModel, let row = playbackOptionsRow, openPaneTab == .playbackOptions else { return }
        let text = Self.pictureCardText(vm)
        row.setValue(text.value, detail: text.detail, at: 2)
    }

    /// Speed: AVKit's set, the current pick checked.
    private func speedMenu(_ vm: UniversalPlayerViewModel) -> CardTrackListView {
        let rows = UniversalPlayerViewModel.playbackSpeeds.enumerated().map { index, speed in
            CardTrackListView.Row(title: Self.speedLabel(speed), subtitle: nil, trackId: index,
                                  isSelected: speed == vm.playbackSpeed)
        }
        return CardTrackListView(header: String(localized: "Speed"), rows: rows, onSelect: { [weak vm, weak self] index in
            if let index, UniversalPlayerViewModel.playbackSpeeds.indices.contains(index) {
                vm?.setPlaybackSpeed(UniversalPlayerViewModel.playbackSpeeds[index])
            }
            self?.activeRailPanel?.dismissPanel()
        })
    }

    /// Quality: every choice, the session's pick checked; Auto says what it is playing.
    private func qualityMenu(_ vm: UniversalPlayerViewModel) -> CardTrackListView {
        let choices = StreamingQuality.allChoices
        let rows = choices.enumerated().map { index, choice in
            CardTrackListView.Row(
                title: choice.label,
                subtitle: choice == .auto && vm.qualityChoice == .auto ? Self.qualityPlaying(vm) : nil,
                trackId: index,
                isSelected: choice == vm.qualityChoice)
        }
        return CardTrackListView(header: String(localized: "Quality"), rows: rows, onSelect: { [weak vm, weak self] index in
            if let index, choices.indices.contains(index) { vm?.selectQuality(choices[index]) }
            self?.activeRailPanel?.dismissPanel()
        })
    }

    /// Picture: where a letterboxed picture sits, saved for every title. Away from Center the
    /// adjustment shows on the checked row, and Move Up, Move Down and Reset step it with the
    /// menu left open so the picture can be watched while it moves.
    private func pictureMenu(_ vm: UniversalPlayerViewModel) -> CardTrackListView {
        let positions = PicturePosition.allCases
        let current = vm.picturePosition
        let adjustable = current != .center && vm.canAdjustPicture(in: view.bounds.size)
        let rows = positions.enumerated().map { index, position in
            CardTrackListView.Row(title: position.title,
                                  subtitle: adjustable && position == current ? PictureNudge.formatted(vm.pictureNudge) : nil,
                                  trackId: index, isSelected: position == current)
        }
        weak var menu: CardTrackListView?
        func adjust(_ title: String, by steps: @escaping (Int) -> Int) -> CardActionConfig {
            CardActionConfig(title: title) { [weak vm] _ in
                guard let vm else { return }
                vm.adjustPictureNudge(bySteps: steps(vm.pictureNudge))
                if let index = positions.firstIndex(of: current) {
                    menu?.updateTrack(index, subtitle: PictureNudge.formatted(vm.pictureNudge))
                }
            }
        }
        let actions = !adjustable ? [] : [
            adjust(String(localized: "Move Up")) { _ in 1 },
            adjust(String(localized: "Move Down")) { _ in -1 },
            adjust(String(localized: "Reset")) { -$0 },
        ]
        let list = CardTrackListView(header: String(localized: "Picture"), rows: rows, actions: actions,
                                     onSelect: { [weak vm, weak self] index in
            if let index, positions.indices.contains(index) { vm?.setPicturePosition(positions[index]) }
            self?.activeRailPanel?.dismissPanel()
        })
        menu = list
        return list
    }

    /// Opens a card's menu over the Playback Options pill. A pane and a popup cannot share the
    /// panel slot, so the pane closes under the menu and comes back when the menu does.
    private func openPlaybackMenu(card: Int) {
        guard let vm = viewModel, let rail else { return }
        let menu = switch card {
        case 0: speedMenu(vm)
        case 1: qualityMenu(vm)
        default: pictureMenu(vm)
        }
        guard presentRailPanel(content: menu, width: CardTrackListView.menuWidth, from: rail.playbackOptionsButton),
              let popup = activeRailPanel else { return }
        playbackCard = card
        let adopted = popup.onDismiss
        popup.onDismiss = { [weak self] in
            adopted?()
            // Next turn: a panel that superseded this one has been adopted by then, and a
            // hidden rail refuses the pane.
            DispatchQueue.main.async {
                guard let self, self.activeRailPanel == nil, let pill = self.rail?.playbackOptionsButton else { return }
                self.rail?.setFocusLanding(pill)
                self.presentPane(.playbackOptions)
            }
        }
    }

    /// The Playlist pane: a window of queue entries around the current one, indexed by queue position.
    private func playlistRow(_ queue: PlayQueue<PlaylistEntry>, vm: UniversalPlayerViewModel) -> PlayerCardRowView {
        let window = UpNextRowState.queueWindow(count: queue.entries.count, currentIndex: queue.index)
        let cards = window.map { index -> PlayerCardRowView.Card in
            let item = queue.entries[index].item
            let isCurrent = UpNextRowState.queueState(at: index, currentIndex: queue.index) == .nowPlaying
            let eyebrow: String? = if isCurrent {
                String(localized: "Watching")
            } else if item.kind == .movie {
                String(localized: "Movie")
            } else if item.kind == .episode, let season = item.seasonNumber, let episode = item.episodeNumber {
                String(localized: "S\(season) E\(episode)")
            } else {
                nil
            }
            return PlayerCardRowView.Card(
                imageURL: UniversalPlayerViewModel.queueThumbnailURL(for: item),
                eyebrow: eyebrow,
                title: item.title,
                isCurrent: isCurrent,
                onSelect: { [weak self, weak vm] in
                    self?.activeRailPanel?.dismissPanel()
                    guard !isCurrent else { return }
                    vm?.exitControlsFocus()
                    Task { await vm?.playQueueEntry(at: index) }
                })
        }
        return PlayerCardRowView(cards: cards)
    }

    /// Shared by popups and panes: Menu echo guard, dismissal bookkeeping,
    /// auto-hide suspension and focus.
    private func adoptRailPanel(_ panel: PlayerRailPanelView) {
        if !panel.isPane {
            openPaneTab = nil
            rail?.setSelectedPill(nil)
            rail?.setInsightsTabs([], selected: 0, onFocus: nil)
        }
        // The system's Menu gesture recognizer races the panel's own
        // responder-chain consumption and calls dismiss(animated:) on this
        // VC afterwards — arm the block so that echo is swallowed instead
        // of force-dismissing a panel that just handled Menu internally.
        panel.onMenuHandled = { [weak self] in self?.remoteInput.blockDismissTemporarily() }
        panel.onDismiss = { [weak self, weak panel] in
            guard let self else { return }
            // Identity guard: a superseding presentation can make this
            // completion fire after `activeRailPanel` describes a newer panel.
            if self.activeRailPanel === panel {
                self.activeRailPanel = nil
                self.openPaneTab = nil
                // AVKit returns focus to the bar when a pane closes.
                if panel?.isPane == true { self.rail?.resetFocusMemory() }
                self.rail?.setSelectedPill(nil)
                self.rail?.setInsightsTabs([], selected: 0, onFocus: nil)
                // Re-arm the container's Left/Right recognizers. An ENABLED
                // recognizer on an ancestor intercepts a press even when its
                // handler no-ops, so `isEnabled` has to track panel presence,
                // not just `controlsFocusActive`.
                self.applyChromeVisibility()
                self.viewModel?.isRailPanelOpen = self.descriptionOverlay != nil
            }
            self.setNeedsFocusUpdate(); self.updateFocusIfNeeded()
        }
        activeRailPanel = panel
        restartPaneIdleTimer()
        // Disarm them for the panel that just came up (see above).
        applyChromeVisibility()
        // A rail panel is a full-screen-adjacent overlay the pause screen
        // must not show through/around — see
        // UniversalPlayerViewModel.isRailPanelOpen.
        viewModel?.isRailPanelOpen = true
        view.setNeedsFocusUpdate(); view.updateFocusIfNeeded()
    }

    /// The TV app's title block: an episode reads "S1, E1 • Pilot" over the show,
    /// a movie its year over the title. Runtime, rating and audio live in the Info tab.
    private func applyRailMetadata(vm: UniversalPlayerViewModel) {
        let meta = vm.metadata
        guard meta.type == "episode", let show = meta.grandparentTitle else {
            rail?.setTitle(vm.title, eyebrow: vm.subtitle)
            return
        }
        let number = [meta.parentIndex.map { String(localized: "S\($0)") }, meta.index.map { String(localized: "E\($0)") }]
            .compactMap { $0 }.joined(separator: ", ")
        let eyebrow = [number, meta.title ?? ""].filter { !$0.isEmpty }.joined(separator: " • ")
        rail?.setTitle(show, eyebrow: eyebrow.isEmpty ? nil : eyebrow)
    }

    // MARK: - Notices

    /// Mounted on the first notice, always above whatever is on screen then.
    private func showNotice(_ notice: PlaybackNotice?) {
        if noticeCard == nil, notice != nil {
            let card = PlayerNoticeCardView()
            view.addSubview(card)
            card.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -PlayerRailView.sideInset),
                card.topAnchor.constraint(equalTo: view.topAnchor, constant: 60),
            ])
            noticeCard = card
        }
        if let card = noticeCard, notice != nil { view.bringSubviewToFront(card) }
        noticeCard?.show(notice)
    }

    // MARK: - Post-video (Up Next)

    /// Mount or unmount the Up Next page and hand it focus. The focus update is
    /// required: `preferredFocusEnvironments` alone changes nothing.
    private func applyPostVideoState(_ state: PostVideoState) {
        if state != .hidden {
            let overlay = postVideoOverlay ?? makePostVideoOverlay()
            if overlay.superview == nil {
                let scrim = SideScrimView()
                scrim.alpha = 0
                view.addSubview(scrim)
                scrim.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    scrim.topAnchor.constraint(equalTo: view.topAnchor),
                    scrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                    scrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    scrim.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.6),
                ])
                postVideoScrim = scrim
                UIView.animate(withDuration: 0.5) { scrim.alpha = 1 }
                view.addSubview(overlay)
                overlay.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -PlayerRailView.sideInset),
                    overlay.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                ])
                overlay.growOrigin = upNextGrowOrigin
            }
            upNextGrowOrigin = nil
            refreshPostVideoContent()
        } else if let overlay = postVideoOverlay {
            // A departing card is not the focus owner; the next presentation builds a new one.
            postVideoOverlay = nil
            let scrim = postVideoScrim
            postVideoScrim = nil
            UIView.animate(withDuration: 0.35, animations: { scrim?.alpha = 0 },
                           completion: { _ in scrim?.removeFromSuperview() })
            let refocus = { [weak self] in
                self?.setNeedsFocusUpdate()
                self?.updateFocusIfNeeded()
            }
            if viewModel?.upNextCollapsed == true, let pill = skipPill {
                // The card shrinks into the pill, which shows up as it arrives.
                view.layoutIfNeeded()
                let target = pill.frame
                if pill.alpha > 0 {
                    // Model alpha stays 1 so the pill takes focus now; the delay hides it until then.
                    pill.layer.removeAllAnimations()
                    pill.alpha = 0
                    UIView.animate(withDuration: 0.2, delay: PostVideoOverlayView.morphDuration - 0.15) { pill.alpha = 1 }
                }
                overlay.shrink(into: target, completion: refocus)
            } else {
                overlay.slideOut(completion: refocus)
            }
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func makePostVideoOverlay() -> PostVideoOverlayView {
        let overlay = PostVideoOverlayView()
        overlay.onPlayNext = { [weak self] in
            guard let vm = self?.viewModel else { return }
            Task { await vm.playNextEpisode() }
        }
        overlay.onDismiss = { [weak self] in
            guard let vm = self?.viewModel else { return }
            // Mid-countdown the button stops the countdown and leaves the page
            // up; with no countdown it folds into the Up Next pill.
            if vm.countdownSeconds > 0 && !vm.isCountdownPaused {
                vm.cancelCountdown()
            } else {
                vm.closePostVideo()
            }
        }
        overlay.onUserFocusMove = { [weak self] in
            guard let vm = self?.viewModel else { return }
            if vm.countdownSeconds > 0 && !vm.isCountdownPaused { vm.cancelCountdown() }
        }
        postVideoOverlay = overlay
        return overlay
    }

    private func refreshPostVideoContent() {
        guard let vm = viewModel, let overlay = postVideoOverlay, overlay.superview != nil else { return }
        overlay.configure(
            nextEpisode: vm.nextEpisode,
            serverURL: vm.serverURL,
            authToken: vm.authToken,
            thumbnailURL: vm.nextEpisode.flatMap(vm.providerThumbnailURL(for:)),
            errorMessage: vm.nextEpisodeError
        )
        overlay.setCountdown(
            remaining: vm.countdownSeconds,
            total: vm.countdownTotalSeconds,
            isPaused: vm.isCountdownPaused
        )
        // After the content, which sets the card's size for a grow from the pill. Reads the live
        // state, already past `.loading` if the fetch finished: only a real card comes in.
        overlay.setLoading(vm.postVideoState != .showingEpisodeSummary)
    }

    /// Single writer for every chrome alpha and focus gate, so no two sinks fight
    /// over one view. Runs on every clock tick; the change guards keep that free.
    private func applyChromeVisibility() {
        guard let vm = viewModel else { return }
        let ambient = vm.pausePresentation != .frame
        let ambientChanged = ambient != lastAmbient
        lastAmbient = ambient
        let isLoading = vm.playbackState == .loading || vm.playbackState == .idle
        // The Up Next card sits over the video alone.
        let chromeVisible = (vm.showControls || vm.isScrubbing || vm.showsSkipBar)
            && !ambient && vm.postVideoState == .hidden
        // A skip with the controls hidden shows the bar alone, as AVKit does.
        let railVisible = chromeVisible && vm.showControls && !vm.isScrubbing
        if !chromeVisible { progressBar?.clearSkipIndicator() }

        // Every appearance of the rail starts on the scrubber; focus memory
        // lasts one visit (an open panel still counts as in the rail).
        if railVisible && !railWasVisible { rail?.resetFocusMemory() }
        railWasVisible = railVisible
        let paused = vm.playbackState == .paused && !ambient && hasPlayedSinceLoad
        // The pause screen carries the title and the time left, so nothing of
        // the chrome stays up under it.
        let scrubberVisible = chromeVisible
        let railAlpha: CGFloat = railVisible ? 1 : 0

        // The proxy is the rail's first focus landing, focusable as soon as the
        // chrome is up. `proxyHasFocus` keeps it focusable through a scrub it
        // started, which clears `railVisible`.
        let proxyHasFocus = scrubberProxy?.isFocused == true
        // AVKit's info pane takes the bar's place while it is open.
        let paneOpen = activeRailPanel.map { $0.isPane && $0.window != nil } ?? false
        scrubberProxy?.isFocusEnabled = !paneOpen
            && ((railVisible && !isLoading) || (proxyHasFocus && !isLoading && !ambient))

        // The content anchor holds focus whenever nothing else should. In the
        // error state it is hidden so it cannot occlude the error buttons.
        let failed = vm.playbackState.isFailed
        let anchorEnabled = vm.postVideoState == .hidden
            && !failed
            && pauseInsights == nil
            && !vm.controlsFocusActive
            && !vm.skipPillOwnsFocus
        // Requested after the alpha writes below: the pill and rail accept focus
        // only once their model alpha is 1.
        var anchorNeedsFocusUpdate = false
        if failed {
            // Handed off one beat later, once SwiftUI has mounted the overlay
            // (see `handOffFocusToErrorOverlay`); until then the anchor keeps
            // focus, so the request is made from an environment that holds it.
            scheduleErrorOverlayHandoff()
        } else {
            anchorNeedsFocusUpdate = (contentAnchor.isFocused && !anchorEnabled)
                || contentAnchor.isHidden
            contentAnchor.isFocusEnabled = anchorEnabled
            contentAnchor.isHidden = false
        }
        if vm.postVideoState != .hidden || failed {
            // Drop a press in flight. Keyed on these states, not `anchorEnabled`,
            // because the skip pill takes content presses while the anchor is off.
            remoteInput.cancelPendingPress()
        }

        // The skip pill: over the video while the controls are hidden (unless Menu
        // dismissed it), in the rail's tool row while they are up (#556).
        let skipAvailable = vm.showsSkipPill && !isLoading && !ambient && vm.postVideoState == .hidden
        let pillInRail = skipAvailable && railVisible && !paneOpen
        let skipVisible = pillInRail || (skipAvailable && !chromeVisible && !vm.skipPillDismissed)
        let pillHomeChanged = pillInRail == (rail?.skipPillSlot.isHidden ?? !pillInRail)

        // Whether the pill owns focus. Re-resolved after the alpha write below.
        let ownsFocus = vm.skipPillOwnsFocus
        let ownershipChanged = ownsFocus != lastSkipPillOwnsFocus
        lastSkipPillOwnsFocus = ownsFocus

        // The panel anchors to the rail, so it goes when the rail does.
        if !railVisible {
            activeRailPanel?.dismissPanel()
        }

        let targets: [(UIView?, CGFloat)] = [
            (chromeScrim, chromeVisible ? 1 : 0),
            (progressBar, scrubberVisible && !paneOpen ? 1 : 0),
            (rail, railAlpha),
            (skipPill, skipVisible ? 1 : 0),
            (pausedDimView, paused ? 1 : 0),
            // The pause screen covers the frame the captions belong to (#428).
            (captionOverlay, ambient ? 0 : 1),
        ]
        let targetsChanged = targets.contains(where: { view, alpha in
            view.map { abs($0.alpha - alpha) > 0.01 } == true
        })
        // Captions lift on the same animation block as the rail. Set before the
        // guard so the state stays correct on the early-out path.
        let captionLiftChanged = captionOverlay.map { $0.controlsVisible != chromeVisible || $0.paneOpen != paneOpen } ?? false
        captionOverlay?.controlsVisible = chromeVisible
        captionOverlay?.paneOpen = paneOpen
        // The clock toggle lasts while the controls are up; they come back on play time.
        // Reset as they appear, not as they fade, so the labels never change on their way out.
        if chromeVisible, let bar = progressBar, bar.alpha < 0.01 { bar.setShowsClockTimes(false) }
        guard targetsChanged || ownershipChanged || captionLiftChanged
                || pillHomeChanged else {
            if anchorNeedsFocusUpdate {
                setNeedsFocusUpdate()
                updateFocusIfNeeded()
            }
            return
        }
        // The pause screen's arrival: the paused dim and chrome hand over to its scrim on its clock.
        let fade = ambientChanged && ambient ? PauseScreenView.fadeDuration : 0.25
        UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            for (view, alpha) in targets { view?.alpha = alpha }
            if captionLiftChanged { self.captionOverlay?.layoutIfNeeded() }
            if pillHomeChanged {
                self.rail?.skipPillSlot.isHidden = !pillInRail
                NSLayoutConstraint.deactivate(pillInRail ? self.floatingPillConstraints : self.railPillConstraints)
                NSLayoutConstraint.activate(pillInRail ? self.railPillConstraints : self.floatingPillConstraints)
                self.view.layoutIfNeeded()
            }
        }
        // Model alpha is now 1 for a visible pill, so the engine will accept it
        // as a focus target. Re-resolve toward/away from the pill (or off the
        // anchor) exactly once.
        if ownershipChanged || anchorNeedsFocusUpdate {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    // MARK: - Pause screen

    /// Single writer for the pause screen and for the picture's push-in under it.
    /// Every way out of a pause (resume, Back, any input, an item swap, an error,
    /// a stop) returns `pausePresentation` to `.frame`, which lands here.
    private func applyPauseScreen() {
        guard let vm = viewModel, let pauseScreen else { return }
        let tier: PauseScreenView.Tier
        // The Up Next page owns the screen; the pause screen would draw under its card.
        switch vm.postVideoState == .hidden ? vm.pausePresentation : .frame {
        case .frame:
            closePauseInsights()
            pauseScreen.hide()
            return
        case .info: tier = .info
        case .art: tier = .art
        case .dimmed: tier = .dimmed
        }
        // No frame exists while the engine is torn down after a sleep (#523): the art stands in.
        let parked = vm.aetherPlayer?.isParkedForReload ?? false
        if pauseScreen.isShowing {
            pauseScreen.update(tier: tier, parked: parked)
        } else {
            pauseScreen.show(content: pauseScreenContent(vm), tier: tier, parked: parked)
        }
    }

    private func pauseScreenContent(_ vm: UniversalPlayerViewModel) -> PauseScreenView.Content {
        let metadata = vm.metadata
        return PauseScreenView.Content(
            title: PauseScreenText.title(for: metadata),
            logo: vm.titleLogoImage,
            detailLine: PauseScreenText.detailLine(for: metadata),
            synopsis: PauseScreenText.synopsis(for: metadata),
            artURL: vm.ambientBackdropURL,
            insightsAvailable: pauseInsightsAvailable
        )
    }

    /// Down from the pause screen's hint: Insights over the pause screen, no chrome.
    private func openPauseInsights() {
        guard pauseInsights == nil, let vm = viewModel, let pauseScreen,
              let insights = paneContent(.insights, vm: vm)?.view as? InsightsPanelContainerView else { return }
        let panel = PauseInsightsView(insights: insights)
        panel.onClose = { [weak self] in self?.closePauseInsights() }
        // Above the anchor, which would otherwise occlude it; the anchor is gated off meanwhile.
        view.insertSubview(panel, aboveSubview: contentAnchor)
        panel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PlayerRailView.sideInset),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -PlayerRailView.sideInset),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -50),
        ])
        pauseInsights = panel
        pauseScreen.setPanelUp(true)
        view.layoutIfNeeded()
        panel.alpha = 0
        panel.transform = CGAffineTransform(translationX: 0, y: 40)
        UIView.animate(withDuration: 0.4, delay: 0, options: [.curveEaseOut]) {
            panel.alpha = 1
            panel.transform = .identity
        }
        applyChromeVisibility()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func closePauseInsights() {
        guard let panel = pauseInsights else { return }
        pauseInsights = nil
        pauseScreen?.setPanelUp(false)
        UIView.animate(withDuration: 0.25, animations: { panel.alpha = 0 }) { _ in panel.removeFromSuperview() }
        panel.isUserInteractionEnabled = false
        applyChromeVisibility()
        // Next turn: Up closes from inside a focus update, which ignores a new request.
        DispatchQueue.main.async { [weak self] in
            self?.setNeedsFocusUpdate()
            self?.updateFocusIfNeeded()
        }
    }

    /// Set while a handoff to the error overlay is waiting to run.
    private var errorOverlayHandoffPending = false

    private func scheduleErrorOverlayHandoff() {
        guard !contentAnchor.isHidden, !errorOverlayHandoffPending else { return }
        errorOverlayHandoffPending = true
        // The overlay makes its own focus claim 0.05s after it appears for the
        // same reason (the engine takes a beat to register a new SwiftUI focus
        // container); this runs just after it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.handOffFocusToErrorOverlay()
        }
    }

    /// Hide the anchor and move focus into the SwiftUI hierarchy, where the
    /// error overlay's default focus picks its button. Done while the anchor
    /// still holds focus, because a request from an environment that does not
    /// contain focus is ignored, and SwiftUI's own claim cannot pull focus out
    /// of a UIKit view outside its hosting view.
    private func handOffFocusToErrorOverlay() {
        errorOverlayHandoffPending = false
        guard viewModel?.playbackState.isFailed == true else { return }
        contentAnchor.isFocusEnabled = false
        contentAnchor.isHidden = true
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// Sync the pill's title, drive the auto-skip fill sweep, and re-evaluate
    /// visibility and focus ownership. A mid-countdown re-show fills from the
    /// remaining seconds so the sweep still ends with the skip.
    private func refreshSkipPill() {
        // Held while Up Next is up, so the pill it grew from doesn't change its label as it fades.
        if viewModel?.postVideoState == .hidden {
            skipPill?.setTitle(viewModel?.skipButtonDisplayLabel, for: .normal)
        }
        // Apply visibility BEFORE measuring for the fill: beginFill reads the
        // pill's laid-out width, which is only correct once it's on screen.
        applyChromeVisibility()
        let seconds = viewModel?.skipCountdownSeconds ?? 0
        if seconds > 0 {
            if skipPill?.isFillRunning == false {
                skipPill?.beginFill(duration: TimeInterval(seconds))
            }
        } else {
            skipPill?.cancelFill()
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)

        // `controlsFocusActive` ("the rail owns focus") gates all seek input, so
        // drive it from where focus lands. Skip a transient nil destination: a
        // panel dismiss passes through one and would reset the rail's focus memory.
        if let vm = viewModel, context.nextFocusedItem != nil {
            vm.scrubberOwnsFocus = context.nextFocusedView.map { $0 === scrubberProxy } ?? false
            let elsewhereInRail = context.nextFocusedView.map { $0 !== scrubberProxy && railOwnsFocus($0) } ?? false
            progressBar?.setFocusDimmed(elsewhereInRail, coordinator: coordinator)
            if railOwnsFocus(context.nextFocusedView) {
                vm.enterControlsFocus()
            } else {
                vm.exitControlsFocus()
            }
            // A user's move (not a re-resolution) counts as input for the paused poster,
            // except inside Insights raised over it.
            let inPauseInsights = [context.previouslyFocusedView, context.nextFocusedView]
                .contains { view in pauseInsights.map { view?.isDescendant(of: $0) == true } ?? false }
            if !context.focusHeading.isEmpty && !inPauseInsights { vm.hidePausedPoster() }
        }
        restartPaneIdleTimer()
    }

    private func restartPaneIdleTimer() {
        paneIdleTimer?.invalidate()
        paneIdleTimer = nil
        guard let pane = activeRailPanel, pane.isPane else { return }
        // Closes 8s after the last move on the pills; never while focus is in the pane.
        let focused = UIFocusSystem.focusSystem(for: view)?.focusedItem as? UIView
        if focused?.isDescendant(of: pane) == true { return }
        paneIdleTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                // The full summary is its own screen; closing it moves focus and re-arms.
                guard let self, let vm = self.viewModel, let pane = self.activeRailPanel, pane.isPane,
                      self.descriptionOverlay == nil, !vm.isScrubbing else { return }
                pane.dismissPanel()
                // AVKit takes the chrome with the pane; paused keeps Rivulet's own rule.
                if vm.playbackState == .playing { vm.showControls = false }
            }
        }
    }

    /// The scrubber proxy is a SIBLING of the rail, not a descendant (see the
    /// setup comment at `railView.scrubberFocusProxy = proxy`), so "focus is in
    /// the rail" needs both roots.
    private func railOwnsFocus(_ view: UIView?) -> Bool {
        guard let view else { return false }
        if let proxy = scrubberProxy, view === proxy { return true }
        if let rail, view.isDescendant(of: rail) { return true }
        // The skip pill while it sits in the rail's tool row (#556).
        if let pill = skipPill, view === pill, rail?.skipPillSlot.isHidden == false { return true }
        // A presented panel counts as the rail, or its dismiss loses the button
        // that opened it.
        if let panel = activeRailPanel, panel.window != nil, view.isDescendant(of: panel) { return true }
        return false
    }
}

/// AVKit's control dimming, measured from its pixels: clear down to y 384 of
/// 1080, darkening linearly to black 0.55 at y 985, flat below.
final class ChromeScrimView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        let gradient = layer as! CAGradientLayer
        gradient.colors = [
            UIColor.black.withAlphaComponent(0).cgColor,
            UIColor.black.withAlphaComponent(0.55).cgColor,
            UIColor.black.withAlphaComponent(0.55).cgColor,
        ]
        gradient.locations = [0.356, 0.912, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Right-side legibility gradient behind the Up Next card: `ChromeScrimView`'s
/// stops, turned to run left to right.
final class SideScrimView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let gradient = layer as! CAGradientLayer
        gradient.colors = [
            UIColor.black.withAlphaComponent(0).cgColor,
            UIColor.black.withAlphaComponent(0.55).cgColor,
            UIColor.black.withAlphaComponent(0.55).cgColor,
        ]
        gradient.locations = [0, 0.6, 1]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - PlayerRemoteInputHost

extension PlayerContainerViewController: PlayerRemoteInputHost {

    var isScrubbing: Bool { viewModel?.isScrubbing ?? false }
    var scrubSpeed: Int { viewModel?.scrubSpeed ?? 0 }
    var scrubSpan: TimeInterval { viewModel?.duration ?? 0 }
    var isPaused: Bool { viewModel?.playbackState == .paused }
    var postVideoUp: Bool { viewModel.map { $0.postVideoState != .hidden } ?? false }
    var playbackFailed: Bool { viewModel?.playbackState.isFailed ?? true }
    var descriptionUp: Bool { descriptionOverlay != nil }
    var controlsVisible: Bool { viewModel?.showControls ?? false }
    var controlsFocusActive: Bool { viewModel?.controlsFocusActive ?? false }
    var controlsOwnFocus: Bool { viewModel.map { $0.controlsFocusActive || $0.isRailPanelOpen } ?? false }
    var scrubberFocused: Bool { scrubberProxy?.isFocused == true }
    var scrubberOwnsFocus: Bool { viewModel?.scrubberOwnsFocus ?? false }
    var panelOwnsPresses: Bool { activeRailPanel?.window != nil }
    var pauseInsightsUp: Bool { pauseInsights != nil }
    var skipPillOwnsFocus: Bool { viewModel?.skipPillOwnsFocus ?? false }

    func showControlsTemporarily() { viewModel?.showControlsTemporarily() }

    func hideControls() {
        withAnimation(.easeOut(duration: 0.25)) { viewModel?.showControls = false }
    }

    func toggleClockTimes() {
        if let bar = progressBar { bar.setShowsClockTimes(!bar.showsClockTimes) }
    }

    func toggleFill() { viewModel?.fillsScreen.toggle() }
    func cancelScrub() { viewModel?.cancelScrub() }
    func scrubInDirection(forward: Bool) { viewModel?.scrubInDirection(forward: forward) }
    func chapterSnap() { viewModel?.chapterSnap() }

    func animatePlaybackToggle(_ body: () -> Void) {
        withAnimation(.easeInOut(duration: 0.25), body)
    }

    /// Whether the rail, tabs included (they hide while loading), was on screen
    /// before this press, read before anything brings the chrome up: a touch tap,
    /// Play/Pause, a scrub commit or the player opening show it while focus stays here.
    func contentVerticalBegan() {
        railWasUpAtVerticalPress = (rail?.alpha ?? 0) > 0.5 && rail?.pillRowView.isHidden == false
        viewModel?.hidePausedPoster()
    }

    func openPauseInsightsIfOffered() -> Bool {
        guard pauseScreen?.showsInsightsHint == true else { return false }
        openPauseInsights()
        return true
    }

    func claimsContentPress(focusedView: UIView, type: UIPress.PressType) -> Bool {
        guard focusedView === skipPill else { return false }
        // Only Left/Right seek behind the floating pill. An Up here is usually the
        // press that just moved focus onto it, so claiming it bounces focus back.
        // In the rail's tool row the engine moves focus instead.
        return viewModel?.skipPillOwnsFocus == true && (type == .leftArrow || type == .rightArrow)
    }

    func focusControls(on landing: PlayerControlsLanding) {
        guard let vm = viewModel else { return }
        switch landing {
        case .scrubber:
            landOnScrubber()
        case .firstTool, .infoPane:
            if !vm.showControls { vm.showControlsTemporarily() }
            // The chrome sink runs a pass later; the rail must be up now for the
            // landing and the pane.
            applyChromeVisibility()
            if landing == .firstTool {
                if let tool = rail?.firstToolButton { rail?.setFocusLanding(tool) }
                vm.enterControlsFocus()
            } else {
                if let info = rail?.infoButton { rail?.setFocusLanding(info) }
                vm.enterControlsFocus()
                if !railWasUpAtVerticalPress { presentPane(.info) }
            }
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    /// Puts focus on the scrubber with the controls up, starting the controls
    /// focus mode, for Select from the content and Down from the skip pill.
    private func landOnScrubber() {
        guard let vm = viewModel else { return }
        // The chrome sink runs a pass later; the proxy must be focusable now.
        applyChromeVisibility()
        guard scrubberProxy?.isFocusEnabled == true else { return }
        rail?.resetFocusMemory()
        vm.enterControlsFocus()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    func closeDescription() { dismissDescription() }
    func exitPlayer() { dismissPlayer() }

    /// Menu: Up Next folds into its pill, the skip countdown cancels, the floating pill hides
    /// for this marker (the controls still offer it, #556). A system dismiss has no pill step.
    func closeHostLayer(for source: PlayerBackSource) -> Bool {
        guard let vm = viewModel else { return false }
        switch source {
        case .menuPress:
            if vm.postVideoState != .hidden {
                vm.closePostVideo()
            } else if vm.skipCountdownSeconds > 0 {
                vm.cancelSkipCountdown()
            } else if vm.skipPillOwnsFocus {
                vm.dismissSkipPill()
            } else {
                return false
            }
        case .systemDismiss:
            if vm.skipCountdownSeconds > 0 {
                vm.cancelSkipCountdown()
            } else if vm.postVideoState != .hidden {
                vm.closePostVideo()
            } else {
                return false
            }
        }
        return true
    }

    /// An open popup or pane closes first, even with focus outside it (on a pane's pills).
    /// Inside it, its own pressesBegan got there first.
    func closeOpenPanel(for source: PlayerBackSource) -> Bool {
        switch source {
        case .menuPress:
            guard let panel = activeRailPanel, panel.window != nil else { return false }
            if !panel.contentHandlesMenuPress() { panel.dismissPanel() }
        case .systemDismiss:
            guard let panel = activeRailPanel else { return false }
            panel.dismissPanel()
        }
        return true
    }

    /// The pause screen returns to the paused frame; else the whole chrome closes in one press.
    func peelChromeLayer() -> Bool {
        guard let vm = viewModel else { return false }
        if vm.backReturnsToPausedFrame {
            vm.dismissPauseScreen()
            return true
        }
        if (vm.controlsFocusActive || vm.showControls) && !vm.showPausedPoster {
            hideControls()
            return true
        }
        return false
    }

    /// showPausedPoster counts: the coordinator's .back consumes the press by returning to the
    /// paused frame, and by the time the fallback dismiss fires the poster flag is already cleared.
    var backClosesChrome: Bool {
        guard let vm = viewModel else { return false }
        return vm.isScrubbing || vm.backReturnsToPausedFrame || (vm.showControls && !vm.showPausedPoster)
    }

    /// The coordinator has no target: the same ladder the VOD target walks, on the view model.
    func handleBackWithoutTarget() {
        guard let vm = viewModel else { return dismissPlayer() }
        if vm.isScrubbing {
            vm.cancelScrub()
        } else if let panel = activeRailPanel {
            // A Menu press arriving with focus outside the panel; same content-first-refusal
            // contract, see RailPanelMenuHandling.
            if !panel.contentHandlesMenuPress() { panel.dismissPanel() }
        } else if vm.backReturnsToPausedFrame {
            vm.dismissPauseScreen()
        } else if vm.showPausedPoster {
            dismissPlayer()
        } else if vm.controlsFocusActive {
            vm.exitControlsFocus()
        } else if vm.showControls {
            hideControls()
        } else {
            dismissPlayer()
        }
    }
}
