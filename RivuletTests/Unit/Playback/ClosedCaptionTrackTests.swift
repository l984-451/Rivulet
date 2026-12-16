// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ClosedCaptionTrackTests.swift
//  Rivulet
//
//  The synthetic CC row (#969): offered when Plex metadata holds an embedded
//  CC stream the engine has not surfaced yet, and never twice.
//

import XCTest
@testable import Rivulet

final class ClosedCaptionTrackTests: XCTestCase {

    private func stream(_ json: String) throws -> PlexStream {
        try JSONDecoder().decode(PlexStream.self, from: Data(json.utf8))
    }

    /// The #969 case: a DVR recording's embedded CC stream, no engine list yet.
    func testMissingReturnsSyntheticRowWhenEngineHasNotSurfacedCC() throws {
        let plex = [try stream(#"{"streamType": 3, "index": 0, "codec": "eia_608", "displayTitle": "Unknown"}"#)]
        let row = ClosedCaptionTrack.missing(plex: plex, engineSubtitles: [])
        XCTAssertEqual(row?.id, ClosedCaptionTrack.trackID)
        XCTAssertEqual(row?.name, "Closed Captions")
    }

    func testMissingIsNilWhenEngineListsItsOwnSyntheticTrack() throws {
        let plex = [try stream(#"{"streamType": 3, "index": 0, "codec": "eia_608"}"#)]
        XCTAssertNil(ClosedCaptionTrack.missing(plex: plex, engineSubtitles: [(id: ClosedCaptionTrack.trackID, codec: "eia_608")]))
    }

    func testMissingIsNilWhenEngineListsAnyCCCodecTrack() throws {
        let plex = [try stream(#"{"streamType": 3, "index": 0, "codec": "eia_608"}"#)]
        XCTAssertNil(ClosedCaptionTrack.missing(plex: plex, engineSubtitles: [(id: 5, codec: "eia_608")]))
        XCTAssertNil(ClosedCaptionTrack.missing(plex: plex, engineSubtitles: [(id: 6, codec: "CEA708")]))
    }

    func testMissingIsNilWithoutACCStringInMetadata() throws {
        let plex = [try stream(#"{"streamType": 3, "index": 0, "codec": "srt"}"#)]
        XCTAssertNil(ClosedCaptionTrack.missing(plex: plex, engineSubtitles: []))
        XCTAssertNil(ClosedCaptionTrack.missing(plex: [], engineSubtitles: []))
    }

    func testMissingIgnoresNonSubtitleStreamsWithACodec() throws {
        let plex = [try stream(#"{"streamType": 2, "index": 0, "codec": "eia_608"}"#)]
        XCTAssertNil(ClosedCaptionTrack.missing(plex: plex, engineSubtitles: []))
    }
}