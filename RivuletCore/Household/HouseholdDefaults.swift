// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// One Rivulet for every Apple TV user: the app's preferences are mirrored into one shared
/// Keychain item and restored at launch. Only the Plex profile keys stay per Apple TV user,
/// while "Match Apple TV User" is in effect. Idle unless the host sets
/// `KeychainHelper.householdAttributes` (tvOS).
nonisolated enum HouseholdDefaults {
    static let keychainKey = "householdDefaults"
    static let joinedKey = "householdJoined"
    static let matchKey = "profileMatchesAppleTVUser"

    /// Per Apple TV user while profiles follow the user. A new per-person key joins this list,
    /// or it is shared.
    static let profileKeys: Set<String> = [
        "selectedPlexUserId", "selectedPlexUserUUID", "selectedPlexUserName", "selectedPlexUserRestricted",
        "selectedPlexUserContentLimited", "plexContentUserID", "profilePickerLeftAppAt"
    ]
    static let profileKeychainPrefixes = ["plexProfileSession", "plexPin_", "plexProfilePlexToken_"]

    /// Always per Apple TV user: iCloud sync follows that user's Apple account, and the system
    /// drops the app icon on a reinstall, which the shared copy survives.
    static let thisUserKeys: Set<String> = [
        SyncCatalog.enabledKey, SyncCatalog.stateKey, SyncCatalog.accountStateKey,
        SyncCatalog.accountPrintKey, SyncCatalog.heldKey, joinedKey,
        AppIcon.storageKey
    ]
    private static let systemPrefixes = ["Apple", "NS", "com.apple.", "SK"]
    /// Any of these means a sign-in or source was set up here. Persisted keys, so they never change.
    private static let setupKeys = [
        "setupComplete", "plexHasPersistedSession", "jellyfinAccount", "embyAccount", "liveTVSourceConfigurations"
    ]

    // MARK: - Rules

    static func isHousehold(_ key: String) -> Bool {
        !thisUserKeys.contains(key) && !systemPrefixes.contains { key.hasPrefix($0) }
    }

    static func hasSetup(_ local: [String: Any]) -> Bool {
        setupKeys.contains { (local[$0] as? Bool) ?? (local[$0] != nil) }
    }

    enum LaunchAction: Equatable {
        case none
        case seed(fromExistingInstall: Bool)
        case replace
        case restore
    }

    /// A setup with no joined marker predates the update, so it is the Default User's real one
    /// and wins over a copy another user started from scratch.
    static func launchAction(hasShared: Bool, sharedFromExistingInstall: Bool, hasLocalData: Bool,
                             joined: Bool) -> LaunchAction {
        guard hasShared else { return hasLocalData ? .seed(fromExistingInstall: !joined) : .none }
        if !sharedFromExistingInstall, hasLocalData, !joined { return .replace }
        return .restore
    }

    /// What to write into this user's defaults from the shared copy. Profile keys come along only
    /// when they are shared, or when this user has no profile of their own yet.
    static func restored(local: [String: Any], shared: [String: Any],
                         profilesPerUser: Bool) -> (set: [String: Any], remove: [String]) {
        let takesProfile = !profilesPerUser || local["selectedPlexUserId"] == nil
        func applies(_ key: String) -> Bool { isHousehold(key) && (takesProfile || !profileKeys.contains(key)) }
        let set = shared.filter { key, value in
            applies(key) && !(local[key].map { ($0 as AnyObject).isEqual(value) } ?? false)
        }
        let remove = local.keys.filter { applies($0) && shared[$0] == nil }.sorted()
        return (set, remove)
    }

    static func snapshot(_ local: [String: Any]) -> [String: Any] {
        local.filter { isHousehold($0.key) }
    }

    static func follows(matchSetting: Bool?, severalAppleTVUsers: Bool) -> Bool {
        (matchSetting ?? true) && severalAppleTVUsers
    }

    static func encode(values: [String: Any], fromExistingInstall: Bool) -> String? {
        let root: [String: Any] = ["version": 1, "fromExistingInstall": fromExistingInstall, "values": values]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func decode(_ blob: String) -> (values: [String: Any], fromExistingInstall: Bool)? {
        guard let root = try? PropertyListSerialization.propertyList(from: Data(blob.utf8), format: nil)
                as? [String: Any],
              let values = root["values"] as? [String: Any] else { return nil }
        return (values, root["fromExistingInstall"] as? Bool ?? false)
    }

    // MARK: - Runtime

    /// Set by the tvOS host: the Apple TV has more than one user and Rivulet runs as each.
    @MainActor static var severalAppleTVUsers = false
    /// A shared copy exists, so this install has run before even if this user's defaults are empty.
    @MainActor static private(set) var sharedCopyFound = false
    /// The setting is on and the Apple TV has several users.
    @MainActor static private(set) var profilesFollowUser = false

    @MainActor private static var defaults: UserDefaults?
    @MainActor private static var domain: String?
    @MainActor private static var sharedFromExistingInstall = false
    /// Keychain writes can take seconds, so a routine save waits its turn here, off the main thread.
    private static let writes = DispatchQueue(label: "com.rivulet.household-defaults", qos: .utility)
    /// Touched only on `writes`.
    nonisolated(unsafe) private static var lastSaved: String?
    @MainActor private static var pendingSave: Task<Void, Never>?

    @MainActor static var matchSetting: Bool {
        (defaults ?? .standard).object(forKey: matchKey) as? Bool ?? true
    }

    @MainActor static var profileKeychainScope: KeychainHelper.Scope {
        profilesFollowUser ? .thisUser : .household
    }

    /// Restores this user's defaults from the shared copy. Call before anything reads UserDefaults.
    @MainActor static func start(defaults: UserDefaults = .standard,
                                 domain: String? = Bundle.main.bundleIdentifier) {
        guard !KeychainHelper.householdAttributes.isEmpty, let domain, self.domain == nil else { return }
        self.defaults = defaults
        self.domain = domain
        let local = defaults.persistentDomain(forName: domain) ?? [:]
        let blob = KeychainHelper.get(keychainKey)
        let shared = blob.flatMap(decode)
        sharedCopyFound = blob != nil
        sharedFromExistingInstall = shared?.fromExistingInstall ?? false
        let matchSetting = (shared?.values[matchKey] ?? local[matchKey]) as? Bool
        profilesFollowUser = follows(matchSetting: matchSetting, severalAppleTVUsers: severalAppleTVUsers)

        let action = launchAction(hasShared: shared != nil, sharedFromExistingInstall: sharedFromExistingInstall,
                                  hasLocalData: hasSetup(local), joined: defaults.bool(forKey: joinedKey))
        switch action {
        case .none:
            break
        case .seed(let fromExistingInstall):
            sharedFromExistingInstall = fromExistingInstall
            save()
        case .replace:
            sharedFromExistingInstall = true
            save()
        case .restore:
            guard let shared else { break }
            let change = restored(local: local, shared: shared.values, profilesPerUser: profilesFollowUser)
            for (key, value) in change.set { defaults.set(value, forKey: key) }
            for key in change.remove { defaults.removeObject(forKey: key) }
            writes.sync { lastSaved = blob }
        }
        defaults.set(true, forKey: joinedKey)
        DiagLog.notice(.launch, "Household defaults: \(action), profiles per user \(profilesFollowUser)")

        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                               queue: .main) { _ in
            Task { @MainActor in scheduleSave() }
        }
    }

    /// Saves now. The host calls it on resign and terminate: a user switch ends the app.
    @MainActor static func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        save()
    }

    /// Turning it on keeps this user on their profile; turning it off makes it the household's.
    @MainActor static func setMatchesAppleTVUser(_ on: Bool) {
        (defaults ?? .standard).set(on, forKey: matchKey)
        let before = profileKeychainScope
        profilesFollowUser = follows(matchSetting: on, severalAppleTVUsers: severalAppleTVUsers)
        let after = profileKeychainScope
        if before != after {
            for account in profileKeychainPrefixes.flatMap({ KeychainHelper.accounts(withPrefix: $0) }) {
                guard let value = KeychainHelper.get(account, scope: before) else { continue }
                KeychainHelper.set(value, forKey: account, scope: after)
            }
        }
        flush()
    }

    @MainActor private static func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            pendingSave = nil
            guard let (values, fromExistingInstall) = currentValues() else { return }
            nonisolated(unsafe) let snapshot = values
            writes.async { write(snapshot, fromExistingInstall: fromExistingInstall) }
        }
    }

    /// Returns once written, after any save still in the queue.
    @MainActor private static func save() {
        guard let (values, fromExistingInstall) = currentValues() else { return }
        if writes.sync(execute: { write(values, fromExistingInstall: fromExistingInstall) }) { sharedCopyFound = true }
    }

    @MainActor private static func currentValues() -> (values: [String: Any], fromExistingInstall: Bool)? {
        guard let defaults, let domain else { return nil }
        return (snapshot(defaults.persistentDomain(forName: domain) ?? [:]), sharedFromExistingInstall)
    }

    /// Call on `writes`. True when the Keychain holds a new copy.
    @discardableResult
    private static func write(_ values: [String: Any], fromExistingInstall: Bool) -> Bool {
        guard let blob = encode(values: values, fromExistingInstall: fromExistingInstall),
              blob != lastSaved, KeychainHelper.set(blob, forKey: keychainKey) else { return false }
        lastSaved = blob
        return true
    }
}
