// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// The clear logos the iOS and Mac heroes and detail pages draw, kept in memory and on disk at the
/// largest size any of them uses. Plex sends its logos at full size and marked no-cache.
nonisolated enum TitleLogoStore {
    final class Logo: Sendable {
        let image: CGImage
        /// `SavedArtworkFolder.stableID` of the file it came from.
        let id: String

        init(image: CGImage, id: String) {
            self.image = image
            self.id = id
        }
    }

    private struct Saved: Codable {
        let image: Data
        let id: String
    }

    /// 400 x 120 pt, the Mac detail page's, at 3x.
    static let box = CGSize(width: 1200, height: 360)

    private static let memory: NSCache<NSString, Logo> = {
        let cache = NSCache<NSString, Logo>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()
    private static let folder = SavedArtworkFolder(name: "TitleLogoStore", version: 1)

    static func cached(_ key: String) -> Logo? { memory.object(forKey: key as NSString) }

    @concurrent static func saved(_ key: String) async -> Logo? {
        if let logo = cached(key) { return logo }
        guard let saved = folder.read(Saved.self, key), let image = SavedArtworkFolder.decode(saved.image) else { return nil }
        return keep(Logo(image: image, id: saved.id), key)
    }

    /// Shrinks a downloaded logo to `box` and saves it. A smaller one is kept as it is.
    @concurrent static func save(_ image: CGImage, id: String, _ key: String) async -> Logo? {
        let fits = CGFloat(image.width) <= box.width && CGFloat(image.height) <= box.height
        guard let drawn = fits ? image : SavedArtworkFolder.fitted(image, in: box) else { return nil }
        if let data = SavedArtworkFolder.encode(drawn, .png) { folder.write(Saved(image: data, id: id), key) }
        return keep(Logo(image: drawn, id: id), key)
    }

    private static func keep(_ logo: Logo, _ key: String) -> Logo {
        memory.setObject(logo, forKey: key as NSString, cost: logo.image.bytesPerRow * logo.image.height)
        return logo
    }

    static func clearMemory() { memory.removeAllObjects() }

    static func clear() {
        clearMemory()
        folder.clear()
    }
}
