// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class KeychainScopeTests: XCTestCase {
    private let key = "keychainScopeTests"
    /// The test host installs the tvOS attribute at launch.
    private var hostAttributes: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        hostAttributes = KeychainHelper.householdAttributes
    }

    override func tearDown() {
        KeychainHelper.householdAttributes = hostAttributes
        KeychainHelper.delete(key)
        super.tearDown()
    }

    /// The test host is tvOS, where the simulator takes the shared store.
    func test_household_movesOwnItemToSharedStore() throws {
        try XCTSkipIf(hostAttributes.isEmpty)
        XCTAssertTrue(KeychainHelper.set("v", forKey: key, scope: .thisUser))
        XCTAssertEqual(KeychainHelper.get(key), "v")
        XCTAssertNil(KeychainHelper.get(key, scope: .thisUser), "moved, so another user's sign-out sticks")
        XCTAssertEqual(KeychainHelper.get(key), "v")
        KeychainHelper.delete(key)
        XCTAssertNil(KeychainHelper.get(key))
    }

    func test_thisUser_neverReadsSharedStore() throws {
        try XCTSkipIf(hostAttributes.isEmpty)
        XCTAssertTrue(KeychainHelper.set("shared", forKey: key))
        XCTAssertNil(KeychainHelper.get(key, scope: .thisUser))
        XCTAssertTrue(KeychainHelper.set("own", forKey: key, scope: .thisUser))
        XCTAssertEqual(KeychainHelper.get(key), "shared")
        XCTAssertEqual(KeychainHelper.get(key, scope: .thisUser), "own")
    }

    func test_household_withoutSharedStore_readsAndWritesOwnPartition() {
        KeychainHelper.householdAttributes = [:]
        XCTAssertTrue(KeychainHelper.set("v", forKey: key, scope: .thisUser))
        XCTAssertEqual(KeychainHelper.get(key, scope: .household), "v")
        KeychainHelper.delete(key)
        XCTAssertNil(KeychainHelper.get(key, scope: .thisUser))
    }

    /// The simulator has no shared store: a household write must still save.
    func test_household_sharedStoreRefused_fallsBackToOwnPartition() {
        KeychainHelper.householdAttributes = ["rivuletTestUnknownAttribute": true]
        XCTAssertTrue(KeychainHelper.set("v", forKey: key))
        XCTAssertEqual(KeychainHelper.get(key), "v")
        KeychainHelper.householdAttributes = [:]
        XCTAssertEqual(KeychainHelper.get(key, scope: .thisUser), "v")
    }
}
