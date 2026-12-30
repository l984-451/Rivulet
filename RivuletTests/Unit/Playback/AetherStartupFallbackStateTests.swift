// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  AetherStartupFallbackStateTests.swift
//  RivuletTests
//

import Combine
import XCTest
@testable import Rivulet

@MainActor
final class AetherStartupFallbackStateTests: XCTestCase {
    /// A file the player cannot open, with a transcode behind it: the error screen waits for
    /// the transcode to fail too (RIVULET-DQ). Nothing listens on the port, so both do.
    func testStartupFailureShowsOneErrorAfterTheFallback() async throws {
        let metadata = try JSONDecoder().decode(PlexMetadata.self, from: Data("""
            {"ratingKey":"1","type":"movie","title":"Test","duration":100000,
             "Media":[{"id":1,"container":"mp4","videoCodec":"hevc","audioCodec":"eac3",
              "Part":[{"id":1,"key":"/library/parts/1/file.mp4","container":"mp4",
                       "Stream":[{"id":1,"streamType":1,"codec":"hevc"}]}]}]}
            """.utf8))
        let vm = UniversalPlayerViewModel(metadata: metadata, serverURL: "http://127.0.0.1:1", authToken: "test")
        vm.plexMetadataFetch = { _, _, _ in throw URLError(.cannotConnectToHost) }
        vm.plexMetadataLookup = { _, _, _ in throw URLError(.cannotConnectToHost) }
        var failures = 0
        let states = vm.$playbackState.sink { if case .failed = $0 { failures += 1 } }
        defer {
            states.cancel()
            vm.stopPlayback()
        }

        await vm.startPlayback()
        // Let a late engine state arrive.
        try await Task.sleep(for: .seconds(1))

        XCTAssertEqual(failures, 1)
        XCTAssertTrue(vm.playbackState.isFailed)
    }
}
