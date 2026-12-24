// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class ProfilePickerListTests: XCTestCase {
    /// #1014: an unloaded or single-profile Plex Home left a locked picker listing server users, so it was empty.
    func test_withheldPlexContent_neverListsServerUsers() {
        XCTAssertFalse(ProfilePickerOverlay.listsServerUsers(plexHasMultipleProfiles: false, plexNeedsProfile: true))
        XCTAssertFalse(ProfilePickerOverlay.listsServerUsers(plexHasMultipleProfiles: true, plexNeedsProfile: false))
        XCTAssertTrue(ProfilePickerOverlay.listsServerUsers(plexHasMultipleProfiles: false, plexNeedsProfile: false))
    }
}
