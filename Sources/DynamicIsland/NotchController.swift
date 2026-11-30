import AppKit
import NaturalLanguage
import Speech
import SwiftUI
import Combine

/// نافذة شفافة فوق شريط القوائم، ما تاخذ الفوكس من التطبيقات الثانية.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .mainMenu + 3
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

extension NSScreen {
    /// حجم النوتش الحقيقي، أو nil إذا الشاشة ما فيها نوتش.
    var notchSize: CGSize? {
        guard safeAreaInsets.top > 0,
              let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea else { return nil }
        return CGSize(width: frame.width - left.width - right.width, height: safeAreaInsets.top)
    }

    static var notchScreen: NSScreen? {
        NSScreen.screens.first { $0.notchSize != nil } ?? NSScreen.main
    }
}

/// يدير النافذة وحركة الماوس ويربط البطارية بالجزيرة.
final class NotchController {
    private var panel: NotchPanel!
    private let vm: IslandViewModel
    private let battery = BatteryMonitor()
    private let music = NowPlayingMonitor()
    private let volume = VolumeMonitor()
    private let brightness = BrightnessMonitor()
    private let keyTap = MediaKeyTap()
    private let notifications = NotificationMonitor()
    private let shelf = ShelfStore()
    private let timer = TimerStore()
    private let calendar = CalendarStore()
    private let recorder = RecordingMonitor()
    private let extras = ExtrasHub()
    private let screenshots = ScreenshotWatcher()
    private let vpn = VPNMonitor()
    private var keyboardBefore: Float = 0.5
    /// آخر أغنية سوينا لها كرت البداية
    private var lastIntroTitle = ""
    private let lyrics = LyricsStore()
    private lazy var lockLyrics = LockScreenLyrics(music: music, lyrics: lyrics)
    private lazy var nowPlaying = NowPlayingScreen(music: music, lyrics: lyrics, volume: volume)
    private lazy var aligner = LyricAligner(music: music, lyrics: lyrics)
    private var featureLog: (([AudioFeature]) -> Void)?
    private let listener = LyricListener()
    // سحب الملفات
    private var dragWatch: Timer?
    private var dragCountAtDown = 0
    private var fileDragActive = false
    // إيماءات الإصبعين
    private var swipeDX: CGFloat = 0
    private var swipeDY: CGFloat = 0
    private var swipeHandled = false
    private var lastScroll = Date.distantPast
    private var hoverOpenWork: DispatchWorkItem?
    private var hoverEnterWork: DispatchWorkItem?
    private var hoverArmed = false
    /// آخر سماعة خارجية (حتى نعرف اسمها لما تنفصل)
    private var lastOutput: (name: String, symbol: String)?
    private var headphonesShownAt = Date.distantPast
    private var lastPowerChange = Date.distantPast
    private var appBeforeReply: NSRunningApplication?
    private var termSource: DispatchSourceSignal?
    func stop() { notifications.restoreWindow() }
    private var cancellables = Set<AnyCancellable>()
    private var musicHide: DispatchWorkItem?
    private var monitors: [Any] = []
    private var closeWork: DispatchWorkItem?
    private var screen: NSScreen

    init() {
        screen = NSScreen.notchScreen ?? NSScreen.screens[0]
        vm = IslandViewModel(notchSize: screen.notchSize ?? CGSize(width: 190, height: 32))
    }

    func start() {
        panel = NotchPanel(contentRect: .zero)
        let root = IslandView(vm: vm, battery: battery, music: music, volume: volume, brightness: brightness,
                              notifications: notifications, shelf: shelf, timer: timer,
                              calendar: calendar, recorder: recorder, extras: extras)
        let host = NSHostingView(rootView: root)
        host.wantsLayer = true
        host.layer?.backgroundColor = .clear
        panel.contentView = host
        layoutPanel()
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()

        // الماوس فوق التطبيقات الثانية (حركة + ضغط برّا الجزيرة يسكّرها)
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown], handler: { [weak self] e in
            guard let self else { return }
            if e.type == .leftMouseDown { self.beginDragWatch() }
            if e.type == .leftMouseDown || e.type == .rightMouseDown {
                if self.vm.isOpen && !self.openRect.contains(NSEvent.mouseLocation) { self.vm.close() }
                if self.vm.isReplying { self.vm.cancelReply() }   // ضغطة برّا = إلغاء الرد
                if self.vm.isSelecting { self.vm.endSelecting() }
            }
            self.handleMouse()
        }) { monitors.append(m) }
        // الماوس فوق الجزيرة نفسها — الضغط يفتحها
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .scrollWheel], handler: { [weak self] e in
            guard let self else { return e }
            if e.type == .scrollWheel { return self.handleSwipe(e) ? nil : e }
            if e.type == .leftMouseDown, !self.vm.isOpen, self.vm.isHovering {
                // الإشعار يتعامل مع الضغط بنفسه (فتح المحادثة أو زر الرد)
                if self.vm.isShowingNotification { return e }
                // التسجيل: زر الإيقاف بالواجهة يتعامل مع الضغط (والباقي يفتح الجزيرة)
                if case .recording = self.vm.activity { return e }
                // لقطة الشاشة: أزرارها وسحب الصورة بالواجهة نفسها
                if self.vm.activity?.isScreenshot == true { return e }
                // تنبيه موعد: الضغط يدخلك الاجتماع (أو يفتح التقويم)
                if case .event(let ev, _) = self.vm.activity {
                    CalendarStore.open(ev)
                    self.vm.clearTransient()
                    return nil
                }
                self.vm.open()
                return nil
            }
            self.handleMouse()
            return e
        }) { monitors.append(m) }

        battery.onPluggedChange = { [weak self] plugged in
            guard let self else { return }
            self.lastPowerChange = Date()
            // لو شريط السطوع طالع بسبب الشاحن، الشحن ياخذ مكانه
            self.vm.showTransient(.power(plugged: plugged, level: self.battery.level), duration: 3.5)
        }
        battery.onLow = { [weak self] level in
            guard Feature.batteryAlerts.isOn else { return }
            self?.vm.showTransient(.alert(IslandAlert(symbol: level <= 10 ? "battery.0percent" : "battery.25percent",
                                                     tint: .red, leading: "Low Battery",
                                                     trailing: "\(level)%")), duration: 4)
        }
        battery.onFull = { [weak self] in
            guard Feature.batteryAlerts.isOn else { return }
            self?.vm.showTransient(.alert(IslandAlert(symbol: "battery.100percent.bolt", tint: .green,
                                                     leading: "Fully Charged", trailing: "100%")), duration: 4)
        }

        // شريط الصوت/السطوع لما تضغط أزرار الكيبورد
        volume.onExternalChange = { [weak self] in
            self?.vm.showTransient(.volume, duration: 1.6)
        }
        brightness.onExternalChange = { [weak self] big in
            guard let self else { return }
            // أزرار الكيبورد نلتقطها ونعرض الشريط منها مباشرة — فأي تغيير ثاني (الشاحن، السطوع التلقائي) نتجاهله
            if self.keyTap.isActive && Feature.replaceHUD.isOn { return }
            // الماك يغيّر السطوع لحاله لما توصل/تفصل الشاحن — مو المستخدم
            if Date().timeIntervalSince(self.lastPowerChange) < 8 { return }
            let hudVisible = self.vm.transient == .volume || self.vm.transient == .brightness
            guard big || hudVisible else { return }
            self.vm.showTransient(.brightness, duration: 1.6)
        }

        // نلتقط أزرار الكيبورد حتى يطلع شريط الجزيرة بس (بدون HUD أبل)
        keyTap.handler = { [weak self] key, fine in
            guard Feature.replaceHUD.isOn else { return false }   // نخلي النظام يتصرف
            return self?.handleKey(key, fine: fine) ?? false
        }
        keyTap.start()

        vm.onDropFiles = { [weak self] urls in self?.handleDrop(urls) }

        // التقويم: تنبيه قبل الموعد بخمس دقايق
        calendar.onReminder = { [weak self] ev, minutes in
            guard Feature.calendar.isOn else { return }
            Haptics.play(.notify)
            self?.vm.showTransient(.event(ev, minutesLeft: minutes), duration: 12)
        }
        if Feature.calendar.isOn { calendar.start() }

        // علامة التسجيل: الشاشة أولوية، بعدها المايك
        recorder.$screenSince.combineLatest(recorder.$micSince)
            .map { screen, mic -> RecordingKind? in
                if screen != nil && Feature.screenRecording.isOn { return .screen }
                if mic != nil && Feature.micIndicator.isOn { return .mic }
                return nil
            }
            .removeDuplicates()
            .sink { [weak self] kind in
                guard let self else { return }
                if kind == .screen { Haptics.play(.notify) }
                let ending = kind == nil && self.vm.recording != nil
                self.vm.endActivity({ self.vm.recording = kind }, ending: ending)
            }
            .store(in: &cancellables)
        recorder.start()
        vm.onEndCall = { [weak self] in
            guard let self else { return }
            guard let app = self.recorder.micApp else { self.vm.finishEndingCall(); return }
            let pressed = CallController.endCall(app)
            // إذا بعد ثانية المايك لسه شغال → نجرب نقرة حقيقية على الزر
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if self.recorder.micSince != nil, pressed { _ = CallController.clickFallback(app) }
            }
            // نتأكد بعد لحظة إن المايك وقف (يعني المكالمة فعلاً انتهت)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                self.vm.finishEndingCall()
                if self.recorder.micSince == nil {
                    self.vm.showTransient(.alert(IslandAlert(symbol: "phone.down.fill", tint: .red,
                                                             leading: "Call Ended", trailing: "✓")), duration: 2.5)
                } else {
                    // ما قدرنا — نفتح التطبيق حتى يسدها المستخدم بنفسه
                    NSRunningApplication(processIdentifier: app.pid)?.activate()
                    self.vm.showTransient(.alert(IslandAlert(symbol: "exclamationmark.triangle.fill", tint: .orange,
                                                             leading: pressed ? "Check \(app.name)" : "End it in \(app.name)",
                                                             trailing: "")), duration: 3)
                }
            }
        }
        vm.onStopRecording = { [weak self] in
            guard let self else { return }
            self.recorder.stopScreenRecording { ok in
                self.vm.finishStoppingRecording()
                if ok {
                    self.vm.showTransient(.alert(IslandAlert(symbol: "stop.circle.fill", tint: .red,
                                                             leading: "Recording Stopped", trailing: "✓")), duration: 2.5)
                } else {
                    // تسجيل من برنامج ثاني (OBS مثلاً) ما يوقف بالاختصار
                    self.vm.showTransient(.alert(IslandAlert(symbol: "exclamationmark.triangle.fill", tint: .orange,
                                                             leading: "Stop it in your recorder", trailing: "")), duration: 3.5)
                }
            }
        }

        // السماعات: لما تتصل سماعة (بلوتوث) نعرضها مع البطارية، ولما تنفصل ننبه
        volume.$deviceName.removeDuplicates().dropFirst().sink { [weak self] name in
            guard let self else { return }
            // جهاز الصوت تغيّر → نعيد ربط تحليل الإيقاع عليه، ونقرا تأخير السماعة الجديدة
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                AudioPulse.shared.restart()
                self.updateOutputLatency()
            }
            guard Feature.headphones.isOn, !name.isEmpty else { return }
            let builtIn = self.volume.isBuiltIn
            let symbol = VolumeMonitor.symbol(for: name, builtIn: builtIn)
            defer { self.lastOutput = builtIn ? nil : (name, symbol) }
            if builtIn {
                // رجعنا لسماعات الماك → السماعة انفصلت
                if let prev = self.lastOutput {
                    self.vm.showTransient(.headphones(HeadphoneBattery(name: prev.name, symbol: prev.symbol,
                                                                       disconnected: true)), duration: 3)
                }
                return
            }
            diag("headphones: connected")
            // الكرت يطلع فوراً (قبل نافذة أبل) ويغطيها، والبطارية تنضاف لما توصل
            self.headphonesShownAt = Date()
            self.vm.showTransient(.headphones(HeadphoneBattery(name: name, symbol: symbol)), duration: 5.5)
            self.showHeadphones(name: name, symbol: symbol, attempt: 0)
        }.store(in: &cancellables)

        // المؤقت: يظهر جنب النوتش وهو شغال، وينبهك لما يخلص
        timer.$kind.map { $0 != nil }.removeDuplicates().sink { [weak self] on in
            guard let self else { return }
            self.vm.endActivity({ self.vm.timerActive = on }, ending: !on && self.vm.timerActive)
        }.store(in: &cancellables)
        timer.onFinished = { [weak self] in
            for i in 0..<3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.9) { NSSound(named: "Glass")?.play() }
            }
            Haptics.play(.notify)
            self?.vm.showTransient(.alert(IslandAlert(symbol: "timer", tint: .orange, leading: "Timer Done",
                                                     trailing: "00:00")), duration: 6)
        }
        // الرف: عدد الملفات يحدد حجم الجزيرة المفتوحة
        shelf.$items.map(\.count).removeDuplicates().sink { [weak self] c in
            self?.vm.shelfCount = c
        }.store(in: &cancellables)

        // الإشعارات
        notifications.onNew = { [weak self] n in
            guard Feature.notifications.isOn else { return }
            self?.vm.enqueue(n)
        }
        vm.onActivateNotification = { [weak self] n in self?.notifications.activate(n) }
        vm.onSendReply = { [weak self] n, text, done in
            guard let self else { done(false); return }
            self.notifications.reply(to: n, text: text, completion: done)
        }
        // تحديد نص الرسالة: النافذة تاخذ الماوس والكيبورد (⌘C / ⌘A)، وبعدين نرجعها للتطبيق اللي كنت بيه
        vm.onSelectModeChange = { [weak self] on in
            guard let self else { return }
            if on {
                self.panel.ignoresMouseEvents = false
                if self.appBeforeReply == nil { self.appBeforeReply = NSWorkspace.shared.frontmostApplication }
                NSApp.activate(ignoringOtherApps: true)
                self.panel.makeKeyAndOrderFront(nil)
            } else {
                self.panel.resignKey()
                self.updateMouseCapture()
                if let prev = self.appBeforeReply, prev.bundleIdentifier != Bundle.main.bundleIdentifier { prev.activate() }
                self.appBeforeReply = nil
            }
        }
        vm.onReplyModeChange = { [weak self] on in
            guard let self else { return }
            if on {
                self.panel.ignoresMouseEvents = false
                self.appBeforeReply = NSWorkspace.shared.frontmostApplication
                if let n = self.vm.replyingTo { self.notifications.prepareReply(for: n) }
                // خانة رد أبل ممكن تاخذ الكيبورد — نفعّل الجزيرة حتى الكتابة تروح لها
                let focus = {
                    NSApp.activate(ignoringOtherApps: true)
                    self.panel.makeKeyAndOrderFront(nil)
                }
                focus()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: focus)
            } else {
                self.notifications.endReply()
                self.panel.resignKey()
                self.updateMouseCapture()
                // نرجّع الكيبورد للتطبيق اللي كنت فيه
                if let prev = self.appBeforeReply, prev.bundleIdentifier != Bundle.main.bundleIdentifier {
                    prev.activate()
                }
                self.appBeforeReply = nil
            }
        }
        notifications.start()
        // لو انقفل التطبيق نرجّع نافذة الإشعارات لمكانها
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            self?.notifications.restoreWindow()
            exit(0)
        }
        term.resume()
        termSource = term
        vm.$isHovering.removeDuplicates().sink { [weak self] h in
            self?.vm.pauseNotification(h)
            self?.vm.holdTransient(h)
        }.store(in: &cancellables)

        startExtras()
        _ = lockLyrics   // يبدأ يراقب قفل الشاشة
        vm.onOpenNowPlaying = { [weak self] in self?.openNowPlaying() }
        nowPlaying.startIdleWatch()
        // الكلمات طابقت → نعرف الاسم والفنان المضبوطين، نجرب نجيب الغلاف الواضح بيهم
        lyrics.$status.removeDuplicates().sink { [weak self] st in
            guard let self, st == .found else { return }
            DispatchQueue.main.async {
                guard self.music.hasTrack, !self.lyrics.displayTitle.isEmpty else { return }
                ArtworkUpgrader.upgrade(music: self.music, fromBrowser: true,
                                        hint: (self.lyrics.displayTitle, self.lyrics.displayArtist))
            }
        }.store(in: &cancellables)
        startAlignLog()
        updateOutputLatency()
        // المزامنة بالسمع: الماك يتعرّف على الكلمات المغنّاة (على الجهاز) ونطابقها ويه نص الكلمات
        var speechLog: FileHandle?
        if let path = UserDefaults.standard.string(forKey: "speechLog"), !path.isEmpty {   // (تطوير) نسجل اللي ينسمع
            FileManager.default.createFile(atPath: path, contents: nil)
            speechLog = FileHandle(forWritingAtPath: path)
        }
        listener.onWords = { [weak self] words in
            guard let self else { return }
            self.aligner.heard(words)
            if let h = speechLog {
                var s = "--- \(self.lyrics.displayTitle) auto=\(self.lyrics.autoOffset)\n"
                for w in words { s += String(format: "%.2f\t%@\n", self.music.elapsed(at: w.date), w.text) }
                h.write(s.data(using: .utf8)!)
            }
        }
        music.$isPlaying.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateListening() }
        }.store(in: &cancellables)
        lyrics.$lines.map(\.count).removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateListening() }
        }.store(in: &cancellables)
        // المزامنة التلقائية: خصائص الصوت تروح لمحلل التزامن
        AudioPulse.shared.onFeatures = { [weak self] batch in
            self?.aligner.ingest(batch)
            self?.featureLog?(batch)
        }

        // النافذة تستقبل الماوس بس لما الجزيرة مفتوحة أو تحت المؤشر
        vm.onChange = { [weak self] in self?.updateMouseCapture() }

        // نشاط الموسيقى: يظهر وقت التشغيل، ويختفي بعد ٨ ثواني من الإيقاف المؤقت
        music.$isPlaying.combineLatest(music.$title)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] playing, title in
                guard let self else { return }
                self.updateMusicActivity(playing: playing, hasTrack: !title.isEmpty)
                self.showSongIntro(playing: playing, title: title)
                // الكلمات: نجيبها للأغنية الجديدة (بعد ما تكمل باقي معلوماتها)، ونحدّث شاشة القفل
                DispatchQueue.main.async { self.refreshLyrics() }
                // تحليل الإيقاع يشتغل بس والموسيقى شغالة
                if playing && Feature.beatSync.isOn && Feature.music.isOn { AudioPulse.shared.start() }
                else { AudioPulse.shared.stop() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.screen = NSScreen.notchScreen ?? NSScreen.screens[0]
            self.vm.notchSize = self.screen.notchSize ?? CGSize(width: 190, height: 32)
            self.layoutPanel()
        }
    }

    private func handleKey(_ key: MediaKeyTap.Key, fine: Bool) -> Bool {
        let step: Float = fine ? 1 / 64 : 1 / 16
        switch key {
        case .volumeUp, .volumeDown, .mute:
            guard volume.isAvailable else { return false } // نخلي النظام يتصرف (مثلاً HDMI)
            switch key {
            case .mute: volume.setMuted(!volume.isMuted)
            case .volumeUp: volume.setVolume(Self.stepped(volume.isMuted ? 0 : volume.volume, by: step))
            default: volume.setVolume(Self.stepped(volume.volume, by: -step))
            }
            if case .volumeUp = key, volume.volume >= 1, !volume.isMuted { vm.bumpEdge(up: true) }
            if case .volumeDown = key, volume.volume <= 0 || volume.isMuted { vm.bumpEdge(up: false) }
            vm.showTransient(.volume, duration: 1.8)
        case .keyboardUp, .keyboardDown, .keyboardToggle:
            let kb = extras.keyboard
            guard Feature.keyboardLight.isOn, kb.isAvailable else { return false }
            let before = kb.level
            switch key {
            case .keyboardToggle:
                if before > 0.01 { keyboardBefore = before; kb.set(0) } else { kb.set(max(keyboardBefore, 1 / 16)) }
            case .keyboardUp:
                kb.set(Self.stepped(before, by: step))
                if before >= 0.999 { vm.bumpEdge(up: true) }
            default:
                kb.set(Self.stepped(before, by: -step))
                if before <= 0.001 { vm.bumpEdge(up: false) }
            }
            vm.showTransient(.keyboard, duration: 1.8)
        case .brightnessUp, .brightnessDown:
            guard brightness.isAvailable else { return false }
            let before = brightness.brightness
            brightness.setBrightness(Self.stepped(before, by: key == .brightnessUp ? step : -step))
            if key == .brightnessUp && before >= 0.999 { vm.bumpEdge(up: true) }
            if key == .brightnessDown && before <= 0.001 { vm.bumpEdge(up: false) }
            vm.showTransient(.brightness, duration: 1.8)
        }
        return true
    }

    // MARK: - الإضافات (لقطات الشاشة، الحافظة، Caps Lock، VPN، الكيبورد، الطقس)

    private func startExtras() {
        // لقطة شاشة جديدة → كرت صغير بالجزيرة
        screenshots.onNew = { [weak self] url in
            guard let self, Feature.screenshots.isOn else { return }
            diag("screenshot: \(url.lastPathComponent)")
            Haptics.play(.notify)
            self.vm.showTransient(.screenshot(url), duration: 7)
        }
        screenshots.start()

        if Feature.clipboard.isOn { extras.clipboard.start() }
        if Feature.weather.isOn { extras.weather.start() }

        // Caps Lock: يبين جنب النوتش طول ما هو شغال
        let updateCaps = { [weak self] in
            guard let self else { return }
            let on = Feature.capsLock.isOn && CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
            guard on != self.vm.capsLock else { return }
            if on { Haptics.play(.step) }
            self.vm.endActivity({ self.vm.capsLock = on }, ending: !on)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { _ in updateCaps() }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { e in updateCaps(); return e }) { monitors.append(m) }
        updateCaps()

        // VPN
        vpn.onChange = { [weak self] on, name in
            guard Feature.vpn.isOn else { return }
            self?.vm.showTransient(.alert(IslandAlert(symbol: on ? "lock.shield.fill" : "shield.slash.fill",
                                                     tint: on ? .green : .orange,
                                                     leading: name,
                                                     trailing: on ? "Connected" : "Off")), duration: 3)
        }
        vpn.start()

        // إضاءة الكيبورد من مركز التحكم
        extras.keyboard.onExternalChange = { [weak self] in
            guard Feature.keyboardLight.isOn else { return }
            self?.vm.showTransient(.keyboard, duration: 1.6)
        }
        extras.keyboard.startWatching()
    }

    /// يقرّب لأقرب درجة (مثل النظام: ١٦ درجة، أو ٦٤ مع Shift+Option).
    private static func stepped(_ value: Float, by step: Float) -> Float {
        let steps = (value / abs(step)).rounded() + (step > 0 ? 1 : -1)
        return min(max(steps * abs(step), 0), 1)
    }

    private static let musicApps: Set<String> = ["com.spotify.client", "com.apple.Music", "com.apple.podcasts",
                                                  "com.apple.iTunes", "com.tidal.desktop", "com.deezer.deezer-desktop"]

    /// الغلاف يطير من مكانه بالجزيرة لشاشة Now Playing
    private func openNowPlaying() {
        guard Feature.nowPlayingScreen.isOn, music.hasTrack else { return }
        // مكان الغلاف على الشاشة (إحداثيات الواجهة من فوق → إحداثيات الشاشة من تحت)
        let r = vm.artFrame, pf = panel.frame
        let origin: CGRect? = r.width > 1 && vm.isOpen
            ? CGRect(x: pf.minX + r.minX, y: pf.maxY - r.maxY, width: r.width, height: r.height) : nil
        refreshLyrics()
        nowPlaying.open(from: origin)
        vm.artHover = false
        vm.close()
    }

    /// نسمع بس والأغنية شغالة وإلها كلمات، وبلغة الأغنية (لو موديلها منزّل على الجهاز)
    private func updateListening() {
        guard Feature.autoSync.isOn, music.isPlaying, lyrics.hasLyrics else { listener.stop(); return }
        let sample = lyrics.lines.prefix(40).map(\.text).joined(separator: "\n")
        let lang = NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue ?? "en"
        listener.start(locale: Locale(identifier: lang == "en" ? "en-US" : lang))
    }

    /// تأخير السماعة (بلوتوث…) ينطرح تلقائياً من توقيت الكلمات
    private func updateOutputLatency() {
        let l = (OutputLatency.seconds() * 100).rounded() / 100
        if abs(l - lyrics.outputLatency) >= 0.01 {
            lyrics.outputLatency = l
            diag("sync: output latency \(Int(l * 1000)) ms (\(volume.deviceName))")
        }
    }

    /// (تطوير) يسجل خصائص الصوت ووقت الأغنية بملف — لتصميم المزامنة التلقائية
    private var alignLog: FileHandle?
    private func startAlignLog() {
        guard let path = UserDefaults.standard.string(forKey: "alignLog"), !path.isEmpty else { return }
        FileManager.default.createFile(atPath: path, contents: nil)
        alignLog = FileHandle(forWritingAtPath: path)
        func songID() -> Int { abs(self.lyrics.translationKey.hashValue % 100_000) }
        featureLog = { [weak self] batch in
            guard let self, let h = self.alignLog else { return }
            let id = songID()
            var s = ""
            for f in batch {
                s += String(format: "%.3f,%.3f,%.6f,%.6f,%.6f,%.6f,%d,%.6f\n", f.date.timeIntervalSince1970,
                            self.music.elapsed(at: f.date), f.vocal, f.flux, f.low, f.total, id, f.side)
            }
            h.write(s.data(using: .utf8)!)
        }
        lyrics.$lines.sink { [weak self] lines in
            guard let self, !lines.isEmpty else { return }
            DispatchQueue.main.async {
                let arr = lines.map { ["t": $0.time, "end": $0.end, "n": $0.words.count, "text": $0.text] as [String: Any] }
                try? JSONSerialization.data(withJSONObject: arr).write(to: URL(fileURLWithPath: path + ".\(songID()).json"))
            }
        }.store(in: &cancellables)
    }

    private func refreshLyrics() {
        if music.hasTrack {
            ArtworkUpgrader.upgrade(music: music, fromBrowser: !Self.musicApps.contains(music.appBundleID ?? ""))
        }
        guard Feature.lockLyrics.isOn || Feature.nowPlayingScreen.isOn, music.hasTrack else { lockLyrics.update(); return }
        let fromBrowser = !Self.musicApps.contains(music.appBundleID ?? "")
        lyrics.load(title: music.title, artist: music.artist, album: music.album,
                    duration: music.duration, fromBrowser: fromBrowser)
        lockLyrics.update()
    }

    /// أغنية جديدة بدت تشتغل (من أي مكان: يوتيوب بالمتصفح، Spotify، Music…) → كرت البداية
    private func showSongIntro(playing: Bool, title: String) {
        guard playing, !title.isEmpty, title != lastIntroTitle,
              Feature.music.isOn, Feature.musicIntro.isOn else { return }
        lastIntroTitle = title
        // ما نقاطع: الجزيرة مفتوحة، إشعار، أو شريط صوت/سطوع
        guard !vm.isOpen, !vm.isShowingNotification, vm.transient?.isLevelHUD != true, !vm.isDropTarget else { return }
        diag("music: intro for new track")
        // ننتظر لحظة حتى يوصل الغلاف ولونه
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.music.isPlaying, self.music.title == title, !self.vm.isOpen else { return }
            self.vm.showTransient(.nowPlaying, duration: 3.6)
        }
    }

    private func updateMusicActivity(playing: Bool, hasTrack: Bool) {
        musicHide?.cancel()
        guard Feature.music.isOn else { vm.musicActive = false; return }
        if playing && hasTrack {
            vm.musicActive = true
        } else if !hasTrack {
            vm.musicActive = false
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.vm.endActivity({ self.vm.musicActive = false }, ending: self.vm.musicActive)
            }
            musicHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        }
    }

    /// النافذة ثابتة الحجم (أكبر من الجزيرة المفتوحة) ومثبتة أعلى منتصف الشاشة.
    private func layoutPanel() {
        let w = vm.maxOpenSize.width + 80
        let h = vm.maxOpenSize.height + 40
        let f = screen.frame
        panel.setFrame(NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h), display: true)
    }

    private var openRect: CGRect {
        let f = screen.frame, s = vm.openSize
        return CGRect(x: f.midX - s.width / 2 - 20, y: f.maxY - s.height - 12, width: s.width + 40, height: s.height + 14)
    }

    /// بطارية السماعة تتأخر شوي بعد الاتصال — نحاول كم مرة، وإذا ما لقينا نعرض "متصلة" بدون نسب.
    private func showHeadphones(name: String, symbol: String, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.4 : 1.2)) { [weak self] in
            AirPodsMonitor.battery(forDeviceNamed: name, symbol: symbol) { b in
                guard let self else { return }
                if let b {
                    // نكمّل الكرت بالبطارية — ويبقى لين ما تخلص نافذة أبل (~٥.٥ ثانية من الاتصال) وثانيتين على الأقل
                    let elapsed = Date().timeIntervalSince(self.headphonesShownAt)
                    self.vm.showTransient(.headphones(b), duration: max(5.5 - elapsed, 2.5))
                } else if attempt < 3 {
                    self.showHeadphones(name: name, symbol: symbol, attempt: attempt + 1)
                } else {
                    diag("headphones: no battery info")
                }
            }
        }
    }

    // MARK: - إيماءات الإصبعين

    /// يجمع حركة الإصبعين على الجزيرة ويحولها لأوامر. يرجع true إذا استخدمنا الحدث.
    private func handleSwipe(_ e: NSEvent) -> Bool {
        guard Feature.gestures.isOn, e.hasPreciseScrollingDeltas else { return false }
        // بداية إيماءة جديدة (أو توقف بين حركتين) → نصفّر العداد
        if e.phase == .began || Date().timeIntervalSince(lastScroll) > 0.4 {
            swipeDX = 0; swipeDY = 0; swipeHandled = false
        }
        lastScroll = Date()
        if e.momentumPhase != [] { return !vm.isOpen }   // نتجاهل الاندفاع بعد الإيماءة
        swipeDX += e.scrollingDeltaX
        swipeDY += e.scrollingDeltaY
        let ended = e.phase == .ended || e.phase == .cancelled
        defer { if ended { swipeDX = 0; swipeDY = 0; swipeHandled = false } }
        guard !swipeHandled else { return !vm.isOpen }

        let threshold: CGFloat = 45
        let horizontal = abs(swipeDX) > abs(swipeDY) * 1.3
        if horizontal && abs(swipeDX) > threshold {
            // يمين/يسار: الأغنية (وقت الموسيقى) أو مسح الإشعار
            if vm.isShowingNotification {
                swipeHandled = true; vm.dismissNotification(); return true
            }
            if music.hasTrack && (vm.activity == .music || vm.isOpen) {
                swipeHandled = true
                // الأصابع لليسار = التالية (مثل تقليب الصفحات)
                swipeDX < 0 ? music.next() : music.previous()
                Haptics.play(.step)
                return true
            }
        } else if !horizontal && abs(swipeDY) > threshold {
            if swipeDY < 0 {
                // لتحت: تفتح الجزيرة
                if !vm.isOpen && !vm.isShowingNotification { swipeHandled = true; vm.open(); return true }
            } else {
                // لفوق: تسكّر الجزيرة أو تمسح الإشعار
                if vm.isShowingNotification { swipeHandled = true; vm.dismissNotification(); return true }
                if vm.isOpen && !vm.isReplying { swipeHandled = true; vm.close(); return true }
            }
        }
        return !vm.isOpen
    }

    // MARK: - سحب الملفات للنوتش

    /// مع كل ضغطة ماوس نراقب: إذا بدأ سحب ملفات (لوحة السحب تغيّرت) ووصل المؤشر قرب النوتش → وضع الإفلات.
    private func beginDragWatch() {
        guard Feature.shelf.isOn else { return }
        dragCountAtDown = NSPasteboard(name: .drag).changeCount
        fileDragActive = false
        dragWatch?.invalidate()
        dragWatch = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let pressed = NSEvent.pressedMouseButtons & 1 != 0
            if !pressed {
                t.invalidate()
                // نعطي SwiftUI وقت يستلم الإفلات
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    self.fileDragActive = false
                    self.vm.setDropTarget(false)
                    self.updateMouseCapture()
                }
                return
            }
            if !self.fileDragActive {
                let pb = NSPasteboard(name: .drag)
                guard pb.changeCount != self.dragCountAtDown,
                      pb.types?.contains(.fileURL) == true else { return }
                self.fileDragActive = true
            }
            let p = NSEvent.mouseLocation, f = self.screen.frame
            let zoneW: CGFloat = self.vm.isOpen ? self.vm.openSize.width + 40 : 520
            let zoneH: CGFloat = self.vm.isOpen ? self.vm.openSize.height + 20 : 150
            let zone = CGRect(x: f.midX - zoneW / 2, y: f.maxY - zoneH, width: zoneW, height: zoneH + 2)
            self.vm.setDropTarget(zone.contains(p))
            self.updateMouseCapture()
        }
    }

    /// الملفات انفلتت فوق الجزيرة
    func handleDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        shelf.add(urls)
        vm.setDropTarget(false)
        vm.open()
        diag("shelf: added \(urls.count) file(s)")
    }

    private func updateMouseCapture() {
        panel.ignoresMouseEvents = !(vm.isOpen || vm.isHovering || vm.isReplying || vm.isSelecting || vm.isDropTarget)
    }

    private func handleMouse() {
        let p = NSEvent.mouseLocation
        let f = screen.frame
        if vm.isOpen {
            // نسكّرها لما الماوس يطلع منها (مع مهلة قصيرة حتى ما تتسكر بالغلط)
            if openRect.contains(p) {
                closeWork?.cancel(); closeWork = nil
            } else if closeWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    self?.closeWork = nil
                    self?.vm.close()
                }
                closeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
            }
            return
        }
        closeWork?.cancel(); closeWork = nil
        // الدخول: بس فوق جسم الجزيرة نفسه (بدون هوامش) حتى أيقونات شريط القوائم اللي جنبها ما تتأثر.
        // الخروج: نعطي هامش بسيط فوق الحجم المكبّر حتى ما ترجف على الحافة.
        let inside: Bool
        if vm.isHovering {
            let n = vm.currentSize
            inside = CGRect(x: f.midX - n.width / 2 - 4, y: f.maxY - n.height - 4,
                            width: n.width + 8, height: n.height + 5).contains(p)
        } else {
            let n = vm.baseSize
            inside = CGRect(x: f.midX - n.width / 2, y: f.maxY - n.height,
                            width: n.width, height: n.height + 1).contains(p)
        }

        if inside && !vm.isHovering && !hoverArmed {
            // لازم المؤشر يوقف لحظة فوقها — المرور السريع ما يفعّل الهوفر
            if hoverEnterWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.hoverEnterWork = nil
                    self.hoverArmed = true
                    self.handleMouse()
                }
                hoverEnterWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
            }
            return
        }
        if !inside {
            hoverEnterWork?.cancel(); hoverEnterWork = nil
            hoverArmed = false
        }

        vm.setHovering(inside)
        updateMouseCapture()
        // مؤشر اليد: يبين إن الجزيرة تنضغط
        if inside { NSCursor.pointingHand.set() }
        // خيار: تنفتح بالهوفر (بعد لحظة حتى ما تنفتح بالغلط وأنت مار)
        if inside, Feature.openOnHover.isOn, !vm.isShowingNotification, hoverOpenWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hoverOpenWork = nil
                if self.vm.isHovering && !self.vm.isShowingNotification { self.vm.open() }
            }
            hoverOpenWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        } else if !inside {
            hoverOpenWork?.cancel(); hoverOpenWork = nil
        }
    }
}
