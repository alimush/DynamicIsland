import AppKit
import SwiftUI

// MARK: - النشاط المباشر (موسيقى / شاحن)

struct ActivityContent: View {
    let activity: LiveActivity
    let notchWidth: CGFloat
    @ObservedObject var music: NowPlayingMonitor

    var body: some View {
        NotchSplit(notchWidth: notchWidth, leading: { leading }, trailing: { trailing })
    }

    @ViewBuilder private var leading: some View {
        switch activity {
        case let .power(plugged, _):
            Image(systemName: plugged ? "bolt.fill" : "powerplug.portrait.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(plugged ? .green : Theme.textPrimary.opacity(0.85))
                .symbolEffect(.bounce, value: plugged)
        case .music:
            // مكان صورة الأغنية — الصورة نفسها ترسمها الجزيرة وتطيّرها للكرت لما تنفتح
            Color.clear.frame(width: 22, height: 22).artworkSlot("activity")
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var trailing: some View {
        switch activity {
        case let .power(plugged, level):
            HStack(spacing: 6) {
                Text("\(level)%").font(.islandDigits(13))
                BatteryIcon(level: level, charging: plugged)
                    .frame(width: 24, height: 11)
            }
            .foregroundStyle(plugged ? .green : Theme.textPrimary)
        case .music:
            EqualizerBars(playing: music.isPlaying, color: music.artLight, bars: 6)
                .frame(width: 24, height: 14)
        default:
            EmptyView()
        }
    }
}

/// موجات الصوت — تتحرك ويه إيقاع الأغنية الحقيقي (AudioPulse)، وإذا ما فيه أرقام حقيقية
/// تتحرك حركة طبيعية. كلها Core Animation (يرسمها النظام بدون ما تصرف معالج التطبيق).
struct EqualizerBars: View {
    let playing: Bool
    let color: Color
    var bars = 5

    var body: some View {
        Group {
            if Snapshotter.active {
                Canvas { g, size in
                    let base: [CGFloat] = [0.5, 0.9, 0.4, 0.75, 0.6, 0.85, 0.45]
                    let gap: CGFloat = 2
                    let w = (size.width - gap * CGFloat(bars - 1)) / CGFloat(bars)
                    for i in 0..<bars {
                        let h = base[i % base.count]
                        let r = CGRect(x: CGFloat(i) * (w + gap), y: size.height * (1 - h) / 2, width: w, height: size.height * h)
                        g.fill(Path(roundedRect: r, cornerRadius: w / 2), with: .color(color))
                    }
                }
            } else {
                EqualizerLayerView(playing: playing, color: NSColor(color), bars: bars)
            }
        }
        .opacity(playing ? 1 : 0.55)
        .animation(Motion.fade, value: playing)
    }
}

private struct EqualizerLayerView: NSViewRepresentable {
    let playing: Bool
    let color: NSColor
    let bars: Int

    func makeNSView(context: Context) -> EqualizerNSView { EqualizerNSView(bars: bars) }

    func updateNSView(_ v: EqualizerNSView, context: Context) {
        v.update(playing: playing, color: color)
    }
}

final class EqualizerNSView: NSView, PulseReceiver {
    private var bars: [CALayer] = []
    private var isPlaying: Bool?
    private var live = false
    private var color: NSColor = .white
    /// (مدة الحركة، أقل ارتفاع، أعلى ارتفاع) لكل عمود — مختلفة حتى تبين طبيعية
    private static let specs: [(Double, CGFloat, CGFloat)] = [
        (0.42, 0.25, 0.85), (0.33, 0.35, 1.0), (0.51, 0.2, 0.7), (0.37, 0.3, 0.95), (0.46, 0.25, 0.8),
        (0.39, 0.3, 0.9), (0.48, 0.22, 0.75),
    ]

    init(bars count: Int) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        for _ in 0..<count {
            let l = CALayer()
            l.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer?.addSublayer(l)
            bars.append(l)
        }
        AudioPulse.shared.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let n = CGFloat(bars.count), gap: CGFloat = 2
        let w = (bounds.width - gap * (n - 1)) / n
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, l) in bars.enumerated() {
            l.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height)
            l.position = CGPoint(x: CGFloat(i) * (w + gap) + w / 2, y: bounds.midY)
            l.cornerRadius = w / 2
        }
        CATransaction.commit()
    }

    func update(playing: Bool, color: NSColor) {
        self.color = color
        applyColors(boost: 0)
        guard playing != isPlaying else { return }
        isPlaying = playing
        if !live { runIdle() }
    }

    private func applyColors(boost: CGFloat) {
        let c = boost > 0 ? (color.blended(withFraction: boost, of: .white) ?? color) : color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.forEach { $0.backgroundColor = c.cgColor }
        CATransaction.commit()
    }

    /// الحركة العادية (بدون أرقام حقيقية)
    private func runIdle() {
        let playing = isPlaying ?? false
        for (i, l) in bars.enumerated() {
            let (dur, lo, hi) = Self.specs[i % Self.specs.count]
            l.removeAnimation(forKey: "eq")
            if playing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
                a.values = [lo, hi, lo + (hi - lo) * 0.4, hi * 0.9, lo]
                a.keyTimes = [0, 0.3, 0.5, 0.75, 1]
                a.duration = dur * 2.4
                a.repeatCount = .infinity
                a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
                a.beginTime = CACurrentMediaTime() + Double(i) * 0.07
                l.add(a, forKey: "eq")
                l.transform = CATransform3DMakeScale(1, lo, 1)
            } else {
                l.transform = CATransform3DMakeScale(1, 0.22, 1)
            }
        }
    }

    // MARK: - الإيقاع الحقيقي

    func pulse(bands: [Float], bass: Float, beat: Bool) {
        guard isPlaying == true, window != nil else { return }
        if !live {
            live = true
            bars.forEach { $0.removeAnimation(forKey: "eq") }
        }
        let n = bars.count
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.09)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (i, l) in bars.enumerated() {
            // نوزّع النطاقات على الأعمدة: البيس بالنص والحدة بالأطراف (شكل متناظر حلو)
            let center = Double(n - 1) / 2
            let dist = abs(Double(i) - center) / max(center, 1)          // ٠ بالنص، ١ بالأطراف
            let pos = dist * Double(bands.count - 1)
            let lo = Int(pos), hi = min(lo + 1, bands.count - 1)
            let v = bands[lo] + (bands[hi] - bands[lo]) * Float(pos - Double(lo))
            let h = 0.2 + 0.8 * CGFloat(min(max(v, 0), 1))
            l.transform = CATransform3DMakeScale(1, h, 1)
        }
        CATransaction.commit()
        // مع الضربة الأعمدة تلمع لحظة
        if beat { applyColors(boost: 0.45); DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self.applyColors(boost: 0) } }
    }

    func pulseEnded() {
        guard live else { return }
        live = false
        runIdle()
    }
}

/// توهج تحت الجزيرة بلون الأغنية — ينبض ويه البيس (Core Animation).
struct BeatGlow: View {
    let color: Color
    var strong = false

    var body: some View {
        if Snapshotter.active {
            Ellipse().fill(RadialGradient(colors: [color.opacity(0.55), .clear], center: .center, startRadius: 0, endRadius: 120))
        } else {
            BeatGlowLayer(color: NSColor(color), strong: strong)
        }
    }
}

private struct BeatGlowLayer: NSViewRepresentable {
    let color: NSColor
    let strong: Bool
    func makeNSView(context: Context) -> BeatGlowNSView { BeatGlowNSView() }
    func updateNSView(_ v: BeatGlowNSView, context: Context) { v.update(color: color, strong: strong) }
}

final class BeatGlowNSView: NSView, PulseReceiver {
    private let glow = CAGradientLayer()
    private var base: Float = 0.6

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        glow.opacity = base
        layer?.addSublayer(glow)
        AudioPulse.shared.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.frame = bounds
        CATransaction.commit()
    }

    func update(color: NSColor, strong: Bool) {
        base = strong ? 0.8 : 0.6
        let c = color.usingColorSpace(.deviceRGB) ?? color
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.5)
        glow.colors = [c.withAlphaComponent(0.7).cgColor, c.withAlphaComponent(0.25).cgColor, c.withAlphaComponent(0).cgColor]
        glow.locations = [0, 0.45, 1]
        if !AudioPulse.shared.isLive { glow.opacity = base }
        CATransaction.commit()
    }

    func pulse(bands: [Float], bass: Float, beat: Bool) {
        guard window != nil else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(beat ? 0.05 : 0.12)
        glow.opacity = min(0.25 + bass * 0.75 + (beat ? 0.15 : 0), 1)
        let s = 0.85 + CGFloat(bass) * 0.3 + (beat ? 0.06 : 0)
        glow.transform = CATransform3DMakeScale(s, 0.7 + CGFloat(bass) * 0.6, 1)
        CATransaction.commit()
    }

    func pulseEnded() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.6)
        glow.opacity = base
        glow.transform = CATransform3DIdentity
        CATransaction.commit()
    }
}

// MARK: - الشحن

/// توصيل/فصل الشاحن: برق أخضر ينبض، بطارية تتعبى، وخط ضوء يمشي على حافة الجزيرة
struct ChargingActivity: View {
    let plugged: Bool
    let level: Int
    let notchWidth: CGFloat
    @State private var appeared = false
    @State private var fill: Double

    init(plugged: Bool, level: Int, notchWidth: CGFloat) {
        self.plugged = plugged
        self.level = level
        self.notchWidth = notchWidth
        // البطارية تبدأ أقل شوي وتتعبى لنسبتها (وقت التوصيل)
        _fill = State(initialValue: Snapshotter.active || !plugged ? Double(level) : Double(max(level - 18, 2)))
    }

    private var tint: Color { plugged ? .green : (level <= 20 ? .red : Theme.textPrimary) }

    var body: some View {
        NotchSplit(notchWidth: notchWidth, leading: {
            HStack(spacing: 7) {
                if plugged {
                    ChargingBolt()
                } else {
                    Image(systemName: "powerplug.portrait.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .symbolEffect(.bounce, value: appeared)
                        .frame(width: 18, height: 18)
                }
                Text(plugged ? "Charging" : "On Battery")
                    .font(.islandLabel)
                    .foregroundStyle(plugged ? Color.green : Theme.textSecondary)
                    .lineLimit(1)
            }
        }, trailing: {
            HStack(spacing: 6) {
                Text("\(Int(fill.rounded()))%")
                    .font(.islandDigits(13))
                    .foregroundStyle(tint)
                    .contentTransition(.numericText(value: fill))
                BatteryIcon(level: Int(fill.rounded()), charging: plugged)
                    .frame(width: 25, height: 12)
                    .shadow(color: plugged ? .green.opacity(0.6) : .clear, radius: 4)
            }
        })
        // خط ضوء أخضر يمشي على الحافة السفلية (وقت التوصيل بس)
        .overlay(alignment: .bottom) {
            if plugged { ChargeSweep().allowsHitTesting(false) }
        }
        .onAppear {
            appeared = true
            guard plugged, !Snapshotter.active else { return }
            withAnimation(.easeOut(duration: 1.1).delay(0.2)) { fill = Double(level) }
        }
    }
}

/// برق أخضر داخل دائرة، مع حلقة تتوسع وتختفي
struct ChargingBolt: View {
    @State private var ring = false
    @State private var pop = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.green.opacity(0.7), lineWidth: 1.5)
                .scaleEffect(ring ? 2.2 : 1)
                .opacity(ring ? 0 : 0.9)
            Circle().fill(Color.green)
                .shadow(color: .green.opacity(0.8), radius: 6)
            Image(systemName: "bolt.fill")
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(.black.opacity(0.8))
                .symbolEffect(.bounce, options: .speed(1.2), value: pop)
        }
        .frame(width: 18, height: 18)
        .onAppear {
            pop += 1
            guard !Motion.reduced, !Snapshotter.active else { return }
            withAnimation(.easeOut(duration: 1.1).repeatCount(2, autoreverses: false)) { ring = true }
        }
    }
}

/// خط ضوء يمشي من اليسار لليمين على حافة الجزيرة
struct ChargeSweep: View {
    var color: Color = .green
    var delay: Double = 0.15
    @State private var x: CGFloat = -0.4

    var body: some View {
        GeometryReader { g in
            Capsule()
                .fill(LinearGradient(colors: [.clear, color.opacity(0.9), .white.opacity(0.9), color.opacity(0.9), .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: g.size.width * 0.45, height: 2)
                .blur(radius: 0.6)
                .shadow(color: color, radius: 4)
                .offset(x: g.size.width * x)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: 6)
        .opacity(Snapshotter.active ? 0 : 1)
        .onAppear {
            guard !Motion.reduced else { return }
            withAnimation(.easeInOut(duration: 1.2).delay(delay)) { x = 1.0 }
        }
    }
}

// MARK: - شريط الصوت والسطوع

struct LevelHUD: View {
    let activity: LiveActivity
    @ObservedObject var volume: VolumeMonitor
    @ObservedObject var brightness: BrightnessMonitor
    @ObservedObject var keyboard: KeyboardBacklight
    @ObservedObject var vm: IslandViewModel

    /// عدد القطع = عدد درجات أزرار الكيبورد
    static let segments = 16

    @State private var pulse = 0        // يزيد مع كل خطوة
    @State private var edgeIndex = -1   // القطعة اللي تغيّرت آخر شي

    private var isVolume: Bool { activity == .volume }
    private var muted: Bool { isVolume && volume.isMuted }
    private var isKeyboard: Bool { activity == .keyboard }
    private var value: Double {
        if isKeyboard { return Double(keyboard.level) }
        return isVolume ? (volume.isMuted ? 0 : Double(volume.volume)) : Double(brightness.brightness)
    }
    private var percent: Int { Int((value * 100).rounded()) }
    /// الصوت أبيض، والسطوع أبيض دافي
    private var tint: Color { isVolume ? Theme.textPrimary : (isKeyboard ? Theme.keyboard : Theme.warm) }
    private var label: String { isVolume ? "Volume" : (isKeyboard ? "Keyboard" : "Brightness") }

    var body: some View {
        let bumpDirection = vm.edgeBumpDirection
        VStack(spacing: 0) {
            // الصف العلوي جنب النوتش: الاسم يسار والنسبة يمين
            HStack {
                Text(label)
                    .font(.islandLabel)
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.opacity)
                Spacer(minLength: vm.notchSize.width)
                Group {
                    if muted {
                        Text("Muted")
                    } else {
                        Text("\(percent)%")
                            .contentTransition(.numericText(value: value))
                    }
                }
                .font(.islandDigits(12, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .animation(Motion.micro, value: percent)
            }
            .padding(.horizontal, 18)
            .frame(height: vm.notchSize.height)

            // الأيقونة + الشريط المقسّم
            HStack(spacing: Theme.Space.m) {
                icon
                SegmentedBar(value: value, segments: Self.segments, tint: tint, dimmed: muted,
                             edgeIndex: edgeIndex, pulse: pulse)
                    .frame(height: 8)
            }
            .padding(.horizontal, Theme.Space.xl)
            .frame(maxHeight: .infinity)
            .padding(.bottom, Theme.Space.xs)
            // ارتداد ناعم لما توصل الحد (٠٪ أو ١٠٠٪)
            .keyframeAnimator(initialValue: CGFloat(0), trigger: vm.edgeBump) { view, x in
                view.offset(x: x * bumpDirection)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(4, duration: 0.08)
                    SpringKeyframe(0, duration: 0.45, spring: .snappy)
                }
            }
        }
        .onChange(of: value) { old, new in
            // نعرف أي قطعة تغيّرت حتى نسوي لها "نبضة"
            let n = Double(Self.segments)
            let changed = new > old ? (new * n).rounded(.up) : (old * n).rounded(.up)
            edgeIndex = max(0, Int(changed) - 1)
            pulse += 1
        }
        .animation(Motion.fade, value: activity)
    }

    @ViewBuilder private var icon: some View {
        Group {
            if isVolume {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: value)
            } else if isKeyboard {
                Image(systemName: value > 0.01 ? "light.max" : "light.min")
                    .opacity(0.55 + 0.45 * value)
            } else {
                Image(systemName: "sun.max.fill")
                    .scaleEffect(0.82 + 0.25 * value)
                    .rotationEffect(.degrees(value * 90))
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(muted ? Theme.textSecondary : tint)
        .contentTransition(.symbolEffect(.replace))
        .symbolEffect(.bounce, options: .speed(1.8), value: pulse)
        .animation(Motion.micro, value: value)
        .frame(width: 26, height: 22)
    }
}

/// شريط مقسّم لقطع — كل قطعة تتعبى بنعومة (موجة)، واللي تتغير تسوي نبضة ويتبعها التوهج.
struct SegmentedBar: View {
    let value: Double
    let segments: Int
    let tint: Color
    let dimmed: Bool
    let edgeIndex: Int
    let pulse: Int

    var body: some View {
        // آخر قطعة معبّاة — التوهج القوي عليها
        let lead = dimmed ? -1 : Int((value * Double(segments)).rounded(.up)) - 1
        HStack(spacing: 3) {
            ForEach(0..<segments, id: \.self) { i in
                let fill = dimmed ? 0 : min(max(value * Double(segments) - Double(i), 0), 1)
                LevelSegment(fill: fill, tint: tint, isEdge: i == edgeIndex, isLead: i == lead, pulse: pulse)
                    .animation(Motion.micro.delay(Double(i) * 0.008), value: fill)
                    .animation(Motion.micro, value: lead)
            }
        }
    }
}

struct LevelSegment: View {
    let fill: Double
    let tint: Color
    let isEdge: Bool
    let isLead: Bool
    let pulse: Int

    var body: some View {
        let edge = isEdge
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Theme.track)
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(tint)
                    .frame(width: g.size.width * fill)
                    .shadow(color: tint.opacity(fill > 0 ? (isLead ? 0.95 : 0.4) : 0), radius: isLead ? 5 : 2.5)
            }
        }
        .keyframeAnimator(initialValue: CGFloat(1), trigger: pulse) { view, s in
            view.scaleEffect(x: edge ? 1 + (s - 1) * 0.25 : 1, y: edge ? s : 1)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(1.7, duration: 0.08)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy)
            }
        }
    }
}

// MARK: - تنبيه الموعد

struct EventActivity: View {
    let event: UpcomingEvent
    let minutesLeft: Int
    let notchWidth: CGFloat
    let hovering: Bool
    @State private var appeared = false

    var body: some View {
        NotchSplit(notchWidth: notchWidth, leading: {
            HStack(spacing: 7) {
                Image(systemName: event.meetingURL == nil ? "calendar" : "video.fill")
                    .font(.islandLabel)
                    .foregroundStyle(event.color)
                    .symbolEffect(.bounce, value: appeared)
                Text(event.title)
                    .font(.islandLabel)
                    .foregroundStyle(Theme.textPrimary.opacity(0.9))
                    .lineLimit(1)
            }
        }, trailing: {
            HStack(spacing: 6) {
                Text(minutesLeft == 0 ? "Now" : "in \(minutesLeft) min")
                    .font(.islandDigits(12, weight: .bold))
                    .foregroundStyle(event.color)
                if event.meetingURL != nil {
                    Text(hovering ? "Join →" : "Meeting")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7).padding(.vertical, 2.5)
                        .background(Capsule().fill(event.color))
                        .scaleEffect(hovering ? 1.06 : 1)
                        .animation(Motion.micro, value: hovering)
                }
            }
        })
        .onAppear { appeared = true }
    }
}

// MARK: - السماعات

struct HeadphonesActivity: View {
    let battery: HeadphoneBattery
    let notchWidth: CGFloat
    @State private var appeared = false

    private var connected: Bool { !battery.disconnected }

    var body: some View {
        NotchSplit(notchWidth: notchWidth, leading: {
            // يسار: أيقونة السماعة (تنبثق من النوتش وترتد) + الاسم صغير
            HStack(spacing: 7) {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: battery.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(connected ? Theme.textPrimary : Theme.textTertiary)
                        .shadow(color: .white.opacity(connected ? 0.35 : 0), radius: 4)
                        .symbolEffect(.bounce, options: .speed(0.9), value: appeared)
                    if !connected {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.white, Color(white: 0.35))
                            .offset(x: 3, y: 2)
                    }
                }
                .frame(width: 24, height: 20)
                Text(connected ? battery.name : "Disconnected")
                    .font(.islandCaption)
                    .foregroundStyle(connected ? Theme.textSecondary : Theme.textTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }, trailing: {
            // يمين: حلقة البطارية تتعبى والرقم يعد (أو مؤشر وقت ما البطارية لسه ما وصلت)
            Group {
                if connected, let level = battery.buds ?? battery.caseLevel {
                    MiniRing(level: level, symbol: nil, delay: 0.05)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if connected {
                    ProgressView().controlSize(.mini).tint(.white).transition(.opacity)
                } else {
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .animation(Motion.content, value: battery.buds)
        })
        .onAppear { appeared = true }
    }
}

/// حلقة صغيرة جنب النوتش: تتعبى بنعومة والنسبة تعد من صفر
struct MiniRing: View {
    let level: Int
    let symbol: String?
    var delay: Double = 0
    @State private var shown: Double

    init(level: Int, symbol: String?, delay: Double = 0) {
        self.level = level
        self.symbol = symbol
        self.delay = delay
        _shown = State(initialValue: Snapshotter.active ? Double(level) : 0)
    }

    private var tint: Color { level <= 20 ? .red : (level <= 40 ? .orange : .green) }

    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                Circle().stroke(tint.opacity(0.22), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: shown / 100)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: tint.opacity(0.6), radius: 2)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: 17, height: 17)
            Text("\(Int(shown.rounded()))%")
                .font(.islandDigits(12))
                .foregroundStyle(symbol == nil ? Theme.textPrimary : Theme.textSecondary)
                .contentTransition(.numericText(value: shown))
        }
        .onAppear {
            guard !Snapshotter.active else { shown = Double(level); return }
            withAnimation(.spring(response: 0.9, dampingFraction: 0.85).delay(delay)) { shown = Double(level) }
        }
    }
}

/// حلقة بطارية كبيرة: تتعبى بنعومة والرقم يعد من صفر (مثل الآيفون)
struct BatteryRingLarge: View {
    let level: Int
    let symbol: String
    var label: String? = nil
    var delay: Double = 0
    @State private var shown: Double = 0

    private var tint: Color { level <= 20 ? .red : (level <= 40 ? .orange : .green) }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle().stroke(tint.opacity(0.2), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: shown / 100)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: tint.opacity(0.6), radius: 3)
                Text("\(Int(shown.rounded()))")
                    .font(.islandDigits(12, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText(value: shown))
            }
            .frame(width: 38, height: 38)
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 8, weight: .semibold))
                if let label { Text(label).font(.system(size: 9.5, weight: .medium)) }
            }
            .foregroundStyle(Theme.textTertiary)
            .frame(height: 11)
        }
        .onAppear {
            guard !Snapshotter.active else { shown = Double(level); return }
            withAnimation(.spring(response: 0.9, dampingFraction: 0.85).delay(delay)) { shown = Double(level) }
        }
    }
}

// MARK: - تنبيه عام (بطارية / مؤقت…)

struct AlertContent: View {
    let alert: IslandAlert
    let notchWidth: CGFloat
    @State private var bounce = 0

    var body: some View {
        NotchSplit(notchWidth: notchWidth, leading: {
            HStack(spacing: 7) {
                Image(systemName: alert.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(alert.tint)
                    .symbolEffect(.bounce, value: bounce)
                    // التحذيرات الحمرا تنبض
                    .symbolEffect(.pulse, options: .repeating, isActive: alert.tint == .red && !Snapshotter.active)
                if let l = alert.leading {
                    Text(l)
                        .font(.islandLabel)
                        .foregroundStyle(Theme.textPrimary.opacity(0.9))
                        .lineLimit(1)
                }
            }
        }, trailing: {
            Text(alert.trailing)
                .font(.islandDigits(13))
                .foregroundStyle(alert.tint)
                .lineLimit(1)
        })
        .onAppear { bounce += 1 }
    }
}

// MARK: - علامة التسجيل

/// نقطة تسجيل تنبض (حمرا للشاشة، برتقالية للمايك)
struct RecordDot: View {
    let kind: RecordingKind
    var size: CGFloat = 10

    var body: some View {
        let tint: NSColor = kind == .screen ? .systemRed : .systemOrange
        ZStack {
            // هالة تتوسع وتختفي (Core Animation — الباقي ينرسم مرة وحدة)
            PulseHalo(color: tint.withAlphaComponent(0.35), duration: 1.2, maxScale: 2.1)
            Circle()
                .fill(Color(nsColor: tint))
                .shadow(color: Color(nsColor: tint).opacity(0.8), radius: 3)
            if kind == .mic {
                Image(systemName: "mic.fill")
                    .font(.system(size: size * 0.55, weight: .bold))
                    .foregroundStyle(.black.opacity(0.75))
            }
        }
        .frame(width: size, height: size)
    }
}

/// هالة تتوسع وتختفي وتتكرر — بـ Core Animation حتى ما تعيد رسم اللي حواليها كل فريم
struct PulseHalo: View {
    let color: NSColor
    let duration: Double
    let maxScale: CGFloat

    var body: some View {
        if Snapshotter.active || Motion.reduced {
            Circle().fill(Color(nsColor: color))
        } else {
            PulseHaloRep(color: color, duration: duration, maxScale: maxScale).allowsHitTesting(false)
        }
    }
}

private struct PulseHaloRep: NSViewRepresentable {
    let color: NSColor
    let duration: Double
    let maxScale: CGFloat
    func makeNSView(context: Context) -> PulseHaloNSView { PulseHaloNSView() }
    func updateNSView(_ v: PulseHaloNSView, context: Context) { v.configure(color: color, duration: duration, maxScale: maxScale) }
}

final class PulseHaloNSView: NSView {
    private let ring = CALayer()
    private var config: (Double, CGFloat)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(color: NSColor, duration: Double, maxScale: CGFloat) {
        ring.backgroundColor = color.cgColor
        if config?.0 != duration || config?.1 != maxScale {
            config = (duration, maxScale)
            animate()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = bounds
        ring.cornerRadius = min(bounds.width, bounds.height) / 2
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, ring.animation(forKey: "pulse") == nil { animate() }
    }

    private func animate() {
        guard let (duration, maxScale) = config else { return }
        ring.removeAnimation(forKey: "pulse")
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 1
        grow.toValue = maxScale
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [grow, fade]
        g.duration = duration
        g.repeatCount = .infinity
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(g, forKey: "pulse")
    }
}

/// جنب النوتش وهي مسكّرة: النقطة يسار، ووقت التسجيل يمين
struct RecordingActivity: View {
    let kind: RecordingKind
    @ObservedObject var recorder: RecordingMonitor
    let notchWidth: CGFloat
    @ObservedObject var vm: IslandViewModel

    var body: some View {
        let call = kind == .mic ? recorder.micApp.flatMap { $0.isCall ? $0 : nil } : nil
        // وقت الهوفر: الوقت يتحول لزر إيقاف التسجيل / إنهاء المكالمة
        let showStop = (kind == .screen && (vm.isHovering || vm.stoppingRecording))
            || (call != nil && (vm.isHovering || vm.endingCall))
        let since = (kind == .screen ? recorder.screenSince : recorder.micSince) ?? Date()
        let tint: Color = kind == .screen ? .red : (call != nil ? .green : .orange)
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            NotchSplit(notchWidth: notchWidth, leading: {
                HStack(spacing: 6) {
                    if let call {
                        // مكالمة: سماعة خضرا تنبض + أيقونة التطبيق
                        CallBadge(app: call)
                    } else {
                        RecordDot(kind: kind, size: kind == .mic ? 14 : 10)
                    }
                    if kind == .screen {
                        Text("REC")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(tint)
                    }
                }
            }, trailing: {
                ZStack {
                    if showStop, call != nil {
                        EndCallButton(ending: vm.endingCall) { vm.endCall() }
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else if showStop {
                        StopRecordingButton(stopping: vm.stoppingRecording) { vm.stopRecording() }
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else {
                        Text(RecordingMonitor.format(since: since, at: ctx.date))
                            .font(.islandDigits(13))
                            .foregroundStyle(tint)
                            .contentTransition(.numericText())
                            .animation(Motion.micro, value: Int(ctx.date.timeIntervalSince(since)))
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                }
                .animation(Motion.bounce, value: showStop)
            })
        }
        .contentShape(Rectangle())
        // الضغط على أي مكان غير زر الإيقاف يفتح الجزيرة
        .onTapGesture { vm.open() }
    }
}

/// شارة المكالمة: سماعة خضرا تنبض وجنبها أيقونة التطبيق
struct CallBadge: View {
    let app: MicApp

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                PulseHalo(color: NSColor.systemGreen.withAlphaComponent(0.3), duration: 1.4, maxScale: 1.9)
                Circle().fill(Color.green)
                Image(systemName: "phone.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.black.opacity(0.8))
            }
            .frame(width: 16, height: 16)
            if let icon = app.icon {
                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
            }
        }
    }
}

/// زر إنهاء المكالمة: سماعة حمرا
struct EndCallButton: View {
    let ending: Bool
    var compact = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if ending {
                    ProgressView().controlSize(.mini).tint(.white)
                } else {
                    Image(systemName: "phone.down.fill").font(.system(size: compact ? 9 : 10, weight: .bold))
                }
                if !compact { Text("End").font(.system(size: 11, weight: .bold)) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 7 : 10)
            .frame(height: compact ? 18 : 22)
            .background(Capsule().fill(Color.red.opacity(hovering ? 1 : 0.85)))
            .shadow(color: .red.opacity(0.5), radius: hovering ? 6 : 3)
        }
        .buttonStyle(PressScale())
        .disabled(ending)
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
        .help("End call")
    }
}

/// زر إيقاف التسجيل: ■ أحمر
struct StopRecordingButton: View {
    let stopping: Bool
    var compact = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if stopping {
                    ProgressView().controlSize(.mini).tint(.white)
                } else {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(.white)
                        .frame(width: 8, height: 8)
                }
                if !compact {
                    Text("Stop").font(.system(size: 11, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 6 : 10)
            .frame(height: compact ? 18 : 22)
            .background(Capsule().fill(Color.red.opacity(hovering ? 1 : 0.85)))
            .shadow(color: .red.opacity(0.5), radius: hovering ? 6 : 3)
        }
        .buttonStyle(PressScale())
        .disabled(stopping)
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
        .help("Stop screen recording")
    }
}

/// شارة صغيرة بالجزيرة المفتوحة: ● تسجيل 0:42
struct RecordingChip: View {
    let kind: RecordingKind
    let since: Date
    @ObservedObject var vm: IslandViewModel
    var call: MicApp? = nil

    var body: some View {
        let tint: Color = kind == .screen ? .red : (call != nil ? .green : .orange)
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 6) {
                if let call { CallBadge(app: call) } else { RecordDot(kind: kind, size: kind == .mic ? 12 : 8) }
                Text(kind == .screen ? "Recording" : (call.map { "\($0.name) call" } ?? "Mic in use"))
                    .font(.islandCaption)
                    .foregroundStyle(Theme.textPrimary.opacity(0.85))
                Text(RecordingMonitor.format(since: since, at: ctx.date))
                    .font(.islandDigits(11))
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                if kind == .screen {
                    StopRecordingButton(stopping: vm.stoppingRecording, compact: true) { vm.stopRecording() }
                } else if call != nil {
                    EndCallButton(ending: vm.endingCall, compact: true) { vm.endCall() }
                }
            }
            .padding(.leading, 9).padding(.trailing, kind == .screen || call != nil ? 3 : 9).padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.16)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.3), lineWidth: 0.5))
        }
    }
}

// MARK: - المؤقت جنب النوتش

struct TimerActivity: View {
    @ObservedObject var timer: TimerStore
    let notchWidth: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let countdown = timer.kind == .countdown
            let remaining = timer.remaining(at: ctx.date)
            let urgent = countdown && timer.isRunning && remaining <= 10
            let tint: Color = urgent ? .red : Theme.timer
            NotchSplit(notchWidth: notchWidth, leading: {
                ZStack {
                    Circle().stroke(tint.opacity(0.25), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: countdown ? 1 - timer.progress(at: ctx.date) : 1)
                        .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.5), value: timer.progress(at: ctx.date))
                    Image(systemName: countdown ? "timer" : "stopwatch")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(tint)
                }
                .frame(width: 18, height: 18)
            }, trailing: {
                Text(timer.display(at: ctx.date))
                    .font(.islandDigits(13))
                    .foregroundStyle(timer.isRunning ? tint : tint.opacity(0.5))
                    .contentTransition(.numericText(countsDown: countdown))
                    .animation(Motion.micro, value: timer.display(at: ctx.date))
                    .modifier(UrgentPulse(tick: urgent ? Int(remaining.rounded(.up)) : -1))
            })
        }
    }
}

/// نبضة كل ثانية بآخر ١٠ ثواني من المؤقت.
struct UrgentPulse: ViewModifier {
    let tick: Int
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(1), trigger: tick) { view, s in
            view.scaleEffect(tick >= 0 ? s : 1)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(1.12, duration: 0.1)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy)
            }
        }
    }
}

// MARK: - أيقونة البطارية

/// أيقونة بطارية صغيرة بنسبة تعبئة.
struct BatteryIcon: View {
    let level: Int
    let charging: Bool

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).stroke(Theme.textTertiary, lineWidth: 1)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(charging ? Color.green : (level <= 20 ? .red : Theme.textPrimary))
                        .frame(width: max(2, (g.size.width - 4) * CGFloat(level) / 100))
                        .padding(1.5)
                }
                RoundedRectangle(cornerRadius: 1)
                    .fill(Theme.textTertiary)
                    .frame(width: 1.5, height: g.size.height * 0.4)
            }
        }
    }
}

// MARK: - أغنية جديدة

/// أول ما تبدأ أغنية: الجزيرة تتوسع شوي (بمستوى النوتش) — الغلاف والاسم يسار، والموجات يمين،
/// وخط ضوء بلون الغلاف يمشي على الحافة. بعدين ترجع لحجمها الصغير.
struct NowPlayingIntro: View {
    @ObservedObject var music: NowPlayingMonitor
    let notchWidth: CGFloat

    var body: some View {
        NotchSplit(notchWidth: notchWidth, inset: 12, leading: {
            HStack(spacing: 8) {
                // مكان الغلاف — نفس حجم مكانه الصغير، فيبقى ثابت والجزيرة تتوسع حوله
                Color.clear.frame(width: 22, height: 22).artworkSlot("intro")
                VStack(alignment: .leading, spacing: 0) {
                    Text(music.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(music.artist.isEmpty ? music.album : music.artist)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(music.artLight.opacity(0.9))
                }
                .lineLimit(1)
                .id(music.title)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .move(edge: .top).combined(with: .opacity)))
            }
            .clipped()
        }, trailing: {
            EqualizerBars(playing: music.isPlaying, color: music.artLight, bars: 7)
                .frame(width: 30, height: 15)
        })
        .overlay(alignment: .bottom) { ChargeSweep(color: music.artLight, delay: 0.25).allowsHitTesting(false) }
        .animation(Motion.content, value: music.title)
    }
}
