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
        let exported = try XCTUnwrap(draft.syncExport)
        return .init(id: exported.id, kind: exported.kind, identity: exported.identity,
                     updatedAt: Date(), deleted: false, body: exported.body)
    }

    func test_credentialsUseTheAccountVaultOnly() throws {
        XCTAssertFalse(SyncCatalog.isSynced("seerrAPIKey"))
        XCTAssertFalse(SyncCatalog.isSynced("seerrServerURL"))
        XCTAssertFalse(SyncedAccountKind.seerr.updatesInPlace)
        XCTAssertNil(SeerrSettings.Draft(address: key.address).syncExport)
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
            let store = SeerrSettings.Store(value: nil, legacyAddress: nil, write: { _ in true }, remove: { true })
            let result = await SeerrSettings.adopt(try entry(draft), current: { true }, configured: { false },
                                                   persist: store.save, client: { base, credential in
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
            let result = await SeerrSettings.adopt(try entry(session), current: { true }, configured: { false },
                                                   persist: { _ in XCTFail("Unexpected save") }, client: { base, credential in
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
        let existing = await SeerrSettings.adopt(remote, current: { true }, configured: { true },
                                                 persist: { _ in XCTFail("Overwrote sign-in") })
        XCTAssertEqual(existing, .refused)
        var checks = 0
        let changed = await SeerrSettings.adopt(remote, current: {
            checks += 1
            return checks == 1
        }, configured: { false }, persist: { _ in XCTFail("Applied a stale credential") }, client: { base, credential in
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
        let plan = AccountSyncPlanner.plan(exports: [try XCTUnwrap(local.syncExport)], handled: ["seerr"],
            updatesInPlace: [], remote: remote, state: .init(), now: Date())
        XCTAssertEqual(plan.blocked, ["seerr"])
        XCTAssertTrue(plan.apply.isEmpty)
        XCTAssertFalse(plan.needsUpload)
        let suppressed = AccountSyncPlanner.plan(exports: [], handled: ["seerr"], updatesInPlace: [],
            remote: remote, state: .init(suppressed: ["seerr"]), now: Date())
        XCTAssertTrue(suppressed.apply.isEmpty)
        XCTAssertFalse(suppressed.needsUpload)
    }
}
