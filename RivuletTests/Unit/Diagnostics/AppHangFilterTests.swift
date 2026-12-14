// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class AppHangFilterTests: XCTestCase {
    func test_upperBound() {
        XCTAssertEqual(SentryStartup.appHangUpperBound("App hanging between 63.8 and 64.6 seconds"), 64.6)
        XCTAssertEqual(SentryStartup.appHangUpperBound("App hanging between 3.0 and 3.8 seconds."), 3.8)
        XCTAssertEqual(SentryStartup.appHangUpperBound("App hanging for at least 2000 ms."), 2)
        XCTAssertNil(SentryStartup.appHangUpperBound("The watchdog terminated the app"))
    }
}
