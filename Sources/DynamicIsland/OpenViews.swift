import AppKit
import SwiftUI

// MARK: - المحتوى المفتوح

struct OpenContent: View {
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
    let extras: ExtrasHub

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: max(vm.notchSize.height, 30))

            ZStack {
                switch vm.tab {
                case .home:
                    HStack(spacing: 10) {
                        MusicCard(music: music, vm: vm)
                        sideCard
                    }
                    .transition(.tabSwap)
                case .clipboard:
                    ClipboardTab(clipboard: extras.clipboard).transition(.tabSwap)
                case .camera:
                    HStack(spacing: 10) {
                        CameraTab()
                        sideCard
                    }
                    .transition(.tabSwap)
                }
            }
            .frame(height: 118)
            .padding(.top, 6)
            .animation(Motion.activity, value: vm.tab)

            if !shelf.items.isEmpty || vm.isDropTarget {
                ShelfRow(shelf: shelf, targeted: vm.isDropTarget)
                    .frame(height: ShelfRow.height)
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack(spacing: 10) {
                if volume.isAvailable {
                    CCSlider(symbol: volume.isMuted ? "speaker.slash.fill" : "speaker.wave.3.fill",
                             variable: Double(volume.volume),
                             value: volume.isMuted ? 0 : Double(volume.volume)) { volume.setVolume(Float($0)) }
                }
                if brightness.isAvailable {
                    CCSlider(symbol: "sun.max.fill", variable: nil,
                             value: Double(brightness.brightness)) { brightness.setBrightness(Float($0)) }
                }
                if Feature.quickToggles.isOn {
                    QuickTogglesRow(toggles: extras.toggles)
                }
            }
            .frame(height: 28)
            .padding(.top, 10)
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.bottom, Theme.Space.l)
    }

    /// الساعة أو المؤقت (جنب الموسيقى / الكاميرا)
    private var sideCard: some View {
        ZStack {
            if timer.isActive {
                TimerCard(timer: timer).transition(.scale(scale: 0.92).combined(with: .opacity))
            } else {
                ClockCard(timer: timer, calendar: calendar, weather: extras.weather)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .frame(width: 148)
        .animation(Motion.activity, value: timer.isActive)
    }

    /// الصف العلوي بمستوى النوتش: التبويبات يسار، البطارية والأزرار يمين.
    private var header: some View {
        HStack(spacing: Theme.Space.s) {
            IslandTabBar(vm: vm)
            if let since = recorder.screenSince, Feature.screenRecording.isOn {
                RecordingChip(kind: .screen, since: since, vm: vm)
            } else if let since = recorder.micSince, Feature.micIndicator.isOn {
                RecordingChip(kind: .mic, since: since, vm: vm, call: recorder.micApp.flatMap { $0.isCall ? $0 : nil })
            } else if !notifications.hasAccess {
                // تنبيه لطيف: الإشعارات تحتاج Full Disk Access
                Button { NotificationMonitor.openAccessSettings() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                        Text("Alerts").font(.islandCaption)
                    }
                    .foregroundStyle(Theme.textPrimary.opacity(0.85))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(.orange.opacity(0.18)))
                }
                .buttonStyle(PressScale())
                .help("Open Full Disk Access and turn on DynamicIsland")
            }
            Spacer(minLength: vm.notchSize.width + 24)
            if battery.hasBattery {
                HStack(spacing: 5) {
                    if battery.isPluggedIn {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.green)
                    }
                    Text("\(battery.level)%")
                        .font(.islandDigits(11))
                        .foregroundStyle(Theme.textSecondary)
                        .contentTransition(.numericText())
                    BatteryIcon(level: battery.level, charging: battery.isPluggedIn)
                        .frame(width: 22, height: 10)
                }
            }
            IslandIconButton(symbol: "gearshape.fill", rotateOnHover: 60, help: "Settings") { SettingsWindow.show() }
            IslandIconButton(symbol: "power", hoverFill: .red.opacity(0.75), help: "Quit Dynamic Island") {
                NSApp.terminate(nil)
            }
        }
        .padding(.horizontal, Theme.Space.s)
    }
}

// MARK: - الموسيقى

struct MusicCard: View {
    @ObservedObject var music: NowPlayingMonitor
    let vm: IslandViewModel

    var body: some View {
        let has = music.hasTrack
        HStack(spacing: 14) {
            // مكان صورة الأغنية — الصورة نفسها تطير هنا من جنب النوتش
            // الضغط عليها يفتح شاشة Now Playing
            Color.clear
                .frame(width: ArtworkView.base, height: ArtworkView.base)
                .artworkSlot("open")
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { vm.artFrame = g.frame(in: .global) }
                        .onChange(of: g.frame(in: .global)) { _, f in vm.artFrame = f }
                })
                .contentShape(Rectangle())
                .onHover { h in vm.artHover = h && has && Feature.nowPlayingScreen.isOn }
                .onTapGesture { if has { vm.onOpenNowPlaying?() } }
                .help(has ? "Open Now Playing" : "")

            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if has, let icon = music.appIcon {
                            Image(nsImage: icon).resizable().frame(width: 13, height: 13)
                        }
                        Text(has ? music.title : "Not Playing")
                            .font(.islandTitle)
                            .foregroundStyle(has ? Theme.textPrimary : Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Text(has ? (music.artist.isEmpty ? music.album : music.artist) : "Play something in Spotify or Music")
                        .font(.islandSub)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                // اسم الأغنية يتبدل بتلاشي لما تتغير
                .id(music.title)
                .transition(.opacity)

                if has && music.duration > 0 {
                    ProgressBar(music: music)
                } else {
                    Capsule().fill(Theme.track).frame(height: 4).frame(height: 12)
                }

                HStack(spacing: 26) {
                    ControlButton(symbol: "backward.fill", size: 13) { music.previous() }
                    ControlButton(symbol: music.isPlaying ? "pause.fill" : "play.fill", size: 19) { music.togglePlayPause() }
                    ControlButton(symbol: "forward.fill", size: 13) { music.next() }
                }
                .frame(maxWidth: .infinity)
                .disabled(!has)
                .opacity(has ? 1 : 0.3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .islandCard(tint: has ? music.artColor : nil)
        .animation(.easeInOut(duration: 0.4), value: has)
        .animation(.easeInOut(duration: 0.3), value: music.title)
        .animation(.easeInOut(duration: 0.5), value: music.artColor)
    }
}

struct ProgressBar: View {
    @ObservedObject var music: NowPlayingMonitor
    @State private var dragValue: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let elapsed = dragValue ?? music.elapsed(at: ctx.date)
            let fraction = music.duration > 0 ? elapsed / music.duration : 0
            let active = hovering || dragValue != nil

            HStack(spacing: Theme.Space.s) {
                Text(Self.format(elapsed))
                    .frame(width: 34, alignment: .leading)
                GeometryReader { g in
                    let x = max(0, g.size.width * fraction)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.track)
                        Capsule().fill(active ? Theme.textPrimary : Theme.textPrimary.opacity(0.8))
                            .frame(width: x)
                    }
                    .frame(height: active ? 6 : 4)
                    .frame(maxHeight: .infinity)
                    // مقبض يظهر وقت الهوفر
                    .overlay(alignment: .leading) {
                        Circle()
                            .fill(.white)
                            .frame(width: 11, height: 11)
                            .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                            .scaleEffect(active ? (dragValue != nil ? 1.2 : 1) : 0.01)
                            .opacity(active ? 1 : 0)
                            .offset(x: x - 5.5)
                    }
                    // بين التحديثات الشريط يمشي بسلاسة (مو قفزات)
                    .animation(nil, value: fraction)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            dragValue = min(max(v.location.x / g.size.width, 0), 1) * music.duration
                        }
                        .onEnded { _ in
                            if let d = dragValue { music.seek(to: d) }
                            dragValue = nil
                        })
                }
                .frame(height: 12)
                Text("-" + Self.format(music.duration - elapsed))
                    .frame(width: 40, alignment: .trailing)
            }
            .font(.islandDigits(10, weight: .medium))
            .foregroundStyle(active ? Theme.textSecondary : Theme.textTertiary)
            .animation(Motion.micro, value: active)
        }
        .onHover { hovering = $0 }
    }

    static func format(_ t: Double) -> String {
        let s = Int(max(t, 0))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// زر تحكم بالموسيقى — هوفر + ضغطة + موجة خفيفة (ripple) عند الضغط.
struct ControlButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    @State private var hovering = false
    @State private var taps = 0

    private struct Ripple { var scale: CGFloat = 0.6; var opacity: Double = 0 }

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 18, height: size + 11)
                .background(Capsule().fill(.white.opacity(hovering ? 0.13 : 0)))
                .background {
                    Circle()
                        .stroke(.white, lineWidth: 1.5)
                        .frame(width: size + 14, height: size + 14)
                        .keyframeAnimator(initialValue: Ripple(), trigger: taps) { view, r in
                            view.scaleEffect(r.scale).opacity(r.opacity)
                        } keyframes: { _ in
                            KeyframeTrack(\.scale) {
                                CubicKeyframe(0.6, duration: 0.01)
                                CubicKeyframe(1.7, duration: 0.42)
                            }
                            KeyframeTrack(\.opacity) {
                                CubicKeyframe(0.5, duration: 0.01)
                                CubicKeyframe(0, duration: 0.42)
                            }
                        }
                }
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
    }
}

// MARK: - سلايدر بأسلوب مركز التحكم

struct CCSlider: View {
    let symbol: String
    let variable: Double?
    let value: Double
    let onChange: (Double) -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let v = min(max(value, 0), 1)
            let fill = w * v
            let active = hovering || dragging
            ZStack(alignment: .leading) {
                Capsule().fill(active ? Theme.track : Theme.fill)
                Capsule()
                    .fill(Color(white: active ? 0.97 : 0.86))
                    .frame(width: fill < 2 ? 0 : max(fill, h))
                HStack {
                    Image(systemName: symbol, variableValue: variable)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(fill > h * 0.8 ? Color.black.opacity(0.7) : Theme.textSecondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: h)
                    Spacer()
                    Text("\(Int((v * 100).rounded()))%")
                        .font(.islandDigits(10))
                        .foregroundStyle(fill > w - 30 ? Color.black.opacity(0.6) : Theme.textTertiary)
                        .contentTransition(.numericText(value: v))
                        .padding(.trailing, 10)
                        .opacity(active ? 1 : 0)
                }
            }
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.07), lineWidth: 0.5))
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { val in
                    dragging = true
                    onChange(min(max(val.location.x / w, 0), 1))
                }
                .onEnded { _ in dragging = false })
        }
        .scaleEffect(x: dragging ? 1.015 : 1, y: dragging ? 1.12 : 1)
        .onHover { hovering = $0 }
        .animation(Motion.fade, value: hovering)
        .animation(Motion.micro, value: dragging)
    }
}

// MARK: - الساعة

struct ClockCard: View {
    @ObservedObject var timer: TimerStore
    @ObservedObject var calendar: CalendarStore
    @ObservedObject var weather: WeatherStore
    private static let ampm: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "a"; return f
    }()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(spacing: 3) {
                Text(ctx.date, format: .dateTime.weekday(.wide))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.accentRed)
                    .textCase(.uppercase)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(ctx.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                        .font(.islandDigits(34))
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.numericText())
                    Text(Self.ampm.string(from: ctx.date))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textTertiary)
                }
                if Feature.calendar.isOn, let ev = calendar.next {
                    // الموعد الجاي
                    Button { CalendarStore.open(ev) } label: {
                        HStack(spacing: 4) {
                            Capsule().fill(ev.color).frame(width: 3, height: 12)
                            Text(ev.start, format: .dateTime.hour().minute())
                                .font(.islandDigits(10.5))
                                .foregroundStyle(Theme.textPrimary.opacity(0.8))
                            Text(ev.title)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                    }
                    .buttonStyle(PressScale())
                    .help(ev.title)
                } else {
                    Text(ctx.date, format: .dateTime.day().month(.wide))
                        .font(.islandSub)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.top, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .islandCard()
            .overlay(alignment: .topTrailing) { TimerMenu(timer: timer).padding(7) }
            .overlay(alignment: .topLeading) {
                if Feature.weather.isOn { WeatherBadge(weather: weather).padding(7) }
            }
            .animation(Motion.fade, value: weather.temperature)
        }
    }
}

/// قائمة تشغيل المؤقت (مدد جاهزة + ستوب واتش)
struct TimerMenu: View {
    @ObservedObject var timer: TimerStore
    @State private var hovering = false

    var body: some View {
        Menu {
            ForEach([1, 3, 5, 10, 15, 25, 30, 45, 60], id: \.self) { m in
                Button("\(m) min timer") { timer.startCountdown(minutes: Double(m)) }
            }
            Divider()
            Button("Stopwatch") { timer.startStopwatch() }
        } label: {
            Image(systemName: "timer")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textTertiary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(hovering ? Theme.fillHover : Theme.fill))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
        .help("Timer / Stopwatch")
    }
}

/// كرت المؤقت (يحل محل الساعة وهو شغال)
struct TimerCard: View {
    @ObservedObject var timer: TimerStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let countdown = timer.kind == .countdown
            let remaining = timer.remaining(at: ctx.date)
            // آخر ١٠ ثواني: أحمر وينبض كل ثانية
            let urgent = countdown && timer.isRunning && remaining <= 10
            let tint: Color = urgent ? .red : Theme.timer
            VStack(spacing: 6) {
                ZStack {
                    Circle().stroke(Theme.track, lineWidth: 4)
                    Circle()
                        .trim(from: 0, to: countdown ? 1 - timer.progress(at: ctx.date) : 1)
                        .stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: tint.opacity(0.5), radius: 4)
                        .animation(.linear(duration: 0.25), value: timer.progress(at: ctx.date))
                    Text(timer.display(at: ctx.date))
                        .font(.islandDigits(15))
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.numericText(countsDown: countdown))
                        .animation(Motion.micro, value: timer.display(at: ctx.date))
                }
                .frame(width: 66, height: 66)
                .opacity(timer.isRunning ? 1 : 0.55)
                .modifier(UrgentPulse(tick: urgent ? Int(remaining.rounded(.up)) : -1))
                .animation(Motion.micro, value: timer.isRunning)

                HStack(spacing: 10) {
                    TimerButton(symbol: timer.isRunning ? "pause.fill" : "play.fill", primary: true, tint: tint) { timer.togglePause() }
                    if countdown {
                        TimerButton(symbol: "plus", primary: false, tint: tint) { timer.addMinute() }
                    }
                    TimerButton(symbol: "xmark", primary: false, tint: tint) { timer.stop() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .islandCard(tint: tint)
            .animation(Motion.fade, value: urgent)
        }
    }
}

struct TimerButton: View {
    let symbol: String
    let primary: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(primary ? Color.black : Theme.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26, height: 22)
                .background(Capsule().fill(primary ? tint : (hovering ? Theme.fillHover : Theme.track)))
                .brightness(primary && hovering ? 0.08 : 0)
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
    }
}

extension AnyTransition {
    /// التنقل بين التبويبات: تلاشي مع ضباب وتصغير بسيط
    static var tabSwap: AnyTransition {
        if Motion.reduced { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: BlurFade(active: true), identity: BlurFade(active: false))
                .animation(Motion.content.delay(0.05)),
            removal: .opacity.animation(.easeOut(duration: 0.12)))
    }
}
