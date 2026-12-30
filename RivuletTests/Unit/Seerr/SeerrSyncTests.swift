// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class SeerrSyncTests: XCTestCase {
    private let session = SeerrSettings.Draft(address: "https://seerr.test/path",
        session: SeerrSession(cookie: "connect.sid=abc", user: "Ana", userID: 42))
    private let key = SeerrSettings.Draft(address: "seerr.test:5055", apiKey: "admin-secret")

    private func entry(_ draft: SeerrSettings.Draft) throws -> SyncedAccounts.Entry {
        let exported = try XCTUnwrap(draft.syncExport(for: .primary))
        return .init(id: exported.id, kind: exported.kind, identity: exported.identity,
                     updatedAt: Date(), deleted: false, body: exported.body)
    }

    func test_credentialsUseTheAccountVaultOnly() throws {
        XCTAssertFalse(SyncCatalog.isSynced(SeerrProfile.primary.keychainKey))
        XCTAssertTrue(SyncedAccountKind.seerr.updatesInPlace)
        XCTAssertNil(SeerrSettings.Draft(address: key.address).syncExport(for: .primary))
        for draft in [session, key] {
            let record = try entry(draft)
            XCTAssertEqual(record.id, "seerr")
            XCTAssertEqual(record.kind, "seerr")
            XCTAssertFalse(try XCTUnwrap(record.identity).contains("admin-secret"))
            XCTAssertFalse(try XCTUnwrap(record.identity).contains("connect.sid"))
            XCTAssertEqual(SyncBodies.decode(SeerrSettings.Draft.self, record.body), draft)
        }
    }

    func test_sessionAndKeyAreVerifiedBeforeSaving() async throws {
        for draft in [session, key] {
            let store = SeerrSettings.Store(value: nil, write: { _ in true }, remove: { true })
            let result = await SeerrSettings.adopt(try entry(draft), current: { true }, local: { _ in .init() },
                                                   persist: { draft, _ in try store.save(draft) }, client: { base, credential in
                SeerrClient(base: base, credential: credential, transport: { request in
                    XCTAssertEqual(request.url, SeerrSettings.apiBase(from: draft.address)?.appendingPathComponent("auth/me"))
                    XCTAssertEqual(request.httpMethod, "GET")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), draft.session?.cookie)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "X-Api-Key"), draft.session == nil ? draft.apiKey : nil)
                    return (Data(#"{"id":42,"displayName":"Ana"}"#.utf8),
                            HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                })
            })
            XCTAssertEqual(result, .adopted)
            XCTAssertEqual(store.saved, draft)
        }
    }

    func test_rejectedCredentialsAndTransientFailuresNeverPersist() async throws {
        for (status, expected) in [(401, AdoptOutcome.refused), (403, .refused), (503, .unavailable), (200, .refused)] {
            let result = await SeerrSettings.adopt(try entry(session), current: { true }, local: { _ in .init() },
                                                   persist: { _, _ in XCTFail("Unexpected save") }, client: { base, credential in
                SeerrClient(base: base, credential: credential, transport: { request in
                    (Data(#"{"id":99}"#.utf8),
                     HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
                })
            })
            XCTAssertEqual(result, expected)
        }
    }

    func test_signInOrAccountChangeDuringValidationWins() async throws {
        let remote = try entry(session)
        let existing = await SeerrSettings.adopt(remote, current: { true }, local: { _ in key },
                                                 persist: { _, _ in XCTFail("Overwrote sign-in") })
        XCTAssertEqual(existing, .refused)
        var checks = 0
        let changed = await SeerrSettings.adopt(remote, current: {
            checks += 1
            return checks == 1
        }, local: { _ in .init() }, persist: { _, _ in XCTFail("Applied a stale credential") }, client: { base, credential in
            SeerrClient(base: base, credential: credential, transport: { request in
                (Data(#"{"id":42}"#.utf8),
                 HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
        })
        XCTAssertEqual(changed, .unavailable)
        XCTAssertEqual(checks, 2)
    }

    func test_differentAccountIsBlockedAndLocalSignOutIsRespected() throws {
        let remote = SyncedAccounts(entries: [try entry(session)])
        let local = SeerrSettings.Draft(address: session.address, apiKey: "admin")
        let plan = AccountSyncPlanner.plan(exports: [try XCTUnwrap(local.syncExport(for: .primary))], handled: ["seerr"],
            updatesInPlace: [], remote: remote, state: .init(), now: Date())
        XCTAssertEqual(plan.blocked, ["seerr"])
        XCTAssertTrue(plan.apply.isEmpty)
        XCTAssertFalse(plan.needsUpload)
        let suppressed = AccountSyncPlanner.plan(exports: [], handled: ["seerr"], updatesInPlace: [],
            remote: remote, state: .init(suppressed: ["seerr"]), now: Date())
        XCTAssertTrue(suppressed.apply.isEmpty)
        XCTAssertFalse(suppressed.needsUpload)
    }

    /// A sign-in renewed on another device replaces the expired one here, and only for the same user.
    func test_renewedSessionOfTheSameUserIsTaken() async throws {
        let old = SeerrSettings.Draft(address: session.address, session: SeerrSession(cookie: "connect.sid=old", user: "Ana", userID: 42))
        let other = SeerrSettings.Draft(address: session.address, session: SeerrSession(cookie: "connect.sid=old", user: "Bo", userID: 7))
        for (local, expected) in [(old, AdoptOutcome.adopted), (other, .refused)] {
            var kept: SeerrSettings.Draft?
            let result = await SeerrSettings.adopt(try entry(session), current: { true }, local: { _ in local },
                                                   persist: { draft, _ in kept = draft }, client: { base, credential in
                SeerrClient(base: base, credential: credential, transport: { request in
                    (Data(#"{"id":42}"#.utf8),
                     HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                })
            })
            XCTAssertEqual(result, expected)
            XCTAssertEqual(kept, expected == .adopted ? session : nil)
        }
        let plan = AccountSyncPlanner.plan(exports: [try XCTUnwrap(old.syncExport(for: .primary))], handled: ["seerr"],
            updatesInPlace: ["seerr"], remote: SyncedAccounts(entries: [try entry(session)]),
            state: .init(ledger: ["seerr": .init(print: SyncedAccounts.bodyPrint(SyncBodies.encode(old)) ?? "", updatedAt: .distantPast)]),
            now: Date())
        XCTAssertEqual(plan.apply.map(\.id), ["seerr"])
    }

    // MARK: - Profiles

    func test_eachProfileHasItsOwnPlace() {
        func current(plex: Int = 0, jellyfin: (String?, String?) = (nil, nil), emby: (String?, String?) = (nil, nil)) -> SeerrProfile {
            SeerrProfile.current(plexOwnerID: plex, jellyfin: jellyfin, emby: emby)
        }
        XCTAssertEqual(current(), .primary)
        XCTAssertEqual(current(jellyfin: ("a", "a"), emby: ("b", "b")), .primary)
        XCTAssertEqual(current(plex: 12, jellyfin: ("c", "a")).name, "plex_12")
        XCTAssertEqual(current(jellyfin: ("c", "a")).name, "jellyfin_c")
        XCTAssertEqual(current(emby: ("c", "b")).name, "emby_c")

        for profile in [SeerrProfile.primary, SeerrProfile(.plex, userID: "12"), SeerrProfile(.jellyfin, userID: "c")] {
            XCTAssertEqual(SeerrProfile(syncID: profile.syncID), profile)
            XCTAssertEqual(SeerrProfile(keychainKey: profile.keychainKey), profile)
        }
        XCTAssertNil(SeerrProfile(syncID: "seerr:"))
        XCTAssertNil(SeerrProfile(syncID: "plex"))
    }

    /// The sign-in follows the profile, and nothing of one shows under another.
    func test_switchingProfilesSwitchesTheSignIn() throws {
        let key = PlexProfileSession.contentUserIDKey
        let before = UserDefaults.standard.object(forKey: key)
        let member = SeerrProfile(.plex, userID: "990637")
        defer {
            try? SeerrSettings.clear(.primary, scope: .syncedRemoval)
            try? SeerrSettings.clear(member, scope: .syncedRemoval)
            UserDefaults.standard.set(before, forKey: key)
        }
        UserDefaults.standard.set(0, forKey: key)
        try SeerrSettings.save(session, fromSync: true)
        XCTAssertEqual(SeerrSettings.saved, session)
        let revision = SeerrSettings.revision

        UserDefaults.standard.set(990637, forKey: key)
        XCTAssertNotEqual(SeerrSettings.revision, revision)
        XCTAssertFalse(SeerrSettings.isConfigured)
        // The household's address is offered, never its credential.
        XCTAssertEqual(SeerrSettings.editing, .init(address: session.address))
        try SeerrSettings.save(self.key, fromSync: true)

        UserDefaults.standard.set(0, forKey: key)
        XCTAssertEqual(SeerrSettings.saved, session)
        XCTAssertEqual(SeerrSettings.saved(member), self.key)
        XCTAssertTrue(SeerrProfile.stored.isSuperset(of: [.primary, member]))
    }

    /// However the media server went, the sign-in it took along is held back from iCloud's copy.
    func test_signOutWithTheMediaServerIsForThisDevice() throws {
        let member = SeerrProfile(.jellyfin, userID: "990637")
        try SeerrSettings.save(key, for: member, fromSync: true)
        SeerrSettings.signedOut(of: .jellyfin)
        XCTAssertNil(SeerrSettings.saved(member).credentials)
        XCTAssertTrue(CloudSync.shared.isSignedOutHere(accountID: member.syncID))
    }

    /// A key Seerr turns down is never saved.
    func test_rejectedKeyIsNotSaved() async throws {
        let before = SeerrSettings.saved
        do {
            _ = try await SeerrSettings.checkAndSave(key) { base, credential in
                SeerrClient(base: base, credential: credential, transport: { request in
                    (Data(#"{"version":"3.5.2"}"#.utf8),
                     HTTPURLResponse(url: request.url!, statusCode: request.url!.lastPathComponent == "status" ? 200 : 403,
                                     httpVersion: nil, headerFields: nil)!)
                })
            }
            XCTFail("Saved a rejected key")
        } catch {
            XCTAssertEqual(error as? SeerrError, .unauthorized)
        }
        XCTAssertEqual(SeerrSettings.saved, before)
    }
}
