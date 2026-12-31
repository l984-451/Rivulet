// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// An artwork's representative color, for the episode card's tinted fade. Apple's TV app gets
// this color from its server; Rivulet reads it once per image from a 16x9 sample, off the main thread.

import UIKit

@MainActor
enum ArtworkTint {
    private static let queue = DispatchQueue(label: "rivulet.artwork-tint", qos: .utility)
    private static let cache = NSCache<NSURL, UIColor>()

    static func cached(for url: URL) -> UIColor? { cache.object(forKey: url as NSURL) }

    static func color(for url: URL, image: UIImage) async -> UIColor? {
        if let hit = cached(for: url) { return hit }
        guard let cgImage = image.cgImage else { return nil }
        let color = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: sample(cgImage)) }
        }
        if let color { cache.setObject(color, forKey: url as NSURL) }
        return color
    }

    nonisolated static func sample(_ image: CGImage) -> UIColor? {
        ArtworkColor.dominant(image).map(UIColor.init(cgColor:))
    }
}
