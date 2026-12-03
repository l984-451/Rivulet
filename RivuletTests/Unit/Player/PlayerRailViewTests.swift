// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AVFoundation
import SwiftUI
import Testing
import UIKit
@testable import Rivulet

@MainActor
@Suite(.serialized)
struct PlayerRailViewTests {
    @Test
    func toolboxNavigationSkipsUnavailableCardsAndStopsAtTheEnds() {
        let rail = PlayerRailView()
        rail.audioButton.superview?.semanticContentAttribute = .forceLeftToRight
        rail.setFilterAvailable(true)
        rail.setWatchTogetherAvailable(true)

        #expect(rail.settingsMenuNeighbor(of: rail.audioButton, movingRight: true) === rail.filterButton)
        #expect(rail.settingsMenuNeighbor(of: rail.filterButton, movingRight: true) === rail.watchTogetherButton)
        rail.setFilterAvailable(false)
        #expect(rail.settingsMenuNeighbor(of: rail.watchTogetherButton, movingRight: false) === rail.audioButton)
        #expect(rail.settingsMenuNeighbor(of: rail.watchTogetherButton, movingRight: true) == nil)

        rail.setWatchTogetherAvailable(false)
        #expect(rail.settingsMenuNeighbor(of: rail.audioButton, movingRight: true) == nil)
    }

    enum ToolboxInput: CaseIterable {
        case click, swipe
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: ToolboxInput.allCases)
    func switchingToolboxMovesFocusToTheNewCard(_ input: ToolboxInput) async throws {
        let vm = UniversalPlayerViewModel(metadata: PlexMetadata(type: "movie"),
                                          serverURL: "http://plex.local", authToken: "t")
        let controller = PlayerContainerViewController(rootView: Color.black, viewModel: vm,
                                                       inputCoordinator: PlaybackInputCoordinator())
        let window = try TestKeyWindow(rootViewController: controller)
        window.makeKeyAndVisible()
        defer {
            controller.settingsMenuContext?.panel.dismissPanel()
            window.restorePreviousWindow()
            vm.updatePlaybackState(.idle)
        }
        vm.updatePlaybackState(.playing)
        vm.showControlsTemporarily()
        let rail = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailView }.first)
        rail.semanticContentAttribute = .forceLeftToRight
        let focus = try #require(UIFocusSystem.focusSystem(for: controller.view))
        try await waitForPlayerCondition { rail.alpha == 1 }
        rail.subtitlesButton.onPress?()
        let outgoing = try #require(controller.settingsMenuContext?.panel)
        try await waitForPlayerCondition { (focus.focusedItem as? UIView)?.isDescendant(of: outgoing) == true }

        switch input {
        case .click:
            controller.pressesBegan([TestPress(.rightArrow)], with: nil)
        case .swipe:
            let gesture = try #require(controller.view.gestureRecognizers?.compactMap { $0 as? UISwipeGestureRecognizer }
                .first { $0.direction == .right })
            let binding = try #require(gesture.delegate as? DirectionalInputBinding)
            try #require(binding.gestureRecognizerShouldBegin(gesture))
            binding.handleSwipe(gesture)
        }

        let incoming = try #require(controller.settingsMenuContext?.panel)
        #expect(incoming !== outgoing)
        #expect(incoming.sourceButton === rail.audioButton)
        try await waitForPlayerCondition { (focus.focusedItem as? UIView)?.isDescendant(of: incoming) == true }
    }

    enum LiveMenuLoad: CaseIterable {
        case completes, backClosesCard, backClosesSubmenu, entersSubmenu, focusesStepper
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: LiveMenuLoad.allCases)
    func liveTrackMenuRespectsNavigationWhileLoading(_ outcome: LiveMenuLoad) async throws {
        let channel = UnifiedChannel(id: "menu-test", sourceType: .genericM3U, sourceId: "fixture", name: "Test")
        let player = AetherPlayer()
        let session = LiveTVSessionHandoff(channel: channel, player: player,
                                           keepalive: PlexLiveTimelineKeepalive(), isNativeHLSRoute: false)
        let controller = LiveTVAetherPlayerViewController(channel: channel, adopting: session, beginWatching: { _ in nil })
        controller.modalPresentationStyle = .fullScreen
        let root = UIViewController()
        let window = try TestKeyWindow(rootViewController: root)
        window.makeKeyAndVisible()
        defer {
            root.dismiss(animated: false)
            window.restorePreviousWindow()
        }
        try await waitForPlayerCondition { root.viewIfLoaded?.window != nil }
        root.present(controller, animated: false)
        try await waitForPlayerCondition { controller.viewIfLoaded?.window != nil }
        if outcome == .entersSubmenu {
            let bundle = Bundle(for: FixtureBundle.self)
            let clip = try #require(bundle.url(forResource: "hero-theme", withExtension: "mp4")
                ?? bundle.url(forResource: "hero-theme", withExtension: "mp4", subdirectory: "Fixtures"))
            try await player.load(url: clip, headers: nil, startTime: nil)
            try await waitForPlayerCondition { !player.audioTracks.isEmpty }
        }
        controller.showControlsTemporarily()
        let rail = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailView }.first)
        rail.semanticContentAttribute = .forceLeftToRight
        let focus = try #require(UIFocusSystem.focusSystem(for: controller.view))
        let startsInAudio = outcome == .completes
        let source = startsInAudio ? rail.audioButton : rail.subtitlesButton
        let target = startsInAudio ? rail.subtitlesButton : rail.audioButton
        if outcome == .completes {
            try await checkAutoHideDuringInitialLoad(in: controller, from: source)
        }
        let tracks = [MediaTrack(id: 1, name: "English", codec: "srt")]
        await controller.loadTrackMenu(from: source, load: { tracks }) { tracks in
            if startsInAudio {
                return CardTrackListView.audioMenu(tracks: tracks, selectedTrackId: 1) { _ in }
            }
            if outcome == .focusesStepper {
                let delay = CardStepperConfig(title: "Delay", value: { "0 ms" }, onStep: { _ in })
                return CardTrackListView(header: "Subtitles", rows: [], steppers: [delay]) { _ in }
            }
            return CardTrackListView.subtitleMenu(tracks: tracks, selectedTrackId: 1, onTrackId: 1) { _ in }
        }.value
        let outgoing = try #require(controller.settingsMenuContext?.panel)
        try await waitForPlayerCondition {
            guard let focused = focus.focusedItem as? UIView else { return false }
            if outcome == .focusesStepper { return focused is CardStepperRowView && focused.isDescendant(of: outgoing) }
            return outgoing.settingsMenuSource(for: focused) === source
        }

        if outcome == .backClosesSubmenu {
            try openLanguage(in: outgoing)
        }

        var finishLoad: CheckedContinuation<String?, Never>?
        let pending = controller.loadTrackMenu(from: target, slide: (outgoing, startsInAudio ? 100 : -100), load: {
            await withCheckedContinuation { finishLoad = $0 }
        }, makeMenu: trackMenu)
        defer {
            pending.cancel()
            finishLoad?.resume(returning: nil)
        }
        try await waitForPlayerCondition { finishLoad != nil }
        #expect(controller.settingsMenuContext?.panel === outgoing)
        switch outcome {
        case .entersSubmenu:
            try openLanguage(in: outgoing)
        case .backClosesCard, .backClosesSubmenu:
            outgoing.pressesBegan([TestPress(.menu)], with: nil)
        case .completes, .focusesStepper:
            break
        }
        try #require(finishLoad).resume(returning: "Next menu")
        finishLoad = nil
        await pending.value

        switch outcome {
        case .backClosesCard:
            #expect(pending.isCancelled)
            #expect(controller.settingsMenuContext == nil)
        case .backClosesSubmenu:
            #expect(pending.isCancelled)
            #expect(controller.settingsMenuContext?.panel === outgoing)
        case .focusesStepper:
            #expect(controller.settingsMenuContext?.panel === outgoing)
            #expect(focus.focusedItem is CardStepperRowView)
        case .completes, .entersSubmenu:
            if outcome == .entersSubmenu {
                #expect(pending.isCancelled)
                try #require(controller.settingsMenuContext?.panel === outgoing)
                try await waitForPlayerCondition { (focus.focusedItem as? CardTrackRowButton)?.row.trackId == 1 }
                controller.pressesBegan([TestPress(.rightArrow)], with: nil)
            }
            try await waitForPlayerCondition { controller.settingsMenuContext?.panel.sourceButton === target }
            let incoming = try #require(controller.settingsMenuContext?.panel)
            try await waitForPlayerCondition { (focus.focusedItem as? UIView)?.isDescendant(of: incoming) == true }
        }
    }

    private func checkAutoHideDuringInitialLoad(in controller: LiveTVAetherPlayerViewController,
                                                from button: TransportControlButton) async throws {
        try #require(controller.debugIsAutoHideScheduled)
        var finishLoad: CheckedContinuation<String?, Never>?
        let pending = controller.loadTrackMenu(from: button, load: {
            await withCheckedContinuation { finishLoad = $0 }
        }, makeMenu: trackMenu)
        defer {
            pending.cancel()
            finishLoad?.resume(returning: nil)
        }
        try await waitForPlayerCondition { finishLoad != nil }
        #expect(controller.controlsVisible)
        #expect(!controller.debugIsAutoHideScheduled)

        try #require(finishLoad).resume(returning: nil)
        finishLoad = nil
        await pending.value
        #expect(controller.settingsMenuContext == nil)
        #expect(controller.debugIsAutoHideScheduled)
    }

    private func openLanguage(in panel: PlayerRailPanelView) throws {
        let menu = try #require(panel.subviews.compactMap { $0 as? CardTrackListView }.first)
        let scroll = try #require(menu.subviews.last?.subviews.compactMap { $0 as? UIScrollView }.first)
        let rows = try #require(scroll.subviews.compactMap { $0 as? UIStackView }.first)
        let language = try #require(rows.arrangedSubviews.compactMap { $0 as? CardTrackRowButton }.first { $0.showsChevron })
        let open = try #require(language.onTap)
        open()
    }

    private func trackMenu(_ title: String) -> CardTrackListView {
        CardTrackListView(header: title, rows: [.init(title: "Track", subtitle: nil, trackId: 1, isSelected: true)]) { _ in }
    }

    private final class TestPress: UIPress {
        private let pressType: UIPress.PressType
        override var type: UIPress.PressType { pressType }

        init(_ type: UIPress.PressType) {
            pressType = type
            super.init()
        }
    }

    @Test
    func returningToThePillsUsesTheRememberedTabWhileItIsAvailable() {
        let rail = PlayerRailView()
        rail.setChaptersAvailable(true)
        rail.rememberPaneEntry(rail.chaptersButton)
        rail.resetFocusMemory()
        #expect(rail.paneEntryPill === rail.chaptersButton)

        rail.setChaptersAvailable(false)
        #expect(rail.paneEntryPill === rail.infoButton)

        rail.setChaptersAvailable(true)
        rail.rememberPaneEntry(nil)
        #expect(rail.paneEntryPill === rail.infoButton)
    }

    @Test
    func openingControlsAfterPaneAutoHideRestoresToolbar() throws {
        let rail = PlayerRailView()
        let toolbar = try #require(rail.audioButton.superview)
        let paneMotion = UIViewPropertyAnimator(duration: 0.25, curve: .easeInOut)
        rail.setPaneLift(100, motion: paneMotion)
        paneMotion.startAnimation()
        paneMotion.stopAnimation(false)
        paneMotion.finishAnimation(at: .end)
        #expect(toolbar.alpha == 0)

        rail.restoreAfterPaneAutoHide()
        #expect(toolbar.alpha == 1)
        #expect(rail.transform.isIdentity)
    }

    @Test
    func paneTimeoutWaitsForPlaybackAndKeepsDetailsOpen() {
        let vm = UniversalPlayerViewModel(metadata: PlexMetadata(type: "movie"),
                                          serverURL: "http://plex.local", authToken: "t")
        defer { vm.updatePlaybackState(.idle) }
        for state in [UniversalPlaybackState.idle, .loading, .ready, .buffering] {
            vm.updatePlaybackState(state)
            #expect(vm.paneIdleAction(isDetails: false) == .postpone)
        }

        vm.updatePlaybackState(.playing)
        #expect(vm.paneIdleAction(isDetails: false) == .hideControls)
        #expect(vm.paneIdleAction(isDetails: true) == .keepOpen)

        for state in [UniversalPlaybackState.paused, .ended] {
            vm.updatePlaybackState(state)
            #expect(vm.paneIdleAction(isDetails: false) == .closePane)
            #expect(vm.paneIdleAction(isDetails: true) == .keepOpen)
        }
    }

    @Test
    func autoHideBackGraceIsSingleUseAndClearsOnRevealOrPause() {
        let vm = UniversalPlayerViewModel(metadata: PlexMetadata(type: "movie"),
                                          serverURL: "http://plex.local", authToken: "t")
        defer { vm.updatePlaybackState(.idle) }
        vm.updatePlaybackState(.playing)
        vm.showControls = false
        #expect(!vm.consumeAutoHideBackGrace(now: 10))

        vm.showControls = true
        vm.isRailPanelOpen = true
        vm.autoHideControls(now: 10)
        #expect(!vm.showControls)
        #expect(vm.consumeAutoHideBackGrace(now: 10.4))
        #expect(!vm.consumeAutoHideBackGrace(now: 10.45))
        vm.isRailPanelOpen = false

        vm.showControls = true
        vm.autoHideControls(now: 20)
        #expect(!vm.consumeAutoHideBackGrace(now: 20.5))

        vm.showControls = true
        vm.autoHideControls(now: 30)
        vm.showControls = true
        vm.showControls = false
        #expect(!vm.consumeAutoHideBackGrace(now: 30.2))

        vm.showControls = true
        vm.autoHideControls(now: 40)
        vm.updatePlaybackState(.paused)
        #expect(!vm.consumeAutoHideBackGrace(now: 40.2))
    }

    @Test
    func systemDismissConsumesBackGraceAfterAutoHide() {
        let vm = UniversalPlayerViewModel(metadata: PlexMetadata(type: "movie"),
                                          serverURL: "http://plex.local", authToken: "t")
        let controller = PlayerContainerViewController(rootView: Color.black, viewModel: vm,
                                                       inputCoordinator: PlaybackInputCoordinator())
        defer { vm.updatePlaybackState(.idle) }
        vm.updatePlaybackState(.playing)
        let now = CACurrentMediaTime()
        vm.autoHideControls(now: now)

        controller.dismiss(animated: false)

        #expect(!vm.consumeAutoHideBackGrace(now: now))
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: [false, true])
    func downOpensTheRememberedPaneFromContentOrHiddenScrubber(_ useHiddenScrubber: Bool) async throws {
        var metadata = PlexMetadata(type: "movie")
        metadata.Chapter = [
            PlexChapter(id: nil, tag: "Opening", index: nil, startTimeOffset: 0, endTimeOffset: nil, thumb: nil),
        ]
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: "http://plex.local", authToken: "t")
        vm.showControls = false
        vm.updatePlaybackState(.playing)
        let controller = PlayerContainerViewController(rootView: Color.black, viewModel: vm,
                                                       inputCoordinator: PlaybackInputCoordinator())
        let window = try TestKeyWindow(rootViewController: controller)
        window.makeKeyAndVisible()
        defer {
            window.restorePreviousWindow()
            vm.updatePlaybackState(.idle)
        }
        controller.view.layoutIfNeeded()
        let proxy = try #require(controller.view.subviews.compactMap { $0 as? ScrubberFocusProxyView }.first)
        let rail = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailView }.first)
        let focus = try #require(UIFocusSystem.focusSystem(for: controller.view))
        let content = try #require(controller.preferredFocusEnvironments.first as? UIView)
        try await waitForPlayerCondition { focus.focusedItem === content }
        rail.setChaptersAvailable(true)
        rail.rememberPaneEntry(rail.chaptersButton)
        vm.showControlsTemporarily()
        try await waitForPlayerCondition { proxy.canBecomeFocused && rail.alpha == 1 }
        let swipe = try #require(controller.view.gestureRecognizers?.compactMap { $0 as? UISwipeGestureRecognizer }
            .first { $0.direction == .down && $0.delegate is DirectionalInputBinding })
        let binding = try #require(swipe.delegate as? DirectionalInputBinding)
        if useHiddenScrubber {
            rail.setFocusLanding(proxy)
            vm.enterControlsFocus()
            controller.setNeedsFocusUpdate()
            controller.updateFocusIfNeeded()
            try await waitForPlayerCondition { focus.focusedItem === proxy }
            #expect(binding.gestureRecognizerShouldBegin(swipe) == false)
            vm.showControls = false
            try #require(focus.focusedItem === proxy)
        } else {
            try #require(vm.showControls)
            try #require(focus.focusedItem === content)
        }
        try #require(binding.gestureRecognizerShouldBegin(swipe))
        binding.handleSwipe(swipe)

        let panel = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailPanelView }.first)
        defer { panel.dismissPanel() }
        #expect(panel.subviews.contains { $0 is PlayerCardRowView })
        #expect(vm.showControls)
        try await waitForPlayerCondition { focus.focusedItem === rail.chaptersButton }
    }

    enum DescriptionOrigin: CaseIterable {
        case info, insights, pauseInsights, infoFailure, pauseInsightsFailure
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: DescriptionOrigin.allCases)
    func fullDescriptionYieldsToBackUpNextOrPlaybackError(_ origin: DescriptionOrigin) async throws {
        var metadata = PlexMetadata(type: "movie")
        metadata.summary = String(repeating: "A long description for the Info pane. ", count: 20)
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: "http://plex.local", authToken: "t")
        vm.showControls = false
        let paused = origin == .pauseInsights || origin == .pauseInsightsFailure
        vm.updatePlaybackState(paused ? .paused : .playing)
        let controller = FocusTestPlayer(rootView: ErrorFocusFixture(vm: vm), viewModel: vm,
                                         inputCoordinator: PlaybackInputCoordinator())
        let window = try TestKeyWindow(rootViewController: controller)
        window.makeKeyAndVisible()
        defer {
            window.restorePreviousWindow()
            vm.updatePlaybackState(.idle)
        }

        let focus = try #require(UIFocusSystem.focusSystem(for: controller.view))
        let rail = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailView }.first)
        let content = try #require(controller.preferredFocusEnvironments.first as? UIView)
        try await waitForPlayerCondition { focus.focusedItem === content }
        let pane: UIView
        if paused {
            let pauseScreen = try #require(controller.view.subviews.compactMap { $0 as? PauseScreenView }.first)
            try await waitForPlayerCondition(timeout: .seconds(12)) { pauseScreen.isShowing }
            vm.debugSetInsightsTrivia(try #require(ScrubStatesProbe.fixtureTrivia))
            try await waitForPlayerCondition { pauseScreen.showsInsightsHint }
            controller.debugContentVertical(up: false)
            pane = try #require(controller.view.subviews.compactMap { $0 as? PauseInsightsView }.first)
        } else {
            vm.showControlsTemporarily()
            try await waitForPlayerCondition { rail.alpha == 1 }
            if origin == .insights {
                vm.debugSetInsightsTrivia(try #require(ScrubStatesProbe.fixtureTrivia))
                try await waitForPlayerCondition { !rail.insightsButton.isHidden }
                rail.rememberPaneEntry(rail.insightsButton)
            }
            let swipe = try #require(controller.view.gestureRecognizers?.compactMap { $0 as? UISwipeGestureRecognizer }
                .first { $0.direction == .down && $0.delegate is DirectionalInputBinding })
            let binding = try #require(swipe.delegate as? DirectionalInputBinding)
            try #require(binding.gestureRecognizerShouldBegin(swipe))
            binding.handleSwipe(swipe)
            pane = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailPanelView }.first)
        }

        defer { (pane as? PlayerRailPanelView)?.dismissPanel() }
        let summary: PlayerSummaryButton
        if paused || origin == .insights {
            let insights = try #require((pane as? PauseInsightsView)?.insights
                                        ?? pane.subviews.compactMap { $0 as? InsightsPanelContainerView }.first)
            let person = MediaPerson(id: "fixture", name: "Actor", role: nil, imageURL: nil,
                                     providerID: "focus-test-fixture")
            insights.crossfadeToActor(person)
            let actor = try #require(insights.actorView)
            try await waitForPlayerCondition { actor.detail != nil }
            actor.populate(PersonDetail(id: person.id, name: person.name, biography: metadata.summary,
                                        portraitURL: nil, movies: [], shows: []))
            summary = try #require(actor.preferredFocusEnvironments.first as? PlayerSummaryButton)
        } else {
            let card = try #require(pane.subviews.compactMap { $0 as? PlayerInfoCardView }.first)
            summary = try #require(card.subviews.compactMap { $0 as? PlayerSummaryButton }.first)
        }
        try await waitForPlayerCondition {
            summary.canBecomeFocused && (pane.layer.presentation()?.affineTransform().ty ?? 0) < 1
        }
        controller.focusTarget = summary
        controller.setNeedsFocusUpdate()
        controller.updateFocusIfNeeded()
        try await waitForPlayerCondition { focus.focusedItem === summary }
        controller.focusTarget = nil
        let expand = try #require(summary.onPress)
        expand()

        let overlay = try #require(controller.view.subviews.compactMap { $0 as? PlayerDescriptionOverlayView }.first)
        try await waitForPlayerCondition { (focus.focusedItem as? UIView)?.isDescendant(of: overlay) == true }
        #expect(vm.showControls == !paused)
        #expect(vm.isRailPanelOpen == !paused)
        #expect(controller.controlsOwnFocus)
        #expect(pane.alpha == 1)

        if origin == .infoFailure || origin == .pauseInsightsFailure {
            let hostedView = try #require(controller.children.first?.view)
            vm.updatePlaybackState(.failed(.loadFailed("Test failure")))
            try await waitForPlayerCondition { overlay.superview == nil && pane.superview == nil }
            try await waitForPlayerCondition {
                guard let focused = focus.focusedItem else { return false }
                return sequence(first: focused as UIFocusEnvironment) { $0.parentFocusEnvironment }
                    .contains { $0 === hostedView }
            }
            #expect(!vm.isRailPanelOpen)
        } else if origin == .insights {
            vm.postVideoState = .showingEpisodeSummary
            try await waitForPlayerCondition {
                guard let upNext = controller.view.subviews.compactMap({ $0 as? PostVideoOverlayView }).first,
                      let focused = focus.focusedItem as? UIView else { return false }
                return overlay.superview == nil && pane.superview == nil && focused.isDescendant(of: upNext)
            }
            #expect(vm.isRailPanelOpen == false)
        } else {
            controller.dismiss(animated: false)
            try await waitForPlayerCondition { focus.focusedItem === summary }
            try #require(overlay.superview === controller.view)
            if origin == .info {
                controller.focusTarget = rail.infoButton
                controller.setNeedsFocusUpdate()
                controller.updateFocusIfNeeded()
                try #require(focus.focusedItem === rail.infoButton)
                controller.focusTarget = nil
            }
            try await waitForPlayerCondition { overlay.superview == nil }
            let expectedFocus: UIView = origin == .info ? rail.infoButton : summary
            #expect(focus.focusedItem === expectedFocus)
            #expect(vm.showControls == !paused)
            #expect(vm.isRailPanelOpen == !paused)
            #expect(pane.superview === controller.view)
            if paused {
                #expect(vm.pausePresentation == .info)
                #expect(controller.controlsOwnFocus == false)
            }
        }
    }

    @Test(arguments: [(9.9, 9.9, false), (10.1, 9.9, true), (9.9, 10.1, true), (9.9, 10.3, false)])
    func touchTapOnlyCountsClicksDuringItsContact(_ input: (TimeInterval, TimeInterval, Bool)) {
        let (clickpadDownAt, selectBeganAt, isClick) = input
        #expect(PlayerTouchTapGestureRecognizer.hasClick(during: 10...10.2, clickpadDownAt: clickpadDownAt,
                                                          selectBeganAt: selectBeganAt) == isClick)
    }

    enum ResumeInput: CaseIterable {
        case play, playPause, centerClick
    }

    private final class FixtureBundle: NSObject {}

    @Test(arguments: ResumeInput.allCases, [false, true])
    func resumingRequestsPlaybackAndKeepsControlsVisibility(_ input: ResumeInput, controlsVisible: Bool) throws {
        let bundle = Bundle(for: FixtureBundle.self)
        let clip = try #require(bundle.url(forResource: "hero-theme", withExtension: "mp4")
            ?? bundle.url(forResource: "hero-theme", withExtension: "mp4", subdirectory: "Fixtures"))
        let vm = UniversalPlayerViewModel(metadata: PlexMetadata(type: "movie"),
                                          serverURL: "http://plex.local", authToken: "t")
        defer { vm.stopPlayback() }
        try vm.loadAVPlayer(url: clip, headers: nil)
        let player = try #require(vm.player)
        try #require(player.rate == 0)
        let coordinator = PlaybackInputCoordinator()
        let target = UniversalPlaybackInputTarget(viewModel: vm)
        coordinator.target = target
        vm.updatePlaybackState(.paused)
        vm.showControls = controlsVisible

        switch input {
        case .play:
            coordinator.handle(action: .play, source: .mpRemoteCommand)
        case .playPause:
            coordinator.handle(action: .playPause, source: .irPress)
        case .centerClick:
            let controller = PlayerContainerViewController(rootView: Color.black, viewModel: vm,
                                                           inputCoordinator: coordinator)
            let remote = PlayerRemoteInput(coordinator: coordinator)
            remote.host = controller
            let proxy = ScrubberFocusProxyView()
            remote.wire(scrubberProxy: proxy)
            proxy.onSelect?()
        }

        #expect(player.rate > 0)
        #expect(vm.showControls == controlsVisible)
    }

    @Test
    func closingUpNextRearmsControlsAutoHide() async throws {
        let vm = UniversalPlayerViewModel(metadata: PlexMetadata(type: "episode"),
                                          serverURL: "http://plex.local", authToken: "t")
        vm.updatePlaybackState(.playing)
        defer { vm.updatePlaybackState(.idle) }
        vm.autoHideControls()
        vm.postVideoState = .loading
        vm.showControls = true
        vm.closePostVideo()

        #expect(vm.postVideoState == .hidden)
        #expect(vm.showControls)
        try await waitForPlayerCondition(timeout: .seconds(UniversalPlayerViewModel.controlsHideDelay + 2)) {
            !vm.showControls
        }
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: [false, true])
    func clockLabelsHoldThroughTheTimelineFade(_ opensPane: Bool) async throws {
        let vm = UniversalPlayerViewModel(metadata: PlexMetadata(type: "movie"),
                                          serverURL: "http://plex.local", authToken: "t")
        vm.updatePlaybackState(.playing)
        let controller = PlayerContainerViewController(rootView: Color.black, viewModel: vm,
                                                       inputCoordinator: PlaybackInputCoordinator())
        let window = try TestKeyWindow(rootViewController: controller)
        window.makeKeyAndVisible()
        defer {
            window.restorePreviousWindow()
            vm.updatePlaybackState(.idle)
        }

        let bar = try #require(controller.view.subviews.compactMap { $0 as? PlayerProgressBarView }.first)
        try await waitForPlayerCondition { bar.alpha == 1 && (bar.layer.presentation()?.opacity ?? 1) >= 0.99 }
        bar.setShowsClockTimes(true)

        if opensPane {
            controller.debugPresentPane("info")
        } else {
            vm.showControls = false
        }
        try await waitForPlayerCondition { bar.alpha == 0 }
        #expect(bar.showsClockTimes)
        try await waitForPlayerCondition { bar.showsClockTimes == false }

        if opensPane {
            let panel = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailPanelView }.first)
            panel.dismissPanel()
        } else {
            vm.showControlsTemporarily()
        }
        try await waitForPlayerCondition { bar.alpha == 1 }
        #expect(bar.showsClockTimes == false)
    }

    private struct ErrorFocusFixture: View {
        @ObservedObject var vm: UniversalPlayerViewModel

        var body: some View {
            Color.black.overlay {
                if case .failed(let error) = vm.playbackState {
                    PlayerErrorOverlay(error: error, iconSystemName: "wifi.exclamationmark",
                                       iconColor: .white, title: "Playback failed", onRetry: {}, onDismiss: {})
                }
            }
        }
    }

    private final class FocusTestPlayer: PlayerContainerViewController {
        weak var focusTarget: UIView?

        override var preferredFocusEnvironments: [UIFocusEnvironment] {
            if let focusTarget { return [focusTarget] }
            return super.preferredFocusEnvironments
        }
    }
}
