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
    /// the surface hard-edged; the tvOS guide's embedded hover preview uses
    /// a small value so the video melts into the backdrop instead of ending
    /// on a hard rectangle.
    var edgeFade: CGFloat = 0
    var mover: VideoSurfaceMover?

    @MainActor
    final class Coordinator {
        var boundPlayer: AetherPlayer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> EdgeFadeHostView {
        let surface = AetherPlayerView()
        player.bind(view: surface)
        player.fillsScreen = fillsScreen
        context.coordinator.boundPlayer = player
        mover?.attach(surface)
        let container = VideoSurfaceContainerView(surface: surface)
        return EdgeFadeHostView(inner: container, edgeFade: edgeFade)
    }

    func updateUIView(_ uiView: EdgeFadeHostView, context: Context) {
        if player.fillsScreen != fillsScreen { player.fillsScreen = fillsScreen }
        guard context.coordinator.boundPlayer !== player else { return }
        context.coordinator.boundPlayer?.unbind(view: uiView.inner.surface)
        player.bind(view: uiView.inner.surface)
        context.coordinator.boundPlayer = player
    }

    static func dismantleUIView(_ uiView: EdgeFadeHostView, coordinator: Coordinator) {
        coordinator.boundPlayer?.unbind(view: uiView.inner.surface)
        coordinator.boundPlayer = nil
    }
}

/// Transparent wrapper that owns the optional edge-fade mask. The engine's
/// container is a plain subview filling the host; the mask scales with the
/// host's bounds, so the fade bands stay proportional at any surface size.
final class EdgeFadeHostView: UIView {
    let inner: VideoSurfaceContainerView<AetherPlayerView>
    private let maskLayer = CALayer()

    init(inner: VideoSurfaceContainerView<AetherPlayerView>, edgeFade: CGFloat) {
        self.inner = inner
        super.init(frame: .zero)
        inner.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        inner.frame = bounds
        addSubview(inner)
        if edgeFade > 0, let mask = Self.fadeMaskImage(xFraction: edgeFade, yFraction: edgeFade) {
            maskLayer.contents = mask
            maskLayer.frame = bounds
            layer.mask = maskLayer
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        inner.frame = bounds
        if layer.mask != nil { maskLayer.frame = bounds }
    }

    /// Alpha ramps linearly from 0 at each edge to 1 across a band covering
    /// `xFraction` of the width (left/right) and `yFraction` of the height
    /// (top/bottom); the interior is fully opaque. Per-pixel alpha is the
    /// min of the four edge ramps, so corners fade on both axes. Small and
    /// static: generated once per fraction and scaled by CoreAnimation.
    private static var maskCache: [String: CGImage] = [:]

    static func fadeMaskImage(xFraction: CGFloat, yFraction: CGFloat) -> CGImage? {
        let key = "\(xFraction)x\(yFraction)"
        if let cached = maskCache[key] { return cached }
        let w = 320, h = 180
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bandX = max(1, xFraction * CGFloat(w))
        let bandY = max(1, yFraction * CGFloat(h))
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            // Premultiplied white: RGB stays 255, only alpha varies.
            let fy = min(1, min(CGFloat(y), CGFloat(h - 1 - y)) / bandY)
            for x in 0..<w {
                let fx = min(1, min(CGFloat(x), CGFloat(w - 1 - x)) / bandX)
                let i = (y * w + x) * 4
                data[i] = 255
                data[i + 1] = 255
                data[i + 2] = 255
                data[i + 3] = UInt8(max(0, min(1, min(fx, fy)) * 255))
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        maskCache[key] = image
        return image
    }
}