// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class ContentOriginTests: XCTestCase {
    func test_tagsMapToStableOriginsAndMarkers() {
        XCTAssertEqual(ContentOrigin.origin(forTag: "UK"), "GB")
        XCTAssertEqual(ContentOrigin.origin(forTag: "USA"), "US")
        XCTAssertEqual(ContentOrigin.origin(forTag: "FR-4K"), "FR")
        XCTAssertEqual(ContentOrigin.origin(forTag: "MULTI / LINGO"), "MULTI")
        XCTAssertNil(ContentOrigin.origin(forTag: "PPV"))
        XCTAssertEqual(ContentOrigin.marker(forOrigin: "MULTI"), "🌐")
        XCTAssertEqual(ContentOrigin.marker(forOrigin: "AR"), "AR")
    }

    func test_titlesAndBadgesKeepTheOriginReadable() {
        XCTAssertTrue(ContentOrigin.title(forOrigin: "MULTI").contains("🌐"))
        XCTAssertEqual(ContentOrigin.badge(forTag: "FR-4K")?.hasSuffix("4K"), true)
        XCTAssertEqual(ContentOrigin.badge(forTag: "MULTI / LINGO"), "🌐")
        XCTAssertEqual(ContentOrigin.badge(forTag: "PPV"), "PPV")
        XCTAssertNil(ContentOrigin.badge(forTag: nil))
    }
}
