import AppKit
import Combine
import SwiftUI
import Speech

/// إعدادات الميزات (تنحفظ بـ UserDefaults).
enum Feature: String, CaseIterable {
    case notifications, hideAppleBanners, replaceHUD, music, shelf, calendar, headphones,
         batteryAlerts, gestures, openOnHover, screenRecording, micIndicator,
         musicIntro, beatSync, lockLyrics, nowPlayingScreen, idleScreen, autoSync, screenshots, clipboard, quickToggles, capsLock, vpn, keyboardLight, weather

    var defaultOn: Bool { self != .openOnHover }

    var isOn: Bool {
        UserDefaults.standard.object(forKey: "feature.\(rawValue)") as? Bool ?? defaultOn
    }

    var key: String { "feature.\(rawValue)" }

    var title: String {
        switch self {
        case .notifications: return "Notifications"
        case .hideAppleBanners: return "Hide Apple banners"
        case .replaceHUD: return "Volume & brightness HUD"
        case .music: return "Now Playing"
        case .shelf: return "File Shelf"
        case .calendar: return "Calendar reminders"
        case .headphones: return "Headphones"
        case .batteryAlerts: return "Battery alerts"
        case .gestures: return "Trackpad gestures"
        case .openOnHover: return "Open on hover"
        case .screenRecording: return "Screen recording"
        case .micIndicator: return "Microphone"
        case .musicIntro: return "New song animation"
        case .beatSync: return "Move with the beat"
        case .lockLyrics: return "Lyrics on Lock Screen"
        case .nowPlayingScreen: return "Now Playing screen"
        case .idleScreen: return "Show when idle"
        case .autoSync: return "Auto-sync lyrics"
        case .screenshots: return "Screenshots"
        case .clipboard: return "Clipboard history"
        case .quickToggles: return "Quick toggles"
        case .capsLock: return "Caps Lock"
        case .vpn: return "VPN status"
        case .keyboardLight: return "Keyboard backlight"
        case .weather: return "Weather"
        }
    }

    var detail: String {
        switch self {
        case .notifications: return "Messages with sender photo and quick reply"
        case .hideAppleBanners: return "Show alerts only in the island"
        case .replaceHUD: return "Replaces Apple’s on-screen HUD"
        case .music: return "Album art and live equalizer next to the notch"
        case .shelf: return "Drop files on the notch to keep them handy"
        case .calendar: return "5 min before, with a Join button"
        case .headphones: return "Battery when AirPods connect"
        case .batteryAlerts: return "Low battery and fully charged"
        case .gestures: return "Swipe to skip, open and close"
        case .openOnHover: return "Expand without clicking"
        case .screenRecording: return "Timer and Stop button while recording"
        case .micIndicator: return "Call indicator with an End button"
        case .musicIntro: return "Cover and title when a song starts"
        case .beatSync: return "Bars and glow follow the music (analyzed on your Mac, never recorded)"
        case .lockLyrics: return "Synced lyrics, word by word (from LRCLIB)"
        case .nowPlayingScreen: return "Click the cover for full-screen lyrics and effects"
        case .idleScreen: return "Opens Now Playing after 2 minutes without input while music plays"
        case .autoSync: return "Listens for the singer and corrects lyric timing (on your Mac)"
        case .screenshots: return "Preview, drag, copy or delete new screenshots"
        case .clipboard: return "Last 12 copied items (kept in memory only)"
        case .quickToggles: return "Keep awake, dark mode, Night Shift, lock"
        case .capsLock: return "Shows next to the notch while it’s on"
        case .vpn: return "Alert when a VPN connects or drops"
        case .keyboardLight: return "Level bar when the backlight changes"
        case .weather: return "Temperature on the clock (approximate location)"
        }
    }

    var symbol: String {
        switch self {
        case .notifications: return "bell.badge.fill"
        case .hideAppleBanners: return "eye.slash.fill"
        case .replaceHUD: return "speaker.wave.3.fill"
        case .music: return "music.note"
        case .shelf: return "tray.and.arrow.down.fill"
        case .calendar: return "calendar"
        case .headphones: return "airpodspro"
        case .batteryAlerts: return "battery.75percent"
        case .gestures: return "hand.draw.fill"
        case .openOnHover: return "cursorarrow.motionlines"
        case .screenRecording: return "record.circle"
        case .micIndicator: return "mic.fill"
        case .musicIntro: return "sparkles"
        case .beatSync: return "waveform"
        case .lockLyrics: return "quote.bubble.fill"
        case .nowPlayingScreen: return "play.rectangle.fill"
        case .idleScreen: return "moon.zzz.fill"
        case .autoSync: return "waveform.badge.magnifyingglass"
        case .screenshots: return "camera.viewfinder"
        case .clipboard: return "doc.on.clipboard.fill"
        case .quickToggles: return "switch.2"
        case .capsLock: return "capslock.fill"
        case .vpn: return "lock.shield.fill"
        case .keyboardLight: return "light.max"
        case .weather: return "cloud.sun.fill"
        }
    }

    var tint: Color {
        switch self {
        case .notifications: return .red
        case .hideAppleBanners: return .gray
        case .replaceHUD: return .blue
        case .music: return .pink
        case .shelf: return .teal
        case .calendar: return .orange
        case .headphones: return .indigo
        case .batteryAlerts: return .green
        case .gestures: return .purple
        case .openOnHover: return .cyan
        case .screenRecording: return .red
        case .micIndicator: return .orange
        case .musicIntro: return .pink
        case .beatSync: return .purple
        case .lockLyrics: return .red
        case .nowPlayingScreen: return .purple
        case .idleScreen: return .indigo
        case .autoSync: return .green
        case .screenshots: return .cyan
        case .clipboard: return .brown
        case .quickToggles: return .indigo
        case .capsLock: return .green
        case .vpn: return .blue
        case .keyboardLight: return .mint
        case .weather: return .yellow
        }
    }
}

/// التشغيل مع الماك (LaunchAgent يفتح التطبيق عند تسجيل الدخول).
enum LaunchAtLogin {
    static let label = "local.dynamicisland.launcher"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    static func set(_ on: Bool) {
        let uid = getuid()
        if on {
            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": ["/usr/bin/open", "-a", Bundle.main.bundlePath],
                "RunAtLoad": true,
            ]
            try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            (plist as NSDictionary).write(to: plistURL, atomically: true)
            run(["bootstrap", "gui/\(uid)", plistURL.path])
        } else {
            run(["bootout", "gui/\(uid)", plistURL.path])
            try? FileManager.default.removeItem(at: plistURL)
        }
    }

    private static func run(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
}

// MARK: - نافذة الإعدادات

final class SettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 1090),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.isOpaque = false
            w.backgroundColor = .clear
            w.center()
            window = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                window?.contentView = nil   // نوقف المعاينة الحية
            }
        }
        if window?.contentView == nil || !(window?.contentView is NSVisualEffectView) {
            // خلفية زجاجية تشوف اللي وراها
            let glass = NSVisualEffectView()
            glass.material = .hudWindow
            glass.blendingMode = .behindWindow
            glass.state = .active
            let host = NSHostingView(rootView: SettingsView())
            host.translatesAutoresizingMaskIntoConstraints = false
            glass.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
                host.topAnchor.constraint(equalTo: glass.topAnchor),
                host.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
            ])
            window?.contentView = glass
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// معاينة حية صغيرة للجزيرة: تتمدد وتنكمش وتعرض أنشطة مختلفة.
struct MiniIslandPreview: View {
    @State private var phase = 0
    private let ticker = Timer.publish(every: 1.7, on: .main, in: .common).autoconnect()

    var body: some View {
        let widths: [CGFloat] = [54, 92, 54, 112]
        let p = phase % 4
        ZStack {
            Capsule().fill(.black)
            Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1)
            HStack {
                Group {
                    if p == 1 { Circle().fill(.pink).frame(width: 9, height: 9) }
                    if p == 3 { Image(systemName: "bell.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.green) }
                }
                .transition(.scale.combined(with: .opacity))
                Spacer()
                Group {
                    if p == 1 {
                        HStack(spacing: 1.5) {
                            ForEach(0..<4, id: \.self) { i in
                                Capsule().fill(.pink).frame(width: 2, height: [6, 10, 5, 8][i])
                            }
                        }
                    }
                    if p == 3 { Text("1").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.green) }
                }
                .transition(.scale.combined(with: .opacity))
            }
            .padding(.horizontal, 9)
        }
        .frame(width: widths[p], height: p == 3 ? 24 : 20)
        .frame(width: 112, height: 26)
        .environment(\.layoutDirection, .leftToRight)
        .onReceive(ticker) { _ in
            guard !Snapshotter.active else { return }
            withAnimation(Motion.bounce) { phase += 1 }
        }
    }
}

struct SettingsView: View {
    @State private var states: [Feature: Bool] = Dictionary(uniqueKeysWithValues: Feature.allCases.map { ($0, $0.isOn) })
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @ObservedObject private var np = NowPlayingModel.shared

    var body: some View {
        VStack(spacing: 0) {
            // العنوان
            HStack(spacing: 12) {
                MiniIslandPreview()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dynamic Island")
                        .font(.system(size: 18, weight: .bold))
                    Text("Choose what shows up in the island")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 34)
            .padding(.bottom, 14)

            scroller {
                VStack(spacing: 10) {
                    group([.notifications, .hideAppleBanners])
                    group([.music, .musicIntro, .beatSync])
                    group([.nowPlayingScreen, .lockLyrics, .autoSync, .idleScreen])
                    nowPlayingOptions
                    group([.replaceHUD, .headphones])
                    group([.shelf, .calendar, .batteryAlerts])
                    group([.screenRecording, .micIndicator])
                    group([.screenshots, .clipboard, .quickToggles])
                    group([.capsLock, .vpn, .keyboardLight, .weather])
                    group([.gestures, .openOnHover])

                    // التشغيل مع الماك
                    row(symbol: "power", tint: .green, title: "Launch at login",
                        detail: "Start automatically when you log in", isOn: Binding(
                            get: { launchAtLogin },
                            set: { launchAtLogin = $0; LaunchAtLogin.set($0) }))
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.6)))
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
        }
        .frame(width: 460, height: 1090)
        .environment(\.layoutDirection, .leftToRight)
    }

    /// خيارات شاشة Now Playing (نفسها تنطبق على شاشة القفل)
    private var nowPlayingOptions: some View {
        VStack(spacing: 0) {
            option("paintpalette.fill", .orange, "Theme") {
                Picker("", selection: $np.theme) {
                    ForEach(NPTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 150)
            }
            Divider().padding(.leading, 56)
            option("textformat.size", .purple, "Lyrics style") {
                Picker("", selection: $np.style) {
                    ForEach(LyricStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 150)
            }
            Divider().padding(.leading, 56)
            option("sparkles", .pink, "Effects") {
                Picker("", selection: $np.intensity) {
                    Text("Calm").tag(0); Text("Medium").tag(1); Text("Strong").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 190)
            }
            Divider().padding(.leading, 56)
            option("character", .indigo, "Lyrics font") {
                Picker("", selection: $np.lyricFont) {
                    ForEach(LyricFont.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 150)
            }
            Divider().padding(.leading, 56)
            option("textformat", .teal, "Lyrics size") {
                Picker("", selection: $np.lyricScale) {
                    Text("S").tag(0.85); Text("M").tag(1.0); Text("L").tag(1.2); Text("XL").tag(1.4)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 190)
            }
            Divider().padding(.leading, 56)
            row(symbol: "character.bubble.fill", tint: .blue, title: "Translation",
                detail: "Under each line, on your Mac — to Arabic (Arabic songs: to English)", isOn: $np.translate)
                .padding(.horizontal, 12).padding(.vertical, 9)
            Divider().padding(.leading, 56)
            SyncLanguagesRow()
                .padding(.horizontal, 12).padding(.vertical, 9)
            Divider().padding(.leading, 56)
            row(symbol: "square.on.square.dashed", tint: .cyan, title: "Cover reflection",
                detail: "A soft mirror under the cover", isOn: $np.reflection)
                .padding(.horizontal, 12).padding(.vertical, 9)
            Divider().padding(.leading, 56)
            row(symbol: "figure.walk.motion", tint: .pink, title: "Follow Reduce Motion",
                detail: Motion.reduced ? "Reduce Motion is on in your Mac — turn this on to calm the effects"
                                       : "Turns off beat effects when Reduce Motion is on in macOS",
                isOn: $np.respectReduceMotion)
                .padding(.horizontal, 12).padding(.vertical, 9)
            Divider().padding(.leading, 56)
            row(symbol: "aqi.medium", tint: .gray, title: "Depth blur",
                detail: "Lines further from the current one blur (uses a bit more power)", isOn: $np.depthBlur)
                .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.6)))
    }

    private func option<C: View>(_ symbol: String, _ tint: Color, _ title: String, @ViewBuilder control: () -> C) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.gradient))
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            if Snapshotter.active { Text("—").foregroundStyle(.secondary) } else { control() }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    /// ScrollView عادي، وبوضع الصور بدونه (لأنه ما يترسم)
    @ViewBuilder private func scroller<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        if Snapshotter.active { c() } else { ScrollView { c() } }
    }

    private func group(_ features: [Feature]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(features.enumerated()), id: \.element) { i, f in
                row(symbol: f.symbol, tint: f.tint, title: f.title, detail: f.detail, isOn: Binding(
                    get: { states[f] ?? f.defaultOn },
                    set: { states[f] = $0; UserDefaults.standard.set($0, forKey: f.key) }))
                    .padding(.horizontal, 12).padding(.vertical, 9)
                if i < features.count - 1 { Divider().padding(.leading, 56) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.6)))
    }

    private func row(symbol: String, tint: Color, title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.gradient))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden().tint(tint)
        }
    }
}

// MARK: - لغات المزامنة بالسمع

/// حالة موديلات التفريغ على الجهاز (إنكليزي / إسباني) — والتنزيل يصير بس لما تضغط الزر
struct SyncLanguagesRow: View {
    @State private var english = "…"
    @State private var spanish = "…"
    @State private var downloading = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.green.gradient))
            VStack(alignment: .leading, spacing: 2) {
                Text("Auto-sync languages").font(.system(size: 13, weight: .semibold))
                Text("English: \(english) · Spanish: \(spanish) · Arabic: rhythm-based")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if spanish == "Not downloaded" && !downloading && !Snapshotter.active {
                Button("Download Spanish") { Task { await download("es-ES") } }
                    .controlSize(.small)
                    .help("Downloads Apple's on-device Spanish speech model so Spanish songs sync themselves")
            } else if downloading {
                ProgressView().controlSize(.small)
            }
        }
        .task {
            guard !Snapshotter.active else { return }
            await refresh()
        }
    }

    private func refresh() async {
        english = await Self.status("en-US")
        spanish = await Self.status("es-ES")
    }

    static func status(_ id: String) async -> String {
        guard #available(macOS 26.0, *) else { return "Needs macOS 26" }
        guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: id)) else { return "Not supported" }
        let onDisk = await SpeechTranscriber.installedLocales.contains { $0.identifier == loc.identifier }
        let module = SpeechTranscriber(locale: loc, preset: .transcription)
        switch await AssetInventory.status(forModules: [module]) {
        case .installed: return "Ready"
        case .downloading: return "Downloading…"
        case .unsupported: return "Not supported"
        default: return onDisk ? "Ready" : "Not downloaded"
        }
    }

    private func download(_ id: String) async {
        guard #available(macOS 26.0, *),
              let loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: id)) else { return }
        downloading = true
        defer { downloading = false }
        let module = SpeechTranscriber(locale: loc, preset: .transcription)
        do {
            if let req = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await req.downloadAndInstall()
            }
            diag("listen: downloaded speech model \(loc.identifier)")
        } catch {
            diag("listen: model download failed \(error.localizedDescription)")
        }
        await refresh()
    }
}
