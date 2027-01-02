// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// The optional cross-server Movies and TV Shows catalogs. Off until the viewer opts in.
nonisolated enum CombinedLibrarySettings {
    static let key = "combinedLibrariesEnabled"
    static let changedNotification = Notification.Name("rivulet.combinedLibrariesEnabled.changed")

    static func isOn(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? false
    }

    static func set(_ on: Bool, defaults: UserDefaults = .standard) {
        guard isOn(defaults: defaults) != on else { return }
        defaults.set(on, forKey: key)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Honor the shared sidebar keys and the exact current tvOS profile/provider scope.
    static func isLibraryVisible(_ library: MediaLibrary, accountID: String? = nil,
                                 defaults: UserDefaults = .standard) -> Bool {
        let key = SidebarLibraryVisibility.key(for: library)
        if defaults.stringArray(forKey: profileKey("hiddenSidebarLibraries", defaults: defaults))?.contains(key) == true {
            return false
        }
        if defaults.stringArray(forKey: profileKey("hiddenLibraryKeys", defaults: defaults))?.contains(key) == true {
            return false
        }
        let providerKey = "hiddenLibraryKeys_provider_\(library.providerID)" + (accountID.map { "_\($0)" } ?? "")
        return defaults.stringArray(forKey: providerKey)?.contains(key) != true
    }

    private static func profileKey(_ base: String, defaults: UserDefaults) -> String {
        guard let userID = defaults.object(forKey: PlexProfileSession.savedUserIDKey) as? Int else { return base }
        return "\(base)_user_\(userID)"
    }
}
