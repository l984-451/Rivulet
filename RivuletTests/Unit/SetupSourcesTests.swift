// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

//
//  SetupSourcesTests.swift
//  RivuletTests
//
//  What counts as connected on the first-run landing, and when the app opens on Live TV
//  (`SetupSources`, shared by tvOS, iOS and Mac).
//

import XCTest
@testable import Rivulet

final class SetupSourcesTests: XCTestCase {

    private func source(_ type: LiveTVSourceType) -> LiveTVDataStore.LiveTVSourceInfo {
        LiveTVDataStore.LiveTVSourceInfo(id: type.rawValue, sourceType: type, displayName: type.rawValue,
                                         channelCount: 0, isConnected: true, lastSync: nil)
    }

    func test_nothingConnected() {
        XCTAssertFalse(SetupSources.hasAnySource(hasMediaServer: false, liveTVSources: []))
        XCTAssertFalse(SetupSources.opensToLiveTV(hasMediaServer: false, liveTVSources: []))
    }

    func test_liveTVAloneOpensOnLiveTV() {
        let sources = [source(.xtream)]
        XCTAssertTrue(SetupSources.hasAnySource(hasMediaServer: false, liveTVSources: sources))
        XCTAssertTrue(SetupSources.opensToLiveTV(hasMediaServer: false, liveTVSources: sources))
    }

    func test_aMediaServerOpensOnHome() {
        XCTAssertTrue(SetupSources.hasAnySource(hasMediaServer: true, liveTVSources: []))
        XCTAssertFalse(SetupSources.opensToLiveTV(hasMediaServer: true, liveTVSources: [source(.dispatcharr)]))
    }

    /// A server's own Live TV leaves with the server: on its own it is not a source.
    func test_aServersLiveTVIsNotASource() {
        let sources = [source(.plex), source(.jellyfin), source(.emby)]
        XCTAssertFalse(SetupSources.hasAnySource(hasMediaServer: false, liveTVSources: sources))
        XCTAssertFalse(SetupSources.opensToLiveTV(hasMediaServer: false, liveTVSources: sources))
        XCTAssertEqual(SetupSources.added(sources + [source(.genericM3U)]).map(\.sourceType), [.genericM3U])
    }
}
