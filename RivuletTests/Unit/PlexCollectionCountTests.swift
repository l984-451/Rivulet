// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// Older Plex servers send a collection's `childCount` as a string, which failed the whole page.
final class PlexCollectionCountTests: XCTestCase {
    private func decode(_ fields: String) throws -> PlexMetadata {
        try JSONDecoder().decode(PlexMetadata.self, from: Data(#"{"ratingKey":"1","type":"collection"\#(fields)}"#.utf8))
    }

    func test_childCount_decodesFromStringNumberOrNothing() throws {
        XCTAssertEqual(try decode(#","childCount":"26","minYear":"1963""#).childCount, 26)
        XCTAssertEqual(try decode(#","childCount":26"#).childCount, 26)
        XCTAssertNil(try decode("").childCount)
        XCTAssertNil(try decode(#","childCount":"""#).childCount)
    }

    func test_childCount_survivesTheCache() throws {
        for fields in [#","childCount":"26""#, ""] {
            let item = try decode(fields)
            let restored = try JSONDecoder().decode(PlexMetadata.self, from: JSONEncoder().encode(item))
            XCTAssertEqual(restored.childCount, item.childCount)
        }
    }
}
