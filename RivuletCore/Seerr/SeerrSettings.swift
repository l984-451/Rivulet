// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Where Seerr is, and its API key.

import Foundation
import os

/// The server address lives in UserDefaults; the API key in the Keychain. Neither is in
/// `SyncCatalog`, so neither goes to iCloud: the key is an admin credential.
enum SeerrSettings {
    static let serverKey = "seerrServerURL"
    static let apiKeyKey = "seerrAPIKey"
    static let didChangeNotification = Notification.Name("SeerrSettingsDidChange")

    /// In-memory cache of the Keychain API key so status checks and SwiftUI body renders don't
    /// trigger synchronous Keychain IPCs on every read.
    private static var cachedAPIKey: String?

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

    /// Both the API base and key in one read; checks the address first so an unconfigured install
    /// never touches the Keychain.
    static var credentials: (base: URL, apiKey: String)? {
        guard let base = apiBase(from: serverAddress) else { return nil }
        let key = apiKey
        guard !key.isEmpty else { return nil }
        return (base, key)
    }

    /// The API base, or nil until both an address and a key are set.
    static var baseURL: URL? { credentials?.base }

    static var isConfigured: Bool { credentials != nil }

    static func clear() {
        serverAddress = ""
        apiKey = ""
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
