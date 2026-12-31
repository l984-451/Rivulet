// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import AVFoundation
import Combine
import XCTest
@testable import Rivulet

@MainActor
final class PlexPlaybackLifecycleTests: XCTestCase {
    @MainActor
    private final class Requests {
        var events: [String] = []
        var urls: [URL] = []
        var stopFailures = 0
        var stopError: Error = URLError(.timedOut)
        var holdState: String?
        var timelineResponse = Data()
        var holdStop = false
        var holdFirst = false
        var holdScrobble = false
        var firstArrived: XCTestExpectation?
        var releaseFirst: CheckedContinuation<Void, Never>?
        var failScrobble = false
        var onEvent: ((String) -> Void)?
        var watchedKeys: Set<String> = []
        var openedSessions: [String: String] = [:]

        func openSession(_ server: PlexServerAddress, key: String, index: Int, session: String) -> Bool {
            XCTAssertEqual(server.address, "https://plex.invalid")
            XCTAssertEqual(index, 0)
            openedSessions[key] = session
            return false
        }

        func releaseHeldRequest() {
            holdFirst = false
            holdState = nil
            holdScrobble = false
            holdStop = false
            releaseFirst?.resume()
            releaseFirst = nil
        }

        func respond(_ url: URL) async throws -> Data {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String { query.first { $0.name == name }?.value ?? "" }
            events.append(url.path == "/:/scrobble" ? "watched:\(value("key"))" : "\(value("state")):\(value("ratingKey"))")
            urls.append(url)
            let response = url.path == "/:/timeline" ? timelineResponse : Data()
            onEvent?(events.last!)
            if holdState == value("state") || (holdFirst && events.count == 1) || (holdStop && value("state") == "stopped") || (holdScrobble && url.path == "/:/scrobble") {
                holdStop = false
                holdState = nil
                await withCheckedContinuation { continuation in
                    releaseFirst = continuation
                    firstArrived?.fulfill()
                }
            }
            if value("state") == "stopped", stopFailures > 0 {
                stopFailures -= 1
                throw stopError
            }
            if failScrobble, url.path == "/:/scrobble" { throw URLError(.timedOut) }
            if url.path == "/:/scrobble" { watchedKeys.insert(value("key")) }
            if value("state") == "stopped", let time = Double(value("time")),
               let duration = Double(value("duration")), time < duration * 0.9 {
                watchedKeys.remove(value("ratingKey"))
            }
            return response
        }
    }

    private func makeReporter(_ requests: Requests) -> PlexProgressReporter {
        PlexProgressReporter(countedPlay: { _, _, _ in false },
            stopRetryDelay: .milliseconds(100),
            openSession: { await requests.openSession($0, key: $1, index: $2, session: $3) },
            request: { url, _ in try await requests.respond(url) })
    }

    private func stubPlaybackDependencies(_ vm: UniversalPlayerViewModel) {
        for key in [StreamingQuality.homeKey, StreamingQuality.awayKey] {
            let previous = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.set(StreamingQuality.original.rawValue, forKey: key)
            addTeardownBlock { UserDefaults.standard.set(previous, forKey: key) }
        }
        vm.plexPlaybackRefresh = {}
        vm.plexMetadataFetch = { _, _, _ in throw URLError(.resourceUnavailable) }
        vm.plexMetadataLookup = { _, _, _ in throw URLError(.resourceUnavailable) }
        vm.plexCinemaExtras = { _, _, _, _, _ in [] }
        vm.plexTranscodeStop = { _, _, _ in }
        vm.playbackRouteStart = { _, _, _ in throw URLError(.resourceUnavailable) }
    }

    private func player(_ requests: Requests, key: String = "100", markers: [PlexMarker] = [], type: String = "movie", queue: PlayQueue<PlaylistEntry>? = nil, using sharedReporter: PlexProgressReporter? = nil) async throws -> UniversalPlayerViewModel {
        var metadata = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            "{\"ratingKey\":\"\(key)\",\"type\":\"movie\",\"title\":\"Test\",\"duration\":100000}".utf8))
        metadata.Marker = markers
        metadata.type = type
        let reporter = sharedReporter ?? makeReporter(requests)
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: "https://plex.invalid", authToken: "test", playQueue: queue,
                                          plexProgressReporter: reporter)
        stubPlaybackDependencies(vm)
        let session = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0)?.headers["X-Plex-Session-Identifier"])
        await reporter.beginPlaybackSession(ratingKey: key, sessionIdentifier: session,
                                             server: PlexServerAddress(address: "https://plex.invalid", token: "test"))
        return vm
    }

    func testExitRetriesFailedStopAfterPlayerIsReleased() async throws {
        let requests = Requests()
        var vm: UniversalPlayerViewModel? = try await player(requests)
        vm?.reportPlaybackState(.playing)
        await vm?.markCurrentAsWatched()
        requests.stopFailures = 2
        let recovered = expectation(description: "exit retry restores completion")
        requests.onEvent = { if $0 == "watched:100" { recovered.fulfill() } }
        await vm?.reportFinalProgress(time: 85, duration: 100)
        vm = nil
        await fulfillment(of: [recovered], timeout: 2)
        requests.onEvent = nil
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "stopped:100", "stopped:100", "watched:100"])
        let stops = requests.urls.filter { $0.query?.contains("state=stopped") == true }
        XCTAssertEqual(stops.count, 3)
        XCTAssertEqual(stops.first, stops.last)
        XCTAssertTrue(requests.watchedKeys.contains("100"))
    }

    func testLateExitRetryCannotOverwriteNewPlayerResume() async throws {
        let requests = Requests()
        let reporter = makeReporter(requests)
        let outgoing = try await player(requests, using: reporter)
        outgoing.reportPlaybackState(.playing)
        requests.stopFailures = 4
        requests.holdScrobble = true
        let scrobble = expectation(description: "outgoing completion in flight")
        requests.firstArrived = scrobble
        outgoing.stopPlayback()
        let finishing = Task { await outgoing.reportFinalProgress(time: 95, duration: 100) }
        await fulfillment(of: [scrobble], timeout: 1)
        let oldStop = try XCTUnwrap(requests.urls.first { $0.query?.contains("state=stopped") == true })
        let incoming = try await player(requests, using: reporter)
        defer { incoming.stopPlayback() }
        incoming.reportPlaybackState(.playing)
        requests.releaseHeldRequest()
        await finishing.value
        let staleStop = expectation(description: "old stop must not follow the new resume point")
        staleStop.isInverted = true
        requests.onEvent = { _ in if requests.urls.last == oldStop { staleStop.fulfill() } }
        await incoming.reportFinalProgress(time: 20, duration: 100)
        await fulfillment(of: [staleStop], timeout: 0.5)
        requests.onEvent = nil
        XCTAssertFalse(requests.watchedKeys.contains("100"))
        XCTAssertEqual(requests.events.last, "stopped:100")
    }

    func testServerTerminationSurvivesRewindBeforeCredits() async throws {
        let credits = PlexMarker(id: 1, type: "credits", startTimeOffset: 80000, endTimeOffset: 100000)
        let requests = Requests()
        let vm = try await player(requests, markers: [credits])
        defer { requests.releaseHeldRequest(); vm.stopPlayback() }
        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        let arrived = expectation(description: "paused report in flight")
        requests.firstArrived = arrived
        requests.holdState = "paused"
        requests.timelineResponse = Data(#"{"MediaContainer":{"terminationCode":2006,"terminationText":"Stopped by server"}}"#.utf8)
        vm.reportPlaybackState(.paused)
        await fulfillment(of: [arrived], timeout: 1)
        await vm.seek(to: 20, revealsControls: false)
        let terminated = expectation(description: "server termination remains authoritative after rewind")
        let observation = vm.$errorMessage.sink { if $0 == "Stopped by server" { terminated.fulfill() } }
        requests.timelineResponse = Data()
        requests.releaseHeldRequest()
        await fulfillment(of: [terminated], timeout: 1)
        withExtendedLifetime(observation) {}
    }

    func testTerminationFromEndedSessionDoesNotStopSameItemReplay() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { requests.releaseHeldRequest(); vm.stopPlayback() }
        vm.beginHLSSwitch(to: try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0)))
        try vm.loadAVPlayer(url: URL(fileURLWithPath: "/nonexistent/termination-replay.mp4"),
                            headers: nil, allowEnrichment: false)
        vm.postVideoState = .showingEpisodeSummary
        vm.updatePlaybackState(.playing)
        await vm.markCurrentAsWatched()
        let arrived = expectation(description: "old paused report in flight")
        requests.firstArrived = arrived
        requests.holdState = "paused"
        requests.timelineResponse = Data(#"{"MediaContainer":{"terminationCode":2006,"terminationText":"Old session ended"}}"#.utf8)
        vm.reportPlaybackState(.paused)
        await fulfillment(of: [arrived], timeout: 1)
        vm.updatePlaybackState(.ended)
        vm.reopenPlexTimeline(at: 20)
        vm.reportPlaybackState(.playing)
        requests.timelineResponse = Data()
        requests.releaseHeldRequest()
        await vm.markCurrentAsWatched()
        XCTAssertNotEqual(vm.errorMessage, "Old session ended")
        XCTAssertFalse(vm.shouldDismiss)
        XCTAssertEqual(requests.events.filter { $0 == "playing:100" }.count, 2)
    }

    func testEpisodeLoadsWhileOutgoingReportsArePending() async throws {
        for heldState in ["stopped", "watched"] {
            let requests = Requests()
            let vm = try await player(requests)
            defer { requests.releaseHeldRequest(); vm.stopPlayback() }
            vm.reportPlaybackState(.playing)
            await vm.markCurrentAsWatched()
            let arrived = expectation(description: "outgoing report held")
            requests.firstArrived = arrived
            requests.holdState = heldState == "stopped" ? "stopped" : nil
            requests.holdScrobble = heldState == "watched"
            let loaded = expectation(description: "incoming video loads before outgoing acknowledgement")
            vm.playbackRouteStart = { _, _, _ in
                loaded.fulfill()
                throw URLError(.resourceUnavailable)
            }
            let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
                #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
            let transition = Task { await vm.playEpisode(next) }
            await fulfillment(of: [arrived, loaded], timeout: 1)
            XCTAssertFalse(requests.events.contains("playing:200"))
            requests.releaseHeldRequest()
            await transition.value
            vm.reportPlaybackState(.playing)
            await vm.reportFinalProgress(time: 20, duration: 100)
            XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "watched:100", "playing:200", "stopped:200"])
        }
    }

    func testTranscodeSwitchKeepsPlaybackIdentityUntilFinalStop() async throws {
        let requests = Requests()
        let reporter = makeReporter(requests)
        let server = PlexServerAddress(address: "https://plex.invalid", token: "test")
        let metadata = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"100","type":"movie","title":"Test","duration":100000}"#.utf8))
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: server.address, authToken: server.token,
                                          plexProgressReporter: reporter)
        stubPlaybackDependencies(vm)
        let hls = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 30))
        let session = try XCTUnwrap(hls.headers["X-Plex-Session-Identifier"])
        await reporter.beginPlaybackSession(ratingKey: "100",
                                             sessionIdentifier: session, server: server)
        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        vm.beginHLSSwitch(to: hls)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 40, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "watched:100"])
        for url in requests.urls where url.path == "/:/timeline" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "X-Plex-Session-Identifier" }?.value, session)
        }
        let secondHLS = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 40))
        XCTAssertNotEqual(hls.sessionId, secondHLS.sessionId)
        for stream in [hls, secondHLS] {
            let query = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "X-Plex-Session-Identifier" }?.value, session)
            XCTAssertEqual(stream.headers["X-Plex-Session-Identifier"], session)
            XCTAssertNotEqual(stream.sessionId, session)
        }
        vm.stopPlayback()
    }

    func testReplacingAVPlayerItemResetsPositionAndRejectsOutgoingTicks() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        let url = URL(fileURLWithPath: "/nonexistent/playback-test.mp4")
        try vm.loadAVPlayer(url: url, headers: nil, allowEnrichment: false, initialTime: 0)
        let outgoing = try XCTUnwrap(vm.player?.currentItem)
        vm.updateAVPlayerTime(95, for: outgoing)
        XCTAssertEqual(vm.currentTime, 95)
        try vm.loadAVPlayer(url: url, headers: nil, allowEnrichment: false, initialTime: 0)
        let incoming = try XCTUnwrap(vm.player?.currentItem)
        XCTAssertFalse(outgoing === incoming)
        XCTAssertEqual(vm.currentTime, 0)
        vm.updateAVPlayerTime(96, for: outgoing)
        XCTAssertEqual(vm.currentTime, 0)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 0, duration: 100)
        let query = URLComponents(url: try XCTUnwrap(requests.urls.first), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "time" }?.value, "0")
        vm.updateAVPlayerTime(2, for: incoming)
        XCTAssertEqual(vm.currentTime, 2)
        vm.stopPlayback()
    }

    func testRetryWithoutEnrichmentKeepsThePlayhead() async throws {
        let vm = try await player(Requests())
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:1/start.m3u8"))
        vm.beginHLSSwitch(to: (url, ["X-Test": "1"], nil))
        try vm.loadAVPlayer(url: url, headers: ["X-Test": "1"], initialTime: 42)
        let enriched = try XCTUnwrap(vm.player?.currentItem)
        XCTAssertTrue(vm.retryWithoutEnrichment())
        let plain = try XCTUnwrap(vm.player?.currentItem)
        XCTAssertFalse(enriched === plain)
        XCTAssertEqual(vm.currentTime, 42)
        XCTAssertEqual(plain.currentTime().seconds, 42, accuracy: 0.5)
        vm.stopPlayback()
    }

    func testReloadSuppressesTransientZeroReportsUntilPositionSettles() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        let url = URL(fileURLWithPath: "/nonexistent/reload-test.mp4")
        try vm.loadAVPlayer(url: url, headers: nil, allowEnrichment: false, initialTime: 42)
        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        await vm.enqueueStreamWork { vm in
            do {
                try vm.loadAVPlayer(url: url, headers: nil, allowEnrichment: false, initialTime: 42)
            } catch {
                XCTFail("Reload setup failed: \(error)")
                return
            }
            if let item = vm.player?.currentItem { vm.updateAVPlayerTime(0, for: item) }
            XCTAssertEqual(vm.currentTime, 42)
            vm.reportPlaybackState(.playing)
            vm.reportPlaybackState(.paused)
            vm.reportPlaybackProgress(time: 0, force: true)
            await vm.markCurrentAsWatched()
            XCTAssertEqual(requests.events, ["playing:100", "watched:100"])
        }.value
        let item = try XCTUnwrap(vm.player?.currentItem)
        vm.updateAVPlayerTime(48, for: item)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 48, duration: 100)
        let times = requests.urls.filter { $0.path == "/:/timeline" }.compactMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "time" }?.value
        }
        XCTAssertEqual(times, ["42000", "48000", "48000"])
        vm.stopPlayback()
    }

    func testExitDuringReloadStopsAtRetainedPositionWithoutLatePlay() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        let url = URL(fileURLWithPath: "/nonexistent/reload-test.mp4")
        try vm.loadAVPlayer(url: url, headers: nil, allowEnrichment: false, initialTime: 42)
        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        await vm.enqueueStreamWork { vm in
            do {
                try vm.loadAVPlayer(url: url, headers: nil, allowEnrichment: false, initialTime: 42)
            } catch {
                XCTFail("Reload setup failed: \(error)")
                return
            }
            if let item = vm.player?.currentItem { vm.updateAVPlayerTime(0, for: item) }
            vm.stopPlayback()
            vm.reportPlaybackState(.playing)
        }.value
        await vm.reportFinalProgress(time: 42, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "watched:100"])
        let query = URLComponents(url: try XCTUnwrap(requests.urls.last { $0.path == "/:/timeline" }), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "time" }?.value, "42000")
    }

    func testIncomingTimelineIgnoresReplayedDurationAndAcceptsFreshEngineDuration() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        let durations = CurrentValueSubject<TimeInterval, Never>(300)
        vm.bindAetherDuration(durations.eraseToAnyPublisher())
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        XCTAssertEqual(vm.duration, 100)
        let firstQuery = try XCTUnwrap(URLComponents(url: XCTUnwrap(requests.urls.first), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(firstQuery.first { $0.name == "duration" }?.value, "100000")

        let updated = expectation(description: "fresh engine duration applied")
        let observation = vm.$duration.filter { $0 == 123 }.sink { _ in updated.fulfill() }
        durations.send(0)
        durations.send(.infinity)
        durations.send(123)
        await fulfillment(of: [updated], timeout: 2)
        observation.cancel()
        await vm.reportFinalProgress(time: 20, duration: vm.duration)
        let finalQuery = try XCTUnwrap(URLComponents(url: XCTUnwrap(requests.urls.last { $0.path == "/:/timeline" }), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(finalQuery.first { $0.name == "duration" }?.value, "123000")
    }

    func testCreditsMarkWatchedWithoutStoppingAndPlaybackCanContinue() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        vm.reportPlaybackState(.playing)
        await vm.handlePlaybackEnded()
        XCTAssertEqual(requests.events, ["playing:100", "watched:100"])

        vm.reportPlaybackState(.paused)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 95, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "paused:100", "playing:100", "stopped:100", "watched:100"])
    }

    func testEpisodeCreditsChoicesPreserveReportingUntilPlaybackFinishes() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: CreditsBehavior.storageKey)
        let countdown = defaults.object(forKey: AutoplayCountdown.storageKey)
        defaults.set(5, forKey: AutoplayCountdown.storageKey)
        defer {
            defaults.set(previous, forKey: CreditsBehavior.storageKey)
            defaults.set(countdown, forKey: AutoplayCountdown.storageKey)
        }
        let credits = PlexMarker(id: 1, type: "credits", startTimeOffset: 90000, endTimeOffset: 100000)

        for choice in [CreditsBehavior.upNext, .skipButton, .nothing] {
            CreditsBehavior.set(choice)
            let requests = Requests()
            let vm = try await player(requests, markers: [credits], type: "episode")
            let transition = expectation(description: "Credits transition for \(choice)")
            transition.isInverted = choice != .upNext
            var loading = false
            let subscription = vm.$postVideoState.sink { state in
                if state == .loading { loading = true }
                if loading && state == .hidden { transition.fulfill() }
            }

            vm.reportPlaybackState(.playing)
            vm.checkMarkers(at: 90)
            await fulfillment(of: [transition], timeout: 1)
            subscription.cancel()
            XCTAssertEqual(loading, choice == .upNext)
            XCTAssertEqual(vm.activeMarker != nil, choice != .nothing)
            XCTAssertFalse(requests.events.contains("stopped:100"))

            await vm.finishPlayback()
            await vm.reportFinalProgress(time: 100, duration: 100)
            XCTAssertEqual(requests.events.filter { $0 == "stopped:100" }.count, 1)
            XCTAssertTrue(vm.shouldDismiss)
            vm.stopPlayback()
        }
    }

    func testIntroLeadInDuringRecapHandsPillToIntro() async throws {
        let defaults = UserDefaults.standard
        let keys = ["showSkipIntro", "autoSkipIntro", "showSkipRecap", "autoSkipRecap"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        MarkerSkipMode.set(.manual, for: "intro")
        MarkerSkipMode.set(.manual, for: "recap")
        // The intro's 5 s lead-in (58 s) starts before the recap ends (60 s).
        let recap = PlexMarker(id: 1, type: "recap", startTimeOffset: 0, endTimeOffset: 60000)
        let intro = PlexMarker(id: 2, type: "intro", startTimeOffset: 63000, endTimeOffset: 90000)
        let vm = try await player(Requests(), markers: [recap, intro], type: "episode")

        vm.checkMarkers(at: 10)
        XCTAssertEqual(vm.activeMarker?.id, recap.id)
        vm.checkMarkers(at: 59)
        XCTAssertEqual(vm.activeMarker?.id, recap.id)
        vm.checkMarkers(at: 60.5)
        XCTAssertEqual(vm.activeMarker?.id, intro.id)
        XCTAssertTrue(vm.showSkipButton)
        vm.checkMarkers(at: 70)
        XCTAssertEqual(vm.activeMarker?.id, intro.id)
        vm.stopPlayback()
    }

    /// #768: Skip leaves the picture by itself, stays in the controls, and the next marker's comes up again.
    func testFloatingSkipFadesAndStaysInTheControls() async throws {
        let defaults = UserDefaults.standard
        let keys = ["showSkipIntro", "autoSkipIntro", "showSkipRecap", "autoSkipRecap"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        MarkerSkipMode.set(.manual, for: "intro")
        MarkerSkipMode.set(.manual, for: "recap")
        let recap = PlexMarker(id: 1, type: "recap", startTimeOffset: 0, endTimeOffset: 20000)
        let intro = PlexMarker(id: 2, type: "intro", startTimeOffset: 60000, endTimeOffset: 90000)
        let vm = try await player(Requests(), markers: [recap, intro], type: "episode")
        defer { vm.stopPlayback() }
        XCTAssertEqual(vm.skipPillFadeDelay, .seconds(8))
        vm.skipPillFadeDelay = .milliseconds(50)

        // With the controls up nothing is timed.
        vm.showControls = true
        vm.checkMarkers(at: 10)
        vm.updateSkipPillFade()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(vm.skipPillDismissed)

        // An auto-skip countdown keeps its button.
        vm.showControls = false
        vm.skipCountdownSeconds = 3
        vm.updateSkipPillFade()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(vm.skipPillOwnsFocus)

        vm.skipCountdownSeconds = 0
        vm.updateSkipPillFade()
        XCTAssertTrue(vm.skipPillOwnsFocus)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(vm.skipPillOwnsFocus)
        XCTAssertTrue(vm.showsSkipPill)

        vm.checkMarkers(at: 30)
        vm.checkMarkers(at: 61)
        XCTAssertEqual(vm.activeMarker?.id, intro.id)
        XCTAssertTrue(vm.skipPillOwnsFocus)
    }

    func testMultipleCreditsSkipsKeepPostCreditsSceneOpenAndStopOnlyAtFinalCredits() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: CreditsBehavior.storageKey)
        defer { defaults.set(previous, forKey: CreditsBehavior.storageKey) }
        CreditsBehavior.set(.skipButton)
        let first = PlexMarker(id: 1, type: "credits", startTimeOffset: 60000, endTimeOffset: 70000)
        let final = PlexMarker(id: 2, type: "credits", startTimeOffset: 90000, endTimeOffset: 100000)
        let requests = Requests()
        let vm = try await player(requests, markers: [first, final])
        vm.reportPlaybackState(.playing)
        vm.checkMarkers(at: 60)
        await vm.markCurrentAsWatched()
        XCTAssertEqual(vm.activeMarker?.id, first.id)
        await vm.skipActiveMarker()
        XCTAssertFalse(vm.shouldDismiss)
        XCTAssertFalse(requests.events.contains("stopped:100"))

        vm.checkMarkers(at: 75)
        XCTAssertNil(vm.activeMarker)
        vm.reportPlaybackState(.paused)
        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "paused:100", "playing:100"])

        vm.checkMarkers(at: 30)
        vm.checkMarkers(at: 60)
        XCTAssertEqual(vm.activeMarker?.id, first.id)
        await vm.skipActiveMarker()
        await vm.markCurrentAsWatched()
        XCTAssertEqual(requests.events.filter { $0 == "watched:100" }.count, 1)

        vm.checkMarkers(at: 90)
        XCTAssertEqual(vm.activeMarker?.id, final.id)
        await vm.skipActiveMarker()
        XCTAssertTrue(vm.shouldDismiss)
        vm.reportPlaybackState(.paused)
        vm.reportPlaybackState(.playing)
        vm.stopPlayback()
        await vm.reportFinalProgress(time: 90, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "paused:100", "playing:100", "stopped:100", "watched:100"])
    }

    func testStartupPauseRemainsSuppressed() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        vm.reportPlaybackState(.paused)
        vm.reportPlaybackState(.playing)
        vm.reportPlaybackState(.paused)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "paused:100", "playing:100", "stopped:100"])
    }

    func testEndedThenExitSendsOneStopAndRejectsLatePlaying() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        vm.updatePlaybackState(.playing)
        vm.reportPlaybackState(.ended)
        vm.reportPlaybackState(.playing)
        vm.reportPlaybackState(.paused)
        vm.stopPlayback()
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100"])
    }

    func testStopWaitsForInFlightPlayingAndRejectsLaterReports() async throws {
        let requests = Requests()
        requests.holdFirst = true
        let arrived = expectation(description: "playing request arrived")
        requests.firstArrived = arrived
        let vm = try await player(requests)
        vm.reportPlaybackState(.playing)
        await fulfillment(of: [arrived], timeout: 2)
        vm.stopPlayback()
        vm.reportPlaybackState(.playing)
        XCTAssertEqual(requests.events, ["playing:100"])
        requests.releaseHeldRequest()
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100"])
    }

    func testNaturalEndStopsEvenWithoutAViewObservingState() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { vm.stopPlayback() }
        vm.postVideoState = .showingEpisodeSummary
        vm.updatePlaybackState(.playing)
        vm.updatePlaybackState(.ended)
        await vm.markCurrentAsWatched()
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100", "watched:100"])
    }

    func testExitWhileIncomingEpisodeLoadsDoesNotRestartPlayback() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { vm.stopPlayback() }
        let loading = expectation(description: "incoming video loading")
        var releaseLoad: CheckedContinuation<Void, Never>?
        vm.playbackRouteStart = { _, _, _ in
            await withCheckedContinuation { continuation in
                releaseLoad = continuation
                loading.fulfill()
            }
        }
        let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
        let transition = Task { await vm.playEpisode(next) }
        await fulfillment(of: [loading], timeout: 2)
        vm.stopPlayback()
        releaseLoad?.resume()
        await transition.value
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 0, duration: 100)
        XCTAssertEqual(vm.metadata.ratingKey, "200")
        XCTAssertEqual(requests.events, ["stopped:100", "watched:100", "stopped:200"])
    }

    func testNextEpisodeStopsOutgoingItemBeforeReportingIncomingItem() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        let outgoingSession = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0)?.headers["X-Plex-Session-Identifier"])
        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
        await vm.playEpisode(next)
        XCTAssertEqual(vm.metadata.ratingKey, "200")
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertTrue(requests.watchedKeys.contains("100"), "The final stop must not leave the outgoing episode in progress")
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "watched:100", "playing:200", "stopped:200"])
        let incomingSession = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0)?.headers["X-Plex-Session-Identifier"])
        XCTAssertNotEqual(outgoingSession, incomingSession)
        XCTAssertEqual(requests.openedSessions["200"], incomingSession)
        let incomingReports = requests.urls.filter {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "ratingKey" }?.value == "200"
        }
        XCTAssertEqual(incomingReports.count, 2)
        for url in incomingReports {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "X-Plex-Session-Identifier" }?.value, incomingSession)
        }
        vm.stopPlayback()
    }

    func testRepeatedPlayingAfterBufferingDoesNotDuplicateTimeline() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        vm.reportPlaybackState(.playing)
        vm.reportPlaybackState(.buffering)
        vm.reportPlaybackState(.playing)
        vm.reportPlaybackState(.paused)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "paused:100", "playing:100", "stopped:100"])
    }

    func testExitCancelsPendingAutoplayCountdown() async throws {
        let previous = UserDefaults.standard.object(forKey: AutoplayCountdown.storageKey)
        defer { UserDefaults.standard.set(previous, forKey: AutoplayCountdown.storageKey) }
        UserDefaults.standard.set(20, forKey: AutoplayCountdown.storageKey)
        let requests = Requests()
        let vm = try await player(requests)
        vm.startAutoplayCountdown()
        XCTAssertEqual(vm.countdownSeconds, 20)
        vm.stopPlayback()
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(vm.countdownSeconds, 0)
        XCTAssertEqual(requests.events, ["stopped:100"])
    }

    func testNaturalEndDuringCountdownStopsWithoutRestartingCountdown() async throws {
        let previous = UserDefaults.standard.object(forKey: AutoplayCountdown.storageKey)
        defer { UserDefaults.standard.set(previous, forKey: AutoplayCountdown.storageKey) }
        UserDefaults.standard.set(20, forKey: AutoplayCountdown.storageKey)
        let requests = Requests()
        let vm = try await player(requests)
        vm.reportPlaybackState(.playing)
        vm.postVideoState = .showingEpisodeSummary
        vm.startAutoplayCountdown()
        vm.countdownSeconds = 12
        await vm.finishPlayback()
        XCTAssertFalse(vm.shouldDismiss)
        XCTAssertEqual(vm.countdownSeconds, 12)
        vm.reportPlaybackState(.playing)
        vm.stopPlayback()
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100", "watched:100"])
    }

    func testFailedFinalWatchedUpdateCanRetryBelowCompletionThreshold() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        await vm.markCurrentAsWatched()
        requests.failScrobble = true
        await vm.reportFinalProgress(time: 80, duration: 100)
        XCTAssertFalse(requests.watchedKeys.contains("100"))
        requests.failScrobble = false
        await vm.reportFinalProgress(time: 80, duration: 100)
        XCTAssertTrue(requests.watchedKeys.contains("100"))
        XCTAssertEqual(requests.events, ["watched:100", "stopped:100", "watched:100", "watched:100"])
    }

    func testFailedWatchedReportCanRetryWithoutStopping() async throws {
        let requests = Requests()
        requests.failScrobble = true
        let vm = try await player(requests)
        await vm.markCurrentAsWatched()
        requests.failScrobble = false
        await vm.markCurrentAsWatched()
        await vm.markCurrentAsWatched()
        XCTAssertEqual(requests.events, ["watched:100", "watched:100"])
    }

    func testEOFOvershootIsBoundedInTheActualTimelineRequest() async throws {
        let requests = Requests()
        let reporter = makeReporter(requests)
        await reporter.reportProgress(ratingKey: "100", time: 2548.109, duration: 2548.096,
                                      state: "stopped", server: PlexServerAddress(address: "https://plex.invalid", token: "test"))
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(requests.urls.first), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.first { $0.name == "time" }?.value, query.first { $0.name == "duration" }?.value)
        XCTAssertEqual(query.first { $0.name == "duration" }?.value, "2548096")
    }

    func testInvalidTimelineTimesRemainFiniteAndWithinDuration() async throws {
        let requests = Requests()
        let reporter = makeReporter(requests)
        let cases: [(time: Double, duration: Double, expectedTime: Int, expectedDuration: Int)] = [
            (-1, 100, 0, 100000), (.nan, 100, 0, 100000), (.infinity, 100, 0, 100000),
            (10, 0, 10000, 0), (10, -1, 10000, 0), (10, .nan, 10000, 0), (10, .infinity, 10000, 0),
            (Double.greatestFiniteMagnitude, 100, 100000, 100000), (12.345, 100, 12345, 100000)
        ]
        for state in ["playing", "paused", "stopped"] {
            for (time, duration, expectedTime, expectedDuration) in cases {
                let count = requests.urls.count
                await reporter.reportProgress(ratingKey: "100", time: time, duration: duration, state: state,
                                              forceReport: true, server: PlexServerAddress(address: "https://plex.invalid", token: "test"))
                XCTAssertEqual(requests.urls.count, count + 1)
                let url = try XCTUnwrap(requests.urls.last)
                let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                let time = try XCTUnwrap(Int(query.first { $0.name == "time" }?.value ?? ""))
                let duration = try XCTUnwrap(Int(query.first { $0.name == "duration" }?.value ?? ""))
                XCTAssertEqual(time, expectedTime)
                XCTAssertEqual(duration, expectedDuration)
            }
        }
    }

    func testExitWhileFinalStopIsPendingDoesNotOpenUpNext() async throws {
        let requests = Requests()
        let vm = try await player(requests, type: "episode")
        requests.holdStop = true
        let arrived = expectation(description: "final stop in flight")
        requests.firstArrived = arrived
        let finish = Task { await vm.finishPlayback() }
        await fulfillment(of: [arrived], timeout: 1)
        vm.stopPlayback()
        requests.releaseHeldRequest()
        await finish.value
        await vm.reportFinalProgress(time: 100, duration: 100)
        XCTAssertEqual(vm.postVideoState, .hidden)
        XCTAssertEqual(requests.events, ["stopped:100", "watched:100"])
    }

    func testFailedStopReplayRetriesBeforePlayingEvenWhenRetryAlsoFails() async throws {
        for failures in [2, 4] {
            let requests = Requests()
            let vm = try await player(requests)
            defer { vm.stopPlayback() }
            let hls = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0))
            vm.beginHLSSwitch(to: hls)
            try vm.loadAVPlayer(url: URL(fileURLWithPath: "/nonexistent/replay.mp4"), headers: nil, allowEnrichment: false)
            vm.postVideoState = .showingEpisodeSummary
            vm.reportPlaybackState(.playing)
            requests.stopFailures = failures
            await vm.finishPlayback()
            vm.updatePlaybackState(.paused)
            vm.closePostVideo()
            vm.reopenPlexTimeline(at: 0)
            vm.reportPlaybackState(.playing)
            await vm.markCurrentAsWatched()
            XCTAssertEqual(requests.events.filter { $0 == "playing:100" }.count, 2)
            let replay = try XCTUnwrap(requests.events.lastIndex(of: "playing:100"))
            XCTAssertEqual(requests.events[..<replay].filter { $0 == "stopped:100" }.count, min(failures + 1, 4))
            let stops = requests.urls.filter { $0.query?.contains("state=stopped") == true }
            XCTAssertEqual(Set(stops).count, 1, "Replay must retry the frozen stop, not a new position")
        }
    }

    func testBufferingHeartbeatKeepsStationarySessionAliveWithoutStartingDuringLoad() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { vm.stopPlayback() }
        vm.heartbeatInterval = .milliseconds(20)
        vm.updatePlaybackState(.loading)
        vm.reportPlaybackProgress(time: 0, force: true)
        await vm.markCurrentAsWatched()
        XCTAssertEqual(requests.events, ["watched:100"])
        let heartbeats = expectation(description: "initial buffering and stationary heartbeat")
        heartbeats.expectedFulfillmentCount = 2
        requests.onEvent = { if $0 == "buffering:100" { heartbeats.fulfill() } }
        vm.updatePlaybackState(.playing)
        vm.reportPlaybackState(.playing)
        vm.updatePlaybackState(.buffering)
        vm.reportPlaybackState(.buffering)
        await fulfillment(of: [heartbeats], timeout: 1)
        requests.onEvent = nil
        vm.stopPlayback()
        vm.reportPlaybackState(.buffering)
        await vm.reportFinalProgress(time: 0, duration: 100)
        XCTAssertEqual(requests.events.filter { $0 == "playing:100" }.count, 1)
        XCTAssertEqual(requests.events.filter { $0 == "buffering:100" }.count, 2)
    }

    func testScrobbleTimeoutDoesNotBlockFinalStop() async throws {
        let requests = Requests()
        let arrived = expectation(description: "scrobble in flight")
        arrived.assertForOverFulfill = false
        let reporter = PlexProgressReporter(countedPlay: { _, _, _ in false }, requestTimeout: .milliseconds(100), openSession: { await requests.openSession($0, key: $1, index: $2, session: $3) }) { url, _ in
            if url.path == "/:/scrobble" {
                arrived.fulfill()
                try await Task.sleep(for: .seconds(60))
            }
            return try await requests.respond(url)
        }
        var metadata = PlexMetadata()
        metadata.ratingKey = "100"
        metadata.type = "movie"
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: "https://plex.invalid", authToken: "test", plexProgressReporter: reporter)
        stubPlaybackDependencies(vm)
        let watched = Task { await vm.markCurrentAsWatched() }
        await fulfillment(of: [arrived], timeout: 1)
        vm.stopPlayback()
        await watched.value
        await vm.reportFinalProgress(time: 0, duration: 100)
        XCTAssertEqual(requests.events, ["stopped:100"])
    }

    func testFailedStopRetainsSessionAcrossBoundedAndLaterRetries() async throws {
        let requests = Requests()
        let reporter = makeReporter(requests)
        let server = PlexServerAddress(address: "https://plex.invalid", token: "test")
        await reporter.beginPlaybackSession(ratingKey: "100", server: server)
        requests.stopFailures = 2
        let failed = await reporter.reportProgress(ratingKey: "100", time: 101, duration: 100,
                                                   state: "stopped", forceReport: true, server: server)
        guard case .failed = failed else { return XCTFail("Exhausted retries must report failure") }
        XCTAssertEqual(requests.urls.count, 2)
        let delivered = await reporter.reportProgress(ratingKey: "100", time: 101, duration: 100,
                                                      state: "stopped", forceReport: true, server: server)
        guard case .sent = delivered else { return XCTFail("A later stop must be retryable") }
        XCTAssertEqual(requests.urls.count, 3)
        XCTAssertEqual(Set(requests.urls).count, 1)
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(requests.urls.first), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertFalse(try XCTUnwrap(query.first { $0.name == "X-Plex-Session-Identifier" }?.value).isEmpty)
    }

    func testQueuedExitRetriesRejectedStopButNeverRestartsPlayback() async throws {
        let requests = Requests()
        requests.holdStop = true
        requests.stopFailures = 1
        requests.stopError = PlexAPIError.httpError(statusCode: 400, data: nil)
        let arrived = expectation(description: "stop request arrived")
        requests.firstArrived = arrived
        let vm = try await player(requests)
        vm.updatePlaybackState(.playing)
        vm.reportPlaybackState(.ended)
        await fulfillment(of: [arrived], timeout: 2)
        vm.reportPlaybackState(.playing)
        vm.stopPlayback()
        let final = Task { await vm.reportFinalProgress(time: 100, duration: 100) }
        requests.releaseHeldRequest()
        await final.value
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100", "stopped:100", "watched:100"])
    }

    func testStopRetriesAfterPlayerHasAlreadyExited() async throws {
        let requests = Requests()
        requests.stopFailures = 1
        let vm = try await player(requests)
        vm.reportPlaybackState(.playing)
        vm.stopPlayback()
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100", "stopped:100"])
    }

    func testQueuedStopKeepsItsIdentityAfterSameItemStartsAgain() async throws {
        for failures in 0...1 {
            let requests = Requests()
            let reporter = makeReporter(requests)
            let server = PlexServerAddress(address: "https://plex.invalid", token: "test")
            let metadata = try JSONDecoder().decode(PlexMetadata.self, from: Data(
                #"{"ratingKey":"100","type":"movie","title":"Test","duration":100000}"#.utf8))
            let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: server.address, authToken: server.token,
                                              plexProgressReporter: reporter)
            stubPlaybackDependencies(vm)
            let outgoing = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0)?.headers["X-Plex-Session-Identifier"])
            await reporter.beginPlaybackSession(ratingKey: "100", sessionIdentifier: outgoing, server: server)
            requests.holdFirst = true
            let arrived = expectation(description: "outgoing playing request arrived")
            requests.firstArrived = arrived
            vm.reportPlaybackState(.playing)
            await fulfillment(of: [arrived], timeout: 2)
            vm.stopPlayback()
            let incoming = UUID().uuidString
            await reporter.beginPlaybackSession(ratingKey: "100", sessionIdentifier: incoming, server: server)
            await reporter.reportProgress(ratingKey: "100", time: 0, duration: 100, state: "playing", server: server)
            requests.stopFailures = failures
            requests.stopError = PlexAPIError.httpError(statusCode: 400, data: nil)
            requests.releaseHeldRequest()
            await vm.reportFinalProgress(time: 20, duration: 100)
            let throttled = await reporter.reportProgress(ratingKey: "100", time: 1, duration: 100,
                                                          state: "playing", server: server)
            if case .skipped = throttled {} else { XCTFail("Old stop must preserve the new session's throttle") }
            await reporter.reportProgress(ratingKey: "100", time: 10, duration: 100, state: "playing", server: server)
            let stops = requests.urls.filter {
                URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "state" }?.value == "stopped"
            }
            XCTAssertEqual(stops.count, failures + 1)
            for url in stops {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "X-Plex-Session-Identifier" }?.value, outgoing)
            }
            let lastQuery = URLComponents(url: try XCTUnwrap(requests.urls.last), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(lastQuery?.first { $0.name == "X-Plex-Session-Identifier" }?.value, incoming)
        }
    }

    func testOldStopRetryKeepsItsIdentityAfterSameItemStartsAgain() async throws {
        let requests = Requests()
        let reporter = makeReporter(requests)
        let server = PlexServerAddress(address: "https://plex.invalid", token: "test")
        await reporter.beginPlaybackSession(ratingKey: "100", server: server)
        requests.stopFailures = 1
        requests.stopError = PlexAPIError.httpError(statusCode: 400, data: nil)
        let result = await reporter.reportProgress(ratingKey: "100", time: 100, duration: 100,
                                                   state: "stopped", forceReport: true, server: server)
        guard case .failed(let pending?) = result else { return XCTFail("Failed stop must retain its request") }
        await reporter.beginPlaybackSession(ratingKey: "100", server: server)
        await reporter.reportProgress(ratingKey: "100", time: 0, duration: 100, state: "playing", server: server)
        let retried = await reporter.send(pending)
        guard case .sent = retried else { return XCTFail("Retry should succeed") }
        await reporter.reportProgress(ratingKey: "100", time: 10, duration: 100, state: "playing", server: server)
        XCTAssertEqual(requests.urls.count, 4)
        guard requests.urls.count == 4 else { return }
        func session(_ url: URL) -> String? {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "X-Plex-Session-Identifier" }?.value
        }
        XCTAssertEqual(requests.urls[0], requests.urls[2])
        XCTAssertNotEqual(session(requests.urls[0]), session(requests.urls[1]))
        XCTAssertEqual(session(requests.urls[1]), session(requests.urls[3]))
        XCTAssertNotNil(session(requests.urls[3]))
    }

    func testEpisodeHandoffRetriesFailedEOFStopBeforeIncomingPlaying() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        vm.updatePlaybackState(.playing)
        requests.stopFailures = 1
        requests.stopError = PlexAPIError.httpError(statusCode: 400, data: nil)
        vm.reportPlaybackState(.ended)
        await vm.markCurrentAsWatched()
        vm.reportPlaybackState(.playing)
        let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
        await vm.playEpisode(next)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100", "watched:100", "stopped:100", "watched:100", "playing:200", "stopped:200"])
        XCTAssertEqual(requests.urls[1], requests.urls[3])
        vm.stopPlayback()
    }

    func testEpisodeHandoffRetriesOutgoingStopAfterIncomingPlaybackStarts() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { vm.stopPlayback() }
        vm.updatePlaybackState(.playing)
        requests.stopFailures = 4
        vm.reportPlaybackState(.ended)
        await vm.markCurrentAsWatched()
        let incomingPlaying = expectation(description: "incoming playback starts before retry")
        let recovered = expectation(description: "outgoing completion restored after deferred stop")
        requests.onEvent = { event in
            if event == "playing:200" { incomingPlaying.fulfill() }
            if event == "watched:100" { recovered.fulfill() }
        }
        let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
        await vm.playEpisode(next)
        vm.reportPlaybackState(.playing)
        await fulfillment(of: [incomingPlaying], timeout: 1)
        await fulfillment(of: [recovered], timeout: 2)
        requests.onEvent = nil
        vm.reportPlaybackState(.paused)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100", "stopped:100", "watched:100",
                                         "stopped:100", "stopped:100", "playing:200", "stopped:100",
                                         "watched:100", "paused:200", "stopped:200"])
        let outgoingStops = requests.urls.filter { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return query.contains { $0.name == "ratingKey" && $0.value == "100" }
                && query.contains { $0.name == "state" && $0.value == "stopped" }
        }
        XCTAssertEqual(Set(outgoingStops).count, 1, "Every attempt uses the frozen outgoing report")
        XCTAssertTrue(requests.watchedKeys.contains("100"))
        XCTAssertFalse(requests.watchedKeys.contains("200"))
    }

    func testSameItemReplaySupersedesDeferredStopWithoutClearingResume() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { vm.stopPlayback() }
        vm.updatePlaybackState(.playing)
        requests.stopFailures = 4
        vm.reportPlaybackState(.ended)
        await vm.markCurrentAsWatched()
        let outgoingStop = try XCTUnwrap(requests.urls.last { $0.query?.contains("state=stopped") == true })
        let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
        await vm.playEpisode(next)
        vm.reportPlaybackState(.playing)
        let replay = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"100","type":"episode","title":"Replay","parentRatingKey":"season","index":1,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/replay.mkv"}]}]}"#.utf8))
        await vm.playEpisode(replay)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 20, duration: 100)
        let staleStop = expectation(description: "no old stop after replay")
        staleStop.isInverted = true
        requests.onEvent = { _ in
            if requests.urls.last == outgoingStop { staleStop.fulfill() }
        }
        await fulfillment(of: [staleStop], timeout: 0.5)
        requests.onEvent = nil
        XCTAssertFalse(requests.watchedKeys.contains("100"), "The replay's resume point must survive the old retry")
        XCTAssertEqual(requests.events.last, "stopped:100")
    }

    func testSameItemReplayWaitsForInFlightDeferredStop() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { requests.releaseHeldRequest(); vm.stopPlayback() }
        requests.stopFailures = 4
        vm.updatePlaybackState(.playing)
        vm.reportPlaybackState(.ended)
        await vm.markCurrentAsWatched()
        let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
        await vm.playEpisode(next)
        vm.reportPlaybackState(.playing)
        let retryArrived = expectation(description: "deferred stop in flight")
        requests.holdStop = true
        requests.firstArrived = retryArrived
        await fulfillment(of: [retryArrived], timeout: 2)
        let replay = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"100","type":"episode","title":"Replay","parentRatingKey":"season","index":1,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/replay.mkv"}]}]}"#.utf8))
        let prematurePlay = expectation(description: "replay waits for outgoing request to drain")
        prematurePlay.isInverted = true
        requests.onEvent = { if $0 == "playing:100" { prematurePlay.fulfill() } }
        let replaying = Task {
            await vm.playEpisode(replay)
            vm.reportPlaybackState(.playing)
        }
        await fulfillment(of: [prematurePlay], timeout: 0.1)
        requests.onEvent = nil
        requests.releaseHeldRequest()
        await replaying.value
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertFalse(requests.watchedKeys.contains("100"))
        XCTAssertEqual(requests.events.filter { $0 == "watched:100" }.count, 1,
                       "Cancellation must suppress the old session's deferred scrobble")
        XCTAssertEqual(Array(requests.events.suffix(2)), ["playing:100", "stopped:100"])
    }

    func testDeferredStopExhaustionDoesNotBlockIncomingReports() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { vm.stopPlayback() }
        requests.stopFailures = 6
        vm.updatePlaybackState(.playing)
        vm.reportPlaybackState(.ended)
        await vm.markCurrentAsWatched()
        let exhausted = expectation(description: "deferred stop reaches its final attempt")
        requests.onEvent = { event in
            if event == "stopped:100", requests.events.filter({ $0 == event }).count == 6 {
                exhausted.fulfill()
            }
        }
        let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
        await vm.playEpisode(next)
        vm.reportPlaybackState(.playing)
        await fulfillment(of: [exhausted], timeout: 2)
        requests.onEvent = nil
        vm.reportPlaybackState(.paused)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events.filter { $0 == "stopped:100" }.count, 6)
        XCTAssertEqual(requests.events.filter { $0 == "watched:100" }.count, 1)
        XCTAssertEqual(Array(requests.events.suffix(2)), ["paused:200", "stopped:200"])
        XCTAssertEqual(requests.stopFailures, 0)
    }

    func testExitDuringIncomingMetadataLoadStopsIncomingItemAndPreventsStartup() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        let next = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"200","type":"episode","title":"Next","parentRatingKey":"season","index":2,"duration":100000,"Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/next.mkv"}]}]}"#.utf8))
        let arrived = expectation(description: "incoming metadata requested")
        var release: CheckedContinuation<Void, Never>?
        var released = false
        vm.plexMetadataFetch = { _, _, key in
            XCTAssertEqual(key, "200")
            if !released {
                await withCheckedContinuation { continuation in
                    release = continuation
                    arrived.fulfill()
                }
            }
            return next
        }
        vm.reportPlaybackState(.playing)
        let handoff = Task { await vm.playEpisode(next) }
        await fulfillment(of: [arrived], timeout: 5)
        vm.stopPlayback()
        released = true
        release?.resume()
        await handoff.value
        await vm.reportFinalProgress(time: 0, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100", "watched:100", "stopped:200"])
        XCTAssertNil(vm.player)
        XCTAssertNil(vm.aetherPlayer)
    }

    func testFinishedCreditsReplayRequiresUserActionAndCannotRestartAfterExit() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: CreditsBehavior.storageKey)
        defer { defaults.set(previous, forKey: CreditsBehavior.storageKey) }
        CreditsBehavior.set(.skipButton)
        let credits = PlexMarker(id: 1, type: "credits", startTimeOffset: 90000, endTimeOffset: 100000)
        let actions: [(String, (UniversalPlayerViewModel) -> Void)] = [
            ("seek", { $0.reopenPlexTimeline(at: 20) }),
            ("toggle", { $0.togglePlayPause() }),
            ("resume", { $0.resume() })
        ]
        for (name, replayAction) in actions {
            for exitBeforeReplay in [false, true] {
                let requests = Requests()
                let vm = try await player(requests, markers: [credits])
                defer { vm.stopPlayback() }
                let hls = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0))
                vm.beginHLSSwitch(to: hls)
                vm.reportPlaybackState(.playing)
                vm.checkMarkers(at: 90)
                XCTAssertEqual(vm.activeMarker?.id, credits.id)
                vm.postVideoState = .showingEpisodeSummary
                await vm.markCurrentAsWatched()
                try vm.loadAVPlayer(url: URL(fileURLWithPath: "/nonexistent/credits-replay-test.mp4"),
                                    headers: nil, allowEnrichment: false)
                await vm.skipActiveMarker()
                vm.updatePlaybackState(.paused)
                XCTAssertFalse(vm.shouldDismiss)
                vm.closePostVideo()
                XCTAssertEqual(vm.postVideoState, .hidden)
                vm.reportPlaybackState(.playing)
                await vm.markCurrentAsWatched()
                XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "watched:100"],
                               "A late callback must not reopen reporting")
                vm.updatePlaybackState(.paused)
                if exitBeforeReplay { vm.stopPlayback() }
                replayAction(vm)
                vm.reportPlaybackState(.playing)
                vm.reportPlaybackState(.paused)
                await vm.reportFinalProgress(time: 20, duration: 100)
                let replay = exitBeforeReplay ? [] : ["playing:100", "paused:100", "stopped:100"]
                XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "watched:100"] + replay, "action=\(name), exited=\(exitBeforeReplay)")
            }
        }
    }

    func testHLSReplayAfterEOFRestoresTimelineSessionIdentity() async throws {
        let requests = Requests()
        let reporter = makeReporter(requests)
        let server = PlexServerAddress(address: "https://plex.invalid", token: "test")
        let metadata = try JSONDecoder().decode(PlexMetadata.self, from: Data(
            #"{"ratingKey":"100","type":"episode","title":"Test","duration":100000}"#.utf8))
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: server.address, authToken: server.token,
                                          plexProgressReporter: reporter)
        stubPlaybackDependencies(vm)
        let hls = try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0))
        let session = try XCTUnwrap(hls.headers["X-Plex-Session-Identifier"])
        await reporter.beginPlaybackSession(ratingKey: "100", sessionIdentifier: session, server: server)
        vm.beginHLSSwitch(to: hls)
        try vm.loadAVPlayer(url: URL(fileURLWithPath: "/nonexistent/replay-test.mp4"), headers: nil, allowEnrichment: false)
        vm.postVideoState = .showingEpisodeSummary
        vm.updatePlaybackState(.playing)
        await vm.markCurrentAsWatched()
        vm.updatePlaybackState(.ended)
        vm.reopenPlexTimeline(at: 20)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "playing:100", "stopped:100"])
        XCTAssertFalse(requests.watchedKeys.contains("100"), "The replay's resume point must outrank the previous completion")
        for url in requests.urls where url.path == "/:/timeline" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "X-Plex-Session-Identifier" }?.value, session)
        }
        vm.stopPlayback()
    }

    func testReplayWhileEOFStopIsPendingDoesNotMarkRewatchWatched() async throws {
        let requests = Requests()
        let vm = try await player(requests)
        defer { vm.stopPlayback() }
        vm.beginHLSSwitch(to: try XCTUnwrap(vm.buildRivuletHLSURL(offset: 0)))
        try vm.loadAVPlayer(url: URL(fileURLWithPath: "/nonexistent/replay-pending-stop.mp4"),
                            headers: nil, allowEnrichment: false)
        vm.postVideoState = .showingEpisodeSummary
        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        requests.holdStop = true
        let arrived = expectation(description: "EOF stop in flight")
        requests.firstArrived = arrived
        let finishing = Task { await vm.finishPlayback() }
        await fulfillment(of: [arrived], timeout: 1)
        vm.updatePlaybackState(.paused)
        vm.reopenPlexTimeline(at: 20)
        vm.reportPlaybackState(.playing)
        requests.releaseHeldRequest()
        await finishing.value
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "watched:100", "stopped:100", "watched:100", "playing:100", "stopped:100"])
        XCTAssertFalse(requests.watchedKeys.contains("100"))
        XCTAssertFalse(vm.shouldDismiss)
    }

    func testFinishedPlaybackReplayWithinCreditsPreservesCompletion() async throws {
        let credits = PlexMarker(id: 1, type: "credits", startTimeOffset: 80000, endTimeOffset: 100000)
        for failedCompletion in [false, true] {
            for target in [20.0, 80.0, 85.0] {
                let requests = Requests()
                let vm = try await player(requests, markers: [credits])
                defer { vm.stopPlayback() }
                try vm.loadAVPlayer(url: URL(fileURLWithPath: "/nonexistent/credits-completion-replay.mp4"),
                                    headers: nil, allowEnrichment: false)
                vm.postVideoState = .showingEpisodeSummary
                requests.failScrobble = failedCompletion
                await vm.finishPlayback()
                await vm.markCurrentAsWatched()
                vm.closePostVideo()
                vm.updatePlaybackState(.paused)
                requests.failScrobble = false
                vm.reopenPlexTimeline(at: target)
                vm.reportPlaybackState(.playing)
                await vm.reportFinalProgress(time: target, duration: 100)
                let remainsComplete = target >= credits.startTimeSeconds
                XCTAssertEqual(requests.watchedKeys.contains("100"), remainsComplete,
                               "target=\(target), failedCompletion=\(failedCompletion)")
                let finalStop = try XCTUnwrap(requests.events.lastIndex(of: "stopped:100"))
                XCTAssertEqual(Array(requests.events.suffix(from: finalStop)),
                               remainsComplete ? ["stopped:100", "watched:100"] : ["stopped:100"])
                let stopped = try XCTUnwrap(requests.urls.last { $0.query?.contains("state=stopped") == true })
                let query = URLComponents(url: stopped, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "time" }?.value, String(Int(target * 1000)))
            }
        }
    }

    func testSeekingBeforeCreditsPreservesResumeInsteadOfScrobblingAgain() async throws {
        let credits = PlexMarker(id: 1, type: "credits", startTimeOffset: 80000, endTimeOffset: 100000)
        for target in [20.0, 85.0] {
            let requests = Requests()
            let vm = try await player(requests, markers: [credits])
            defer { vm.stopPlayback() }
            vm.reportPlaybackState(.playing)
            await vm.handlePlaybackEnded()
            await vm.seek(to: target, revealsControls: false)
            await vm.reportFinalProgress(time: target, duration: 100)
            let remainsComplete = target >= credits.startTimeSeconds
            XCTAssertEqual(requests.watchedKeys.contains("100"), remainsComplete)
            XCTAssertEqual(requests.events.filter { $0 == "watched:100" }.count, remainsComplete ? 2 : 1)
            let stopped = try XCTUnwrap(requests.urls.last { $0.query?.contains("state=stopped") == true })
            let query = URLComponents(url: stopped, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "time" }?.value, String(Int(target * 1000)))
        }
    }

    func testShortRewindRearmsCompletionWhenCrossingTheBoundaryAgain() async throws {
        let previous = UserDefaults.standard.object(forKey: AutoplayCountdown.storageKey)
        defer { UserDefaults.standard.set(previous, forKey: AutoplayCountdown.storageKey) }
        UserDefaults.standard.set(20, forKey: AutoplayCountdown.storageKey)
        let credits = PlexMarker(id: 1, type: "credits", startTimeOffset: 80000, endTimeOffset: 100000)
        let cases: [([PlexMarker], TimeInterval, TimeInterval)] = [([credits], 80, 85), ([], 85, 87)]
        for (markers, boundary, exitTime) in cases {
            let requests = Requests()
            let vm = try await player(requests, markers: markers)
            defer { vm.stopPlayback() }
            let initialCompletion = expectation(description: "initial completion")
            requests.onEvent = { if $0 == "watched:100" { initialCompletion.fulfill() } }
            vm.reportPlaybackState(.playing)
            vm.checkMarkers(at: boundary)
            await fulfillment(of: [initialCompletion], timeout: 1)
            let repeatedCompletion = expectation(description: "completion after short rewind")
            requests.onEvent = { if $0 == "watched:100" { repeatedCompletion.fulfill() } }
            await vm.seek(to: boundary - 2, revealsControls: false)
            vm.checkMarkers(at: boundary - 2)
            vm.checkMarkers(at: boundary)
            await fulfillment(of: [repeatedCompletion], timeout: 1)
            requests.onEvent = nil
            await vm.reportFinalProgress(time: exitTime, duration: 100)
            XCTAssertEqual(requests.events, ["playing:100", "watched:100", "watched:100", "stopped:100", "watched:100"])
            XCTAssertTrue(requests.watchedKeys.contains("100"))
        }
    }

    func testFinishedPlaybackShortRewindRearmsCompletion() async throws {
        let previous = UserDefaults.standard.object(forKey: AutoplayCountdown.storageKey)
        defer { UserDefaults.standard.set(previous, forKey: AutoplayCountdown.storageKey) }
        UserDefaults.standard.set(20, forKey: AutoplayCountdown.storageKey)
        let credits = PlexMarker(id: 1, type: "credits", startTimeOffset: 80000, endTimeOffset: 100000)
        let cases: [([PlexMarker], TimeInterval, TimeInterval)] = [([credits], 80, 85), ([], 85, 87)]
        for (markers, boundary, exitTime) in cases {
            let requests = Requests()
            let vm = try await player(requests, markers: markers)
            defer { vm.stopPlayback() }
            let initialCompletion = expectation(description: "initial completion")
            requests.onEvent = { if $0 == "watched:100" { initialCompletion.fulfill() } }
            vm.checkMarkers(at: boundary)
            await fulfillment(of: [initialCompletion], timeout: 1)
            requests.onEvent = nil
            try vm.loadAVPlayer(url: URL(fileURLWithPath: "/nonexistent/finished-replay.mp4"),
                                headers: nil, allowEnrichment: false)
            vm.postVideoState = .showingEpisodeSummary
            await vm.finishPlayback()
            await vm.markCurrentAsWatched()
            vm.closePostVideo()
            vm.updatePlaybackState(.paused)
            let repeatedCompletion = expectation(description: "completion after finished playback rewinds")
            requests.onEvent = { if $0 == "watched:100" { repeatedCompletion.fulfill() } }
            vm.reopenPlexTimeline(at: boundary - 2)
            vm.checkMarkers(at: boundary - 2)
            vm.checkMarkers(at: boundary)
            await fulfillment(of: [repeatedCompletion], timeout: 1)
            requests.onEvent = nil
            await vm.reportFinalProgress(time: exitTime, duration: 100)
            XCTAssertTrue(requests.watchedKeys.contains("100"))
            XCTAssertEqual(Array(requests.events.suffix(2)), ["stopped:100", "watched:100"])
        }
    }

    func testUpNextAppearsWhileFinalStopOrScrobbleIsPending() async throws {
        let entries = ["100", "200"].map { key in
            PlaylistEntry(entryID: key, item: MediaItem(
                ref: MediaItemRef(providerID: "plex:test", itemID: key), kind: .episode, title: key, sortTitle: nil,
                overview: nil, year: nil, runtime: 100, parentRef: nil, grandparentRef: nil,
                episodeNumber: nil, seasonNumber: nil, childProgress: nil,
                userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
                artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
                parentArtwork: nil, grandparentArtwork: nil))
        }
        for holdStop in [true, false] {
            let requests = Requests()
            requests.holdStop = holdStop
            requests.holdScrobble = !holdStop
            let arrived = expectation(description: "final report pending")
            requests.firstArrived = arrived
            let vm = try await player(requests, type: "episode", queue: PlayQueue(entries: entries, startingAt: 0))
            let presented = expectation(description: "Up Next presented before acknowledgement")
            let observation = vm.$postVideoState.filter { $0 == .showingEpisodeSummary }
                .prefix(1).sink { _ in presented.fulfill() }
            let finish = Task { await vm.finishPlayback() }
            await fulfillment(of: [arrived, presented], timeout: 1)
            XCTAssertFalse(vm.shouldDismiss)
            XCTAssertEqual(vm.nextEpisode?.ratingKey, "200")
            XCTAssertNotNil(requests.releaseFirst)
            vm.stopPlayback()
            requests.releaseHeldRequest()
            await finish.value
            await vm.reportFinalProgress(time: 100, duration: 100)
            XCTAssertEqual(requests.events, ["stopped:100", "watched:100"])
            observation.cancel()
        }
    }

    func testCinemaClipHandoffDoesNotSendTimelineForTheClip() async throws {
        let previous = UserDefaults.standard.object(forKey: CinemaExtras.countKey)
        defer { UserDefaults.standard.set(previous, forKey: CinemaExtras.countKey) }
        UserDefaults.standard.set(1, forKey: CinemaExtras.countKey)
        let requests = Requests()
        let vm = try await player(requests)
        var clip = PlexMetadata()
        clip.ratingKey = "22"
        clip.type = "clip"
        let movie = vm.metadata
        vm.plexCinemaExtras = { _, _, _, _, _ in [clip] }
        vm.plexMetadataFetch = { _, _, key in key == "22" ? clip : movie }
        await vm.startPlayback()
        XCTAssertEqual(vm.metadata.ratingKey, "100")
        XCTAssertFalse(vm.isPlayingCinemaExtra)
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 20, duration: 100)
        XCTAssertEqual(requests.events, ["playing:100", "stopped:100"])
        vm.stopPlayback()
    }

    func testCancellingCinemaLookupDoesNotSendMovieTimeline() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: CinemaExtras.preRollsKey)
        defer { defaults.set(previous, forKey: CinemaExtras.preRollsKey) }
        defaults.set(true, forKey: CinemaExtras.preRollsKey)
        let requests = Requests()
        let vm = try await player(requests)
        vm.plexCinemaExtras = { [weak vm] _, _, _, _, _ in
            vm?.stopPlayback()
            return []
        }
        await vm.startPlayback()
        await vm.reportFinalProgress(time: 0, duration: 100)
        XCTAssertTrue(requests.events.isEmpty)
    }

    func testClosingDuringACinemaClipDoesNotStartTheMovieOrReportProgress() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: CinemaExtras.preRollsKey)
        defer { defaults.set(previous, forKey: CinemaExtras.preRollsKey) }
        defaults.set(true, forKey: CinemaExtras.preRollsKey)
        let requests = Requests()
        let vm = try await player(requests)
        let clip = PlexMetadata(ratingKey: "22", type: "clip")
        vm.plexCinemaExtras = { _, _, _, _, _ in [clip] }
        vm.plexMetadataFetch = { _, _, _ in clip }
        vm.playbackRouteStart = { vm, _, _ in vm.updatePlaybackState(.playing) }
        await vm.startPlayback()
        XCTAssertTrue(vm.isPlayingCinemaExtra)
        vm.stopPlayback()
        await vm.finishPlayback()
        await vm.reportFinalProgress(time: 95, duration: 100)
        XCTAssertEqual(vm.metadata.ratingKey, "22")
        XCTAssertTrue(requests.events.isEmpty)
    }
}
