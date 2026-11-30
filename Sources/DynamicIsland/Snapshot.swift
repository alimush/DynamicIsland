import AppKit
import SwiftUI

/// للتطوير بس: يرسم حالات الجزيرة لصور PNG حتى نشوف التصميم بدون تصوير الشاشة.
/// الاستخدام:  DynamicIsland --snapshot <مجلد>
@MainActor
enum Snapshotter {
    private static var keep: [AnyObject] = []
    /// true وقت رسم الصور (حتى نتجنب عناصر AppKit اللي ما تترسم)
    nonisolated(unsafe) static var active = false
    private static let extras = ExtrasHub()

    static func run(outputDir: String) {
        active = true
        let notch = (NSScreen.notchScreen?.notchSize) ?? CGSize(width: 185, height: 32)
        let battery = BatteryMonitor()
        let music = NowPlayingMonitor()
        let silent = NowPlayingMonitor(live: false)
        let fake = NowPlayingMonitor(live: false)
        fake.preview(title: "Blinding Lights", artist: "The Weeknd", duration: 200, elapsed: 74,
                     color: Color(red: 0.9, green: 0.25, blue: 0.3))
        let volume = VolumeMonitor()
        let brightness = BrightnessMonitor()
        let notifs = NotificationMonitor()
        let shelf = ShelfStore()
        let timer = TimerStore()
        let calendar = CalendarStore()
        let recorder = RecordingMonitor()
        keep = [battery, music, silent, fake, volume, brightness, notifs, shelf, timer, calendar, recorder]

        // ننتظر شوي حتى توصل معلومات الموسيقى
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            MainActor.assumeIsolated {
                let parts = (battery, volume, brightness, notifs, shelf, timer, calendar, recorder)
                render("open-music", dir: outputDir, notch: notch, music: music.hasTrack ? music : fake, parts: parts) { $0.open() }
                render("open-empty", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.open() }
                render("hud-volume", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.volume, duration: 60)
                }
                render("activity-music", dir: outputDir, notch: notch, music: music.hasTrack ? music : fake, parts: parts) {
                    $0.musicActive = true
                }
                let wa = NotificationMonitor.appInfo("net.whatsapp.WhatsApp")
                let msg = IslandNotification(id: 1, bundleID: "net.whatsapp.WhatsApp", appName: wa.name, appIcon: wa.icon,
                    accent: wa.icon.map(NotificationMonitor.accentColor) ?? .green,
                    title: "Ahmed Ali", subtitle: "", body: "Hey! Coffee at 7 today? 😄",
                    date: Date(), avatar: nil, isMessage: true)
                render("notif-message", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.enqueue(msg); $0.enqueue(msg)
                }
                render("notif-copy", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.enqueue(msg); $0.setHovering(true)
                }
                let long = IslandNotification(id: 3, bundleID: "net.whatsapp.WhatsApp", appName: wa.name, appIcon: wa.icon,
                    accent: wa.icon.map(NotificationMonitor.accentColor) ?? .green,
                    title: "Sara", subtitle: "", body: "The address is 14 Karrada Street, building 3, second floor. Code for the door is 4471. Call me when you get there and I'll come down — parking is behind the bakery.",
                    date: Date(), avatar: nil, isMessage: true)
                render("notif-select", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.enqueue(long); $0.startSelecting()
                }
                let ar = IslandNotification(id: 4, bundleID: "net.whatsapp.WhatsApp", appName: wa.name, appIcon: wa.icon,
                    accent: wa.icon.map(NotificationMonitor.accentColor) ?? .green,
                    title: "أحمد", subtitle: "", body: "هلو، الاجتماع صار باچر الساعة ١٠ الصبح بالمكتب. رقم الغرفة ٢٠٤ والباسورد مال الواي فاي هو Office2026",
                    date: Date(), avatar: nil, isMessage: true)
                render("notif-select-ar", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.enqueue(ar); $0.startSelecting()
                }
                render("notif-reply", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.enqueue(msg); $0.startReply(); $0.replyText = "Sure, see you at 7 👍"
                }
                let mail = NotificationMonitor.appInfo("com.apple.mail")
                let m = IslandNotification(id: 2, bundleID: "com.apple.mail", appName: mail.name, appIcon: mail.icon,
                    accent: mail.icon.map(NotificationMonitor.accentColor) ?? .blue,
                    title: "Apple", subtitle: "Your receipt from Apple", body: "Thanks for your purchase. Here are your order details.",
                    date: Date(), avatar: nil, isMessage: false)
                render("notif-app", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.enqueue(m) }
                render("drop-zone", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.setDropTarget(true) }
                let demo = ["/Applications/Safari.app", "/System/Applications/Notes.app",
                            NSHomeDirectory() + "/Desktop", "/System/Library/Desktop Pictures"]
                shelf.add(demo.map { URL(fileURLWithPath: $0) })
                render("open-shelf", dir: outputDir, notch: notch, music: fake, parts: parts) {
                    $0.shelfCount = shelf.items.count; $0.open()
                }
                shelf.clear()
                timer.startCountdown(minutes: 25)
                render("timer-open", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.open() }
                render("timer-closed", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.timerActive = true }
                render("alert-battery", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.alert(IslandAlert(symbol: "battery.25percent", tint: .red,
                                                        leading: "Low Battery", trailing: "19%")), duration: 60)
                }
                render("headphones", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.headphones(HeadphoneBattery(name: "AirPods Pro", symbol: "airpodspro",
                                                                  left: 100, right: 95, caseLevel: 67)), duration: 60)
                }
                render("headphones-loading", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.headphones(HeadphoneBattery(name: "AirPods", symbol: "airpods")), duration: 60)
                }
                render("headphones-off", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.headphones(HeadphoneBattery(name: "AirPods Pro", symbol: "airpodspro",
                                                                  disconnected: true)), duration: 60)
                }
                let ev = UpcomingEvent(id: "x", title: "Weekly Team Sync", start: Date().addingTimeInterval(300),
                                       end: Date().addingTimeInterval(3600), color: .blue,
                                       meetingURL: URL(string: "https://zoom.us/j/1"))
                render("recording-screen", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.recording = .screen }
                render("recording-stop", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.recording = .screen; $0.setHovering(true)
                }
                let wa2 = NotificationMonitor.appInfo("net.whatsapp.WhatsApp")
                recorder.previewCall(MicApp(bundleID: "net.whatsapp.WhatsApp", pid: 1, name: "WhatsApp", icon: wa2.icon, isCall: true))
                render("charging", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.power(plugged: true, level: 72), duration: 60)
                }
                render("unplugged", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.power(plugged: false, level: 72), duration: 60)
                }
                render("call", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.recording = .mic }
                render("call-hover", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.recording = .mic; $0.setHovering(true)
                }
                render("call-open", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.open() }
                render("recording-mic", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.recording = .mic }
                render("event", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.event(ev, minutesLeft: 5), duration: 60)
                }
                // الإضافات الجديدة
                extras.weather.preview(18, "cloud.sun.fill")
                timer.stop()
                extras.clipboard.preview([
                    ClipItem(kind: .text("Meeting moved to 4:30 — same room")),
                    ClipItem(kind: .link(URL(string: "https://developer.apple.com/documentation/swiftui")!)),
                    ClipItem(kind: .text("let island = DynamicIsland()")),
                    ClipItem(kind: .file(URL(fileURLWithPath: "/Users/me/Desktop/Report.pdf"))),
                ])
                render("open-weather", dir: outputDir, notch: notch, music: fake, parts: parts) { $0.open() }
                render("open-clipboard", dir: outputDir, notch: notch, music: fake, parts: parts) { $0.tab = .clipboard; $0.open() }
                render("open-camera", dir: outputDir, notch: notch, music: fake, parts: parts) { $0.tab = .camera; $0.open() }
                let pic = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Desktop Pictures"))?
                    .first { $0.hasSuffix(".heic") || $0.hasSuffix(".jpg") || $0.hasSuffix(".png") }
                    .map { URL(fileURLWithPath: "/System/Library/Desktop Pictures/" + $0) }
                    ?? URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")
                render("screenshot", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.screenshot(pic), duration: 60)
                }
                render("music-intro", dir: outputDir, notch: notch, music: music.hasTrack ? music : fake, parts: parts) {
                    $0.musicActive = true; $0.showTransient(.nowPlaying, duration: 60)
                }
                render("caps-lock", dir: outputDir, notch: notch, music: silent, parts: parts) { $0.capsLock = true }
                render("hud-keyboard", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.keyboard, duration: 60)
                }
                render("vpn", dir: outputDir, notch: notch, music: silent, parts: parts) {
                    $0.showTransient(.alert(IslandAlert(symbol: "lock.shield.fill", tint: .green,
                                                        leading: "VPN Connected", trailing: "On")), duration: 60)
                }
                let sr = ImageRenderer(content: SettingsView().background(Color(white: 0.16)).environment(\.colorScheme, .dark))
                sr.scale = 2
                if let img = sr.nsImage, let t = img.tiffRepresentation,
                   let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: outputDir).appendingPathComponent("settings.png"))
                }
                exit(0)
            }
        }
    }

    /// يعرض الجزيرة بحالة ثابتة بنافذة حقيقية (لقياس استهلاك المعالج)
    static func bench(_ state: String) {
        let notch = (NSScreen.notchScreen?.notchSize) ?? CGSize(width: 185, height: 32)
        let fake = NowPlayingMonitor(live: false)
        fake.preview(title: "Blinding Lights", artist: "The Weeknd", duration: 200, elapsed: 74,
                     color: Color(red: 0.3, green: 0.3, blue: 0.95))
        let vm = IslandViewModel(notchSize: notch)
        let parts: [AnyObject] = [BatteryMonitor(), VolumeMonitor(), BrightnessMonitor(), NotificationMonitor(),
                                  ShelfStore(), TimerStore(), CalendarStore(), RecordingMonitor(), extras, fake, vm]
        keep = parts
        let view = IslandView(vm: vm, battery: parts[0] as! BatteryMonitor, music: fake, volume: parts[1] as! VolumeMonitor,
                              brightness: parts[2] as! BrightnessMonitor, notifications: parts[3] as! NotificationMonitor,
                              shelf: parts[4] as! ShelfStore, timer: parts[5] as! TimerStore,
                              calendar: parts[6] as! CalendarStore, recorder: parts[7] as! RecordingMonitor, extras: extras)
        let panel = NotchPanel(contentRect: .zero)
        let host = NSHostingView(rootView: view)
        host.wantsLayer = true
        panel.contentView = host
        let screen = NSScreen.notchScreen ?? NSScreen.screens[0]
        let w = vm.maxOpenSize.width + 80, h = vm.maxOpenSize.height + 40
        panel.setFrame(NSRect(x: screen.frame.midX - w / 2, y: screen.frame.maxY - h, width: w, height: h), display: true)
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        keep.append(panel)
        switch state {
        case "open": vm.open()
        case "music": vm.musicActive = true
        case "music-hover": vm.musicActive = true; vm.setHovering(true)
        case "intro": vm.musicActive = true; vm.showTransient(.nowPlaying, duration: 3600)
        case "lyricsearch":
            // (تطوير) يجرب البحث عن كلمات لعناوين: "العنوان@@القناة@@المدة" مفصولة بـ ;;
            let items = (ProcessInfo.processInfo.environment["TITLES"] ?? "").components(separatedBy: ";;").filter { !$0.isEmpty }
            Task { @MainActor in
                for item in items {
                    let p = item.components(separatedBy: "@@")
                    guard p.count == 3, let d = Double(p[2]) else { continue }
                    let info = LyricsStore.analyze(title: p[0], artist: p[1], fromBrowser: true)
                    let store = LyricsStore()
                    store.load(title: p[0], artist: p[1], album: "", duration: d, fromBrowser: true)
                    for _ in 0..<60 where store.status == .loading { try? await Task.sleep(nanoseconds: 250_000_000) }
                    print("• \(p[0])\n   parsed: track=\"\(info.track)\" artist=\"\(info.artist)\" alt=\(info.alternates)\n   → \(store.status) \(store.lines.count) lines | \"\(store.displayTitle)\" — \(store.displayArtist)")
                }
                exit(0)
            }
        case "align":
            // يعيد تشغيل تسجيل خصائص صوت (CSV) على محلل التزامن — للتأكد إنه يعطي نفس نتيجة التحليل
            let env = ProcessInfo.processInfo.environment
            guard let csv = env["ALIGN_CSV"], let js = env["ALIGN_JSON"],
                  let text = try? String(contentsOfFile: csv, encoding: .utf8),
                  let data = FileManager.default.contents(atPath: js),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { print("missing files"); exit(1) }
            var lineTimes = arr.filter { ($0["n"] as? Int ?? 0) > 0 }.compactMap { $0["t"] as? Double }
            // اختبارات: نخرب التوقيت عمداً ونشوف هل يرجعه
            if let sc = env["ALIGN_SCALE"].flatMap(Double.init) { lineTimes = lineTimes.map { $0 * sc } }
            if let sh = env["ALIGN_SHIFT"].flatMap(Double.init) { lineTimes = lineTimes.map { $0 + sh } }
            let only = env["ALIGN_SONG"]
            var core = AlignCore()
            var lastE = -1.0, lastSong = "", nextEval = 0.0, wall0 = 0.0
            for row in text.split(separator: "\n") {
                let p = row.split(separator: ",")
                guard p.count == 8, let wall = Double(p[0]), let e = Double(p[1]), let mid = Float(p[2]), let tot = Float(p[5]),
                      let side = Float(p[7]) else { continue }
                if let only, String(p[6]) != only { continue }
                if String(p[6]) != lastSong { lastSong = String(p[6]); core.reset(); print("== song \(lastSong)"); wall0 = wall; nextEval = 0 }
                if e <= lastE, lastE - e < 1.2 { continue }
                lastE = e
                guard tot > 1e-4 else { continue }
                core.add(elapsed: e, mid: mid, side: side)
                if wall - wall0 >= nextEval, core.coverage >= 40 {
                    nextEval = wall - wall0 + 6
                    if let r = core.search(lineTimes: lineTimes) {
                        let flag = r.best.scale != 1 && r.best.lines >= 18 && r.best.t >= 6.5 && r.best.t - r.base.t >= 1.5 ? "  SPEED" :
                            (r.base.lines >= AlignCore.minLines && r.base.t >= AlignCore.lockT ? "  LOCK" : "")
                        print(String(format: "el %6.1f cov %3.0fs | base: n %2d off %+.2f t %.1f | best: ×%.4f off %+.2f t %.1f%@",
                                     e, core.coverage, r.base.lines, r.base.offset, r.base.t, r.best.scale, r.best.offset, r.best.t, flag))
                    }
                }
            }
            exit(0)
        case let s where s.hasPrefix("screen"):
            // شاشة Now Playing برّا الشاشة (ما تزعج) — نقيس الأداء وناخذ لقطات
            let parts2 = s.split(separator: "-").map(String.init)
            if parts2.count > 1, let st = LyricStyle(rawValue: parts2[1]) { UserDefaults.standard.set(st.rawValue, forKey: "np.style") }
            UserDefaults.standard.set(parts2.contains("vinyl"), forKey: "np.vinyl")
            let cover = NSImage(size: NSSize(width: 600, height: 600), flipped: false) { r in
                NSGradient(colors: [NSColor(red: 0.95, green: 0.25, blue: 0.35, alpha: 1), NSColor(red: 0.25, green: 0.1, blue: 0.6, alpha: 1),
                                    NSColor(red: 0.05, green: 0.4, blue: 0.7, alpha: 1)])?.draw(in: r, angle: 55)
                NSColor(red: 1, green: 0.8, blue: 0.3, alpha: 0.9).setFill()
                NSBezierPath(ovalIn: NSRect(x: 330, y: 300, width: 190, height: 190)).fill()
                NSColor(white: 0, alpha: 0.35).setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 600, height: 150)).fill()
                return true
            }
            let startAt = Double(ProcessInfo.processInfo.environment["BENCH_ELAPSED"] ?? "") ?? 31.5
            fake.preview(title: "Careless Whisper", artist: "George Michael", duration: 300, elapsed: startAt,
                         color: Color(red: 0.8, green: 0.1, blue: 0.1), artwork: cover)
            let lyr = LyricsStore()
            if !parts2.contains("nolyrics") {
                lyr.preview(title: "Careless Whisper", artist: "George Michael", lrc: """
                [00:16.14] Oh-oh, oh-oh-oh
                [00:21.76]
                [00:27.68] I feel so unsure
                [00:33.44] As I take your hand and lead you to the dance floor
                [00:40.43] As the music dies, something in your eyes
                [00:46.45] Calls to mind a silver screen and all its sad goodbyes
                [00:53.20] I'm never gonna dance again
                [00:56.20] Guilty feet have got no rhythm
                [01:00.10] Though it's easy to pretend
                [01:03.00] I know you're not a fool
                """)
            }
            // (تجربة) أغنية عربية أو إسبانية بأسطر مكتوبة للتجربة (مو كلمات أغنية حقيقية)
            if parts2.contains("ar") || parts2.contains("es") {
                let ar = parts2.contains("ar")
                lyr.preview(title: ar ? "ليلة صيف" : "Noche de Verano", artist: ar ? "فنان تجريبي" : "Artista de Prueba", lrc: ar ? """
                [00:16.00] صوت البحر يغني
                [00:21.00]
                [00:27.60] هذي الليلة حلوة والنجوم تضوي فوقنا
                [00:33.40] امشي وياي على الرمل لين يطلع الصبح
                [00:40.40] كل شي يصير أجمل من تضحك عيونك
                [00:46.40] والقمر يسمعنا ويكتب حكايتنا
                """ : """
                [00:16.00] Canta el mar
                [00:21.00]
                [00:27.60] Esta noche brilla la ciudad entera
                [00:33.40] Camina conmigo hasta que salga el sol
                [00:40.40] Todo es más bonito cuando ríes
                [00:46.40] Y la luna escucha nuestra historia
                """)
                if parts2.contains("tr") {
                    NowPlayingModel.shared.translate = true
                    lyr.setTranslations(ar ? ["The sea's voice is singing", "", "This night is sweet and the stars shine above us",
                                              "Walk with me on the sand until morning comes",
                                              "Everything gets prettier when your eyes smile", "And the moon listens and writes our story"]
                                           : ["البحر يغني", "", "الليلة تلمع المدينة كلها", "امشِ معي حتى تشرق الشمس",
                                              "كل شيء أجمل عندما تضحك", "والقمر يسمع قصتنا"],
                                        forKey: lyr.translationKey)
                } else { NowPlayingModel.shared.translate = false }
            } else if parts2.contains("tr") {
                UserDefaults.standard.set(true, forKey: "np.translate")
                NowPlayingModel.shared.translate = true
                lyr.setTranslations(["أوه أوه", "", "أشعر بعدم اليقين", "وأنا آخذ يدك وأقودك إلى حلبة الرقص",
                                     "حين تموت الموسيقى، شيء في عينيك", "يذكّرني بالشاشة الفضية وكل وداعاتها الحزينة",
                                     "لن أرقص مرة أخرى أبداً", "الأقدام المذنبة لا تملك إيقاعاً", "مع أن التظاهر سهل", "أعرف أنك لست أحمق"],
                                    forKey: lyr.translationKey)
            } else {
                NowPlayingModel.shared.translate = false
            }
            if let st = LyricStyle(rawValue: parts2.count > 1 ? parts2[1] : "") { NowPlayingModel.shared.style = st }
            NowPlayingModel.shared.vinyl = parts2.contains("vinyl")
            if let th = parts2.compactMap({ NPTheme(rawValue: $0) }).first { NowPlayingModel.shared.theme = th } else { NowPlayingModel.shared.theme = .aurora }
            if let fo = parts2.compactMap({ LyricFont(rawValue: $0) }).first { NowPlayingModel.shared.lyricFont = fo } else { NowPlayingModel.shared.lyricFont = .system }
            NowPlayingModel.shared.depthBlur = parts2.contains("blur")
            NowPlayingModel.shared.intensity = parts2.contains("calm") ? 0 : 2
            // (تجربة) أغنية وهمية: ١٢٠ BPM، بداية هادية، وانفجار بالثانية ١٢
            if ProcessInfo.processInfo.environment["BENCH_GROOVE"] != nil {
                let t0 = Date()
                var tick = 0
                let gt = Timer(timeInterval: 1.0 / 24, repeats: true) { _ in
                    tick += 1
                    let t = Date().timeIntervalSince(t0)
                    let loud = t > 12
                    let beat = tick % 12 == 0
                    let phase = Double(tick % 12) / 12
                    let kick = Float(max(0, 1 - phase * 3))
                    let base: Float = loud ? 0.75 : 0.22
                    var bands = (0..<7).map { i in min(1, base + Float(sin(t * 3 + Double(i))) * 0.12) }
                    bands[0] = min(1, base + kick * 0.5); bands[1] = min(1, base + kick * 0.4)
                    if tick % 6 == 3 { bands[5] = 0.95; bands[6] = 0.9 }
                    Groove.shared.pulse(bands: bands, bass: (bands[0] + bands[1]) / 2, beat: beat)
                }
                RunLoop.main.add(gt, forMode: .common)
                keep.append(gt)
            }
            if parts2.contains("card") {
                // بطاقة المشاركة → ملف
                if let out = ProcessInfo.processInfo.environment["BENCH_SHOT"],
                   let img = ShareCard.make(text: "As I take your hand and lead you to the dance floor",
                                            translation: parts2.contains("tr") ? "وأنا آخذ يدك وأقودك إلى حلبة الرقص" : nil,
                                            title: "Careless Whisper", artist: "George Michael", art: cover),
                   let tiff = img.tiffRepresentation {
                    try? NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.85])?
                        .write(to: URL(fileURLWithPath: out + "-card.jpg"))
                }
                exit(0)
            }
            if parts2.contains("lock") {
                // واجهة شاشة القفل بنافذة برّا الشاشة
                let w = NSWindow(contentRect: NSRect(x: -4000, y: 200, width: 1512, height: 393), styleMask: .borderless,
                                 backing: .buffered, defer: false)
                w.backgroundColor = NSColor(red: 0.5, green: 0.07, blue: 0.1, alpha: 1)
                w.contentView = NSHostingView(rootView: LockLyricsView(music: fake, lyrics: lyr))
                w.orderFrontRegardless()
                keep.append(contentsOf: [w as AnyObject, lyr as AnyObject])
                if let out = ProcessInfo.processInfo.environment["BENCH_SHOT"] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
                        guard let img = Self.capture(w) else { return }
                        try? NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.82])?
                            .write(to: URL(fileURLWithPath: out + "-0.jpg"))
                    }
                }
                break
            }
            let np = NowPlayingScreen(music: fake, lyrics: lyr, volume: parts[1] as! VolumeMonitor)
            let size = parts2.contains("small") ? NSSize(width: 940, height: 580) : NSSize(width: 1512, height: 982)
            np.benchFrame = NSRect(x: -4000, y: 200, width: size.width, height: size.height)
            np.open(from: nil)
            if parts2.contains("idle") { NowPlayingModel.shared.idleMode = true }
            keep.append(contentsOf: [np as AnyObject, lyr as AnyObject])
            if let out = ProcessInfo.processInfo.environment["BENCH_SHOT"] {
                let delays = (ProcessInfo.processInfo.environment["BENCH_DELAYS"] ?? "2.2,4.4").split(separator: ",").compactMap { Double($0) }
                for (i, delay) in delays.enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        guard let w = np.windowForBench, let img = Self.capture(w) else { print("capture failed"); return }
                        try? NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.82])?
                            .write(to: URL(fileURLWithPath: out + "-\(i).jpg"))
                    }
                }
            }
        default: break
        }
        // يطلع لحاله بعد ٢٠ ثانية
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(0) }
    }

    /// لقطة حقيقية لنافذتنا (ويه كل طبقات Core Animation)
    static func capture(_ w: NSWindow) -> CGImage? {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let sym = dlsym(h, "CGWindowListCreateImage") else { return nil }
        // optionIncludingWindow = 8, boundsIgnoreFraming = 1 | nominalResolution = 16
        return unsafeBitCast(sym, to: Fn.self)(.null, 8, UInt32(w.windowNumber), 1 | 16)?.takeRetainedValue()
    }

    private static func render(_ name: String, dir: String, notch: CGSize, music: NowPlayingMonitor,
                               parts: (BatteryMonitor, VolumeMonitor, BrightnessMonitor, NotificationMonitor, ShelfStore, TimerStore, CalendarStore, RecordingMonitor),
                               setup: (IslandViewModel) -> Void) {
        let vm = IslandViewModel(notchSize: notch)
        setup(vm)
        let w = vm.openSize.width + 80, h = vm.openSize.height + 40
        let view = ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.32, green: 0.38, blue: 0.55), Color(red: 0.62, green: 0.5, blue: 0.48)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Color.white.opacity(0.18).frame(height: notch.height)   // شريط القوائم
            IslandView(vm: vm, battery: parts.0, music: music, volume: parts.1, brightness: parts.2, notifications: parts.3, shelf: parts.4, timer: parts.5, calendar: parts.6, recorder: parts.7, extras: extras)
        }
        .frame(width: w, height: h)
        .environment(\.colorScheme, .dark)

        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        try? png.write(to: url)
        print("wrote \(url.path)")
    }
}
