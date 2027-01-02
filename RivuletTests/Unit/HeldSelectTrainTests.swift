// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class HeldSelectTrainTests: XCTestCase {

    /// Short presses `interval` apart; the index of the press that became a hold.
    private func press(_ train: inout HeldSelectTrain, _ type: UIPress.PressType = .select, count: Int,
                       every interval: TimeInterval, from start: TimeInterval) -> Int? {
        var hold: Int?
        for i in 0..<count {
            let now = start + Double(i) * interval
            if train.began(type, at: now) { hold = i }
            train.ended(at: now + 0.04)
        }
        return hold
    }

    /// The Apple remote: no click is ever left waiting, however quick.
    func testClicksOnAnAppleRemoteNeverWait() {
        var train = HeldSelectTrain(remoteRepeats: false)
        for i in 0..<20 {
            XCTAssertFalse(train.began(.select, at: Double(i) * 0.2))
            XCTAssertFalse(train.isUndecided)
            train.ended(at: Double(i) * 0.2 + 0.08)
        }
        XCTAssertFalse(train.remoteRepeats)
    }

    func testHeldArrowTeachesThatTheRemoteRepeats() {
        var train = HeldSelectTrain(remoteRepeats: false)
        XCTAssertNil(press(&train, .downArrow, count: 6, every: 0.11, from: 0))
        XCTAssertTrue(train.remoteRepeats)
        XCTAssertFalse(train.isUndecided)
    }

    /// The hold that teaches stays plain clicks to its end; the next one is a hold.
    func testFirstHeldSelectTeachesAndTheNextIsAHold() {
        var train = HeldSelectTrain(remoteRepeats: false)
        XCTAssertNil(press(&train, count: 12, every: 0.11, from: 0))
        XCTAssertTrue(train.remoteRepeats)
        XCTAssertFalse(train.isUndecided)
        XCTAssertEqual(press(&train, count: 12, every: 0.11, from: 10), 6)
        XCTAssertTrue(train.finish())
        XCTAssertFalse(train.isUndecided)
    }

    func testClickOnARepeatingRemoteEndsAsAClick() {
        var train = HeldSelectTrain(remoteRepeats: true)
        XCTAssertNil(press(&train, count: 1, every: 0.11, from: 0))
        XCTAssertTrue(train.isUndecided)
        XCTAssertFalse(train.finish())
    }

    /// Back on the Apple remote, its first long press ends the waiting.
    func testALongPressClearsTheRepeatingRemote() {
        var train = HeldSelectTrain(remoteRepeats: true)
        _ = train.began(.select, at: 0)
        train.ended(at: 0.4)
        _ = train.finish()
        XCTAssertFalse(train.remoteRepeats)
        _ = train.began(.select, at: 5)
        XCTAssertFalse(train.isUndecided)
    }
}
