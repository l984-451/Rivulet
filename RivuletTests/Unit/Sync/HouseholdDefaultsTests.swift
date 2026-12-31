// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class HouseholdDefaultsTests: XCTestCase {
    private typealias H = HouseholdDefaults

    func test_launchAction_noSharedWithData_seedsAsExisting() {
        XCTAssertEqual(H.launchAction(hasShared: false, sharedFromExistingInstall: false, hasLocalData: true, joined: false),
                       .seed(fromExistingInstall: true))
        XCTAssertEqual(H.launchAction(hasShared: false, sharedFromExistingInstall: false, hasLocalData: true, joined: true),
                       .seed(fromExistingInstall: false))
    }

    func test_launchAction_noSharedNoData_none() {
        XCTAssertEqual(H.launchAction(hasShared: false, sharedFromExistingInstall: false, hasLocalData: false, joined: false),
                       H.LaunchAction.none)
    }

    func test_launchAction_preUpdateSetupReplacesFreshCopy() {
        XCTAssertEqual(H.launchAction(hasShared: true, sharedFromExistingInstall: false, hasLocalData: true, joined: false),
                       .replace)
    }

    func test_launchAction_existingCopyWins() {
        XCTAssertEqual(H.launchAction(hasShared: true, sharedFromExistingInstall: true, hasLocalData: true, joined: false),
                       .restore)
        XCTAssertEqual(H.launchAction(hasShared: true, sharedFromExistingInstall: false, hasLocalData: true, joined: true),
                       .restore)
        XCTAssertEqual(H.launchAction(hasShared: true, sharedFromExistingInstall: false, hasLocalData: false, joined: false),
                       .restore)
    }

    func test_restore_keepsOwnProfileKeysWhenFollowing() {
        let result = H.restored(local: ["selectedPlexUserId": 2, "a": 1],
                                shared: ["selectedPlexUserId": 1, "plexContentUserID": 1, "a": 9],
                                profilesPerUser: true)
        XCTAssertEqual(result.set as NSDictionary, ["a": 9] as NSDictionary)
        XCTAssertEqual(result.remove, [])
    }

    func test_restore_takesSharedProfileKeysWhenNoOwnProfile() {
        let result = H.restored(local: ["a": 1, "b": 1],
                                shared: ["selectedPlexUserId": 1, "plexContentUserID": 1, "a": 9],
                                profilesPerUser: true)
        XCTAssertEqual(result.set as NSDictionary,
                       ["selectedPlexUserId": 1, "plexContentUserID": 1, "a": 9] as NSDictionary)
        XCTAssertEqual(result.remove, ["b"])
    }

    func test_restore_notFollowing_sharesProfileKeys() {
        let result = H.restored(local: ["selectedPlexUserId": 2], shared: ["selectedPlexUserId": 1], profilesPerUser: false)
        XCTAssertEqual(result.set as NSDictionary, ["selectedPlexUserId": 1] as NSDictionary)
        XCTAssertEqual(result.remove, [])
    }

    func test_restore_neverTouchesThisUserKeys() {
        let result = H.restored(local: ["iCloudSyncEnabled": true, "householdJoined": true],
                                shared: ["iCloudSyncEnabled": false], profilesPerUser: false)
        XCTAssertEqual(result.set as NSDictionary, [:] as NSDictionary)
        XCTAssertEqual(result.remove, [])
    }

    func test_snapshot_dropsThisUserAndSystemKeys() {
        let snapshot = H.snapshot(["iCloudSyncEnabled": true, "AppleLanguages": ["en"], "NSFoo": 1,
                                   "SKTransactionUpdatesLastChecked": 1, "selectedPlexUserId": 1, "a": 1])
        XCTAssertEqual(Set(snapshot.keys), ["selectedPlexUserId", "a"])
    }

    func test_decode_corruptBlob_returnsNil() {
        XCTAssertNil(H.decode("not a plist"))
        XCTAssertNil(H.decode(""))
    }

    func test_encodeDecode_roundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let values: [String: Any] = ["d": date, "data": Data([1, 2, 3]), "list": [1, "two", ["x": 3]], "b": true]
        let blob = try XCTUnwrap(H.encode(values: values, fromExistingInstall: true))
        let decoded = try XCTUnwrap(H.decode(blob))
        XCTAssertTrue(decoded.fromExistingInstall)
        XCTAssertEqual(decoded.values as NSDictionary, values as NSDictionary)
    }

    func test_follows() {
        XCTAssertTrue(H.follows(matchSetting: nil, severalAppleTVUsers: true))
        XCTAssertFalse(H.follows(matchSetting: false, severalAppleTVUsers: true))
        XCTAssertFalse(H.follows(matchSetting: true, severalAppleTVUsers: false))
    }
}
