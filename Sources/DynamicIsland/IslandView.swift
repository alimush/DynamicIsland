import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - الشكل

/// شكل النوتش: زوايا علوية مقعرة تندمج مع حافة الشاشة وزوايا سفلية دائرية.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = topRadius, b = min(bottomRadius, (r.height - t) / 1.2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - مكان صورة الأغنية (عنصر مشترك بين الحالات)

/// كل حالة تحجز "مكان" لصورة الأغنية، والصورة نفسها وحدة تطير بين الأماكن.
struct ArtworkSlotKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// يحجز مكان صورة الأغنية لحالة معينة ("activity" جنب النوتش، "open" بكرت الموسيقى)
    func artworkSlot(_ key: String) -> some View {
        anchorPreference(key: ArtworkSlotKey.self, value: .bounds) { [key: $0] }
    }
}

// MARK: - الجزيرة

struct IslandView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var battery: BatteryMonitor
    @ObservedObject var music: NowPlayingMonitor
    @ObservedObject var volume: VolumeMonitor
    @ObservedObject var brightness: BrightnessMonitor
    @ObservedObject var notifications: NotificationMonitor
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var timer: TimerStore
    @ObservedObject var calendar: CalendarStore
    @ObservedObject var recorder: RecordingMonitor
    @ObservedObject var extras: ExtrasHub
    private var keyboard: KeyboardBacklight { extras.keyboard }

    var body: some View {
        let size = vm.currentSize
        let open = vm.isOpen
        // حالات "مرفوعة": الجزيرة نازلة تحت النوتش (شريط / إشعار / إفلات)
        let raised = !open && (vm.activity?.isLevelHUD == true || vm.isShowingNotification || vm.isDropTarget
                               || vm.activity?.isScreenshot == true)
        let topR: CGFloat = open ? 18 : 8
        let bottomR: CGFloat = open ? 38 : (vm.isShowingNotification || vm.activity?.isScreenshot == true ? 30 : (raised ? 24 : (vm.isHovering ? 15 : 11)))
        let shape = NotchShape(topRadius: topR, bottomRadius: bottomR)
        let lit = open || raised || vm.isHovering

        ZStack(alignment: .top) {
            Color.black
            if open {
                IslandGlow(color: music.hasTrack ? music.artColor : nil)
                    .transition(.opacity)
            }
            content
                .frame(width: size.width, height: size.height, alignment: .top)
                // الخروج المرتب: المحتوى يتلاشى بمكانه قبل ما الجزيرة تصغر
                .modifier(CollapseFade(active: vm.contentHidden))
                .animation(.easeOut(duration: IslandViewModel.fadeDuration), value: vm.contentHidden)
        }
        .frame(width: size.width + topR * 2, height: size.height)
        // صورة الأغنية: وحدة بس، تطير بين مكانها جنب النوتش ومكانها بالكرت
        .overlayPreferenceValue(ArtworkSlotKey.self) { slots in floatingArtwork(slots) }
        // لمعة خفيفة على الحافة السفلية (ما تبين فوق حتى تندمج مع النوتش)
        .overlay {
            shape.stroke(LinearGradient(stops: [.init(color: .clear, location: 0.3),
                                                .init(color: .white.opacity(0.2), location: 1)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .opacity(lit ? 1 : 0)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
        // توهج بلون الأغنية تحت الجزيرة — ينبض ويه البيس (نصّه العلوي مخفي ورا الجزيرة)
        .background(alignment: .bottom) {
            if musicGlowOn {
                BeatGlow(color: music.artColor, strong: vm.activity == .nowPlaying)
                    .frame(width: size.width + 10, height: 34)
                    .offset(y: 15)
                    .allowsHitTesting(false)
                    .transition(.opacity.animation(.easeInOut(duration: 0.5)))
            }
        }
        // إفلات الملفات على الجزيرة → الرف
        .modifier(FileDrop(enabled: !Snapshotter.active) { vm.onDropFiles?($0) })
        .shadow(color: .black.opacity(open ? 0.55 : (lit ? 0.35 : 0)),
                radius: open ? 22 : 10, y: open ? 10 : 4)

        .modifier(Pop(trigger: vm.pop))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // الأقرب للعنصر يغلب: الفتح/التسكير ← الهوفر ← تغيّر النشاط ← أي تغيّر بالحجم
        .animation(open ? Motion.open : Motion.close, value: vm.isOpen)
        .animation(Motion.hover, value: vm.isHovering)
        // الدخول نابض، والرجوع للنوتش (ما فيه نشاط) ناعم وبدون ارتداد
        .animation(vm.activity == nil ? Motion.collapse : Motion.activity, value: vm.activity)
        .animation(vm.activity == nil ? Motion.collapse : Motion.activity, value: vm.baseSize)
        .animation(.easeInOut(duration: 0.4), value: music.hasTrack)
        .preferredColorScheme(.dark)
    }

    /// التوهج تحت الجزيرة (موسيقى شغالة بس، والجزيرة صغيرة)
    private var musicGlowOn: Bool {
        !vm.isOpen && !vm.isHovering && music.hasTrack && music.isPlaying && Feature.beatSync.isOn
            && (vm.activity == .music || vm.activity == .nowPlaying)
    }

    @ViewBuilder private func floatingArtwork(_ slots: [String: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            let open = vm.isOpen
            let intro = vm.activity == .nowPlaying
            if let anchor = slots[open ? "open" : (intro ? "intro" : "activity")],
               open || vm.activity == .music || intro {
                let r = proxy[anchor]
                let has = music.hasTrack
                let paused = has && !music.isPlaying
                let hint = open && vm.artHover
                ArtworkView(image: has ? music.artwork : nil)
                    // هوفر: تلميح إن الضغط يفتح شاشة Now Playing
                    .overlay {
                        ZStack {
                            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.black.opacity(hint ? 0.38 : 0))
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(.white)
                                .scaleEffect(hint ? 1 : 0.5)
                                .opacity(hint ? 1 : 0)
                        }
                        .animation(Motion.micro, value: hint)
                    }
                    .shadow(color: open && has ? music.artColor.opacity(0.55) : .clear, radius: 14, y: 5)
                    // وقف مؤقت: الصورة تصغر وتبهت شوي
                    .saturation(paused && !open ? 0.25 : 1)
                    .brightness(paused && !open ? -0.12 : 0)
                    // الصورة مرسومة بحجم واحد ونصغّرها/نكبّرها — حتى الزوايا تتحرك بنعومة
                    .scaleEffect(r.width / ArtworkView.base * (paused ? (open ? 0.93 : 0.8) : 1))
                    .position(x: r.midX, y: r.midY)
                    .animation(open ? Motion.open : Motion.close, value: r)
                    .animation(Motion.bounce, value: music.isPlaying)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private var content: some View {
        switch vm.state {
        case .open:
            OpenContent(vm: vm, battery: battery, music: music, volume: volume, brightness: brightness,
                        notifications: notifications, shelf: shelf, timer: timer, calendar: calendar,
                        recorder: recorder, extras: extras)
                .transition(.islandContent)
        case .activity:
            if let a = vm.activity {
                Group {
                    if case let .power(plugged, level) = a {
                        ChargingActivity(plugged: plugged, level: level, notchWidth: vm.notchSize.width)
                    } else if case .recording(let kind) = a {
                        RecordingActivity(kind: kind, recorder: recorder, notchWidth: vm.notchSize.width, vm: vm)
                    } else if case .event(let ev, let minutes) = a {
                        EventActivity(event: ev, minutesLeft: minutes, notchWidth: vm.notchSize.width,
                                      hovering: vm.isHovering)
                    } else if case .headphones(let hb) = a {
                        HeadphonesActivity(battery: hb, notchWidth: vm.notchSize.width)
                    } else if case .screenshot(let url) = a {
                        ScreenshotActivity(url: url, notchSize: vm.notchSize, vm: vm, shelf: shelf)
                    } else if a == .nowPlaying {
                        NowPlayingIntro(music: music, notchWidth: vm.notchSize.width)
                    } else if a == .capsLock {
                        AlertContent(alert: IslandAlert(symbol: "capslock.fill", tint: .green, trailing: "Caps Lock"),
                                     notchWidth: vm.notchSize.width)
                    } else if a == .timer {
                        TimerActivity(timer: timer, notchWidth: vm.notchSize.width)
                    } else if case .alert(let alert) = a {
                        AlertContent(alert: alert, notchWidth: vm.notchSize.width)
                    } else if a == .drop {
                        DropZone(notchHeight: vm.notchSize.height)
                    } else if a.isLevelHUD {
                        LevelHUD(activity: a, volume: volume, brightness: brightness, keyboard: keyboard, vm: vm)
                    } else if case .notification = a, let n = vm.notification {
                        NotificationBanner(item: n, notchSize: vm.notchSize, width: vm.baseSize.width,
                                           queued: vm.queuedNotifications, hovering: vm.isHovering, vm: vm)
                    } else {
                        ActivityContent(activity: a, notchWidth: vm.notchSize.width, music: music)
                    }
                }
                .id(a.key)
                .transition(.islandContent)
            }
        case .closed:
            Color.clear
        }
    }
}

// MARK: - توهج الخلفية

/// توهج ناعم بلون الأغنية يتحرك ببطء داخل الجزيرة المفتوحة.
/// الحركة بـ Core Animation (يرسمها النظام) — مو SwiftUI كل فريم.
struct IslandGlow: View {
    let color: Color?

    var body: some View {
        GlowLayerView(color: NSColor(color ?? Color(white: 0.6)), strength: color == nil ? 0.35 : 1)
            .allowsHitTesting(false)
    }
}

private struct GlowLayerView: NSViewRepresentable {
    let color: NSColor
    let strength: Double

    func makeNSView(context: Context) -> GlowNSView { GlowNSView() }
    func updateNSView(_ v: GlowNSView, context: Context) { v.update(color: color, strength: strength) }
}

final class GlowNSView: NSView {
    private let a = CAGradientLayer()
    private let b = CAGradientLayer()
    private var animating = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for g in [a, b] {
            g.type = .radial
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 1)
            layer?.addSublayer(g)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        a.bounds = CGRect(x: 0, y: 0, width: 500, height: 500)
        b.bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
        startDrift()
        CATransaction.commit()
    }

    /// نفس مسار الحركة القديم: من نقطة لنقطة ويرجع، ٨ ثواني
    private func startDrift() {
        let w = bounds.width, h = bounds.height
        guard w > 0 else { return }
        // CALayer إحداثياته من تحت — نقلب y
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w * x, y: h * (1 - y)) }
        let paths: [(CAGradientLayer, CGPoint, CGPoint)] = [(a, p(0.14, 0.42), p(0.3, 0.8)), (b, p(0.88, 0.9), p(0.66, 0.35))]
        for (g, from, to) in paths {
            g.position = from
            g.removeAnimation(forKey: "drift")
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { continue }
            let anim = CABasicAnimation(keyPath: "position")
            anim.fromValue = NSValue(point: from)
            anim.toValue = NSValue(point: to)
            anim.duration = 8
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            g.add(anim, forKey: "drift")
        }
    }

    func update(color: NSColor, strength: Double) {
        let c = color.usingColorSpace(.deviceRGB) ?? color
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.5)
        a.colors = [c.withAlphaComponent(0.17 * strength).cgColor, c.withAlphaComponent(0).cgColor]
        b.colors = [c.withAlphaComponent(0.09 * strength).cgColor, c.withAlphaComponent(0).cgColor]
        CATransaction.commit()
    }
}

// MARK: - صورة الأغنية

struct ArtworkView: View {
    /// الحجم اللي تنرسم فيه (ونصغّرها بـ scaleEffect للأماكن الصغيرة)
    static let base: CGFloat = 88
    let image: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        ZStack {
            LinearGradient(colors: [Color(white: 0.3), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
            Image(systemName: "music.note")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            if let image {
                // الأغنية تتغير → الصورة الجديدة تدخل بتلاشي فوق القديمة
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: Self.base, height: Self.base)
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
            }
        }
        .frame(width: Self.base, height: Self.base)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .animation(.easeInOut(duration: 0.35), value: image.map(ObjectIdentifier.init))
    }
}
