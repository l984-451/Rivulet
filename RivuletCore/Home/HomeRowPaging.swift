// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  A Home or library row: the server's first items (the head) and the pages scrolled in after them.
//  Every refresh brings a new head; the pages stay behind it.
//

import Foundation

nonisolated struct HomeRowPaging: Sendable {
    /// Read from the top rather than after the head: the head groups episodes and can leave out watched
    /// titles, so its count is not a position in the listing. Two heads long, so the first page has new items.
    static let firstPage = Page(offset: 0, limit: 48)
    /// Pages one scroll may read while they hold nothing new.
    static let pagesPerScroll = 5

    /// Whose items these are. A user, profile or server switch starts the row over (`refreshHead`).
    private(set) var owner: String
    private(set) var items: [MediaItem]
    /// Items that came from a page, the only ones that outlive a new head.
    private var paged: Set<MediaItemRef> = []
    private var head: Set<MediaItemRef>
    private var oneCardPerShow = false
    /// The provider listing's next page; nil at its end.
    private(set) var next: Page? = firstPage
    var totalSize: Int?
    var isLoading = false
    /// The end of a row the selected Plex server pages by hub key, which does not use `next`.
    var hasReachedEnd = false

    init(owner: String, head: [MediaItem]) {
        self.owner = owner
        items = head
        self.head = Set(head.map(\.ref))
    }

    /// Puts a refreshed head in front of the pages. An item the head holds now is the head's from here on.
    mutating func refreshHead(_ newHead: [MediaItem], owner newOwner: String) {
        guard newOwner == owner else {
            self = HomeRowPaging(owner: newOwner, head: newHead)
            return
        }
        let refs = Set(newHead.map(\.ref))
        // The listing moved with the head, and an item the head dropped is only in its first page.
        if refs != head { next = Self.firstPage }
        head = refs
        let cards = Set(newHead.map(card))
        paged.subtract(refs)
        items = newHead + items.filter { paged.contains($0.ref) && !cards.contains(card($0)) }
        paged.formIntersection(items.map(\.ref))
    }

    /// Appends what `page` adds to the row, and returns how many items that was.
    @discardableResult
    mutating func append(_ page: [MediaItem]) -> Int {
        var cards = Set(items.map(card))
        let new = page.filter { !$0.ref.itemID.isEmpty && cards.insert(card($0)).inserted }
        items += new
        paged.formUnion(new.map(\.ref))
        return new.count
    }

    /// The same for the provider page `requested`, and moves on to the one after it.
    @discardableResult
    mutating func append(_ page: PagedResult<MediaItem>, requested: Page, oneCardPerShow: Bool) -> Int {
        self.oneCardPerShow = oneCardPerShow
        // A new head during the request has already sent `next` back to the top.
        if next == requested { next = page.items.isEmpty ? nil : page.nextPage }
        return append(page.items)
    }

    /// What an item shares with the others that would repeat it in the row.
    private func card(_ item: MediaItem) -> String {
        oneCardPerShow ? item.showKey ?? "\(item.ref.providerID)|\(item.ref.itemID)" : item.ref.itemID
    }
}
