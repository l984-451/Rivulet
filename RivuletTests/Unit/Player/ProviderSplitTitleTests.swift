// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ProviderSplitTitleTests.swift
//  RivuletTests
//
//  A Jellyfin or Emby title split into pt1/pt2 plays as one stack (#789).
//

import XCTest
@testable import Rivulet

@MainActor
final class ProviderSplitTitleTests: XCTestCase {

    private func source(id: String, url: String, duration: TimeInterval = 20) -> MediaSource {
        MediaSource(id: id, container: "mp4", duration: duration, bitrate: nil, fileSize: nil, fileName: nil,
                    videoResolution: "720", videoTracks: [], audioTracks: [], subtitleTracks: [],
                    streamKind: .directPlay, streamURL: URL(string: url))
    }

    private func provider(parts: Int, viewOffset: TimeInterval = 0) -> StubMediaProvider {
        let stub = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        var item = JellyfinFixtures.mediaItem("m1")
        item.userState.viewOffset = viewOffset
        var detail = MediaItemDetail(
            item: item, tagline: nil, genres: [], studios: [], cast: [], directors: [], writers: [], chapters: [],
            mediaSources: [source(id: "s1", url: "http://s/1")], trailerURL: nil, contentRating: nil,
            nextEpisode: nil, collections: [])
        detail.partCount = parts
        stub.detailResult = detail
        stub.streamResult = StreamInfo(source: source(id: "s1", url: "http://s/1"), playSessionID: "ps", trackInfoAvailable: true)
        stub.partRefs = parts > 1 ? (2...parts).map { MediaItemRef(providerID: stub.id, itemID: "m\($0)") } : []
        stub.reporter = RecordingReporter()
        return stub
    }

    func test_twoParts_playOneTimelineAndScaleReports() async throws {
        let stub = provider(parts: 2, viewOffset: 5)
        let playback = try await ProviderPlayback.prepare(item: JellyfinFixtures.mediaItem("m1"), provider: stub)
        let stack = try XCTUnwrap(playback.stack)
        XCTAssertEqual(stack.duration, 40)
        XCTAssertEqual(stack.starts, [0, 20])
        XCTAssertEqual(playback.stream.source.duration, 40)
        XCTAssertEqual(playback.detail.item.runtime, 40)
        XCTAssertEqual(playback.detail.item.userState.viewOffset, 5, "early in the first file the server's time is the title's")
        XCTAssertEqual(playback.quality.plan, .original)

        let reporter = try XCTUnwrap(stub.reporter as? RecordingReporter)
        await playback.progressReporter().progress(position: 12)
        await playback.progressReporter().progress(position: 36)
        XCTAssertEqual(reporter.events, ["progress(12.0)", "progress(18.0)"], "90% of the title is 90% of the first file")
    }

    /// Two one-hour parts: what other apps read, and what comes back.
    func test_clock_isTrueEarly_andNeverLosesAPlace() {
        let clock = SplitTitleClock(first: 3600, total: 7200)
        XCTAssertEqual(clock.serverTime(1800), 1800, "other apps agree through 80% of part one")
        XCTAssertEqual(clock.titleTime(1800), 1800)
        XCTAssertEqual(clock.serverTime(7200 * 0.9), 3240, accuracy: 0.001)
        XCTAssertLessThan(clock.serverTime(7200 * 0.89), 3240, "not played before the title's own 90%")
        XCTAssertEqual(clock.serverTime(9000), 3600)
        XCTAssertEqual(clock.titleTime(0), 0)
        var last = -1.0
        for time in stride(from: 0.0, through: 7200, by: 37) {
            let server = clock.serverTime(time)
            XCTAssertGreaterThan(server, last)
            XCTAssertEqual(clock.titleTime(server), time, accuracy: 0.001)
            last = server
        }
    }

    func test_explicitServerOffset_becomesTitleTime() async throws {
        let playback = try await ProviderPlayback.prepare(
            item: JellyfinFixtures.mediaItem("m1"), provider: provider(parts: 2), explicitStartOffset: 18)
        XCTAssertEqual(playback.titleTime(18), 36, accuracy: 0.001)
        let single = try await ProviderPlayback.prepare(item: JellyfinFixtures.mediaItem("m1"), provider: provider(parts: 1))
        XCTAssertEqual(single.titleTime(18), 18)
    }

    /// The request iOS and Mac play: every file, resumed on the title's timeline.
    func test_backendRequest_carriesEveryPart() async throws {
        let backend = ProviderBackend(provider: provider(parts: 2, viewOffset: 17))
        let request = try await backend.firstPlayback(of: JellyfinFixtures.mediaItem("m1"), fromBeginning: false)
        XCTAssertTrue(request.isStacked)
        XCTAssertEqual(request.stackedParts?.files.count, 2)
        XCTAssertEqual(try XCTUnwrap(request.startTime), 26, accuracy: 0.001)
        let told = try await backend.firstPlayback(of: JellyfinFixtures.mediaItem("m1"), fromBeginning: true,
                                                   startOffset: 17, startIsTitleTime: true)
        XCTAssertEqual(told.startTime, 17, "a Watch Together position is already title time")
    }

    /// The first file's credits would offer Up Next halfway through.
    func test_firstFilesCredits_areDropped() async throws {
        let playback = try await ProviderPlayback.prepare(item: JellyfinFixtures.mediaItem("m1"), provider: provider(parts: 2))
        let markers = [PlaybackMarker(kind: .intro, start: 1, end: 2), PlaybackMarker(kind: .credits, start: 18, end: 20)]
        XCTAssertEqual(playback.playable(PlaybackExtras(markers: markers)).markers.map(\.kind), [.intro])
        let single = try await ProviderPlayback.prepare(item: JellyfinFixtures.mediaItem("m1"), provider: provider(parts: 1))
        XCTAssertEqual(single.playable(PlaybackExtras(markers: markers)).markers.count, 2)
    }

    func test_oneFile_isNotStacked() async throws {
        let stub = provider(parts: 1)
        let playback = try await ProviderPlayback.prepare(item: JellyfinFixtures.mediaItem("m1"), provider: stub)
        XCTAssertNil(playback.stack)
        XCTAssertEqual(playback.stream.source.duration, 20)
    }
}
