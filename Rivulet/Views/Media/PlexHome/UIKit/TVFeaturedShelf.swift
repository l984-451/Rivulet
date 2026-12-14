// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

extension CachedHomeHub {
    func featuredHub(provider: MediaProviderKind, refresh: Int) -> MediaHub? {
        guard PlexHub.isFeaturedHub(hubIdentifier, isContinueWatching: isContinueWatching, provider: provider),
              let providerID = items.first?.ref.providerID else { return nil }
        let key = PlexHub(hubIdentifier: hubIdentifier, key: hubKey).pagingKey
        return MediaHub(id: id, providerID: providerID, title: title, style: .featured,
                        items: items, pagingKey: key, featuredRefresh: refresh)
    }
}

private extension MediaHub {
    func withProviderID(_ id: String) -> Self {
        guard providerID != id else { return self }
        return MediaHub(id: self.id, providerID: id, title: title, style: style,
                        items: items.map { $0.withProviderID(id) }, pagingKey: pagingKey,
                        isPromoted: isPromoted, featuredRefresh: featuredRefresh)
    }
}

/// Bridges UIKit's shelf display callbacks to the same paging rules as SwiftUI.
@MainActor
final class TVFeaturedShelf {
    private var hub: MediaHub
    private var pages = FeaturedShelfPages()
    private var pending: Page?
    private var task: Task<Void, Never>?
    private let registry: MediaProviderRegistry
    private let secondaryProviderID: String?
    private let visible: () -> Set<MediaItemRef>
    private let onChange: () -> Void
    private(set) var total: Int?

    init(hub: MediaHub, registry: MediaProviderRegistry, secondaryProviderID: String? = nil,
         visible: @escaping () -> Set<MediaItemRef>, onChange: @escaping () -> Void) {
        self.hub = hub.withProviderID(secondaryProviderID ?? registry.plexProvider?.id ?? hub.providerID)
        self.registry = registry
        self.secondaryProviderID = secondaryProviderID
        self.visible = visible
        self.onChange = onChange
    }

    deinit { task?.cancel() }

    // Paging uses one stable ID across connection changes. Card actions need the live provider.
    var items: [MediaItem] {
        let cards = (hub.items + pages.extra).uniqued()
        guard secondaryProviderID == nil, let id = registry.plexProvider?.id, id != hub.providerID else { return cards }
        return cards.map { $0.withProviderID(id) }
    }

    private var visiblePageIDs: Set<MediaItemRef> {
        Set(visible().map { MediaItemRef(providerID: hub.providerID, itemID: $0.itemID) })
    }

    var isLoading: Bool { pending != nil }

    func update(_ updated: MediaHub) {
        let old = FeaturedShelfPages.Feed(hub)
        // Restoring a session or changing connection can give the same Plex server another ID.
        hub = updated.withProviderID(hub.providerID)
        let new = FeaturedShelfPages.Feed(hub)
        guard old != new else { return }
        task?.cancel()
        total = nil
        load(pages.reload(from: old, to: new, pending: pending, visible: visiblePageIDs))
    }

    func willDisplay(_ item: MediaItem) {
        guard pending == nil, let page = pages.page(for: hub, approaching: item.withProviderID(hub.providerID)) else { return }
        load(page)
        onChange()
    }

    private func load(_ page: Page?) {
        pending = page
        guard let page else { return }
        task = Task { [weak self, hub, registry, secondaryProviderID] in
            guard !Task.isCancelled else { return }
            let provider = if let secondaryProviderID { registry.provider(for: secondaryProviderID) } else { registry.plexProvider }
            var result = try? await provider?.hubPage(hub, page: page)
            guard let self, !Task.isCancelled else { return }
            if let response = result, provider?.id != hub.providerID {
                result = PagedResult(items: response.items.map { $0.withProviderID(hub.providerID) },
                                     total: response.total, nextPage: response.nextPage)
            }
            if let result { total = result.total }
            load(pages.apply(result, request: page, hub: hub, visible: visiblePageIDs))
            onChange()
        }
    }
}
