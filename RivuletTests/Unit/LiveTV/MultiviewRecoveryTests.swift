// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class MultiviewRecoveryTests: XCTestCase {
    func test_idleBeforeFirstLoadIsNotRecovered() {
        XCTAssertFalse(MultiStreamViewModel.isUnexpectedIdle(after: .loading))
        XCTAssertFalse(MultiStreamViewModel.isUnexpectedIdle(after: .idle))
    }

    func test_idleDuringPlaybackIsRecovered() {
        XCTAssertTrue(MultiStreamViewModel.isUnexpectedIdle(after: .playing))
        XCTAssertTrue(MultiStreamViewModel.isUnexpectedIdle(after: .buffering))
    }
}
