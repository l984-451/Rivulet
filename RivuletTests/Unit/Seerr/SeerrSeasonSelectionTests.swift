// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class SeerrSeasonSelectionTests: XCTestCase {
    func test_selection_startsAllTicked_andSendsWhatIsTickedInOrder() {
        var selection = SeerrSeasonSelection(selectable: [2, 3, 4])
        XCTAssertEqual(selection.numbers, [2, 3, 4])
        XCTAssertTrue(selection.allChecked)
        selection.toggle(3)
        selection.toggle(9)
        XCTAssertEqual(selection.numbers, [2, 4])
        XCTAssertFalse(selection.allChecked)
        selection.toggleAll()
        XCTAssertEqual(selection.numbers, [2, 3, 4])
        selection.toggleAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertFalse(SeerrSeasonSelection(selectable: []).allChecked)
    }
}
