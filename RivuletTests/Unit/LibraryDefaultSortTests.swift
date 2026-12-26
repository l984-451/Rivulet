// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import Rivulet

/// Default Sort (#736): the order a library opens in until it is sorted by hand.
final class LibraryDefaultSortTests: XCTestCase {
    private let movies = LibrarySortOption.options(for: "movie")
    private let shows = LibrarySortOption.options(for: "show")

    func test_neverChosen_keepsTheAppsDefault() {
        XCTAssertEqual(LibraryDefaultSort.initial(offered: movies, fallback: .addedAtDesc, chosen: nil), .addedAtDesc)
        XCTAssertEqual(LibraryDefaultSort.initial(offered: movies, fallback: .titleAsc, chosen: nil), .titleAsc)
    }

    func test_chosenSort_appliesWhereTheLibraryOffersIt() {
        XCTAssertEqual(LibraryDefaultSort.initial(offered: movies, fallback: .addedAtDesc, chosen: .releaseDateDesc),
                       .releaseDateDesc)
        XCTAssertEqual(LibraryDefaultSort.initial(offered: shows, fallback: .addedAtDesc, chosen: .titleAsc), .titleAsc)
    }

    func test_chosenSortALibraryCannotDo_keepsTheAppsDefault() {
        XCTAssertFalse(shows.contains(.releaseDateDesc))
        XCTAssertEqual(LibraryDefaultSort.initial(offered: shows, fallback: .addedAtDesc, chosen: .releaseDateDesc),
                       .addedAtDesc)
    }

    func test_everyChoiceHasAName() {
        for choice in LibraryDefaultSort.choices { XCTAssertFalse(choice.displayName.isEmpty) }
    }
}
