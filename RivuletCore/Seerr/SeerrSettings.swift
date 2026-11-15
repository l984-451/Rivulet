// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Where Seerr is, and its credential.

import Foundation

/// One local Keychain item. With iCloud Sync enabled the account also travels in the encrypted vault.
@MainActor
enum SeerrSettings {
    static let didChangeNotification = Notification.Name("SeerrSettingsDidChange")
    private(set) static var revision = 0

    /// Only complete edits reach the shared client. Changing the endpoint clears both kinds of credential.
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

    /// The previous format stored a bare key and a separate address. Read it until the next edit.
    /// A failed Keychain update leaves both the saved pair and its in-memory copy intact.
    final class Store {
        private let write: (String) -> Bool
        private let remove: () -> Bool
        private(set) var saved: Draft

        init(value: String?, legacyAddress: String?, write: @escaping (String) -> Bool, remove: @escaping () -> Bool) {
            self.write = write
            self.remove = remove
            if let value, value.hasPrefix("{") {
                saved = (try? JSONDecoder().decode(Draft.self, from: Data(value.utf8))) ?? Draft()
            } else {
                saved = Draft(address: legacyAddress ?? "", apiKey: legacyAddress == nil ? "" : (value ?? ""))
            }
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

    private static let key = "seerrAPIKey"
    private static let legacyAddressKey = "seerrServerURL"
    private static let store = Store(
        value: KeychainHelper.get(key), legacyAddress: UserDefaults.standard.string(forKey: legacyAddressKey),
        write: { KeychainHelper.set($0, forKey: key) }, remove: { KeychainHelper.delete(key) })

    static var saved: Draft { store.saved }
    static var isConfigured: Bool { saved.credentials != nil }

    static func save(_ draft: Draft, fromSync: Bool = false) throws {
        let previous = saved
        try store.save(draft)
        guard previous != saved else { return }
        notifyChanged()
        if !fromSync { CloudSync.shared.accountsChanged() }
    }

    static func clear(scope: SignOutScope = .thisDevice) throws {
        let previous = saved
        try store.clear()
        notifyChanged()
        guard scope != .syncedRemoval, let credentials = previous.credentials else { return }
        let shared = CloudSync.shared.wasShared(accountID: syncID)
        CloudSync.shared.signedOut(accountID: syncID, identity: previous.syncIdentity, scope: scope)
        if case .session = credentials.credential, scope.revokesToken(everShared: shared) {
            let client = SeerrClient(base: credentials.base, credential: credentials.credential)
            Task { try? await client.logout() }
        }
    }

    private static func notifyChanged() {
        UserDefaults.standard.removeObject(forKey: legacyAddressKey)
        revision += 1
        SeerrCatalog.sessionRenewed()
        SeerrCatalog.invalidateQualityCache()
        Task { await SeerrCSRFCache.shared.clear() }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// "seerr.lan:5055", "http://10.0.0.5:5055/", "https://seerr.example.com/api/v1" all become
    /// "<scheme>://host[:port][/path]/api/v1". No scheme means http, which is how Seerr runs on a LAN.
    nonisolated static func apiBase(from address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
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

    /// The address as the row shows it: the host, without scheme or path.
    static var displayHost: String {
        guard let base = apiBase(from: saved.address), let host = base.host else { return "" }
        return base.port.map { "\(host):\($0)" } ?? host
    }
}
