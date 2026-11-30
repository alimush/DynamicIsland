import AppKit
import SwiftUI

/// أنماط عرض الكلمات بشاشة Now Playing
enum LyricStyle: String, CaseIterable {
    case flow, kinetic, constellation, minimal, beat

    var title: String {
        switch self {
        case .flow: return "Flow"
        case .kinetic: return "Kinetic"
        case .constellation: return "Constellation"
        case .minimal: return "Minimal"
        case .beat: return "Beat"
        }
    }

    var next: LyricStyle {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// حساب أماكن الكلمات (يلف الأسطر، ويدعم العربي من اليمين لليسار)
enum TextLayout {
    static func isRTL(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) }
    }

    static func measure(_ s: String, _ font: NSFont) -> CGSize {
        (s as NSString).size(withAttributes: [.font: font])
    }

    static func flow(_ words: [String], font: NSFont, maxWidth: CGFloat, centered: Bool, rtl: Bool)
        -> (frames: [CGRect], size: CGSize) {
        let spacing = font.pointSize * 0.27, lineSpacing = font.pointSize * 0.06
        let sizes = words.map { measure($0, font) }
        var rows: [[Int]] = [[]]
        var x: CGFloat = 0
        for (i, s) in sizes.enumerated() {
            if x > 0 && x + s.width > maxWidth { rows.append([]); x = 0 }
            rows[rows.count - 1].append(i)
            x += s.width + spacing
        }
        var frames = [CGRect](repeating: .zero, count: words.count)
        var y: CGFloat = 0
        for r in rows {
            let rw = r.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(r.count - 1, 0))
            let rh = r.map { sizes[$0].height }.max() ?? 0
            let start: CGFloat = centered ? (maxWidth - rw) / 2 : (rtl ? maxWidth - rw : 0)
            var xx = rtl ? start + rw : start
            for i in r {
                let w = sizes[i].width
                frames[i] = CGRect(x: rtl ? xx - w : xx, y: y, width: ceil(w) + 1, height: ceil(sizes[i].height))
                xx += rtl ? -(w + spacing) : (w + spacing)
            }
            y += rh + lineSpacing
        }
        return (frames, CGSize(width: maxWidth, height: ceil(max(y - lineSpacing, 0))))
    }
}

/// كلمات الأغنية — كلها Core Animation: كل كلمة حركتها مجدولة على وقتها بالضبط والنظام يرسمها (٦٠ فريم) بدون ما يتعب المعالج.
struct LyricsCanvas: NSViewRepresentable {
    let lines: [LyricLine]
    let style: LyricStyle
    let accent: NSColor
    let fontScale: CGFloat
    let intensity: Double
    /// يتغير لما يتغير ضبط التزامن → نعيد الجدولة
    let token: Int
    /// ترجمة كل سطر (فاضية = بدون ترجمة)
    var translations: [String] = []
    /// شاشة القفل: مساحة صغيرة → أسطر أقل وبالنص
    var compact = false
    let clock: () -> Double
    let onSeek: (Double) -> Void
    /// ضغطة يمين على سطر → بطاقة مشاركة
    let onShare: (Int) -> Void
    /// ⌥ + ضغطة على سطر → "هذا السطر ينغنّى هسه" (ضبط التزامن)
    var onAnchor: (Int) -> Void = { _ in }
    var font: LyricFont = .system
    /// الأسطر البعيدة تتضبب بالتدريج
    var depthBlur = false

    func makeNSView(context: Context) -> LyricsCanvasNSView { LyricsCanvasNSView() }
    func updateNSView(_ v: LyricsCanvasNSView, context: Context) {
        v.setLook(font: font, depthBlur: depthBlur)
        v.configure(lines: lines, style: style, accent: accent, fontScale: fontScale, intensity: intensity,
                    token: token, translations: translations, compact: compact,
                    clock: clock, onSeek: onSeek, onShare: onShare)
        v.onAnchor = onAnchor
    }
}

final class LyricsCanvasNSView: NSView, GrooveReceiver {
    private var lines: [LyricLine] = []
    private var style = LyricStyle.flow
    private var accent = NSColor.white
    private var fontScale: CGFloat = 1
    private var intensity = 1.0
    private var token = 0
    private var clock: () -> Double = { 0 }
    private var onSeek: (Double) -> Void = { _ in }
    private var onShare: (Int) -> Void = { _ in }
    var onAnchor: (Int) -> Void = { _ in }
    private var translations: [String] = []
    private var compact = false
    private var fontKind = LyricFont.system
    private var depthBlur = false
    /// توهج ورا السطر الحالي يقوى ويه صوت المغني
    private let voiceGlow = CALayer()

    /// السطر الحالي (للمشاركة)
    var currentLine: Int? { current.flatMap { $0 >= 0 ? $0 : nil } }

    private let stage = CALayer()
    private let fadeMask = CAGradientLayer()
    private var timer: Timer?
    /// nil = ما انعرض شي لسه، -1 = قبل أول سطر
    private var current: Int?
    private var gap = false
    private var sync: (media: CFTimeInterval, song: Double)?
    private var lastClock = -1.0
    private var paused = false
    private var builtSize = CGSize.zero

    // نمط Flow / Beat
    private struct LineLayout { var frames: [CGRect]; var size: CGSize; var rtl: Bool; var trFrame: CGRect? = nil }
    private final class FlowLine {
        let layer = CALayer()
        var words: [(box: CALayer, dim: CATextLayer, bright: CATextLayer, mask: CAGradientLayer, from: CGFloat, to: CGFloat)] = []
    }
    private var layouts: [LineLayout] = []
    private var tops: [CGFloat] = []
    private var flowLines: [Int: FlowLine] = [:]
    private var scheduledLine: Int?
    private var hover: Int?
    private let dots = CALayer()
    // الأنماط اللي تعرض سطر واحد (Kinetic / Constellation / Minimal)
    private var block: CALayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(stage)
        fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fadeMask.locations = [0, 0.16, 0.8, 1]
        fadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1)
        for i in 0..<3 {
            let d = CALayer()
            d.backgroundColor = NSColor.white.cgColor
            d.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
            d.cornerRadius = 4.5
            d.position = CGPoint(x: 6 + CGFloat(i) * 17, y: 6)
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.fromValue = 0.6; a.toValue = 1.15
            a.duration = 0.75; a.autoreverses = true; a.repeatCount = .infinity
            a.timeOffset = Double(i) * 0.28
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            d.add(a, forKey: "breathe")
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0.35; o.toValue = 1
            o.duration = 0.75; o.autoreverses = true; o.repeatCount = .infinity
            o.timeOffset = Double(i) * 0.28
            d.add(o, forKey: "fade")
            dots.addSublayer(d)
        }
        dots.bounds = CGRect(x: 0, y: 0, width: 46, height: 12)
        dots.opacity = 0
        voiceGlow.shadowOffset = .zero
        voiceGlow.shadowRadius = 34
        voiceGlow.shadowOpacity = 0
        layerUsesCoreImageFilters = true
        Groove.shared.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    deinit { timer?.invalidate() }

    // MARK: إعداد

    func setLook(font: LyricFont, depthBlur: Bool) {
        guard font != fontKind || depthBlur != self.depthBlur else { return }
        let fontChanged = font != fontKind
        fontKind = font
        self.depthBlur = depthBlur
        if fontChanged { reload() } else if usesFlow, current != nil { applyFlow(animated: true) }
    }

    func configure(lines: [LyricLine], style: LyricStyle, accent: NSColor, fontScale: CGFloat, intensity: Double,
                   token: Int, translations: [String], compact: Bool,
                   clock: @escaping () -> Double, onSeek: @escaping (Double) -> Void, onShare: @escaping (Int) -> Void) {
        let tr = translations.count == lines.count ? translations : []
        let needReload = lines != self.lines || style != self.style || abs(fontScale - self.fontScale) > 0.01
            || tr != self.translations || compact != self.compact
        self.translations = tr
        self.compact = compact
        self.onShare = onShare
        let tokenChanged = token != self.token
        self.lines = lines
        self.style = style
        self.accent = accent
        self.fontScale = fontScale
        self.intensity = intensity
        self.token = token
        self.clock = clock
        self.onSeek = onSeek
        if needReload { reload() } else if tokenChanged { resync() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        guard window != nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        reload()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.frame = bounds
        fadeMask.frame = bounds
        CATransaction.commit()
        if abs(builtSize.width - bounds.width) > 1 || abs(builtSize.height - bounds.height) > 1 {
            builtSize = bounds.size
            reload()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private func layerNow() -> CFTimeInterval { stage.convertTime(CACurrentMediaTime(), from: nil) }
    private var scaleFactor: CGFloat { window?.backingScaleFactor ?? 2 }

    private func reload() {
        guard window != nil, bounds.width > 20 else { return }
        unfreeze()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.sublayers?.forEach { $0.removeFromSuperlayer() }
        stage.transform = CATransform3DIdentity
        stage.addSublayer(voiceGlow)
        voiceGlow.shadowOpacity = 0
        stage.addSublayer(dots)
        dots.opacity = 0
        layer?.mask = style == .flow && !compact ? fadeMask : nil
        CATransaction.commit()
        flowLines = [:]
        block = nil
        current = nil
        sync = nil
        scheduledLine = nil
        hover = nil
        lastClock = -1
        if usesFlow { computeLayouts() }
        tick()
    }

    // MARK: الوقت

    private func index(at t: Double) -> Int {
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= t { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    /// فترة موسيقى بدون كلام
    private func isGap(_ idx: Int, _ t: Double) -> Bool {
        guard idx >= 0, idx < lines.count else { return true }
        let line = lines[idx]
        if line.words.isEmpty { return true }
        let next = idx + 1 < lines.count ? lines[idx + 1].time : Double.infinity
        return t > line.end + 1.2 && next - t > 2.5
    }

    private func tick() {
        guard window != nil, !lines.isEmpty, bounds.width > 20 else { return }
        let t = clock()
        // الأغنية واقفة → نجمّد كل الحركات بمكانها
        if lastClock >= 0, abs(t - lastClock) < 0.0005, current != nil {
            if !paused { paused = true; freeze() }
            return
        }
        lastClock = t
        var wasPaused = false
        if paused { paused = false; unfreeze(); wasPaused = true }

        let idx = index(at: t), g = isGap(idx, t)
        if current != idx || gap != g {
            let animated = current != nil
            current = idx
            gap = g
            sync = (layerNow(), t)
            apply(animated: animated)
        } else if wasPaused {
            resync()
        } else if let s = sync, abs(t - (s.song + (layerNow() - s.media))) > 0.25 {
            resync()   // تقديم/ترجيع داخل نفس السطر
        }
    }

    private func freeze() {
        guard stage.speed != 0 else { return }
        let t = stage.convertTime(CACurrentMediaTime(), from: nil)
        stage.speed = 0
        stage.timeOffset = t
    }

    private func unfreeze() {
        guard stage.speed == 0 else { return }
        let p = stage.timeOffset
        stage.speed = 1
        stage.timeOffset = 0
        stage.beginTime = 0
        stage.beginTime = stage.convertTime(CACurrentMediaTime(), from: nil) - p
    }

    /// نعيد جدولة الحركات على الوقت الحالي (بدون حركة انتقال)
    private func resync() {
        guard current != nil else { return }
        sync = (layerNow(), clock())
        if usesFlow {
            scheduledLine = nil
            applyFlow(animated: false)
        } else {
            block?.removeFromSuperlayer()
            block = nil
            applyBlock(animated: false)
        }
    }

    private func apply(animated: Bool) {
        if usesFlow { applyFlow(animated: animated) } else { applyBlock(animated: animated) }
    }

    // MARK: - Flow / Beat (أسطر تتحرك لفوق، والسطر الحالي يتعبى كلمة كلمة)

    private var usesFlow: Bool { style == .flow || style == .beat }
    private var flowCentered: Bool { style == .beat || compact }
    private var flowFont: NSFont {
        fontKind.font((style == .beat ? (compact ? 44 : 50) : (compact ? 40 : 38)) * fontScale, .heavy)
    }
    private var flowWidth: CGFloat { bounds.width - 12 }
    private var flowGap: CGFloat { (style == .beat ? 30 : (compact ? 18 : 24)) * fontScale }
    private var flowAnchor: CGFloat { bounds.height * (compact ? 0.46 : (style == .beat ? 0.44 : 0.40)) }
    private var translationFont: NSFont { .systemFont(ofSize: flowFont.pointSize * 0.53, weight: .semibold) }
    private func lf(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont { fontKind.font(size, weight) }

    private func translation(_ i: Int) -> String? {
        guard i < translations.count else { return nil }
        let t = translations[i].trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private func wrappedHeight(_ s: String, font: NSFont, width: CGFloat) -> CGFloat {
        ceil((s as NSString).boundingRect(with: CGSize(width: width, height: 10_000),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading],
                                          attributes: [.font: font]).height) + 2
    }

    private func computeLayouts() {
        let font = flowFont
        let trFont = translationFont
        layouts = lines.enumerated().map { i, line in
            let rtl = TextLayout.isRTL(line.text)
            let (frames, size) = TextLayout.flow(line.words.map(\.text), font: font, maxWidth: flowWidth,
                                                 centered: flowCentered, rtl: rtl)
            var lay = LineLayout(frames: frames, size: size, rtl: rtl)
            // الترجمة تحت السطر
            if size.height > 0, let t = translation(i) {
                let w = flowWidth * 0.94
                let h = wrappedHeight(t, font: trFont, width: w)
                let x: CGFloat = flowCentered ? (flowWidth - w) / 2 : (rtl ? flowWidth - w : 0)
                lay.trFrame = CGRect(x: x, y: size.height + 5 * fontScale, width: w, height: h)
                lay.size.height += h + 5 * fontScale
            }
            return lay
        }
        // الأسطر الفاضية (علامة فترة موسيقى) ما تاخذ مكان
        tops = []
        var y: CGFloat = 0
        for l in layouts { tops.append(y); y += l.size.height > 0 ? l.size.height + flowGap : 0 }
    }

    private func text(_ s: String, font: NSFont, color: NSColor) -> CATextLayer {
        let t = CATextLayer()
        t.string = s
        t.font = font
        t.fontSize = font.pointSize
        t.foregroundColor = color.cgColor
        t.contentsScale = scaleFactor
        t.alignmentMode = .left
        t.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        return t
    }

    private func buildFlowLine(_ i: Int) -> FlowLine {
        let fl = FlowLine()
        let lay = layouts[i]
        let font = flowFont
        fl.layer.bounds = CGRect(origin: .zero, size: lay.size)
        if flowCentered {
            fl.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            fl.layer.position.x = bounds.midX
        } else {
            fl.layer.anchorPoint = CGPoint(x: lay.rtl ? 1 : 0, y: 0.5)
            fl.layer.position.x = lay.rtl ? bounds.width - 6 : 6
        }
        for (k, w) in lines[i].words.enumerated() {
            let f = lay.frames[k]
            let box = CALayer()
            box.anchorPoint = CGPoint(x: 0.5, y: 1)
            box.bounds = CGRect(origin: .zero, size: f.size)
            box.position = CGPoint(x: f.midX, y: f.maxY)
            let dim = text(w.text, font: font, color: .white)
            dim.frame = box.bounds
            let bright = text(w.text, font: font, color: .white)
            bright.frame = box.bounds
            bright.opacity = 0
            bright.shadowColor = (accent.blended(withFraction: 0.35, of: .white) ?? .white).cgColor
            bright.shadowRadius = 12
            bright.shadowOffset = .zero
            bright.shadowOpacity = 0

            // قناع التعبئة بحافة ناعمة — يمشي ويه اتجاه القراءة
            let edge = max(f.width * 0.14, 8)
            let mask = CAGradientLayer()
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            let b = NSColor.black.cgColor, c = NSColor.clear.cgColor
            mask.colors = lay.rtl ? [c, c, b, b] : [b, b, c, c]
            let total = f.width * 2 + edge
            mask.bounds = CGRect(x: 0, y: 0, width: total, height: f.height + 24)
            let half = 0.5 - edge / 2 / total
            mask.locations = [0, NSNumber(value: half), NSNumber(value: 1 - half), 1]
            let empty = lay.rtl ? f.width + edge / 2 : -edge / 2
            let full = lay.rtl ? -edge / 2 : f.width + edge / 2
            mask.position = CGPoint(x: full, y: f.height / 2)
            mask.actions = ["position": NSNull()]
            bright.mask = mask

            box.addSublayer(dim)
            box.addSublayer(bright)
            fl.layer.addSublayer(box)
            fl.words.append((box, dim, bright, mask, empty, full))
        }
        if let f = lay.trFrame, let t = translation(i) {
            let tr = text(t, font: translationFont, color: NSColor.white.withAlphaComponent(0.78))
            tr.isWrapped = true
            tr.alignmentMode = flowCentered ? .center : (lay.rtl ? .right : .left)
            tr.frame = f
            fl.layer.addSublayer(tr)
        }
        return fl
    }

    private func applyFlow(animated: Bool) {
        guard !lines.isEmpty, layouts.count == lines.count else { return }
        let cur = current ?? -1
        let scrollIdx = min(max(cur, 0), lines.count - 1)
        let (before, after) = style == .beat ? (0, 1) : (compact ? (1, 1) : (3, 6))
        let lo = max(scrollIdx - before, 0), hi = min(scrollIdx + after, lines.count - 1)
        let now = layerNow(), song = clock()

        func centerY(_ i: Int) -> CGFloat {
            flowAnchor + (tops[i] + layouts[i].size.height / 2) - (tops[scrollIdx] + layouts[scrollIdx].size.height / 2)
        }

        // الأسطر اللي طلعت من النافذة
        for (i, fl) in flowLines where i < lo || i > hi {
            flowLines[i] = nil
            let l = fl.layer
            CATransaction.begin()
            CATransaction.setAnimationDuration(animated ? 0.3 : 0)
            l.opacity = 0
            l.position.y += i < lo ? -30 : 30
            CATransaction.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { l.removeFromSuperlayer() }
        }

        for i in lo...hi {
            let isNew = flowLines[i] == nil
            let fl = flowLines[i] ?? buildFlowLine(i)
            flowLines[i] = fl
            let y = centerY(i)
            let active = i == cur && !gap
            let d = i - cur
            var opacity: Float
            if active { opacity = 1 }
            else if i == cur { opacity = 0.42 }
            else if d > 0 { opacity = max(0.5 - 0.09 * Float(d - 1), 0.12) }
            else { opacity = max(0.3 - 0.1 * Float(-d - 1), 0.06) }
            if hover == i, !active { opacity = max(opacity, 0.85) }
            let s: CGFloat = active ? 1 : (style == .beat ? 0.5 : (compact ? 0.6 : 0.9))

            if isNew, !Motion.screenReduced, !compact, style == .flow {
                // الأسطر تتمايل بهدوء (كل سطر بإيقاع مختلف)
                let sw = CABasicAnimation(keyPath: "transform.translation.x")
                sw.fromValue = -2.6 * fontScale
                sw.toValue = 2.6 * fontScale
                sw.duration = 3.4 + Double(i % 4) * 0.55
                sw.autoreverses = true
                sw.repeatCount = .infinity
                sw.isAdditive = true
                sw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sw.timeOffset = Double(i) * 0.9
                fl.layer.add(sw, forKey: "sway")
            }
            if isNew {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                fl.layer.opacity = 0
                fl.layer.position.y = y + (animated ? 34 : 0)
                fl.layer.transform = CATransform3DMakeScale(s, s, 1)
                stage.addSublayer(fl.layer)
                CATransaction.commit()
            }
            move(fl.layer, toY: y, delay: animated ? Double(i - lo) * 0.03 : 0, animated: animated)

            CATransaction.begin()
            CATransaction.setAnimationDuration(animated ? 0.45 : 0)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            fl.layer.opacity = opacity
            fl.layer.transform = CATransform3DMakeScale(s, s, 1)
            // عمق: الأسطر البعيدة تتضبب بالتدريج
            let blur = depthBlur && !active && !compact ? min(CGFloat(abs(d)) * 1.3, 5) : 0
            if (fl.layer.value(forKey: "blurRadius") as? CGFloat ?? 0) != blur {
                fl.layer.setValue(blur, forKey: "blurRadius")
                fl.layer.filters = blur > 0 ? [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: blur])].compactMap { $0 } : nil
            }
            for w in fl.words {
                w.dim.opacity = active ? 0.36 : 1
                w.bright.opacity = active ? 1 : 0
            }
            CATransaction.commit()

            if active {
                if scheduledLine != i {
                    scheduledLine = i
                    schedule(fl, line: lines[i], now: now, song: song)
                }
            } else {
                for w in fl.words {
                    w.mask.removeAllAnimations(); w.box.removeAllAnimations(); w.bright.removeAnimation(forKey: "glow")
                }
            }
        }
        if !(cur >= 0 && !gap) { scheduledLine = nil }
        // التوهج ورا السطر الحالي
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.45 : 0)
        if cur >= 0, !gap, cur < layouts.count {
            let lay = layouts[cur]
            let w = flowCentered ? lay.size.width : (lay.frames.map(\.maxX).max() ?? lay.size.width)
            let x = flowCentered ? bounds.midX - w / 2 : (lay.rtl ? bounds.width - 6 - w : 6)
            let r = CGRect(x: x, y: centerY(cur) - lay.size.height / 2, width: max(w, 40), height: lay.size.height)
            voiceGlow.frame = r
            voiceGlow.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: r.size).insetBy(dx: 10, dy: 6),
                                          cornerWidth: 20, cornerHeight: 20, transform: nil)
            voiceGlow.shadowColor = accent.cgColor
        } else {
            voiceGlow.shadowOpacity = 0
        }
        CATransaction.commit()

        // نقاط الفترة الموسيقية
        let lay = layouts[scrollIdx]
        let dx: CGFloat = flowCentered ? bounds.midX : (lay.rtl ? bounds.width - 6 - 23 : 6 + 23)
        let dy: CGFloat = cur < 0 ? centerY(0) - layouts[0].size.height / 2 - 20 * fontScale
                                  : centerY(scrollIdx) + lay.size.height / 2 + flowGap / 2
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.4 : 0)
        dots.position = CGPoint(x: dx, y: dy)
        dots.opacity = gap ? 0.9 : 0
        CATransaction.commit()
    }

    private func move(_ l: CALayer, toY y: CGFloat, delay: Double, animated: Bool) {
        let fromY = l.presentation()?.position.y ?? l.position.y
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.position.y = y
        CATransaction.commit()
        guard animated, abs(fromY - y) > 0.5, !Motion.screenReduced else { l.removeAnimation(forKey: "move"); return }
        let a = CASpringAnimation(keyPath: "position.y")
        a.fromValue = fromY
        a.toValue = y
        a.mass = 1
        a.stiffness = 115
        a.damping = 19
        a.duration = a.settlingDuration
        a.beginTime = layerNow() + delay
        a.fillMode = .backwards
        l.add(a, forKey: "move")
    }

    /// جدولة تعبئة كل كلمة على وقتها + تكبر وتلمع وهي تنقال
    private func schedule(_ fl: FlowLine, line: LyricLine, now: CFTimeInterval, song: Double) {
        for (k, w) in fl.words.enumerated() where k < line.words.count {
            let word = line.words[k]
            let dur = max(word.end - word.start, 0.08)
            let begin = now + (word.start - song)
            w.mask.removeAllAnimations()
            w.box.removeAllAnimations()
            w.bright.removeAnimation(forKey: "glow")

            let fill = CABasicAnimation(keyPath: "position.x")
            fill.fromValue = w.from
            fill.toValue = w.to
            fill.duration = dur
            fill.beginTime = begin
            fill.fillMode = .backwards
            w.mask.add(fill, forKey: "fill")

            guard !Motion.screenReduced else { continue }
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [1, 1.08, 1.05, 1]
            pop.keyTimes = [0, 0.18, 0.8, 1]
            pop.duration = dur + 0.15
            pop.beginTime = begin
            w.box.add(pop, forKey: "pop")
            let lift = CAKeyframeAnimation(keyPath: "transform.translation.y")
            lift.values = [0, -3.5 * fontScale, -2.5 * fontScale, 0]
            lift.keyTimes = [0, 0.18, 0.8, 1]
            lift.duration = dur + 0.15
            lift.beginTime = begin
            w.box.add(lift, forKey: "lift")
            let glow = CAKeyframeAnimation(keyPath: "shadowOpacity")
            glow.values = [0, 0.6, 0.42, 0]
            glow.keyTimes = [0, 0.2, 0.8, 1]
            glow.duration = dur + 0.25
            glow.beginTime = begin
            w.bright.add(glow, forKey: "glow")
        }
    }

    // MARK: - الأنماط اللي تعرض سطر واحد

    private func applyBlock(animated: Bool) {
        if let old = block {
            block = nil
            CATransaction.begin()
            CATransaction.setAnimationDuration(animated ? 0.3 : 0)
            old.opacity = 0
            old.transform = CATransform3DTranslate(CATransform3DMakeScale(1.06, 1.06, 1), 0, -22, 0)
            CATransaction.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) { old.removeFromSuperlayer() }
        }
        let cur = current ?? -1
        let showLine = cur >= 0 && cur < lines.count && !gap && !lines[cur].words.isEmpty
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.4 : 0)
        dots.position = CGPoint(x: bounds.midX, y: bounds.height * 0.46)
        dots.opacity = showLine ? 0 : 0.9
        CATransaction.commit()
        guard showLine else { return }
        let now = layerNow(), song = clock()
        let b: CALayer
        switch style {
        case .kinetic: b = buildKinetic(lines[cur], index: cur, now: now, song: song)
        case .constellation: b = buildConstellation(lines[cur], index: cur, now: now, song: song)
        default: b = buildMinimal(lines[cur], now: now, song: song)
        }
        b.frame = bounds
        if let t = translation(cur) {
            let font = NSFont.systemFont(ofSize: 20 * fontScale, weight: .semibold)
            let w = bounds.width * 0.86
            let h = wrappedHeight(t, font: font, width: w)
            let sub = text(t, font: font, color: NSColor.white.withAlphaComponent(0.8))
            sub.isWrapped = true
            sub.alignmentMode = .center
            let y = style == .minimal ? bounds.height * 0.42 + 150 * fontScale : bounds.height * (compact ? 0.86 : 0.84)
            sub.frame = CGRect(x: (bounds.width - w) / 2, y: min(y, bounds.height - h - 4), width: w, height: h)
            sub.shadowColor = NSColor.black.cgColor
            sub.shadowOpacity = 0.5
            sub.shadowRadius = 6
            sub.shadowOffset = .zero
            b.addSublayer(sub)
        }
        stage.addSublayer(b)
        block = b
    }

    /// دخول عنصر بوقته (قبله مخفي)
    private func enter(_ l: CALayer, at begin: CFTimeInterval, now: CFTimeInterval, from t: CATransform3D,
                       duration: Double = 0.36, toOpacity: Float = 1) {
        guard begin + duration > now else { return }   // فات وقته — يبين مباشرة
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 0
        o.toValue = toOpacity
        o.duration = min(0.16, duration)
        let tr = CABasicAnimation(keyPath: "transform")
        tr.fromValue = NSValue(caTransform3D: Motion.screenReduced ? CATransform3DIdentity : t)
        tr.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        tr.duration = duration
        tr.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.35, 0.35, 1)
        let g = CAAnimationGroup()
        g.animations = [o, tr]
        g.duration = duration
        g.beginTime = begin
        g.fillMode = .backwards
        l.add(g, forKey: "enter")
    }

    /// خروج عنصر بوقته (ويبقى مخفي)
    private func leave(_ l: CALayer, at begin: CFTimeInterval, duration: Double = 0.15) {
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = l.opacity
        o.toValue = 0
        o.duration = duration
        o.beginTime = begin
        o.fillMode = .forwards
        o.isRemovedOnCompletion = false
        l.add(o, forKey: "leave")
    }

    private struct Rand {
        var s: UInt64
        init(_ seed: Int) { s = UInt64(truncatingIfNeeded: seed) &* 2654435761 &+ 0x9E3779B97F4A7C15; if s == 0 { s = 1 } }
        mutating func next() -> CGFloat {
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            return CGFloat(s % 10_000) / 10_000
        }
    }

    /// Kinetic: ملصق تايبوغرافي — كل صف يتمدد على عرض البلوك، والكلمات تدخل بحركات مختلفة ويه وقتها
    private func buildKinetic(_ line: LyricLine, index: Int, now: CFTimeInterval, song: Double) -> CALayer {
        let c = CALayer()
        let rtl = TextLayout.isRTL(line.text)
        let texts = line.words.map { rtl ? $0.text : $0.text.uppercased() }
        var rows: [[Int]] = [[]]
        var chars = 0
        for (i, t) in texts.enumerated() {
            if !rows[rows.count - 1].isEmpty && chars + t.count > 11 { rows.append([]); chars = 0 }
            rows[rows.count - 1].append(i)
            chars += t.count + 1
        }
        let blockW = min(bounds.width * 0.9, 660 * fontScale)
        let ref = lf(100, .black)
        var sizes: [CGFloat] = rows.map { r in
            let w = r.map { TextLayout.measure(texts[$0], ref).width }.reduce(0, +) + CGFloat(r.count - 1) * 26
            return min(max(100 * blockW / max(w, 1), 30 * fontScale), 132 * fontScale)
        }
        let leading: CGFloat = 0.96
        var total = sizes.reduce(0, +) * leading
        let maxH = bounds.height * 0.84
        if total > maxH { let k = maxH / total; sizes = sizes.map { $0 * k }; total = maxH }
        let biggest = sizes.max() ?? 0
        var y = (bounds.height - total) / 2 - bounds.height * 0.02
        // نوسّط البلوك على عرضه الفعلي (الصفوف ممكن تصغر لو المساحة قصيرة)
        let rowWidths: [CGFloat] = rows.enumerated().map { ri, r in
            let f = lf(sizes[ri], .black)
            return r.map { TextLayout.measure(texts[$0], f).width }.reduce(0, +) + sizes[ri] * 0.26 * CGFloat(r.count - 1)
        }
        let actualW = min(rowWidths.max() ?? blockW, bounds.width)
        let blockX = (bounds.width - actualW) / 2
        var rand = Rand(index &* 131 &+ line.words.count)

        for (ri, r) in rows.enumerated() {
            let size = sizes[ri]
            let font = lf(size, .black)
            let space = size * 0.26
            let emphasized = rows.count > 1 && size >= biggest * 0.999
            var x = rtl ? blockX + actualW : blockX
            for wi in r {
                let m = TextLayout.measure(texts[wi], font)
                let t = text(texts[wi], font: font, color: emphasized ? accent : .white)
                t.frame = CGRect(x: rtl ? x - m.width : x, y: y + (size * leading - m.height) / 2,
                                 width: ceil(m.width) + 2, height: ceil(m.height))
                t.shadowColor = NSColor.black.cgColor
                t.shadowOpacity = 0.35
                t.shadowRadius = 12
                t.shadowOffset = CGSize(width: 0, height: -4)
                x += rtl ? -(m.width + space) : (m.width + space)
                c.addSublayer(t)
                let from: CATransform3D
                switch Int(rand.next() * 4) {
                case 0: from = CATransform3DMakeTranslation(0, size * 0.55, 0)
                case 1: from = CATransform3DMakeScale(1.55, 1.55, 1)
                case 2: from = CATransform3DMakeTranslation((rtl ? 1 : -1) * size * 0.7, 0, 0)
                default: from = CATransform3DScale(CATransform3DMakeRotation(-0.2, 0, 0, 1), 0.75, 0.75, 1)
                }
                enter(t, at: now + (line.words[wi].start - song), now: now, from: from)
            }
            y += size * leading
        }
        return c
    }

    /// Minimal: كلمة وحدة ضخمة بالنص، تتبدل ويه كل كلمة — والسطر كامل صغير تحتها
    private func buildMinimal(_ line: LyricLine, now: CFTimeInterval, song: Double) -> CALayer {
        let c = CALayer()
        let ref = lf(100, .black)
        let cy = bounds.height * 0.42
        for (k, w) in line.words.enumerated() {
            let w100 = TextLayout.measure(w.text, ref).width
            let size = min(176 * fontScale, bounds.width * 0.92 * 100 / max(w100, 1), bounds.height * 0.5)
            let font = lf(size, .black)
            let m = TextLayout.measure(w.text, font)
            let t = text(w.text, font: font, color: .white)
            t.bounds = CGRect(x: 0, y: 0, width: ceil(m.width) + 2, height: ceil(m.height))
            t.position = CGPoint(x: bounds.midX, y: cy)
            t.shadowColor = accent.cgColor
            t.shadowOpacity = 0.55
            t.shadowRadius = 26
            t.shadowOffset = .zero
            c.addSublayer(t)
            let begin = now + (w.start - song)
            enter(t, at: begin, now: now, from: CATransform3DMakeScale(0.8, 0.8, 1), duration: 0.24)
            let out = k + 1 < line.words.count ? line.words[k + 1].start : line.end + 0.5
            leave(t, at: now + (out - song), duration: 0.12)
        }
        let ctx = text(line.text, font: .systemFont(ofSize: 17 * fontScale, weight: .semibold), color: NSColor.white.withAlphaComponent(0.45))
        ctx.isWrapped = true
        ctx.alignmentMode = .center
        ctx.frame = CGRect(x: bounds.width * 0.08, y: cy + 112 * fontScale, width: bounds.width * 0.84, height: 60 * fontScale)
        c.addSublayer(ctx)
        return c
    }

    /// Constellation: كل كلمة نجمة، الخط يوصل بينهن ويه الغناء، والكلمة الحالية كبيرة
    private func buildConstellation(_ line: LyricLine, index: Int, now: CFTimeInterval, song: Double) -> CALayer {
        let c = CALayer()
        let rtl = TextLayout.isRTL(line.text)
        let n = line.words.count
        var rand = Rand(index &* 7919 &+ n &* 104729)
        let area = CGRect(x: bounds.width * 0.1, y: bounds.height * 0.2, width: bounds.width * 0.8, height: bounds.height * 0.4)
        let pts: [CGPoint] = (0..<n).map { k in
            var fx = n == 1 ? 0.5 : CGFloat(k) / CGFloat(n - 1)
            fx += (rand.next() - 0.5) * (0.6 / CGFloat(max(n, 2)))
            if rtl { fx = 1 - fx }
            return CGPoint(x: area.minX + area.width * min(max(fx, 0), 1), y: area.minY + area.height * rand.next())
        }
        let smallFont = lf(12.5 * fontScale, .semibold)
        let bigFont = lf(58 * fontScale, .heavy)

        for (k, w) in line.words.enumerated() {
            let p = pts[k]
            let begin = now + (w.start - song)
            let out = now + ((k + 1 < n ? line.words[k + 1].start : line.end + 0.6) - song)

            if k > 0 {
                let seg = CAShapeLayer()
                let path = CGMutablePath()
                path.move(to: pts[k - 1]); path.addLine(to: p)
                seg.path = path
                seg.strokeColor = NSColor.white.withAlphaComponent(0.55).cgColor
                seg.lineWidth = 1
                seg.lineCap = .round
                seg.shadowColor = NSColor.white.cgColor
                seg.shadowOpacity = 0.5
                seg.shadowRadius = 3
                seg.shadowOffset = .zero
                c.addSublayer(seg)
                let dur = min(0.34, max(w.start - line.words[k - 1].start, 0.1))
                if begin > now {
                    let a = CABasicAnimation(keyPath: "strokeEnd")
                    a.fromValue = 0; a.toValue = 1
                    a.duration = dur
                    a.beginTime = begin - dur * 0.5
                    a.fillMode = .backwards
                    seg.add(a, forKey: "draw")
                }
            }

            let dot = CALayer()
            dot.backgroundColor = NSColor.white.cgColor
            dot.bounds = CGRect(x: 0, y: 0, width: 5, height: 5)
            dot.cornerRadius = 2.5
            dot.position = p
            dot.shadowColor = NSColor.white.cgColor
            dot.shadowOpacity = 0.9
            dot.shadowRadius = 4
            dot.shadowOffset = .zero
            c.addSublayer(dot)
            if begin > now {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0.22; a.toValue = 0.22
                a.duration = 0.01
                a.beginTime = begin
                a.fillMode = .backwards
                dot.add(a, forKey: "wait")
            }

            // الكلمة صغيرة تحت نقطتها — تطلع بعد ما تنقال
            let sm = TextLayout.measure(w.text, smallFont)
            let small = text(w.text, font: smallFont, color: NSColor.white.withAlphaComponent(0.72))
            small.bounds = CGRect(x: 0, y: 0, width: ceil(sm.width) + 2, height: ceil(sm.height))
            small.position = CGPoint(x: p.x, y: p.y + 15 * fontScale)
            c.addSublayer(small)
            enter(small, at: out, now: now, from: CATransform3DIdentity, duration: 0.3)

            // حلقة ⊕ على الكلمة الحالية
            let ring = CAShapeLayer()
            let rp = CGMutablePath()
            rp.addEllipse(in: CGRect(x: -8, y: -8, width: 16, height: 16))
            rp.move(to: CGPoint(x: -4, y: 0)); rp.addLine(to: CGPoint(x: 4, y: 0))
            rp.move(to: CGPoint(x: 0, y: -4)); rp.addLine(to: CGPoint(x: 0, y: 4))
            ring.path = rp
            ring.strokeColor = accent.cgColor
            ring.fillColor = nil
            ring.lineWidth = 1.1
            ring.position = p
            c.addSublayer(ring)
            enter(ring, at: begin, now: now, from: CATransform3DMakeScale(0.2, 0.2, 1), duration: 0.3)
            leave(ring, at: out)

            // الكلمة كبيرة
            let bm = TextLayout.measure(w.text, bigFont)
            let big = text(w.text, font: bigFont, color: .white)
            big.bounds = CGRect(x: 0, y: 0, width: ceil(bm.width) + 2, height: ceil(bm.height))
            let bx = min(max(p.x + 10, bm.width / 2 + 8), bounds.width - bm.width / 2 - 8)
            big.position = CGPoint(x: bx, y: p.y + 46 * fontScale)
            big.shadowColor = NSColor.black.cgColor
            big.shadowOpacity = 0.4
            big.shadowRadius = 12
            big.shadowOffset = .zero
            c.addSublayer(big)
            enter(big, at: begin, now: now, from: CATransform3DMakeScale(0.7, 0.7, 1), duration: 0.28)
            leave(big, at: out, duration: 0.14)
        }
        return c
    }

    // MARK: - الإيقاع

    func groove(_ f: GrooveFrame) {
        guard window != nil, !Motion.screenReduced, !paused else { return }
        let k = CGFloat(0.4 + intensity * 0.6)
        // التوهج ورا السطر يقوى ويه صوت المغني
        if usesFlow, current.map({ $0 >= 0 }) == true, !gap {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.12)
            voiceGlow.shadowOpacity = min(f.vocal * 0.55 * Float(k), 0.6)
            CATransaction.commit()
        }
        if style == .beat {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.1)
            let s = 1 + CGFloat(f.bass) * 0.075 * k
            stage.transform = CATransform3DMakeScale(s, s, 1)
            CATransaction.commit()
            if f.beat {
                let j = CAKeyframeAnimation(keyPath: "transform.translation.y")
                j.values = [0, -9 * k, 2, 0]
                j.keyTimes = [0, 0.3, 0.75, 1]
                j.duration = 0.24
                stage.add(j, forKey: "jump")
            }
        } else if f.beat, f.bass > 0.45 {
            // السطر الحالي ينط نطة صغيرة ويه البيس
            let target: CALayer? = usesFlow ? current.flatMap { flowLines[$0]?.layer } : block
            guard let target else { return }
            let j = CAKeyframeAnimation(keyPath: "transform.translation.y")
            j.values = [0, -4 * k * fontScale, 1, 0]
            j.keyTimes = [0, 0.3, 0.7, 1]
            j.duration = 0.22
            j.isAdditive = true
            target.add(j, forKey: "bounce")
        }
    }

    func grooveEnded() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.4)
        stage.transform = CATransform3DIdentity
        voiceGlow.shadowOpacity = 0
        CATransaction.commit()
    }

    // MARK: - الماوس (تضغط سطر → الأغنية تروح له)

    private func line(at p: CGPoint) -> Int? {
        guard usesFlow else { return nil }
        return flowLines.first { $0.value.layer.frame.insetBy(dx: 0, dy: -flowGap / 2).contains(p) }?.key
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = line(at: p), !lines[i].words.isEmpty {
            if event.modifierFlags.contains(.option) { onAnchor(i) } else { onSeek(lines[i].time) }
            Haptics.play(.step)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let i = line(at: convert(event.locationInWindow, from: nil)), !lines[i].words.isEmpty {
            onShare(i)
        } else if let c = currentLine {
            onShare(c)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let h = line(at: convert(event.locationInWindow, from: nil))
        guard h != hover else { return }
        hover = h
        if usesFlow, current != nil { applyFlow(animated: true) }
        if h != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        guard hover != nil else { return }
        hover = nil
        if usesFlow, current != nil { applyFlow(animated: true) }
        NSCursor.arrow.set()
    }
}
