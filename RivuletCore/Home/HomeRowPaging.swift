// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  A Home row of a Jellyfin or Emby library holds its first 24 titles. Scrolling to its end asks
//  the server for the next page, which this decides: where it starts, what is new in it, and
//  whether the row has ended.
//

import Foundation

nonisolated enum HomeRowPaging {
    static let pageSize = 24

    /// The page after what the row holds: its items so far are the pages before it.
    static func nextPage(loaded: Int) -> Page { Page(offset: loaded, limit: pageSize) }

    /// What a page adds to the row. The row has ended when the server has no page after it, when
    /// the page came back short, or when it held nothing new. Items already in the row are left out
    /// (a refresh can shift the list under the offset).
    static func append(loaded: [MediaItem], page: PagedResult<MediaItem>, requested: Page)
    -> (items: [MediaItem], reachedEnd: Bool) {
        var seen = Set(loaded.map(\.ref.itemID))
        let fresh = page.items.filter { !$0.ref.itemID.isEmpty && seen.insert($0.ref.itemID).inserted }
        let ended = page.nextPage == nil || page.items.count < requested.limit || fresh.isEmpty
        return (fresh, ended)
    }
}
