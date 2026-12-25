// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//
//  EmbySessionUsersTests.swift
//  RivuletTests
//
//  More users of one Emby server (`EmbySession+Users`). Like EmbySessionTests these write the
//  test host's real Keychain and UserDefaults; a sign-in already on the simulator is set aside
//  in setUp and put back in tearDown.
//

import XCTest
@testable import Rivulet

@MainActor
final class EmbySessionUsersTests: XCTestCase {
    private let server = FakeEmbyServer()
    /// The kid's sign-in: its own fake, since a fake answers a path with the first reply it was given.
    private let kidServer = FakeEmbyServer()
    private let base = URL(string: "http://127.0.0.1:9")!
    private let providerID = "emby:\(EmbyLiveFixtures.serverID)"
    private let kidID = "0000000000000000000000000000000d"
    private let kidToken = "kid-access-token"
    private var existingAccount: Data?
    private var existingSaved: Data?
    private var existingToken: String?
    private let noNetwork: EmbyClient.Transport = { _ in throw URLError(.timedOut) }

    override func setUp() async throws {
        try await super.setUp()
        existingAccount = UserDefaults.standard.data(forKey: EmbySession.accountKey)
        existingSaved = UserDefaults.standard.data(forKey: EmbySession.savedUsersKey)
        existingToken = CredentialRegistry.shared.token(for: .server(providerID: providerID))
        UserDefaults.standard.removeObject(forKey: EmbySession.accountKey)
        UserDefaults.standard.removeObject(forKey: EmbySession.savedUsersKey)
        UserDefaults.standard.removeObject(forKey: EmbySession.vaultUserKey)
        server.respond("/System/Info/Public", body: EmbyLiveFixtures.publicInfo4_10_2)
        server.respond("/Users/AuthenticateByName", method: "POST", body: EmbyLiveFixtures.authenticate4_10_2)
        server.respond("/Users/\(EmbyLiveFixtures.userID)", body: EmbyLiveFixtures.userAdmin4_10_2)
        _ = try await EmbySession.signIn(serverURL: base, username: "bain", password: "pw", transport: server.transport)
    }

    override func tearDown() async throws {
        if EmbySession.account != nil { await EmbySession.signOut(transport: noNetwork) }
        await CredentialRegistry.shared.clearToken(for: .serverUser(providerID: providerID, userID: kidID))
        await CredentialRegistry.shared.clearToken(for: .serverUser(providerID: providerID, userID: EmbyLiveFixtures.userID))
        await CredentialRegistry.shared.clearToken(for: .server(providerID: providerID))
        if let existingToken { try await CredentialRegistry.shared.setToken(existingToken, for: .server(providerID: providerID)) }
        if let existingAccount { UserDefaults.standard.set(existingAccount, forKey: EmbySession.accountKey) }
        if let existingSaved { UserDefaults.standard.set(existingSaved, forKey: EmbySession.savedUsersKey) }
        UserDefaults.standard.removeObject(forKey: EmbySession.vaultUserKey)
        EmbySession.onWillSwitchUser = nil
        MediaProviderRegistry.shared.populateFromCurrentAuth()
        try await super.tearDown()
    }

    /// The kid's AuthenticateByName answer: the fixture with another user id, name and token.
    private func respondWithKid(serverID: String = EmbyLiveFixtures.serverID) {
        let body = EmbyLiveFixtures.authenticate4_10_2
            .replacingOccurrences(of: EmbyLiveFixtures.userID, with: kidID)
            .replacingOccurrences(of: "m-transport-auth-pw", with: "Kid")
            .replacingOccurrences(of: EmbyLiveFixtures.dummyToken, with: kidToken)
            .replacingOccurrences(of: EmbyLiveFixtures.serverID, with: serverID)
        kidServer.respond("/Users/AuthenticateByName", method: "POST", body: body)
    }

    /// The kid's token is still good on the server.
    private func kidIsSignedIn() {
        kidServer.respond("/Users/\(kidID)", body: #"{"Id":"\#(kidID)","Name":"Kid"}"#)
    }

    func test_addUser_keepsTheActiveUser() async throws {
        respondWithKid()
        let kid = try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)

        XCTAssertEqual(EmbySession.account?.userID, EmbyLiveFixtures.userID, "the active user stays")
        XCTAssertEqual(EmbySession.savedUsers.map(\.userID), [kidID])
        XCTAssertEqual(kid.userName, "Kid")
        XCTAssertEqual(EmbySession.users.map(\.userID), [EmbyLiveFixtures.userID, kidID], "active first")
        XCTAssertEqual(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: kidID)), kidToken)
        XCTAssertEqual(CredentialRegistry.shared.token(for: .server(providerID: providerID)), EmbyLiveFixtures.dummyToken)
    }

    func test_switchUser_swapsTheActiveUserAndTokens() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        var willSwitch = 0
        EmbySession.onWillSwitchUser = { willSwitch += 1 }

        let switched = await EmbySession.switchUser(to: kidID, transport: kidServer.transport)

        XCTAssertEqual(switched, .switched)
        XCTAssertEqual(willSwitch, 1)
        XCTAssertEqual(EmbySession.account?.userID, kidID)
        XCTAssertEqual(EmbySession.savedUsers.map(\.userID), [EmbyLiveFixtures.userID])
        XCTAssertEqual(CredentialRegistry.shared.token(for: .server(providerID: providerID)), kidToken)
        XCTAssertEqual(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: EmbyLiveFixtures.userID)),
                       EmbyLiveFixtures.dummyToken)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: kidID)))
        XCTAssertEqual(kidServer.requests.last?.url?.path, "/Users/\(kidID)")
        XCTAssertEqual(kidServer.requests.last?.value(forHTTPHeaderField: "Authorization")?.contains(kidToken), true,
                       "the user's own token is the one tried")
        XCTAssertTrue(kidServer.headerProblems.isEmpty)

        server.respond("/Users/\(EmbyLiveFixtures.userID)", body: EmbyLiveFixtures.userAdmin4_10_2)
        let back = await EmbySession.switchUser(to: EmbyLiveFixtures.userID, transport: server.transport)
        XCTAssertEqual(back, .switched)
        XCTAssertEqual(EmbySession.account?.userID, EmbyLiveFixtures.userID)
        XCTAssertEqual(CredentialRegistry.shared.token(for: .server(providerID: providerID)), EmbyLiveFixtures.dummyToken)
    }

    func test_switchUser_toARevokedUser_changesNothingAndSaysSignInAgain() async throws {
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let revoked = FakeEmbyServer()
        revoked.respond("/Users/\(kidID)", status: 401, body: "")
        var willSwitch = 0
        EmbySession.onWillSwitchUser = { willSwitch += 1 }

        let result = await EmbySession.switchUser(to: kidID, transport: revoked.transport)

        XCTAssertEqual(result, .signInAgain)
        XCTAssertNotNil(result.message(userName: "Kid"))
        XCTAssertEqual(willSwitch, 0)
        XCTAssertEqual(EmbySession.account?.userID, EmbyLiveFixtures.userID)
        XCTAssertEqual(EmbySession.savedUsers.map(\.userID), [kidID])
        XCTAssertEqual(CredentialRegistry.shared.token(for: .server(providerID: providerID)), EmbyLiveFixtures.dummyToken)
        XCTAssertEqual(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: kidID)), kidToken)
    }

    func test_switchUser_withTheServerDown_changesNothing() async throws {
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)

        let result = await EmbySession.switchUser(to: kidID, transport: noNetwork)

        XCTAssertEqual(result, .unreachable)
        XCTAssertEqual(EmbySession.account?.userID, EmbyLiveFixtures.userID)
    }

    func test_switchUser_toTheActiveOrAnUnknownUser_isNotASwitch() async {
        let same = await EmbySession.switchUser(to: EmbyLiveFixtures.userID, transport: noNetwork)
        let unknown = await EmbySession.switchUser(to: "nobody", transport: noNetwork)
        XCTAssertEqual(same, .unchanged)
        XCTAssertEqual(unknown, .failed)
    }

    /// iCloud Sync keeps the user the server was signed in with, wherever a switch has put them.
    func test_switchUser_leavesTheVaultOnTheOriginalUser() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let before = await SyncedAccountKind.emby.export()

        await EmbySession.switchUser(to: kidID, transport: kidServer.transport)
        let after = await SyncedAccountKind.emby.export()

        XCTAssertEqual(EmbySession.account?.userID, kidID)
        XCTAssertEqual(before, after, "the vault entry is byte for byte what it was")
        let body = try XCTUnwrap(SyncBodies.decode(MediaServerSyncBody<EmbySession.Account>.self, after.first?.body))
        XCTAssertEqual(body.account.userID, EmbyLiveFixtures.userID)
        XCTAssertEqual(body.token, EmbyLiveFixtures.dummyToken)
    }

    func test_playbackStartedAsOneUser_keepsThatUsersProviderAfterASwitch() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let started = try XCTUnwrap(EmbySession.storedProvider())

        await EmbySession.switchUser(to: kidID, transport: kidServer.transport)

        XCTAssertEqual(started.accountID, EmbyLiveFixtures.userID)
        XCTAssertEqual(started.client.token, EmbyLiveFixtures.dummyToken)
        XCTAssertEqual(EmbySession.storedProvider()?.accountID, kidID)
    }

    func test_removeUser_forgetsUserAndToken() async throws {
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)

        await EmbySession.removeUser(kidID, transport: noNetwork)

        XCTAssertTrue(EmbySession.savedUsers.isEmpty)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: kidID)))
        XCTAssertEqual(EmbySession.account?.userID, EmbyLiveFixtures.userID)
    }

    func test_signOut_removesEverySavedUser() async throws {
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)

        await EmbySession.signOut(transport: noNetwork)

        XCTAssertNil(EmbySession.account)
        XCTAssertTrue(EmbySession.savedUsers.isEmpty)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: kidID)))
    }

    /// Sessions/Logout goes out in a detached task; give it time to arrive.
    private func logouts(_ fake: FakeEmbyServer) async -> Int {
        try? await Task.sleep(for: .milliseconds(200))
        return fake.requests.filter { $0.url?.path.hasSuffix("Sessions/Logout") == true }.count
    }

    func test_removeUser_withoutRevoke_keepsTheServerSession() async throws {
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let logout = FakeEmbyServer()
        logout.respond("/Sessions/Logout", method: "POST", body: "")

        await EmbySession.removeUser(kidID, revoke: false, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 0)
        XCTAssertTrue(EmbySession.savedUsers.isEmpty)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: kidID)))
    }

    func test_removeUser_endsTheUsersServerSession() async throws {
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let logout = FakeEmbyServer()
        logout.respond("/Sessions/Logout", method: "POST", body: "")

        await EmbySession.removeUser(kidID, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(logout.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains(kidToken), true,
                       "the removed user's own token, never the active one's")
    }

    /// Another device's sign-out: the saved users' own sessions end here; the token iCloud shared does not.
    func test_syncedRemoval_endsSavedUsersSessionsButNotTheSharedOne() async throws {
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let logout = FakeEmbyServer()
        logout.respond("/Sessions/Logout", method: "POST", body: "")

        await EmbySession.signOut(scope: .syncedRemoval, isShared: { _ in true }, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(logout.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains(kidToken), true)
        XCTAssertNil(EmbySession.account)
        XCTAssertTrue(EmbySession.savedUsers.isEmpty)
        XCTAssertNil(UserDefaults.standard.string(forKey: EmbySession.vaultUserKey))
    }

    func test_signOutEverywhere_afterASwitch_endsBothSessions() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        await EmbySession.switchUser(to: kidID, transport: kidServer.transport)
        let logout = FakeEmbyServer()
        logout.respond("/Sessions/Logout", method: "POST", body: "")

        await EmbySession.signOut(scope: .everywhere, isShared: { _ in true }, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 2)
    }

    func test_signOutThisDeviceOnly_afterASwitch_sparesTheSharedTokenAndEndsTheActiveUsers() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        await EmbySession.switchUser(to: kidID, transport: kidServer.transport)
        let logout = FakeEmbyServer()
        logout.respond("/Sessions/Logout", method: "POST", body: "")

        await EmbySession.signOut(scope: .thisDevice, isShared: { _ in true }, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(logout.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains(kidToken), true)
    }

    func test_addingTheActiveUserAgain_endsTheSessionJustOpened() async throws {
        let body = EmbyLiveFixtures.authenticate4_10_2
            .replacingOccurrences(of: EmbyLiveFixtures.dummyToken, with: "tok-new")
        kidServer.respond("/Users/AuthenticateByName", method: "POST", body: body)
        kidServer.respond("/Sessions/Logout", method: "POST", body: "")

        let user = try await EmbySession.addUser(username: "bain", password: "pw", transport: kidServer.transport)

        let sent = await logouts(kidServer)
        XCTAssertEqual(user.userID, EmbyLiveFixtures.userID)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(CredentialRegistry.shared.token(for: .server(providerID: providerID)), EmbyLiveFixtures.dummyToken)
    }

    func test_addingAKeptUserAgain_endsTheSessionTheOldTokenHeld() async throws {
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let second = FakeEmbyServer()
        second.respond("/Users/AuthenticateByName", method: "POST", body: EmbyLiveFixtures.authenticate4_10_2
            .replacingOccurrences(of: EmbyLiveFixtures.userID, with: kidID)
            .replacingOccurrences(of: "m-transport-auth-pw", with: "Kid")
            .replacingOccurrences(of: EmbyLiveFixtures.dummyToken, with: "kid-token-2"))
        second.respond("/Sessions/Logout", method: "POST", body: "")

        try await EmbySession.addUser(username: "kid", password: "", transport: second.transport)

        let sent = await logouts(second)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(second.requests.last?.value(forHTTPHeaderField: "Authorization")?.contains("\(kidToken)\""), true)
        XCTAssertEqual(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: kidID)), "kid-token-2")
    }

    /// The sign-in waits on the network; if the active user changed meanwhile the new token is dropped and ended.
    func test_addUser_whenTheActiveAccountChangedDuringTheSignIn_discardsTheNewSession() async throws {
        respondWithKid()
        kidServer.respond("/Sessions/Logout", method: "POST", body: "")
        let racing: EmbyClient.Transport = { [kidServer] request in
            if request.url?.path.hasSuffix("AuthenticateByName") == true {
                await MainActor.run { UserDefaults.standard.removeObject(forKey: EmbySession.accountKey) }
            }
            return try await kidServer.transport(request)
        }

        do {
            try await EmbySession.addUser(username: "kid", password: "", transport: racing)
            XCTFail("expected a throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        let sent = await logouts(kidServer)
        XCTAssertEqual(sent, 1)
        XCTAssertTrue(EmbySession.savedUsers.isEmpty)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: kidID)))
    }

    func test_addUser_fromAnotherServer_isRefused() async {
        respondWithKid(serverID: "another-server")
        do {
            try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? EmbySignInError, .notEmby)
        }
        XCTAssertTrue(EmbySession.savedUsers.isEmpty)
    }

    func test_addingTheActiveUserAgain_addsNothing() async throws {
        let same = try await EmbySession.addUser(username: "bain", password: "pw", transport: server.transport)
        XCTAssertEqual(same.userID, EmbyLiveFixtures.userID)
        XCTAssertTrue(EmbySession.savedUsers.isEmpty)
    }

    func test_profiles_listBothUsers_activeFirst() async throws {
        XCTAssertFalse(ServerUserProfiles.canSwitch, "one user: nothing to switch to")
        respondWithKid()
        try await EmbySession.addUser(username: "kid", password: "", transport: kidServer.transport)

        let emby = ServerUserProfiles.profiles.filter { $0.kind == .emby }
        XCTAssertTrue(ServerUserProfiles.canSwitch)
        XCTAssertEqual(emby.map(\.userID), [EmbyLiveFixtures.userID, kidID])
        XCTAssertEqual(emby.map(\.isActive), [true, false])
    }
}
