// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// An artwork's representative color, for the episode card's tinted fade. Apple's TV app gets
// this color from its server; Rivulet reads it once per image from a 16x9 sample, off the main thread.

import UIKit

@MainActor
enum ArtworkTint {
    private static let cache = NSCache<NSURL, UIColor>()
    private static let bitmapColors = NSMapTable<UIImage, UIColor>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func cached(for url: URL) -> UIColor? { cache.object(forKey: url as NSURL) }

    static func color(for url: URL, image: UIImage) async -> UIColor? {
        if let hit = cached(for: url) { return hit }
        guard let color = await sampleColor(for: image) else { return nil }
        cache.setObject(color, forKey: url as NSURL)
        return color
    }

    static func cached(for image: UIImage) -> UIColor? { bitmapColors.object(forKey: image) }

    static func color(for image: UIImage) async -> UIColor? {
        if let hit = cached(for: image) { return hit }
        guard let color = await sampleColor(for: image) else { return nil }
        bitmapColors.setObject(color, forKey: image)
        return color
    }

    private static func sampleColor(for image: UIImage) async -> UIColor? {
        guard let cgImage = image.cgImage, let color = await ArtworkColor.sample(cgImage) else { return nil }
        return UIColor(red: color.x, green: color.y, blue: color.z, alpha: 1)
    }
}
