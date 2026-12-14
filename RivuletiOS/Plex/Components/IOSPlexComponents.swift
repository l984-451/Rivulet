// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI
import UIKit

// MARK: - Artwork

/// Remote image through IOSArtworkCache. A cached image is in place on the
/// first frame, so recreated tiles do not flash; a new URL keeps the old
/// image until its replacement arrives.
struct IOSPlexImage: View {
    let url: URL?
    @State private var image: UIImage?
    @Environment(\.onArtworkShown) private var onArtworkShown

    init(url: URL?) {
        self.url = url
        _image = State(initialValue: url.flatMap(IOSArtworkCache.shared.cachedImage(for:)))
    }

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: url) {
                guard let url else { return }
                if let cached = IOSArtworkCache.shared.cachedImage(for: url) {
                    image = cached
                    onArtworkShown?()
                    return
                }
                guard let loaded = await IOSArtworkCache.shared.image(for: url), !Task.isCancelled else { return }
                // Shown once its fade-in has finished, not when it starts.
                withAnimation(.easeOut(duration: 0.2)) { image = loaded } completion: { onArtworkShown?() }
            }
    }
}

extension EnvironmentValues {
    /// Called when an `IOSPlexImage` below has its artwork on screen (the launch splash waits on the hero's).
    @Entry var onArtworkShown: (() -> Void)?
    @Entry fileprivate var compactFeaturedCards = false
}

/// An item's artwork, transcoded to the pixel size the tile draws at. Widths
/// round up to 120px steps so nearby tile sizes share one cache entry.
struct IOSPlexArtwork: View {
    let item: PlexMetadata
    let kind: PlexSession.ArtworkKind
    /// Display width in points.
    let width: CGFloat
    /// Width over height of the requested image.
    let aspectRatio: CGFloat
    @EnvironmentObject private var plex: PlexSession
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        IOSPlexImage(url: Self.url(plex, item: item, kind: kind, width: width, aspectRatio: aspectRatio, scale: displayScale))
    }

    /// The exact URL this view requests, so a prefetch warms the same cache entry.
    static func url(_ plex: PlexSession, item: PlexMetadata, kind: PlexSession.ArtworkKind,
                    width: CGFloat, aspectRatio: CGFloat, scale: CGFloat) -> URL? {
        let pixels = ArtworkSizing.pixelLength(width, scale: scale)
        return plex.artworkURL(for: item, kind: kind, width: pixels, height: Int(CGFloat(pixels) / aspectRatio))
    }
}

/// A MediaItem's artwork, resized by its server to the pixel size the tile draws at.
struct IOSItemArtwork: View {
    let item: MediaItem
    let kind: BrowseStore.ArtworkKind
    /// Display width in points.
    let width: CGFloat
    /// Width over height of the requested image.
    let aspectRatio: CGFloat
    /// The Home hero: a backdrop with the title baked in is swapped for a textless TMDB one (#450).
    var swapsTitledBackdrop = false
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale
    @State private var textless: (from: URL, to: URL)?

    private var url: URL? { Self.url(browse, item: item, kind: kind, width: width, aspectRatio: aspectRatio, scale: displayScale) }

    var body: some View {
        let url = url
        let swap = url.flatMap { HeroTextlessBackdrop.cached($0) } ?? (textless?.from == url ? textless?.to : nil)
        IOSPlexImage(url: swap ?? url)
            .task(id: url) { await swapIfTitled(url) }
    }

    private func swapIfTitled(_ url: URL?) async {
        guard swapsTitledBackdrop, let url, let tmdb = item.heroTMDB, HeroTextlessBackdrop.cached(url) == nil else { return }
        let swap = await HeroTextlessBackdrop.resolve(
            backdrop: url, logo: await browse.logoURL(for: item), title: item.showTitle, tmdb: tmdb, size: "w1280"
        ) { await IOSArtworkCache.shared.image(for: $0)?.cgImage }
        guard !Task.isCancelled, let swap else { return }
        textless = (url, swap)
    }

    /// The exact URL this view requests, so a prefetch warms the same cache entry.
    /// Widths round up to 120px steps so nearby tile sizes share one cache entry.
    static func url(_ browse: BrowseStore, item: MediaItem, kind: BrowseStore.ArtworkKind,
                    width: CGFloat, aspectRatio: CGFloat, scale: CGFloat) -> URL? {
        let pixels = ArtworkSizing.pixelLength(width, scale: scale)
        return browse.artworkURL(for: item, kind: kind, width: pixels, height: Int(CGFloat(pixels) / aspectRatio))
    }
}

/// Clear logo with a text fallback. Always drawn over a dark scrim, so white.
/// A logo already in the caches draws on the first frame, with no fade.
struct IOSPlexResolvedLogo: View {
    let item: MediaItem
    let fallbackTitle: String
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    let fallbackFont: Font
    let alignment: Alignment
    let textAlignment: TextAlignment
    /// Sizes the logo to this area by its own aspect, as tvOS cards do, so wide
    /// and tall logos read the same weight. Nil fills the max box.
    var targetArea: CGFloat?

    @EnvironmentObject private var browse: BrowseStore
    @State private var loaded: (identity: String, image: UIImage)?

    private var sourceIdentity: String {
        "\(item.logoOwner.providerID)|\(item.logoOwner.itemID)|\(item.artwork.logo?.absoluteString ?? "")"
    }

    var body: some View {
        let cached = browse.cachedLogoURL(for: item).flatMap(IOSArtworkCache.shared.cachedImage(for:))
        let logo = cached ?? (loaded?.identity == sourceIdentity ? loaded?.image : nil)
        ZStack(alignment: alignment) {
            if let logo {
                let size = logoSize(logo)
                Image(uiImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: size.width, maxHeight: size.height)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                    .transition(.opacity)
            } else {
                // Leaves at once, so it never shows under the logo fading in.
                Text(fallbackTitle)
                    .font(fallbackFont)
                    .lineLimit(2)
                    .multilineTextAlignment(textAlignment)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: alignment)
        .animation(.easeInOut(duration: 0.2), value: logo != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fallbackTitle)
        .accessibilityAddTraits(.isHeader)
        .task(id: sourceIdentity) {
            let identity = sourceIdentity
            guard let url = await browse.logoURL(for: item),
                  !Task.isCancelled,
                  let image = await IOSArtworkCache.shared.image(for: url),
                  !Task.isCancelled else { return }
            loaded = (identity, image)
        }
    }

    private func logoSize(_ image: UIImage) -> CGSize {
        guard let targetArea, image.size.height > 0 else { return CGSize(width: maxWidth, height: maxHeight) }
        let ratio = image.size.width / image.size.height
        return CGSize(width: min((targetArea * ratio).squareRoot(), maxWidth),
                      height: min((targetArea / ratio).squareRoot(), maxHeight))
    }
}

// MARK: - Watch state

extension View {
    /// Progress bar along the bottom, or the watched check when there is no bar. A show with
    /// episodes left wears their count instead (#658).
    func plexWatchState(_ item: MediaItem, style: MediaBadges.Style = .watchOnly) -> some View {
        let featured = style == .featured
        return overlay(alignment: .bottom) {
            if let fraction = item.progressBarFraction {
                let bar = ProgressView(value: fraction).tint(.white)
                if featured {
                    bar.padding(.horizontal, 18)
                        .padding(.bottom, 14)
                } else {
                    bar.padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.35), in: Capsule())
                        .padding(6)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            MediaBadges(item: item, style: style, checkmarkFont: featured ? .title3 : .subheadline)
                .padding(featured ? 14 : 6)
        }
    }
}

// MARK: - Tiles

/// Sizes a tile from a known width, or keeps the aspect ratio when the
/// parent decides the width (grid columns, search rows).
struct TileSize: ViewModifier {
    let width: CGFloat?
    let ratio: CGFloat

    func body(content: Content) -> some View {
        if let width {
            content.frame(width: width, height: width / ratio)
        } else {
            content.aspectRatio(ratio, contentMode: .fit)
        }
    }
}

struct IOSPlexPosterCard: View {
    let item: MediaItem
    /// Fixed tile width, or nil to fill what the parent offers.
    var width: CGFloat? = nil
    /// The width the image is requested at when `width` is nil (a grid column).
    var imageWidth: CGFloat? = nil
    var showsCaption = true

    private var ratio: CGFloat { item.isMusicItem ? 1 : 2 / 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            IOSItemArtwork(
                item: item,
                kind: item.isMusicItem ? .thumb : .poster,
                width: width ?? imageWidth ?? 180,
                aspectRatio: ratio
            )
            .modifier(TileSize(width: width, ratio: ratio))
            .plexWatchState(item, style: .poster)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .tileHover(cornerRadius: 10)
            .plexZoomSource(item)

            if showsCaption {
                Text(item.kind == .episode ? item.showTitle : item.displayTitle)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                if let caption = item.kind == .episode ? item.episodeCode : item.subtitle {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.showTitle, item.kind == .episode ? item.episodeCode : nil, edition]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(item.watchStateDescription)
    }

    /// Plex edition ("Director's Cut"), so two editions sharing a poster tell apart (#413).
    private var edition: String? { MediaItem.shortEdition(item.editionTitle) }
}

/// Continue Watching, the tvOS card: art at the Apple TV app's ~1.29:1, the
/// logo placed as on tvOS, and a play icon, progress and "S2, E5 · 12 min left" along
/// the bottom over a soft blur band.
struct IOSPlexContinueCard: View {
    /// The tvOS Continue Watching card's ratio (`MediaRowMetrics`).
    static let aspectRatio: CGFloat = 357 / 277

    let item: MediaItem
    let width: CGFloat

    @EnvironmentObject private var browse: BrowseStore
    /// The art already shows the title (#450), keyed by the art it was read from.
    @State private var artShowsTitle: (art: URL, shows: Bool)?
    @State private var signals = ContinueWatchingCardCompositor.Signals.none
    @State private var logoSize: CGSize?

    private var height: CGFloat { width / Self.aspectRatio }

    /// The title rests leading on the floor and moves clear of faces and busy art, as on tvOS.
    private var placedLogo: some View {
        let size = logoSize ?? browse.cachedLogoURL(for: item).flatMap(IOSArtworkCache.shared.cachedImage(for:))?.size
        let placed = ContinueWatchingTitlePlacer.titleRect(card: CGSize(width: width, height: height), signals: signals, logoSize: size)
        return IOSPlexResolvedLogo(
            item: item,
            fallbackTitle: item.showTitle,
            maxWidth: placed.rect.width,
            maxHeight: placed.rect.height,
            fallbackFont: .title3.bold(),
            alignment: placed.side == .leading ? .leading : .trailing,
            textAlignment: placed.side == .leading ? .leading : .trailing
        )
        .frame(width: placed.rect.width, height: placed.rect.height)
        .offset(x: placed.rect.minX, y: placed.rect.minY)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(hidesLogo ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: hidesLogo)
    }

    /// The whole backdrop at the size tvOS reads it, not the card's crop.
    private var checkedArt: URL? { browse.artworkURL(for: item, kind: .backdrop, width: 900, height: 506) }

    private var hidesLogo: Bool {
        guard let art = checkedArt else { return false }
        if let checked = artShowsTitle, checked.art == art { return checked.shows }
        return ArtworkTitleCheck.known(ArtworkTitleCheck.key(still: art, title: item.showTitle)) ?? false
    }

    private var info: String {
        [item.episodeCode, item.timeLeftText ?? item.runtimeText ?? item.year.map(String.init)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var body: some View {
        ZStack {
            IOSItemArtwork(item: item, kind: .backdrop, width: width, aspectRatio: Self.aspectRatio)
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .init(x: 0.5, y: 0.45)))
                .frame(height: height * 0.25)
                .frame(maxHeight: .infinity, alignment: .bottom)
            placedLogo
            infoBar
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .frame(width: width, height: height)
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .tileHover(cornerRadius: 12)
        .plexZoomSource(item)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.showTitle, item.episodeCode].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(item.watchStateDescription)
        .task(id: checkedArt) { await checkArt() }
        .task(id: checkedArt) { await analyseArt() }
    }

    private func analyseArt() async {
        guard let art = checkedArt else { return }
        if let logo = await browse.logoURL(for: item) { logoSize = await IOSArtworkCache.shared.image(for: logo)?.size }
        let found = await ContinueWatchingTitlePlacer.signals(key: art.absoluteString) {
            await IOSArtworkCache.shared.image(for: art)?.cgImage
        }
        guard !Task.isCancelled else { return }
        signals = found
    }

    private func checkArt() async {
        guard let art = checkedArt else { return }
        let logo = await browse.logoURL(for: item)
        let title = item.showTitle
        let shows = await ArtworkTitleCheck.answer(ArtworkTitleCheck.key(still: art, title: title), title: title) {
            guard let still = await IOSArtworkCache.shared.image(for: art)?.cgImage else { return nil }
            guard let logo else { return (still, nil) }
            guard let image = await IOSArtworkCache.shared.image(for: logo)?.cgImage else { return nil }
            return (still, image)
        }
        guard !Task.isCancelled else { return }
        artShowsTitle = (art, shows)
    }

    private var infoBar: some View {
        HStack(spacing: 6) {
            if let fraction = item.progressBarFraction {
                Image(systemName: "play.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Capsule()
                    .fill(.white.opacity(0.3))
                    .frame(width: 32, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white).frame(width: 32 * fraction)
                    }
            }
            Text(info)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
        }
        .shadow(color: .black.opacity(0.3), radius: 2)
    }
}

// MARK: - Shelves

/// A See All destination: one hub, paged through its own key.
struct IOSPlexHubRoute: Hashable {
    let hub: MediaHub

    /// Continue Watching is merged across servers, and a literal id list is a
    /// fixed set, so neither pages (`MediaHub.pagingKey`).
    var pages: Bool { hub.pagingKey != nil }

    /// Only the merged row, which has no server; a library's own in-progress row keeps its items.
    var isContinueWatching: Bool { hub.id == BrowseStore.continueWatchingID && hub.providerID.isEmpty }
}

/// "Title ›" heading that pushes the full grid.
struct IOSPlexShelfHeader: View {
    let title: String
    var route: IOSPlexHubRoute?
    /// The row's server, named while more than one is signed in, as on tvOS.
    var badge: String?

    var body: some View {
        Group {
            if let route {
                NavigationLink(value: route) { label(chevron: true) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows all")
            } else {
                label(chevron: false)
            }
        }
    }

    private func label(chevron: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.title3.bold())
            if let badge {
                Text(badge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: .capsule)
                    .padding(.leading, 4)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// The tvOS shelf equation: width = 2*leading + N*tile + (N-1)*gap with N odd,
/// so every snap shows a (leading - gap) peek of each neighbour. Tiles take
/// their width from the row's container.
struct IOSShelfGeometry {
    enum Kind {
        case poster, landscape, person, featured

        /// Smallest tile before the row drops to the next smaller odd count.
        func minimumTile(wide: Bool) -> CGFloat {
            switch self {
            case .poster: wide ? 140 : 105
            case .landscape: wide ? 210 : 280
            case .person: wide ? 96 : 84
            case .featured: FeaturedShelfLayout.minimumWidth
            }
        }

        /// Largest share of a phone-width row one tile may take; a capped row
        /// rests on the margin and centres every later tile (`IOSCentredSnap`).
        func maximumShare(wide: Bool) -> CGFloat? {
            self == .landscape && !wide ? 0.64 : nil
        }
    }

    static let gap: CGFloat = 8
    /// The page margin rows, their headers and the hero text all share; the
    /// system large title and toolbar sit on it too.
    static let leading: CGFloat = 20
    let tileWidth: CGFloat
    let spacing: CGFloat
    let compactFeaturedCards: Bool
    /// True when `maximumShare` narrowed the tile below the row equation.
    let isCapped: Bool

    /// `textScale` grows the minimum with Dynamic Type, so larger text gets fewer, wider tiles.
    init(width: CGFloat, kind: Kind, textScale: CGFloat = 1, compactHeight: Bool = false) {
        let content = width - 2 * Self.leading
        let minimum = kind.minimumTile(wide: width >= 600) * max(1, textScale)
        if kind == .featured {
            let layout = FeaturedShelfLayout(width: width, margin: Self.leading, minimum: minimum, compactHeight: compactHeight)
            tileWidth = layout.tileWidth
            spacing = layout.gap
            compactFeaturedCards = layout.compact
            isCapped = false
            return
        }
        compactFeaturedCards = false
        spacing = Self.gap
        func tile(_ count: Int) -> CGFloat { (content - CGFloat(count - 1) * Self.gap) / CGFloat(count) }
        // Three smaller tiles, down to 60% of the minimum, beat one oversized tile.
        var count = tile(3) >= minimum * 0.6 ? 3 : 1
        while tile(count + 2) >= minimum { count += 2 }
        var width0 = tile(count)
        if let share = kind.maximumShare(wide: width >= 600) { width0 = min(width0, width * share) }
        isCapped = width0 < tile(count)
        tileWidth = max(0, width0)
    }
}

/// A capped row's snap: the first tile rests on the leading margin, every later
/// one centred, one tile per swipe. Offsets assume the row is padded, not
/// content-margined.
struct IOSCentredSnap: ScrollTargetBehavior {
    let tile: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let pitch = tile + IOSShelfGeometry.gap
        // Tile i >= 1 is centred at `centring + i * pitch`; tile 0 rests at 0.
        let centring = IOSShelfGeometry.leading + tile / 2 - context.containerSize.width / 2
        func offset(_ index: Int) -> CGFloat { index == 0 ? 0 : centring + CGFloat(index) * pitch }
        func nearest(_ x: CGFloat) -> Int {
            let index = max(1, Int(((x - centring) / pitch).rounded()))
            return abs(x) < abs(x - offset(index)) ? 0 : index
        }
        let from = nearest(context.originalTarget.rect.minX)
        let index = min(max(nearest(target.rect.minX), from - 1), from + 1)
        let maxOffset = max(0, context.contentSize.width - context.containerSize.width)
        target.rect.origin.x = min(max(0, offset(index)), maxOffset)
    }
}

/// A horizontal row on the shelf geometry, snapping a tile to the leading margin.
/// `tile` receives the tile width.
struct IOSShelfRow<Items: RandomAccessCollection, Header: View, Tile: View>: View where Items.Element: Identifiable {
    let kind: IOSShelfGeometry.Kind
    let items: Items
    @ViewBuilder let header: () -> Header
    @ViewBuilder let tile: (Items.Element, CGFloat) -> Tile
    /// Item to rest on at the leading margin, e.g. an episode list's next up.
    var initialID: Items.Element.ID?
    @State private var width: CGFloat = 0
    /// Bound so a width change re-anchors on the same tile, on the new pitch.
    @State private var anchor: Items.Element.ID?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric private var textScale: CGFloat = 1

    init(kind: IOSShelfGeometry.Kind, items: Items, initialID: Items.Element.ID? = nil,
         @ViewBuilder header: @escaping () -> Header,
         @ViewBuilder tile: @escaping (Items.Element, CGFloat) -> Tile) {
        self.kind = kind
        self.items = items
        self.initialID = initialID
        self.header = header
        self.tile = tile
        _anchor = State(initialValue: initialID)
    }

    var body: some View {
        let geometry = IOSShelfGeometry(width: width, kind: kind, textScale: textScale,
                                        compactHeight: verticalSizeClass == .compact)
        VStack(alignment: .leading, spacing: 10) {
            header().padding(.horizontal, IOSShelfGeometry.leading)
            if geometry.tileWidth > 0, geometry.isCapped {
                // Padded, so the snap's offsets start at the first tile's rest.
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: IOSShelfGeometry.gap) {
                        ForEach(items) { tile($0, geometry.tileWidth) }
                    }
                    .scrollTargetLayout()
                    .padding(.leading, IOSShelfGeometry.leading)
                    .padding(.trailing, max(IOSShelfGeometry.leading, (width - geometry.tileWidth) / 2))
                }
                .scrollTargetBehavior(IOSCentredSnap(tile: geometry.tileWidth))
                .scrollPosition(id: $anchor, anchor: .center)
                .scrollIndicators(.hidden)
            } else if geometry.tileWidth > 0 {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: geometry.spacing) {
                        ForEach(items) { tile($0, geometry.tileWidth) }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, IOSShelfGeometry.leading, for: .scrollContent)
                .scrollClipDisabled(kind == .featured)
                .environment(\.compactFeaturedCards, geometry.compactFeaturedCards)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $anchor, anchor: .leading)
                .scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: initialID) { anchor = initialID }
    }
}

/// One Home hub as a titled row.
struct IOSPlexShelfView: View {
    let hub: MediaHub
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale

    private var items: [MediaItem] { Array(hub.items.prefix(HomeFeed.railLimit)) }

    var body: some View {
        let route = IOSPlexHubRoute(hub: hub)
        if route.isContinueWatching || hub.isContinueWatchingFamily {
            // The merged row spans every server, so no badge.
            IOSPlexRail(title: hub.title, route: route, kind: .landscape, items: items,
                        badge: route.isContinueWatching ? nil : browse.labels.badge(providerID: hub.providerID)) { item, width in
                IOSPlexContinueCard(item: item, width: width)
                    .task(id: width) { await prefetchAhead(of: item, width: width) }
            }
        } else if hub.style == .featured {
            FeaturedShelf(hub: hub) { items, logos, retry, visibilityChanged in
                IOSPlexRail(title: hub.title, route: route, kind: .featured, items: items,
                            badge: browse.labels.badge(providerID: hub.providerID), retry: retry) { item, width in
                    IOSFeaturedCard(item: item, items: items, logos: logos, width: width)
                        .onAppear { visibilityChanged(item, true) }
                        .onDisappear { visibilityChanged(item, false) }
                }
            }
        } else {
            IOSPlexRail(title: hub.title, route: route, kind: .poster, items: items,
                        badge: browse.labels.badge(providerID: hub.providerID)) {
                IOSPlexPosterCard(item: $0, width: $1)
            }
        }
    }

    /// Warms the logos and art of the next few cards past one that just
    /// appeared, so they are drawn before they scroll in. A window, not the
    /// whole hub, so the prefetch never evicts the cards on screen.
    private func prefetchAhead(of item: MediaItem, width: CGFloat) async {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        await browse.prefetchArtwork(items.dropFirst(index + 1).prefix(6).map {
            ($0, IOSItemArtwork.url(browse, item: $0, kind: .backdrop, width: width,
                                    aspectRatio: IOSPlexContinueCard.aspectRatio, scale: displayScale))
        })
    }
}

private struct IOSFeaturedCard: View {
    let item: MediaItem
    let items: [MediaItem]
    let logos: FeaturedLogos
    let width: CGFloat
    @Environment(\.compactFeaturedCards) private var compact
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let bounds = compact ? CGSize(width: width * 0.56, height: width * 0.26) : CGSize(width: 224, height: 96)
        FeaturedMediaCard(item: item, items: items, logos: logos, logoBounds: bounds,
                          fallbackFont: .title2.bold(), width: width,
                          compact: compact && sizeClass == .compact,
                          footerInset: compact ? nil : 18,
                          cached: { IOSArtworkCache.shared.cachedImage(for: $0)?.cgImage },
                          load: { await IOSArtworkCache.shared.image(for: $0)?.cgImage })
            .plexWatchState(item, style: .featured)
            .tileHover(cornerRadius: 20)
            .plexZoomSource(item)
    }
}

/// Titled row of items; each tile pushes its detail and has the item menu.
struct IOSPlexRail<Tile: View>: View {
    let title: String
    var route: IOSPlexHubRoute?
    let kind: IOSShelfGeometry.Kind
    let items: [MediaItem]
    var badge: String? = nil
    var retry: (() -> Void)?
    /// The item a tile opens; Discover opens your own copy of a TMDB title.
    var destination: (MediaItem) -> MediaItem = { $0 }
    @ViewBuilder let tile: (MediaItem, CGFloat) -> Tile

    /// Each rail owns its zoom sources; an item can sit in several rows.
    private var zoomScope: String { route?.hub.id ?? title }

    var body: some View {
        let isPadFeatured = kind == .featured && UIDevice.current.userInterfaceIdiom == .pad
        IOSShelfRow(kind: kind, items: items) {
            HStack {
                IOSPlexShelfHeader(title: title, route: isPadFeatured ? nil : route, badge: badge)
                if let retry {
                    Spacer()
                    Button("Retry", action: retry).fixedSize()
                }
            }
        } tile: { item, width in
            NavigationLink(value: IOSPlexDetailRoute(item: destination(item), scope: zoomScope, source: item)) { tile(item, width) }
                .buttonStyle(.plain)
                .plexContextMenu(item)
        }
        .hoverEffectDisabled(isPadFeatured)
        .environment(\.plexZoomScope, zoomScope)
    }
}

/// Adaptive poster grid for libraries and See All. A nil slot is an item not
/// fetched yet and draws as a placeholder; `slotAppeared` reports each index shown.
struct IOSPlexPosterGrid: View {
    let slots: [MediaItem?]
    var slotAppeared: ((Int) -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ScaledMetric(relativeTo: .body) private var minimumWidth: CGFloat = 104
    /// While iPhone Duo's fold runs down the grid's middle: the adaptive count rounded down to even.
    @State private var evenColumns: Int?
    @State private var columnWidth: CGFloat?

    init(slots: [MediaItem?], slotAppeared: ((Int) -> Void)?) {
        self.slots = slots
        self.slotAppeared = slotAppeared
    }

    /// A fully loaded list that pages by calling `loadMore` when the last tile appears.
    init(items: [MediaItem], loadMore: (() -> Void)?) {
        slots = items
        slotAppeared = { [count = items.count] index in
            if index == count - 1 { loadMore?() }
        }
    }

    var body: some View {
        let minimum = min(minimumWidth * (sizeClass == .regular ? 1.4 : 1), 260)
        let columns = evenColumns.map { Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: $0) }
            ?? [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .top)]
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(slots.indices, id: \.self) { index in
                Group {
                    if let item = slots[index] {
                        NavigationLink(value: item) { IOSPlexPosterCard(item: item, imageWidth: columnWidth) }
                            .buttonStyle(.plain)
                            .plexContextMenu(item)
                    } else {
                        IOSPlexPosterPlaceholder()
                    }
                }
                .onAppear { slotAppeared?(index) }
            }
        }
        .padding(.horizontal, IOSShelfGeometry.leading)
        // Inactive folds count too, so the grid doesn't reflow as the device folds.
        .onGeometryChange(for: Int?.self) { proxy in
            guard proxy.duoFoldDividesMiddle() else { return nil }
            let fit = Int((proxy.size.width - 2 * IOSShelfGeometry.leading + 12) / (minimum + 12))
            return max(2, fit - fit % 2)
        } action: { evenColumns = $0 }
        .onGeometryChange(for: CGFloat.self) { proxy in
            let space = proxy.size.width - 2 * IOSShelfGeometry.leading
            let count = evenColumns ?? max(1, Int((space + 12) / (minimum + 12)))
            return ((space - 12 * CGFloat(count - 1)) / CGFloat(count)).rounded(.down)
        } action: { columnWidth = $0 > 0 ? $0 : nil }
    }
}

/// A poster tile's shape while its item loads, captions included, so the grid doesn't shift.
private struct IOSPlexPosterPlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quaternary)
                .aspectRatio(2 / 3, contentMode: .fit)
            Text(" ").font(.footnote.weight(.semibold))
            Text(" ").font(.caption)
        }
        .accessibilityHidden(true)
    }
}

extension GeometryProxy {
    /// iPhone Duo's fold where it crosses this view, in the view's space. Nil on
    /// every other device, and while fully open unless `includeInactive`.
    func duoFold(includeInactive: Bool = false) -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division, options: includeInactive ? .includeInactive : []).first?.frame
    }

    /// True when iPhone Duo's fold, folded or not, runs down this view near its middle,
    /// so an even column count puts the fold between columns. A pane beside a split
    /// view's sidebar has the fold off to one side, and keeps its own count.
    func duoFoldDividesMiddle() -> Bool {
        guard let fold = duoFold(includeInactive: true), fold.height > fold.width else { return false }
        return abs(fold.midX - size.width / 2) < size.width / 10
    }
}

/// A server that failed to load, named, above the rows of the servers that answered.
struct IOSServerFailureBanner: View {
    let failure: BrowseStore.FailedServer
    @EnvironmentObject private var browse: BrowseStore

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Couldn't load \(failure.name)").font(.subheadline.weight(.semibold))
                Text(failure.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Retry") { Task { await browse.refresh() } }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, IOSShelfGeometry.leading)
        .accessibilityElement(children: .combine)
    }
}

/// Error state with Retry, used by every content surface. Home and Library
/// also offer the Downloads list when there is something in it.
struct IOSPlexErrorView: View {
    let title: LocalizedStringKey
    let message: String
    var offersDownloads = false
    let retry: () async -> Void
    @EnvironmentObject private var downloads: IOSDownloadCenter
    @Environment(\.openDownloads) private var openDownloads

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Retry") { Task { await retry() } }
                .buttonStyle(.bordered)
            if offersDownloads, !downloads.visibleRecords.isEmpty {
                Button("Go to Downloads", action: openDownloads)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

extension View {
    func plexPill() -> some View {
        font(.caption.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary, lineWidth: 1))
    }

    /// The pointer's lift over a tappable tile's artwork, as the TV app's tiles on iPad.
    /// Plain-style buttons and links get no pointer effect of their own.
    func tileHover(cornerRadius: CGFloat) -> some View {
        contentShape(.hoverEffect, .rect(cornerRadius: cornerRadius, style: .continuous))
            .hoverEffect(.lift)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
