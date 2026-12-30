// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Security
import TVServices
import UIKit

/// Rivulet runs as each Apple TV user (`runs-as-current-user-with-user-independent-keychain`),
/// so sign-ins and settings go through the Keychain every user shares.
enum AppleTVUsers {
    /// The first thing a launch does: the restore must come before any read of UserDefaults.
    static func install() {
        KeychainHelper.householdAttributes = [kSecUseUserIndependentKeychain as String: true]
        HouseholdDefaults.severalAppleTVUsers = TVUserManager().shouldStorePreferencesForCurrentUser
        HouseholdDefaults.start()
        // A user switch ends the app, so the outgoing user's changes are saved on the way out.
        for name in [UIApplication.willResignActiveNotification, UIApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { HouseholdDefaults.flush() }
            }
        }
    }
}
