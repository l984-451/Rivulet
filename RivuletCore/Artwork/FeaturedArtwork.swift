// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

nonisolated struct FeaturedArtwork: Hashable, Sendable {
    enum Kind: Sendable { case square, backdrop, poster }

    let kind: Kind
    let url: URL

    static func candidates(_ artwork: MediaArtwork) -> [Self] {
        let sources: [(Kind, URL?)] = [(.square, artwork.square), (.backdrop, artwork.backdrop), (.poster, artwork.poster)]
        var result: [Self] = []
        for (kind, url) in sources {
            guard let url, !result.contains(where: { $0.url == url }) else { continue }
            result.append(Self(kind: kind, url: url))
        }
        return result
    }

    @MainActor
    static func load<Bitmap: Sendable>(_ requests: ArraySlice<Self>, showingCached: Bool,
                                       waitForFallback: @escaping @Sendable () async -> Void = {
                                           try? await Task.sleep(for: .milliseconds(350))
                                       },
                                       fetch: @escaping @Sendable (Self) async -> Bitmap?,
                                       display: (Self, Bitmap) async -> Void) async {
        @Sendable func firstAvailable(_ candidates: ArraySlice<Self>) async -> (Self, Bitmap)? {
            for candidate in candidates {
                guard !Task.isCancelled else { break }
                if let image = await fetch(candidate) { return (candidate, image) }
            }
            return nil
        }

        guard !showingCached, requests.first?.kind == .square, requests.count > 1 else {
            if let (request, image) = await firstAvailable(requests), !Task.isCancelled {
                await display(request, image)
            }
            return
        }

        await withTaskGroup(of: (Self, Bitmap)?.self) { group in
            group.addTask { await firstAvailable(requests.prefix(1)) }
            group.addTask {
                await waitForFallback()
                return nil
            }
            // Either a square miss or the deadline starts the same fallback, whichever comes first.
            var startedFallback = false
            for await result in group {
                guard !Task.isCancelled else { return }
                if let (request, image) = result {
                    await display(request, image)
                    if request.kind == .square {
                        group.cancelAll()
                        break
                    }
                } else if !startedFallback {
                    startedFallback = true
                    group.addTask { await firstAvailable(requests.dropFirst()) }
                }
            }
        }
    }
}

nonisolated enum FeaturedFade {
    static let neutralWhite = 0.10
    static let stops: [(location: CGFloat, opacity: CGFloat)] = [
        (0.55, 0), (0.65, 0.22), (0.75, 0.70), (0.90, 0.98), (1, 1)
    ]

    static func tint(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        rgb * 0.42 + SIMD3(repeating: 0.04)
    }
}

extension MediaItem {
    var featuredMetadata: String {
        let genres = (genres ?? []).filter { !$0.isEmpty }.prefix(2)
        return ([kind.titleKindLabel] + genres).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
