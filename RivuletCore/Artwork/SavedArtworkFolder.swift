// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A folder in Caches for artwork finished on the device (`ContinueWatchingCardStore`, `TitleLogoStore`).
// ponytail: pruned by age (30 days since saved) at first use, as the tvOS card cache is.
nonisolated struct SavedArtworkFolder: Sendable {
    private let directory: URL?
    private let version: Int

    init(name: String, version: Int) {
        self.version = version
        let files = FileManager.default
        directory = files.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent(name, isDirectory: true)
        guard let directory else { return }
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let cutoff = Date(timeIntervalSinceNow: -30 * 24 * 60 * 60)
        for file in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let saved = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if (saved ?? .distantPast) < cutoff { try? files.removeItem(at: file) }
        }
    }

    func clear() {
        guard let directory else { return }
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func read<Value: Decodable>(_ type: Value.Type, _ key: String) -> Value? {
        guard let url = file(key), let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(type, from: data)
    }

    func write(_ value: some Encodable, _ key: String) {
        guard let url = file(key) else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(value).write(to: url, options: .atomic)
    }

    private func file(_ key: String) -> URL? {
        directory?.appendingPathComponent(
            SHA256.hash(data: Data("\(version)#\(key)".utf8)).map { String(format: "%02x", $0) }.joined())
    }

    // MARK: - Images

    /// An image's address without its server or token, which change while the image does not.
    static func stableID(_ url: URL) -> String {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .filter { !["x-plex-token", "api_key"].contains($0.name.lowercased()) }
            .map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&") ?? ""
        return "\(url.path)?\(query)"
    }

    /// `image` redrawn to fit `box`, in pixels, keeping its transparency.
    static func fitted(_ image: CGImage, in box: CGSize) -> CGImage? {
        let ratio = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
        let width = Int((CGFloat(image.width) * ratio).rounded()), height = Int((CGFloat(image.height) * ratio).rounded())
        guard width > 0, height > 0,
              let context = ContinueWatchingCardCompositor.bitmap(width: width, height: height, alpha: .premultipliedLast)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Decoded here, off the main thread, not at first draw.
    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func encode(_ image: CGImage, _ type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
