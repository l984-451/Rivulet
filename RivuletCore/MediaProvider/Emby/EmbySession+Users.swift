// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//
//  EmbySession+Users.swift
//  Rivulet
//
//  More users of the signed-in Emby server, for the profile picker. `account` stays the one
//  active user every other part of the app reads; the others wait in `savedUsers`, each with
//  its own token under `CredentialScope.serverUser`. Switching swaps one in, so nothing keyed
//  on the active account changes shape. A switch is device-local: iCloud Sync keeps carrying the
//  user the server was signed in with (`vaultCredential`), and saved users never ride it.
//

import Foundation

extension EmbySession {

    static let savedUsersKey = "embySavedUsers"
    /// The user whose sign-in iCloud Sync carries, set when the server is signed in or adopted.
    static let vaultUserKey = "embyVaultUser"

    /// Runs just before a switch changes the active user (the tvOS music queue stops here).
    static var onWillSwitchUser: (() -> Void)?

    /// The server's other signed-in users, active one excluded, in the order they were added.
    static var savedUsers: [Account] {
        guard let data = UserDefaults.standard.data(forKey: savedUsersKey),
              let users = try? JSONDecoder().decode([Account].self, from: data) else { return [] }
        return users
    }

    /// Every signed-in user of the server, the active one first.
    static var users: [Account] { [account].compactMap { $0 } + savedUsers }

    private static func setSavedUsers(_ users: [Account]) {
        if users.isEmpty {
            UserDefaults.standard.removeObject(forKey: savedUsersKey)
        } else if let data = try? JSONEncoder().encode(users) {
            UserDefaults.standard.set(data, forKey: savedUsersKey)
        }
    }

    private static func savedScope(_ user: Account) -> CredentialScope {
        .serverUser(providerID: user.providerID, userID: user.userID)
    }

    /// The user the vault holds; the active one until a switch says otherwise.
    static var vaultUserID: String? {
        UserDefaults.standard.string(forKey: vaultUserKey) ?? account?.userID
    }

    static func setVaultUser(_ userID: String?) {
        if let userID { UserDefaults.standard.set(userID, forKey: vaultUserKey) } else {
            UserDefaults.standard.removeObject(forKey: vaultUserKey)
        }
    }

    /// What iCloud Sync exports: the user the server was signed in with and that user's token,
    /// wherever a switch has put them. Nil once that user was removed here.
    static var vaultCredential: (account: Account, token: String)? {
        guard let active = account, let vaultID = vaultUserID else { return nil }
        if active.userID == vaultID {
            return CredentialRegistry.shared.token(for: .server(providerID: active.providerID)).map { (active, $0) }
        }
        guard let saved = savedUsers.first(where: { $0.userID == vaultID }),
              let token = CredentialRegistry.shared.token(for: savedScope(saved)) else { return nil }
        return (saved, token)
    }

    /// Ends a session this device opened, unless the token is one it still holds: a server may hand
    /// back the same token for the same user and device.
    private static func endSession(
        token: String, serverURL: URL, transport: @escaping EmbyClient.Transport
    ) {
        let held = users.compactMap { user in
            CredentialRegistry.shared.token(for: user.userID == account?.userID ? .server(providerID: user.providerID) : savedScope(user))
        }
        guard !held.contains(token) else { return }
        let client = EmbyClient(baseURL: serverURL, token: token, transport: transport)
        Task { try? await client.post("Sessions/Logout") }
    }

    /// Signs another user of the active server in and keeps them for the picker; the active
    /// user stays. Signing in the active user again changes nothing.
    @discardableResult
    static func addUser(
        username: String,
        password: String,
        transport: @escaping EmbyClient.Transport = { try await URLSession.shared.data(for: $0) },
        isShared: @MainActor (String) -> Bool = { CloudSync.shared.wasShared(accountID: $0) }
    ) async throws -> Account {
        guard let active = account else { throw MediaProviderError.unauthorized }
        let client = EmbyClient(baseURL: active.serverURL, token: nil, transport: transport)
        let auth = try await client.authenticate(username: username, password: password)
        guard let token = auth.accessToken, let userID = auth.user?.id?.value else { throw MediaProviderError.unauthorized }
        // The address may now reach another server; a user of it does not belong in this picker.
        guard auth.serverId == active.serverID else {
            endSession(token: token, serverURL: active.serverURL, transport: transport)
            throw EmbySignInError.notEmby
        }
        guard userID != active.userID else {
            endSession(token: token, serverURL: active.serverURL, transport: transport)
            return active
        }
        let policy = await fetchUserPolicy(EmbyClient(baseURL: active.serverURL, token: token, transport: transport),
                                           userID: userID)
        // The sign-in waited on the network: the user it was for must still be the active one.
        guard let now = account, now.serverID == active.serverID, now.userID == active.userID else {
            endSession(token: token, serverURL: active.serverURL, transport: transport)
            throw CancellationError()
        }
        let user = Account(serverURL: active.serverURL, serverID: active.serverID, serverName: active.serverName,
                           userID: userID, userName: auth.user?.name ?? username, policy: policy)
        let replaced = CredentialRegistry.shared.token(for: savedScope(user))
        guard KeychainHelper.set(token, forKey: savedScope(user).keychainKey) else {
            endSession(token: token, serverURL: active.serverURL, transport: transport)
            throw MediaProviderError.backendSpecific(underlying: String(localized: "Failed to write credential to Keychain"))
        }
        setSavedUsers(savedUsers.filter { $0.userID != userID } + [user])
        onChanged?()
        // The same user added again: the session their old token held ends, unless iCloud shared it.
        if let replaced, replaced != token, !(userID == vaultUserID && isShared(user.providerID)) {
            endSession(token: replaced, serverURL: active.serverURL, transport: transport)
        }
        return user
    }

    /// Makes a saved user the active one; the active user takes their place in `savedUsers`. The
    /// user's token is tried first, so a revoked sign-in changes nothing. Never touches iCloud
    /// Sync: the vault keeps the user the server was signed in with.
    @discardableResult
    static func switchUser(
        to userID: String,
        transport: @escaping EmbyClient.Transport = { try await URLSession.shared.data(for: $0) }
    ) async -> ServerUserSwitchResult {
        guard let active = account, active.userID != userID else { return .unchanged }
        guard let next = savedUsers.first(where: { $0.userID == userID }),
              let nextToken = CredentialRegistry.shared.token(for: savedScope(next))
        else { return .failed }
        do {
            let _: EmbyUser = try await EmbyClient(baseURL: next.serverURL, token: nextToken, transport: transport).get("Users/\(next.userID)")
        } catch MediaProviderError.unauthorized {
            return .signInAgain
        } catch {
            return .unreachable
        }
        // The check waited on the network; the swap needs the same state it started from.
        guard account == active, savedUsers.contains(next),
              CredentialRegistry.shared.token(for: savedScope(next)) == nextToken,
              let activeToken = CredentialRegistry.shared.token(for: .server(providerID: active.providerID)),
              let data = try? JSONEncoder().encode(next)
        else { return .failed }
        let activeSaved = CredentialRegistry.shared.token(for: savedScope(active))
        guard KeychainHelper.set(activeToken, forKey: savedScope(active).keychainKey) else { return .failed }
        guard KeychainHelper.set(nextToken, forKey: CredentialScope.server(providerID: next.providerID).keychainKey) else {
            // Nothing else changed: put the first write back so no second copy of the token stays.
            if let activeSaved { KeychainHelper.set(activeSaved, forKey: savedScope(active).keychainKey) }
            else { KeychainHelper.delete(savedScope(active).keychainKey) }
            return .failed
        }
        onWillSwitchUser?()
        // The first switch pins the vault to the user being left, before anything else moves.
        if UserDefaults.standard.string(forKey: vaultUserKey) == nil { setVaultUser(active.userID) }
        KeychainHelper.delete(savedScope(next).keychainKey)
        setSavedUsers(savedUsers.filter { $0.userID != userID } + [active])
        UserDefaults.standard.set(data, forKey: accountKey)
        TitleCopies.Cache.shared.removeAll()
        SeerrSettings.profileChanged()
        MediaProviderRegistry.shared.populateFromCurrentAuth()
        MusicProviderRegistry.shared.populateFromCurrentAuth()
        onChanged?()
        return .switched
    }

    /// Forgets a saved user here and ends their server session without waiting. The user the
    /// vault carries keeps that session once iCloud shared it: another device holds the same
    /// token. `revoke` overrides that default.
    static func removeUser(
        _ userID: String,
        revoke: Bool? = nil,
        isShared: @MainActor (String) -> Bool = { CloudSync.shared.wasShared(accountID: $0) },
        transport: @escaping EmbyClient.Transport = { try await URLSession.shared.data(for: $0) }
    ) async {
        guard let user = savedUsers.first(where: { $0.userID == userID }) else { return }
        let revoke = revoke ?? !(user.userID == vaultUserID && isShared(user.providerID))
        let token = CredentialRegistry.shared.token(for: savedScope(user))
        await CredentialRegistry.shared.clearToken(for: savedScope(user))
        setSavedUsers(savedUsers.filter { $0.userID != userID })
        SeerrSettings.removedUser(userID, of: .emby, ownsPrimary: userID == vaultUserID)
        onChanged?()
        guard revoke, let token else { return }
        endSession(token: token, serverURL: user.serverURL, transport: transport)
    }

    /// Part of signing out of the server: every saved user goes too, and their own sessions end
    /// (only the vault user's token may be one iCloud shared). `vaultUserID` is read before the
    /// sign-out clears it.
    static func removeAllSavedUsers(
        scope: SignOutScope, vaultUserID: String?, shared: Bool, transport: @escaping EmbyClient.Transport
    ) async {
        for user in savedUsers {
            let revoke = scope.revokesOwnToken(sharedViaICloud: shared && user.userID == vaultUserID)
            await removeUser(user.userID, revoke: revoke, transport: transport)
        }
        setSavedUsers([])
    }

    private static func fetchUserPolicy(_ client: EmbyClient, userID: String) async -> Policy {
        guard let user: EmbyUser = try? await client.get("Users/\(userID)") else { return Policy() }
        return Policy(user.policy)
    }
}
