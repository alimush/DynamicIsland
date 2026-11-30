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
    /// الفاصل الموسيقي (لما المغني يسكت)
    private let interlude = InterludeLayer()
    private var interludeShown = false
    private var interludeKey = ""
    // الأنماط اللي تعرض سطر واحد (Kinetic / Constellation / Minimal)
    private var block: CALayer?
    /// المساحة اللي تنرسم بيها الكلمات (تصغر من تحت لما تكون الترجمة شغالة)
    private var area = CGRect.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(stage)
        fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fadeMask.locations = [0, 0.16, 0.8, 1]
        fadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1)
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
        stage.addSublayer(interlude)
        let rtlSong = lines.filter { !$0.text.isEmpty }.prefix(10).contains { TextLayout.isRTL($0.text) }
        let align = (style == .flow && !compact) ? (rtlSong ? 2 : 0) : 1
        interlude.build(unit: fontScale * (compact ? 0.75 : (usesFlow ? 1 : 1.25)), accent: accent, scale: scaleFactor, align: align)
        interlude.opacity = 0
        interludeShown = false
        interludeKey = ""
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
    private var translationFont: NSFont { .systemFont(ofSize: flowFont.pointSize * 0.47, weight: .medium) }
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
                let gapAbove = 9 * fontScale
                lay.trFrame = CGRect(x: x, y: size.height + gapAbove, width: w, height: h)
                lay.size.height += h + gapAbove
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
            // لون مختلف عن الكلمات (مايل للون الغلاف) حتى تبين إنها ترجمة
            let tint = (accent.blended(withFraction: 0.55, of: .white) ?? .white).withAlphaComponent(0.82)
            let tr = text(t, font: translationFont, color: tint)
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
        // الفاصل الموسيقي ياخذ مكان السطر الحالي: نفتحله مكان تحت السطر (أو فوق أول سطر) ونخليه بالنص
        let interH = interlude.size.height + flowGap * 1.1
        var interCenter = flowAnchor
        var delta: CGFloat = 0
        if gap {
            let raw: CGFloat = cur >= 0
                ? centerY(cur) + layouts[cur].size.height / 2 + interH / 2
                : centerY(0) - layouts[0].size.height / 2 - interH / 2
            delta = flowAnchor - raw
            interCenter = flowAnchor
        }
        func yFor(_ i: Int) -> CGFloat { centerY(i) + delta + (gap && cur >= 0 && i > cur ? interH : 0) }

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
            let y = yFor(i)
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

        // الفاصل الموسيقي
        let lay = layouts[scrollIdx]
        let iw = interlude.size.width
        let ix: CGFloat = flowCentered ? bounds.midX : (lay.rtl ? bounds.width - 6 - iw / 2 : 6 + iw / 2)
        updateInterlude(at: CGPoint(x: ix, y: interCenter), animated: animated)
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
        updateInterlude(at: CGPoint(x: bounds.midX, y: bounds.height * 0.46), animated: animated)
        guard showLine else { return }
        let now = layerNow(), song = clock()
        // الترجمة بشريط خاص تحت — والكلمات ترتب نفسها بالمساحة اللي فوقه (ما يتداخلن)
        var band: CALayer?
        area = bounds
        if let t = translation(cur) {
            let font = NSFont.systemFont(ofSize: (compact ? 16 : 19) * fontScale, weight: .semibold)
            let maxW = bounds.width * 0.86
            let oneLine = TextLayout.measure(t, font).width
            let tw = min(ceil(oneLine) + 4, maxW)
            let th = wrappedHeight(t, font: font, width: tw)
            let padX = 22 * fontScale, padY = 11 * fontScale
            let bw = tw + padX * 2, bh = th + padY * 2
            let card = CALayer()
            card.frame = CGRect(x: (bounds.width - bw) / 2, y: bounds.height - bh - 4, width: bw, height: bh)
            card.backgroundColor = NSColor.black.withAlphaComponent(0.3).cgColor
            card.borderColor = accent.withAlphaComponent(0.28).cgColor
            card.borderWidth = 1
            card.cornerRadius = min(bh / 2, 18 * fontScale)
            card.cornerCurve = .continuous
            let tl = text(t, font: font, color: NSColor.white.withAlphaComponent(0.9))
            tl.isWrapped = true
            tl.alignmentMode = .center
            tl.frame = CGRect(x: padX, y: padY, width: tw, height: th)
            card.addSublayer(tl)
            if !Motion.screenReduced {
                let o = CABasicAnimation(keyPath: "opacity")
                o.fromValue = 0; o.toValue = 1
                let r = CABasicAnimation(keyPath: "transform.translation.y")
                r.fromValue = 10 * fontScale; r.toValue = 0
                let g = CAAnimationGroup()
                g.animations = [o, r]
                g.duration = 0.45
                g.beginTime = now + 0.15
                g.fillMode = .backwards
                g.timingFunction = CAMediaTimingFunction(name: .easeOut)
                card.add(g, forKey: "in")
            }
            band = card
            area = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - bh - 18 * fontScale, bounds.height * 0.5))
        }
        let b: CALayer
        switch style {
        case .kinetic: b = buildKinetic(lines[cur], index: cur, now: now, song: song)
        case .constellation: b = buildConstellation(lines[cur], index: cur, now: now, song: song)
        default: b = buildMinimal(lines[cur], now: now, song: song)
        }
        b.frame = bounds
        if let band { b.addSublayer(band) }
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
        let blockW = min(area.width * 0.9, 660 * fontScale)
        let ref = lf(100, .black)
        var sizes: [CGFloat] = rows.map { r in
            let w = r.map { TextLayout.measure(texts[$0], ref).width }.reduce(0, +) + CGFloat(r.count - 1) * 26
            return min(max(100 * blockW / max(w, 1), 30 * fontScale), 132 * fontScale)
        }
        let leading: CGFloat = 0.96
        var total = sizes.reduce(0, +) * leading
        let maxH = area.height * 0.84
        if total > maxH { let k = maxH / total; sizes = sizes.map { $0 * k }; total = maxH }
        let biggest = sizes.max() ?? 0
        var y = (area.height - total) / 2 - area.height * 0.02
        // نوسّط البلوك على عرضه الفعلي (الصفوف ممكن تصغر لو المساحة قصيرة)
        let rowWidths: [CGFloat] = rows.enumerated().map { ri, r in
            let f = lf(sizes[ri], .black)
            return r.map { TextLayout.measure(texts[$0], f).width }.reduce(0, +) + sizes[ri] * 0.26 * CGFloat(r.count - 1)
        }
        let actualW = min(rowWidths.max() ?? blockW, area.width)
        let blockX = (area.width - actualW) / 2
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
        let cy = area.height * 0.42
        for (k, w) in line.words.enumerated() {
            let w100 = TextLayout.measure(w.text, ref).width
            let size = min(176 * fontScale, area.width * 0.92 * 100 / max(w100, 1), area.height * 0.5)
            let font = lf(size, .black)
            let m = TextLayout.measure(w.text, font)
            let t = text(w.text, font: font, color: .white)
            t.bounds = CGRect(x: 0, y: 0, width: ceil(m.width) + 2, height: ceil(m.height))
            t.position = CGPoint(x: area.midX, y: cy)
            t.shadowColor = accent.cgColor
            t.shadowOpacity = 0.55
            t.shadowRadius = 26
            t.shadowOffset = .zero
            c.addSublayer(t)
            let begin = now + (w.start - song)
            enter(t, at: begin, now: now, from: CATransform3DMakeScale(0.8, 0.8, 1), duration: 0.24)
            // آخر كلمة تبقى لين يجي السطر الجاي (البلوك كله يتبدل وقتها) — ما نخلي الشاشة فاضية
            if k + 1 < line.words.count { leave(t, at: now + (line.words[k + 1].start - song), duration: 0.12) }
        }
        let ctx = text(line.text, font: .systemFont(ofSize: 17 * fontScale, weight: .semibold), color: NSColor.white.withAlphaComponent(0.45))
        ctx.isWrapped = true
        ctx.alignmentMode = .center
        ctx.frame = CGRect(x: area.width * 0.08, y: cy + 112 * fontScale, width: area.width * 0.84, height: 60 * fontScale)
        c.addSublayer(ctx)
        return c
    }

    /// Constellation: كل كلمة نجمة، الخط يوصل بينهن ويه الغناء، والكلمة الحالية كبيرة
    private func buildConstellation(_ line: LyricLine, index: Int, now: CFTimeInterval, song: Double) -> CALayer {
        let c = CALayer()
        let rtl = TextLayout.isRTL(line.text)
        let n = line.words.count
        var rand = Rand(index &* 7919 &+ n &* 104729)
        let area = CGRect(x: area.width * 0.1, y: area.height * 0.2, width: area.width * 0.8, height: area.height * 0.4)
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
            let bx = min(max(p.x + 10, bm.width / 2 + 8), area.width - bm.width / 2 - 8)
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

    // MARK: - الفاصل الموسيقي

    /// يظهر/يختفي الفاصل، ويبدأ عدّه من جديد لما يتغير السطر أو تنضبط المزامنة
    private func updateInterlude(at p: CGPoint, animated: Bool) {
        let cur = current ?? -1
        let showIt = gap && !lines.isEmpty
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.5 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        interlude.position = p
        if showIt != interludeShown {
            interludeShown = showIt
            interlude.opacity = showIt ? 1 : 0
            interlude.transform = showIt ? CATransform3DIdentity : CATransform3DMakeScale(0.92, 0.92, 1)
        }
        CATransaction.commit()
        guard showIt else { interludeKey = ""; return }
        let key = "\(cur)|\(token)|\(sync?.media ?? 0)"
        guard key != interludeKey else { return }
        interludeKey = key
        let song = clock()
        let nextIdx = ((cur + 1)..<lines.count).first { !lines[$0].words.isEmpty }
        let title = cur < 0 ? "INTRO" : (nextIdx == nil ? "OUTRO" : "INSTRUMENTAL")
        let end = nextIdx.map { lines[$0].time }
        let start: Double = cur >= 0 ? min(lines[cur].words.isEmpty ? lines[cur].time : lines[cur].end, song) : 0
        let remaining = end.map { max($0 - song, 0) } ?? 0
        let p0 = end.map { (song - start) / max($0 - start, 0.1) } ?? 0
        let next = nextIdx.map { i -> String in
            let w = lines[i].words.prefix(6).map(\.text).joined(separator: " ")
            return lines[i].words.count > 6 ? w + "…" : w
        }
        interlude.start(title: title, next: next, progress: p0, remaining: remaining, now: layerNow())
    }

    // MARK: - الإيقاع

    func groove(_ f: GrooveFrame) {
        guard window != nil, !Motion.screenReduced, !paused else { return }
        if interludeShown { interlude.levels(f.bands, beat: f.beat) }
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
        if interlude.live { interlude.runIdle() }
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

// MARK: - الفاصل الموسيقي

/// لما المغني يسكت ويبقى اللحن: أعمدة تتحرك ويه الموسيقى الحقيقية + اسم المقطع (INTRO / INSTRUMENTAL / OUTRO)
/// + خط يتعبى لين يرجع الغناء + أول كلمات السطر الجاي قبل ٣ ثواني. كله Core Animation.
final class InterludeLayer: CALayer {
    static let barCount = 9
    private var bars: [CALayer] = []
    private let label = CATextLayer()
    private let track = CALayer()
    private let fill = CALayer()
    private let nextText = CATextLayer()
    private var unit: CGFloat = 1
    private(set) var live = false
    private var lastLevels = [CGFloat](repeating: 0, count: InterludeLayer.barCount)

    /// ٠ يسار، ١ وسط، ٢ يمين (ويه اتجاه الكلمات)
    private var align = 1
    var size: CGSize { CGSize(width: 440 * unit, height: 150 * unit) }

    override init() {
        super.init()
        for _ in 0..<Self.barCount {
            let b = CALayer()
            b.shadowOffset = .zero
            b.shadowRadius = 8
            b.shadowOpacity = 0.7
            addSublayer(b)
            bars.append(b)
        }
        for t in [label, nextText] {
            t.alignmentMode = .center
            t.truncationMode = .end
            t.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            addSublayer(t)
        }
        track.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        addSublayer(track)
        fill.anchorPoint = CGPoint(x: 0, y: 0.5)
        addSublayer(fill)
        opacity = 0
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// القياسات والألوان (مع كل إعادة بناء للكلمات)
    func build(unit u: CGFloat, accent: NSColor, scale: CGFloat, align: Int = 1) {
        unit = u
        self.align = align
        bounds = CGRect(origin: .zero, size: size)
        let barColor = (accent.blended(withFraction: 0.3, of: .white) ?? accent).cgColor
        let bw = 7 * u, gap = 9 * u, maxH = 60 * u
        let total = CGFloat(Self.barCount) * bw + CGFloat(Self.barCount - 1) * gap
        // بداية العناصر حسب المحاذاة
        func left(_ w: CGFloat) -> CGFloat { align == 0 ? 0 : (align == 2 ? size.width - w : (size.width - w) / 2) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, b) in bars.enumerated() {
            b.bounds = CGRect(x: 0, y: 0, width: bw, height: maxH)
            b.cornerRadius = bw / 2
            b.position = CGPoint(x: left(total) + bw / 2 + CGFloat(i) * (bw + gap), y: 36 * u)
            b.shadowRadius = 10 * u
            b.backgroundColor = barColor
            b.shadowColor = accent.cgColor
            if !live { b.transform = CATransform3DMakeScale(1, 0.18, 1) }
        }
        let mode: CATextLayerAlignmentMode = align == 0 ? .left : (align == 2 ? .right : .center)
        label.alignmentMode = mode
        nextText.alignmentMode = mode
        label.frame = CGRect(x: 0, y: 78 * u, width: size.width, height: 18 * u)
        label.contentsScale = scale
        let tw = 230 * u
        track.frame = CGRect(x: left(tw), y: 106 * u, width: tw, height: 4 * u)
        track.cornerRadius = 2 * u
        fill.bounds = CGRect(x: 0, y: 0, width: tw, height: 4 * u)
        fill.position = CGPoint(x: left(tw), y: 108 * u)
        fill.cornerRadius = 2 * u
        fill.backgroundColor = barColor
        fill.shadowColor = accent.cgColor
        fill.shadowOpacity = 0.8
        fill.shadowRadius = 4
        fill.shadowOffset = .zero
        nextText.frame = CGRect(x: 0, y: 120 * u, width: size.width, height: 26 * u)
        nextText.contentsScale = scale
        CATransaction.commit()
        if !live { runIdle() }
    }

    /// يبدأ فاصل جديد: الاسم، والسطر الجاي، والوقت اللي باقي لين يرجع الغناء
    func start(title: String, next: String?, progress p0: Double, remaining: Double, now: CFTimeInterval) {
        label.string = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13 * unit, weight: .bold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.62),
            .kern: 4 * unit,
        ])
        let hasEnd = remaining > 0.4
        track.isHidden = !hasEnd
        fill.isHidden = !hasEnd
        fill.removeAllAnimations()
        nextText.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.setValue(1, forKeyPath: "transform.scale.x")
        if let next, hasEnd {
            nextText.string = NSAttributedString(string: "Next  ·  " + next, attributes: [
                .font: NSFont.systemFont(ofSize: 17 * unit, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.75),
            ])
            nextText.opacity = 1
        } else {
            nextText.string = nil
            nextText.opacity = 0
        }
        CATransaction.commit()
        guard hasEnd else { return }
        // الخط يتعبى لين يرجع الغناء
        let grow = CABasicAnimation(keyPath: "transform.scale.x")
        grow.fromValue = max(min(p0, 1), 0.001)
        grow.toValue = 1
        grow.duration = remaining
        grow.beginTime = now
        grow.fillMode = .backwards
        fill.add(grow, forKey: "grow")
        // السطر الجاي يطلع آخر ٣ ثواني
        if next != nil, remaining > 3 {
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0
            appear.toValue = 1
            appear.duration = 0.6
            appear.beginTime = now + remaining - 3
            appear.fillMode = .backwards
            nextText.add(appear, forKey: "appear")
            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.fromValue = 8 * unit
            rise.toValue = 0
            rise.duration = 0.6
            rise.beginTime = now + remaining - 3
            rise.fillMode = .backwards
            rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
            nextText.add(rise, forKey: "rise")
        }
    }

    /// الأعمدة ويه الموسيقى الحقيقية (البيس بالنص، والحدة بالأطراف)
    func levels(_ bands: [Float], beat: Bool) {
        guard !bands.isEmpty else { return }
        if !live {
            live = true
            bars.forEach { $0.removeAnimation(forKey: "idle") }
        }
        let n = Self.barCount
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.09)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (i, b) in bars.enumerated() {
            let center = Double(n - 1) / 2
            let pos = abs(Double(i) - center) / max(center, 1) * Double(bands.count - 1)
            let lo = Int(pos), hi = min(lo + 1, bands.count - 1)
            let v = CGFloat(bands[lo] + (bands[hi] - bands[lo]) * Float(pos - Double(lo)))
            let h = 0.14 + 0.86 * min(max(v, 0), 1)
            guard abs(h - lastLevels[i]) > 0.02 else { continue }
            lastLevels[i] = h
            b.transform = CATransform3DMakeScale(1, h, 1)
        }
        CATransaction.commit()
        if beat {
            // الضربة: الأعمدة تلمع لحظة
            for b in bars {
                let g = CAKeyframeAnimation(keyPath: "shadowOpacity")
                g.values = [0.7, 1, 0.7]
                g.duration = 0.25
                b.add(g, forKey: "beat")
            }
        }
    }

    /// بدون صوت حقيقي: موجة ناعمة تمشي على الأعمدة
    func runIdle() {
        live = false
        for (i, b) in bars.enumerated() {
            b.removeAnimation(forKey: "idle")
            let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
            a.values = [0.2, 0.75, 0.35, 0.9, 0.2]
            a.keyTimes = [0, 0.25, 0.5, 0.75, 1]
            a.duration = 1.9
            a.repeatCount = .infinity
            a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
            a.timeOffset = Double(i) * 0.16
            b.add(a, forKey: "idle")
            lastLevels[i] = 0
        }
    }
}
