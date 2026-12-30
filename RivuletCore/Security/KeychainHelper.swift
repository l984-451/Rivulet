// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  KeychainHelper.swift
//  Rivulet
//
//  Secure storage for sensitive credentials in the Keychain
//

import Foundation
import Security

enum KeychainHelper {

    nonisolated private static let plexService = "com.rivulet.plex"

    /// Where an item lives on an Apple TV with several users.
    nonisolated enum Scope {
        /// Shared by every Apple TV user.
        case household
        /// The current Apple TV user's own.
        case thisUser
    }

    /// Set by the tvOS host to reach the store every Apple TV user shares. Empty
    /// elsewhere, where both scopes are the one keychain.
    nonisolated(unsafe) static var householdAttributes: [String: Any] = [:]

    nonisolated private static var sharesHousehold: Bool { !householdAttributes.isEmpty }

    /// Only the default service is the household's; App Attest's keys stay with each user.
    nonisolated private static func isShared(_ scope: Scope, _ service: String) -> Bool {
        scope == .household && service == plexService && sharesHousehold
    }

    // MARK: - Public API

    /// Retrieve a string value from the Keychain
    static func get(_ key: String, service: String = plexService, scope: Scope = .household) -> String? {
        if isShared(scope, service) {
            if let data = copy(query(key, service, shared: true)) { return String(data: data, encoding: .utf8) }
            guard let data = copy(query(key, service)) else { return nil }
            // Saved before the update, so in this user's own store: move it, so a later
            // sign-out by another user can't be undone by this copy.
            if upsert(data, in: query(key, service, shared: true)) == errSecSuccess {
                SecItemDelete(query(key, service) as CFDictionary)
            }
            return String(data: data, encoding: .utf8)
        }
        if let data = copy(query(key, service)) { return String(data: data, encoding: .utf8) }
        // A Mac item saved before the move sits in the file keychain: move it once.
        guard let data = copy(query(key, service, fileKeychain: true)) else { return nil }
        if add(data, to: query(key, service)) == errSecSuccess {
            SecItemDelete(query(key, service, fileKeychain: true) as CFDictionary)
        }
        return String(data: data, encoding: .utf8)
    }

    /// Store a string value in the Keychain
    @discardableResult
    nonisolated static func set(_ value: String, forKey key: String, service: String = plexService,
                    scope: Scope = .household) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        if isShared(scope, service) {
            let status = upsert(data, in: query(key, service, shared: true))
            // A build without the capability (the simulator) keeps the user's own store.
            guard status == errSecMissingEntitlement || status == errSecParam else { return status == errSecSuccess }
        }
        var status = upsert(data, in: query(key, service))
        // A build with no app identity can't use the data protection keychain.
        if status == errSecMissingEntitlement { status = upsert(data, in: query(key, service, fileKeychain: true)) }
        return status == errSecSuccess
    }

    /// Delete a value from the Keychain
    @discardableResult
    static func delete(_ key: String, service: String = plexService) -> Bool {
        var statuses = [false, true].map { SecItemDelete(query(key, service, fileKeychain: $0) as CFDictionary) }
        if isShared(.household, service) {
            statuses.append(SecItemDelete(query(key, service, shared: true) as CFDictionary))
        }
        return statuses.allSatisfy {
            $0 == errSecSuccess || $0 == errSecItemNotFound || $0 == errSecMissingEntitlement || $0 == errSecParam
        }
    }

    // MARK: - Queries

    /// The data protection keychain, where an item belongs to the app. On the Mac the file keychain
    /// ties each item to the signature that saved it, so every differently signed build asks for each read.
    /// On iOS and tvOS both are the same keychain.
    nonisolated private static func query(_ key: String?, _ service: String, fileKeychain: Bool = false,
                              shared: Bool = false) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        if let key { query[kSecAttrAccount as String] = key }
        if !fileKeychain { query[kSecUseDataProtectionKeychain as String] = true }
        if shared { query.merge(householdAttributes) { $1 } }
        return query
    }

    private static func copy(_ query: [String: Any]) -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    /// Updates in place, so a refused write leaves the saved value where it was.
    nonisolated private static func upsert(_ data: Data, in query: [String: Any]) -> OSStatus {
        let status = add(data, to: query)
        guard status == errSecDuplicateItem else { return status }
        return SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    }

    nonisolated private static func add(_ data: Data, to query: [String: Any]) -> OSStatus {
        var query = query
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(query as CFDictionary, nil)
    }

    // MARK: - PIN Storage for Plex Home Users

    private static let pinKeyPrefix = "plexPin_"

    /// Store a PIN for a Plex Home user
    @discardableResult
    static func setPin(_ pin: String, forUserUUID uuid: String) -> Bool {
        set(pin, forKey: pinKeyPrefix + uuid, scope: HouseholdDefaults.profileKeychainScope)
    }

    /// Retrieve a stored PIN for a Plex Home user
    static func getPin(forUserUUID uuid: String) -> String? {
        get(pinKeyPrefix + uuid, scope: HouseholdDefaults.profileKeychainScope)
    }

    /// Delete a stored PIN for a Plex Home user
    @discardableResult
    static func deletePin(forUserUUID uuid: String) -> Bool {
        delete(pinKeyPrefix + uuid)
    }

    /// Check if a PIN is stored for a Plex Home user
    static func hasSavedPin(forUserUUID uuid: String) -> Bool {
        getPin(forUserUUID: uuid) != nil
    }

    /// Deletes every stored PIN, including profiles no longer in the home-user list.
    static func deleteAllPins() { deleteAll(withPrefix: pinKeyPrefix) }

    /// Deletes every item whose key starts with `prefix`.
    static func deleteAll(withPrefix prefix: String) {
        accounts(withPrefix: prefix).forEach { delete($0) }
    }

    /// Every key starting with `prefix` under the default service, in any store.
    static func accounts(withPrefix prefix: String) -> Set<String> {
        var accounts = Set<String>()
        for (fileKeychain, shared) in [(false, false), (true, false), (false, true)] where !shared || sharesHousehold {
            var search = query(nil, plexService, fileKeychain: fileKeychain, shared: shared)
            search[kSecMatchLimit as String] = kSecMatchLimitAll
            search[kSecReturnAttributes as String] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
                  let items = result as? [[String: Any]] else { continue }
            accounts.formUnion(items.compactMap { $0[kSecAttrAccount as String] as? String })
        }
        return accounts.filter { $0.hasPrefix(prefix) }
    }
}
