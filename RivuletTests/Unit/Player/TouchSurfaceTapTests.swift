// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import GameController
import UIKit
import XCTest
@testable import Rivulet

/// A 1st-gen Siri Remote's edge tap arrives as an arrow press; only a click may skip.
final class TouchSurfaceTapTests: XCTestCase {
    private func tap(_ type: UIPress.PressType, down: Bool = false, touchedAgo: CFTimeInterval) -> Bool {
        RemoteInputHandler.touchSurfaceTap(type, clickpadDown: down, touchedAt: 100 - touchedAgo, now: 100)
    }

    func test_anArrowJustAfterATouchIsATap() {
        XCTAssertTrue(tap(.rightArrow, touchedAgo: 0.1))
        XCTAssertTrue(tap(.leftArrow, touchedAgo: 0))
    }

    func test_aRingClickIsNotATap() {
        XCTAssertFalse(tap(.rightArrow, down: true, touchedAgo: 0))
    }

    func test_anArrowWithNoRecentTouchIsAButton() {
        // IR, HDMI-CEC, a keyboard: no touch reported.
        XCTAssertFalse(tap(.rightArrow, touchedAgo: 5))
    }

    func test_onlyTheFirstGenRemoteTapsAsArrows() {
        XCTAssertTrue(RemoteInputHandler.tapsAsArrows(GCProductCategorySiriRemote1stGen))
        XCTAssertFalse(RemoteInputHandler.tapsAsArrows(GCProductCategorySiriRemote2ndGen))
        XCTAssertFalse(RemoteInputHandler.tapsAsArrows(nil))
    }

    func test_upAndDownAreLeftAlone() {
        XCTAssertFalse(tap(.upArrow, touchedAgo: 0))
        XCTAssertFalse(tap(.downArrow, touchedAgo: 0))
    }
}
