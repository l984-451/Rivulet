// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import XCTest
@testable import Rivulet

final class DownloadRecordStatusTests: XCTestCase {
    private func record(_ state: DownloadState, quality: String = "original", expected: Int64? = nil,
                        received: Int64 = 0, label: String? = nil) -> DownloadRecord {
        DownloadRecord(
            providerID: "plex:srv", profileID: "1", itemID: "1", quality: quality, state: state,
            expectedBytes: expected, receivedBytes: received, item: DownloadFixtures.item("1"),
            metadata: PlexMetadata(ratingKey: "1", type: "movie", title: "T"), outputLabel: label)
    }

    func test_progress_isTransferFractionCappedAtOne() {
        XCTAssertEqual(record(.downloading, expected: 200, received: 50).progress, 0.25)
        XCTAssertEqual(record(.downloading, expected: 100, received: 500).progress, 1)
        XCTAssertNil(record(.downloading).progress)
        XCTAssertNil(record(.completed, expected: 100, received: 100).progress)
    }

    func test_progress_conversionIsServerPercent() {
        XCTAssertEqual(record(.preparing(progress: 40)).progress, 0.4)
        XCTAssertEqual(record(.preparing(progress: 140)).progress, 1)
    }

    func test_percentText_roundsDown() {
        XCTAssertEqual(record(.downloading, expected: 1000, received: 999).percentText, "99%")
        XCTAssertNil(record(.waitingForServer).percentText)
    }

    func test_overallFraction_convertedSplitsServerThenTransfer() {
        XCTAssertEqual(record(.preparing(progress: 100), quality: "2000").overallFraction, 0.5)
        XCTAssertEqual(record(.downloading, quality: "2000", expected: 100, received: 50).overallFraction, 0.75)
        XCTAssertEqual(record(.downloading, expected: 100, received: 50).overallFraction, 0.5)
        XCTAssertEqual(record(.completed).overallFraction, 1)
        XCTAssertEqual(record(.waitingForServer).overallFraction, 0)
    }

    func test_statusText_completedListsLabelAndSize() {
        let text = record(.completed, expected: 1_000_000, label: "720p").statusText
        XCTAssertTrue(text.hasPrefix(String(localized: "Downloaded") + " · 720p · "), text)
    }

    func test_statusText_failedCarriesReason() {
        XCTAssertTrue(record(.failed(reason: "No space")).statusText.contains("No space"))
    }
}
