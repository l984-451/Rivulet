// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

@MainActor
final class FeaturedFooterTint {
    private static let colors = NSMapTable<CGImage, FeaturedFooterTint>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private let color: Color

    private init(_ color: Color) { self.color = color }

    static func cached(for image: CGImage) -> Color? { colors.object(forKey: image)?.color }

    static func color(for image: CGImage) async -> Color {
        if let tint = cached(for: image) { return tint }
        guard let sample = await ArtworkColor.sample(image) else { return Color(white: FeaturedFade.neutralWhite) }
        let rgb = FeaturedFade.tint(sample)
        let tint = Color(red: rgb.x, green: rgb.y, blue: rgb.z)
        colors.setObject(FeaturedFooterTint(tint), forKey: image)
        return tint
    }
}

struct FeaturedMediaCard: View {
    private struct LogoSource: Equatable {
        let owner: MediaItemRef
        let direct: URL?
        let pixels: CGSize
        let revision: Int
    }

    private struct ArtworkID: Equatable {
        let candidates: [FeaturedArtwork]
        let revision: Int
    }

    private struct PrefetchID: Equatable {
        let artwork: ArtworkID
        let itemCount: Int
    }

    let item: MediaItem
    let items: [MediaItem]
    let logos: FeaturedLogos
    let logoBounds: CGSize
    var fallbackFont: Font = .title3.bold()
    let width: CGFloat
    var compact = false
    var footerInset: CGFloat?
    let cached: @MainActor @Sendable (URL) -> CGImage?
    let load: @MainActor @Sendable (URL) async -> CGImage?

    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var scale
    @State private var displayed: (sources: ArtworkID, kind: FeaturedArtwork.Kind, image: CGImage, tint: Color)?
    @State private var resolvedLogo: (source: LogoSource, image: CGImage)?

    private var height: CGFloat { width * (compact ? 9 / 8 : 5 / 4) }
    private var logoPixels: CGSize {
        let pixels = CGSize(width: logoBounds.width * scale, height: logoBounds.height * scale)
        guard pixels.width > 0 else { return .zero }
        let width = ceil(pixels.width / 32) * 32
        return CGSize(width: width, height: ceil(width * pixels.height / pixels.width))
    }

    var body: some View {
        let sources = ArtworkID(candidates: FeaturedArtwork.candidates(item.artwork), revision: logos.revision)
        let requests = sources.candidates.map(sized)
        let loadID = ArtworkID(candidates: requests, revision: sources.revision)
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let metadata = item.featuredMetadata
        let edition = MediaItem.shortEdition(item.editionTitle)
        let current = displayed?.sources == sources ? displayed : nil
        let initial = current == nil ? ArtworkPlan(requests, displaying: nil, cached: cached) : nil
        let hit = initial?.hit
        let tint = current?.tint ?? hit.flatMap { FeaturedFooterTint.cached(for: $0.image) }
        Rectangle()
            .fill(Color(white: FeaturedFade.neutralWhite))
            .frame(width: width, height: height)
            .overlay {
                if let image = current?.image ?? hit?.image, let tint {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: width, height: height)
                        .overlay { fade(tint) }
                        .transition(.identity)
                }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 10) {
                    logo
                    Text(metadata)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                }
                .padding(.horizontal, footerInset ?? width * 0.045)
                .padding(.bottom, 26)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.2), lineWidth: 1) }
            .contentShape(shape)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([item.title, edition, metadata].compactMap { $0 }.joined(separator: ", "))
            .accessibilityValue(item.watchStateDescription)
            .task(id: loadID) {
                let plan = initial ?? ArtworkPlan(requests, displaying: current?.kind, cached: cached)
                if let hit = plan.hit { await show(hit.image, kind: hit.kind, for: sources) }
                guard !plan.pending.isEmpty else { return }
                let showingArtwork = current != nil || plan.hit != nil
                await FeaturedArtwork.load(plan.pending, showingCached: showingArtwork, fetch: { [load] request in
                    await load(request.url)
                }) { request, image in
                    await show(image, kind: request.kind, for: sources)
                }
            }
            .task(id: PrefetchID(artwork: loadID, itemCount: items.count), priority: .utility) {
                await prefetchNeighbors()
            }
    }

    private func prefetchNeighbors() async {
        let neighbors = FeaturedShelfPages.neighbors(of: item, in: items)
        let upcoming = neighbors.logos.filter { neighbor in
            let url = neighbor.artwork.logo ?? browse.cachedLogoURL(for: neighbor)
            return url.flatMap(logos.image(for:)) == nil
        }
        await withDiscardingTaskGroup { group in
            group.addTask { [browse, logos, logoPixels, cached] in
                _ = await BoundedFanOut.map(upcoming) { neighbor in
                    guard !Task.isCancelled else { return }
                    let url = if let direct = neighbor.artwork.logo { direct } else { await browse.logoURL(for: neighbor) }
                    guard let url else { return }
                    _ = await logos.prepare(url, pixels: logoPixels, platformCache: cached)
                }
            }
            for neighbor in neighbors.artwork {
                guard let source = FeaturedArtwork.candidates(neighbor.artwork).first else { continue }
                let url = sized(source).url
                if let image = cached(url), FeaturedFooterTint.cached(for: image) != nil { continue }
                group.addTask { [load] in
                    guard !Task.isCancelled, let image = await load(url), !Task.isCancelled else { return }
                    _ = await FeaturedFooterTint.color(for: image)
                }
            }
        }
    }

    private var logo: some View {
        let source = LogoSource(owner: item.logoOwner, direct: item.artwork.logo, pixels: logoPixels, revision: logos.revision)
        let current = resolvedLogo?.source == source ? resolvedLogo : nil
        let url = source.direct ?? browse.cachedLogoURL(for: item)
        let image = current?.image ?? url.flatMap { logos.image(for: $0) ?? cached($0) }
        return Color.clear
            .frame(width: logoBounds.width, height: logoBounds.height)
            .overlay(alignment: .bottomLeading) {
                if let image {
                    let original = CGSize(width: image.width, height: image.height)
                    let size = FeaturedLogoLayout.adaptiveSize(for: original, fitting: logoBounds)
                    Image(decorative: image, scale: 1).resizable()
                        .frame(width: size.width, height: size.height)
                        .transition(.identity)
                } else {
                    Text(item.title)
                        .font(fallbackFont)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(.white)
                        .transition(.identity)
                }
            }
            .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
            .task(id: source) {
                guard current == nil else { return }
                let resolvedURL = if let url { url } else { await browse.logoURL(for: item) }
                guard !Task.isCancelled, let resolvedURL else { return }
                let bitmap = await logos.prepare(resolvedURL, pixels: source.pixels, platformCache: cached)
                guard !Task.isCancelled, let ready = bitmap ?? image else { return }
                resolvedLogo = (source, ready)
            }
    }

    struct ArtworkPlan {
        let hit: (kind: FeaturedArtwork.Kind, image: CGImage)?
        let pending: ArraySlice<FeaturedArtwork>

        init(_ requests: [FeaturedArtwork], displaying kind: FeaturedArtwork.Kind?, cached: (URL) -> CGImage?) {
            for (index, request) in requests.enumerated() {
                if let image = cached(request.url) {
                    hit = (request.kind, image)
                    pending = requests[..<index]
                    return
                }
                if request.kind == kind {
                    hit = nil
                    pending = requests[...index]
                    return
                }
            }
            hit = nil
            pending = requests[...]
        }
    }

    private func show(_ image: CGImage, kind: FeaturedArtwork.Kind, for sources: ArtworkID) async {
        guard !Task.isCancelled, sources.revision == logos.revision else { return }
        if displayed?.image === image, displayed?.kind == kind, displayed?.sources == sources { return }
        let tint = await FeaturedFooterTint.color(for: image)
        guard !Task.isCancelled, sources.revision == logos.revision else { return }
        displayed = (sources, kind, image, tint)
    }

    private func fade(_ tint: Color) -> LinearGradient {
        LinearGradient(stops: FeaturedFade.stops.map {
            .init(color: tint.opacity($0.opacity), location: $0.location)
        }, startPoint: .top, endPoint: .bottom)
    }

    private func sized(_ request: FeaturedArtwork) -> FeaturedArtwork {
        // Ask for enough pixels along the aspect-fill axis, in the same buckets as poster rows.
        let pixels = ArtworkSizing.pixelLength(request.kind == .poster ? width : height, scale: scale)
        let size: (width: Int, height: Int) = switch request.kind {
        case .square: (pixels, pixels)
        case .backdrop: (pixels * 16 / 9, pixels)
        case .poster: (pixels, pixels * 3 / 2)
        }
        let url = browse.imageURL(request.url, providerID: item.ref.providerID, width: size.width, height: size.height)
        return FeaturedArtwork(kind: request.kind, url: url ?? request.url)
    }
}
