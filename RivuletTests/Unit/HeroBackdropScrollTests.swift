// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class HeroBackdropScrollTests: XCTestCase {
    private let height: CGFloat = 1080, shelfTop: CGFloat = 920

    func test_rest_noLiftFullShowcase() {
        let rest = HeroBackdropView.scrollAppearance(0, shelfTop: shelfTop, height: height)
        XCTAssertEqual(rest.lift, 0)
        XCTAssertEqual(rest.showcase, 1)
        XCTAssertEqual(HeroBackdropView.scrollAppearance(-50, shelfTop: shelfTop, height: height).lift, 0)
    }

    /// Apple's catch-up: the backdrop's bottom edge meets the first shelf at
    /// y 338, then both move together.
    func test_backdropBottomMeetsShelf_thenRidesContent() {
        let travel = shelfTop - HeroBackdropView.meetY
        let rest = HeroBackdropView.scrollAppearance(travel, shelfTop: shelfTop, height: height)
        XCTAssertEqual(height - rest.lift, shelfTop - travel)
        XCTAssertEqual(rest.showcase, 0)
        let later = HeroBackdropView.scrollAppearance(travel + 100, shelfTop: shelfTop, height: height)
        XCTAssertEqual(later.lift - rest.lift, 100)
    }
}
