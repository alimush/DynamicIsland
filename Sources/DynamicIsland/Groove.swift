import AppKit

// MARK: - إحساس الأغنية

/// كل اللي تحتاجه المؤثرات من الأغنية بلحظة وحدة
struct GrooveFrame {
    var bands: [Float]
    /// البيس، صوت المغني، الأصوات الحادة (هاي هات / صنج) — ٠…١
    var bass: Float
    var vocal: Float
    var highs: Float
    /// طاقة الأغنية هسه (ناعمة ~ثانية)
    var energy: Float
    /// مزاج المقطع: ٠ هادئ … ١ قوي (نسبة لمعدّل الأغنية نفسها، يتغير ببطء)
    var mood: Float
    var beat: Bool
    /// ضربة هاي هات / صنج
    var hat: Bool
    /// "الانفجار" بعد تصاعد (Drop)
    var drop: Bool
}

protocol GrooveReceiver: AnyObject {
    func groove(_ f: GrooveFrame)
    func grooveEnded()
}

/// يحوّل أرقام الصوت (AudioPulse) لإحساس: صوت المغني، الهاي هات، مزاج المقطع، الانفجار، والسرعة (BPM).
final class Groove: ObservableObject, PulseReceiver {
    static let shared = Groove()
    /// سرعة الأغنية (نبضة بالدقيقة) — nil لين ما تثبت
    @Published private(set) var bpm: Int?

    private let receivers = NSHashTable<AnyObject>.weakObjects()
    private var prevHighs: Float = 0
    private var lastHat = Date.distantPast
    private var energy: Float = 0
    private var slowE: Float = 0
    private var longE: Float = 0
    private var started: Date?
    private var lastDrop = Date.distantPast
    /// أهدأ لحظة بآخر ٨ ثواني (حتى نعرف إن صار "تصاعد" قبل الانفجار)
    private var calmHistory: [(Date, Float)] = []
    private var beats: [Date] = []
    private var mood: Float = 0.5

    private init() { AudioPulse.shared.add(self) }

    func add(_ r: GrooveReceiver) { receivers.add(r) }

    func pulse(bands: [Float], bass: Float, beat: Bool) {
        let now = Date()
        if started == nil { started = now }
        let n = Float(max(bands.count, 1))
        let mean = bands.reduce(0, +) / n
        energy += (mean - energy) * 0.25
        slowE += (mean - slowE) * 0.03
        longE += (mean - longE) * (longE == 0 ? 1 : 0.006)
        let vocal = bands.count > 4 ? (bands[3] + bands[4]) / 2 : mean
        let highs = bands.count > 6 ? (bands[5] + bands[6]) / 2 : mean

        // هاي هات: الأصوات الحادة قفزت فجأة
        let hat = highs - prevHighs > 0.16 && highs > 0.42 && now.timeIntervalSince(lastHat) > 0.11
        if hat { lastHat = now }
        prevHighs = highs

        // مزاج المقطع (بطيء)
        let ratio = slowE / max(longE, 0.05)
        let target = min(max((ratio - 0.75) / 0.6, 0), 1)
        mood += (target - mood) * 0.04

        // الانفجار: الطاقة قفزت فوق معدّل الأغنية بعد مقطع أهدأ، ويه ضربة بيس قوية
        calmHistory.append((now, slowE))
        calmHistory.removeAll { now.timeIntervalSince($0.0) > 8 }
        let calmest = calmHistory.map(\.1).min() ?? slowE
        let drop = beat && bass > 0.6
            && now.timeIntervalSince(started ?? now) > 10
            && now.timeIntervalSince(lastDrop) > 12
            && energy > longE * 1.45
            && calmest < longE * 0.92
        if drop {
            lastDrop = now
            diag("groove: drop")
        }

        if beat { noteBeat(now) }

        let f = GrooveFrame(bands: bands, bass: bass, vocal: vocal, highs: highs, energy: energy,
                            mood: mood, beat: beat, hat: hat, drop: drop)
        for case let r as GrooveReceiver in receivers.allObjects { r.groove(f) }
    }

    func pulseEnded() {
        beats.removeAll()
        for case let r as GrooveReceiver in receivers.allObjects { r.grooveEnded() }
    }

    /// السرعة من الفترات بين الضربات: نطويها لمدى ٧٠–١٥٠ ونختار الأكثر تكرار
    private func noteBeat(_ now: Date) {
        if let last = beats.last, now.timeIntervalSince(last) > 3 { beats.removeAll() }   // وقفة → نبدأ من جديد
        beats.append(now)
        if beats.count > 32 { beats.removeFirst(beats.count - 32) }
        guard beats.count >= 10 else { return }
        var folded: [Double] = []
        for (a, b) in zip(beats, beats.dropFirst()) {
            var iv = b.timeIntervalSince(a)
            guard iv > 0.2, iv < 2 else { continue }
            while iv < 0.4 { iv *= 2 }
            while iv > 0.857 { iv /= 2 }
            folded.append(iv)
        }
        guard folded.count >= 8 else { return }
        // أكثر فترة تتكرر (بتسامح ٣٪)
        var best = (count: 0, value: 0.0)
        for c in folded {
            let near = folded.filter { abs($0 - c) / c < 0.03 }
            if near.count > best.count { best = (near.count, near.reduce(0, +) / Double(near.count)) }
        }
        guard Double(best.count) >= Double(folded.count) * 0.4 else { return }
        let value = Int((60 / best.value).rounded())
        if bpm == nil || abs(value - (bpm ?? 0)) >= 2 {
            bpm = value
        }
    }
}

// MARK: - الثيمات

enum NPTheme: String, CaseIterable {
    case aurora, neon, film, midnight, sunset

    var title: String {
        switch self {
        case .aurora: return "Aurora"
        case .neon: return "Neon"
        case .film: return "Film"
        case .midnight: return "Midnight"
        case .sunset: return "Sunset"
        }
    }

    var next: NPTheme {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    /// قوة بقع اللون
    var blobAlpha: CGFloat { [.aurora: 0.8, .neon: 0.95, .film: 0.62, .midnight: 0.42, .sunset: 0.85][self]! }
    var saturation: CGFloat { [.aurora: 1, .neon: 1.5, .film: 0.65, .midnight: 0.55, .sunset: 1.1][self]! }
    var brightness: CGFloat { [.aurora: 1, .neon: 1.05, .film: 0.92, .midnight: 0.7, .sunset: 1.05][self]! }
    /// لون يمتزج ويه ألوان الغلاف
    var tint: (NSColor, CGFloat)? {
        switch self {
        case .sunset: return (NSColor(red: 1, green: 0.45, blue: 0.25, alpha: 1), 0.38)
        case .film: return (NSColor(red: 0.85, green: 0.65, blue: 0.4, alpha: 1), 0.22)
        case .midnight: return (NSColor(red: 0.15, green: 0.22, blue: 0.55, alpha: 1), 0.3)
        default: return nil
        }
    }
    var grain: Float { [.aurora: 0.03, .neon: 0.02, .film: 0.1, .midnight: 0.04, .sunset: 0.03][self]! }
    var vignette: CGFloat { [.aurora: 0.5, .neon: 0.6, .film: 0.78, .midnight: 0.72, .sunset: 0.45][self]! }
    var shade: Float { [.aurora: 0.16, .neon: 0.26, .film: 0.2, .midnight: 0.42, .sunset: 0.1][self]! }
    var particle: ParticleShape { [.aurora: .dot, .neon: .star, .film: .dust, .midnight: .star, .sunset: .petal][self]! }
    /// قوة التوهج والوميض
    var glow: Float { self == .neon ? 1.6 : (self == .midnight ? 0.7 : 1) }

    /// ألوان الغلاف بعد ما يطبق عليها الثيم
    func style(_ p: ArtPalette) -> ArtPalette {
        func adjust(_ c: NSColor, darken: Bool = false) -> NSColor {
            var col = c.usingColorSpace(.deviceRGB) ?? c
            if let (t, f) = tint { col = col.blended(withFraction: f, of: t) ?? col }
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            col.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            let bb = darken ? b * (self == .neon ? 0.4 : (self == .midnight ? 0.6 : 1)) : b * brightness
            return NSColor(hue: h, saturation: min(s * saturation, 1), brightness: min(bb, 1), alpha: 1)
        }
        return ArtPalette(base: adjust(p.base, darken: true), blobs: p.blobs.map { adjust($0) }, accent: adjust(p.accent))
    }
}

enum ParticleShape {
    case dot, star, dust, petal, bubble

    /// صورة الجزيء (تنرسم مرة وحدة)
    var image: CGImage { Self.cache[self] ?? Self.dotImage }

    private static let cache: [ParticleShape: CGImage] = [
        .dot: dotImage, .star: draw(star), .dust: draw(dust), .petal: draw(petal), .bubble: draw(bubble),
    ]

    private static func draw(_ body: (CGContext, CGFloat) -> Void) -> CGImage {
        let n = 64
        let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        body(ctx, CGFloat(n))
        return ctx.makeImage()!
    }

    static let dotImage: CGImage = draw { ctx, n in
        let colors = [NSColor.white.cgColor, NSColor.white.withAlphaComponent(0.35).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.4, 1])!
        let c = CGPoint(x: n / 2, y: n / 2)
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: n / 2, options: [])
    }

    private static func star(_ ctx: CGContext, _ n: CGFloat) {
        let c = CGPoint(x: n / 2, y: n / 2)
        // توهج + نجمة أربع رؤوس
        let colors = [NSColor.white.withAlphaComponent(0.5).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: n * 0.3, options: [])
        let p = CGMutablePath()
        let r = n * 0.48, w = n * 0.07
        p.move(to: CGPoint(x: c.x, y: c.y + r))
        p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y + w))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + w, y: c.y - w))
        p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y - w))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - w, y: c.y + w))
        ctx.addPath(p)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
    }

    private static func dust(_ ctx: CGContext, _ n: CGFloat) {
        let colors = [NSColor.white.withAlphaComponent(0.9).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
        let c = CGPoint(x: n / 2, y: n / 2)
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: n * 0.18, options: [])
    }

    private static func petal(_ ctx: CGContext, _ n: CGFloat) {
        let rect = CGRect(x: n * 0.3, y: n * 0.1, width: n * 0.4, height: n * 0.8)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.maxY), control: CGPoint(x: rect.maxX + n * 0.12, y: rect.midY))
        p.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.minY), control: CGPoint(x: rect.minX - n * 0.12, y: rect.midY))
        ctx.addPath(p)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        ctx.fillPath()
    }

    private static func bubble(_ ctx: CGContext, _ n: CGFloat) {
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(n * 0.05)
        ctx.strokeEllipse(in: CGRect(x: n * 0.12, y: n * 0.12, width: n * 0.76, height: n * 0.76))
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.6).cgColor)
        ctx.fillEllipse(in: CGRect(x: n * 0.55, y: n * 0.55, width: n * 0.14, height: n * 0.14))
    }
}

// MARK: - خطوط الكلمات

enum LyricFont: String, CaseIterable {
    case system, rounded, serif, condensed

    var title: String {
        switch self {
        case .system: return "Bold"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .condensed: return "Condensed"
        }
    }

    var next: LyricFont {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        switch self {
        case .system:
            return .systemFont(ofSize: size, weight: weight)
        case .rounded, .serif:
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            let design: NSFontDescriptor.SystemDesign = self == .rounded ? .rounded : .serif
            guard let d = base.fontDescriptor.withDesign(design) else { return base }
            return NSFont(descriptor: d, size: size) ?? base
        case .condensed:
            return .systemFont(ofSize: size * 1.12, weight: weight, width: .condensed)
        }
    }
}

// MARK: - الحركة بشاشة Now Playing

extension Motion {
    /// شاشة Now Playing: مؤثرات الإيقاع شغالة حتى لو "تقليل الحركة" شغال بالنظام —
    /// إلا إذا اخترت تحترمه من الإعدادات
    static var screenReduced: Bool {
        reduced && UserDefaults.standard.bool(forKey: "np.respectReduceMotion")
    }
}
