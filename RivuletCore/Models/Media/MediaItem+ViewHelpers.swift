// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MediaItem+ViewHelpers.swift
//  Rivulet
//
//  Convenience computed properties used by views that display episode/season
//  cards. These are pure derivations from the fields already on MediaItem;
//  no network calls, no backend knowledge.
//

import Foundation

extension MediaItem {
    // MARK: - Watch State Helpers

    /// True when the item has been started but not finished.
    var isInProgress: Bool {
        WatchProgressPolicy.hasResumePoint(offsetSeconds: userState.viewOffset,
                                          runtimeSeconds: runtime)
    }

    /// True when the item has been fully watched (isPlayed flag from provider).
    var isWatched: Bool { userState.isPlayed }

    /// Nothing left to watch: played, no resume point (a rewatch in progress is not finished), and
    /// for a show or season every episode played.
    var isFullyWatched: Bool {
        guard userState.isPlayed, !isInProgress else { return false }
        guard let progress = childProgress, progress.unplayedOnly != true else { return true }
        return progress.total > 0 && progress.played >= progress.total
    }

    /// Fractional watch progress [0, 1], or nil if not started.
    var watchProgress: Double? {
        WatchProgressPolicy.progress(offsetSeconds: userState.viewOffset,
                                     runtimeSeconds: runtime)
    }

    // MARK: - Formatting

    /// Human-readable duration derived from `runtime` (seconds).
    var durationFormatted: String? {
        guard let runtime else { return nil }
        let totalMinutes = Int(runtime / 60)
        guard totalMinutes > 0 else { return nil }
        if totalMinutes >= 60 {
            let h = totalMinutes / 60
            let m = totalMinutes % 60
            return m > 0 ? String(localized: "\(h)h \(m)m") : String(localized: "\(h)h")
        }
        return String(localized: "\(totalMinutes)m")
    }

    /// Time left at the resume point, in `durationFormatted`'s form; nil without a runtime or progress.
    var remainingFormatted: String? {
        guard let runtime, watchProgress != nil else { return nil }
        let minutes = max(1, Int(((runtime - userState.viewOffset) / 60).rounded()))
        if minutes >= 60 {
            let h = minutes / 60, m = minutes % 60
            return m > 0 ? String(localized: "\(h)h \(m)m") : String(localized: "\(h)h")
        }
        return String(localized: "\(minutes)m")
    }

    /// "S01E03"-style label for episodes; nil for non-episodes.
    var episodeString: String? {
        guard kind == .episode,
              let s = seasonNumber,
              let e = episodeNumber else { return nil }
        return String(localized: "S\(String(format: "%02d", s))E\(String(format: "%02d", e))")
    }
}

extension AttributedString {
    /// A summary led by a bold label ("S2, E4"), for one `Text` instead of two joined with `+`.
    init(boldPrefix prefix: String, _ text: String) {
        var bold = AttributedString(prefix)
        bold.inlinePresentationIntent = .stronglyEmphasized
        self = bold + AttributedString(text)
    }
}
