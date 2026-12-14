// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

nonisolated struct FeaturedShelfLayout {
    static let minimumWidth: CGFloat = 320
    let compact: Bool

    let columns: Int
    let tileWidth: CGFloat
    let gap: CGFloat

    init(width: CGFloat, margin: CGFloat, minimum: CGFloat = Self.minimumWidth, compactHeight: Bool = false) {
        compact = compactHeight || width < 560
        let available = width - margin - (compact ? 52 : 50)
        let regularGap: CGFloat = 20
        columns = min(3, max(1, Int(available / (minimum + regularGap))))
        gap = width < 600 || (!compact && columns == 1) ? 12 : regularGap
        let content = max(0, width - 2 * margin)
        let tile: CGFloat
        if columns > 1 {
            tile = available / CGFloat(columns) - gap
        } else {
            tile = compact ? content : min(content, max(minimum, content * 0.625))
        }
        tileWidth = min(520, tile)
    }

    init(desktopWidth width: CGFloat, margin: CGFloat) {
        compact = false
        gap = 20
        // Column changes follow the content width independently of the page margin.
        columns = max(1, Int((width - 40) / Self.minimumWidth))
        let available = width - margin - 20
        tileWidth = max(0, min(520, available / CGFloat(columns) - gap))
    }

    func pageStart(_ proposed: Int, itemCount: Int) -> Int {
        min(max(0, proposed), max(0, itemCount - columns))
    }

    static func scrollEdges(in scroll: ScrollGeometry) -> Edge.Set {
        let offset = scroll.contentOffset.x + scroll.contentInsets.leading
        let end = max(0, scroll.contentSize.width - scroll.containerSize.width)
        var edges: Edge.Set = []
        if offset <= 0.5 { edges.insert(.leading) }
        if offset >= end - 0.5 { edges.insert(.trailing) }
        return edges
    }

    func leadingIndex(at offset: CGFloat, itemCount: Int) -> Int {
        guard tileWidth > 0 else { return 0 }
        return pageStart(Int((offset / (tileWidth + gap)).rounded()), itemCount: itemCount)
    }
}

struct FeaturedShelfPages {
    private static let lookahead = 4

    static func neighbors(of item: MediaItem, in items: [MediaItem]) -> (artwork: [MediaItem], logos: [MediaItem]) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return ([], []) }
        let logoRange = lookahead * 2
        let upcoming = items[(index + 1)...].prefix(logoRange)
        let previous = items[..<index].reversed().prefix(logoRange)
        let nearby = Array(upcoming.prefix(lookahead)) + previous.prefix(2)
        let farther = Array(upcoming.dropFirst(lookahead)) + previous.dropFirst(2)
        return (nearby, nearby + farther)
    }

    struct Feed: Equatable {
        let hubID: String
        let providerID: String
        let pagingKey: String?
        let itemIDs: [MediaItemRef]
        let refresh: Int

        init(_ hub: MediaHub) {
            hubID = hub.id
            providerID = hub.providerID
            pagingKey = hub.pagingKey
            itemIDs = hub.items.map(\.id)
            refresh = hub.featuredRefresh
        }
    }

    private static let batchSize = 24
    private static let pagingThreshold = lookahead + 2
    private struct Refresh {
        let request: Page
        var items: [MediaItem] = []
    }

    private(set) var extra: [MediaItem] = []
    private var refresh: Refresh?
    private var loadedThrough: Int?
    private(set) var failedPage: Page?
    private var reachedEnd = false

    private func tail(of hub: MediaHub) -> ArraySlice<MediaItem> {
        (extra.isEmpty ? hub.items : extra).suffix(Self.pagingThreshold)
    }

    func page(for hub: MediaHub, approaching item: MediaItem) -> Page? {
        guard hub.pagingKey != nil, tail(of: hub).contains(where: { $0.id == item.id }) else { return nil }
        if let failedPage { return failedPage }
        guard !reachedEnd else { return nil }
        return Page(offset: loadedThrough ?? hub.items.count, limit: Self.batchSize)
    }

    mutating func reload(from old: Feed, to new: Feed, pending: Page?, visible: Set<MediaItemRef> = []) -> Page? {
        guard old.hubID == new.hubID, old.providerID == new.providerID, new.pagingKey != nil else {
            self = Self()
            return nil
        }
        let requested = refresh?.request ?? pending ?? failedPage
        refresh = nil
        guard loadedThrough != nil || requested != nil ||
              new.itemIDs.suffix(Self.pagingThreshold).contains(where: visible.contains) else { return nil }
        let start = new.itemIDs.count
        let end = max(loadedThrough ?? 0, requested.map { $0.offset + $0.limit } ?? 0)
        if old.pagingKey != new.pagingKey {
            self = Self()
        } else if old.itemIDs != new.itemIDs {
            let promoted = Set(new.itemIDs)
            extra.removeAll { promoted.contains($0.id) }
        }
        let count = max(end - start, extra.count)
        return Page(offset: start, limit: count > 0 ? count : Self.batchSize)
    }

    @discardableResult
    mutating func apply(_ result: PagedResult<MediaItem>?, request: Page, hub: MediaHub,
                        visible: Set<MediaItemRef> = []) -> Page? {
        guard let result else {
            failedPage = refresh?.request ?? request
            refresh = nil
            return nil
        }
        failedPage = nil
        let receivedThrough = request.offset + result.items.count
        let next = result.nextPage.flatMap { page in
            !result.items.isEmpty && page.offset > request.offset && page.offset < result.total ? page : nil
        }
        // A server can cap a refresh spanning several pages. Keep the old cards until the replacement is complete.
        if request.offset == hub.items.count, !extra.isEmpty { refresh = Refresh(request: request) }
        if let range = refresh?.request {
            let end = min(range.offset + range.limit, result.total)
            if receivedThrough < end, next == nil {
                failedPage = range
                refresh = nil
                return nil
            }
            refresh?.items.append(contentsOf: result.items)
            if let next, next.offset < end {
                return Page(offset: next.offset, limit: min(Self.batchSize, end - next.offset))
            }
            extra.removeAll()
        }
        let items = refresh?.items ?? result.items
        refresh = nil
        var seen = Set(hub.items.lazy.map(\.id))
        seen.formUnion(extra.lazy.map(\.id))
        let additions = items.uniqued(excluding: seen)
        extra.append(contentsOf: additions)
        loadedThrough = next?.offset ?? receivedThrough
        reachedEnd = next == nil
        // A refresh can reuse the visible cards without another onAppear.
        guard let next, additions.isEmpty || tail(of: hub).contains(where: { visible.contains($0.id) }) else { return nil }
        return Page(offset: next.offset, limit: Self.batchSize)
    }
}

struct FeaturedShelf<Content: View>: View {
    let hub: MediaHub
    @ViewBuilder let content: ([MediaItem], FeaturedLogos, (() -> Void)?, @escaping (MediaItem, Bool) -> Void) -> Content

    @EnvironmentObject private var browse: BrowseStore
    @State private var pages = FeaturedShelfPages()
    @State private var logos = FeaturedLogos()
    @State private var visible = Set<MediaItemRef>()

    private struct Request: Equatable {
        let feed: FeaturedShelfPages.Feed
        let page: Page
    }

    @State private var request: Request?

    private func retry(for feed: FeaturedShelfPages.Feed) -> (() -> Void)? {
        guard request == nil, let page = pages.failedPage else { return nil }
        return {
            guard request == nil, pages.failedPage == page else { return }
            request = Request(feed: feed, page: page)
        }
    }

    var body: some View {
        let feed = FeaturedShelfPages.Feed(hub)
        content((hub.items + pages.extra).uniqued(), logos, retry(for: feed)) { item, isVisible in
            guard isVisible else {
                visible.remove(item.id)
                return
            }
            visible.insert(item.id)
            if request == nil, let page = pages.page(for: hub, approaching: item) {
                request = Request(feed: feed, page: page)
            }
        }
        .onDisappear { logos.cancelPending() }
        .onChange(of: feed) { old, new in
            let page = pages.reload(from: old, to: new, pending: request?.page, visible: visible)
            request = page.map { Request(feed: new, page: $0) }
        }
        .task(id: request) {
            guard let active = request, active.feed == feed else { return }
            let result = try? await browse.provider(for: hub.providerID)?.hubPage(hub, page: active.page)
            guard !Task.isCancelled, active == request else { return }
            let next = pages.apply(result, request: active.page, hub: hub, visible: visible)
            request = next.map { Request(feed: feed, page: $0) }
        }
    }
}
