// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//
//  JellyfinSessionUsersTests.swift
//  RivuletTests
//
//  More users of one Jellyfin server (`JellyfinSession+Users`). Like JellyfinSessionTests these
//  write the test host's real Keychain and UserDefaults; a sign-in already on the simulator is
//  set aside in setUp and put back in tearDown.
//

import XCTest
@testable import Rivulet

@MainActor
final class JellyfinSessionUsersTests: XCTestCase {
    private let server = FakeJellyfinServer()
    /// The kid's sign-in: its own fake, since a fake answers a path with the first reply it was given.
    private let kidServer = FakeJellyfinServer()
    private let base = URL(string: "http://127.0.0.1:9")!
    private let providerID = "jellyfin:users-test"
    private var existingAccount: Data?
    private var existingSaved: Data?
    private let noNetwork: JellyfinClient.Transport = { _ in throw URLError(.timedOut) }

    override func setUp() async throws {
        try await super.setUp()
        existingAccount = UserDefaults.standard.data(forKey: JellyfinSession.accountKey)
        existingSaved = UserDefaults.standard.data(forKey: JellyfinSession.savedUsersKey)
        UserDefaults.standard.removeObject(forKey: JellyfinSession.savedUsersKey)
        UserDefaults.standard.removeObject(forKey: JellyfinSession.vaultUserKey)
        server.respond("/System/Info/Public", body: JellyfinFixtures.publicInfo(id: "users-test"))
        server.respond("/Users/AuthenticateByName",
                       body: #"{"AccessToken":"tok-1","ServerId":"users-test","User":{"Id":"user-1","Name":"bain"}}"#)
        _ = try await JellyfinSession.signIn(serverURL: base, username: "bain", password: "pw", transport: server.transport)
    }

    override func tearDown() async throws {
        if JellyfinSession.account?.providerID == providerID { await JellyfinSession.signOut(transport: noNetwork) }
        await CredentialRegistry.shared.clearToken(for: .server(providerID: providerID))
        for id in ["user-1", "kid-1"] {
            await CredentialRegistry.shared.clearToken(for: .serverUser(providerID: providerID, userID: id))
        }
        if let existingAccount { UserDefaults.standard.set(existingAccount, forKey: JellyfinSession.accountKey) }
        if let existingSaved { UserDefaults.standard.set(existingSaved, forKey: JellyfinSession.savedUsersKey) }
        UserDefaults.standard.removeObject(forKey: JellyfinSession.vaultUserKey)
        JellyfinSession.onWillSwitchUser = nil
        MediaProviderRegistry.shared.populateFromCurrentAuth()
        try await super.tearDown()
    }

    private func respondWithKid(serverID: String = "users-test") {
        kidServer.respond("/Users/AuthenticateByName",
                          body: #"{"AccessToken":"tok-kid","ServerId":"\#(serverID)","User":{"Id":"kid-1","Name":"Kid"}}"#)
    }

    /// The kid's token is still good on the server.
    private func kidIsSignedIn() {
        kidServer.respond("/Users/Me", body: #"{"Id":"kid-1","Name":"Kid"}"#)
    }

    func test_addUser_keepsTheActiveUser() async throws {
        respondWithKid()
        let kid = try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)

        XCTAssertEqual(kid.userName, "Kid")
        XCTAssertEqual(JellyfinSession.account?.userID, "user-1")
        XCTAssertEqual(JellyfinSession.users.map(\.userID), ["user-1", "kid-1"], "active first")
        XCTAssertEqual(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "kid-1")), "tok-kid")
    }

    func test_switchUser_swapsTheActiveUserAndTokens() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        var willSwitch = 0
        JellyfinSession.onWillSwitchUser = { willSwitch += 1 }

        let switched = await JellyfinSession.switchUser(to: "kid-1", transport: kidServer.transport)

        XCTAssertEqual(switched, .switched)
        XCTAssertEqual(willSwitch, 1)
        XCTAssertEqual(JellyfinSession.account?.userID, "kid-1")
        XCTAssertEqual(JellyfinSession.savedUsers.map(\.userID), ["user-1"])
        XCTAssertEqual(CredentialRegistry.shared.token(for: .server(providerID: providerID)), "tok-kid")
        XCTAssertEqual(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "user-1")), "tok-1")
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "kid-1")))
        XCTAssertEqual(kidServer.requests.last?.url?.path.hasSuffix("/Users/Me"), true)
        XCTAssertEqual(kidServer.requests.last?.value(forHTTPHeaderField: "Authorization")?.contains("tok-kid"), true,
                       "the user's own token is the one tried")
    }

    func test_switchUser_toARevokedUser_changesNothingAndSaysSignInAgain() async throws {
        respondWithKid()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let revoked = FakeJellyfinServer()
        revoked.respond("/Users/Me", status: 401)
        var willSwitch = 0
        JellyfinSession.onWillSwitchUser = { willSwitch += 1 }

        let result = await JellyfinSession.switchUser(to: "kid-1", transport: revoked.transport)

        XCTAssertEqual(result, .signInAgain)
        XCTAssertNotNil(result.message(userName: "Kid"))
        XCTAssertEqual(willSwitch, 0)
        XCTAssertEqual(JellyfinSession.account?.userID, "user-1")
        XCTAssertEqual(JellyfinSession.savedUsers.map(\.userID), ["kid-1"])
        XCTAssertEqual(CredentialRegistry.shared.token(for: .server(providerID: providerID)), "tok-1")
        XCTAssertEqual(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "kid-1")), "tok-kid")
    }

    func test_switchUser_withTheServerDown_changesNothing() async throws {
        respondWithKid()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)

        let result = await JellyfinSession.switchUser(to: "kid-1", transport: noNetwork)

        XCTAssertEqual(result, .unreachable)
        XCTAssertEqual(JellyfinSession.account?.userID, "user-1")
    }

    func test_switchUser_toTheActiveOrAnUnknownUser_isNotASwitch() async {
        let same = await JellyfinSession.switchUser(to: "user-1", transport: noNetwork)
        let unknown = await JellyfinSession.switchUser(to: "nobody", transport: noNetwork)
        XCTAssertEqual(same, .unchanged)
        XCTAssertEqual(unknown, .failed)
        XCTAssertNil(same.message(userName: "x"))
    }

    func test_switchUser_clearsTheTitleCopiesCache() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        TitleCopies.Cache.shared.store(TitleCopies.Result(), for: "k")
        XCTAssertNotNil(TitleCopies.Cache.shared.result(for: "k"))

        await JellyfinSession.switchUser(to: "kid-1", transport: kidServer.transport)

        XCTAssertNil(TitleCopies.Cache.shared.result(for: "k"))
    }

    /// iCloud Sync keeps the user the server was signed in with, wherever a switch has put them.
    func test_switchUser_leavesTheVaultOnTheOriginalUser() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let before = await SyncedAccountKind.jellyfin.export()

        await JellyfinSession.switchUser(to: "kid-1", transport: kidServer.transport)
        let after = await SyncedAccountKind.jellyfin.export()

        XCTAssertEqual(JellyfinSession.account?.userID, "kid-1")
        XCTAssertEqual(before, after, "the vault entry is byte for byte what it was")
        let body = try XCTUnwrap(SyncBodies.decode(MediaServerSyncBody<JellyfinSession.Account>.self, after.first?.body))
        XCTAssertEqual(body.account.userID, "user-1")
        XCTAssertEqual(body.token, "tok-1")

        // Removing the original here leaves the vault with nothing from this device.
        await JellyfinSession.removeUser("user-1", isShared: { _ in true }, transport: noNetwork)
        let exports = await SyncedAccountKind.jellyfin.export()
        XCTAssertTrue(exports.isEmpty)
    }

    func test_playbackStartedAsOneUser_keepsThatUsersProviderAfterASwitch() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let started = try XCTUnwrap(JellyfinSession.storedProvider())

        await JellyfinSession.switchUser(to: "kid-1", transport: kidServer.transport)

        XCTAssertEqual(started.accountID, "user-1")
        XCTAssertEqual(started.client.token, "tok-1", "reports from a title started before the switch stay the first user's")
        XCTAssertEqual(JellyfinSession.storedProvider()?.accountID, "kid-1")
    }

    func test_removeUser_forgetsUserAndToken() async throws {
        respondWithKid()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)

        await JellyfinSession.removeUser("kid-1", transport: noNetwork)

        XCTAssertTrue(JellyfinSession.savedUsers.isEmpty)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "kid-1")))
    }

    func test_signOut_removesEverySavedUser() async throws {
        respondWithKid()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)

        await JellyfinSession.signOut(transport: noNetwork)

        XCTAssertNil(JellyfinSession.account)
        XCTAssertTrue(JellyfinSession.savedUsers.isEmpty)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "kid-1")))
    }

    /// Sessions/Logout goes out in a detached task; give it time to arrive.
    private func logouts(_ fake: FakeJellyfinServer) async -> Int {
        try? await Task.sleep(for: .milliseconds(200))
        return fake.requests.filter { $0.url?.path.hasSuffix("Sessions/Logout") == true }.count
    }

    func test_removeUser_endsTheUsersServerSession() async throws {
        respondWithKid()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let logout = FakeJellyfinServer()
        logout.respond("/Sessions/Logout", status: 204)

        await JellyfinSession.removeUser("kid-1", transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(logout.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains("tok-kid"), true,
                       "the removed user's own token, never the active one's")
    }

    func test_removeUser_withoutRevoke_keepsTheServerSession() async throws {
        respondWithKid()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let logout = FakeJellyfinServer()
        logout.respond("/Sessions/Logout", status: 204)

        await JellyfinSession.removeUser("kid-1", revoke: false, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 0)
        XCTAssertTrue(JellyfinSession.savedUsers.isEmpty)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "kid-1")))
    }

    /// Another device's sign-out: the saved users' own sessions end here; the token iCloud shared does not.
    func test_syncedRemoval_endsSavedUsersSessionsButNotTheSharedOne() async throws {
        respondWithKid()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let logout = FakeJellyfinServer()
        logout.respond("/Sessions/Logout", status: 204)

        await JellyfinSession.signOut(scope: .syncedRemoval, isShared: { _ in true }, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(logout.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains("tok-kid"), true)
        XCTAssertNil(JellyfinSession.account)
        XCTAssertTrue(JellyfinSession.savedUsers.isEmpty)
        XCTAssertNil(UserDefaults.standard.string(forKey: JellyfinSession.vaultUserKey))
    }

    /// After a switch the shared token is the saved one: the active user's own session ends, the shared one stays.
    func test_syncedRemoval_afterASwitch_endsTheActiveUsersSessionNotTheVaults() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        await JellyfinSession.switchUser(to: "kid-1", transport: kidServer.transport)
        let logout = FakeJellyfinServer()
        logout.respond("/Sessions/Logout", status: 204)

        await JellyfinSession.signOut(scope: .syncedRemoval, isShared: { _ in true }, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(logout.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains("tok-kid"), true)
    }

    /// "All devices" revokes every token this device holds, the shared one included.
    func test_signOutEverywhere_afterASwitch_endsBothSessions() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        await JellyfinSession.switchUser(to: "kid-1", transport: kidServer.transport)
        let logout = FakeJellyfinServer()
        logout.respond("/Sessions/Logout", status: 204)

        await JellyfinSession.signOut(scope: .everywhere, isShared: { _ in true }, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 2)
    }

    func test_signOutThisDeviceOnly_sparesTheSharedTokenAndEndsTheOthers() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        await JellyfinSession.switchUser(to: "kid-1", transport: kidServer.transport)
        let logout = FakeJellyfinServer()
        logout.respond("/Sessions/Logout", status: 204)

        await JellyfinSession.signOut(scope: .thisDevice, isShared: { _ in true }, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(logout.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains("tok-kid"), true)
    }

    func test_removeUser_theSharedUsersSession_staysWhenICloudCarriesIt() async throws {
        respondWithKid()
        kidIsSignedIn()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        await JellyfinSession.switchUser(to: "kid-1", transport: kidServer.transport)
        let logout = FakeJellyfinServer()
        logout.respond("/Sessions/Logout", status: 204)

        await JellyfinSession.removeUser("user-1", isShared: { _ in true }, transport: logout.transport)

        let sent = await logouts(logout)
        XCTAssertEqual(sent, 0)
    }

    func test_addingTheActiveUserAgain_endsTheSessionJustOpened() async throws {
        kidServer.respond("/Users/AuthenticateByName",
                          body: #"{"AccessToken":"tok-new","ServerId":"users-test","User":{"Id":"user-1","Name":"bain"}}"#)
        kidServer.respond("/Sessions/Logout", status: 204)

        let user = try await JellyfinSession.addUser(username: "bain", password: "pw", transport: kidServer.transport)

        let sent = await logouts(kidServer)
        XCTAssertEqual(user.userID, "user-1")
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(CredentialRegistry.shared.token(for: .server(providerID: providerID)), "tok-1")
    }

    /// A server may answer the same token for the same user and device: that one is still in use.
    func test_addingTheActiveUserAgain_withTheSameToken_endsNothing() async throws {
        kidServer.respond("/Users/AuthenticateByName",
                          body: #"{"AccessToken":"tok-1","ServerId":"users-test","User":{"Id":"user-1","Name":"bain"}}"#)
        kidServer.respond("/Sessions/Logout", status: 204)

        try await JellyfinSession.addUser(username: "bain", password: "pw", transport: kidServer.transport)

        let sent = await logouts(kidServer)
        XCTAssertEqual(sent, 0)
    }

    func test_addingAKeptUserAgain_endsTheSessionTheOldTokenHeld() async throws {
        respondWithKid()
        try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
        let second = FakeJellyfinServer()
        second.respond("/Users/AuthenticateByName",
                       body: #"{"AccessToken":"tok-kid-2","ServerId":"users-test","User":{"Id":"kid-1","Name":"Kid"}}"#)
        second.respond("/Sessions/Logout", status: 204)

        try await JellyfinSession.addUser(username: "kid", password: "", transport: second.transport)

        let sent = await logouts(second)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(second.requests.last?.value(forHTTPHeaderField: "Authorization")?.contains("tok-kid\""), true)
        XCTAssertEqual(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "kid-1")), "tok-kid-2")
    }

    /// The sign-in waits on the network; if the active user changed meanwhile the new token is dropped and ended.
    func test_addUser_whenTheActiveAccountChangedDuringTheSignIn_discardsTheNewSession() async throws {
        respondWithKid()
        kidServer.respond("/Sessions/Logout", status: 204)
        let racing: JellyfinClient.Transport = { [kidServer] request in
            if request.url?.path.hasSuffix("AuthenticateByName") == true {
                await MainActor.run { UserDefaults.standard.removeObject(forKey: JellyfinSession.accountKey) }
            }
            return try await kidServer.transport(request)
        }

        do {
            try await JellyfinSession.addUser(username: "kid", password: "", transport: racing)
            XCTFail("expected a throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        let sent = await logouts(kidServer)
        XCTAssertEqual(sent, 1)
        XCTAssertTrue(JellyfinSession.savedUsers.isEmpty)
        XCTAssertNil(CredentialRegistry.shared.token(for: .serverUser(providerID: providerID, userID: "kid-1")))
    }

    func test_sessionKey_changesWithTheUserNotTheServer() throws {
        let client = JellyfinClient(baseURL: base, token: "t", transport: noNetwork)
        func provider(_ user: String) -> JellyfinProvider {
            JellyfinProvider(serverID: "users-test", displayName: "S", userID: user, client: client)
        }
        XCTAssertEqual(provider("a").id, provider("b").id)
        XCTAssertNotEqual(provider("a").sessionKey, provider("b").sessionKey)
    }

    func test_addUser_fromAnotherServer_isRefused() async {
        respondWithKid(serverID: "another-server")
        do {
            try await JellyfinSession.addUser(username: "kid", password: "", transport: kidServer.transport)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? JellyfinSignInError, .notJellyfin)
        }
        XCTAssertTrue(JellyfinSession.savedUsers.isEmpty)
    }
}
