import AppKit
import SwiftUI

// MARK: - الحالة

final class NowPlayingModel: ObservableObject {
    /// نسخة وحدة مشتركة (الشاشة، شاشة القفل، الإعدادات)
    static let shared = NowPlayingModel()
    /// ترجمة عربية تحت كل سطر
    @Published var translate: Bool { didSet { UserDefaults.standard.set(translate, forKey: "np.translate") } }
    /// حجم خط الكلمات (١ = عادي)
    @Published var lyricScale: Double { didSet { UserDefaults.standard.set(lyricScale, forKey: "np.lyricScale") } }
    /// معاينة بطاقة المشاركة
    @Published var cardPreview: NSImage?
    private var cardWork: DispatchWorkItem?

    func showCard(_ image: NSImage) {
        cardWork?.cancel()
        cardPreview = image
        let work = DispatchWorkItem { [weak self] in self?.cardPreview = nil }
        cardWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    func resize(_ d: Double) {
        lyricScale = min(max(((lyricScale + d) * 10).rounded() / 10, 0.7), 1.5)
        flash("Lyrics size \(Int((lyricScale * 100).rounded()))%")
    }

    /// يحرّك الفتح/الإغلاق (الغلاف يطير من مكانه بالجزيرة لمكانه بالشاشة)
    @Published var shown = false
    @Published var controlsVisible = true
    @Published var floating = false
    @Published var toast: String?
    @Published var style: LyricStyle { didSet { UserDefaults.standard.set(style.rawValue, forKey: "np.style") } }
    @Published var vinyl: Bool { didSet { UserDefaults.standard.set(vinyl, forKey: "np.vinyl") } }
    /// ٠ هادئ / ١ متوسط / ٢ قوي
    @Published var intensity: Int { didSet { UserDefaults.standard.set(intensity, forKey: "np.intensity") } }
    /// ثيم الصفحة (ألوان، حبيبات، شكل الجزيئات)
    @Published var theme: NPTheme { didSet { UserDefaults.standard.set(theme.rawValue, forKey: "np.theme") } }
    /// خط الكلمات
    @Published var lyricFont: LyricFont { didSet { UserDefaults.standard.set(lyricFont.rawValue, forKey: "np.font") } }
    /// انعكاس الغلاف
    @Published var reflection: Bool { didSet { UserDefaults.standard.set(reflection, forKey: "np.reflection") } }
    /// الأسطر البعيدة تتضبب
    @Published var depthBlur: Bool { didSet { UserDefaults.standard.set(depthBlur, forKey: "np.depthBlur") } }
    /// الشاشة طلعت لحالها (وضع الاستراحة) → نعرض ساعة
    @Published var idleMode = false
    /// تحترم "تقليل الحركة" مال النظام (تطفي مؤثرات الإيقاع)
    @Published var respectReduceMotion: Bool { didSet { UserDefaults.standard.set(respectReduceMotion, forKey: "np.respectReduceMotion") } }
    /// مكان الغلاف قبل الفتح (وبعد الإغلاق) — بإحداثيات النافذة من فوق-يسار
    var originRect = CGRect.zero
    private var toastWork: DispatchWorkItem?

    init() {
        let d = UserDefaults.standard
        style = LyricStyle(rawValue: d.string(forKey: "np.style") ?? "") ?? .flow
        vinyl = d.bool(forKey: "np.vinyl")
        translate = d.bool(forKey: "np.translate")
        lyricScale = d.object(forKey: "np.lyricScale") as? Double ?? 1
        intensity = d.object(forKey: "np.intensity") as? Int ?? 1
        theme = NPTheme(rawValue: d.string(forKey: "np.theme") ?? "") ?? .aurora
        lyricFont = LyricFont(rawValue: d.string(forKey: "np.font") ?? "") ?? .system
        reflection = d.object(forKey: "np.reflection") as? Bool ?? true
        depthBlur = d.bool(forKey: "np.depthBlur")
        respectReduceMotion = d.bool(forKey: "np.respectReduceMotion")
    }

    var intensityValue: Double { [0.3, 0.65, 1.0][min(max(intensity, 0), 2)] }
    var intensityName: String { ["Calm", "Medium", "Strong"][min(max(intensity, 0), 2)] }

    func flash(_ text: String) {
        toastWork?.cancel()
        toast = text
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }
}

final class NowPlayingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - التحكم بالنافذة

/// شاشة Now Playing: تنفتح من الضغط على غلاف الأغنية، وتتسكر بـ Esc.
final class NowPlayingScreen {
    private let music: NowPlayingMonitor
    private let lyrics: LyricsStore
    private let volume: VolumeMonitor
    let model = NowPlayingModel.shared
    private var idleTimer: Timer?
    private var autoWatch: Timer?
    private var autoOpenedAt: Date?
    private var window: NowPlayingWindow?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var hideWork: DispatchWorkItem?
    private var previousApp: NSRunningApplication?
    private var closeRectOnScreen = CGRect.zero
    private(set) var isOpen = false
    /// للتجربة: إطار ثابت والنافذة تبقى مفتوحة
    var benchFrame: NSRect?

    init(music: NowPlayingMonitor, lyrics: LyricsStore, volume: VolumeMonitor) {
        self.music = music
        self.lyrics = lyrics
        self.volume = volume
        LoudnessRecorder.shared.position = { [weak music] in
            guard let music, music.duration > 0, music.isPlaying else { return nil }
            return (music.title, music.elapsed() / music.duration)
        }
    }

    var windowForBench: NSWindow? { window }

    // MARK: وضع الاستراحة

    private static let musicApps: Set<String> = ["com.spotify.client", "com.apple.Music", "com.apple.podcasts",
                                                  "com.tidal.desktop", "com.deezer.deezer-desktop"]
    private static var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// لو الماك دقيقتين بدون حركة والأغنية شغالة → الشاشة تطلع لحالها، وتختفي أول ما تتحرك
    func startIdleWatch() {
        idleTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.checkIdle() }
    }

    private func checkIdle() {
        guard Feature.idleScreen.isOn, Feature.nowPlayingScreen.isOn, !isOpen,
              music.hasTrack, music.isPlaying, Self.idleSeconds >= 120 else { return }
        if let d = CGSessionCopyCurrentDictionary() as? [String: Any], d["CGSSessionScreenIsLocked"] as? Bool == true { return }
        // ما نغطي على فيديو تشوفه: لو الصوت من متصفح وهو التطبيق اللي كدامك → لا
        let source = music.appBundleID ?? ""
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if !Self.musicApps.contains(source) {
            if source.isEmpty || front.isEmpty || source.hasPrefix(front) || front.hasPrefix(source) { return }
        }
        diag("nowplaying: idle → auto open")
        open(from: nil)
        model.idleMode = true
        autoOpenedAt = Date()
        autoWatch?.invalidate()
        autoWatch = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] t in
            guard let self, self.isOpen, let at = self.autoOpenedAt else { t.invalidate(); return }
            if Date().timeIntervalSince(at) > 1.5, Self.idleSeconds < 0.5 { self.close() }
        }
    }

    private var screen: NSScreen { NSScreen.notchScreen ?? NSScreen.screens[0] }

    private func local(_ r: CGRect, in frame: NSRect) -> CGRect {
        CGRect(x: r.minX - frame.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// originOnScreen: مكان الغلاف الحالي على الشاشة (إحداثيات AppKit)
    func open(from originOnScreen: CGRect?) {
        guard !isOpen else { return }
        isOpen = true
        let frame = benchFrame ?? screen.frame
        let notch = screen.notchSize ?? CGSize(width: 190, height: 32)
        // مكان الغلاف الصغير جنب النوتش (يرجع له عند الإغلاق)
        closeRectOnScreen = CGRect(x: frame.midX - notch.width / 2 - 36, y: frame.maxY - 27, width: 22, height: 22)
        model.floating = false
        model.shown = false
        model.controlsVisible = true
        model.originRect = local(originOnScreen ?? closeRectOnScreen, in: frame)

        let w = NowPlayingWindow(contentRect: frame, styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = .mainMenu + 1   // فوق شريط القوائم، وتحت الجزيرة
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        w.acceptsMouseMovedEvents = true
        w.minSize = NSSize(width: 620, height: 400)
        let root = NowPlayingView(model: model, music: music, lyrics: lyrics, volume: volume,
                                  onClose: { [weak self] in self?.close() },
                                  onToggleMode: { [weak self] in self?.toggleMode() },
                                  onShare: { [weak self] i in self?.share(line: i) })
        let host = NSHostingView(rootView: root)
        host.wantsLayer = true
        host.layer?.backgroundColor = .clear
        w.contentView = host
        w.setFrame(frame, display: true)
        window = w

        previousApp = NSWorkspace.shared.frontmostApplication
        if benchFrame == nil {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        } else {
            w.orderFrontRegardless()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.model.shown = true }
        installMonitors()
        userActive()
        diag("nowplaying: opened (lyrics=\(lyrics.status))")
    }

    func close() {
        guard isOpen, let w = window else { return }
        isOpen = false
        autoOpenedAt = nil
        model.idleMode = false
        autoWatch?.invalidate()
        model.cardPreview = nil
        hideWork?.cancel()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        NSCursor.unhide()
        if model.floating {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.3; w.animator().alphaValue = 0 }
        } else {
            // الغلاف يرجع يطير لمكانه جنب النوتش
            model.originRect = local(closeRectOnScreen, in: w.frame)
        }
        model.shown = false
        let prev = previousApp
        previousApp = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            w.orderOut(nil)
            w.contentView = nil
            if self?.window === w { self?.window = nil }
            if let prev, prev.bundleIdentifier != Bundle.main.bundleIdentifier, NSApp.isActive { prev.activate() }
        }
    }

    /// ملء الشاشة ↔ نافذة عائمة
    func toggleMode() {
        guard let w = window, isOpen else { return }
        model.floating.toggle()
        let f = screen.frame
        let target: NSRect
        if model.floating {
            let size = NSSize(width: min(960, f.width * 0.7), height: min(600, f.height * 0.68))
            target = NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height)
            w.level = .floating
        } else {
            target = f
            w.level = .mainMenu + 1
        }
        w.isMovableByWindowBackground = model.floating
        w.hasShadow = model.floating
        w.setFrame(target, display: true, animate: true)
        model.flash(model.floating ? "Floating Window" : "Full Screen")
    }

    // MARK: الكيبورد والماوس

    private func installMonitors() {
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard let self, let w = self.window, w.isKeyWindow else { return e }
            return self.handleKey(e) ? nil : e
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .scrollWheel], handler: { [weak self] e in
            if let self, e.window === self.window { self.userActive() }
            return e
        }) { monitors.append(m) }
        // ملء الشاشة: لو رحت لتطبيق ثاني تتسكر (حتى ما تغطي عليه)
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
            guard let self, self.benchFrame == nil, !self.model.floating else { return }
            self.close()
        })
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.control) { return false }
        switch e.keyCode {
        case 53: close()                                                    // Esc
        case 49: music.togglePlayPause()                                    // Space
        case 123: seek(by: -5)                                              // ←
        case 124: seek(by: 5)                                               // →
        case 37: model.style = model.style.next; model.flash("Lyrics: \(model.style.title)")   // L
        case 9: model.vinyl.toggle(); model.flash(model.vinyl ? "Vinyl" : "Cover")              // V
        case 3: toggleMode()                                                // F
        case 14: model.intensity = (model.intensity + 1) % 3; model.flash("Effects: \(model.intensityName)")  // E
        case 46: model.theme = model.theme.next; model.flash("Theme: \(model.theme.title)")                  // M
        case 5: model.lyricFont = model.lyricFont.next; model.flash("Font: \(model.lyricFont.title)")       // G
        case 11: model.depthBlur.toggle(); model.flash(model.depthBlur ? "Depth blur on" : "Depth blur off")  // B
        case 17: toggleTranslation()                                        // T
        case 1: share(line: nil)                                            // S
        case 27: model.resize(-0.1)                                         // -
        case 24: model.resize(0.1)                                          // =
        case 36, 76: model.flash(lyrics.tapSync(elapsed: music.elapsed())); Haptics.play(.step)   // Return: اضغط لما يبدأ السطر
        case 15: lyrics.resetSync(); model.flash("Sync reset")              // R
        case 33: lyrics.nudge(-0.1); model.flash(lyrics.offsetLabel)        // [
        case 30: lyrics.nudge(0.1); model.flash(lyrics.offsetLabel)         // ]
        default: return false
        }
        userActive()
        return true
    }

    func toggleTranslation() {
        model.translate.toggle()
        if !model.translate { model.flash("Translation off") }
        else if lyrics.isArabic { model.flash("Already in Arabic") }
        else { model.flash(lyrics.translations.isEmpty ? "Translating…" : "Translation on") }
    }

    /// بطاقة مشاركة من سطر (أو السطر الحالي) — تنسخ للحافظة
    func share(line: Int?) {
        guard lyrics.hasLyrics else { model.flash("No lyrics to share"); return }
        let t = lyrics.songTime(music.elapsed())
        var idx = line ?? (lyrics.lines.lastIndex { $0.time <= t && !$0.text.isEmpty } ?? 0)
        // لو السطر فاضي ناخذ أقرب سطر بيه كلام
        if lyrics.lines[idx].text.isEmpty, let n = lyrics.lines.firstIndex(where: { !$0.text.isEmpty }) { idx = n }
        let l = lyrics.lines[idx]
        let tr = model.translate && idx < lyrics.translations.count ? lyrics.translations[idx] : nil
        let title = lyrics.displayTitle.isEmpty ? music.title : lyrics.displayTitle
        let artist = lyrics.displayArtist.isEmpty ? music.artist : lyrics.displayArtist
        let art = music.artwork
        Task { @MainActor in
            guard let img = ShareCard.make(text: l.text, translation: tr, title: title, artist: artist, art: art) else { return }
            ShareCard.copy(img)
            self.model.showCard(img)
            Haptics.play(.notify)
        }
        userActive()
    }

    private func seek(by d: Double) {
        guard music.duration > 0 else { return }
        music.seek(to: min(max(music.elapsed() + d, 0), music.duration - 1))
    }

    /// التحكم والماوس يختفون بعد ٣ ثواني بدون حركة
    private func userActive() {
        if !model.controlsVisible { model.controlsVisible = true }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isOpen else { return }
            self.model.controlsVisible = false
            if self.window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }
}

// MARK: - التخطيط

struct NPLayout: Equatable {
    let size: CGSize
    let hasLyrics: Bool

    /// مقياس كل شي حسب حجم النافذة (١ = شاشة ١٥١٢×٩٨٢)
    var u: CGFloat { max(min(size.width / 1512, size.height / 982), 0.36) }

    var art: CGRect {
        let side = (hasLyrics ? 340 : 400) * u
        let cx = hasLyrics ? size.width * 0.25 : size.width / 2
        let cy = size.height * (hasLyrics ? 0.385 : 0.37)
        return CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
    }

    var lyrics: CGRect {
        CGRect(x: size.width * 0.46, y: size.height * 0.07, width: size.width * 0.49, height: size.height * 0.86)
    }
}

// MARK: - الواجهة

struct NowPlayingView: View {
    @ObservedObject var model: NowPlayingModel
    @ObservedObject var music: NowPlayingMonitor
    @ObservedObject var lyrics: LyricsStore
    @ObservedObject var volume: VolumeMonitor
    let onClose: () -> Void
    let onToggleMode: () -> Void
    let onShare: (Int?) -> Void
    @State private var tilt = CGSize.zero
    @ObservedObject private var groove = Groove.shared
    /// كرت "أغنية جديدة"
    @State private var songCard: String?

    private static let heroSpring = Animation.spring(response: 0.62, dampingFraction: 0.8)

    var body: some View {
        GeometryReader { g in
            let L = NPLayout(size: g.size, hasLyrics: lyrics.hasLyrics)
            let art = music.hasTrack ? music.artwork : nil
            let palette = ArtPalette.extract(from: art)
            let shown = model.shown
            ZStack(alignment: .topLeading) {
                LiveBackground(image: art, palette: palette, intensity: model.intensityValue,
                               burstCenter: CGPoint(x: L.art.midX / max(g.size.width, 1), y: L.art.midY / max(g.size.height, 1)),
                               theme: model.theme, bpm: groove.bpm)
                    .opacity(shown ? 1 : 0)
                    .animation(.easeOut(duration: shown ? 0.55 : 0.4), value: shown)

                if lyrics.hasLyrics {
                    LyricsCanvas(lines: lyrics.lines, style: model.style, accent: palette.accent,
                                 fontScale: L.u * CGFloat(model.lyricScale),
                                 intensity: model.intensityValue, token: lyrics.syncToken,
                                 translations: model.translate ? lyrics.translations : [],
                                 clock: { [weak music, weak lyrics] in
                                     guard let music, let lyrics else { return 0 }
                                     return lyrics.songTime(music.elapsed())
                                 },
                                 onSeek: { [weak music, weak lyrics] t in
                                     music?.seek(to: max(0, lyrics?.elapsed(forSongTime: t) ?? t))
                                 },
                                 onShare: { onShare($0) },
                                 onAnchor: { [weak music, weak lyrics, weak model] i in
                                     guard let music, let lyrics else { return }
                                     model?.flash(lyrics.anchor(line: i, elapsed: music.elapsed()))
                                 },
                                 font: model.lyricFont, depthBlur: model.depthBlur)
                        .frame(width: L.lyrics.width, height: L.lyrics.height)
                        .position(x: L.lyrics.midX, y: L.lyrics.midY)
                        .opacity(shown ? 1 : 0)
                        .offset(x: shown ? 0 : 46)
                        .animation(.spring(response: 0.65, dampingFraction: 0.86).delay(shown ? 0.22 : 0), value: shown)
                        .transition(.opacity)
                }

                RingVisualizer(accent: palette.accent, artSide: L.art.width, circle: model.vinyl, intensity: model.intensityValue)
                    .frame(width: L.art.width * 1.9, height: L.art.width * 1.9)
                    .position(x: L.art.midX, y: L.art.midY)
                    .opacity(shown ? 1 : 0)
                    .animation(.easeOut(duration: 0.5).delay(shown ? 0.3 : 0), value: shown)
                    .animation(Self.heroSpring, value: L)
                    .allowsHitTesting(false)

                hero(L, art: art)
                info(L, accent: Color(nsColor: palette.accent))
                controls(L, accent: Color(nsColor: palette.accent))
                cornerInfo(L)
                topBar(L)
                songChange(g.size, accent: Color(nsColor: palette.accent))
                toast(g.size)
                cardPreview(g.size)
            }
            .animation(.easeInOut(duration: 0.5), value: lyrics.hasLyrics)
            // أغنية جديدة → كرت صغير تحت
            .onChange(of: music.title) { old, new in
                guard model.shown, !old.isEmpty, !new.isEmpty, old != new else { return }
                let artist = music.artist.isEmpty ? "" : " — \(music.artist)"
                withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { songCard = new + artist }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
                    if songCard == new + artist { withAnimation(.easeInOut(duration: 0.4)) { songCard = nil } }
                }
            }
        }
        .modifier(LyricsTranslator(lyrics: lyrics, enabled: model.translate && model.shown))
        .clipShape(RoundedRectangle(cornerRadius: model.floating ? 22 : 0, style: .continuous))
        .environment(\.colorScheme, .dark)
        .environment(\.layoutDirection, .leftToRight)
    }

    // MARK: الغلاف (يطير من الجزيرة)

    @ViewBuilder private func hero(_ L: NPLayout, art: NSImage?) -> some View {
        let shown = model.shown
        let rect = shown ? L.art : model.originRect
        let radius = rect.width * (shown ? 0.06 : 0.2)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if model.vinyl && shown {
                SpinningDisc(image: art, playing: music.isPlaying)
                    .transition(.opacity.combined(with: .scale(scale: 0.82)))
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.3), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note")
                        .font(.system(size: rect.width * 0.36, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    if art == nil {
                        EmptyView()
                    }
                    // لمعة تتحرك ويه ميلان الغلاف
                    LinearGradient(colors: [.white.opacity(0.28), .clear, .clear],
                                   startPoint: UnitPoint(x: 0.5 - tilt.width * 0.5, y: 0 - tilt.height * 0.3),
                                   endPoint: UnitPoint(x: 0.5 + tilt.width * 0.5, y: 0.8))
                        .opacity(shown ? 0.55 + abs(tilt.width) * 0.3 : 0)
                        .blendMode(.screen)
                }
                .clipShape(shape)
                .opacity(art == nil ? 1 : 0)
                .background {
                    // الغلاف نفسه: طبقة Core Animation بالدقة الكاملة (واضح) وينبض ويه الضربة
                    if let art {
                        CoverArt(image: art, corner: shown ? 0.06 : 0.2, shadow: shown, intensity: model.intensityValue,
                                 glow: ArtPalette.extract(from: art).blobs.first ?? .clear,
                                 reflection: model.reflection)
                    }
                }
                .overlay {
                    // لمعة تتحرك ويه ميلان الغلاف
                    if art != nil {
                        LinearGradient(colors: [.white.opacity(0.26), .clear, .clear],
                                       startPoint: UnitPoint(x: 0.5 - tilt.width * 0.5, y: 0 - tilt.height * 0.3),
                                       endPoint: UnitPoint(x: 0.5 + tilt.width * 0.5, y: 0.8))
                            .opacity(shown ? 0.5 + abs(tilt.width) * 0.3 : 0)
                            .blendMode(.screen)
                            .clipShape(shape)
                            .allowsHitTesting(false)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.82)))
            }
        }
        .frame(width: rect.width, height: rect.height)
        // وقف مؤقت → الغلاف يصغر شوي (مثل Apple Music)
        .scaleEffect(shown && !music.isPlaying ? 0.9 : 1)
        .rotation3DEffect(.degrees(Double(-tilt.height) * 7), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(Double(tilt.width) * 7), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard shown, !Motion.screenReduced, !model.vinyl else { return }
            switch phase {
            case .active(let p):
                tilt = CGSize(width: (p.x / max(rect.width, 1) - 0.5) * 2, height: (p.y / max(rect.height, 1) - 0.5) * 2)
            case .ended:
                tilt = .zero
            }
        }
        .onTapGesture { music.togglePlayPause() }
        .position(x: rect.midX, y: rect.midY)
        .animation(Self.heroSpring, value: shown)
        .animation(Self.heroSpring, value: L)
        .animation(.spring(response: 0.5, dampingFraction: 0.78), value: model.vinyl)
        .animation(.spring(response: 0.45, dampingFraction: 0.7), value: music.isPlaying)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: tilt)
        .animation(.easeInOut(duration: 0.5), value: art.map(ObjectIdentifier.init))
        .help("Click to play / pause")
    }

    private var reflectionOn: Bool { model.reflection && !model.vinyl && music.artwork != nil }

    // MARK: الاسم والفنان

    private func info(_ L: NPLayout, accent: Color) -> some View {
        let u = L.u, shown = model.shown
        return VStack(spacing: 5 * u) {
            Text(lyrics.displayTitle.isEmpty ? music.title : lyrics.displayTitle)
                .font(.system(size: 25 * u, weight: .bold))
                .foregroundStyle(.white)
            Text(lyrics.displayArtist.isEmpty ? (music.artist.isEmpty ? music.album : music.artist) : lyrics.displayArtist)
                .font(.system(size: 16 * u, weight: .semibold))
                .foregroundStyle(accent.opacity(0.9))
            if !lyrics.hasLyrics, shown {
                Text(lyrics.status == .loading ? "Finding lyrics…" : "No synced lyrics for this version")
                    .font(.system(size: 12 * u, weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(.top, 2 * u)
                    .transition(.opacity)
            }
        }
        .lineLimit(1)
        .frame(width: max(L.art.width + 120 * u, 260))
        .shadow(color: .black.opacity(0.3), radius: 8)
        .id(music.title)
        .transition(.asymmetric(
            insertion: .modifier(active: BlurFade(active: true), identity: BlurFade(active: false)).combined(with: .offset(y: 16)),
            removal: .opacity.combined(with: .offset(y: -10))))
        .position(x: L.art.midX, y: L.art.maxY + (reflectionOn ? 80 : 58) * u)
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : 18)
        .animation(.spring(response: 0.55, dampingFraction: 0.85).delay(shown ? 0.28 : 0), value: shown)
        .animation(Self.heroSpring, value: L)
        .animation(.easeInOut(duration: 0.35), value: music.title)
    }

    // MARK: التحكم (يختفي لحاله)

    private func controls(_ L: NPLayout, accent: Color) -> some View {
        let u = L.u, visible = model.shown && model.controlsVisible
        return VStack(spacing: 16 * u) {
            WaveScrubber(music: music, u: u)
                .frame(width: max(L.art.width + 60 * u, 250))
            HStack(spacing: 30 * u) {
                ControlButton(symbol: "backward.fill", size: 19 * u) { music.previous() }
                ControlButton(symbol: music.isPlaying ? "pause.fill" : "play.fill", size: 30 * u) { music.togglePlayPause() }
                ControlButton(symbol: "forward.fill", size: 19 * u) { music.next() }
            }
            if volume.isAvailable {
                CCSlider(symbol: volume.isMuted ? "speaker.slash.fill" : "speaker.wave.3.fill",
                         variable: Double(volume.volume),
                         value: volume.isMuted ? 0 : Double(volume.volume)) { volume.setVolume(Float($0)) }
                    .frame(width: max(190 * u, 150), height: max(24 * u, 20))
            }
        }
        .position(x: L.art.midX, y: L.art.maxY + (reflectionOn ? 214 : 196) * u)
        .opacity(visible ? 1 : 0)
        .offset(y: visible ? 0 : 10)
        .allowsHitTesting(visible)
        .animation(.easeInOut(duration: 0.35), value: visible)
        .animation(Self.heroSpring, value: L)
    }

    private func topBar(_ L: NPLayout) -> some View {
        let visible = model.shown && model.controlsVisible
        return HStack(spacing: 7) {
            IslandIconButton(symbol: "textformat.size", size: 30, iconSize: 12, help: "Lyrics style: \(model.style.title)  (L)") {
                model.style = model.style.next
                model.flash("Lyrics: \(model.style.title)")
            }
            if lyrics.hasLyrics {
                HStack(spacing: 2) {
                    IslandIconButton(symbol: "minus", size: 24, iconSize: 9, help: "Lyrics earlier  ( [ )") { lyrics.nudge(-0.1) }
                    Text(lyrics.offsetLabel)
                        .font(.islandDigits(10.5))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 70)
                        .contentTransition(.numericText(value: lyrics.userOffset))
                    IslandIconButton(symbol: "plus", size: 24, iconSize: 9, help: "Lyrics later  ( ] )") { lyrics.nudge(0.1) }
                    IslandIconButton(symbol: "hand.tap.fill", size: 24, iconSize: 10, hoverFill: Color.green.opacity(0.65),
                                     help: "Tap when a line starts being sung (Return). If lyrics are far off: ⌥-click the line being sung. Do it again 30s later to fix the speed.") {
                        model.flash(lyrics.tapSync(elapsed: music.elapsed()))
                    }
                }
                .padding(3)
                .background(Capsule().fill(Theme.fill))
                .animation(Motion.micro, value: lyrics.userOffset)
            }
            if lyrics.hasLyrics {
                IslandIconButton(symbol: model.translate ? "character.bubble.fill" : "character.bubble", size: 30, iconSize: 12,
                                 hoverFill: model.translate ? Color.blue.opacity(0.7) : Theme.fillHover,
                                 help: "Arabic translation  (T)") { onTranslate() }
                IslandIconButton(symbol: "square.and.arrow.up", size: 30, iconSize: 12, help: "Copy a card of this line  (S)") { onShare(nil) }
            }
            IslandIconButton(symbol: "paintpalette.fill", size: 30, iconSize: 12, help: "Theme: \(model.theme.title)  (M)") {
                model.theme = model.theme.next
                model.flash("Theme: \(model.theme.title)")
            }
            IslandIconButton(symbol: "opticaldisc.fill", size: 30, iconSize: 12, help: "Vinyl / Cover  (V)") {
                model.vinyl.toggle()
            }
            IslandIconButton(symbol: "sparkles", size: 30, iconSize: 12, help: "Effects: \(model.intensityName)  (E)") {
                model.intensity = (model.intensity + 1) % 3
                model.flash("Effects: \(model.intensityName)")
            }
            IslandIconButton(symbol: model.floating ? "arrow.up.left.and.arrow.down.right" : "pip.enter",
                             size: 30, iconSize: 12, help: model.floating ? "Full Screen  (F)" : "Floating Window  (F)") { onToggleMode() }
            IslandIconButton(symbol: "xmark", size: 30, iconSize: 12, hoverFill: .red.opacity(0.75), help: "Close  (Esc)") { onClose() }
        }
        .padding(6)
        .background(Capsule().fill(.black.opacity(0.28)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 22)
        .padding(.top, model.floating ? 16 : 46)
        .opacity(visible ? 1 : 0)
        .offset(y: visible ? 0 : -8)
        .allowsHitTesting(visible)
        .animation(.easeInOut(duration: 0.3), value: visible)
    }

    // MARK: الزاوية: ساعة (وضع الاستراحة) + سرعة الأغنية

    private func cornerInfo(_ L: NPLayout) -> some View {
        let u = L.u
        return VStack(alignment: .leading, spacing: 8 * u) {
            if model.idleMode {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    VStack(alignment: .leading, spacing: 2 * u) {
                        Text(ctx.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                            .font(.system(size: 64 * u, weight: .thin, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                            .contentTransition(.numericText())
                        Text(ctx.date, format: .dateTime.weekday(.wide).day().month(.wide))
                            .font(.system(size: 15 * u, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .shadow(color: .black.opacity(0.3), radius: 10)
                }
                .transition(.opacity.combined(with: .offset(y: -10)))
            }
            if let bpm = groove.bpm, model.controlsVisible || model.idleMode {
                HStack(spacing: 5) {
                    Image(systemName: "metronome.fill").font(.system(size: 10, weight: .bold))
                    Text("\(bpm) BPM").font(.islandDigits(11))
                        .contentTransition(.numericText(value: Double(bpm)))
                }
                .foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(.black.opacity(0.28)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
                .transition(.opacity)
                .help("Song tempo — the background moves at this pace")
            }
        }
        .padding(.leading, 28 * u)
        .padding(.top, model.floating ? 18 : 48)
        .opacity(model.shown ? 1 : 0)
        .animation(.easeInOut(duration: 0.35), value: model.controlsVisible)
        .animation(.easeInOut(duration: 0.4), value: groove.bpm)
        .animation(.easeInOut(duration: 0.5), value: model.idleMode)
        .allowsHitTesting(false)
    }

    /// أغنية جديدة: كرت صغير يطلع تحت ويختفي
    @ViewBuilder private func songChange(_ size: CGSize, accent: Color) -> some View {
        ZStack {
            if let text = songCard {
                HStack(spacing: 10) {
                    if let art = music.artwork {
                        Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("NOW PLAYING").font(.system(size: 9.5, weight: .bold)).tracking(1.5).foregroundStyle(accent)
                        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    }
                }
                .padding(.leading, 8).padding(.trailing, 16).padding(.vertical, 8)
                .background(Capsule().fill(.black.opacity(0.45)))
                .overlay(Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
                .frame(maxWidth: min(size.width * 0.6, 520))
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.9)),
                                        removal: .opacity.combined(with: .offset(y: 12))))
            }
        }
        .frame(width: size.width)
        .position(x: size.width / 2, y: size.height - 96)
        .allowsHitTesting(false)
    }

    private func onTranslate() {
        model.translate.toggle()
        if !model.translate { model.flash("Translation off") }
        else if lyrics.isArabic { model.flash("Already in Arabic") }
        else { model.flash(lyrics.translations.isEmpty ? "Translating…" : "Translation on") }
    }

    /// معاينة بطاقة المشاركة (انسخت للحافظة)
    @ViewBuilder private func cardPreview(_ size: CGSize) -> some View {
        ZStack {
            if let img = model.cardPreview {
                Color.black.opacity(0.45)
                    .transition(.opacity)
                    .onTapGesture { model.cardPreview = nil }
                VStack(spacing: 14) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                        .frame(height: size.height * 0.62)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
                        .shadow(color: .black.opacity(0.55), radius: 40, y: 20)
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Copied — paste it anywhere")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(.black.opacity(0.55)))
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .frame(width: size.width, height: size.height)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: model.cardPreview != nil)
    }

    @ViewBuilder private func toast(_ size: CGSize) -> some View {
        ZStack {
            if let t = model.toast {
                Text(t)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                    .id(t)
                    .transition(.asymmetric(insertion: .scale(scale: 0.85).combined(with: .opacity), removal: .opacity))
            }
        }
        .frame(width: size.width, height: 40)
        .position(x: size.width / 2, y: size.height - 46)
        .animation(Motion.micro, value: model.toast)
        .allowsHitTesting(false)
    }
}

// MARK: - شريط التقدم بشكل موجة

/// شريط تقدم على شكل موجة الأغنية: الجزء اللي سمعته مرسوم من صوته الحقيقي، والباقي شكل تقريبي.
struct WaveScrubber: View {
    @ObservedObject var music: NowPlayingMonitor
    let u: CGFloat
    @State private var drag: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let duration = music.duration
            let el = drag ?? music.elapsed(at: ctx.date)
            let frac = duration > 0 ? el / duration : 0
            VStack(spacing: 5 * u) {
                GeometryReader { g in
                    Canvas { c, size in
                        let n = LoudnessRecorder.buckets
                        let gap: CGFloat = 2
                        let bw = max((size.width - gap * CGFloat(n - 1)) / CGFloat(n), 1)
                        let levels = LoudnessRecorder.shared.levels(for: music.title)
                        for i in 0..<n {
                            let h = max(3, size.height * levels[i])
                            let r = CGRect(x: CGFloat(i) * (bw + gap), y: (size.height - h) / 2, width: bw, height: h)
                            // العمود الحالي يتعبى جزئياً
                            let p = min(max(frac * Double(n) - Double(i), 0), 1)
                            c.fill(Path(roundedRect: r, cornerRadius: bw / 2), with: .color(.white.opacity(0.26)))
                            if p > 0 {
                                var clip = c
                                clip.clip(to: Path(CGRect(x: r.minX, y: 0, width: r.width * p, height: size.height)))
                                clip.fill(Path(roundedRect: r, cornerRadius: bw / 2), with: .color(.white))
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in drag = min(max(v.location.x / max(g.size.width, 1), 0), 1) * duration }
                        .onEnded { _ in
                            if let d = drag, duration > 0 { music.seek(to: d) }
                            drag = nil
                        })
                }
                .frame(height: max(30 * u, 20))
                .scaleEffect(y: hovering || drag != nil ? 1.15 : 1)
                HStack {
                    Text(ProgressBar.format(el))
                    Spacer()
                    Text("-" + ProgressBar.format(max(duration - el, 0)))
                }
                .font(.islandDigits(max(11 * u, 9.5), weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
            }
            .opacity(duration > 0 ? 1 : 0.35)
        }
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
    }
}

/// يسجل قوة صوت الأغنية وهي تشتغل (حتى شريط التقدم يرسم موجتها الحقيقية)
final class LoudnessRecorder: PulseReceiver {
    static let shared = LoudnessRecorder()
    static let buckets = 64
    /// (مفتاح الأغنية، وين وصلنا ٠…١)
    var position: (() -> (key: String, fraction: Double)?)?
    private var key = ""
    private var recorded = [Float](repeating: 0, count: LoudnessRecorder.buckets)
    private var seedKey = ""
    private var seeded = [Double](repeating: 0.4, count: LoudnessRecorder.buckets)

    private init() { AudioPulse.shared.add(self) }

    func pulse(bands: [Float], bass: Float, beat: Bool) {
        guard let p = position?() else { return }
        if p.key != key { key = p.key; recorded = [Float](repeating: 0, count: Self.buckets) }
        let i = min(max(Int(p.fraction * Double(Self.buckets)), 0), Self.buckets - 1)
        let v = bands.reduce(0, +) / Float(max(bands.count, 1))
        recorded[i] = recorded[i] == 0 ? v : recorded[i] * 0.85 + v * 0.15
    }

    func pulseEnded() {}

    func levels(for title: String) -> [Double] {
        if title != seedKey {
            seedKey = title
            var s = UInt64(truncatingIfNeeded: title.hashValue) | 1
            func rnd() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s % 10_000) / 10_000 }
            let a = rnd() * 6, b = rnd() * 6
            seeded = (0..<Self.buckets).map { i in
                let x = Double(i)
                var v = 0.32 + 0.38 * abs(sin(x * 0.33 + a) * sin(x * 0.11 + b)) + rnd() * 0.2
                // بداية ونهاية الأغنية أهدأ
                let edge = min(x, Double(Self.buckets - 1) - x)
                if edge < 4 { v *= 0.45 + edge * 0.14 }
                return min(v, 1)
            }
        }
        guard title == key else { return seeded }
        return (0..<Self.buckets).map { recorded[$0] > 0 ? min(0.2 + Double(recorded[$0]) * 0.95, 1) : seeded[$0] }
    }
}
