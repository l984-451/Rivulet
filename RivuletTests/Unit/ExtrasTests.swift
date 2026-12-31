// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// Uses a made-up sequence; the real ones stay digests.
@MainActor
final class ExtrasTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func watcher() -> SequenceWatcher {
        SequenceWatcher(accepts: [5], sequences: ["aad3fe9045cbf5970f70432a"], prefixes: ["271dc68bf650fd3c2ba3c7cb"])
    }

    func test_digest_isSaltedAndShort() {
        XCTAssertEqual(Extras.digest("t", "x"), "5e295a05d85709d0c353b1ba")
    }

    func test_normalized_keepsLettersAndDigits() {
        XCTAssertEqual(Extras.normalized("  Hello,   World! 2 "), "hello world 2")
        XCTAssertEqual(Extras.normalized("It’s-a ME"), "it s a me")
    }

    func test_watcher_completesOnlyInOrder() {
        let watcher = watcher()
        let inputs: [SequenceWatcher.Input] = [.up, .down, .up, .down, .a]
        XCTAssertEqual(inputs.enumerated().map { watcher.note($1, at: start + Double($0)) }, [false, false, false, false, true])
        // Done once, it starts over.
        XCTAssertFalse(watcher.note(.a, at: start + 5))
    }

    /// A shorter sequence another source enters must not complete one this source cannot.
    func test_watcher_ignoresShorterSequences() {
        let watcher = SequenceWatcher(accepts: [5], sequences: ["aad3fe9045cbf5970f70432a", "271dc68bf650fd3c2ba3c7cb"],
                                      prefixes: [])
        let hits = [SequenceWatcher.Input.up, .down, .up, .down, .a].enumerated().map { watcher.note($1, at: start + Double($0)) }
        XCTAssertEqual(hits, [false, false, false, false, true])
    }

    func test_watcher_aPauseStartsOver() {
        let watcher = watcher()
        _ = [SequenceWatcher.Input.up, .down, .up, .down].enumerated().map { watcher.note($1, at: start + Double($0)) }
        XCTAssertFalse(watcher.note(.a, at: start + 6))
    }

    func test_continues_onlyForAButtonThatCarriesTheSequenceOn() {
        let watcher = watcher()
        XCTAssertFalse(watcher.continues(.a, at: start))
        _ = [SequenceWatcher.Input.up, .down, .up, .down].enumerated().map { watcher.note($1, at: start + Double($0)) }
        XCTAssertTrue(watcher.continues(.a, at: start + 4))
        XCTAssertFalse(watcher.continues(.up, at: start + 4))
        XCTAssertFalse(watcher.continues(.a, at: start + 9))
    }
}
