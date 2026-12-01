// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import XCTest
@testable import Rivulet

final class AnswerOrderTests: XCTestCase {
    func test_anOlderQuestionsAnswerDoesNotReplaceANewerOne() {
        var order = AnswerOrder<String>()
        let first = order.ask(), second = order.ask()

        XCTAssertTrue(order.takes(second, for: "a"))
        XCTAssertFalse(order.takes(first, for: "a"))
    }

    func test_anAnswerIsTakenWhileANewerQuestionIsStillOut() {
        var order = AnswerOrder<String>()
        let first = order.ask()
        let second = order.ask()

        XCTAssertTrue(order.takes(first, for: "a"), "the newer question may never be answered")
        XCTAssertTrue(order.takes(second, for: "a"))
    }

    func test_keysAreOrderedApart() {
        var order = AnswerOrder<String>()
        let first = order.ask(), second = order.ask()

        XCTAssertTrue(order.takes(second, for: "a"))
        XCTAssertTrue(order.takes(first, for: "b"))
    }
}
