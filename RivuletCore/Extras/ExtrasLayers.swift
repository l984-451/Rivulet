// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ExtrasLayers.swift
//  Rivulet
//
//  What each `Extra` looks like: Core Animation layers laid over the window, or a movement of the
//  window's own layer, the same on tvOS, iOS and Mac. Each app's stage hands `ExtrasShow` its root layer.
//

import AVFoundation
import CoreText
import QuartzCore

@MainActor
enum ExtrasShow {
    private static var running = false

    /// Plays `extra` on `root`. `flipped` is true where the root layer's y runs up (AppKit). One at a time.
    static func run(_ extra: Extra, on root: CALayer, flipped: Bool, scale: CGFloat) {
        guard !running else { return }
        running = true
        var seconds: TimeInterval = 0
        // The centre, measured from the anchor point (the middle on UIKit, a corner on AppKit).
        let pivot = CGPoint(x: root.bounds.width * (0.5 - root.anchorPoint.x),
                            y: root.bounds.height * (0.5 - root.anchorPoint.y))
        if let motion = ExtrasLayers.motion(extra, pivot: pivot) {
            root.add(motion, forKey: "extra")
            seconds = motion.duration
        }
        if let (effect, length) = ExtrasLayers.overlay(extra, size: root.bounds.size, scale: scale) {
            // A plain container, so the flip reaches the effect's own geometry too.
            let layer = CALayer()
            layer.frame = root.bounds
            layer.isGeometryFlipped = flipped
            layer.zPosition = 10_000
            effect.frame = layer.bounds
            layer.addSublayer(effect)
            root.addSublayer(layer)
            seconds = max(seconds, length)
            Task { try? await Task.sleep(for: .seconds(length)); layer.removeFromSuperlayer() }
        }
        if extra == .swim { Task { try? await Task.sleep(for: .seconds(1.45)); ExtrasSound.oneUp() } }
        Task { try? await Task.sleep(for: .seconds(seconds)); running = false }
    }
}

@MainActor
enum ExtrasLayers {
    /// The icon's colors.
    static let palette: [CGColor] = [
        CGColor(red: 0.30, green: 0.85, blue: 0.95, alpha: 1), CGColor(red: 0.55, green: 0.42, blue: 1.00, alpha: 1),
        CGColor(red: 1.00, green: 0.45, blue: 0.72, alpha: 1), CGColor(red: 1.00, green: 0.78, blue: 0.42, alpha: 1),
    ]

    /// A layer to lay over the window, and how long it plays. Nil for the extras that move the window.
    static func overlay(_ extra: Extra, size: CGSize, scale: CGFloat) -> (CALayer, TimeInterval)? {
        switch extra {
        case .swim: swim(size, scale: scale)
        case .snow: snow(size)
        case .sparks: sparks(size)
        case .rain: rain(size, scale: scale)
        case .bats: bats(size)
        case .roll, .tilt, .flip: nil
        }
    }

    /// The window's own movement, turning about `pivot`. Nil for the overlay extras.
    static func motion(_ extra: Extra, pivot: CGPoint) -> CAAnimation? {
        // (degrees, time) keyframes; small steps, because matrices interpolate linearly.
        let frames: [(CGFloat, Double)]
        let duration: CFTimeInterval
        switch extra {
        case .roll: frames = [(0, 0), (360, 1)]; duration = 1.4
        case .tilt: frames = [(0, 0), (1.6, 0.06), (1.6, 0.94), (0, 1)]; duration = 7
        case .flip: frames = [(0, 0), (180, 0.17), (180, 0.83), (0, 1)]; duration = 5
        default: return nil
        }
        var values: [NSValue] = [], times: [NSNumber] = []
        for (a, b) in zip(frames, frames.dropFirst()) {
            let steps = max(1, Int(abs(b.0 - a.0) / 10))
            for step in 0..<steps {
                let t = Double(step) / Double(steps)
                values.append(turn(a.0 + (b.0 - a.0) * t, about: pivot))
                times.append(NSNumber(value: a.1 + (b.1 - a.1) * t))
            }
        }
        values.append(turn(frames.last!.0, about: pivot))
        times.append(1)
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = values
        animation.keyTimes = times
        animation.duration = duration
        animation.calculationMode = .linear
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return animation
    }

    private static func turn(_ degrees: CGFloat, about pivot: CGPoint) -> NSValue {
        let rotate = CATransform3DMakeRotation(degrees * .pi / 180, 0, 0, 1)
        let there = CATransform3DMakeTranslation(-pivot.x, -pivot.y, 0)
        let back = CATransform3DMakeTranslation(pivot.x, pivot.y, 0)
        return NSValue(caTransform3D: CATransform3DConcat(CATransform3DConcat(there, rotate), back))
    }

    // MARK: Overlays

    /// The splash's R line swims across the screen in the icon's colors, then "+30 lives".
    private static func swim(_ size: CGSize, scale: CGFloat) -> (CALayer, TimeInterval) {
        let root = CALayer()
        let art = LaunchSplashStroke.artSize
        let fit = min(size.height * 0.7 / art.height, size.width * 0.85 / art.width)
        let box = CGSize(width: art.width * fit, height: art.height * fit)
        var place = CGAffineTransform(translationX: (size.width - box.width) / 2, y: (size.height - box.height) / 2)

        let (line, anchors) = LaunchSplashStroke.polyline(LaunchSplashStroke.line, in: box)
        let (fan, _) = LaunchSplashStroke.polyline(LaunchSplashStroke.fan, in: box)
        let travel: CFTimeInterval = 1.3, tail: CFTimeInterval = 0.9
        let now = CACurrentMediaTime()
        let mask = CALayer()
        let strokes: [(LaunchSplashStroke.Polyline, CFTimeInterval, CFTimeInterval)] = [
            (line, 0, travel),
            (fan, travel * Double(anchors[LaunchSplashStroke.fanFrom] / line.length), travel * Double(fan.length / line.length)),
        ]
        for (polyline, start, length) in strokes {
            let shape = CAShapeLayer()
            shape.path = polyline.path().copy(using: &place)
            shape.fillColor = nil
            shape.strokeColor = CGColor(gray: 0, alpha: 1)
            shape.lineWidth = 80 * fit
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.strokeStart = 1
            for (key, delay) in [("strokeEnd", 0.0), ("strokeStart", tail)] {
                let draw = CABasicAnimation(keyPath: key)
                draw.fromValue = 0
                draw.toValue = 1
                draw.beginTime = now + start + delay
                draw.duration = length
                draw.fillMode = .backwards
                draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                shape.add(draw, forKey: key)
            }
            mask.addSublayer(shape)
        }
        let gradient = CAGradientLayer()
        gradient.frame = CGRect(origin: .zero, size: size)
        gradient.colors = palette
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        mask.frame = gradient.bounds
        gradient.mask = mask
        root.addSublayer(gradient)

        let text = CATextLayer()
        text.string = String(localized: "+30 lives")
        let fontSize = max(36, size.height * 0.09)
        text.font = CTFontCreateCopyWithSymbolicTraits(CTFontCreateUIFontForLanguage(.system, fontSize, nil)!,
                                                      fontSize, nil, .traitBold, .traitBold)
        text.fontSize = fontSize
        text.foregroundColor = CGColor(gray: 1, alpha: 1)
        text.alignmentMode = .center
        text.contentsScale = scale
        text.shadowOpacity = 0.5
        text.shadowRadius = 12
        text.shadowOffset = .zero
        text.bounds = CGRect(x: 0, y: 0, width: size.width, height: fontSize * 1.3)
        text.position = CGPoint(x: size.width / 2, y: size.height / 2)
        text.opacity = 0
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [0.6, 1.12, 1, 1]
        pop.keyTimes = [0, 0.12, 0.2, 1]
        let show = CAKeyframeAnimation(keyPath: "opacity")
        show.values = [0, 1, 1, 0]
        show.keyTimes = [0, 0.1, 0.8, 1]
        let group = CAAnimationGroup()
        group.animations = [pop, show]
        group.beginTime = now + 1.45
        group.duration = 1.9
        text.add(group, forKey: "pop")
        root.addSublayer(text)
        return (root, 3.5)
    }

    private static func snow(_ size: CGSize) -> (CALayer, TimeInterval) {
        let emitter = CAEmitterLayer()
        emitter.emitterShape = .line
        emitter.emitterPosition = CGPoint(x: size.width / 2, y: -20)
        emitter.emitterSize = CGSize(width: size.width * 1.2, height: 1)
        let flake = CAEmitterCell()
        flake.contents = dot(diameter: 32, color: CGColor(gray: 1, alpha: 1))
        flake.birthRate = Float(size.width / 40)
        flake.lifetime = Float(size.height / 90) + 3
        flake.velocity = 110
        flake.velocityRange = 40
        flake.yAcceleration = 15
        // Measured: 0 points up the screen, so π is down.
        flake.emissionLongitude = .pi
        flake.emissionRange = .pi / 8
        flake.scale = CGFloat(0.3 * grow(size))
        flake.scaleRange = 0.2
        flake.alphaRange = 0.4
        emitter.emitterCells = [flake]
        let seconds = 8 + Double(flake.lifetime)
        stop(emitter, after: 8, total: seconds)
        return (emitter, seconds)
    }

    /// Rockets rise as dots and burst on cue; sub-emitters die with their rocket, so each burst is its own.
    private static func sparks(_ size: CGSize) -> (CALayer, TimeInterval) {
        let root = CALayer()
        root.addSublayer(shade(size, alpha: 0.4, seconds: 9))
        let now = CACurrentMediaTime()
        let spark = dot(diameter: 24, color: CGColor(gray: 1, alpha: 1))
        let rise: CFTimeInterval = 0.8
        for i in 0..<9 {
            let start = now + Double(i) * 0.65 + .random(in: 0...0.3)
            let target = CGPoint(x: size.width * .random(in: 0.15...0.85), y: size.height * .random(in: 0.15...0.45))

            let rocket = CALayer()
            rocket.contents = spark
            rocket.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
            rocket.position = target
            rocket.opacity = 0
            let up = CABasicAnimation(keyPath: "position.y")
            up.fromValue = size.height
            up.toValue = target.y
            up.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let lit = CABasicAnimation(keyPath: "opacity")
            lit.fromValue = 1
            lit.toValue = 1
            let flight = CAAnimationGroup()
            flight.animations = [up, lit]
            flight.beginTime = start
            flight.duration = rise
            rocket.add(flight, forKey: "rise")
            root.addSublayer(rocket)

            let burst = CAEmitterLayer()
            burst.frame = CGRect(origin: .zero, size: size)
            burst.emitterShape = .point
            burst.emitterPosition = target
            burst.birthRate = 0
            burst.renderMode = .additive
            let cell = CAEmitterCell()
            cell.contents = spark
            cell.color = palette[i % palette.count]
            cell.birthRate = 500
            cell.velocity = size.height * 0.2
            cell.velocityRange = size.height * 0.02
            cell.emissionRange = .pi * 2
            cell.lifetime = 1.6
            cell.alphaSpeed = -0.6
            cell.yAcceleration = size.height * 0.08
            cell.scale = CGFloat(0.4 * grow(size))
            cell.scaleSpeed = -0.15
            burst.emitterCells = [cell]
            let pop = CABasicAnimation(keyPath: "birthRate")
            pop.fromValue = 1
            pop.toValue = 1
            pop.beginTime = start + rise
            pop.duration = 0.08
            burst.add(pop, forKey: "pop")
            root.addSublayer(burst)
        }
        return (root, 9)
    }

    /// Particles are drawn in points; a TV's 1080-point screen wants them larger than an iPad's.
    private static func grow(_ size: CGSize) -> Float { Float(max(1, size.height / 900)) }

    /// Dims the screen for `seconds`, so particles read over bright artwork.
    private static func shade(_ size: CGSize, alpha: CGFloat, seconds: CFTimeInterval) -> CALayer {
        let shade = CALayer()
        shade.frame = CGRect(origin: .zero, size: size)
        shade.backgroundColor = CGColor(gray: 0, alpha: alpha)
        shade.opacity = 0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.1, 0.85, 1]
        fade.duration = seconds
        shade.add(fade, forKey: "fade")
        return shade
    }

    private static func rain(_ size: CGSize, scale: CGFloat) -> (CALayer, TimeInterval) {
        let root = CALayer()
        root.addSublayer(shade(size, alpha: 0.55, seconds: 8))

        let emitter = CAEmitterLayer()
        emitter.frame = CGRect(origin: .zero, size: size)
        emitter.emitterShape = .line
        emitter.emitterPosition = CGPoint(x: size.width / 2, y: -30)
        emitter.emitterSize = CGSize(width: size.width, height: 1)
        let green = CGColor(red: 0.35, green: 1, blue: 0.45, alpha: 1)
        emitter.emitterCells = Array("ｱｲｳｴｵｶｷｸｹｺ0123456789").map { glyph in
            let cell = CAEmitterCell()
            cell.contents = glyphImage(String(glyph), size: 40, color: green)
            cell.birthRate = Float(size.width / 300)
            cell.lifetime = 3
            cell.velocity = size.height * 0.55
            cell.velocityRange = size.height * 0.2
            cell.emissionLongitude = .pi
            cell.scale = CGFloat(0.6 * grow(size))
            cell.scaleRange = 0.2
            cell.alphaSpeed = -0.3
            return cell
        }
        stop(emitter, after: 5.5, total: 8)
        root.addSublayer(emitter)
        return (root, 8)
    }

    /// Bats and ghosts fly across from the left; one last ghost hits the right edge, squashes and falls off.
    private static func bats(_ size: CGSize) -> (CALayer, TimeInterval) {
        let root = CALayer()
        // Sized for a TV's 1920 points; smaller screens get smaller, slower ones.
        let k = min(1, max(0.35, size.width / 1920))
        let emitter = CAEmitterLayer()
        emitter.frame = CGRect(origin: .zero, size: size)
        // A rectangle emits at angle 0 to the right (a line's 0 is up; see `snow`).
        emitter.emitterShape = .rectangle
        emitter.emitterPosition = CGPoint(x: -80 * k, y: size.height / 2)
        emitter.emitterSize = CGSize(width: 1, height: size.height * 0.8)
        emitter.emitterCells = [("🦇", 16, 1200, 90), ("👻", 4, 700, 110)].map { emoji, rate, speed, points in
            let cell = CAEmitterCell()
            cell.contents = emojiImage(emoji, size: points * k)
            cell.birthRate = Float(rate)
            cell.lifetime = 5
            cell.velocity = speed * k
            cell.velocityRange = speed * k * 0.3
            cell.emissionLongitude = 0
            cell.emissionRange = .pi / 10
            cell.yAcceleration = -10
            cell.scale = 0.8
            cell.scaleRange = 0.35
            return cell
        }
        stop(emitter, after: 2.5, total: 7.5)
        root.addSublayer(emitter)
        root.addSublayer(crashingGhost(size, scale: k, at: CACurrentMediaTime() + 3))
        return (root, 7.5)
    }

    private static func crashingGhost(_ size: CGSize, scale k: CGFloat, at start: CFTimeInterval) -> CALayer {
        let image = emojiImage("👻", size: 130 * k)
        let ghost = CALayer()
        ghost.contents = image
        ghost.bounds = CGRect(x: 0, y: 0, width: CGFloat(image?.width ?? 0), height: CGFloat(image?.height ?? 0))
        // Anchored on its right edge so the squash presses against the wall.
        ghost.anchorPoint = CGPoint(x: 1, y: 0.5)
        ghost.position = CGPoint(x: -ghost.bounds.width, y: size.height * 0.4)

        let duration: CFTimeInterval = 3.2
        let hit = 1.8 / duration, recovered = 2.3 / duration
        let times = [0, hit, recovered, 1].map { NSNumber(value: $0) }
        let falls: [CAMediaTimingFunction] = [.init(name: .easeIn), .init(name: .linear), .init(name: .easeIn)]
        let across = CAKeyframeAnimation(keyPath: "position.x")
        across.values = [0, size.width, size.width, size.width - 60 * k]
        let down = CAKeyframeAnimation(keyPath: "position.y")
        down.values = [size.height * 0.4, size.height * 0.4, size.height * 0.4, size.height + ghost.bounds.height]
        for path in [across, down] {
            path.keyTimes = times
            path.timingFunctions = falls
        }
        let squash = CAKeyframeAnimation(keyPath: "transform")
        squash.values = [
            CATransform3DIdentity, CATransform3DIdentity,
            CATransform3DMakeScale(0.55, 1.2, 1), CATransform3DMakeScale(1.1, 0.95, 1),
            CATransform3DIdentity, CATransform3DMakeRotation(-.pi * 0.9, 0, 0, 1),
        ].map { NSValue(caTransform3D: $0) }
        squash.keyTimes = [0, hit, 1.88 / duration, 2.05 / duration, recovered, 1].map { NSNumber(value: $0) }
        let group = CAAnimationGroup()
        group.animations = [across, down, squash]
        group.beginTime = start
        group.duration = duration
        group.fillMode = .both
        group.isRemovedOnCompletion = false
        ghost.add(group, forKey: "crash")
        return ghost
    }

    /// Stops `emitter` making particles at `after` and fades it out by `total`.
    /// Starting the emitter's clock now keeps it from filling the screen as if it had run before; its
    /// animations are then timed on that clock.
    private static func stop(_ emitter: CAEmitterLayer, after: TimeInterval, total: TimeInterval) {
        emitter.beginTime = CACurrentMediaTime()
        let off = CABasicAnimation(keyPath: "birthRate")
        off.fromValue = 1
        off.toValue = 0
        off.beginTime = after
        off.duration = 0.3
        off.fillMode = .forwards
        off.isRemovedOnCompletion = false
        emitter.add(off, forKey: "off")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = total - 1
        fade.duration = 1
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        emitter.add(fade, forKey: "fade")
    }

    private static func context(_ size: CGSize) -> CGContext? {
        CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// A soft round particle.
    private static func dot(diameter: CGFloat, color: CGColor) -> CGImage? {
        guard let context = context(CGSize(width: diameter, height: diameter)) else { return nil }
        let center = CGPoint(x: diameter / 2, y: diameter / 2)
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [color, color.copy(alpha: 0)!] as CFArray, locations: [0.3, 1])!
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: diameter / 2, options: [])
        return context.makeImage()
    }

    private static func emojiImage(_ emoji: String, size: CGFloat) -> CGImage? {
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: emoji, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        guard let context = context(CGSize(width: ceil(width), height: ceil(ascent + descent))) else { return nil }
        context.textPosition = CGPoint(x: 0, y: descent)
        CTLineDraw(line, context)
        return context.makeImage()
    }

    private static func glyphImage(_ glyph: String, size: CGFloat, color: CGColor) -> CGImage? {
        guard let context = context(CGSize(width: size, height: size)) else { return nil }
        let font = CTFontCreateWithName("Courier-Bold" as CFString, size * 0.8, nil)
        let text = NSAttributedString(string: glyph, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.textPosition = CGPoint(x: (size - width) / 2, y: size * 0.22)
        CTLineDraw(line, context)
        return context.makeImage()
    }
}

/// The 1-UP jingle, as square waves made here.
@MainActor
enum ExtrasSound {
    private static var engine: AVAudioEngine?

    static func oneUp() {
        let rate = 44_100.0, note = 0.085
        let notes: [Double] = [1318.51, 1567.98, 2637.02, 2093.0, 2349.32, 3135.96]
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(rate * note * Double(notes.count) + rate * 0.1)),
              let samples = buffer.floatChannelData?[0] else { return }
        let perNote = Int(rate * note)
        for (i, frequency) in notes.enumerated() {
            for n in 0..<perNote {
                let phase = (Double(n) * frequency / rate).truncatingRemainder(dividingBy: 1)
                let edge = min(1, Double(min(n, perNote - n)) / 80)
                samples[i * perNote + n] = Float((phase < 0.5 ? 0.12 : -0.12) * edge)
            }
        }
        buffer.frameLength = AVAudioFrameCount(perNote * notes.count)

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        guard (try? engine.start()) != nil else { return }
        player.scheduleBuffer(buffer)
        player.play()
        self.engine = engine
        Task {
            try? await Task.sleep(for: .seconds(1))
            if self.engine === engine { engine.stop(); self.engine = nil }
        }
    }
}
