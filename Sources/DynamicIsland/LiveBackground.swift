import AppKit
import CoreImage
import SwiftUI

// MARK: - ألوان الغلاف

/// لوحة ألوان مستخرجة من غلاف الأغنية: أساس غامق + ٤ ألوان للتدرج المتحرك + لون فاتح للتفاصيل.
struct ArtPalette: Equatable {
    var base: NSColor
    var blobs: [NSColor]
    var accent: NSColor

    static let neutral = ArtPalette(
        base: NSColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1),
        blobs: [NSColor(red: 0.32, green: 0.36, blue: 0.55, alpha: 1), NSColor(red: 0.5, green: 0.38, blue: 0.5, alpha: 1),
                NSColor(red: 0.25, green: 0.42, blue: 0.5, alpha: 1), NSColor(red: 0.42, green: 0.42, blue: 0.48, alpha: 1)],
        accent: NSColor(white: 0.92, alpha: 1))

    private static let cache = NSCache<NSImage, Box>()
    private final class Box { let p: ArtPalette; init(_ p: ArtPalette) { self.p = p } }

    static func extract(from image: NSImage?) -> ArtPalette {
        guard let image else { return .neutral }
        if let c = cache.object(forKey: image) { return c.p }
        let p = compute(image) ?? .neutral
        cache.setObject(Box(p), forKey: image)
        return p
    }

    private static func compute(_ image: NSImage) -> ArtPalette? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let n = 28
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))

        // نجمع الألوان المشبعة بـ ١٢ خانة حسب الـ hue
        struct Bin { var w = 0.0, r = 0.0, g = 0.0, b = 0.0 }
        var bins = [Bin](repeating: Bin(), count: 12)
        var avg = (r: 0.0, g: 0.0, b: 0.0)
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            avg.r += r; avg.g += g; avg.b += b
            let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
            let s = mx == 0 ? 0 : d / mx
            guard s > 0.2, mx > 0.18 else { continue }
            var h: Double
            if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
            h /= 6
            let k = min(Int(h * 12), 11)
            let w = s * (0.35 + mx)
            bins[k].w += w; bins[k].r += r * w; bins[k].g += g * w; bins[k].b += b * w
        }
        let count = Double(n * n)
        let mean = NSColor(red: avg.r / count, green: avg.g / count, blue: avg.b / count, alpha: 1)

        func tuned(_ c: NSColor, sat: ClosedRange<CGFloat>, bri: ClosedRange<CGFloat>, hueShift: CGFloat = 0) -> NSColor {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            (c.usingColorSpace(.deviceRGB) ?? c).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            var hh = (h + hueShift).truncatingRemainder(dividingBy: 1)
            if hh < 0 { hh += 1 }
            return NSColor(hue: hh, saturation: min(max(s, sat.lowerBound), sat.upperBound),
                           brightness: min(max(b, bri.lowerBound), bri.upperBound), alpha: 1)
        }

        let ranked = bins.enumerated().filter { $0.element.w > 0.6 }.sorted { $0.element.w > $1.element.w }
        guard let top = ranked.first else {
            // غلاف رمادي → ألوان هادية بدرجات رمادي مزرق
            let v = mean.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0.5
            let g = { (w: CGFloat) in NSColor(hue: 0.62, saturation: 0.12, brightness: w, alpha: 1) }
            return ArtPalette(base: g(0.09), blobs: [g(0.55), g(0.38), g(0.7), g(0.3)],
                              accent: NSColor(white: max(0.85, v), alpha: 1))
        }
        func color(_ b: Bin) -> NSColor { NSColor(red: b.r / b.w, green: b.g / b.w, blue: b.b / b.w, alpha: 1) }
        var picks: [NSColor] = []
        var used: [Int] = []
        for (i, b) in ranked where picks.count < 4 {
            // نتجنب خانتين متجاورتين (نفس اللون تقريباً)
            if used.contains(where: { abs($0 - i) <= 1 || abs($0 - i) >= 11 }) && ranked.count > 3 { continue }
            used.append(i)
            picks.append(tuned(color(b), sat: 0.5...0.95, bri: 0.55...0.92))
        }
        let main = picks[0]
        // نكمل لـ ٤ ألوان بتنويعات على اللون الأساسي
        let shifts: [CGFloat] = [0.06, -0.07, 0.12]
        var k = 0
        while picks.count < 4 {
            picks.append(tuned(main, sat: 0.45...0.9, bri: 0.45...0.85, hueShift: shifts[k % 3]))
            k += 1
        }
        let base = tuned(color(top.element), sat: 0.45...0.8, bri: 0.1...0.15)
        let accent = (tuned(main, sat: 0.25...0.6, bri: 0.9...1).blended(withFraction: 0.35, of: .white)) ?? .white
        return ArtPalette(base: base, blobs: picks, accent: accent)
    }

    /// نسخة مضببة ومشبّعة من الغلاف (تنحسب مرة وحدة)
    static func blurred(_ image: NSImage) -> CGImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let ci = CIImage(cgImage: cg)
        let scale = 180 / max(ci.extent.width, ci.extent.height)
        let small = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let out = small.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 16])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35, kCIInputBrightnessKey: -0.04])
            .cropped(to: small.extent)
        return CIContext(options: nil).createCGImage(out, from: small.extent)
    }
}

// MARK: - الخلفية الحية

/// خلفية سينمائية كلها Core Animation (النظام يرسمها — المعالج ما يتعب):
/// الغلاف مضبب يتنفس + بقع لون كل وحدة تسمع جزء من الأغنية + أشعة ضوء + موجات تنتشر + أفق صوتي + لمعات + جزيئات،
/// وتتلون حسب مزاج المقطع، وتنفجر ويه الـ Drop.
struct LiveBackground: NSViewRepresentable {
    let image: NSImage?
    let palette: ArtPalette
    let intensity: Double
    /// مركز الغلاف (٠…١ من فوق-يسار) — منه تطلع الجزيئات والموجات والأشعة
    let burstCenter: CGPoint
    var theme: NPTheme = .aurora
    /// سرعة الأغنية (تخلي الحركة على نبضها)
    var bpm: Int? = nil

    func makeNSView(context: Context) -> LiveBackgroundNSView { LiveBackgroundNSView() }
    func updateNSView(_ v: LiveBackgroundNSView, context: Context) {
        v.update(image: image, palette: palette, intensity: intensity, burstCenter: burstCenter, theme: theme, bpm: bpm)
    }
}

final class LiveBackgroundNSView: NSView, GrooveReceiver {
    private let base = CALayer()
    /// الغلاف المضبب + بقع اللون — كلهم بحاوية وحدة تهتز وتكبر ويه الإيقاع
    private let world = CALayer()
    /// حاوية حركة البقع (سرعتها تتبع BPM)
    private let drift = CALayer()
    private let art = CALayer()
    private var holders: [CALayer] = []
    private var blobs: [CAGradientLayer] = []
    private let shade = CALayer()
    private let raysHolder = CALayer()
    private let rays = CAGradientLayer()
    private let raysMask = CAGradientLayer()
    private let horizonBack = CAGradientLayer()
    private let horizonFront = CAGradientLayer()
    private let horizonBackShape = CAShapeLayer()
    private let horizonFrontShape = CAShapeLayer()
    private let vignette = CAGradientLayer()
    private let grain = CALayer()
    private let flash = CALayer()
    private let ripples = CALayer()
    private let glitch = CALayer()
    private let ambient = CAEmitterLayer()
    private let sparkle = CAEmitterLayer()
    private let burst = CAEmitterLayer()

    private var image: NSImage?
    private var rawPalette = ArtPalette.neutral
    private var palette = ArtPalette.neutral
    private var theme = NPTheme.aurora
    private var intensity = 1.0
    private var burstCenter = CGPoint(x: 0.5, y: 0.5)
    private var builtSize = CGSize.zero
    private var lastBurst = Date.distantPast
    private var bpm: Int?
    /// مستويات الأفق (ناعمة)
    private var horizon = [CGFloat](repeating: 0, count: 9)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        guard let root = layer else { return }
        root.masksToBounds = true
        root.backgroundColor = NSColor.black.cgColor
        art.contentsGravity = .resizeAspectFill
        art.opacity = 0.7
        root.addSublayer(base)
        root.addSublayer(world)
        world.addSublayer(art)
        world.addSublayer(drift)
        for _ in 0..<4 {
            let holder = CALayer()
            let g = CAGradientLayer()
            g.type = .radial
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 1)
            holder.addSublayer(g)
            drift.addSublayer(holder)
            holders.append(holder)
            blobs.append(g)
        }
        root.addSublayer(shade)
        // أشعة ضوء من ورا الغلاف
        rays.type = .conic
        rays.startPoint = CGPoint(x: 0.5, y: 0.5)
        rays.endPoint = CGPoint(x: 0.5, y: 0)
        raysMask.type = .radial
        raysMask.startPoint = CGPoint(x: 0.5, y: 0.5)
        raysMask.endPoint = CGPoint(x: 1, y: 1)
        raysMask.colors = [NSColor.black.cgColor, NSColor.black.withAlphaComponent(0.5).cgColor, NSColor.clear.cgColor]
        raysMask.locations = [0, 0.35, 1]
        rays.mask = raysMask
        raysHolder.opacity = 0
        raysHolder.addSublayer(rays)
        root.addSublayer(raysHolder)
        // الأفق الصوتي (موجتين تحت)
        for (g, m) in [(horizonBack, horizonBackShape), (horizonFront, horizonFrontShape)] {
            g.startPoint = CGPoint(x: 0.5, y: 1)
            g.endPoint = CGPoint(x: 0.5, y: 0)
            g.mask = m
            root.addSublayer(g)
        }
        root.addSublayer(ambient)
        root.addSublayer(sparkle)
        root.addSublayer(ripples)
        root.addSublayer(burst)
        vignette.type = .radial
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.08, y: 1.08)
        vignette.locations = [0, 0.5, 1]
        root.addSublayer(vignette)
        grain.backgroundColor = NSColor(patternImage: Self.noise).cgColor
        root.addSublayer(grain)
        root.addSublayer(glitch)
        flash.opacity = 0
        root.addSublayer(flash)
        setupEmitters()
        applyTheme(animated: false)
        Groove.shared.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: إعداد

    private static let noise: NSImage = {
        let n = 128
        var px = [UInt8](repeating: 0, count: n * n * 4)
        var seed: UInt64 = 0x2545F4914F6CDD1D
        for i in 0..<(n * n) {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            let v = UInt8(seed % 256)
            px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v; px[i * 4 + 3] = 255
        }
        let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        let cg = ctx!.makeImage()!
        return NSImage(cgImage: cg, size: NSSize(width: n / 2, height: n / 2))
    }()

    private func setupEmitters() {
        let a = CAEmitterCell()
        a.name = "a"
        a.birthRate = 2.6
        a.lifetime = 15
        a.lifetimeRange = 4
        a.velocity = 16
        a.velocityRange = 12
        a.emissionLongitude = .pi / 2          // لفوق
        a.emissionRange = .pi / 2.5
        a.scale = 0.03
        a.scaleRange = 0.05
        a.scaleSpeed = 0.014
        a.alphaSpeed = -0.024
        a.yAcceleration = 1.5
        a.spinRange = 0.8
        ambient.emitterCells = [a]
        ambient.emitterShape = .rectangle
        ambient.emitterMode = .surface
        ambient.renderMode = .additive

        // لمعات الهاي هات: تطلع بأماكن عشوائية وتختفي بسرعة
        let s = CAEmitterCell()
        s.name = "s"
        s.birthRate = 160
        s.lifetime = 0.55
        s.lifetimeRange = 0.2
        s.velocity = 0
        s.scale = 0.08
        s.scaleRange = 0.05
        s.scaleSpeed = -0.12
        s.alphaSpeed = -1.6
        s.spin = 1.2
        s.spinRange = 2
        sparkle.emitterCells = [s]
        sparkle.emitterShape = .rectangle
        sparkle.emitterMode = .surface
        sparkle.renderMode = .additive
        sparkle.birthRate = 0

        let b = CAEmitterCell()
        b.name = "b"
        b.birthRate = 130
        b.lifetime = 1.5
        b.lifetimeRange = 0.5
        b.velocity = 190
        b.velocityRange = 90
        b.emissionRange = .pi * 2
        b.scale = 0.07
        b.scaleRange = 0.06
        b.scaleSpeed = -0.03
        b.alphaSpeed = -0.7
        b.spinRange = 3
        burst.emitterCells = [b]
        burst.emitterShape = .circle
        burst.emitterMode = .outline
        burst.renderMode = .additive
        burst.birthRate = 0
    }

    func update(image: NSImage?, palette: ArtPalette, intensity: Double, burstCenter: CGPoint, theme: NPTheme, bpm: Int?) {
        self.intensity = intensity
        self.burstCenter = burstCenter
        ambient.birthRate = Float(Motion.screenReduced ? 0 : 0.5 + intensity * 0.6)
        if palette != rawPalette || theme != self.theme {
            let themeChanged = theme != self.theme
            rawPalette = palette
            self.theme = theme
            self.palette = theme.style(palette)
            if themeChanged { applyTheme(animated: true) } else { applyPalette(animated: true) }
        }
        if bpm != self.bpm {
            self.bpm = bpm
            setPace(bpm)
        }
        if image !== self.image {
            self.image = image
            guard let image else {
                CATransaction.begin(); CATransaction.setAnimationDuration(1.0)
                art.opacity = 0
                CATransaction.commit()
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let cg = ArtPalette.blurred(image)
                DispatchQueue.main.async {
                    guard let self, self.image === image else { return }
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = 1.2
                    self.art.add(fade, forKey: "swap")
                    self.art.contents = cg
                    self.art.opacity = 0.7
                }
            }
        }
        positionCenter()
    }

    /// الثيم: الحبيبات، الأطراف، شكل الجزيئات
    private func applyTheme(animated: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 1.0 : 0)
        grain.opacity = theme.grain
        shade.backgroundColor = NSColor.black.cgColor
        shade.opacity = theme.shade
        vignette.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor.black.withAlphaComponent(theme.vignette).cgColor]
        CATransaction.commit()
        let img = theme.particle.image
        ambient.emitterCells?.first?.contents = img
        burst.emitterCells?.first?.contents = img
        sparkle.emitterCells?.first?.contents = theme.particle == .dot ? ParticleShape.star.image : img
        // الخلايا تتطبق لما نعيد تعيينها
        ambient.emitterCells = ambient.emitterCells
        burst.emitterCells = burst.emitterCells
        sparkle.emitterCells = sparkle.emitterCells
        applyPalette(animated: animated)
    }

    private func applyPalette(animated: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 1.4 : 0)
        base.backgroundColor = palette.base.cgColor
        let alpha = theme.blobAlpha
        for (i, g) in blobs.enumerated() {
            let c = palette.blobs[i % palette.blobs.count]
            g.colors = [c.withAlphaComponent(alpha).cgColor, c.withAlphaComponent(alpha * 0.38).cgColor, c.withAlphaComponent(0).cgColor]
            g.locations = [0, 0.5, 1]
        }
        let accent = palette.accent
        flash.backgroundColor = accent.cgColor
        // أشعة بلون فاتح من الغلاف
        let ray = accent.withAlphaComponent(0.22).cgColor, none = accent.withAlphaComponent(0).cgColor
        var colors: [CGColor] = [], locs: [NSNumber] = []
        let n = 18
        for i in 0..<n {
            let a = Double(i) / Double(n), w = 0.5 / Double(n)
            colors += [none, ray, none]
            locs += [NSNumber(value: a), NSNumber(value: a + w * 0.5), NSNumber(value: a + w)]
        }
        colors.append(none); locs.append(1)
        rays.colors = colors
        rays.locations = locs
        // الأفق: الخلفي بلون البقعة الثانية، والأمامي بلون فاتح
        let b2 = palette.blobs[1 % palette.blobs.count]
        horizonBack.colors = [b2.withAlphaComponent(0).cgColor, b2.withAlphaComponent(0.45).cgColor]
        horizonFront.colors = [accent.withAlphaComponent(0).cgColor, accent.withAlphaComponent(0.42).cgColor]
        let cellColor = accent.withAlphaComponent(0.42).cgColor
        ambient.setValue(cellColor, forKeyPath: "emitterCells.a.color")
        burst.setValue(accent.withAlphaComponent(0.85).cgColor, forKeyPath: "emitterCells.b.color")
        sparkle.setValue(accent.blended(withFraction: 0.5, of: .white)?.cgColor ?? cellColor, forKeyPath: "emitterCells.s.color")
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [base, shade, vignette, grain, flash, ripples, glitch] { l.frame = bounds }
        world.bounds = CGRect(origin: .zero, size: bounds.size)
        world.position = CGPoint(x: bounds.midX, y: bounds.midY)
        drift.frame = world.bounds
        art.bounds = CGRect(origin: .zero, size: bounds.size)
        art.position = CGPoint(x: bounds.midX, y: bounds.midY)
        ambient.frame = bounds
        ambient.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY * 0.8)
        ambient.emitterSize = CGSize(width: bounds.width, height: bounds.height * 0.9)
        sparkle.frame = bounds
        sparkle.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        sparkle.emitterSize = bounds.size
        burst.frame = bounds
        let hh = bounds.height * 0.32
        for (g, m) in [(horizonBack, horizonBackShape), (horizonFront, horizonFrontShape)] {
            g.frame = CGRect(x: 0, y: 0, width: bounds.width, height: hh)
            m.frame = g.bounds
        }
        CATransaction.commit()
        positionCenter()
        if abs(builtSize.width - bounds.width) > 2 || abs(builtSize.height - bounds.height) > 2 {
            builtSize = bounds.size
            startMotion()
        }
    }

    /// مركز الغلاف (CALayer إحداثياته من تحت)
    private var center: CGPoint { CGPoint(x: bounds.width * burstCenter.x, y: bounds.height * (1 - burstCenter.y)) }

    private func positionCenter() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        burst.emitterPosition = center
        burst.emitterSize = CGSize(width: bounds.height * 0.32, height: bounds.height * 0.32)
        let d = max(bounds.width, bounds.height) * 1.5
        raysHolder.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        raysHolder.position = center
        rays.frame = raysHolder.bounds
        raysMask.frame = rays.bounds
        CATransaction.commit()
    }

    /// الغلاف يتنفس، وبقع اللون تتجول بمسارات ناعمة مختلفة، والأشعة تدور ببطء
    private func startMotion() {
        let w = bounds.width, h = bounds.height
        guard w > 10 else { return }
        art.removeAllAnimations()
        holders.forEach { $0.removeAllAnimations() }
        for (i, g) in blobs.enumerated() {
            let d = max(w, h) * (0.75 + 0.12 * CGFloat(i % 3))
            CATransaction.begin(); CATransaction.setDisableActions(true)
            holders[i].bounds = CGRect(x: 0, y: 0, width: d, height: d)
            g.frame = holders[i].bounds
            CATransaction.commit()
        }
        guard !Motion.screenReduced else {
            for (i, holder) in holders.enumerated() {
                holder.position = CGPoint(x: w * [0.2, 0.8, 0.3, 0.75][i], y: h * [0.25, 0.3, 0.8, 0.75][i])
            }
            return
        }
        let breathe = CABasicAnimation(keyPath: "transform.scale")
        breathe.fromValue = 1.22
        breathe.toValue = 1.42
        breathe.duration = 19
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        art.add(breathe, forKey: "breathe")
        let sway = CABasicAnimation(keyPath: "transform.rotation.z")
        sway.fromValue = -0.09
        sway.toValue = 0.09
        sway.duration = 31
        sway.autoreverses = true
        sway.repeatCount = .infinity
        sway.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        art.add(sway, forKey: "sway")

        var seed: UInt64 = 88172645463325252
        func rnd() -> CGFloat {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return CGFloat(seed % 10_000) / 10_000
        }
        for (i, holder) in holders.enumerated() {
            var pts: [NSValue] = []
            for _ in 0..<6 { pts.append(NSValue(point: CGPoint(x: w * (rnd() * 1.1 - 0.05), y: h * (rnd() * 1.1 - 0.05)))) }
            pts.append(pts[0])
            holder.position = pts[0].pointValue
            let move = CAKeyframeAnimation(keyPath: "position")
            move.values = pts
            move.calculationMode = .cubicPaced
            move.duration = 34 + Double(i) * 7
            move.repeatCount = .infinity
            holder.add(move, forKey: "move")
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 0.82
            pulse.toValue = 1.2
            pulse.duration = 9 + Double(i) * 2.3
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            holder.add(pulse, forKey: "pulse")
        }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = CGFloat.pi * 2
        spin.duration = 140
        spin.repeatCount = .infinity
        rays.add(spin, forKey: "spin")
    }

    /// سرعة حركة البقع والجزيئات حسب سرعة الأغنية (بدون ما تقفز)
    private func setPace(_ bpm: Int?) {
        let s = Float(min(max(Double(bpm ?? 100) / 100, 0.7), 1.7))
        let t = drift.convertTime(CACurrentMediaTime(), from: nil)
        drift.speed = s
        drift.timeOffset = t
        drift.beginTime = CACurrentMediaTime()
        ambient.speed = s
    }

    // MARK: الإيقاع

    func groove(_ f: GrooveFrame) {
        guard window != nil, !Motion.screenReduced else { return }
        let k = CGFloat(intensity)
        let kf = Float(intensity)
        let glow = theme.glow
        CATransaction.begin()
        CATransaction.setAnimationDuration(f.beat ? 0.05 : 0.14)
        // وميض بلون الغلاف
        flash.opacity = min(f.bass * 0.03 + (f.beat ? 0.045 : 0), 0.12) * (0.4 + kf * 0.6) * glow
        // الخلفية كلها "تتنفس" ويه البيس
        let s = 1.06 + CGFloat(f.bass) * 0.06 * k
        world.transform = CATransform3DMakeScale(s, s, 1)
        // الأطراف تفتح شوي ويه الصوت العالي
        vignette.opacity = 1 - min(f.bass * 0.3, 0.3) * kf
        // ١) كل بقعة تسمع جزء: البيس، المغني، الحدة، الطاقة
        let levels: [Float] = [f.bass, f.vocal, f.highs, f.energy]
        for (i, g) in blobs.enumerated() {
            let v = CGFloat(levels[i])
            let sc = 0.86 + v * 0.42 * k
            g.transform = CATransform3DMakeScale(sc, sc, 1)
            g.opacity = 0.55 + Float(v) * 0.45
        }
        // ٤) المزاج: المقاطع الهادية أغمق وأهدأ، والقوية أفتح
        let calm = 1 - f.mood
        shade.opacity = theme.shade + calm * 0.24 * kf
        art.opacity = 0.5 + f.mood * 0.3
        // ٥) الأشعة تضوي ويه البيس
        raysHolder.opacity = (0.1 + f.bass * 0.6 + (f.beat ? 0.1 : 0)) * kf * glow
        let rs = 0.94 + CGFloat(f.bass) * 0.14 * k
        raysHolder.transform = CATransform3DMakeScale(rs, rs, 1)
        // ٧) الأفق الصوتي
        updateHorizon(f, k: k)
        CATransaction.commit()

        if f.beat {
            // ضربة: الخلفية تندفع لكدام وتهتز لحظة (مثل الكاميرا)
            let punch = CAKeyframeAnimation(keyPath: "transform.scale")
            punch.values = [0, 0.055 * k, 0.018 * k, 0]
            punch.keyTimes = [0, 0.18, 0.5, 1]
            punch.duration = 0.34
            punch.isAdditive = true
            world.add(punch, forKey: "punch")
            if intensity > 0.5 { shake(amp: 13 * k * CGFloat(0.5 + f.bass)) }
            // ٢) موجة تنتشر من الغلاف
            if f.bass > 0.5, intensity > 0.25 { ripple(strength: CGFloat(f.bass)) }
        }
        // ٦) لمعات ويه الهاي هات
        if f.hat, intensity > 0.25 {
            sparkle.beginTime = CACurrentMediaTime()
            sparkle.birthRate = Float(0.25 + intensity * 0.35)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in self?.sparkle.birthRate = 0 }
        }
        // ضربة قوية → دفعة جزيئات من حول الغلاف
        if f.beat, f.bass > 0.55, intensity > 0.3, Date().timeIntervalSince(lastBurst) > 0.4 {
            lastBurst = Date()
            emitBurst(rate: Float(0.5 + intensity * 0.5), duration: 0.07)
        }
        // ٣) الانفجار
        if f.drop, intensity > 0.25 { dropEffect() }
    }

    func grooveEnded() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.8)
        flash.opacity = 0
        world.transform = CATransform3DMakeScale(1.06, 1.06, 1)
        vignette.opacity = 1
        raysHolder.opacity = 0
        shade.opacity = theme.shade + 0.12
        for g in blobs { g.transform = CATransform3DIdentity; g.opacity = 0.8 }
        horizonBackShape.path = nil
        horizonFrontShape.path = nil
        CATransaction.commit()
        horizon = horizon.map { _ in 0 }
        burst.birthRate = 0
        sparkle.birthRate = 0
    }

    private func emitBurst(rate: Float, duration: Double) {
        burst.beginTime = CACurrentMediaTime()
        burst.birthRate = rate
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in self?.burst.birthRate = 0 }
    }

    private func shake(amp: CGFloat) {
        let a = CGFloat.random(in: 0..<(2 * .pi))
        let dx = cos(a) * amp, dy = sin(a) * amp
        let shake = CAKeyframeAnimation(keyPath: "transform.translation")
        shake.values = [NSValue(size: .zero), NSValue(size: CGSize(width: dx, height: dy)),
                        NSValue(size: CGSize(width: -dx * 0.55, height: -dy * 0.55)),
                        NSValue(size: CGSize(width: dx * 0.25, height: dy * 0.25)), NSValue(size: .zero)]
        shake.keyTimes = [0, 0.16, 0.42, 0.7, 1]
        shake.duration = 0.3
        shake.isAdditive = true
        world.add(shake, forKey: "shake")
    }

    /// حلقة ضوء تطلع من الغلاف وتنتشر على الشاشة
    private func ripple(strength: CGFloat, delay: Double = 0, width: CGFloat = 2.2) {
        guard (ripples.sublayers?.count ?? 0) < 6 else { return }
        let side = bounds.height * 0.36
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -side / 2, y: -side / 2, width: side, height: side), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = palette.accent.withAlphaComponent(0.7).cgColor
        ring.lineWidth = width
        ring.position = center
        ring.opacity = 0
        ripples.addSublayer(ring)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.92
        grow.toValue = max(bounds.width, bounds.height) / side * 1.25
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(0.25 + strength * 0.4) * Float(intensity) * theme.glow
        fade.toValue = 0
        let thin = CABasicAnimation(keyPath: "lineWidth")
        thin.fromValue = width * 1.6
        thin.toValue = 0.4
        let g = CAAnimationGroup()
        g.animations = [grow, fade, thin]
        g.duration = 1.7
        g.beginTime = CACurrentMediaTime() + delay
        g.fillMode = .backwards
        g.timingFunction = CAMediaTimingFunction(controlPoints: 0.1, 0.6, 0.3, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(g, forKey: "ripple")
        CATransaction.commit()
    }

    /// الانفجار: دفعة جزيئات ضخمة، زوم قوي، وميض، وموجات متتالية (و"Glitch" بالقوي)
    private func dropEffect() {
        let k = CGFloat(intensity)
        emitBurst(rate: Float(2.2 + intensity * 2), duration: 0.18)
        let punch = CAKeyframeAnimation(keyPath: "transform.scale")
        punch.values = [0, 0.13 * k, 0.04 * k, 0]
        punch.keyTimes = [0, 0.15, 0.5, 1]
        punch.duration = 0.7
        punch.isAdditive = true
        world.add(punch, forKey: "drop")
        let f = CAKeyframeAnimation(keyPath: "opacity")
        f.values = [0, 0.32 * theme.glow * Float(intensity), 0]
        f.keyTimes = [0, 0.12, 1]
        f.duration = 0.9
        flash.add(f, forKey: "drop")
        for i in 0..<3 { ripple(strength: 1, delay: Double(i) * 0.14, width: 3.5) }
        // ١٠) Glitch — بالقوي بس
        if intensity > 0.8 { glitchEffect() }
    }

    /// شرائط ألوان (سماوي/وردي/لون الغلاف) ترمش وتتزحزح لحظة
    private func glitchEffect() {
        let colors: [NSColor] = [NSColor(red: 0, green: 1, blue: 1, alpha: 1), NSColor(red: 1, green: 0, blue: 0.8, alpha: 1), palette.accent]
        for i in 0..<9 {
            let bar = CALayer()
            let hgt = CGFloat.random(in: 2...16)
            bar.frame = CGRect(x: 0, y: CGFloat.random(in: 0...bounds.height), width: bounds.width, height: hgt)
            bar.backgroundColor = colors[i % 3].withAlphaComponent(0.35).cgColor
            bar.compositingFilter = "screenBlendMode"
            bar.opacity = 0
            glitch.addSublayer(bar)
            let flick = CAKeyframeAnimation(keyPath: "opacity")
            flick.values = [0, 1, 0.2, 0.9, 0]
            flick.keyTimes = [0, 0.2, 0.45, 0.7, 1]
            let jitter = CAKeyframeAnimation(keyPath: "transform.translation.x")
            jitter.values = [0, CGFloat.random(in: -40...40), CGFloat.random(in: -25...25), 0]
            let g = CAAnimationGroup()
            g.animations = [flick, jitter]
            g.duration = 0.34
            g.beginTime = CACurrentMediaTime() + Double(i) * 0.012
            g.fillMode = .backwards
            CATransaction.begin()
            CATransaction.setCompletionBlock { bar.removeFromSuperlayer() }
            bar.add(g, forKey: "glitch")
            CATransaction.commit()
        }
        let jolt = CAKeyframeAnimation(keyPath: "transform.translation.x")
        jolt.values = [0, 14, -10, 6, 0]
        jolt.duration = 0.26
        jolt.isAdditive = true
        world.add(jolt, forKey: "glitch")
    }

    /// الأفق: موجة ناعمة تحت تتبع الترددات (الأمامية من البيس للحدة، والخلفية معكوسة وأهدأ)
    private func updateHorizon(_ f: GrooveFrame, k: CGFloat) {
        let n = horizon.count
        let bands = f.bands
        guard !bands.isEmpty, bounds.width > 10 else { return }
        for i in 0..<n {
            // متناظر: البيس بالنص والحدة بالأطراف
            let x = abs(Double(i) / Double(n - 1) * 2 - 1)
            let pos = (1 - x) * Double(bands.count - 1)
            let lo = Int(pos), hi = min(lo + 1, bands.count - 1)
            let v = CGFloat(bands[lo] + (bands[hi] - bands[lo]) * Float(pos - Double(lo)))
            horizon[i] += (v - horizon[i]) * (v > horizon[i] ? 0.5 : 0.18)
        }
        let h = horizonFront.bounds.height
        let w = bounds.width
        func path(_ values: [CGFloat], scale: CGFloat, phase: CGFloat) -> CGPath {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 0, y: 0))
            var pts: [CGPoint] = []
            for (i, v) in values.enumerated() {
                let x = w * CGFloat(i) / CGFloat(values.count - 1)
                let y = h * (0.08 + v * scale * k) + sin(CGFloat(i) * 1.3 + phase) * 4
                pts.append(CGPoint(x: x, y: max(y, 2)))
            }
            p.addLine(to: pts[0])
            for i in 1..<pts.count {
                let a = pts[i - 1], b = pts[i]
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                p.addQuadCurve(to: mid, control: a)
            }
            p.addLine(to: pts[pts.count - 1])
            p.addLine(to: CGPoint(x: w, y: 0))
            p.closeSubpath()
            return p
        }
        let phase = CGFloat(CACurrentMediaTime().truncatingRemainder(dividingBy: 1000))
        horizonFrontShape.path = path(horizon, scale: 0.75, phase: phase * 0.8)
        horizonBackShape.path = path(horizon.reversed().map { $0 * 0.8 + 0.06 }, scale: 0.9, phase: -phase * 0.6)
    }
}

// MARK: - الغلاف (واضح ويتحرك ويه الإيقاع)

/// الغلاف بطبقة Core Animation: يعرض الصورة بدقتها الكاملة (تصغير ناعم)، يتبدل بتلاشي،
/// وينبض نبضة صغيرة ويه كل ضربة.
struct CoverArt: NSViewRepresentable {
    let image: NSImage
    /// نصف قطر الزاوية كنسبة من العرض
    let corner: CGFloat
    let shadow: Bool
    let intensity: Double
    /// لون التوهج تحت الغلاف (من ألوانه)
    var glow: NSColor = .clear
    /// انعكاس خفيف تحت الغلاف (مثل أرضية زجاج)
    var reflection = false

    func makeNSView(context: Context) -> CoverArtNSView { CoverArtNSView() }
    func updateNSView(_ v: CoverArtNSView, context: Context) {
        v.update(image: image, corner: corner, shadow: shadow, intensity: intensity, glow: glow, reflection: reflection)
    }
}

final class CoverArtNSView: NSView, PulseReceiver {
    private let bump = CALayer()
    private let glowLayer = CALayer()
    private let clip = CALayer()
    private let picture = CALayer()
    private let border = CALayer()
    private let mirror = CALayer()
    private let mirrorPicture = CALayer()
    private let mirrorMask = CAGradientLayer()
    private var image: NSImage?
    private var corner: CGFloat = 0.06
    private var intensity = 1.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 34
        layer?.shadowOffset = CGSize(width: 0, height: -20)
        layer?.shadowOpacity = 0
        clip.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        // تصغير ناعم من الدقة الكاملة — يطلع واضح
        picture.minificationFilter = .trilinear
        picture.magnificationFilter = .linear
        border.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        border.borderWidth = 1
        clip.addSublayer(picture)
        clip.addSublayer(border)
        // توهج ملوّن تحت الغلاف (كأن الغلاف يضوي)
        glowLayer.shadowRadius = 60
        glowLayer.shadowOffset = CGSize(width: 0, height: -26)
        glowLayer.shadowOpacity = 0
        bump.addSublayer(glowLayer)
        bump.addSublayer(clip)
        // الانعكاس: نسخة مقلوبة تتلاشى لتحت
        mirrorPicture.contentsGravity = .resizeAspectFill
        mirrorPicture.minificationFilter = .trilinear
        mirrorPicture.masksToBounds = true
        mirrorPicture.transform = CATransform3DMakeScale(1, -1, 1)
        mirror.masksToBounds = true
        mirror.addSublayer(mirrorPicture)
        mirrorMask.startPoint = CGPoint(x: 0.5, y: 1)
        mirrorMask.endPoint = CGPoint(x: 0.5, y: 0)
        mirrorMask.colors = [NSColor.black.withAlphaComponent(0.32).cgColor, NSColor.clear.cgColor]
        mirror.mask = mirrorMask
        mirror.opacity = 0
        layer?.addSublayer(mirror)
        layer?.addSublayer(bump)
        AudioPulse.shared.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(image: NSImage, corner: CGFloat, shadow: Bool, intensity: Double, glow: NSColor, reflection: Bool) {
        self.intensity = intensity
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.6)
        mirror.opacity = reflection && shadow ? 1 : 0
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.8)
        glowLayer.shadowColor = glow.cgColor
        glowLayer.shadowOpacity = shadow ? 0.6 : 0
        CATransaction.commit()
        if image !== self.image {
            let first = self.image == nil
            self.image = image
            if !first {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.6
                picture.add(fade, forKey: "swap")
            }
            // CGImage بدقته الأصلية (مو نسخة مصغرة)
            picture.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
            mirrorPicture.contents = picture.contents
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.4)
        layer?.shadowOpacity = shadow ? 0.5 : 0
        CATransaction.commit()
        if corner != self.corner { self.corner = corner; needsLayout = true }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = bounds.width * corner
        bump.bounds = CGRect(origin: .zero, size: bounds.size)
        bump.position = CGPoint(x: bounds.midX, y: bounds.midY)
        for l in [clip, picture, border, glowLayer] { l.frame = bump.bounds }
        glowLayer.shadowPath = CGPath(roundedRect: bump.bounds.insetBy(dx: bounds.width * 0.07, dy: bounds.width * 0.07),
                                      cornerWidth: r, cornerHeight: r, transform: nil)
        clip.cornerRadius = r
        clip.cornerCurve = .continuous
        border.cornerRadius = r
        border.cornerCurve = .continuous
        picture.contentsScale = window?.backingScaleFactor ?? 2
        // الانعكاس تحت الغلاف بفراغ صغير، يبين منه ٢٢٪ ويتلاشى
        let gap = bounds.height * 0.03, mh = bounds.height * 0.22
        mirror.frame = CGRect(x: 0, y: -gap - mh, width: bounds.width, height: mh)
        mirror.cornerRadius = r
        mirrorMask.frame = mirror.bounds
        mirrorPicture.bounds = CGRect(origin: .zero, size: bounds.size)
        mirrorPicture.position = CGPoint(x: bounds.midX, y: mh - bounds.height / 2)
        mirrorPicture.cornerRadius = r
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        CATransaction.commit()
    }

    func pulse(bands: [Float], bass: Float, beat: Bool) {
        guard window != nil, beat, !Motion.screenReduced, bounds.width > 120 else { return }
        let k = CGFloat(0.4 + intensity * 0.6)
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [0, 0.024 * k, 0.008 * k, 0]
        pop.keyTimes = [0, 0.2, 0.55, 1]
        pop.duration = 0.32
        pop.isAdditive = true
        bump.add(pop, forKey: "pop")
    }

    func pulseEnded() {}
}

// MARK: - حلقة الصوت حول الغلاف

/// أعمدة صوت حول الغلاف (تتبع شكله: مربع بزوايا دائرية أو دائرة) + هالة تنبض ويه البيس.
struct RingVisualizer: NSViewRepresentable {
    let accent: NSColor
    /// حجم الغلاف (الأعمدة تطلع برّاه)
    let artSide: CGFloat
    let circle: Bool
    let intensity: Double

    func makeNSView(context: Context) -> RingVisualizerNSView { RingVisualizerNSView() }
    func updateNSView(_ v: RingVisualizerNSView, context: Context) {
        v.update(accent: accent, artSide: artSide, circle: circle, intensity: intensity)
    }
}

final class RingVisualizerNSView: NSView, PulseReceiver {
    private static let count = 72
    private var bars: [CALayer] = []
    private var angles: [CGFloat] = []
    /// آخر قيمة لكل عمود (ما نحدّث العمود لو التغيير صغير — أخف على المعالج)
    private var lastLevel: [CGFloat] = []
    private let halo = CAGradientLayer()
    private var artSide: CGFloat = 0
    private var circle = false
    private var intensity = 1.0
    private var builtFor: (CGSize, CGFloat, Bool) = (.zero, 0, false)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        halo.type = .radial
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        halo.opacity = 0.5
        layer?.addSublayer(halo)
        for _ in 0..<Self.count {
            let b = CALayer()
            b.anchorPoint = CGPoint(x: 0.5, y: 0)
            b.opacity = 0.75
            layer?.addSublayer(b)
            bars.append(b)
        }
        angles = [CGFloat](repeating: 0, count: Self.count)
        lastLevel = [CGFloat](repeating: 0.06, count: Self.count)
        AudioPulse.shared.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(accent: NSColor, artSide: CGFloat, circle: Bool, intensity: Double) {
        self.intensity = intensity
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.8)
        halo.colors = [accent.withAlphaComponent(0.55).cgColor, accent.withAlphaComponent(0.16).cgColor, accent.withAlphaComponent(0).cgColor]
        halo.locations = [0, 0.55, 1]
        bars.forEach { $0.backgroundColor = accent.cgColor }
        CATransaction.commit()
        if artSide != self.artSide || circle != self.circle {
            self.artSide = artSide
            self.circle = circle
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        guard artSide > 10 else { return }
        if builtFor.0 == bounds.size, builtFor.1 == artSide, builtFor.2 == circle { return }
        builtFor = (bounds.size, artSide, circle)
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let half = artSide / 2
        let r = circle ? half : artSide * 0.06     // نصف قطر الزاوية
        let gap = artSide * 0.035
        let barW = max(artSide * 0.011, 2)
        let maxLen = artSide * 0.13

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let hd = artSide * 1.75
        halo.bounds = CGRect(x: 0, y: 0, width: hd, height: hd)
        halo.position = c

        // نمشي على محيط مربع بزوايا دائرية (أو دائرة) ونحط عمود عمودي على الحافة
        let straight = circle ? 0 : artSide - 2 * r
        let arc = .pi * r / 2
        let perimeter = 4 * (straight + arc)
        for (k, b) in bars.enumerated() {
            var s = perimeter * CGFloat(k) / CGFloat(Self.count)
            var p = CGPoint.zero, nrm = CGPoint.zero
            // ٤ أضلاع: فوق ← يمين ← تحت ← يسار، كل ضلع وبعده زاوية
            let corners: [(CGPoint, CGFloat)] = [(CGPoint(x: half - r, y: half - r), .pi / 2), (CGPoint(x: half - r, y: -(half - r)), 0),
                                                 (CGPoint(x: -(half - r), y: -(half - r)), -.pi / 2), (CGPoint(x: -(half - r), y: half - r), .pi)]
            let dirs: [(start: CGPoint, d: CGPoint, n: CGPoint)] = [
                (CGPoint(x: -(half - r), y: half), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)),
                (CGPoint(x: half, y: half - r), CGPoint(x: 0, y: -1), CGPoint(x: 1, y: 0)),
                (CGPoint(x: half - r, y: -half), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: -1)),
                (CGPoint(x: -half, y: -(half - r)), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 0))]
            for side in 0..<4 {
                if s <= straight {
                    let e = dirs[side]
                    p = CGPoint(x: e.start.x + e.d.x * s, y: e.start.y + e.d.y * s)
                    nrm = e.n
                    break
                }
                s -= straight
                if s <= arc {
                    let (cc, a0) = corners[side]
                    let a = a0 - (s / max(arc, 0.001)) * (.pi / 2)
                    nrm = CGPoint(x: cos(a), y: sin(a))
                    p = CGPoint(x: cc.x + nrm.x * r, y: cc.y + nrm.y * r)
                    break
                }
                s -= arc
            }
            b.bounds = CGRect(x: 0, y: 0, width: barW, height: maxLen)
            b.cornerRadius = barW / 2
            b.position = CGPoint(x: c.x + p.x + nrm.x * gap, y: c.y + p.y + nrm.y * gap)
            angles[k] = atan2(nrm.y, nrm.x) - .pi / 2
            b.transform = CATransform3DScale(CATransform3DMakeRotation(angles[k], 0, 0, 1), 1, 0.06, 1)
        }
        CATransaction.commit()
    }

    func pulse(bands: [Float], bass: Float, beat: Bool) {
        guard window != nil, !Motion.screenReduced else { return }
        let n = Self.count
        let amp = CGFloat(0.45 + intensity * 0.55)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.09)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (k, b) in bars.enumerated() {
            // متناظر: البيس فوق بالنص، والحدة تحت
            let f = abs(Double(k) / Double(n) * 2 - 1)
            let pos = (1 - f) * Double(bands.count - 1)
            let lo = Int(pos), hi = min(lo + 1, bands.count - 1)
            var v = CGFloat(bands[lo] + (bands[hi] - bands[lo]) * Float(pos - Double(lo)))
            v *= 0.72 + 0.28 * abs(sin(CGFloat(k) * 1.37))
            let level = max(0.06, v * amp)
            guard abs(level - lastLevel[k]) > 0.035 else { continue }
            lastLevel[k] = level
            b.transform = CATransform3DScale(CATransform3DMakeRotation(angles[k], 0, 0, 1), 1, level, 1)
        }
        halo.opacity = min(0.3 + bass * 0.6 + (beat ? 0.12 : 0), 1)
        let s = 0.92 + CGFloat(bass) * 0.16 * amp
        halo.transform = CATransform3DMakeScale(s, s, 1)
        CATransaction.commit()
    }

    func pulseEnded() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.7)
        for (k, b) in bars.enumerated() {
            lastLevel[k] = 0.06
            b.transform = CATransform3DScale(CATransform3DMakeRotation(angles[k], 0, 0, 1), 1, 0.06, 1)
        }
        halo.opacity = 0.5
        halo.transform = CATransform3DIdentity
        CATransaction.commit()
    }
}

// MARK: - أسطوانة تدور

/// الغلاف كملصق على أسطوانة فينيل سودا تدور وهي شغالة، وتوقف بمكانها لما توقف الأغنية.
struct SpinningDisc: NSViewRepresentable {
    let image: NSImage?
    let playing: Bool

    func makeNSView(context: Context) -> SpinningDiscNSView { SpinningDiscNSView() }
    func updateNSView(_ v: SpinningDiscNSView, context: Context) { v.update(image: image, playing: playing) }
}

final class SpinningDiscNSView: NSView {
    private let disc = CALayer()
    private let grooves = CALayer()
    private let label = CALayer()
    private let hole = CALayer()
    private let shine = CAGradientLayer()
    /// ذراع الإبرة: ينزل على الأسطوانة وهي تشتغل، ويرتفع لما توقف
    private let arm = CALayer()
    private let armBase = CAGradientLayer()
    private let armBar = CAGradientLayer()
    private let armHead = CALayer()
    private var playing: Bool?
    private var builtSide: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        disc.backgroundColor = NSColor(white: 0.04, alpha: 1).cgColor
        disc.masksToBounds = true
        label.contentsGravity = .resizeAspectFill
        label.masksToBounds = true
        hole.backgroundColor = NSColor(white: 0.02, alpha: 1).cgColor
        hole.borderColor = NSColor(white: 0.5, alpha: 0.6).cgColor
        disc.addSublayer(grooves)
        disc.addSublayer(label)
        disc.addSublayer(hole)
        layer?.addSublayer(disc)
        shine.type = .conic
        shine.startPoint = CGPoint(x: 0.5, y: 0.5)
        shine.endPoint = CGPoint(x: 0.5, y: 0)
        let w = { (a: CGFloat) in NSColor.white.withAlphaComponent(a).cgColor }
        shine.colors = [w(0), w(0.16), w(0), w(0), w(0.12), w(0), w(0)]
        shine.locations = [0, 0.12, 0.24, 0.5, 0.62, 0.74, 1]
        shine.masksToBounds = true
        layer?.addSublayer(shine)
        let metal = [NSColor(white: 0.92, alpha: 1).cgColor, NSColor(white: 0.55, alpha: 1).cgColor, NSColor(white: 0.8, alpha: 1).cgColor]
        armBase.colors = metal
        armBase.type = .radial
        armBase.startPoint = CGPoint(x: 0.35, y: 0.65)
        armBase.endPoint = CGPoint(x: 1, y: 0)
        armBar.colors = metal
        armBar.startPoint = CGPoint(x: 0, y: 0.5)
        armBar.endPoint = CGPoint(x: 1, y: 0.5)
        armHead.backgroundColor = NSColor(white: 0.2, alpha: 1).cgColor
        armHead.borderColor = NSColor(white: 0.7, alpha: 1).cgColor
        for l in [armBar, armHead, armBase] as [CALayer] {
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = 0.45
            l.shadowRadius = 6
            l.shadowOffset = CGSize(width: 0, height: -3)
            arm.addSublayer(l)
        }
        layer?.addSublayer(arm)
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.55
        layer?.shadowRadius = 24
        layer?.shadowOffset = CGSize(width: 0, height: -12)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(image: NSImage?, playing: Bool) {
        label.contents = image
        if self.playing != playing {
            self.playing = playing
            applyPlaying()
        }
    }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        guard side > 4 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        disc.bounds = CGRect(origin: .zero, size: rect.size)
        disc.position = CGPoint(x: rect.midX, y: rect.midY)
        disc.cornerRadius = side / 2
        grooves.frame = disc.bounds
        let ls = side * 0.6
        label.frame = CGRect(x: (side - ls) / 2, y: (side - ls) / 2, width: ls, height: ls)
        label.cornerRadius = ls / 2
        let hs = side * 0.045
        hole.frame = CGRect(x: (side - hs) / 2, y: (side - hs) / 2, width: hs, height: hs)
        hole.cornerRadius = hs / 2
        hole.borderWidth = max(side * 0.004, 0.5)
        shine.frame = rect
        shine.cornerRadius = side / 2
        layer?.shadowPath = CGPath(ellipseIn: rect, transform: nil)
        // الذراع: محوره فوق يمين الأسطوانة، ويتدلى لتحت
        let len = side * 0.66, bw = max(side * 0.022, 3)
        arm.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        arm.position = CGPoint(x: rect.maxX + side * 0.06, y: rect.maxY - side * 0.04)
        armBase.bounds = CGRect(x: 0, y: 0, width: side * 0.12, height: side * 0.12)
        armBase.cornerRadius = side * 0.06
        armBase.position = .zero
        armBar.anchorPoint = CGPoint(x: 0.5, y: 1)
        armBar.bounds = CGRect(x: 0, y: 0, width: bw, height: len)
        armBar.cornerRadius = bw / 2
        armBar.position = .zero
        armHead.bounds = CGRect(x: 0, y: 0, width: bw * 2.6, height: side * 0.075)
        armHead.cornerRadius = bw * 0.6
        armHead.borderWidth = max(side * 0.003, 0.5)
        armHead.position = CGPoint(x: 0, y: -len)
        if abs(builtSide - side) > 24 {
            builtSide = side
            grooves.contents = Self.grooveImage(side: side * 2)
        }
        CATransaction.commit()
        if disc.animation(forKey: "spin") == nil, !Motion.screenReduced {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -CGFloat.pi * 2
            spin.duration = 7.5
            spin.repeatCount = .infinity
            disc.add(spin, forKey: "spin")
            applyPlaying()
        }
    }

    /// خطوط الأسطوانة (تنرسم مرة وحدة)
    private static func grooveImage(side: CGFloat) -> CGImage? {
        let n = Int(side)
        guard n > 8, let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let c = CGPoint(x: side / 2, y: side / 2)
        var r = side * 0.315
        var k = 0
        while r < side * 0.495 {
            let a: CGFloat = k % 7 == 0 ? 0.16 : (k % 2 == 0 ? 0.07 : 0.035)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(a).cgColor)
            ctx.setLineWidth(side * 0.0016)
            ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            r += side * 0.0052
            k += 1
        }
        return ctx.makeImage()
    }

    /// إيقاف/تشغيل الدوران بدون ما ترجع الزاوية للصفر
    private func applyPlaying() {
        let play = playing ?? false
        // الذراع ينزل على الأسطوانة (يمين ← يسار) أو يرتفع
        let target: CGFloat = play ? -0.3 : 0.02
        let from = (arm.presentation()?.value(forKeyPath: "transform.rotation.z") as? CGFloat) ?? (play ? 0.02 : -0.3)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arm.setValue(target, forKeyPath: "transform.rotation.z")
        CATransaction.commit()
        if !Motion.screenReduced {
            let a = CASpringAnimation(keyPath: "transform.rotation.z")
            a.fromValue = from
            a.toValue = target
            a.damping = 14
            a.stiffness = 90
            a.duration = a.settlingDuration
            arm.add(a, forKey: "arm")
        }
        if play && disc.speed == 0 {
            let paused = disc.timeOffset
            disc.speed = 1
            disc.timeOffset = 0
            disc.beginTime = 0
            disc.beginTime = disc.convertTime(CACurrentMediaTime(), from: nil) - paused
        } else if !play && disc.speed != 0 {
            let t = disc.convertTime(CACurrentMediaTime(), from: nil)
            disc.speed = 0
            disc.timeOffset = t
        }
    }
}
