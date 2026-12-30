// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import MetalKit
import MetalPerformanceShaders
import UIKit

/// The setup landing's backdrop: `WelcomeGlowShader` draws the icon's R,
/// blurred, with its colors spilling across the screen and a soft stream
/// running down it; stars twinkle above in Core Animation.
final class WelcomeGlowView: UIView {

    enum Style {
        case welcome
        /// The R melted into moving color (Year in Review): drawn small and
        /// Gaussian-blurred up, with no stars and no darkening behind text.
        case blurred
    }

    /// Off holds a still frame, where the clock stopped.
    var isAnimating = true {
        didSet { if isAnimating != oldValue { updateMotion() } }
    }

    private enum Layout {
        /// The R's canvas height in screen heights, and the R UV at the screen's centre
        /// (0.55 puts the top of the R's top stroke at the top of the screen).
        static let size: CGFloat = 1.25
        static let centerY: Float = 0.55
        static let starCount = 28
        /// `.blurred` draws at 1/8 of the view's size; the blur's sigma is in those pixels.
        static let blurDownscale: CGFloat = 8
        /// `.blurred` scales the R with the view's width (2.4 heights on a 4:1 banner), never below `size`.
        static let blurredSizePerAspect: CGFloat = 0.6
        static let blurredCenterY: Float = 0.5
        static let blurSigma: Float = 4
    }

    private let style: Style
    private let metalView = MTKView()
    private var renderer: Renderer?
    private let stars = CALayer()

    init(frame: CGRect = .zero, style: Style = .welcome) {
        self.style = style
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        metalView.autoResizeDrawable = style == .welcome
        metalView.frame = bounds
        metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(metalView)
        layer.addSublayer(stars)
        GlowAssets.whenReady { [weak self] assets in self?.attach(assets) }
        NotificationCenter.default.addObserver(self, selector: #selector(updateMotion),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        stars.frame = bounds
        if style == .welcome, stars.sublayers == nil, bounds.width > 0 { scatterStars() }
        if style == .blurred, bounds.width > 0 {
            let size = CGSize(width: (bounds.width / Layout.blurDownscale).rounded(.up),
                              height: (bounds.height / Layout.blurDownscale).rounded(.up))
            if metalView.drawableSize != size {
                metalView.drawableSize = size
                metalView.setNeedsDisplay()
            }
        }
    }

    /// Shows nothing (the black backdrop) until the shared assets are built off the main thread.
    private func attach(_ assets: GlowAssets) {
        renderer = Renderer(view: metalView, style: style, assets: assets)
        updateMotion()
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateMotion()
    }

    /// Draws only while on screen, and holds one still frame under Reduce Motion.
    @objc private func updateMotion() {
        let moving = Self.isVisible(window) && isAnimating && !UIAccessibility.isReduceMotionEnabled
        renderer?.isRunning = moving
        metalView.isPaused = !moving
        metalView.enableSetNeedsDisplay = !moving
        if !moving { metalView.setNeedsDisplay() }
        for star in stars.sublayers ?? [] {
            star.removeAllAnimations()
            if moving { SplashStar.addTwinkle(to: star) }
        }
    }

    /// On a window with no player presented over it: a drawable can block while video plays behind.
    private static func isVisible(_ window: UIWindow?) -> Bool {
        guard let window else { return false }
        var presented = window.rootViewController
        while let next = presented?.presentedViewController {
            if next is PlayerContainerViewController || next is LiveTVAetherPlayerViewController { return false }
            presented = next
        }
        return true
    }

    /// Stars gathered around the R, thinning toward the edges.
    private func scatterStars() {
        let image = SplashStar.image
        for _ in 0..<Layout.starCount {
            let x = (CGFloat.random(in: 0...1) + CGFloat.random(in: 0...1)) / 2
            let y = (CGFloat.random(in: 0...1) + CGFloat.random(in: 0...1)) / 2
            let size = CGFloat.random(in: 0...1) < 0.15 ? CGFloat.random(in: 13...19) : CGFloat.random(in: 6...11)
            let star = CALayer()
            star.contents = image
            star.compositingFilter = "screenBlendMode"
            star.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            star.position = CGPoint(x: bounds.width * (0.05 + x * 0.9),
                                    y: bounds.height * (0.05 + y * 0.9))
            star.opacity = 0.6
            stars.addSublayer(star)
        }
        updateMotion()
    }

    // MARK: - Renderer

    private struct Uniforms {
        var time: Float
        var flowScale: SIMD2<Float>
        var flowCenter: SIMD2<Float>
        var starScale: SIMD2<Float>
        var starfield: Float
        var scrim: Float
    }

    /// Device, queue, pipeline and textures, built once per process off the main thread.
    nonisolated private final class GlowAssets: @unchecked Sendable {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
        let textures: [MTLTexture]

        @MainActor private static var shared: GlowAssets?
        @MainActor private static var waiters: [(GlowAssets) -> Void] = []
        @MainActor private static var started = false

        @MainActor static func whenReady(_ body: @escaping (GlowAssets) -> Void) {
            if let shared { body(shared); return }
            waiters.append(body)
            guard !started else { return }
            started = true
            Task.detached(priority: .utility) {
                guard let assets = GlowAssets() else { return }
                await MainActor.run {
                    shared = assets
                    let pending = waiters
                    waiters = []
                    for body in pending { body(assets) }
                }
            }
        }

        init?() {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
                  let library = try? device.makeLibrary(source: WelcomeGlowShader.source, options: nil)
            else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "welcomeVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "welcomeFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let loader = MTKTextureLoader(device: device)
            // The maps are data, not pictures: no color conversion.
            let options: [MTKTextureLoader.Option: Any] = [.SRGB: false]
            guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
                  let flow = Bundle.main.url(forResource: "WelcomeFlow", withExtension: "png")
                    .flatMap({ try? loader.newTexture(URL: $0, options: options) }),
                  let spill = Bundle.main.url(forResource: "WelcomeSpill", withExtension: "png")
                    .flatMap({ try? loader.newTexture(URL: $0, options: options) }),
                  let sky = UIImage(named: "WelcomeStars")?.cgImage
                    .flatMap({ try? loader.newTexture(cgImage: $0, options: options) })
            else { return nil }
            self.device = device
            self.queue = queue
            self.pipeline = pipeline
            textures = [flow, spill, sky]
        }
    }

    private final class Renderer: NSObject, MTKViewDelegate {
        private let queue: MTLCommandQueue
        private let pipeline: MTLRenderPipelineState
        private let textures: [MTLTexture]
        private let style: Style
        private let blur: MPSImageGaussianBlur?
        private var offscreen: MTLTexture?

        /// Seconds of motion so far; stands still while not running.
        private var elapsed: CFTimeInterval = 0
        private var runningSince: CFTimeInterval?
        var isRunning: Bool {
            get { runningSince != nil }
            set {
                let now = CACurrentMediaTime()
                if newValue, runningSince == nil { runningSince = now }
                if !newValue, let since = runningSince { elapsed += now - since; runningSince = nil }
            }
        }
        private var time: Float { Float(elapsed + (runningSince.map { CACurrentMediaTime() - $0 } ?? 0)) }

        init(view: MTKView, style: Style, assets: GlowAssets) {
            let device = assets.device
            queue = assets.queue
            pipeline = assets.pipeline
            self.style = style
            textures = assets.textures
            if style == .blurred, MPSSupportsMTLDevice(device) {
                let blur = MPSImageGaussianBlur(device: device, sigma: Layout.blurSigma)
                blur.edgeMode = .clamp
                self.blur = blur
            } else {
                blur = nil
            }
            super.init()
            view.device = device
            view.colorPixelFormat = .bgra8Unorm
            // The blur writes the drawable; `.blurred` sets its small size in layoutSubviews.
            view.framebufferOnly = blur == nil
            view.preferredFramesPerSecond = 30
            view.delegate = self
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard view.drawableSize.height > 0, WelcomeGlowView.isVisible(view.window),
                  let drawable = view.currentDrawable,
                  let buffer = queue.makeCommandBuffer() else { return }
            let target = blur == nil ? drawable.texture : offscreenTexture(like: drawable.texture)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            let aspect = Float(view.drawableSize.width / view.drawableSize.height)
            let welcome = style == .welcome
            let size = Float(welcome ? Layout.size : max(Layout.size, CGFloat(aspect) * Layout.blurredSizePerAspect))
            var uniforms = Uniforms(
                time: time,
                flowScale: SIMD2(aspect / (size * 5 / 3), 1 / size),
                flowCenter: SIMD2(0.5, welcome ? Layout.centerY : Layout.blurredCenterY),
                starScale: SIMD2(aspect / (5 / 3), 1),
                starfield: welcome ? 0.8 : 0,
                scrim: welcome ? 0.65 : 0)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            blur?.encode(commandBuffer: buffer, sourceTexture: target, destinationTexture: drawable.texture)
            buffer.present(drawable)
            buffer.commit()
        }

        private func offscreenTexture(like drawable: MTLTexture) -> MTLTexture {
            if let offscreen, offscreen.width == drawable.width, offscreen.height == drawable.height {
                return offscreen
            }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: drawable.pixelFormat, width: drawable.width, height: drawable.height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            let texture = queue.device.makeTexture(descriptor: descriptor) ?? drawable
            offscreen = texture
            return texture
        }
    }
}
