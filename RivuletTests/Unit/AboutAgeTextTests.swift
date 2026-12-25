// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// The About age card never makes up "NR": a missing rating reads "Unknown".
final class AboutAgeTextTests: XCTestCase {
    func test_missingRating_readsUnknown() {
        for missing in [nil, "", " ", "N/A", "n/a"] {
            XCTAssertEqual(AboutCollectionCell.ageText(missing), String(localized: "Unknown"), "\(String(describing: missing))")
        }
    }

    func test_serversRating_showsAsSent() {
        for rating in ["PG-13", "FSK 16", "NR", "Not Rated"] {
            XCTAssertEqual(AboutCollectionCell.ageText(rating), rating)
        }
    }

    /// The cards fill the row 2 : 1 : 2, or 2 : 1 without ratings.
    func test_cardsFillTheRow() {
        let all = AboutCollectionCell.cardWidths(rowWidth: 1760, showsRatings: true)
        XCTAssertEqual(all.about, 672)
        XCTAssertEqual(all.advisory, 336)
        XCTAssertEqual(all.ratings, 672)
        XCTAssertEqual(all.about + all.advisory + all.ratings + 2 * MediaRowMetrics.tileGap, 1760)

        let noRatings = AboutCollectionCell.cardWidths(rowWidth: 1760, showsRatings: false)
        XCTAssertEqual(noRatings.about, 2 * noRatings.advisory)
        XCTAssertEqual(noRatings.ratings, 0)
        XCTAssertLessThanOrEqual(noRatings.about + noRatings.advisory + MediaRowMetrics.tileGap, 1760)
    }
}
