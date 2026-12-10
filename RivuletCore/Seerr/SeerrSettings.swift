// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Where Seerr is, and how the app signs in: a user's session, or the admin API key.

import Foundation
import os

/// The server address and the sign-in method live in UserDefaults; the API key and the session
/// cookie in the Keychain. None is in `SyncCatalog`, so none goes to iCloud. No password is ever kept.
enum SeerrSettings {
    static let serverKey = "seerrServerURL"
    static let apiKeyKey = "seerrAPIKey"
    static let sessionKey = "seerrSessionCookie"
    static let signInKey = "seerrSignIn"
    static let signedInUserKey = "seerrSignedInUser"
    static let didChangeNotification = Notification.Name("SeerrSettingsDidChange")

    /// In-memory caches of the Keychain API key and session so status checks and SwiftUI body
    /// renders don't trigger synchronous Keychain IPCs on every read.
    private static var cachedAPIKey: String?
    private static var cachedSessionCookie: String?

    /// How the session was opened, for the settings row.
    enum SignIn: String {
        case plex, jellyfin, quickConnect
    }

    static var serverAddress: String {
        get { UserDefaults.standard.string(forKey: serverKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != serverAddress else { return }
            if trimmed.isEmpty { UserDefaults.standard.removeObject(forKey: serverKey) }
            else { UserDefaults.standard.set(trimmed, forKey: serverKey) }
            notifyChanged()
        }
    }

    static var apiKey: String {
        get {
            if let cachedAPIKey { return cachedAPIKey }
            let value = KeychainHelper.get(apiKeyKey) ?? ""
            cachedAPIKey = value
            return value
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == cachedAPIKey { return }
            if trimmed.isEmpty {
                _ = KeychainHelper.delete(apiKeyKey)
                cachedAPIKey = ""
            } else if KeychainHelper.set(trimmed, forKey: apiKeyKey) {
                cachedAPIKey = trimmed
            } else {
                SeerrCatalog.log.error("Failed to save Seerr API key to Keychain")
                return
            }
            notifyChanged()
        }
    }

    /// Both the API base and what calls carry in one read; checks the address first so an
    /// unconfigured install never touches the Keychain.
    static var credentials: (base: URL, credential: SeerrCredential)? {
        guard let base = apiBase(from: serverAddress), let credential = Self.credential else { return nil }
        return (base, credential)
    }

    /// The signed-in user's session cookie ("connect.sid=…"), cached like the API key.
    static var sessionCookie: String {
        get {
            if let cachedSessionCookie { return cachedSessionCookie }
            let value = KeychainHelper.get(sessionKey) ?? ""
            cachedSessionCookie = value
            return value
        }
        set {
            if newValue == cachedSessionCookie { return }
            if newValue.isEmpty {
                _ = KeychainHelper.delete(sessionKey)
                cachedSessionCookie = ""
            } else if KeychainHelper.set(newValue, forKey: sessionKey) {
                cachedSessionCookie = newValue
            } else {
                SeerrCatalog.log.error("Failed to save Seerr session to Keychain")
                return
            }
            notifyChanged()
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
        UserDefaults.standard.set(method.rawValue, forKey: signInKey)
        UserDefaults.standard.set(session.user, forKey: signedInUserKey)
        sessionCookie = session.cookie
    }

    static func signOut() {
        UserDefaults.standard.removeObject(forKey: signInKey)
        UserDefaults.standard.removeObject(forKey: signedInUserKey)
        sessionCookie = ""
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
    static var baseURL: URL? { credentials?.base }

    /// The API base from the address alone, for signing in.
    static var addressBase: URL? { apiBase(from: serverAddress) }

    static var isConfigured: Bool { credentials != nil }

    static func clear() {
        serverAddress = ""
        apiKey = ""
        signOut()
    }

    private static func notifyChanged() {
        SeerrCatalog.invalidateQualityCache()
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
              components.query == nil,
              components.fragment == nil else { return nil }
        return URL(string: text + "/api/v1")
    }

    /// The address as the row shows it: the host, without scheme or path.
    static var displayHost: String {
        guard let base = apiBase(from: serverAddress), let host = base.host else { return "" }
        return base.port.map { "\(host):\($0)" } ?? host
    }
}
