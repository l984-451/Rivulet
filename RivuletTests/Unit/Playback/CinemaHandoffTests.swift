// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation
import Testing
@testable import Rivulet

@MainActor
@Suite(.serialized)
struct CinemaHandoffTests {
    private func item(_ key: String, type: String) throws -> PlexMetadata {
        try JSONDecoder().decode(PlexMetadata.self, from: Data("""
        {"ratingKey":"\(key)","type":"\(type)","duration":100000,
         "Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/\(key)/video.mkv"}]}]}
        """.utf8))
    }

    @Test(arguments: [false, true], [false, true])
    func failingSecondClipPreservesTheRemainingCinemaQueue(_ hasThirdClip: Bool, _ skipFirst: Bool) async throws {
        let defaults = UserDefaults.standard
        let controlsKey = UniversalPlayerViewModel.hidePlaybackControlsOnStartKey
        let keys = [CinemaExtras.countKey, CinemaExtras.preRollsKey, StreamingQuality.homeKey,
                    StreamingQuality.awayKey, controlsKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(0, forKey: CinemaExtras.countKey)
        defaults.set(true, forKey: CinemaExtras.preRollsKey)
        defaults.set(true, forKey: controlsKey)
        defaults.set(StreamingQuality.original.rawValue, forKey: StreamingQuality.homeKey)
        defaults.set(StreamingQuality.original.rawValue, forKey: StreamingQuality.awayKey)
        let previousSubtitle = TrackIntentStore.subtitleIntent
        let savedSubtitle = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        TrackIntentStore.subtitleIntent = savedSubtitle
        defer { TrackIntentStore.subtitleIntent = previousSubtitle }

        let movie = try item("100", type: "movie")
        let clips = try (hasThirdClip ? ["22", "23", "24"] : ["22", "23"]).map { try item($0, type: "clip") }
        let reporter = PlexProgressReporter(countedPlay: { _, _, _ in false }, openSession: { _, _, _, _ in false }, request: { _, _ in Data() })
        let vm = UniversalPlayerViewModel(metadata: movie, serverURL: "https://plex.invalid", authToken: "test",
                                          plexProgressReporter: reporter)
        defer { vm.stopPlayback() }
        vm.plexCinemaExtras = { _, _, _, count, includePreRolls in
            #expect(count == 0)
            #expect(includePreRolls)
            return clips
        }
        vm.plexMetadataFetch = { _, _, key in clips.first { $0.ratingKey == key } ?? movie }
        vm.plexMetadataLookup = { _, _, key in clips.first { $0.ratingKey == key } ?? movie }
        vm.plexTranscodeStop = { _, _, _ in }
        vm.plexPlaybackRefresh = {}
        var loaded: [String] = []
        vm.playbackRouteStart = { vm, _, _ in
            let key = try #require(vm.metadata.ratingKey)
            loaded.append(key)
            if key == "23" { throw URLError(.cannotConnectToHost) }
            vm.updatePlaybackState(.playing)
        }

        await vm.startPlayback()
        #expect(loaded == ["22"])
        #expect(!vm.showControls)
        vm.selectSubtitleTrack(id: nil)
        #expect(TrackIntentStore.subtitleIntent == savedSubtitle)
        vm.checkMarkers(at: 0)
        #expect(vm.skipButtonLabel == "Skip Pre-Roll")
        #expect(vm.showSkipButton)
        #expect(vm.skipPillDismissed)
        #expect(!vm.skipPillOwnsFocus)
        if skipFirst {
            vm.showControlsTemporarily()
            await vm.skipActiveMarker()
        } else {
            await vm.finishPlayback()
        }
        if hasThirdClip {
            #expect(loaded == ["22", "23", "24"])
            #expect(vm.metadata.ratingKey == "24")
            await vm.finishPlayback()
        }
        #expect(loaded == (hasThirdClip ? ["22", "23", "24", "100"] : ["22", "23", "100"]))
        #expect(vm.metadata.ratingKey == "100")
        #expect(vm.isPlayingCinemaExtra == false)
        #expect(!vm.showControls)
        #expect(vm.playbackState == .playing)
    }

    /// `slow` never finishes opening until the engine would have dropped it.
    @Test(arguments: ["22", "23"])
    func skipWorksWhileAClipIsStillOpening(_ slow: String) async throws {
        let defaults = UserDefaults.standard
        let keys = [CinemaExtras.countKey, CinemaExtras.preRollsKey, StreamingQuality.homeKey, StreamingQuality.awayKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        defaults.set(0, forKey: CinemaExtras.countKey)
        defaults.set(true, forKey: CinemaExtras.preRollsKey)
        defaults.set(StreamingQuality.original.rawValue, forKey: StreamingQuality.homeKey)
        defaults.set(StreamingQuality.original.rawValue, forKey: StreamingQuality.awayKey)

        let movie = try item("100", type: "movie")
        let clips = try ["22", "23"].map { try item($0, type: "clip") }
        let reporter = PlexProgressReporter(countedPlay: { _, _, _ in false }, openSession: { _, _, _, _ in false }, request: { _, _ in Data() })
        let vm = UniversalPlayerViewModel(metadata: movie, serverURL: "https://plex.invalid", authToken: "test",
                                          plexProgressReporter: reporter)
        defer { vm.stopPlayback() }
        vm.plexCinemaExtras = { _, _, _, _, _ in clips }
        vm.plexMetadataFetch = { _, _, key in clips.first { $0.ratingKey == key } ?? movie }
        vm.plexMetadataLookup = { _, _, key in clips.first { $0.ratingKey == key } ?? movie }
        vm.plexTranscodeStop = { _, _, _ in }
        vm.plexPlaybackRefresh = {}
        let opening = AsyncStream<Void>.makeStream()
        let dropped = AsyncStream<Void>.makeStream()
        var loaded: [String] = []
        vm.playbackRouteStart = { vm, _, _ in
            let key = try #require(vm.metadata.ratingKey)
            loaded.append(key)
            if key == slow {
                opening.continuation.yield(())
                for await _ in dropped.stream { break }
                throw CancellationError()
            }
            vm.updatePlaybackState(.playing)
        }

        let start = Task {
            await vm.startPlayback()
            if slow == "23" { await vm.finishPlayback() }
        }
        for await _ in opening.stream { break }
        #expect(vm.showSkipButton)
        #expect(vm.skipButtonLabel == "Skip Pre-Roll")
        let skip = Task { await vm.skipActiveMarker() }
        await Task.yield()
        dropped.continuation.finish()
        await skip.value
        await start.value
        if slow == "22" {
            #expect(loaded == ["22", "23"])
            await vm.finishPlayback()
        }
        #expect(loaded == ["22", "23", "100"])
        #expect(vm.metadata.ratingKey == "100")
        #expect(!vm.isPlayingCinemaExtra)
        #expect(vm.playbackState == .playing)
    }
}
