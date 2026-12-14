// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import Rivulet

private let logoPixels = CGSize(width: 352, height: 156)

@MainActor
struct FeaturedShelfTests {
    private let movieLabel = String(localized: "Movie")

    func show(_ root: some View) throws -> TestKeyWindow {
        let window = try TestKeyWindow(rootViewController: UIHostingController(rootView: root))
        window.makeKeyAndVisible()
        return window
    }

    func mediaItem(_ metadata: PlexMetadata) -> MediaItem {
        PlexMediaMapper.item(metadata, providerID: "plex:server", serverURL: "https://example.com", authToken: "token")
    }

    private func makeCacheDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func solidImage(_ color: UIColor, size: CGSize = CGSize(width: 16, height: 20)) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: .layeredArtwork(scale: 1)).image {
            color.setFill()
            $0.fill($0.format.bounds)
        }
    }

    private func makeCell() -> FeaturedMediaCell {
        FeaturedMediaCell(frame: CGRect(x: 0, y: 0, width: 600, height: 760))
    }

    private func makeRow(y: CGFloat = 100,
                         configure: @escaping (FeaturedMediaCell, Int) -> Void = { _, _ in }) -> ShelfRowCell {
        let row = ShelfRowCell(frame: CGRect(x: 0, y: y, width: 1920, height: 808))
        row.cellProvider = { collection, path in
            let cell = collection.dequeueReusableCell(withReuseIdentifier: FeaturedMediaCell.reuseID,
                                                      for: path) as! FeaturedMediaCell
            configure(cell, path.item)
            return cell
        }
        return row
    }

    private func show(_ view: UIView, in host: UIViewController) throws -> TestKeyWindow {
        let window = try TestKeyWindow(rootViewController: host)
        host.view.addSubview(view)
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        view.layoutIfNeeded()
        (view as? ShelfRowCell)?.rowCollectionView.layoutIfNeeded()
        return window
    }

    private func footerContent(in artwork: UIImageView) throws -> UIView {
        try #require(artwork.overlayContentView.subviews.first { view in
            view.subviews.contains { $0 is MediaProgressInfoBar }
        })
    }

    @Test(arguments: [(770, 2), (999, 2), (1000, 3), (1319, 3), (1320, 4), (1368, 4), (1498, 4)])
    func macFeaturedShelfShowsTwentyPointsOfTheNextCard(width: CGFloat, columns: Int) {
        let layout = FeaturedShelfLayout(desktopWidth: width, margin: 28)
        #expect(layout.columns == columns)
        #expect(layout.gap == 20)
        let nextCard = 28 + CGFloat(columns) * (layout.tileWidth + layout.gap)
        #expect(abs(width - nextCard - 20) < 0.001)
    }

    @Test
    func macPagingStartsAtTheFirstNewCardAfterAnIncompletePage() {
        let layout = FeaturedShelfLayout(desktopWidth: 1700, margin: 28)
        var leading = 0
        for expected in [5, 10, 15, 19] {
            leading = layout.pageStart(leading + layout.columns, itemCount: 24)
            #expect(leading == expected)
        }
        let pitch = layout.tileWidth + layout.gap
        let end = 2 * 28 + 24 * pitch - layout.gap - 1700
        #expect(layout.leadingIndex(at: end, itemCount: 24) == leading)
        #expect(layout.leadingIndex(at: end, itemCount: 48) == leading)
        #expect(layout.pageStart(leading + layout.columns, itemCount: 48) == 24)
    }

    @Test
    func macChevronAvailabilityFollowsTheScrollBounds() {
        let layout = FeaturedShelfLayout(desktopWidth: 1000, margin: 28)
        let width = 24 * (layout.tileWidth + layout.gap) - layout.gap
        let viewport: CGFloat = 1000 - 2 * 28
        let end = width - viewport
        func edges(_ offset: CGFloat) -> Edge.Set {
            FeaturedShelfLayout.scrollEdges(in: ScrollGeometry(
                contentOffset: CGPoint(x: offset - 28, y: 0),
                contentSize: CGSize(width: width, height: 400),
                contentInsets: EdgeInsets(top: 0, leading: 28, bottom: 0, trailing: 28),
                containerSize: CGSize(width: viewport, height: 400)))
        }

        #expect(edges(0) == .leading)
        #expect(layout.leadingIndex(at: 120, itemCount: 24) == 0)
        #expect(edges(120).isEmpty)
        #expect(layout.leadingIndex(at: end - 120, itemCount: 24) == 21)
        #expect(edges(end - 120).isEmpty)
        #expect(edges(end) == .trailing)
        #expect(edges(end + 30) == .trailing)
    }

    @Test
    func macPagingFollowsManualScrollingAndResizing() {
        let layout = FeaturedShelfLayout(desktopWidth: 1700, margin: 28)
        let offset = 7.1 * (layout.tileWidth + layout.gap)
        let leading = layout.leadingIndex(at: offset, itemCount: 24)
        #expect(leading == 7)
        #expect(layout.pageStart(leading - layout.columns, itemCount: 24) == 2)
        #expect(layout.pageStart(leading + layout.columns, itemCount: 24) == 12)
        let wider = FeaturedShelfLayout(desktopWidth: 2000, margin: 28)
        #expect(wider.pageStart(19, itemCount: 24) == 18)
        #expect(wider.leadingIndex(at: offset, itemCount: 4) == 0)
        #expect(wider.leadingIndex(at: -40, itemCount: 24) == 0)
    }

    @Test(arguments: [
        (440, 20, 1, 400.0), (592, 20, 1, 344.5), (992, 28, 2, 437.0),
        (1200, 20, 3, 356.5), (1320, 20, 3, 396.5), (1600, 20, 3, 490.0)
    ])
    func adaptiveShelfShowsWholeCardsAndAPeek(width: CGFloat, margin: CGFloat, columns: Int, expected: CGFloat) {
        let layout = FeaturedShelfLayout(width: width, margin: margin)
        #expect(layout.columns == columns)
        #expect(abs(layout.tileWidth - expected) <= 0.5)
        let nextCard = margin + CGFloat(columns) * (layout.tileWidth + layout.gap)
        #expect(nextCard < width)
        #expect(nextCard + layout.tileWidth > width)
    }

    @Test
    func compactCardsFollowTheShelfWidthAndHeightClass() {
        let narrow = FeaturedShelfLayout(width: 559, margin: 20)
        let regular = FeaturedShelfLayout(width: 560, margin: 20)
        let landscape = FeaturedShelfLayout(width: 560, margin: 20, compactHeight: true)
        #expect(narrow.compact && landscape.compact)
        #expect(!regular.compact)
        #expect(narrow.tileWidth == 519 && landscape.tileWidth == 520)
        #expect(regular.tileWidth < narrow.tileWidth)
    }

    @Test
    func adaptiveShelfFitsNarrowWindowsAndMakesRoomForLargerText() {
        #expect(FeaturedShelfLayout(width: 0, margin: 20).tileWidth == 0)
        #expect(FeaturedShelfLayout(width: 320, margin: 20).tileWidth == 280)
        #expect(FeaturedShelfLayout(width: 440, margin: 20).tileWidth == 400)
        #expect(FeaturedShelfLayout(width: 700, margin: 20, compactHeight: true).tileWidth == 520)
        #expect(FeaturedShelfLayout(width: 860, margin: 20, compactHeight: true).tileWidth == 374)
        let regular = FeaturedShelfLayout(width: 1320, margin: 20)
        let enlarged = FeaturedShelfLayout(width: 1320, margin: 20, minimum: 480)
        #expect(enlarged.columns < regular.columns)
        #expect(enlarged.tileWidth > regular.tileWidth)
    }

    @Test
    func adaptiveLogosGiveStackedTitlesMoreSpaceWhileKeepingTheirAspect() {
        func size(_ ratio: CGFloat) -> CGSize {
            FeaturedLogoLayout.adaptiveSize(for: CGSize(width: ratio * 100, height: 100), fitting: CGSize(width: 176, height: 78))
        }
        let stacked = size(2)
        let intermediate = size(2.25)
        let wide = size(2.5)
        #expect(stacked.height > intermediate.height && intermediate.height > wide.height)
        #expect(stacked.width == stacked.height * 2)
        #expect(stacked.width * stacked.height > wide.width * wide.height)
        #expect(size(0.5) == CGSize(width: 39, height: 78))
        #expect(size(8) == CGSize(width: 176, height: 22))
    }

    @Test(arguments: [false, true])
    func featuredUsesThePosterEditionLayout(watched: Bool) throws {
        var metadata = PlexMetadata(ratingKey: "1", type: "movie", title: "One")
        metadata.viewCount = watched ? 1 : 0
        metadata.editionTitle = "Extended Edition"

        func render(_ style: MediaBadges.Style, font: Font) throws -> UIImage {
            let badges = MediaBadges(item: mediaItem(metadata), style: style, checkmarkFont: font)
                .dynamicTypeSize(.xxLarge)
                .fixedSize()
            return try #require(ImageRenderer(content: badges).uiImage)
        }

        let poster = try render(.poster, font: .subheadline)
        let featured = try render(.featured, font: .title3)
        #expect(featured.pngData() == poster.pngData())
        if watched {
            let check = try render(.watchOnly, font: .subheadline)
            #expect(check.size.height < poster.size.height)
            metadata.editionTitle = " "
            let standalone = try render(.featured, font: .title3)
            #expect(standalone.size.height > check.size.height)
        }
    }

    @Test
    func resizingKeepsThePreferredArtworkUntilAnEqualOrBetterImageIsReady() throws {
        let square = FeaturedArtwork(kind: .square, url: URL(filePath: "/square"))
        let backdrop = FeaturedArtwork(kind: .backdrop, url: URL(filePath: "/backdrop"))
        let poster = FeaturedArtwork(kind: .poster, url: URL(filePath: "/poster"))
        let requests = [square, backdrop, poster]
        let bitmap = try #require(solidImage(.red).cgImage)
        func check(displaying: FeaturedArtwork.Kind?, cached: FeaturedArtwork?, hit: FeaturedArtwork.Kind?,
                   pending: [FeaturedArtwork]) {
            let plan = FeaturedMediaCard.ArtworkPlan(requests, displaying: displaying) { $0 == cached?.url ? bitmap : nil }
            #expect(plan.hit?.kind == hit)
            #expect(Array(plan.pending) == pending)
        }
        check(displaying: .square, cached: backdrop, hit: nil, pending: [square])
        check(displaying: .backdrop, cached: nil, hit: nil, pending: [square, backdrop])
        check(displaying: .backdrop, cached: backdrop, hit: .backdrop, pending: [square])
        check(displaying: .backdrop, cached: square, hit: .square, pending: [])
        check(displaying: nil, cached: poster, hit: .poster, pending: [square, backdrop])
    }

    @Test(ExclusiveKeyWindowTrait())
    func visibleCardReloadsArtworkAndTintAtTheSameURLAfterClearingCache() async throws {
        var metadata = PlexMetadata(ratingKey: "7", type: "movie", title: "North Point")
        metadata.thumb = "/library/metadata/7/thumb"
        let item = mediaItem(metadata)
        let poster = try #require(item.artwork.poster)
        let original = try #require(solidImage(.red).cgImage)
        let replacement = try #require(solidImage(.blue).cgImage)
        let logos = FeaturedLogos()
        var loads: [URL] = []
        let card = FeaturedMediaCard(item: item, items: [item], logos: logos,
                                     logoBounds: CGSize(width: 176, height: 78), width: 360,
                                     cached: { _ in nil }, load: { url in
            loads.append(url)
            return loads.count == 1 ? original : replacement
        })
        .environmentObject(BrowseStore())
        let window = try show(card)
        defer { window.restorePreviousWindow() }
        try await waitForPlayerCondition { FeaturedFooterTint.cached(for: original) != nil }
        let first = try #require(FeaturedFooterTint.cached(for: original))
        #expect(FeaturedFooterTint.cached(for: replacement) == nil)
        logos.invalidate()
        try await waitForPlayerCondition { FeaturedFooterTint.cached(for: replacement) != nil }
        let second = try #require(FeaturedFooterTint.cached(for: replacement))
        #expect(second != first)
        #expect(loads == [poster, poster])
    }

    @Test
    func firstFrameShowsTheTitleOnADarkFooterBeforeArtworkArrives() async throws {
        let browse = BrowseStore()
        func render(_ title: String) throws -> CGImage {
            var metadata = PlexMetadata(ratingKey: "1", type: "movie", title: title)
            metadata.Image = [PlexImage(type: "clearLogo", url: "/logo.png")]
            let item = mediaItem(metadata)
            let card = FeaturedMediaCard(item: item, items: [item], logos: FeaturedLogos(),
                                         logoBounds: CGSize(width: 176, height: 78), width: 360,
                                         cached: { _ in nil }, load: { _ in nil })
                .environmentObject(browse)
                .environment(\.colorScheme, .light)
                .background(.white)
            return try #require(ImageRenderer(content: card).cgImage)
        }
        func titlePixels(_ image: CGImage) throws -> [UInt8] {
            let region = try #require(image.cropping(to: CGRect(x: 16, y: 266, width: 176, height: 118)))
            var pixels = [UInt8](repeating: 0, count: region.width * region.height)
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try #require(CGContext(data: buffer.baseAddress, width: region.width, height: region.height,
                                                      bitsPerComponent: 8, bytesPerRow: region.width,
                                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
                context.draw(region, in: CGRect(x: 0, y: 0, width: region.width, height: region.height))
            }
            return pixels
        }
        let first = try render("North Point")
        let second = try render("Moonrise")
        let changed = try zip(titlePixels(first), titlePixels(second)).count { abs(Int($0) - Int($1)) > 8 }
        #expect(changed > 100)
        let footer = try #require(first.cropping(to: CGRect(x: 40, y: first.height - 20, width: 200, height: 12)))
        let color = try #require(await ArtworkColor.sample(footer))
        #expect(color.max() < 0.4)
    }

    @Test
    func clearingFeaturedLogosDropsCachedAndPendingImagesAtTheSameURL() async throws {
        let url = URL(filePath: "/logo.svg")
        let original = try #require(solidImage(.red).cgImage)
        let updated = try #require(solidImage(.blue).cgImage)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        var loads = 0
        let logos = FeaturedLogos { _, _ in
            loads += 1
            if loads == 1 { return original }
            if loads == 2 {
                for await _ in gate.stream { break }
                return original
            }
            return updated
        }
        #expect(await logos.prepare(url, pixels: logoPixels) === original)
        let pending = Task {
            await logos.prepare(url, pixels: CGSize(width: 528, height: 234), platformCache: { _ in original })
        }
        try await waitForPlayerCondition { loads == 2 }
        logos.invalidate()
        #expect(logos.image(for: url) == nil)
        gate.continuation.finish()
        #expect(await pending.value == nil)
        #expect(await logos.prepare(url, pixels: logoPixels) === updated)
        #expect(logos.image(for: url) === updated)
        #expect(loads == 3)
    }

    private func undersizedLogo() throws -> CGImage {
        try #require(solidImage(.red, size: CGSize(width: 280, height: 56)).cgImage)
    }

    @Test
    func featuredLogoReusesThePlatformBitmapBeforeDownloading() async throws {
        let url = try #require(URL(string: "https://example.com/logo.png"))
        let bitmap = try undersizedLogo()
        var loads = 0
        let logos = FeaturedLogos { _, _ in
            loads += 1
            return nil
        }
        let hit = await logos.prepare(url, pixels: logoPixels, platformCache: { $0 == url ? bitmap : nil })
        #expect(hit === bitmap)
        #expect(loads == 0)
        let miss = await logos.prepare(url, pixels: logoPixels)
        #expect(miss == nil)
        #expect(loads == 1)
    }

    @Test
    func featuredLogoKeepsCachedSVGWhenUpgradeFailsAndRetries() async throws {
        let url = try #require(URL(string: "https://example.com/logo.svg"))
        let small = try undersizedLogo()
        let large = try #require(solidImage(.blue, size: CGSize(width: 320, height: 64)).cgImage)
        var loads = 0
        let logos = FeaturedLogos { _, size in
            loads += 1
            #expect(size == logoPixels)
            return loads == 1 ? nil : large
        }
        #expect(await logos.prepare(url, pixels: logoPixels, platformCache: { _ in large }) === large)
        #expect(loads == 0)
        #expect(await logos.prepare(url, pixels: logoPixels, platformCache: { _ in small }) === small)
        #expect(loads == 1)
        #expect(await logos.prepare(url, pixels: logoPixels, platformCache: { _ in small }) === large)
        #expect(loads == 2)
    }

    @Test
    func extensionlessLogoUsesCachedSVGBytesWithoutRefetching() async throws {
        let url = try #require(URL(string: "https://example.com/\(UUID())/clearLogo?X-Plex-Token=test"))
        let request = ArtworkRequest.request(for: url)
        let small = try undersizedLogo()
        let logos = FeaturedLogos { _, _ in
            Issue.record("A cached extensionless logo should not trigger a download")
            return nil
        }
        let prefetch = Task.immediate { await logos.prepare(url, pixels: logoPixels, platformCache: { _ in small }) }
        let visibleAfterEviction = Task.immediate { await logos.prepare(url, pixels: logoPixels) }
        #expect(await prefetch.value === small)
        #expect(await visibleAfterEviction.value === small)

        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 5 1"><rect width="5" height="1"/></svg>"#.utf8)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        ArtworkRequest.urlCache.storeCachedResponse(CachedURLResponse(response: response, data: svg), for: request)
        defer { ArtworkRequest.urlCache.removeCachedResponse(for: request) }
        let upgraded = await logos.prepare(url, pixels: logoPixels, platformCache: { _ in small })
        #expect(upgraded?.width == Int(logoPixels.width))
    }

    @Test(arguments: [1, 3])
    func featuredLogoCancelsWhenTheLastCallerLeaves(callers: Int) async throws {
        let url = try #require(URL(string: "https://example.com/logo.png"))
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        var loads = 0
        var cancelled = false
        let logos = FeaturedLogos { _, _ in
            loads += 1
            for await _ in gate.stream { break }
            cancelled = Task.isCancelled
            return nil
        }
        let requests = (0..<callers).map { _ in
            Task.immediate { await logos.prepare(url, pixels: logoPixels) }
        }
        try await waitForPlayerCondition { loads > 0 }
        for request in requests { request.cancel() }
        try await waitForPlayerCondition { cancelled }
        for request in requests { #expect(await request.value == nil) }
        #expect(loads == 1)
    }

    @Test
    func visibleCardKeepsTheSharedLogoWhenPrefetchIsCancelled() async throws {
        let url = try #require(URL(string: "https://example.com/logo.png"))
        let bitmap = try #require(solidImage(.red).cgImage)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        var loads = 0
        let logos = FeaturedLogos { _, _ in
            loads += 1
            for await _ in gate.stream { break }
            return Task.isCancelled ? nil : bitmap
        }
        let prefetch = Task { await logos.prepare(url, pixels: logoPixels) }
        try await waitForPlayerCondition { loads == 1 }
        let visible = Task.immediate { await logos.prepare(url, pixels: logoPixels) }
        prefetch.cancel()
        gate.continuation.finish()
        #expect(await visible.value === bitmap)
        #expect(await prefetch.value == nil)
        #expect(loads == 1)
        #expect(logos.image(for: url) === bitmap)
    }

    @Test
    func featuredLogoSurvivesCardRecreationOnlyForTheSameAsset() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("title.png")
        let updated = directory.appendingPathComponent("updated.png")
        let original = solidImage(.red.withAlphaComponent(0.5), size: CGSize(width: 4320, height: 864))
        try #require(original.pngData()).write(to: url)
        let logos = FeaturedLogos()
        let image = try #require(await logos.prepare(url, pixels: logoPixels))
        #expect(image.width <= 352)
        #expect(abs(image.width - 5 * image.height) <= 5)
        #expect(image.bytesPerRow * image.height < 150_000)
        #expect([CGImageAlphaInfo.premultipliedFirst, .premultipliedLast, .first, .last].contains(image.alphaInfo))
        #expect(logos.image(for: url) === image)
        #expect(logos.image(for: updated) == nil)
        #expect(FeaturedLogos().image(for: url) == nil)

        let larger = try #require(await logos.prepare(url, pixels: CGSize(width: 528, height: 234)))
        #expect(larger.width > image.width)
        try FileManager.default.removeItem(at: url)
        let failedUpgrade = await logos.prepare(url, pixels: CGSize(width: 704, height: 312))
        #expect(failedUpgrade === larger)
        let reused = await logos.prepare(url, pixels: logoPixels)
        #expect(reused === larger)
    }

    @Test(arguments: ["movie.curated", "movie.curated.1.1"])
    func usesFeaturedPresentationForCuratedPlexHubs(identifier: String) {
        #expect(PlexHub.isFeaturedHub(identifier, isContinueWatching: false, provider: .plex))
        #expect(PlexHub.isFeaturedHub(identifier, isContinueWatching: true, provider: .plex) == false)
        #expect(PlexHub.isFeaturedHub(identifier, isContinueWatching: false, provider: .jellyfin) == false)
        #expect(PlexHub.isFeaturedHub(identifier, isContinueWatching: false, provider: .emby) == false)
    }

    @Test(arguments: ["movie.curatedSpecial", "show.curated.1.1", "movie.recentlyAdded", ""])
    func keepsOtherPlexHubsInTheirUsualLayout(identifier: String) {
        #expect(PlexHub.isFeaturedHub(identifier, isContinueWatching: false, provider: .plex) == false)
    }

    @Test
    func roundTripsFeaturedArtworkAndServerTitleInCachedHub() throws {
        let json = #"""
        {
          "ratingKey": "7", "type": "movie", "title": "Movie Title", "art": "/backdrop",
          "Image": [{"type":"backgroundSquare","url":"/square"}, {"type":"clearLogo","url":"/logo"}],
          "Genre": [{"tag":"Comedy"}]
        }
        """#
        let metadata = try JSONDecoder().decode(PlexMetadata.self, from: Data(json.utf8))
        let item = mediaItem(metadata)
        let hub = CachedHomeHub(id: "hub", title: "Julefilmer", isContinueWatching: false, hubKey: nil,
                                hubIdentifier: "movie.curated.1.1", totalSize: nil, items: [item])
        let cached = try JSONDecoder().decode(CachedHomeHub.self, from: JSONEncoder().encode(hub))
        let art = try #require(cached.items.first?.artwork)
        #expect(art.square?.absoluteString == "https://example.com/square?X-Plex-Token=token")
        #expect(art.backdrop?.path == "/backdrop")
        #expect(art.logo?.path == "/logo")
        #expect(cached.items.first?.genres == ["Comedy"])
        #expect(cached.title == "Julefilmer")
        #expect(PlexHub.isFeaturedHub(cached.hubIdentifier, isContinueWatching: cached.isContinueWatching, provider: .plex))
    }

    @Test
    func decodesArtworkCachedBeforeSquareArtWasAvailable() throws {
        let json = #"{"backdrop":"https://example.com/backdrop","logo":"https://example.com/logo"}"#
        let art = try JSONDecoder().decode(MediaArtwork.self, from: Data(json.utf8))
        #expect(art.square == nil)
        #expect(art.backdrop?.path == "/backdrop")
    }

    @Test(arguments: [false, true])
    func ignoresSquareArtworkOnStandardShelves(isContinueWatching: Bool) {
        func token(for movie: PlexMetadata) -> Int {
            let item = mediaItem(movie)
            let section = HomeSectionData.hub(id: .hub("test"), title: "Movies", items: [item],
                                              isContinueWatching: isContinueWatching, hubKey: nil, hubIdentifier: nil)
            return PlexHomeViewController.shelfContentToken(section)
        }

        var movie = PlexMetadata(ratingKey: "7", type: "movie", title: "Movie Title")
        let original = token(for: movie)
        movie.Image = [PlexImage(type: "backgroundSquare", url: "/square")]
        #expect(token(for: movie) == original)
        movie.Image = [PlexImage(type: "backgroundSquare", url: "/updated-square")]
        #expect(token(for: movie) == original)
        movie.thumb = "/updated-poster"
        #expect(token(for: movie) != original)
    }

    @Test
    func featuredArtworkAndFooterChangesInvalidateTheShelf() {
        func token(for movie: PlexMetadata) -> Int {
            let item = mediaItem(movie)
            var section = HomeSectionData.hub(id: .hub("curated"), title: "Julefilmer", items: [item],
                                              isContinueWatching: false, hubKey: nil, hubIdentifier: "movie.curated")
            section.isFeatured = true
            return PlexHomeViewController.shelfContentToken(section)
        }
        var movie = PlexMetadata(ratingKey: "7", type: "movie", title: "Movie Title", duration: 7_200_000)
        movie.viewOffset = 1_200_000
        let original = token(for: movie)
        movie.duration = 8_400_000
        let runtimeChanged = token(for: movie)
        #expect(runtimeChanged != original)
        movie.editionTitle = "Director's Cut"
        let editionChanged = token(for: movie)
        #expect(editionChanged != runtimeChanged)
        movie.Image = [PlexImage(type: "backgroundSquare", url: "/new-square")]
        let squareChanged = token(for: movie)
        #expect(squareChanged != editionChanged)
        movie.thumb = "/new-poster"
        #expect(token(for: movie) != squareChanged)
    }

    @Test
    func showsATwoLineTitleAndSingleLineMetadataWithoutALogo() throws {
        let metadata = PlexMetadata(ratingKey: "7", type: "movie", title: "A Movie With a Long Title",
                                    Genre: [PlexTag(tag: ""), PlexTag(tag: "Comedy"), PlexTag(tag: "Adventure"),
                                            PlexTag(tag: "Drama")])
        let item = mediaItem(metadata)
        let cell = makeCell()
        cell.configure(item: item)

        let artwork = try #require(cell.previewArtworkView as? UIImageView)
        let labels = try footerContent(in: artwork).subviews.compactMap { $0 as? UILabel }
        let title = try #require(labels.first { $0.text == item.title })
        let caption = try #require(labels.first { $0.text == "\(movieLabel) · Comedy · Adventure" })
        #expect(title.isHidden == false)
        #expect(title.numberOfLines == 2)
        #expect(caption.numberOfLines == 1)
        #expect(cell.accessibilityValue == caption.text)
        #expect(cell.previewArtworkLoaded == false)
        #expect(artwork.image?.cgImage?.bitsPerComponent == 8)
    }

    @Test
    func labelsAFeaturedCollectionUsingItsMediaKind() throws {
        let metadata = PlexMetadata(ratingKey: "8", type: "collection", title: "Holiday Movies")
        let item = mediaItem(metadata)
        let cell = makeCell()
        cell.configure(item: item)

        let artwork = try #require(cell.previewArtworkView as? UIImageView)
        let labels = try footerContent(in: artwork).subviews.compactMap { $0 as? UILabel }
        let expected = String(localized: "Collection")
        #expect(labels.contains { $0.text == expected })
        #expect(cell.accessibilityValue == expected)
    }

    @Test
    func featuredArtworkTierCanFillTheFocusedCardAtDoubleScale() {
        let focused = MediaRowMetrics.featuredFocusedArtworkSize
        let tier = ImageQuality.featured.maxPixelSize
        #expect(tier >= focused.height * 2)
        #expect(tier * 2 / 3 >= focused.width * 2)
    }

    @Test
    func featuredSquareUsesPlexSquareArtTranscoding() throws {
        let url = try #require(URL(string: "http://localhost:32400/library/metadata/7/squareArt/123?X-Plex-Token=test"))
        let quality = ImageQuality.featuredSquare
        let request = quality.requestURL(for: url)
        let items = try #require(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(request.path == "/photo/:/transcode")
        #expect(items.first { $0.name == "url" }?.value == url.path)
        #expect(items.first { $0.name == "width" }?.value == String(Int(quality.maxPixelSize)))
        #expect(quality.maxPixelSize >= MediaRowMetrics.featuredFocusedArtworkSize.height * 2)
        #expect(quality.maxPixelSize < ImageQuality.featured.maxPixelSize)
    }

    @Test
    func featuredBackdropRequestsOnlyThePixelsNeededForTheCrop() throws {
        let url = try #require(URL(string: "http://localhost:32400/library/metadata/7/art?X-Plex-Token=test"))
        let quality = ImageQuality.featuredBackdrop
        let request = quality.requestURL(for: url)
        let queryItems = try #require(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems)
        let width = try #require(queryItems.first { $0.name == "width" }.flatMap(\.value).flatMap(Int.init))
        let height = try #require(queryItems.first { $0.name == "height" }.flatMap(\.value).flatMap(Int.init))
        let focused = MediaRowMetrics.featuredFocusedArtworkSize

        #expect(request.path == "/photo/:/transcode")
        #expect(CGFloat(height) >= focused.height * 2)
        #expect(width == (height * 16 + 8) / 9)
        #expect(quality.maxPixelSize == CGFloat(width))
        #expect(quality.maxPixelSize < ImageQuality.full.maxPixelSize)
    }

    @Test(arguments: [false, true])
    func updatesFooterTintWhenArtworkChangesAtTheSameURL(warmReplacement: Bool) async throws {
        var metadata = PlexMetadata(ratingKey: "7", type: "movie", title: "North Point")
        metadata.thumb = "/library/metadata/7/thumb"
        let item = mediaItem(metadata)
        let poster = try #require(item.artwork.poster)
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(ImageQuality.featured.requestURL(for: poster).absoluteString.sha256Hash())
        func writePoster(_ color: UIColor) throws {
            let data = try #require(solidImage(color).pngData())
            try data.write(to: file, options: .atomic)
        }
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }

        let cell = makeCell()
        defer { cell.prepareForReuse() }
        let artwork = try #require(cell.previewArtworkView as? UIImageView)
        let fade = try #require(artwork.overlayContentView.subviews.compactMap { $0 as? GradientView }.first)
        func footerRedMinusBlue() -> CGFloat {
            guard let bottom = (fade.gradientLayer.colors as? [CGColor])?.last else { return 0 }
            var red: CGFloat = 0
            var blue: CGFloat = 0
            UIColor(cgColor: bottom).getRed(&red, green: nil, blue: &blue, alpha: nil)
            return red - blue
        }

        try writePoster(.red)
        cell.configure(item: item, imageCache: ImageCacheManager(cacheDirectory: directory, session: session))
        try await waitForPlayerCondition { footerRedMinusBlue() > 0.2 }
        let original = try #require(artwork.image)

        try writePoster(.blue)
        let refreshedCache = ImageCacheManager(cacheDirectory: directory, session: session)
        if warmReplacement { try #require(await refreshedCache.image(for: poster, quality: .featured) != nil) }
        cell.configure(item: item, imageCache: refreshedCache)
        #expect((artwork.image !== original) == warmReplacement)
        try await waitForPlayerCondition { footerRedMinusBlue() < -0.2 }
        #expect(artwork.image !== original)
    }

    @Test
    func squareArtwork404StartsFallbackBeforeDeadline() async throws {
        let base = try #require(URL(string: "https://example.com/library/metadata/7"))
        let square = FeaturedArtwork(kind: .square, url: base.appendingPathComponent("squareArt"))
        let backdrop = FeaturedArtwork(kind: .backdrop, url: base.appendingPathComponent("art"))
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let timer = AsyncStream<Void>.makeStream()
        let squareStatus = Mutex<Int?>(nil)
        var displayed: FeaturedArtwork?
        let task = Task {
            await FeaturedArtwork.load([square, backdrop][...], showingCached: false, waitForFallback: {
                for await _ in timer.stream { break }
            }, fetch: { request -> Data? in
                if request == backdrop {
                    let status = squareStatus.withLock { $0 }
                    #expect(status == 404)
                }
                guard let (data, response) = try? await session.data(from: request.url),
                      let http = response as? HTTPURLResponse else { return nil }
                if request == square { squareStatus.withLock { $0 = http.statusCode } }
                return http.statusCode == 200 ? data : nil
            }) { request, _ in displayed = request }
        }
        defer { task.cancel() }
        try await waitForPlayerCondition { displayed == backdrop }
        timer.continuation.finish()
        await task.value
    }

    @Test(arguments: [ImageQuality.thumb, .featuredBackdrop])
    func rateLimitedSizeRetriesAfterOriginalFallback(quality: ImageQuality) async throws {
        let url = try #require(URL(string: "https://example.com/library/metadata/limited-\(UUID())/art?X-Plex-Token=test"))
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cache = ImageCacheManager(cacheDirectory: nil, session: session)
        let original = try #require(await cache.image(for: url, quality: quality))
        let resized = try #require(await cache.image(for: url, quality: quality))
        #expect(resized !== original)
        #expect(FeaturedArtworkProtocol.requestCount(for: url) == 1)
        #expect(FeaturedArtworkProtocol.requestCount(for: quality.requestURL(for: url)) == 2)
        #expect(cache.cachedImage(for: url, quality: quality) === resized)
    }

    @Test(arguments: [false, true])
    func maskedRebindKeepsOnlyAnEligibleBackdrop(changeItem: Bool) async throws {
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cache = ImageCacheManager(cacheDirectory: nil, session: session)
        let cell = FeaturedMediaCell(frame: .zero, maskArtwork: true)
        defer { cell.prepareForReuse() }
        var metadata = PlexMetadata(ratingKey: "1", type: "movie", title: "Film")
        metadata.art = "/library/metadata/1/art"
        cell.configure(item: mediaItem(metadata), imageCache: cache)
        try await waitForPlayerCondition { cell.previewArtworkLoaded }
        let view = try #require(cell.previewArtworkView as? UIImageView)
        let backdrop = try #require(view.image)
        metadata.Image = [PlexImage(type: "backgroundSquare", url: "/library/metadata/1/square")]
        let item = mediaItem(metadata)
        let square = try #require(item.artwork.square)
        try #require(await cache.image(for: square, quality: .featuredSquare) != nil)
        cell.configure(item: item, imageCache: cache)
        #expect(view.image === backdrop)
        if changeItem { metadata.ratingKey = "2" } else { metadata.art = nil }
        cell.configure(item: mediaItem(metadata), imageCache: cache)
        #expect(!cell.previewArtworkLoaded)
        try await waitForPlayerCondition { cell.previewArtworkLoaded && view.image !== backdrop }
    }

    @Test
    func maskedArtworkSurvivesLateSquareReplacementAndReuse() async throws {
        let key = "delayed-\(UUID().uuidString)"
        var metadata = PlexMetadata(ratingKey: key, type: "movie", title: "North Point")
        metadata.Image = [PlexImage(type: "backgroundSquare", url: "/library/metadata/\(key)/squareArt")]
        metadata.art = "/library/metadata/\(key)/art"
        let item = mediaItem(metadata)
        let square = try #require(item.artwork.square)
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cache = ImageCacheManager(cacheDirectory: directory, session: session)
        let cell = FeaturedMediaCell(frame: CGRect(origin: .zero, size: MediaRowMetrics.featured.frame), maskArtwork: true)
        defer { cell.prepareForReuse() }
        let view = try #require(cell.previewArtworkView as? UIImageView)
        let placeholder = try #require(view.image)
        #expect(view.masksFocusEffectToContents)
        #expect(view.overlayContentView.subviews.compactMap { $0 as? GradientView }.first?.isHidden == true)

        cell.configure(item: item, imageCache: cache)
        try await waitForPlayerCondition(timeout: .seconds(5)) { cell.previewArtworkLoaded }
        let fallback = try #require(view.image)
        let sized = ImageQuality.featuredSquare.requestURL(for: square)
        let blue = try #require(solidImage(.blue).pngData())
        try #require(FeaturedArtworkProtocol.finishDelayedSquare(at: sized, data: blue))
        try await waitForPlayerCondition(timeout: .seconds(5)) { cell.previewArtworkLoaded && view.image !== fallback }
        let preferred = try #require(view.image)
        let original = try #require(cache.cachedImage(for: square, quality: .featuredSquare))
        #expect(preferred !== original)
        for image in [placeholder, fallback, preferred] {
            let bitmap = try #require(image.cgImage)
            let width = bitmap.width
            let height = bitmap.height
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            for corner in [0, width - 1, width * (height - 1), width * height - 1] {
                #expect(bytes[corner * 4 + 3] == 0)
            }
            let top = width / 2 * 4
            let bottom = top + (height - 1) * width * 4
            #expect(bytes[top + 3] == 255)
            #expect(bytes[bottom + 3] == 255)
            let channel = image === preferred ? 2 : 0
            #expect(bytes[bottom + channel] < bytes[top + channel])
            if image === fallback { #expect(bytes[top] > bytes[top + 2]) }
            if image === preferred { #expect(bytes[top + 2] > bytes[top]) }
        }
        cell.prepareForReuse()
        #expect(view.image === placeholder)
        #expect(!cell.previewArtworkLoaded)
        cell.configure(item: item, imageCache: cache)
        #expect(view.image === preferred)
    }

    @Test(arguments: [true, false], [true, false])
    func fallsBackWhenPreferredArtworkIsUnavailable(hasBackdrop: Bool, delayedSquare: Bool) async throws {
        let key = delayedSquare ? "delayed-\(UUID().uuidString)" : "7"
        let path = "/library/metadata/\(key)"
        var metadata = PlexMetadata(ratingKey: key, type: "movie", title: "North Point")
        metadata.Image = [PlexImage(type: "backgroundSquare", url: "\(path)/squareArt")]
        metadata.art = hasBackdrop ? "\(path)/art" : nil
        metadata.thumb = "\(path)/thumb"
        let item = mediaItem(metadata)
        let square = try #require(item.artwork.square)
        let fallback = try #require(hasBackdrop ? item.artwork.backdrop : item.artwork.poster)
        let quality: ImageQuality = hasBackdrop ? .featuredBackdrop : .featured
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cache = ImageCacheManager(cacheDirectory: directory, session: session)
        let cell = makeCell()
        defer { cell.prepareForReuse() }

        cell.configure(item: item, imageCache: cache)
        try await waitForPlayerCondition(timeout: .seconds(5)) { cell.previewArtworkLoaded }
        let artwork = try #require(cell.previewArtworkView as? UIImageView)
        let decoded = try #require(cache.cachedImage(for: fallback, quality: quality))
        #expect(artwork.image === decoded)
        if delayedSquare {
            let sizedSquare = ImageQuality.featuredSquare.requestURL(for: square)
            try #require(FeaturedArtworkProtocol.finishDelayedSquare(at: sizedSquare))
            try await waitForPlayerCondition {
                guard let preferred = cache.cachedImage(for: square, quality: .featuredSquare) else { return false }
                return artwork.image === preferred
            }
        }
    }

    private func seedStaleArtwork(_ url: URL, in directory: URL) throws {
        let key = url.absoluteString.sha256Hash()
        let data = try #require(solidImage(.blue, size: CGSize(width: 8, height: 1)).pngData())
        try data.write(to: directory.appendingPathComponent(key))
        let entry = ImageCacheEntry(cachedAt: .distantPast, lastAccessedAt: Date(), fileSize: Int64(data.count))
        try JSONEncoder().encode([key: entry]).write(to: directory.appendingPathComponent("image_cache_metadata.json"))
    }

    @Test
    func failedRefreshKeepsDecodedTiersAndBacksOff() async throws {
        let url = try #require(URL(string: "https://example.com/stale-\(UUID())"))
        let directory = try makeCacheDirectory()
        let files = FileManager.default
        defer {
            try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? files.removeItem(at: directory)
        }
        try seedStaleArtwork(url, in: directory)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cache = ImageCacheManager(cacheDirectory: directory, session: session)
        let full = try #require(await cache.image(for: url, quality: .full))
        let thumb = try #require(await cache.image(for: url, quality: .thumb))
        await cache.refreshIfStale(url: url)
        await cache.refreshIfStale(url: url)
        #expect(FeaturedArtworkProtocol.requestCount(for: url) == 1)
        try #require(await cache.imageFullSize(for: url, forceRefresh: true) != nil)
        #expect(cache.cachedImage(for: url, quality: .full) === full)
        #expect(cache.cachedImage(for: url, quality: .thumb) === thumb)
        #expect(full.cgImage?.height == 1)

        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        let fresh = try #require(await cache.imageFullSize(for: url, forceRefresh: true))
        #expect((fresh.cgImage?.height ?? 0) > 1)
        #expect(cache.cachedImage(for: url, quality: .thumb) == nil)
        #expect(FeaturedArtworkProtocol.requestCount(for: url) == 3)
    }

    @Test(arguments: [ImageQuality.thumb, .featuredBackdrop])
    func fallbackRefreshesFromTheOriginalFile(quality: ImageQuality) async throws {
        let url = try #require(URL(string: "https://example.com/library/metadata/original-\(UUID())/art?X-Plex-Token=test"))
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try seedStaleArtwork(url, in: directory)
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cache = ImageCacheManager(cacheDirectory: directory, session: session)
        let stale = try #require(await cache.image(for: url, quality: quality))
        #expect(stale.cgImage?.height == 1)
        try await waitForPlayerCondition { cache.cachedImage(for: url, quality: quality) == nil }
        let count = FeaturedArtworkProtocol.requestCount(for: url)
        let fresh = try #require(await cache.image(for: url, quality: quality))
        #expect(FeaturedArtworkProtocol.requestCount(for: url) == count)
        #expect(FeaturedArtworkProtocol.requestCount(for: quality.requestURL(for: url)) == 1)
        #expect((fresh.cgImage?.height ?? 0) > 1)
        #expect(cache.cachedImage(for: url, quality: quality) === fresh)
    }

    @Test(arguments: ["original", "sized"], [ImageQuality.thumb, .featuredBackdrop])
    func refreshingOriginalOnlyInvalidatesFallbacks(source: String, quality: ImageQuality) async throws {
        let url = try #require(URL(string: "https://example.com/library/metadata/\(source)/art?X-Plex-Token=test"))
        let session = FeaturedArtworkProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cache = ImageCacheManager(cacheDirectory: nil, session: session)
        let first = try #require(await cache.image(for: url, quality: quality))
        let hit = await cache.image(for: url, quality: quality)
        #expect(hit === first)
        try #require(await cache.imageFullSize(for: url, forceRefresh: true) != nil)
        let cached = cache.cachedImage(for: url, quality: quality)
        if source == "original" {
            #expect(cached == nil)
        } else {
            #expect(cached === first)
        }
    }

    @Test(arguments: [false, true])
    func cropsCachedFeaturedBackdropAtTheDisplaySize(isSVG: Bool) async throws {
        let url = try #require(URL(string: "http://127.0.0.1:9/library/metadata/\(UUID())/art?X-Plex-Token=test"))
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let quality = ImageQuality.featuredBackdrop
        let sized = quality.requestURL(for: url)
        let file = directory.appendingPathComponent(sized.absoluteString.sha256Hash())
        let bytes: Data
        if isSVG {
            bytes = Data("""
            <svg xmlns="http://www.w3.org/2000/svg" width="3840" height="2160">
              <rect width="3840" height="2160" fill="blue"/>
            </svg>
            """.utf8)
        } else {
            let image = solidImage(.systemBlue, size: CGSize(width: 3840, height: 2160))
            bytes = try #require(image.jpegData(compressionQuality: 0.8))
        }
        try bytes.write(to: file)

        let cache = ImageCacheManager(cacheDirectory: directory)
        let image = try #require(await cache.image(for: url, quality: quality))
        let bitmap = try #require(image.cgImage)
        let focused = MediaRowMetrics.featuredFocusedArtworkSize
        #expect(bitmap.width == Int(focused.width * 2))
        #expect(bitmap.height == Int(focused.height * 2))
        #expect(bitmap.alphaInfo == (isSVG ? .premultipliedLast : .noneSkipLast))
        #expect(cache.cachedImage(for: url, quality: quality) === image)
    }

    @Test
    func heroBackdropCompletesItsShowcaseAtTheFeaturedRest() {
        let height: CGFloat = 1080
        let shelfTop: CGFloat = 796
        let featuredRest: CGFloat = 400
        let standard = HeroBackdropView.scrollAppearance(featuredRest, shelfTop: shelfTop, height: height)
        let featured = HeroBackdropView.scrollAppearance(featuredRest, shelfTop: shelfTop, height: height,
                                                         showcaseTravel: featuredRest)
        #expect(standard.showcase > 0)
        #expect(featured.showcase == 0)
        #expect(height - featured.lift == shelfTop - featuredRest)
    }

    @Test
    func fitsClearLogosToTheirAspectRatioAtTheBottomOfTheTitleSlot() async throws {
        let directory = try makeCacheDirectory()
        let cache = ImageCacheManager(cacheDirectory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cell = makeCell()
        let artwork = try #require(cell.previewArtworkView as? UIImageView)
        let footerViews = try footerContent(in: artwork).subviews
        let logo = try #require(footerViews.compactMap { $0 as? UIImageView }.first { !($0 is WatchedGlyphView) })
        let caption = try #require(footerViews.compactMap { $0 as? UILabel }.first { $0.numberOfLines == 1 })

        for (source, expected) in [
            (CGSize(width: 600, height: 100), CGSize(width: 312, height: 52)),
            (CGSize(width: 500, height: 200), CGSize(width: 210, height: 84)),
            (CGSize(width: 450, height: 200), CGSize(width: 234, height: 104)),
            (CGSize(width: 200, height: 200), CGSize(width: 124, height: 124))
        ] {
            var metadata = PlexMetadata(ratingKey: "7", type: "movie", title: "North Point")
            metadata.Image = [PlexImage(type: "clearLogo", url: "/logo-\(Int(source.width)).png")]
            let item = mediaItem(metadata)
            let url = try #require(item.artwork.logo)
            let key = ImageQuality.thumb.requestURL(for: url).absoluteString.sha256Hash()
            let data = try #require(solidImage(.white, size: source).pngData())
            try data.write(to: directory.appendingPathComponent(key))
            try #require(await cache.image(for: url) != nil)

            cell.configure(item: item, imageCache: cache)
            cell.layoutIfNeeded()
            #expect(!logo.isHidden)
            #expect(logo.bounds.size == expected)
            #expect(caption.frame.minY - logo.frame.maxY == 12)
        }
    }

    @Test
    func fitsPlaybackStateBelowAnUnchangingTitleAndMetadata() throws {
        var metadata = PlexMetadata(ratingKey: "7", type: "movie", title: "North Point",
                                    Genre: [PlexTag(tag: "Drama")], duration: 7_200_000)
        let cell = makeCell()
        func configure() {
            cell.configure(item: mediaItem(metadata))
            cell.layoutIfNeeded()
        }
        configure()
        let artwork = try #require(cell.previewArtworkView as? UIImageView)
        let footer = try footerContent(in: artwork)
        let labels = footer.subviews.compactMap { $0 as? UILabel }
        let title = try #require(labels.first { $0.text == metadata.title })
        let caption = try #require(labels.first { $0.text == "\(movieLabel) · Drama" })
        let logo = try #require(footer.subviews.compactMap { $0 as? UIImageView }.first { !($0 is WatchedGlyphView) })
        let progress = try #require(footer.subviews.compactMap { $0 as? MediaProgressInfoBar }.first)
        let watched = try #require(footer.subviews.compactMap { $0 as? WatchedGlyphView }.first)
        let restingTitle = title.frame
        let restingLogoY = logo.frame.maxY
        let restingCaption = caption.frame
        #expect(caption.frame.maxY > 0)
        #expect(progress.isHidden)
        #expect(watched.isHidden)
        #expect(cell.accessibilityValue == "\(movieLabel) · Drama")

        metadata.viewCount = 1
        metadata.viewOffset = 1_200_000
        configure()
        #expect(!progress.isHidden)
        #expect(watched.isHidden)
        #expect(title.frame == restingTitle)
        #expect(logo.frame.maxY == restingLogoY)
        #expect(caption.frame == restingCaption)

        #expect(progress.frame.minY > caption.frame.maxY)
        #expect(footer.bounds.maxY - progress.frame.maxY >= 20)
        #expect(progress.frame.width >= caption.frame.width)
        #expect(progress.frame.midX == caption.frame.midX)
        let stack = try #require(progress.subviews.compactMap { $0 as? UIStackView }.first)
        let track = try #require(stack.arrangedSubviews.dropFirst().first)
        #expect(track.bounds.width > progress.bounds.width / 2)
        let remaining = try #require(stack.arrangedSubviews.compactMap { $0 as? UILabel }.first)
        let time = try #require(remaining.text)
        #expect(time == String(localized: "\(1)h \(40)m"))
        #expect(cell.accessibilityValue == "\(movieLabel) · Drama, \(String(localized: "\(time) left"))")
        let fill = try #require(track.subviews.first?.subviews.first)
        #expect(abs(fill.bounds.width - track.bounds.width / 6) < 1)

        metadata.viewOffset = nil
        configure()
        #expect(progress.isHidden)
        #expect(!watched.isHidden)
        #expect(cell.accessibilityValue == "\(movieLabel) · Drama, \(String(localized: "Watched"))")
        #expect(watched.alpha == 1)
        #expect(footer.bounds.maxY - watched.frame.maxY >= 20)
        #expect(watched.alignmentRect(forFrame: watched.frame).midY == progress.frame.midY)
        #expect(watched.frame.maxX == progress.frame.maxX)
        #expect(logo.frame.maxY == restingLogoY)
        #expect(caption.frame == restingCaption)

        metadata.duration = 45_000
        metadata.viewOffset = 30_000
        configure()
        let inProgress = String(localized: "featured.inProgress", defaultValue: "In progress")
        #expect(!progress.isHidden)
        #expect(cell.accessibilityValue == "\(movieLabel) · Drama, \(inProgress)")
    }

    @Test
    func laysOutThreeAcrossAndRestoresAnItemAtTheSavedOffset() throws {
        var tileTitle = "Before refresh"
        let row = makeRow(y: 0) { cell, _ in cell.accessibilityLabel = tileTitle }
        let inner = try #require(row.rowCollectionView)
        row.configure(kind: .featured, realCount: 4, hasSkeleton: false, contentToken: 1, initialOffset: 600)
        row.layoutIfNeeded()
        inner.layoutIfNeeded()

        let first = try #require(inner.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        let fourthPath = IndexPath(item: 3, section: 0)
        let fourth = try #require(inner.layoutAttributesForItem(at: fourthPath))
        #expect(inner.isScrollEnabled)
        #expect(first.frame.midX - MediaRowMetrics.featured.art.width / 2 == 80)
        #expect(first.frame.midX - MediaRowMetrics.featuredFocusedArtworkSize.width / 2 == 56)
        #expect(first.frame.size == CGSize(width: 600, height: 760))
        #expect(fourth.frame.minX - first.frame.minX == 1800)
        #expect(inner.contentSize.width - inner.bounds.width == 600)
        #expect(inner.contentOffset.x == 600)

        row.armFocusRestore(on: 3)
        let fourthCell = try #require(inner.cellForItem(at: fourthPath))
        #expect(row.preferredFocusEnvironments.first === fourthCell)
        #expect(inner.contentOffset.x == 600)

        inner.contentOffset.x = 0
        row.prepareFocusRestoreLayout(on: 2, savedOffset: 600)
        #expect(inner.contentOffset.x == 600)

        row.configure(kind: .featured, realCount: 6, hasSkeleton: false, contentToken: 2, initialOffset: 600)
        inner.contentOffset.x = 750
        #expect(inner.contentOffset.x == 750)
        inner.layoutIfNeeded()
        let visibleCell = try #require(inner.cellForItem(at: fourthPath))
        tileTitle = "After refresh"
        row.configure(kind: .featured, realCount: 6, hasSkeleton: false, contentToken: 3, initialOffset: 600)
        inner.layoutIfNeeded()
        #expect(inner.contentOffset.x == 750)
        #expect(inner.cellForItem(at: fourthPath) === visibleCell)
        #expect(visibleCell.accessibilityLabel == "After refresh")
        row.updateCounts(realCount: 5, hasSkeleton: false)
        #expect(inner.contentOffset.x == 600)

        var savedOffset: CGFloat?
        row.onOffsetChanged = { savedOffset = $0 }
        inner.contentOffset.x = 1200
        row.scrollViewDidEndDragging(inner, willDecelerate: true)
        #expect(savedOffset == nil)
        row.scrollViewDidEndDecelerating(inner)
        #expect(savedOffset == 1200)
        inner.contentOffset.x = 600
        row.scrollViewDidEndDragging(inner, willDecelerate: false)
        #expect(savedOffset == 600)

        row.prepareForReuse()
        row.configure(kind: .poster, realCount: 4, hasSkeleton: false, contentToken: 4, initialOffset: 0)
        #expect(inner.isScrollEnabled == false)
    }

    @Test(ExclusiveKeyWindowTrait())
    func firstFeaturedCardStaysAlignedWhenPreparedRowEntersWindow() throws {
        let row = makeRow(y: 160)
        let inner = try #require(row.rowCollectionView)
        row.configure(kind: .featured, realCount: 6, hasSkeleton: false, contentToken: 1, initialOffset: 0)

        let host = UIViewController()
        host.additionalSafeAreaInsets.left = 80
        let window = try show(row, in: host)
        defer { window.restorePreviousWindow() }

        try #require(inner.safeAreaInsets.left > 0)
        let first = try #require(inner.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        let firstArtX = inner.convert(first.frame, to: row).midX - MediaRowMetrics.featured.art.width / 2
        #expect(firstArtX == MediaRowMetrics.rowLeading)
        #expect(inner.contentOffset.x == 0)
    }

    @Test
    func featuredPreviewWithoutSourceFrameLeavesMorphCardUnconfigured() throws {
        let metadata = PlexMetadata(ratingKey: "7", type: "movie", title: "North Point")
        let item = mediaItem(metadata)
        let controller = PreviewCarouselViewController(
            items: [item], selectedIndex: 0, sourceFrame: .zero,
            sourceTarget: PreviewSourceTarget(rowID: "featured", itemID: "7"), onDismiss: { _ in })
        controller.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        controller.view.layoutIfNeeded()
        let standIn = try #require(controller.view.subviews.compactMap { $0 as? PreviewCardView }.first)
        #expect(standIn.isHidden)
        #expect(standIn.item == nil)
    }

    @Test(ExclusiveKeyWindowTrait())
    func featuredPreviewSnapshotsPreserveBothShelfAndCarouselIndices() throws {
        let row = makeRow()
        let inner = try #require(row.rowCollectionView)
        row.configure(kind: .featured, realCount: 3, hasSkeleton: false, contentToken: 1, initialOffset: 0)
        let window = try show(row, in: UIViewController())
        defer { window.restorePreviousWindow() }

        let cells = try (0..<3).map { index in
            try #require(inner.cellForItem(at: IndexPath(item: index, section: 0)) as? FeaturedMediaCell)
        }
        let artwork = try cells.map { try #require($0.previewArtworkView as? UIImageView) }
        let loaded = solidImage(.blue)
        let placeholder = artwork[2].image
        artwork[0].image = loaded
        artwork[2].image = loaded
        let indexMap = [1: 0, 2: 1]
        let entry = row.visibleEntrySnapshots(itemIndexMap: indexMap, freshlyShown: true)
        #expect(entry.map(\.itemIndex) == [1])
        #expect(entry.compactMap(\.sourceRowIndex) == [2])

        artwork[1].image = loaded
        artwork[2].image = placeholder
        let exit = row.visibleEntrySnapshots(itemIndexMap: indexMap, freshlyShown: true)
        #expect(exit.map(\.itemIndex) == [0])
        row.previewHiding = .items(Set(exit.compactMap(\.sourceRowIndex)))
        #expect(cells.map(\.contentView.isHidden) == [false, true, false])
        row.previewHiding = .all
        #expect(cells.allSatisfy { $0.contentView.isHidden })
        row.previewHiding = .none
        #expect(cells.allSatisfy { !$0.contentView.isHidden })
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: [1, 4], [false, true])
    func keepsFocusedMovieWhenFeaturedRowReorders(destination: Int, grows: Bool) async throws {
        try await checkFeaturedReorder(destination: destination, grows: grows, reuse: false)
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: [false, true])
    func keepsFocusedMovieAfterRebindingIdenticalFeaturedContent(grows: Bool) async throws {
        try await checkFeaturedReorder(destination: 1, grows: grows, reuse: true)
    }

    private func checkFeaturedReorder(destination: Int, grows: Bool, reuse: Bool) async throws {
        var items = (0..<5).map { index in
            let metadata = PlexMetadata(ratingKey: String(index), type: "movie", title: "Movie \(index)")
            return mediaItem(metadata)
        }
        let row = makeRow { cell, index in cell.configure(item: items[index]) }
        let inner = try #require(row.rowCollectionView)
        row.tileIdentity = { items[safe: $0]?.ref.itemID }
        row.liveIdentity = row.tileIdentity
        func bind(token: Int, offset: CGFloat = 0) {
            row.configure(kind: .featured, realCount: items.count, hasSkeleton: false, contentToken: token,
                          initialOffset: offset, identities: items.map(\.ref.itemID))
        }
        if reuse {
            bind(token: 1, offset: 600)
            row.prepareForReuse()
        }
        bind(token: 1)
        #expect(inner.contentOffset.x == 0)
        let window = try show(row, in: UIViewController())
        defer { window.restorePreviousWindow() }
        let system = try #require(UIFocusSystem.focusSystem(for: row))
        let original = try #require(inner.cellForItem(at: IndexPath(item: 0, section: 0)))
        system.requestFocusUpdate(to: original)
        system.updateFocusIfNeeded()
        try await waitForPlayerCondition { system.focusedItem === original }

        let movie = items.removeFirst()
        if grows {
            let metadata = PlexMetadata(ratingKey: "new", type: "movie", title: "New Movie")
            items.insert(mediaItem(metadata), at: 0)
        }
        items.insert(movie, at: destination)
        bind(token: 2)
        try await waitForPlayerCondition { row.focusedItemIndex() == destination }
        #expect((system.focusedItem as? FeaturedMediaCell)?.accessibilityLabel == movie.title)
        var selected: MediaItemRef?
        row.onSelect = { selected = items[$0].ref }
        let focusedIndex = try #require(row.focusedItemIndex())
        row.collectionView(inner, didSelectItemAt: IndexPath(item: focusedIndex, section: 0))
        #expect(selected == movie.ref)
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: [UIFocusHeading.left, .right, .up, .down])
    func directionalFocusEntryKeepsFooterMovingWithArtwork(heading: UIFocusHeading) async throws {
        let cell = FeaturedMediaCell(frame: CGRect(x: 80, y: 100, width: 600, height: 760))
        let window = try show(cell, in: UIViewController())
        defer { window.restorePreviousWindow() }

        let art = try #require(cell.previewArtworkView as? UIImageView)
        let footer = try footerContent(in: art)
        try await waitForPlayerCondition { art.layer.presentation()?.affineTransform() == .identity }

        let inheritedDuration: TimeInterval = 0.12
        cell.layer.speed = 0
        cell.layer.timeOffset = 1
        UIView.animate(withDuration: inheritedDuration) {
            cell.applyFocusEntry(heading: heading, inheritedDuration: inheritedDuration)
        }
        CATransaction.flush()
        // Sample just after the native lift, while the artwork is still growing.
        cell.layer.timeOffset += inheritedDuration * 1.25
        try await waitForPlayerCondition {
            (art.layer.presentation()?.affineTransform().a ?? 1) > 1
        }
        let liveArt = try #require(art.layer.presentation()?.affineTransform())
        let liveFooter = try #require(footer.layer.presentation()?.affineTransform())
        #expect(liveArt.a < art.transform.a)
        #expect(abs(liveFooter.a - footer.transform.a) < 0.001)
        #expect(abs(liveFooter.d - footer.transform.d) < 0.001)
    }

    @Test(ExclusiveKeyWindowTrait(), arguments: [false, true])
    func featuredFooterStaysOnArtworkDuringFocus(isWatched: Bool) async throws {
        final class Host: UIViewController {
            var sampleLift: (() -> Void)?
            override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
                super.didUpdateFocus(in: context, with: coordinator)
                guard context.nextFocusedItem === target, let sampleLift else { return }
                self.sampleLift = nil
                coordinator.addCoordinatedFocusingAnimations({ _ in sampleLift() }, completion: nil)
            }

            var target: UIView?
            override var preferredFocusEnvironments: [UIFocusEnvironment] {
                target.map { [$0] } ?? super.preferredFocusEnvironments
            }
        }
        let host = Host()
        let row = makeRow { cell, index in
            var metadata = PlexMetadata(ratingKey: String(index), type: "movie", title: "North Point",
                                        duration: 7_200_000)
            metadata.editionTitle = index == 0 ? "Extended Edition" : "Theatrical Cut"
            if isWatched {
                metadata.viewCount = 1
            } else {
                metadata.viewOffset = 1_200_000
            }
            cell.configure(item: mediaItem(metadata))
        }
        let inner = try #require(row.rowCollectionView)
        row.configure(kind: .featured, realCount: 2, hasSkeleton: false, contentToken: 1, initialOffset: 0)
        let window = try show(row, in: host)
        defer { window.restorePreviousWindow() }
        let first = try #require(inner.cellForItem(at: IndexPath(item: 0, section: 0)) as? FeaturedMediaCell)
        let second = try #require(inner.cellForItem(at: IndexPath(item: 1, section: 0)))
        let focus = try #require(UIFocusSystem.focusSystem(for: row))
        let art = try #require(first.previewArtworkView as? UIImageView)
        let overlay = art.overlayContentView
        let fade = try #require(overlay.subviews.compactMap { $0 as? GradientView }.first)
        let badges = try #require(overlay.subviews.compactMap { $0 as? ArtworkTrailingBadgesView }.first)
        #expect(first.accessibilityLabel == second.accessibilityLabel)
        #expect(first.accessibilityValue?.contains("Extended Edition") == true)
        #expect(second.accessibilityValue?.contains("Theatrical Cut") == true)
        let originalArtwork = solidImage(.systemBlue, size: CGSize(width: 16, height: 16))
        art.image = originalArtwork
        let footer = try footerContent(in: art)
        let metadata = try #require(footer.subviews.compactMap { $0 as? UILabel }.first { $0.text == movieLabel })
        let indicator = try #require(footer.subviews.first {
            isWatched ? $0 is WatchedGlyphView : $0 is MediaProgressInfoBar
        })
        #expect(!indicator.isHidden)
        func frames() -> (image: CGRect, metadata: CGRect, indicator: CGRect) {
            first.layoutIfNeeded()
            return (art.convert(first.isFocused ? art.focusedFrameGuide.layoutFrame : art.bounds, to: first),
                    metadata.convert(metadata.bounds, to: first), indicator.convert(indicator.bounds, to: first))
        }
        func move(to target: UICollectionViewCell) async throws {
            host.target = target
            host.setNeedsFocusUpdate()
            host.updateFocusIfNeeded()
            focus.requestFocusUpdate(to: target)
            focus.updateFocusIfNeeded()
            try await waitForPlayerCondition {
                focus.focusedItem === target && art.transform.isIdentity == (target !== first)
            }
        }
        try await move(to: second)
        let resting = frames()
        let restingMetadataFrame = metadata.frame
        let restingIndicatorFrame = indicator.frame
        let restingBadgeFrame = badges.frame
        #expect(badges.showsDot)
        #expect(!badges.showsBadges)
        #expect(first.previewArtworkBounds == art.bounds)
        let sourceWindow = try #require(first.window)
        func capture(freshlyShown: Bool = false) -> PreviewEntrySnapshot? {
            PreviewEntrySnapshot.capture(first, itemIndex: 0, in: sourceWindow, freshlyShown: freshlyShown)
        }
        var sampled = false
        host.sampleLift = {
            #expect(first.isPreviewArtworkLiftAnimating)
            #expect(capture() == nil)
            #expect(capture(freshlyShown: true) == nil)
            sampled = true
        }
        try await move(to: first)
        #expect(sampled)
        _ = frames()
        let metadataAtFocusUpdate = metadata.frame
        let indicatorAtFocusUpdate = indicator.frame
        try await waitForPlayerCondition {
            !first.isPreviewArtworkLiftAnimating && first.previewArtworkPresentationLayer == nil
        }
        let focused = frames()
        let badgeFrame = badges.convert(badges.bounds, to: first)
        #expect(badges.editionText == "Extended")
        #expect(badges.showsBadges)
        #expect(!badges.showsDot)
        #expect(focused.image.maxX - badgeFrame.maxX >= 32)
        #expect(badgeFrame.minY - focused.image.minY >= 20)
        #expect(badges.transform.isIdentity)
        #expect(art.image === originalArtwork)
        #expect(fade.gradientLayer.superlayer === overlay.layer)
        let visibleArtwork = art.convert(art.focusedFrameGuide.layoutFrame, to: sourceWindow)
        let snapshot = try #require(capture())
        #expect(abs(snapshot.sourceFrame.minX - visibleArtwork.minX) < 1)
        #expect(abs(snapshot.sourceFrame.minY - visibleArtwork.minY) < 1)
        #expect(abs(snapshot.sourceFrame.width - visibleArtwork.width) < 1)
        #expect(abs(snapshot.sourceFrame.height - visibleArtwork.height) < 1)
        #expect(snapshot.sourceFrame.width > art.convert(art.bounds, to: sourceWindow).width)
        #expect(abs(snapshot.snapshotView.bounds.width - snapshot.sourceFrame.width) < 1)
        #expect(abs(snapshot.snapshotView.bounds.height - snapshot.sourceFrame.height) < 1)

        do {
            let growth = CABasicAnimation(keyPath: "transform")
            growth.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            growth.toValue = NSValue(caTransform3D: art.layer.transform)
            growth.duration = 1
            growth.speed = 0
            growth.timeOffset = 0.5
            art.layer.add(growth, forKey: "testPreviewGrowth")
            defer { art.layer.removeAnimation(forKey: "testPreviewGrowth") }
            try await waitForPlayerCondition {
                guard let presentation = art.layer.presentation() else { return false }
                return presentation.affineTransform().a < art.transform.a - 0.005
            }

            let visibleLayer = try #require(art.layer.presentation())
            let windowLayer = try #require(sourceWindow.layer.presentation())
            let onscreen = visibleLayer.convert(art.focusedFrameGuide.layoutFrame, to: windowLayer)
            let midGrowth = try #require(capture())
            #expect(midGrowth.sourceFrame.width < snapshot.sourceFrame.width - 2)
            #expect(midGrowth.sourceFrame == onscreen)
            #expect(abs(midGrowth.snapshotView.bounds.width - onscreen.width) < 1)
            #expect(abs(midGrowth.snapshotView.bounds.height - onscreen.height) < 1)
        }

        #expect(metadata.frame == metadataAtFocusUpdate)
        #expect(indicator.frame == indicatorAtFocusUpdate)
        #expect(focused.image.width > resting.image.width)
        #expect(focused.metadata.height > resting.metadata.height)
        #expect(footer.transform == art.transform.inverted())
        #expect(metadata.transform.isIdentity)
        #expect(indicator.transform.isIdentity)
        #expect(metadata.frame == restingMetadataFrame)
        #expect(indicator.frame == restingIndicatorFrame)
        #expect(fade.frame == overlay.bounds)
        #expect(focused.metadata.minX - focused.image.minX >= 32)
        #expect(focused.image.maxX - focused.indicator.maxX >= 36)
        #expect(focused.image.maxY - focused.indicator.maxY >= 20)

        row.resetVisibleFocusAppearance(except: 0)
        #expect(badges.showsBadges)
        #expect(metadata.frame == metadataAtFocusUpdate)

        // Simulate preview cleanup before the original tile gets an unfocus callback.
        row.resetVisibleFocusAppearance(except: 1)
        #expect(art.transform.isIdentity)
        #expect(footer.transform.isIdentity)
        #expect(metadata.frame == restingMetadataFrame)
        #expect(indicator.frame == restingIndicatorFrame)
        #expect(badges.frame == restingBadgeFrame)
        #expect(badges.showsDot)
        #expect(!badges.showsBadges)

        // Refresh the focused cell while its appearance is still reset.
        try #require(focus.focusedItem === first)
        var refresh = PlexMetadata(ratingKey: "0", type: "movie", title: "North Point", duration: 7_200_000)
        refresh.editionTitle = "Extended Edition"
        refresh.viewOffset = 900_000
        first.configure(item: mediaItem(refresh))
        #expect(!art.transform.isIdentity)
        #expect(footer.transform == art.transform.inverted())
        #expect(metadata.frame == metadataAtFocusUpdate)
        #expect(badges.showsBadges)
        art.image = originalArtwork

        try await move(to: second)
        #expect(art.image === originalArtwork)
        #expect(frames().metadata == resting.metadata)
        #expect(badges.showsDot)
        first.prepareForReuse()
        #expect(!badges.showsDot)
        #expect(badges.editionText == nil)
        #expect(first.accessibilityValue == nil)
    }
}

private nonisolated final class FeaturedArtworkProtocol: URLProtocol {
    private static let counts = Mutex<[URL: Int]>([:])

    static func requestCount(for url: URL) -> Int {
        counts.withLock { $0[url, default: 0] }
    }

    private static let pending = Mutex<[URL: FeaturedArtworkProtocol]>([:])
    private static let image = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAFCAIAAADtz9qMAAAAEElEQVR4nGP4z8AARwxkcACbwRPtBhPQCgAAAABJRU5ErkJggg=="
    )!

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FeaturedArtworkProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let source = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "url" }?.value ?? url.path
        if source.hasPrefix("/library/metadata/delayed-"), source.hasSuffix("/squareArt") {
            Self.pending.withLock { $0[url] = self }
            return
        }
        let count = Self.counts.withLock {
            $0[url, default: 0] += 1
            return $0[url, default: 0]
        }
        let sized = url.path == "/photo/:/transcode"
        if sized, source.contains("/limited-"), count == 1 {
            respond(to: url, status: 429)
            return
        }
        let refusedSize = source.hasPrefix("/library/metadata/original") && sized
        let status = source.hasSuffix("/squareArt") || refusedSize ? 404 : 200
        respond(to: url, status: status)
    }

    static func finishDelayedSquare(at url: URL, data: Data = image) -> Bool {
        guard let pending = pending.withLock({ $0.removeValue(forKey: url) }) else { return false }
        pending.respond(to: url, status: 200, data: data)
        return true
    }

    private func respond(to url: URL, status: Int, data: Data = image) {
        guard let response = HTTPURLResponse(url: url, statusCode: status,
                                             httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if status == 200 { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        guard let url = request.url else { return }
        Self.pending.withLock { $0[url] = nil }
    }
}
