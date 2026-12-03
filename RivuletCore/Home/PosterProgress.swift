// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// Progress on Posters: the watch-progress bar on posters you've started, on Home, in
/// libraries and wherever else posters show. Continue Watching always shows its progress,
/// so turning this off keeps the other posters clean. On by default; synced (`SyncCatalog`).
enum PosterProgress {
    static let key = "showPosterProgress"
    static let defaultValue = true

    static func isShown(defaults: UserDefaults = .standard) -> Bool {
        (defaults.object(forKey: key) as? Bool) ?? defaultValue
    }
}
