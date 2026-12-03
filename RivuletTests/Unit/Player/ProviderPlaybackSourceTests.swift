// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ProviderPlaybackSourceTests.swift
//  RivuletTests
//

import SwiftUI
import Testing
import UIKit
import XCTest
@testable import Rivulet

@MainActor
final class ProviderPlaybackSourceTests: XCTestCase {

    private let directURL = URL(string: "http://media.local/Videos/m1/stream?static=true&ApiKey=k")!
    private let hlsURL = URL(string: "http://media.local/videos/m1/master.m3u8?ApiKey=k")!
    private let srtURL = URL(string: "http://media.local/Videos/m1/src/Subtitles/0/0/Stream.srt?ApiKey=k")!
    private let assURL = URL(string: "http://media.local/Videos/m1/src/Subtitles/1/0/Stream.ass?ApiKey=k")!

    private func subtitle(_ id: String, index: Int, codec: String, language: String, title: String,
                          extendedTitle: String? = nil, forced: Bool = false, hearingImpaired: Bool = false,
                          isDefault: Bool = false, external: URL?) -> SubtitleTrack {
        SubtitleTrack(id: id, index: index, codec: codec, language: language, title: title,
                      extendedTitle: extendedTitle, isDefault: isDefault, isForced: forced,
                      isHearingImpaired: hearingImpaired, isEmbedded: external == nil,
                      externalURL: external, isSelected: false)
    }

    private func source(kind: MediaSource.StreamKind, url: URL?) -> MediaSource {
        MediaSource(
            id: "src",
            container: "mkv",
            duration: 100,
            bitrate: nil,
            fileSize: nil,
            fileName: "Heat.mkv",
            videoResolution: "1080",
            videoTracks: [],
            audioTracks: [],
            subtitleTracks: [
                subtitle("10", index: 0, codec: "srt", language: "eng", title: "English",
                         extendedTitle: "English (SRT)", hearingImpaired: true, isDefault: true, external: srtURL),
                subtitle("11", index: 5, codec: "pgssub", language: "eng", title: "English PGS", external: nil),
                subtitle("12", index: 1, codec: "ass", language: "spa", title: "Spanish", forced: true, external: assURL)
            ],
            streamKind: kind,
            streamURL: url
        )
    }

    private func stream(kind: MediaSource.StreamKind = .directPlay, url: URL? = nil) -> StreamInfo {
        StreamInfo(source: source(kind: kind, url: url ?? directURL), playSessionID: "ps1", trackInfoAvailable: true)
    }

    private func playback(provider: StubMediaProvider, stream: StreamInfo) -> ProviderPlayback {
        let item = JellyfinFixtures.mediaItem("m1")
        let detail = MediaItemDetail(
            item: item, tagline: nil, genres: [], studios: [], cast: [], directors: [], writers: [],
            chapters: [], mediaSources: [stream.source], trailerURL: nil, contentRating: nil,
            nextEpisode: nil, collections: []
        )
        return ProviderPlayback(provider: provider, item: item, detail: detail, stream: stream, extras: PlaybackExtras())
    }

    func test_plexSource_isDefault() {
        let metadata = ProviderPlaybackMetadata.make(
            detail: playback(provider: StubMediaProvider(), stream: stream()).detail,
            source: stream().source,
            extras: PlaybackExtras()
        )
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: "http://plex.local:32400", authToken: "t")
        guard case .plex = vm.source else { return XCTFail("expected .plex, got \(vm.source)") }
    }

    func test_initialRoutes_directPlayHasATranscodeFallback() throws {
        let routes = try XCTUnwrap(UniversalPlayerViewModel.initialRoutes(for: stream(kind: .directPlay)))
        guard case .aether(let url, let headers) = routes.primary else {
            return XCTFail("expected aether, got \(routes.primary)")
        }
        XCTAssertEqual(url, directURL)
        XCTAssertNil(headers)
        XCTAssertTrue(routes.hasTranscodeFallback)
    }

    func test_initialRoutes_hlsPlaysOnAVPlayerWithoutFallback() throws {
        let routes = try XCTUnwrap(UniversalPlayerViewModel.initialRoutes(for: stream(kind: .hlsTranscode, url: hlsURL)))
        guard case .hls(let url, let headers) = routes.primary else {
            return XCTFail("expected hls, got \(routes.primary)")
        }
        XCTAssertEqual(url, hlsURL)
        XCTAssertNil(headers)
        XCTAssertFalse(routes.hasTranscodeFallback)
    }

    func test_providerReporting_routesToProviderReporter() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let recorder = RecordingReporter()
        provider.reporter = recorder
        let playback = playback(provider: provider, stream: stream())
        let vm = UniversalPlayerViewModel(providerPlayback: playback, startOffset: nil)
        guard case .provider = vm.source else { return XCTFail("expected .provider") }

        vm.reportPlaybackState(.playing)
        vm.reportPlaybackProgress(time: 30)
        await vm.reportFinalProgress(time: 95, duration: 100)

        XCTAssertEqual(recorder.events, ["start", "progress(30.0)", "stopped(95.0)"])
        XCTAssertEqual(provider.markedPlayed, [playback.item.ref])
    }

    func test_providerSidecars_followTheSourcesExternalTracks() {
        let vm = UniversalPlayerViewModel(
            providerPlayback: playback(provider: StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin), stream: stream()),
            startOffset: nil
        )
        let sidecars = vm.aetherExternalSubtitles()
        XCTAssertEqual(sidecars.map(\.url), [srtURL, assURL])
        XCTAssertEqual(sidecars.map(\.name), ["English (SRT)", "Spanish"])
        XCTAssertEqual(sidecars.map(\.language), ["eng", "spa"])
        XCTAssertEqual(sidecars.map(\.formatHint), ["srt", "ass"])
        XCTAssertEqual(sidecars.map(\.isForced), [false, true])
        XCTAssertEqual(sidecars.map(\.isHearingImpaired), [true, false])
        XCTAssertEqual(sidecars.map(\.isDefault), [true, false])
    }

    func test_providerPlan_directPlayArmsTheTranscodeFallback() async {
        let vm = UniversalPlayerViewModel(
            providerPlayback: playback(provider: StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin), stream: stream()),
            startOffset: nil
        )
        await vm.prepareStreamURL()
        XCTAssertEqual(vm.streamURL, directURL)
        XCTAssertTrue(vm.planHasHLSFallback(vm.playbackPlan))
    }

    func test_providerPlan_hlsStreamHasNoFallback() async {
        let vm = UniversalPlayerViewModel(
            providerPlayback: playback(provider: StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin),
                                       stream: stream(kind: .hlsTranscode, url: hlsURL)),
            startOffset: nil
        )
        await vm.prepareStreamURL()
        XCTAssertEqual(vm.streamURL, hlsURL)
        XCTAssertNotNil(vm.playbackPlan)
        XCTAssertFalse(vm.planHasHLSFallback(vm.playbackPlan))
    }

    func test_transcodeFallback_asksTheProviderAndReportsToTheNewSession() async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let first = RecordingReporter()
        let second = RecordingReporter()
        provider.reporter = first
        provider.transcodeResult = StreamInfo(
            source: source(kind: .hlsTranscode, url: hlsURL), playSessionID: "ps2", trackInfoAvailable: false
        )
        let playback = playback(provider: provider, stream: stream())
        let vm = UniversalPlayerViewModel(providerPlayback: playback, startOffset: nil)

        provider.reporter = second
        let hls = try await vm.switchToProviderTranscode(resumeTime: 42)

        XCTAssertEqual(hls?.url, hlsURL)
        XCTAssertEqual(provider.transcodeRequests.map(\.ref), [playback.item.ref])
        XCTAssertEqual(provider.transcodeRequests.map(\.sourceID), ["src"])
        XCTAssertEqual(provider.transcodeRequests.map(\.startTime), [42])
        XCTAssertEqual(first.events, ["stopped(42.0)"])

        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 50, duration: 100)
        XCTAssertEqual(second.events, ["start", "stopped(50.0)"])
        XCTAssertEqual(first.events, ["stopped(42.0)"])
    }

    func test_variantPick_resolvesPMSAndProviderLines() {
        let pmsBase = URL(string: "http://plex.local:32400/video/:/transcode/universal/start.m3u8?session=s")!
        let pms = "#EXTM3U\n\n#EXT-X-STREAM-INF:BANDWIDTH=1\nsession/abc/base/index.m3u8\n"
        XCTAssertEqual(
            UniversalPlayerViewModel.firstVariantURL(inMaster: pms, baseURL: pmsBase)?.absoluteString,
            "http://plex.local:32400/video/:/transcode/universal/session/abc/base/index.m3u8"
        )

        let jfBase = URL(string: "http://media.local/videos/m1/master.m3u8?ApiKey=z")!
        let jf = "#EXTM3U\n\n#EXT-X-STREAM-INF:BANDWIDTH=1\nmain.m3u8?DeviceId=x&PlaySessionId=y&ApiKey=z\n"
        XCTAssertEqual(
            UniversalPlayerViewModel.firstVariantURL(inMaster: jf, baseURL: jfBase)?.absoluteString,
            "http://media.local/videos/m1/main.m3u8?DeviceId=x&PlaySessionId=y&ApiKey=z"
        )

        XCTAssertNil(UniversalPlayerViewModel.firstVariantURL(inMaster: "#EXTM3U\n\n#EXT-X-STREAM-INF:BANDWIDTH=1\n", baseURL: jfBase))
    }

    func test_markWatchedAtCredits_keepsTheProviderSessionOpen() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let recorder = RecordingReporter()
        provider.reporter = recorder
        let playback = playback(provider: provider, stream: stream())
        let vm = UniversalPlayerViewModel(providerPlayback: playback, startOffset: nil)

        vm.reportPlaybackState(.playing)
        await vm.markCurrentAsWatched()
        await vm.reportFinalProgress(time: 99, duration: 100)

        XCTAssertEqual(recorder.events, ["start", "stopped(99.0)"])
        XCTAssertEqual(provider.markedPlayed.first, playback.item.ref)
    }

    // MARK: - Up Next and autoplay

    private func episode(_ id: String, season: Int, number: Int) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: "jellyfin:srv", itemID: id),
            kind: .episode, title: "Episode \(id)", sortTitle: nil, overview: nil, year: nil, runtime: 1800,
            parentRef: MediaItemRef(providerID: "jellyfin:srv", itemID: "season\(season)"),
            grandparentRef: MediaItemRef(providerID: "jellyfin:srv", itemID: "show"),
            episodeNumber: number, seasonNumber: season, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil
        )
    }

    private func detail(_ item: MediaItem, source: MediaSource) -> MediaItemDetail {
        MediaItemDetail(
            item: item, tagline: nil, genres: [], studios: [], cast: [], directors: [], writers: [],
            chapters: [], mediaSources: [source], trailerURL: nil, contentRating: nil,
            nextEpisode: nil, collections: []
        )
    }

    func test_nextEpisode_withinSeason() {
        let e1 = episode("e1", season: 1, number: 1)
        let e2 = episode("e2", season: 1, number: 2)
        let e3 = episode("e3", season: 1, number: 3)
        let next = EpisodePicker.nextEpisode(after: e1, in: [e3, e1, e2], nextSeasonEpisodes: nil)
        XCTAssertEqual(next?.ref.itemID, "e2")
    }

    func test_nextEpisode_firstOfNextSeason() {
        let e1 = episode("e1", season: 1, number: 1)
        let e2 = episode("e2", season: 1, number: 2)
        let s2e1 = episode("s2e1", season: 2, number: 1)
        let s2e2 = episode("s2e2", season: 2, number: 2)
        let next = EpisodePicker.nextEpisode(after: e2, in: [e1, e2], nextSeasonEpisodes: [s2e2, s2e1])
        XCTAssertEqual(next?.ref.itemID, "s2e1")
    }

    func test_nextEpisode_lastEpisodeOfShow_isNil() {
        let e1 = episode("e1", season: 1, number: 1)
        let e2 = episode("e2", season: 1, number: 2)
        XCTAssertNil(EpisodePicker.nextEpisode(after: e2, in: [e1, e2], nextSeasonEpisodes: nil))
        XCTAssertNil(EpisodePicker.nextEpisode(after: e2, in: [e1, e2], nextSeasonEpisodes: []))
    }

    func test_upNext_nextInTheSeasonFromTheProvider() async {
        let stub = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let e1 = episode("e1", season: 1, number: 1)
        let e2 = episode("e2", season: 1, number: 2)
        stub.childrenByParent["season1"] = [e2, e1]
        let result = await EpisodePicker.upNext(after: e1, provider: stub)
        XCTAssertEqual(result.next?.ref.itemID, "e2")
        XCTAssertEqual(result.season.map(\.ref.itemID), ["e1", "e2"])
    }

    func test_upNext_lastOfASeasonOpensTheNextOne() async {
        let stub = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let e2 = episode("e2", season: 1, number: 2)
        let s1 = episode("season1", season: 1, number: 0)
        let s2 = episode("season2", season: 2, number: 0)
        stub.childrenByParent["season1"] = [e2]
        stub.childrenByParent["show"] = [s2, s1]
        stub.childrenByParent["season2"] = [episode("s2e1", season: 2, number: 1)]
        let result = await EpisodePicker.upNext(after: e2, provider: stub)
        XCTAssertEqual(result.next?.ref.itemID, "s2e1")
    }

    func test_upNext_aMovieHasNone() async {
        let result = await EpisodePicker.upNext(after: JellyfinFixtures.mediaItem("m1"), provider: StubMediaProvider())
        XCTAssertNil(result.next)
        XCTAssertTrue(result.season.isEmpty)
    }

    /// Siri's "next episode" mid-episode: resolves the next episode itself, then plays it.
    func test_skipToNextItem_playsTheNextEpisode() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let e1 = episode("e1", season: 1, number: 1)
        let e2 = episode("e2", season: 1, number: 2)
        provider.childrenByParent["season1"] = [e1, e2]
        let current = ProviderPlayback(provider: provider, item: e1, detail: detail(e1, source: stream().source),
                                       stream: stream(), extras: PlaybackExtras())
        let vm = UniversalPlayerViewModel(providerPlayback: current, startOffset: nil)
        vm.reportPlaybackState(.playing)
        let nextSource = source(kind: .directPlay, url: nil)
        provider.detailResult = detail(e2, source: nextSource)
        provider.streamResult = StreamInfo(source: nextSource, playSessionID: "ps2", trackInfoAvailable: true)
        XCTAssertNil(vm.nextEpisode)
        // Not resolved yet (the `hls` route never resolves early): the command must still be on.
        XCTAssertTrue(vm.hasNextItem)

        await vm.skipToNextItem()
        XCTAssertEqual(vm.metadata.ratingKey, "e2")
        // Skipped before the credits: e1 stays resumable.
        XCTAssertTrue(provider.markedPlayed.isEmpty)
    }

    /// After the credits a skip is the same as Up Next's Play: the episode it leaves is watched.
    func test_skipToNextItem_afterCredits_marksTheEpisodeWatched() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let e1 = episode("e1", season: 1, number: 1)
        let e2 = episode("e2", season: 1, number: 2)
        provider.childrenByParent["season1"] = [e1, e2]
        let current = ProviderPlayback(provider: provider, item: e1, detail: detail(e1, source: stream().source),
                                       stream: stream(), extras: PlaybackExtras())
        let vm = UniversalPlayerViewModel(providerPlayback: current, startOffset: nil)
        vm.reportPlaybackState(.playing)
        let nextSource = source(kind: .directPlay, url: nil)
        provider.detailResult = detail(e2, source: nextSource)
        provider.streamResult = StreamInfo(source: nextSource, playSessionID: "ps2", trackInfoAvailable: true)

        await vm.handlePlaybackEnded()
        vm.cancelCountdown()
        await vm.skipToNextItem()
        XCTAssertEqual(vm.metadata.ratingKey, "e2")
        XCTAssertEqual(provider.markedPlayed.first, e1.ref)
    }

    func test_skipToNextItem_lastEpisode_staysPut() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let e1 = episode("e1", season: 1, number: 1)
        provider.childrenByParent["season1"] = [e1]
        let current = ProviderPlayback(provider: provider, item: e1, detail: detail(e1, source: stream().source),
                                       stream: stream(), extras: PlaybackExtras())
        let vm = UniversalPlayerViewModel(providerPlayback: current, startOffset: nil)
        vm.reportPlaybackState(.playing)

        await vm.skipToNextItem()
        XCTAssertEqual(vm.metadata.ratingKey, "e1")
        XCTAssertFalse(vm.hasNextItem)
    }

    func test_providerAutoplay_swapsSourceAndReporter() async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let first = RecordingReporter()
        let second = RecordingReporter()
        provider.reporter = first
        let e1 = episode("e1", season: 1, number: 1)
        let e2 = episode("e2", season: 1, number: 2)
        provider.childrenByParent["season1"] = [e2, e1]
        let current = ProviderPlayback(provider: provider, item: e1, detail: detail(e1, source: stream().source),
                                       stream: stream(), extras: PlaybackExtras())
        let vm = UniversalPlayerViewModel(providerPlayback: current, startOffset: nil)
        vm.reportPlaybackState(.playing)

        // The next episode's stream has no URL, so its start fails fast
        // instead of opening a connection.
        let nextSource = source(kind: .directPlay, url: nil)
        provider.detailResult = detail(e2, source: nextSource)
        provider.streamResult = StreamInfo(source: nextSource, playSessionID: "ps2", trackInfoAvailable: true)
        provider.reporter = second

        let fetched = await vm.fetchNextEpisode()
        let next = try XCTUnwrap(fetched)
        XCTAssertEqual(next.ratingKey, "e2")
        XCTAssertNil(next.Media, "a listing shim carries nothing a Plex request could be built from")
        await vm.playEpisode(next)

        guard case .provider(let playing) = vm.source else { return XCTFail("expected .provider") }
        XCTAssertEqual(playing.item.ref, e2.ref)
        XCTAssertEqual(playing.stream.playSessionID, "ps2")
        XCTAssertEqual(vm.metadata.ratingKey, "e2")
        XCTAssertEqual(first.events, ["start", "stopped(0.0)"])
        XCTAssertEqual(provider.markedPlayed.first, e1.ref)
        XCTAssertFalse(provider.markedPlayed.contains(e2.ref))
        XCTAssertNil(vm.streamURL)

        // The new episode reports to its own session only.
        let secondBefore = second.events
        vm.reportPlaybackState(.playing)
        await vm.reportFinalProgress(time: 10, duration: 100)
        XCTAssertEqual(second.events, secondBefore + ["start", "stopped(10.0)"])
        XCTAssertEqual(first.events, ["start", "stopped(0.0)"])
    }

    /// The current episode e1 is playing; the stub answers `children` with
    /// `seasonEpisodes` and the next stream (no URL, so its start fails fast).
    private func autoplayVM(_ provider: StubMediaProvider, seasonEpisodes: [MediaItem]) -> UniversalPlayerViewModel {
        provider.childrenByParent["season1"] = seasonEpisodes
        let e1 = episode("e1", season: 1, number: 1)
        let current = ProviderPlayback(provider: provider, item: e1, detail: detail(e1, source: stream().source),
                                       stream: stream(), extras: PlaybackExtras())
        let vm = UniversalPlayerViewModel(providerPlayback: current, startOffset: nil)
        vm.reportPlaybackState(.playing)
        let nextSource = source(kind: .directPlay, url: nil)
        provider.streamResult = StreamInfo(source: nextSource, playSessionID: "ps2", trackInfoAvailable: true)
        return vm
    }

    func test_providerAutoplay_upNextRowPlaysThatEpisode() async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let e3 = episode("e3", season: 1, number: 3)
        let vm = autoplayVM(provider, seasonEpisodes: [episode("e1", season: 1, number: 1),
                                                      episode("e2", season: 1, number: 2), e3])
        provider.detailResult = detail(e3, source: source(kind: .directPlay, url: nil))

        await vm.loadUpNextEpisodes()
        XCTAssertEqual(vm.upNextEpisodes.map(\.ratingKey), ["e1", "e2", "e3"])
        let row = try XCTUnwrap(vm.upNextEpisodes.last)
        await vm.playEpisode(row)

        guard case .provider(let playing) = vm.source else { return XCTFail("expected .provider") }
        XCTAssertEqual(playing.item.ref, e3.ref)
        XCTAssertEqual(vm.metadata.ratingKey, "e3")
        XCTAssertTrue(provider.playbackCalls.contains("detail(e3)"))
    }

    func test_providerAutoplay_failedPrepareKeepsTheCurrentEpisode() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let first = RecordingReporter()
        provider.reporter = first
        let vm = autoplayVM(provider, seasonEpisodes: [episode("e1", season: 1, number: 1),
                                                      episode("e2", season: 1, number: 2)])
        // No detailResult: the detail fetch throws.

        guard let next = await vm.fetchNextEpisode() else { return XCTFail("expected a next episode") }
        await vm.playEpisode(next)

        guard case .provider(let playing) = vm.source else { return XCTFail("expected .provider") }
        XCTAssertEqual(playing.item.ref.itemID, "e1")
        XCTAssertEqual(vm.metadata.ratingKey, "e1")
        XCTAssertEqual(first.events, ["start"])
        XCTAssertTrue(provider.markedPlayed.isEmpty)
        XCTAssertEqual(vm.nextEpisodeError, "Couldn't load the next episode.")
        XCTAssertTrue(vm.isCountdownPaused)
    }

    func test_providerUpNext_leavesSpecialsOutOfTheSeason() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let vm = autoplayVM(provider, seasonEpisodes: [
            episode("e1", season: 1, number: 1),
            episode("sp", season: 0, number: 2),
            episode("e2", season: 1, number: 3)
        ])

        let next = await vm.fetchNextEpisode()
        XCTAssertEqual(next?.ratingKey, "e2")
        await vm.loadUpNextEpisodes()
        XCTAssertEqual(vm.upNextEpisodes.map(\.ratingKey), ["e1", "e2"])
    }

    // MARK: - Entry points

    func test_isPlex() {
        XCTAssertTrue(MediaItemRef(providerID: "plex:abc", itemID: "1").isPlex)
        XCTAssertFalse(MediaItemRef(providerID: "jellyfin:srv", itemID: "x").isPlex)
        XCTAssertFalse(MediaItemRef(providerID: "tmdb", itemID: "1").isPlex)
    }

    func test_prepare_fetchesDetailStreamAndExtras() async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let expected = playback(provider: provider, stream: stream())
        let marker = PlaybackMarker(kind: .intro, start: 5, end: 30)
        provider.detailResult = expected.detail
        provider.streamResult = expected.stream
        provider.extrasResult = PlaybackExtras(markers: [marker])

        let prepared = try await ProviderPlayback.prepare(item: expected.item, provider: provider, quality: .original)

        XCTAssertEqual(Set(provider.playbackCalls), ["detail(m1)", "stream(m1,nil)", "extras(m1,src)"])
        XCTAssertEqual(provider.playbackCalls.count, 3)
        XCTAssertEqual(prepared.item.ref, expected.item.ref)
        XCTAssertEqual(prepared.detail.item.ref, expected.item.ref)
        XCTAssertEqual(prepared.stream.source.id, "src")
        XCTAssertEqual(prepared.stream.playSessionID, "ps1")
        XCTAssertEqual(prepared.extras.markers, [marker])
        XCTAssertEqual(prepared.provider.id, "jellyfin:srv")
    }

    func test_prepare_throwsTheStreamError() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let item = playback(provider: provider, stream: stream())
        provider.detailResult = item.detail
        do {
            _ = try await ProviderPlayback.prepare(item: item.item, provider: provider, quality: .original)
            XCTFail("expected a throw")
        } catch {
            guard case MediaProviderError.notFound = error else { return XCTFail("got \(error)") }
        }
    }

    func test_providerPlayback_skipsThePlexConnectionGate() {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        XCTAssertTrue(PlayerPresenter.requiresPlexConnection(for: .plex))
        XCTAssertFalse(PlayerPresenter.requiresPlexConnection(
            for: .provider(playback(provider: provider, stream: stream()))))
    }

    /// Another Plex server's item resolves from its own server (#87), so the
    /// selected server being offline must not refuse it.
    func test_plexItemOnAnotherServer_skipsTheSelectedServersGate() {
        XCTAssertTrue(PlayerPresenter.requiresPlexConnection(
            for: .plex, serverURL: "http://main:32400", selectedServerURL: "http://main:32400"))
        XCTAssertFalse(PlayerPresenter.requiresPlexConnection(
            for: .plex, serverURL: "http://office:32400", selectedServerURL: "http://main:32400"))
    }

    func test_plexStartOffset_followsTheResumePolicy() {
        var meta = PlexMetadata(ratingKey: "1", type: "movie", title: "M", duration: 6_000_000)
        meta.viewOffset = 1_200_000
        XCTAssertEqual(ProviderPlayer.plexStartOffset(meta, fromBeginning: false), 1200)
        XCTAssertNil(ProviderPlayer.plexStartOffset(meta, fromBeginning: true))
        meta.viewOffset = 30_000
        XCTAssertNil(ProviderPlayer.plexStartOffset(meta, fromBeginning: false), "under the 2% floor")
    }

    func test_play_ignoresASecondPressWhileOneIsPreparing() {
        XCTAssertTrue(ProviderPlayer.claimStart())
        XCTAssertFalse(ProviderPlayer.claimStart(), "a second press while preparing")
        ProviderPlayer.finishStart()
        XCTAssertTrue(ProviderPlayer.claimStart(), "free again once the first presents or fails")
        ProviderPlayer.finishStart()
        XCTAssertFalse(ProviderPlayer.isStarting)
    }

    func test_startOffset_usesTheServersResumePoint() {
        XCTAssertEqual(ProviderPlayer.startOffset(detailOffset: 754, fromBeginning: false), 754)
        XCTAssertNil(ProviderPlayer.startOffset(detailOffset: 754, fromBeginning: true))
        XCTAssertNil(ProviderPlayer.startOffset(detailOffset: 0, fromBeginning: false))
    }

    func test_playErrorCopy() {
        XCTAssertEqual(ProviderPlayer.errorMessage(for: MediaProviderError.transcodeRequired),
                       "This server can't stream this title to Apple TV.")
        XCTAssertEqual(ProviderPlayer.errorMessage(for: MediaProviderError.unreachable),
                       "Couldn't reach the server.")
        XCTAssertEqual(ProviderPlayer.errorMessage(for: MediaProviderError.unauthorized),
                       "The server didn't accept your sign-in.")
        XCTAssertEqual(ProviderPlayer.errorMessage(for: MediaProviderError.notPlayable),
                       "Something went wrong starting playback.")
        XCTAssertEqual(ProviderPlayer.errorMessage(for: URLError(.badServerResponse)),
                       "Something went wrong starting playback.")
    }

    // MARK: - Artwork, Now Playing, content filter, Insights

    private func art(_ name: String) -> MediaArtwork {
        let url = { (kind: String) in URL(string: "http://media.local/Items/\(name)/Images/\(kind)")! }
        return MediaArtwork(poster: url("Primary"), backdrop: url("Backdrop"), thumbnail: url("Thumb"), logo: url("Logo"))
    }

    private func artPlayback(_ item: MediaItem, provider: StubMediaProvider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)) -> ProviderPlayback {
        let base = playback(provider: provider, stream: stream())
        return ProviderPlayback(provider: provider, item: item, detail: detail(item, source: base.stream.source),
                                stream: base.stream, extras: PlaybackExtras())
    }

    private func artEpisode(own: MediaArtwork, show: MediaArtwork) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: "jellyfin:srv", itemID: "e1"),
            kind: .episode, title: "Pilot", sortTitle: nil, overview: nil, year: nil, runtime: 1800,
            parentRef: MediaItemRef(providerID: "jellyfin:srv", itemID: "season1"),
            grandparentRef: MediaItemRef(providerID: "jellyfin:srv", itemID: "show"),
            episodeNumber: 1, seasonNumber: 1, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: own, parentArtwork: nil, grandparentArtwork: show
        )
    }

    func test_providerMovieArtwork_comesFromTheItem() {
        let movie = JellyfinFixtures.mediaItem("m1")
        let item = MediaItem(
            ref: movie.ref, kind: .movie, title: "Heat", sortTitle: nil, overview: nil, year: 1995, runtime: 100,
            parentRef: nil, grandparentRef: nil, episodeNumber: nil, seasonNumber: nil, childProgress: nil,
            userState: movie.userState, artwork: art("m1"), parentArtwork: nil, grandparentArtwork: nil
        )
        let vm = UniversalPlayerViewModel(providerPlayback: artPlayback(item), startOffset: nil)
        XCTAssertEqual(vm.ambientBackdropURL, art("m1").backdrop)
        XCTAssertEqual(vm.nowPlayingArtworkURL, art("m1").poster)
    }

    func test_providerEpisodeArtwork_fallsBackToTheShow() {
        let own = MediaArtwork(poster: nil, backdrop: nil, thumbnail: art("e1").thumbnail, logo: nil)
        let vm = UniversalPlayerViewModel(providerPlayback: artPlayback(artEpisode(own: own, show: art("show"))),
                                          startOffset: nil)
        XCTAssertEqual(vm.ambientBackdropURL, art("show").backdrop)
        XCTAssertEqual(vm.nowPlayingArtworkURL, art("show").poster)
    }

    func test_providerContentFilterTranscript_isTheEnglishSidecarAsIs() {
        let vm = UniversalPlayerViewModel(
            providerPlayback: playback(provider: StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin), stream: stream()),
            startOffset: nil
        )
        XCTAssertEqual(vm.contentFilterTranscriptURL, srtURL)
    }

    func test_plexArtworkAndTranscript_keepTheServerTokenForm() throws {
        let metadata = try JSONDecoder().decode(PlexMetadata.self, from: Data("""
        {"ratingKey": "1", "type": "movie", "title": "Heat",
         "art": "/library/metadata/1/art/2", "thumb": "/library/metadata/1/thumb/3",
         "Media": [{"id": 1, "Part": [{"id": 1, "key": "/library/parts/1/file.mkv",
           "Stream": [{"id": 7, "streamType": 3, "codec": "srt", "languageCode": "eng",
                       "key": "/library/streams/7"}]}]}]}
        """.utf8))
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: "http://plex:32400", authToken: "tok")
        XCTAssertEqual(vm.ambientBackdropURL?.absoluteString,
                       "http://plex:32400/library/metadata/1/art/2?X-Plex-Token=tok")
        XCTAssertEqual(vm.nowPlayingArtworkURL?.absoluteString,
                       "http://plex:32400/library/metadata/1/thumb/3?X-Plex-Token=tok")
        XCTAssertEqual(vm.contentFilterTranscriptURL?.absoluteString,
                       "http://plex:32400/library/streams/7?encoding=utf-8&X-Plex-Token=tok")
    }

    func test_providerEpisodeInsights_readTheShowsIDsOnce() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let episode = artEpisode(own: art("e1"), show: art("show"))
        var showDetail = detail(JellyfinFixtures.mediaItem("show", kind: .show), source: stream().source)
        showDetail.externalIDs = ["tmdb": "1399", "tvdb": "121361"]
        provider.detailResult = showDetail
        let playback = artPlayback(episode, provider: provider)
        let vm = UniversalPlayerViewModel(providerPlayback: playback, startOffset: nil)

        let first = await vm.providerShowTmdbID(playback)
        let second = await vm.providerShowTmdbID(playback)
        XCTAssertEqual(first, 1399)
        XCTAssertEqual(second, 1399)
        XCTAssertEqual(provider.playbackCalls, ["detail(show)"])
    }

    private func castDetail(_ item: MediaItem, cast: [MediaPerson]) -> MediaItemDetail {
        MediaItemDetail(
            item: item, tagline: nil, genres: [], studios: [], cast: cast, directors: [], writers: [],
            chapters: [], mediaSources: [stream().source], trailerURL: nil, contentRating: nil,
            nextEpisode: nil, collections: []
        )
    }

    private func person(_ name: String) -> MediaPerson {
        MediaPerson(id: name, name: name, role: "Role of \(name)", imageURL: nil, providerID: "jellyfin:srv")
    }

    /// No TMDB id: Insights lists the episode's own cast from the server.
    func test_providerInsightsCast_fallsBackToTheServersCast() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let episode = artEpisode(own: art("e1"), show: art("show"))
        var playback = artPlayback(episode, provider: provider)
        playback.detail = castDetail(episode, cast: [person("Guest")])
        let vm = UniversalPlayerViewModel(providerPlayback: playback, startOffset: nil)

        await vm.loadInsightsCast()
        XCTAssertEqual(vm.insightsCast.map(\.name), ["Guest"])
    }

    /// An episode with no cast of its own takes its show's, from the one series fetch.
    func test_providerInsightsCast_episodeWithoutCast_usesTheShows() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        provider.detailResult = castDetail(JellyfinFixtures.mediaItem("show", kind: .show), cast: [person("Lead")])
        let episode = artEpisode(own: art("e1"), show: art("show"))
        let vm = UniversalPlayerViewModel(providerPlayback: artPlayback(episode, provider: provider), startOffset: nil)

        await vm.loadInsightsCast()
        XCTAssertEqual(vm.insightsCast.map(\.name), ["Lead"])
        XCTAssertEqual(provider.playbackCalls, ["detail(show)"])
    }

    // MARK: - Scrub thumbnails

    func test_scrubThumbnailSource_prefersServerThumbnails() {
        XCTAssertEqual(UniversalPlayerViewModel.scrubThumbnailSource(hasServerThumbnails: true), .server)
        XCTAssertEqual(UniversalPlayerViewModel.scrubThumbnailSource(hasServerThumbnails: false), .engine)
    }

    /// A Plex part keeps its BIF until the server fails to serve one.
    func test_plexPart_usesServerThumbnails() {
        var metadata = PlexMetadata()
        metadata.type = "movie"
        let part = PlexPart(id: 987_654, key: "/library/parts/987654/file.mkv", duration: 1_000,
                            file: nil, size: nil, container: "mkv", Stream: nil)
        metadata.Media = [PlexMedia(
            id: 1, duration: 1_000, bitrate: nil, width: nil, height: nil, aspectRatio: nil,
            audioChannels: nil, audioCodec: nil, videoCodec: nil, videoResolution: nil,
            container: "mkv", videoFrameRate: nil, Part: [part])]
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: "http://plex.local:32400", authToken: "t")
        XCTAssertEqual(vm.currentScrubThumbnailSource, .server)
    }

    func test_providerItem_usesEngineThumbnails() {
        // The provider metadata carries a placeholder Part (id 0); it must never
        // reach PlexThumbnailService as a BIF request.
        let vm = UniversalPlayerViewModel(
            providerPlayback: playback(provider: StubMediaProvider(), stream: stream()), startOffset: nil)
        XCTAssertEqual(vm.currentScrubThumbnailSource, .engine)
        vm.preloadThumbnails()
        XCTAssertNil(vm.preloadedThumbnailPartId)
    }
}

@MainActor
struct ProviderPlayerDeliveryTests {
    @Test
    func stoppingPlaybackClearsActiveShuttleScrubbing() {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let vm = makePlayer(provider)
        vm.scrubInDirection(forward: true)
        #expect(vm.isScrubbing)
        #expect(vm.scrubSpeed == 1)

        vm.stopPlayback()

        #expect(!vm.isScrubbing)
        #expect(vm.scrubSpeed == 0)
    }

    @Test
    func lateFramesCannotReplaceNewerFramesOrSurviveCancellation() async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let older = PlayerResultGate<CGImage?>()
        let cancelled = PlayerResultGate<CGImage?>()
        defer {
            older.resolve(nil)
            cancelled.resolve(nil)
        }
        let oldImage = try #require(still(width: 6))
        let newImage = try #require(still(width: 10))
        provider.scrubPreviewSource = ControlledSeekPreview {
            switch $0 {
            case 1: await older.wait()
            case 2: newImage
            case 3: await cancelled.wait()
            default: nil
            }
        }
        let vm = makePlayer(provider)
        vm.startScrubbing()
        let early = try #require(vm.loadThumbnail(for: 1))
        try await older.waitUntilRequested()
        let latest = try #require(vm.loadThumbnail(for: 2))
        await latest.value
        #expect(vm.scrubThumbnail?.cgImage?.width == newImage.width)
        older.resolve(oldImage)
        await early.value
        #expect(vm.scrubThumbnail?.cgImage?.width == newImage.width)

        let pending = try #require(vm.loadThumbnail(for: 3))
        try await cancelled.waitUntilRequested()
        vm.cancelScrub()
        vm.startScrubbing()
        cancelled.resolve(oldImage)
        await pending.value
        #expect(vm.scrubThumbnail == nil)
    }

    @Test
    func missingEpisodeGenreUsesTheSeriesFromFetchedDetailAndReusesTheRequest() async {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let episodeListing = JellyfinFixtures.mediaItem("e1", kind: .episode)
        let episodeDetail = JellyfinFixtures.mediaItem("e1", kind: .episode, grandparent: "show")
        let show = JellyfinFixtures.mediaItem("show", kind: .show)
        provider.detailResult = detail(show, genres: [" ", " Drama ", "Comedy"])
        let vm = makePlayer(provider, item: episodeListing, detailItem: episodeDetail)

        #expect(vm.infoGenre == nil)
        #expect(await vm.resolvedInfoGenre(for: vm.itemGeneration) == "Drama")
        await vm.loadInsightsCast()
        #expect(provider.playbackCalls == ["detail(show)"])
    }

    @Test(arguments: [false, true])
    func plexInfoAndInsightsShareFullSeriesMetadata(opensInsightsFirst: Bool) async {
        var episode = PlexMetadata(ratingKey: "episode", type: "episode")
        episode.grandparentRatingKey = "show"
        var show = PlexMetadata(ratingKey: "show", type: "show")
        show.Genre = [PlexTag(tag: "Drama")]
        show.Role = [PlexRole(tag: "Series Lead", role: "Detective")]
        let vm = UniversalPlayerViewModel(metadata: episode, serverURL: "http://plex.local", authToken: "t")
        var plainRequests: [String] = []
        var fullRequests: [String] = []
        vm.plexMetadataLookup = { _, _, key in
            plainRequests.append(key)
            return show
        }
        vm.plexMetadataFetch = { _, _, key in
            fullRequests.append(key)
            return key == "show" ? show : episode
        }

        if opensInsightsFirst { await vm.loadInsightsCast() }
        #expect(await vm.resolvedInfoGenre(for: vm.itemGeneration) == "Drama")
        if !opensInsightsFirst { await vm.loadInsightsCast() }

        #expect(vm.insightsCast.map(\.name) == ["Series Lead"])
        #expect(plainRequests.isEmpty)
        #expect(fullRequests.sorted() == ["episode", "show"])
    }

    enum SeriesLoad: CaseIterable {
        case genre, cast, trivia
    }

    @Test(arguments: SeriesLoad.allCases)
    func stoppingPlaybackCancelsTheSharedSeriesRequest(_ load: SeriesLoad) async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let gate = PlayerResultGate<Void>()
        let cancellation = PlayerResultGate<Bool>()
        defer { gate.resolve(()) }
        let show = detail(JellyfinFixtures.mediaItem("show", kind: .show), genres: ["Drama"])
        provider.detailResultFor = { _ in
            await gate.wait()
            await cancellation.resolve(Task.isCancelled)
            return show
        }
        let vm = makePlayer(provider, item: episode("e1", number: 1))
        let initialTrivia = try #require(ScrubStatesProbe.fixtureTrivia)
        if load == .trivia { vm.debugSetInsightsTrivia(initialTrivia) }
        let pending = Task {
            switch load {
            case .cast:
                await vm.loadInsightsCast()
            case .genre:
                #expect(await vm.resolvedInfoGenre(for: vm.itemGeneration) == nil)
            case .trivia:
                await vm.loadInsightsTrivia()
            }
        }
        try await gate.waitUntilRequested()

        vm.stopPlayback()
        gate.resolve(())
        await pending.value
        #expect(await cancellation.wait())
        #expect(provider.playbackCalls.filter { $0 == "detail(show)" }.count == 1)
        if load == .trivia { #expect(vm.insightsTrivia?.id == initialTrivia.id) }
    }

    @Test
    func retryingPlaybackKeepsThePendingInsightsCastLookup() async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let gate = PlayerResultGate<MediaItemDetail>()
        let lead = MediaPerson(id: "lead", name: "Series Lead", role: nil, imageURL: nil, providerID: provider.id)
        let show = detail(JellyfinFixtures.mediaItem("show", kind: .show), cast: [lead])
        defer { gate.resolve(show) }
        provider.detailResultFor = { _ in await gate.wait() }
        let vm = makePlayer(provider, item: episode("e1", number: 1))
        let pendingCast = Task { await vm.loadInsightsCast() }
        try await gate.waitUntilRequested()

        await vm.retryPlayback()
        gate.resolve(show)
        await pendingCast.value

        #expect(vm.insightsCast == [lead])
        #expect(provider.playbackCalls.filter { $0 == "detail(show)" } == ["detail(show)"])
        vm.stopPlayback()
    }

    @Test
    func retryAfterPlexTerminationRestoresMissingCastAndPreservesTrivia() async throws {
        let reporter = PlexProgressReporter(countedPlay: { _, _, _ in false }, openSession: { _, _, _, _ in false },
            request: { _, _ in Data(#"{"MediaContainer":{"terminationCode":2006,"terminationText":"Stopped by server"}}"#.utf8) })
        let listing = PlexMetadata(ratingKey: "movie", type: "movie")
        var detail = try JSONDecoder().decode(PlexMetadata.self, from: Data("""
            {"ratingKey":"movie","type":"movie","Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/file.mkv"}]}]}
            """.utf8))
        detail.Role = [PlexRole(tag: "Lead Actor")]
        let gate = PlayerResultGate<PlexMetadata>()
        defer { gate.resolve(detail) }
        let server = PlexServerAddress(address: "http://127.0.0.1:9", token: "t")
        let vm = UniversalPlayerViewModel(metadata: listing, serverURL: server.address, authToken: server.token,
                                          plexProgressReporter: reporter)
        defer { vm.stopPlayback() }
        vm.plexPlaybackRefresh = {}
        vm.plexTranscodeStop = { _, _, _ in }
        vm.playbackRouteStart = { vm, _, _ in vm.updatePlaybackState(.ready) }
        vm.plexMetadataFetch = { _, _, _ in await gate.wait() }
        let trivia = try #require(ScrubStatesProbe.fixtureTrivia)
        vm.debugSetInsightsTrivia(trivia)
        let session = try #require(vm.buildRivuletHLSURL(offset: 0)?.headers["X-Plex-Session-Identifier"])
        await reporter.beginPlaybackSession(ratingKey: "movie", sessionIdentifier: session, server: server)
        let pendingCast = Task { await vm.loadInsightsCast() }
        try await gate.waitUntilRequested()

        vm.reportPlaybackState(.playing)
        try await waitForPlayerCondition { vm.playbackState.isFailed }
        gate.resolve(detail)
        await pendingCast.value
        #expect(vm.insightsCast.isEmpty)

        await vm.retryPlayback()
        try await waitForPlayerCondition { vm.insightsCast.map(\.name) == ["Lead Actor"] }
        #expect(vm.insightsTrivia?.id == trivia.id)
    }

    @Test
    func infoPaneClosesWhenPlaybackAdvancesToAnotherEpisode() async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let current = episode("e1", number: 1)
        let next = episode("e2", number: 2)
        provider.childrenByParent["season"] = [current, next]
        provider.detailResult = detail(next)
        let playable = MediaSource(id: source.id, container: "mkv", duration: 100, bitrate: nil, fileSize: nil,
                                   fileName: nil, videoResolution: nil, videoTracks: [], audioTracks: [], subtitleTracks: [],
                                   streamKind: .directPlay, streamURL: URL(fileURLWithPath: "/episode.mkv"))
        provider.streamResult = StreamInfo(source: playable, playSessionID: nil, trackInfoAvailable: true)
        let vm = makePlayer(provider, item: current)
        defer { vm.stopPlayback() }
        vm.playbackRouteStart = { vm, _, _ in vm.updatePlaybackState(.playing) }
        let controller = PlayerContainerViewController(rootView: Color.black, viewModel: vm,
                                                       inputCoordinator: PlaybackInputCoordinator())
        controller.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        controller.view.layoutIfNeeded()
        let rail = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailView }.first)
        rail.alpha = 1
        rail.infoButton.onPress?()
        let panel = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailPanelView }.last)
        try #require(panel.isUserInteractionEnabled)

        await vm.loadUpNextEpisodes()
        await vm.playEpisode(ProviderPlaybackMetadata.listing(item: next))

        try #require(vm.metadata.ratingKey == "e2")
        try #require(vm.playbackState == .playing)
        try await waitForPlayerCondition { panel.superview == nil }
    }

    enum SubtitleSearchNavigation: CaseIterable {
        case stayOnMenu, closeMenu, changeEpisode, openStyle, returnFromStyle
    }

    @Test(arguments: SubtitleSearchNavigation.allCases)
    func subtitleSearchRespectsMenuNavigation(_ navigation: SubtitleSearchNavigation) async throws {
        let provider = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
        let gate = PlayerResultGate<[SubtitleSearchResult]>()
        defer { gate.resolve([]) }
        provider.subtitleSearchHandler = { _, _ in await gate.wait() }
        let current = episode("e1", number: 1)
        let vm = makePlayer(provider, item: current)
        await vm.refreshSubtitleSearchAvailability()
        let controller = PlayerContainerViewController(rootView: Color.black, viewModel: vm,
                                                       inputCoordinator: PlaybackInputCoordinator())
        controller.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        controller.view.layoutIfNeeded()
        let rail = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailView }.first)
        rail.alpha = 1
        rail.subtitlesButton.onPress?()
        let panel = try #require(controller.view.subviews.compactMap { $0 as? PlayerRailPanelView }.last)
        let searchTitle = String(localized: "Search for Subtitles")
        let row = try #require(rows(in: panel).first { $0.row.title == searchTitle })
        let pending = try #require(controller.searchSubtitles(from: row))
        try await gate.waitUntilRequested()
        #expect(controller.searchSubtitles(from: row) == nil)

        switch navigation {
        case .stayOnMenu:
            break
        case .changeEpisode:
            let previousGeneration = vm.itemGeneration
            let next = episode("e2", number: 2)
            provider.childrenByParent["season"] = [current, next]
            provider.detailResult = detail(next, genres: ["Drama"])
            provider.streamResult = StreamInfo(source: source, playSessionID: nil, trackInfoAvailable: true)
            await vm.loadUpNextEpisodes()
            await vm.playEpisode(ProviderPlaybackMetadata.listing(item: next))
            try #require(vm.metadata.ratingKey == "e2")
            #expect(await vm.resolvedInfoGenre(for: vm.itemGeneration) == "Drama")
            #expect(await vm.resolvedInfoGenre(for: previousGeneration) == nil)
        case .closeMenu:
            panel.dismissPanel()
            #expect(row.row.title == searchTitle)
        case .openStyle, .returnFromStyle:
            let style = try #require(rows(in: panel).first { $0.row.title == String(localized: "Style") })
            let openStyle = try #require(style.onTap)
            openStyle()
            try #require(row.isDescendant(of: panel) == false)
            if navigation == .returnFromStyle {
                try #require(panel.contentHandlesMenuPress())
            }
        }

        let result = SubtitleSearchResult(id: "result", title: "Subtitle result", language: nil, format: nil,
                                          isHearingImpaired: false, isForced: false)
        if navigation == .returnFromStyle {
            let retryRow = try #require(rows(in: panel).first { $0.row.title == searchTitle })
            let retryGate = PlayerResultGate<[SubtitleSearchResult]>()
            defer { retryGate.resolve([]) }
            provider.subtitleSearchHandler = { _, _ in await retryGate.wait() }
            let retry = try #require(controller.searchSubtitles(from: retryRow))
            try await retryGate.waitUntilRequested()
            gate.resolve([result])
            await pending.value
            #expect(pending.isCancelled)
            #expect(!rows(in: controller.view).contains { $0.row.title == result.displayTitle })
            #expect(controller.searchSubtitles(from: retryRow) == nil)
            retryGate.resolve([])
            await retry.value
            #expect(rows(in: controller.view).contains { $0.row.title == String(localized: "No Subtitles Found") })
            return
        }
        gate.resolve([result])
        await pending.value
        #expect(row.row.title == searchTitle)
        #expect(rows(in: controller.view).contains { $0.row.title == result.displayTitle } == (navigation == .stayOnMenu))
        if navigation == .openStyle {
            try #require(panel.contentHandlesMenuPress())
            let retryRow = try #require(rows(in: panel).first { $0.row.title == searchTitle })
            provider.subtitleSearchHandler = { _, _ in [] }
            let retry = try #require(controller.searchSubtitles(from: retryRow))
            await retry.value
            #expect(rows(in: controller.view).contains { $0.row.title == String(localized: "No Subtitles Found") })
        }
    }

    private func rows(in view: UIView) -> [CardTrackRowButton] {
        if let row = view as? CardTrackRowButton { return [row] }
        return view.subviews.flatMap(rows)
    }

    private func episode(_ id: String, number: Int) -> MediaItem {
        MediaItem(ref: MediaItemRef(providerID: "jellyfin:srv", itemID: id), kind: .episode, title: id,
                  sortTitle: nil, overview: nil, year: nil, runtime: 100,
                  parentRef: MediaItemRef(providerID: "jellyfin:srv", itemID: "season"),
                  grandparentRef: MediaItemRef(providerID: "jellyfin:srv", itemID: "show"),
                  episodeNumber: number, seasonNumber: 1, childProgress: nil,
                  userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
                  artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
                  parentArtwork: nil, grandparentArtwork: nil)
    }

    private let source = MediaSource(id: "version", container: "mkv", duration: 100, bitrate: nil, fileSize: nil,
                                     fileName: nil, videoResolution: nil, videoTracks: [], audioTracks: [],
                                     subtitleTracks: [], streamKind: .directPlay, streamURL: nil)

    private func makePlayer(_ provider: StubMediaProvider, item: MediaItem = JellyfinFixtures.mediaItem("m1"),
                            detailItem: MediaItem? = nil) -> UniversalPlayerViewModel {
        let stream = StreamInfo(source: source, playSessionID: nil, trackInfoAvailable: true)
        let playback = ProviderPlayback(provider: provider, item: item, detail: detail(detailItem ?? item), stream: stream,
                                        extras: PlaybackExtras())
        return UniversalPlayerViewModel(providerPlayback: playback, startOffset: nil)
    }

    private func detail(_ item: MediaItem, genres: [String] = [], cast: [MediaPerson] = []) -> MediaItemDetail {
        MediaItemDetail(
            item: item, tagline: nil, genres: genres, studios: [], cast: cast, directors: [], writers: [],
            chapters: [], mediaSources: [source], trailerURL: nil, contentRating: nil, nextEpisode: nil, collections: [])
    }

    private func still(width: Int) -> CGImage? {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: 4)).image { _ in }.cgImage
    }
}

private nonisolated struct ControlledSeekPreview: ScrubPreviewSource {
    let load: @Sendable (TimeInterval) async -> CGImage?
    func image(at seconds: Double) async -> CGImage? { await load(seconds) }
}

@MainActor
private final class PlayerResultGate<Value: Sendable> {
    private var result: Value?
    private var continuation: CheckedContinuation<Value, Never>?

    func wait() async -> Value {
        if let result { return result }
        return await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilRequested(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitForPlayerCondition(sourceLocation: sourceLocation) { continuation != nil }
    }

    func resolve(_ value: Value) {
        guard result == nil else { return }
        result = .some(value)
        continuation?.resume(returning: value)
        continuation = nil
    }
}
