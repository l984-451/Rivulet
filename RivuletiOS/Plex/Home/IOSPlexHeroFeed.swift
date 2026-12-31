// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// A hero carousel over a stack of rows: Home, a library's Recommended page, and Discover.
/// The caller applies `iosPlexHeroChrome` with the same `heroItems` so the bar steps aside for the hero.
struct IOSPlexHeroFeed<Below: View>: View {
    let rows: [MediaHub]
    let heroItems: [MediaItem]
    var banners: [BrowseStore.FailedServer] = []
    let refresh: () async -> Void
    /// The hero's own lists (trending, watchlist) have arrived, so its first page will not change.
    var heroSettled = true
    /// Home's Year in Review card, under Continue Watching.
    var showsYearInReview = false
    /// Under the hub rows: Discover's own rows, which aren't hubs.
    @ViewBuilder let below: Below
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale
    @Environment(\.launchHeroReady) private var launchHeroReady
    /// While the hero sits under the bar, the bar's scroll edge blur stays off.
    @State private var heroUnderBar = true
    @State private var heroSelection: MediaItemRef?
    /// Hero pages drawn so far, until the launch splash has been told.
    @State private var shownHeroPages: Set<MediaItemRef> = []
    @State private var toldLaunch = false
    @State private var openYearInReview: YearInReviewSession?
    @State private var yearInReviewOnHome: YearInReviewSession?

    var body: some View {
        let hero = !heroItems.isEmpty
        GeometryReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    if hero {
                        // The scroll view keeps the top safe area (so pull to refresh sits below the bar);
                        // only the hero reaches up under it.
                        IOSPlexHomeHero(items: heroItems, size: fullSize(proxy), bleed: proxy.safeAreaInsets,
                                        selection: $heroSelection,
                                        onPageShown: toldLaunch ? nil : { _ = shownHeroPages.insert($0) })
                            .padding(.top, -proxy.safeAreaInsets.top)
                    }
                    ForEach(banners) { IOSServerFailureBanner(failure: $0) }
                    if showsYearInReview, !rows.contains(where: { $0.id == browse.continueWatchingHub?.id }) {
                        yearInReviewCard
                    }
                    ForEach(rows) { hub in
                        if hub.id == FavoriteChannelsRow.identifier {
                            IOSFavoriteChannelsRow()
                        } else {
                            IOSPlexShelfView(hub: hub)
                        }
                        if showsYearInReview, hub.id == browse.continueWatchingHub?.id { yearInReviewCard }
                    }
                    below
                }
                .padding(.bottom, 24)
            }
            .onScrollGeometryChange(for: Bool.self) { scroll in
                scroll.contentOffset.y + scroll.contentInsets.top < IOSPlexHomeHero.height(for: fullSize(proxy)) - 120
            } action: { _, under in heroUnderBar = under }
            .scrollEdgeEffectHidden(hero && heroUnderBar, for: .top)
            .refreshable { await refresh() }
            .task(id: hero ? heroItems.map { "\($0.ref.providerID)|\($0.ref.itemID)" } + ["\(heroPageWidth(proxy))"] : []) {
                if hero { await prefetchHero(width: heroPageWidth(proxy)) }
            }
            // The launch splash leaves once the hero it reveals is drawn, not merely downloaded.
            .onChange(of: heroSettled && heroItems.first.map { shownHeroPages.contains($0.id) } == true, initial: true) { _, drawn in
                guard drawn, !toldLaunch else { return }
                toldLaunch = true
                launchHeroReady()
            }
            .iosPlexAmbient(hero ? heroItems.first { $0.ref == heroSelection } ?? heroItems.first : nil)
        }
        .loadsYearInReview(into: $yearInReviewOnHome, when: showsYearInReview)
        // The pages' full-screen backdrops are slow the first time; load them before they open.
        .task(id: yearInReviewOnHome?.id) {
            guard let art = yearInReviewOnHome?.artwork else { return }
            for url in art.backdrops + art.posters { _ = await IOSArtworkCache.shared.image(for: url) }
        }
        .fullScreenCover(item: $openYearInReview) { session in
            YearInReviewPages(session: session) { IOSPlexImage(url: $0) }
        }
    }

    private var yearInReviewCard: some View {
        YearInReviewCard(session: $yearInReviewOnHome, margin: IOSShelfGeometry.leading) { openYearInReview = $0 }
    }

    /// Warms the hero pages' logos and art at the size the hero requests.
    /// Continue Watching cards warm their own look-ahead as they appear.
    private func prefetchHero(width: CGFloat) async {
        await browse.prefetchArtwork(heroItems.map {
            ($0, IOSItemArtwork.url(browse, item: $0, kind: .backdrop, width: width, aspectRatio: 16 / 9, scale: displayScale))
        })
    }

    private func heroPageWidth(_ proxy: GeometryProxy) -> CGFloat {
        IOSPlexHomeHero.pageWidth(proxy.size.width, bleed: proxy.safeAreaInsets)
    }

    private func fullSize(_ proxy: GeometryProxy) -> CGSize {
        CGSize(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.top)
    }
}

extension IOSPlexHeroFeed where Below == EmptyView {
    init(rows: [MediaHub], heroItems: [MediaItem], banners: [BrowseStore.FailedServer] = [],
         refresh: @escaping () async -> Void, heroSettled: Bool = true, showsYearInReview: Bool = false) {
        self.init(rows: rows, heroItems: heroItems, banners: banners, refresh: refresh, heroSettled: heroSettled,
                  showsYearInReview: showsYearInReview, below: { EmptyView() })
    }
}

extension View {
    /// With a hero the title goes and the bar turns clear over the artwork.
    func iosPlexHeroChrome(hero: Bool, title: String) -> some View {
        navigationTitle(hero ? "" : title)
            .navigationBarTitleDisplayMode(hero ? .inline : .large)
            .toolbar(removing: hero ? .title : nil)
            .toolbarBackgroundVisibility(hero ? .hidden : .automatic, for: .navigationBar)
    }
}
