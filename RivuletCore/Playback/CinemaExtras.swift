// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// Trailers and pre-roll videos before a movie (#491). Plex chooses the clips and their order.
enum CinemaExtras {
    static let countKey = "cinemaTrailersCount"
    static let countOptions = 0...5
    static let preRollsKey = "playMoviePreRolls"
    static let defaultPlayPreRolls = false

    /// Number of cinema trailers to request. Zero trailers can still return pre-rolls.
    static var count: Int {
        min(max(UserDefaults.standard.integer(forKey: countKey), countOptions.lowerBound), countOptions.upperBound)
    }

    static var playPreRolls: Bool { SettingsStore.bool(preRollsKey, default: defaultPlayPreRolls) }

    /// Before the toggle, enabling trailers also enabled the server's pre-rolls on tvOS.
    static func migratePreRollPreference(in defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: preRollsKey) == nil else { return }
        defaults.set(defaults.integer(forKey: countKey) > 0, forKey: preRollsKey)
    }

    /// A movie started from its beginning, on its own. A resume or a playlist goes straight in.
    static func applies(type: String?, startOffset: TimeInterval?, inPlaylist: Bool, count: Int,
                        playPreRolls: Bool = false) -> Bool {
        (count > 0 || playPreRolls) && type == "movie" && !inPlaylist && (startOffset ?? 0) <= 0
    }
}
