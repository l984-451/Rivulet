// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

extension JellyfinProvider {
    /// From the Playback Reporting plugin (`PlaybackReporting`).
    func yearInReview(_ year: Int) async -> YearInReview? {
        await PlaybackReporting.yearInReview(year: year, userID: userID, run: { sql in
            try await self.client.post("user_usage_stats/submit_custom_query",
                                       body: PlaybackReporting.Query(customQueryString: sql))
        }, items: { ids in
            var items: [MediaItem] = []
            for start in stride(from: 0, to: ids.count, by: 200) {
                let result: JFQueryResult? = try? await self.client.get("Items", [
                    URLQueryItem(name: "ids", value: ids[start..<min(start + 200, ids.count)].joined(separator: ",")),
                    Self.listFields
                ])
                items += await self.map(result?.items)
            }
            return items
        })
    }
}
