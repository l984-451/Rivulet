// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Where Seerr is, and how the app signs in: a user's session, or the admin API key.

import Foundation

/// The server address and the sign-in method live in UserDefaults; the API key and the session
/// cookie in the Keychain. None is in `SyncCatalog`, so none goes to iCloud. No password is ever kept.
enum SeerrSettings {
    static let serverKey = "seerrServerURL"
    static let apiKeyKey = "seerrAPIKey"
    static let sessionKey = "seerrSessionCookie"
    static let signInKey = "seerrSignIn"
    static let signedInUserKey = "seerrSignedInUser"

    /// How the session was opened, for the settings row.
    enum SignIn: String {
        case plex, jellyfin, quickConnect
    }

    static var serverAddress: String {
        get { UserDefaults.standard.string(forKey: serverKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { UserDefaults.standard.removeObject(forKey: serverKey) }
            else { UserDefaults.standard.set(trimmed, forKey: serverKey) }
        }
    }

    static var apiKey: String {
        get { KeychainHelper.get(apiKeyKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { _ = KeychainHelper.delete(apiKeyKey) }
            else { _ = KeychainHelper.set(trimmed, forKey: apiKeyKey) }
        }
    }

    /// The signed-in user's session cookie ("connect.sid=…").
    static var sessionCookie: String {
        get { KeychainHelper.get(sessionKey) ?? "" }
        set {
            if newValue.isEmpty { _ = KeychainHelper.delete(sessionKey) }
            else { _ = KeychainHelper.set(newValue, forKey: sessionKey) }
        }
    }

    static var signIn: SignIn? {
        UserDefaults.standard.string(forKey: signInKey).flatMap(SignIn.init(rawValue:))
    }

    /// The Seerr user the session belongs to, for the settings row.
    static var signedInUser: String {
        UserDefaults.standard.string(forKey: signedInUserKey) ?? ""
    }

    /// Keeps a new session; it takes over from the API key, which stays as a fallback.
    static func store(_ session: SeerrSession, via method: SignIn) {
        sessionCookie = session.cookie
        UserDefaults.standard.set(method.rawValue, forKey: signInKey)
        UserDefaults.standard.set(session.user, forKey: signedInUserKey)
    }

    static func signOut() {
        sessionCookie = ""
        UserDefaults.standard.removeObject(forKey: signInKey)
        UserDefaults.standard.removeObject(forKey: signedInUserKey)
    }

    /// What calls carry: the session when there is one, else the API key.
    static var credential: SeerrCredential? {
        credential(session: sessionCookie, apiKey: apiKey)
    }

    nonisolated static func credential(session: String, apiKey: String) -> SeerrCredential? {
        if !session.isEmpty { return .session(cookie: session) }
        if !apiKey.isEmpty { return .apiKey(apiKey) }
        return nil
    }

    /// The API base, or nil until an address and a session or key are set.
    static var baseURL: URL? {
        guard credential != nil else { return nil }
        return apiBase(from: serverAddress)
    }

    /// The API base from the address alone, for signing in.
    static var addressBase: URL? { apiBase(from: serverAddress) }

    static var isConfigured: Bool { baseURL != nil }

    static func clear() {
        serverAddress = ""
        apiKey = ""
        signOut()
    }

    /// "seerr.lan:5055", "http://10.0.0.5:5055/", "https://seerr.example.com/api/v1" all become
    /// "<scheme>://host[:port][/path]/api/v1". No scheme means http, which is how Seerr runs on a LAN.
    nonisolated static func apiBase(from address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        if text.lowercased().hasSuffix("/api/v1") { text.removeLast("/api/v1".count) }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.query == nil else { return nil }
        return URL(string: text + "/api/v1")
    }

    /// The address as the row shows it: the host, without scheme or path.
    static var displayHost: String {
        guard let base = apiBase(from: serverAddress), let host = base.host else { return "" }
        return base.port.map { "\(host):\($0)" } ?? host
    }
}
