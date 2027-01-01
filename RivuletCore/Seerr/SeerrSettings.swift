// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Where Seerr is, and each profile's credential for it.

import Foundation

/// Whose Seerr sign-in it is. `primary` belongs to the account the app is signed in with (the Plex
/// account, else the server's own user); every other profile of the picker has its own.
struct SeerrProfile: Hashable, Sendable {
    static let primary = SeerrProfile(name: nil)
    /// "plex_<user id>", "jellyfin_<user id>" or "emby_<user id>".
    let name: String?

    private static let keyPrefix = "seerrAccount"

    var keychainKey: String { name.map { "\(Self.keyPrefix)_\($0)" } ?? Self.keyPrefix }
    var syncID: String { name.map { "\(SeerrSettings.syncID):\($0)" } ?? SeerrSettings.syncID }

    private init(name: String?) { self.name = name }

    init(_ kind: MediaProviderKind, userID: String) { self.init(name: "\(kind.rawValue)_\(userID)") }

    init?(syncID: String) {
        if syncID == SeerrSettings.syncID { self = .primary; return }
        let prefix = SeerrSettings.syncID + ":"
        guard syncID.hasPrefix(prefix), syncID.count > prefix.count else { return nil }
        self.init(name: String(syncID.dropFirst(prefix.count)))
    }

    init?(keychainKey: String) {
        if keychainKey == Self.keyPrefix { self = .primary; return }
        guard keychainKey.hasPrefix(Self.keyPrefix + "_") else { return nil }
        self.init(name: String(keychainKey.dropFirst(Self.keyPrefix.count + 1)))
    }

    func belongs(to kind: MediaProviderKind) -> Bool { name?.hasPrefix(kind.rawValue + "_") == true }

    /// A Plex Home profile comes first, then a server user other than the one the server was signed in with.
    static func current(plexOwnerID: Int, jellyfin: (user: String?, own: String?),
                        emby: (user: String?, own: String?)) -> SeerrProfile {
        if plexOwnerID != 0 { return SeerrProfile(.plex, userID: String(plexOwnerID)) }
        if let user = jellyfin.user, user != jellyfin.own { return SeerrProfile(.jellyfin, userID: user) }
        if let user = emby.user, user != emby.own { return SeerrProfile(.emby, userID: user) }
        return .primary
    }

    static var current: SeerrProfile {
        current(plexOwnerID: PlexAuthManager.shared.contentOwnerID,
                jellyfin: (JellyfinSession.account?.userID, JellyfinSession.vaultUserID),
                emby: (EmbySession.account?.userID, EmbySession.vaultUserID))
    }

    /// The profiles with a sign-in here.
    static var stored: Set<SeerrProfile> {
        guard hasSignedIn else { return [] }
        return Set(KeychainHelper.accounts(withPrefix: keyPrefix).compactMap { SeerrProfile(keychainKey: $0) })
    }

    private static let signedInKey = "seerrHasSignIn"
    /// The Keychain outlives a deleted app, so an item without this mark is the last install's and stays unread.
    fileprivate static var hasSignedIn: Bool {
        UserDefaults.standard.bool(forKey: signedInKey) || HouseholdDefaults.sharedCopyFound
    }

    /// Saves one record, after dropping whatever the last install left.
    fileprivate static func keep(_ value: String, forKey key: String) -> Bool {
        if !hasSignedIn { KeychainHelper.deleteAll(withPrefix: keyPrefix) }
        UserDefaults.standard.set(true, forKey: signedInKey)
        return KeychainHelper.set(value, forKey: key)
    }
}

/// One Keychain item per profile. With iCloud Sync enabled each also travels in the encrypted vault.
@MainActor
enum SeerrSettings {
    static let didChangeNotification = Notification.Name("SeerrSettingsDidChange")

    /// Changes with every edit and every profile switch: work started under an older one is stale.
    static var revision: Int {
        followProfile()
        return edits
    }
    private static var edits = 0

    /// Only checked credentials are saved. Changing the endpoint clears both kinds of credential.
    nonisolated struct Draft: Codable, Equatable {
        var address = "" {
            didSet {
                if !oldValue.isEmpty, SeerrSettings.apiBase(from: oldValue) != SeerrSettings.apiBase(from: address) {
                    apiKey = ""
                    session = nil
                }
            }
        }
        var apiKey = ""
        var session: SeerrSession?

        var credentials: (base: URL, credential: SeerrCredential)? {
            guard let base = SeerrSettings.apiBase(from: address) else { return nil }
            if let session {
                guard !session.cookie.isEmpty else { return nil }
                return (base, .session(cookie: session.cookie))
            }
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            return key.isEmpty ? nil : (base, .apiKey(key))
        }
    }

    static var plexToken: String? {
        guard let token = PlexAuthManager.shared.accountContentToken, !token.isEmpty else { return nil }
        return token
    }

    /// One profile's saved record. A failed Keychain update leaves it and its in-memory copy intact.
    final class Store {
        private let write: (String) -> Bool
        private let remove: () -> Bool
        private(set) var saved: Draft

        init(value: String?, write: @escaping (String) -> Bool, remove: @escaping () -> Bool) {
            self.write = write
            self.remove = remove
            saved = value.flatMap { try? JSONDecoder().decode(Draft.self, from: Data($0.utf8)) } ?? Draft()
        }

        func save(_ draft: Draft) throws {
            guard draft.credentials != nil else { throw SeerrError.notConfigured }
            let next = Draft(address: draft.address.trimmingCharacters(in: .whitespacesAndNewlines),
                             apiKey: draft.session == nil ? draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines) : "",
                             session: draft.session)
            guard next != saved else { return }
            let data = try JSONEncoder().encode(next)
            guard write(String(decoding: data, as: UTF8.self)) else { throw SeerrError.storage }
            saved = next
        }

        func clear() throws {
            guard remove() else { throw SeerrError.storage }
            saved = Draft()
        }
    }

    // MARK: - Profiles

    private static var stores: [SeerrProfile: Store] = [:]
    private static var followed = SeerrProfile.current

    private static func store(_ profile: SeerrProfile) -> Store {
        if let store = stores[profile] { return store }
        let key = profile.keychainKey
        let store = Store(value: SeerrProfile.hasSignedIn ? KeychainHelper.get(key) : nil,
                          write: { SeerrProfile.keep($0, forKey: key) }, remove: { KeychainHelper.delete(key) })
        stores[profile] = store
        return store
    }

    /// Drops what belonged to the last profile as soon as anything asks after a switch.
    private static func followProfile() {
        let now = SeerrProfile.current
        guard now != followed else { return }
        followed = now
        forgetDerived()
    }

    private static func forgetDerived() {
        edits += 1
        SeerrCatalog.sessionRenewed()
        SeerrCatalog.invalidateQualityCache()
        Task { await SeerrCSRFCache.shared.clear() }
    }

    static func saved(_ profile: SeerrProfile) -> Draft { store(profile).saved }

    static var saved: Draft {
        followProfile()
        return saved(followed)
    }
    static var isConfigured: Bool { saved.credentials != nil }

    /// What the settings page starts from: a profile with no sign-in still gets the household's address.
    static var editing: Draft {
        let own = saved
        return own.address.isEmpty ? Draft(address: saved(.primary).address) : own
    }

    /// The profile in use changed: what is on screen belongs to the last one.
    static func profileChanged() {
        followProfile()
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// A media server signed out here: its profiles' Seerr sign-ins go too, and after the last server, all of them.
    static func signedOut(of kind: MediaProviderKind) {
        let left = PlexAuthManager.shared.authToken != nil || JellyfinSession.account != nil || EmbySession.account != nil
        for profile in SeerrProfile.stored where !left || profile.belongs(to: kind) { forget(profile) }
        profileChanged()
    }

    /// A saved server user was removed. The server's own user has the primary sign-in, unless Plex's account does.
    static func removedUser(_ userID: String, of kind: MediaProviderKind, ownsPrimary: Bool) {
        if !ownsPrimary {
            forget(SeerrProfile(kind, userID: userID))
        } else if PlexAuthManager.shared.authToken == nil {
            forget(.primary)
        }
    }

    /// This device only, however the media server went: iCloud may keep the sign-in for the others, but not bring it back here.
    private static func forget(_ profile: SeerrProfile) {
        do {
            try clear(profile, scope: .thisDevice)
        } catch {
            DiagLog.error(.auth, "Could not remove a Seerr sign-in")
        }
    }

    // MARK: - Editing

    static func save(_ draft: Draft, for profile: SeerrProfile? = nil, fromSync: Bool = false) throws {
        let store = store(profile ?? .current)
        let previous = store.saved
        try store.save(draft)
        guard previous != store.saved else { return }
        notifyChanged()
        if !fromSync { CloudSync.shared.accountsChanged() }
    }

    /// Asks the server about `draft` first, so a mistyped key never replaces a good one here or in iCloud.
    static func checkAndSave(_ draft: Draft, client: (URL, SeerrCredential) -> SeerrClient = {
        SeerrClient(base: $0, credential: $1)
    }) async throws -> SeerrServerInfo {
        guard let credentials = draft.credentials else { throw SeerrError.notConfigured }
        let started = revision
        let info = try await client(credentials.base, credentials.credential).check()
        guard started == revision, !Task.isCancelled else { throw CancellationError() }
        try save(draft)
        return info
    }

    static func clear(_ profile: SeerrProfile? = nil, scope: SignOutScope = .thisDevice) throws {
        let profile = profile ?? .current
        let store = store(profile)
        let previous = store.saved
        try store.clear()
        notifyChanged()
        guard scope != .syncedRemoval, let credentials = previous.credentials else { return }
        let shared = CloudSync.shared.wasShared(accountID: profile.syncID)
        CloudSync.shared.signedOut(accountID: profile.syncID, identity: previous.syncIdentity, scope: scope)
        if case .session = credentials.credential, scope.revokesToken(everShared: shared) {
            let client = SeerrClient(base: credentials.base, credential: credentials.credential)
            Task { try? await client.logout() }
        }
    }

    private static func notifyChanged() {
        forgetDerived()
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    // MARK: - Address

    /// "seerr.lan:5055", "http://10.0.0.5:5055/", "https://seerr.example.com/api/v1" all become
    /// "<scheme>://host[:port][/path]/api/v1". No scheme means http on the local network, where Seerr
    /// runs without a certificate, and https anywhere else.
    nonisolated static func apiBase(from address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = (isLocalHost(URLComponents(string: "http://" + text)?.host) ? "http://" : "https://") + text }
        while text.hasSuffix("/") { text.removeLast() }
        if text.lowercased().hasSuffix("/api/v1") { text.removeLast("/api/v1".count) }
        while text.hasSuffix("/") { text.removeLast() }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil,
              components.fragment == nil else { return nil }
        return URL(string: text + "/api/v1")
    }

    /// A private address, a bare machine name, or a name only a home network resolves.
    nonisolated private static func isLocalHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        if ServerLocation.isPrivateAddress(host) { return true }
        if !host.contains("."), !host.contains(":") { return true }
        return [".local", ".lan", ".home", ".internal", ".home.arpa", ".localdomain"].contains { host.hasSuffix($0) }
    }

    /// The address as the row shows it: the host, without scheme or path.
    static var displayHost: String {
        guard let base = apiBase(from: saved.address), let host = base.host else { return "" }
        return base.port.map { "\(host):\($0)" } ?? host
    }
}
