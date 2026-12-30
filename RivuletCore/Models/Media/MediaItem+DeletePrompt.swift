// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

extension MediaItem {
    /// The delete alert's title. An episode names its show, season and number: its own title
    /// alone does not say which show is about to go.
    var deletePromptTitle: String {
        guard kind == .episode, let series = seriesTitle, !series.isEmpty else {
            return String(localized: "Delete \u{201C}\(title)\u{201D}?")
        }
        if let season = seasonNumber, let episode = episodeNumber {
            return String(localized: "Delete \u{201C}\(series) · S\(season), E\(episode) · \(title)\u{201D}?")
        }
        return String(localized: "Delete \u{201C}\(series) · \(title)\u{201D}?")
    }
}
