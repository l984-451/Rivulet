// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  AetherVideoSurfaceView.swift
//  Rivulet
//
//  SwiftUI wrapper for AetherEngine's render surface. The engine attaches the
//  active backend's layer and re-attaches it across session swaps. Never bind
//  an AVPlayerLayer to `currentAVPlayer` instead: that covers one backend only.
//

import SwiftUI
import AetherEngine

struct AetherVideoSurfaceView: UIViewRepresentable {
    let player: AetherPlayer
    var fillsScreen = false
    /// Edge fade: a fraction of the surface's width (left/right bands) and
    /// height (top/bottom bands) over which the picture fades from fully
    /// opaque to fully transparent towards each edge. 0 (the default) keeps
    /// the surface hard-edged; the tvOS guide's embedded hover preview uses a
    /// small value so the video melts into the backdrop.
    var edgeFade: CGFloat = 0
    /// Corner radius for the fade mask's rounded corners, in points — the
    /// same continuous-curve squircle the guide grid's cells use. The fade
    /// follows the rounded-rect boundary, so the fade band itself keeps the
    /// squircle shape at the corners. Requires `edgeFade` > 0; 0 (the
    /// default) keeps square corners.
    var edgeFadeCornerRadius: CGFloat = 0
    var mover: VideoSurfaceMover?
    /// When set, the representable adopts this surface instead of creating its
    /// own. The owner (e.g. `GuideEmbeddedPreview`) keeps it alive across
    /// SwiftUI dismantles, so the engine's picture is never left without a
    /// presenting surface during a guide ↔ full-screen swap. Dismantling does
    /// NOT unbind an adopted surface — the owner decides when it goes away.
    var sharedSurface: AetherPlayerView?

    @MainActor
    final class Coordinator {
        var boundPlayer: AetherPlayer?
        /// False when the surface is externally owned (see `sharedSurface`):
        /// dismantling must leave it bound for the owner to reuse.
        var ownsSurface = true
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> EdgeFadeHostView {
        let surface = sharedSurface ?? AetherPlayerView()
        player.bind(view: surface)
        player.fillsScreen = fillsScreen
        context.coordinator.boundPlayer = player
        context.coordinator.ownsSurface = sharedSurface == nil
        mover?.attach(surface)
        let container = VideoSurfaceContainerView(surface: surface)
        return EdgeFadeHostView(inner: container, edgeFade: edgeFade,
                                cornerRadius: edgeFadeCornerRadius)
    }

    func updateUIView(_ uiView: EdgeFadeHostView, context: Context) {
        if player.fillsScreen != fillsScreen { player.fillsScreen = fillsScreen }
        guard context.coordinator.boundPlayer !== player else { return }
        context.coordinator.boundPlayer?.unbind(view: uiView.inner.surface)
        player.bind(view: uiView.inner.surface)
        context.coordinator.boundPlayer = player
    }

    static func dismantleUIView(_ uiView: EdgeFadeHostView, coordinator: Coordinator) {
        if coordinator.ownsSurface {
            coordinator.boundPlayer?.unbind(view: uiView.inner.surface)
        }
        coordinator.boundPlayer = nil
    }
}

/// Transparent wrapper that owns the optional edge-fade mask. The engine's
/// container is a plain subview filling the host; the mask scales with the
/// host's bounds, so the fade bands stay proportional at any surface size.
final class EdgeFadeHostView: UIView {
    let inner: VideoSurfaceContainerView<AetherPlayerView>
    private let fadeMaskLayer = CALayer()
    private let edgeFade: CGFloat
    private let cornerRadius: CGFloat

    init(inner: VideoSurfaceContainerView<AetherPlayerView>, edgeFade: CGFloat,
         cornerRadius: CGFloat = 0) {
        self.inner = inner
        self.edgeFade = edgeFade
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        inner.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        inner.frame = bounds
        addSubview(inner)
        if edgeFade > 0 {
            // One single fade mechanism: the SDF mask fades from the
            // rounded-rect boundary inward, so the fade band keeps the
            // squircle shape at the corners with no double fade.
            inner.layer.mask = fadeMaskLayer
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        inner.frame = bounds
        guard edgeFade > 0 else { return }
        fadeMaskLayer.frame = bounds
        // The mask is generated in point units; regenerate only on size change.
        let w = max(1, Int(bounds.width.rounded()))
        let h = max(1, Int(bounds.height.rounded()))
        if let mask = Self.fadeMaskImage(xFraction: edgeFade, yFraction: edgeFade,
                                         cornerRadius: cornerRadius, width: w, height: h) {
            fadeMaskLayer.contents = mask
        }
    }

    /// Alpha ramps linearly from 0 at the rounded-rect boundary to 1 over a
    /// band of points inward from it, computed from the analytic signed
    /// distance field of a rounded box. Because the fade follows the actual
    /// rounded-rect boundary, the iso-alpha contours are squircles — the
    /// corners read as rounded (same continuous curve as the guide grid's
    /// cells) instead of square. Generated in point units and cached.
    private static var maskCache: [String: CGImage] = [:]

    static func fadeMaskImage(xFraction: CGFloat, yFraction: CGFloat, cornerRadius: CGFloat,
                              width w: Int, height h: Int) -> CGImage? {
        let key = "\(w)x\(h):\(xFraction)x\(yFraction):\(cornerRadius)"
        if let cached = maskCache[key] { return cached }
        guard w > 0, h > 0 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let r = min(max(cornerRadius, 0), min(CGFloat(w), CGFloat(h)) / 2)
        // The fade band width, in points, measured inward from the boundary.
        let band = max(1, min(xFraction * CGFloat(w), yFraction * CGFloat(h)))
        // Core rect half-extents: the rounded box is the core rect dilated by r.
        let coreX = CGFloat(w) / 2 - r
        let coreY = CGFloat(h) / 2 - r
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            // Premultiplied white: RGB stays 255, only alpha varies.
            let qy = abs(CGFloat(y) + 0.5 - CGFloat(h) / 2) - coreY
            for x in 0..<w {
                let qx = abs(CGFloat(x) + 0.5 - CGFloat(w) / 2) - coreX
                // Signed distance to the rounded box (negative inside):
                // min(max(qx, qy), 0) + length(max(q, 0)) - r.
                let mx = max(qx, 0), my = max(qy, 0)
                let sd = min(max(qx, qy), 0) + (mx * mx + my * my).squareRoot() - r
                let a = min(1, max(0, -sd / band))
                let i = (y * w + x) * 4
                data[i] = 255
                data[i + 1] = 255
                data[i + 2] = 255
                data[i + 3] = UInt8(max(0, min(1, a) * 255))
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        maskCache[key] = image
        return image
    }
}
