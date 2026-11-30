import AppKit
import CoreImage
import SwiftUI

/// يقرا "يتم التشغيل الآن" من أي تطبيق (Spotify، Music، المتصفح...).
/// من macOS 15.4 أبل تمنع التطبيقات العادية من MediaRemote، فنشغّل مكتبة صغيرة
/// داخل /usr/bin/perl (برنامج من أبل) وهي ترسل لنا JSON سطر بسطر.
final class NowPlayingMonitor: ObservableObject {
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var album = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: Double = 0
    @Published private(set) var artwork: NSImage?
    @Published private(set) var artColor: Color = .white
    /// نفس اللون بس أفتح — للنصوص والموجات (حتى الألوان الغامقة مثل الأزرق تبين على الأسود)
    @Published private(set) var artLight: Color = .white
    @Published private(set) var appIcon: NSImage?
    @Published private(set) var appBundleID: String?

    private var elapsedAtTimestamp: Double = 0
    private var timestamp = Date()
    private var rate: Double = 0

    private var process: Process?
    private var stdinPipe: Pipe?
    private var buffer = Data()
    private var restarts = 0

    var hasTrack: Bool { !title.isEmpty }

    /// الوقت الحالي محسوب من آخر تحديث + سرعة التشغيل.
    func elapsed(at date: Date = Date()) -> Double {
        guard duration > 0 else { return 0 }
        let e = elapsedAtTimestamp + (isPlaying ? date.timeIntervalSince(timestamp) * max(rate, 1) : 0)
        return min(max(e, 0), duration)
    }

    init(live: Bool = true) { if live { launch() } }

    deinit { process?.terminate() }

    /// للمعاينة (Snapshot) بس.
    func preview(title: String, artist: String, duration: Double, elapsed: Double, color: Color, artwork: NSImage? = nil) {
        self.title = title; self.artist = artist; self.duration = duration
        if let artwork { self.artwork = artwork }
        elapsedAtTimestamp = elapsed; timestamp = Date(); isPlaying = true; rate = 1
        artColor = color
        artLight = Self.light(color)
    }

    private static func light(_ c: Color) -> Color {
        let ns = NSColor(c).usingColorSpace(.deviceRGB) ?? .white
        return Color(nsColor: ns.blended(withFraction: 0.42, of: .white) ?? ns)
    }

    // MARK: - أوامر

    func togglePlayPause() {
        // نحدّث الواجهة فوراً بدون ما ننتظر
        if isPlaying { elapsedAtTimestamp = elapsed(); timestamp = Date() } else { timestamp = Date() }
        isPlaying.toggle()
        send("toggle")
    }
    func next() { send("next") }
    func previous() { send("prev") }
    func seek(to seconds: Double) {
        elapsedAtTimestamp = seconds
        timestamp = Date()
        objectWillChange.send()
        send("seek \(seconds)")
    }

    private func send(_ cmd: String) {
        stdinPipe?.fileHandleForWriting.write((cmd + "\n").data(using: .utf8)!)
    }

    // MARK: - تشغيل المساعد

    private static let perlScript = """
    use DynaLoader;
    my $l = DynaLoader::dl_load_file($ARGV[0], 0) or die "load: " . DynaLoader::dl_error();
    my $s = DynaLoader::dl_find_symbol($l, "nowplaying_main") or die "symbol";
    DynaLoader::dl_install_xsub("main::np", $s);
    np();
    """

    private func helperPath() -> String? {
        let dir = Bundle.main.executableURL!.deletingLastPathComponent()
        let candidates = [
            dir.appendingPathComponent("libNowPlayingHelper.dylib"),
            dir.appendingPathComponent("../Frameworks/libNowPlayingHelper.dylib").standardized,
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }?.path
    }

    private func launch() {
        guard let lib = helperPath() else {
            NSLog("DynamicIsland: libNowPlayingHelper.dylib not found")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", Self.perlScript, lib]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice

        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.restarts < 5 else { return }
                self.restarts += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.launch() }
            }
        }
        do {
            try p.run()
            process = p
            stdinPipe = inp
        } catch {
            NSLog("DynamicIsland: failed to start helper: \(error)")
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                apply(obj)
            }
        }
    }

    /// عنوان الأغنية اللي بدّلنا صورتها بنسخة واضحة
    private var upgradedFor = ""
    private var lastPID = -1
    /// آخر غلاف لكل أغنية (الواضح إذا عندنا) — حتى لو المتصفح بعث تحديث بدون صورة ما تختفي
    private var artCache: [String: NSImage] = [:]
    private var artOrder: [String] = []
    /// الأغاني اللي غلافها الحالي هو الواضح
    private var upgradedTitles: Set<String> = []

    private func remember(_ image: NSImage, for title: String) {
        guard !title.isEmpty else { return }
        if artCache[title] == nil { artOrder.append(title) }
        artCache[title] = image
        if artOrder.count > 30 {
            let old = artOrder.removeFirst()
            artCache[old] = nil
            upgradedTitles.remove(old)
        }
    }

    private func show(_ image: NSImage?) {
        guard image !== artwork else { return }
        artwork = image
        artColor = image.map(Self.averageColor) ?? .white
        artLight = Self.light(artColor)
    }

    /// يبدل الصورة المصغرة بغلاف واضح (ArtworkUpgrader)
    func upgradeArtwork(_ image: NSImage, for title: String) {
        guard title == self.title, !title.isEmpty else { return }
        upgradedFor = title
        upgradedTitles.insert(title)
        remember(image, for: title)
        show(image)
    }

    /// المتصفح يمسح الأغنية لحظة وقت التقديم — ننتظر شوي قبل ما نصدّق إن ماكو أغنية
    private var clearWork: DispatchWorkItem?

    private func apply(_ o: [String: Any]) {
        restarts = 0
        let incoming = o["title"] as? String ?? ""
        if incoming.isEmpty, !title.isEmpty, o["__confirmed"] == nil {
            if clearWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.clearWork = nil
                    self.apply(o.merging(["__confirmed": true]) { $1 })
                }
                clearWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
            }
            return
        } else if !incoming.isEmpty {
            clearWork?.cancel()
            clearWork = nil
        }
        // ننشر بس اللي تغيّر فعلاً — المتصفح يرسل تحديثات كثيرة، وكل نشر يعيد رسم الواجهات
        let newTitle = o["title"] as? String ?? ""
        if newTitle != title {
            // المتصفح يمسح العنوان لحظة وقت التقديم — لو رجعت نفس الأغنية نرجّع غلافها فوراً
            upgradedFor = upgradedTitles.contains(newTitle) ? newTitle : ""
            title = newTitle
            if let cached = artCache[newTitle] { show(cached) }
        }
        let newArtist = o["artist"] as? String ?? ""
        if newArtist != artist { artist = newArtist }
        let newAlbum = o["album"] as? String ?? ""
        if newAlbum != album { album = newAlbum }
        let newDuration = o["duration"] as? Double ?? 0
        if abs(newDuration - duration) > 0.01 { duration = newDuration }
        elapsedAtTimestamp = o["elapsed"] as? Double ?? 0
        rate = o["rate"] as? Double ?? 0
        timestamp = Date(timeIntervalSince1970: o["timestamp"] as? Double ?? Date().timeIntervalSince1970)
        let playing = (o["playing"] as? Bool) ?? ((o["playing"] as? Int) == 1)
        if playing != isPlaying { isPlaying = playing }

        let pid = o["pid"] as? Int ?? 0
        if pid != lastPID {
            lastPID = pid
            if pid > 0, let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
                appIcon = app.icon
                appBundleID = app.bundleIdentifier
            } else {
                appIcon = nil
                appBundleID = nil
            }
        }

        if let art = o["art"] as? String {   // يوصل بس لما تتغير الصورة
            if art.isEmpty {
                // تحديث بدون صورة (يصير وقت التقديم/التعديل) → نخلي الغلاف. نمسحه بس لو ما فيه أغنية أصلاً
                if title.isEmpty { show(nil) } else if let cached = artCache[title] { show(cached) }
            } else if let d = Data(base64Encoded: art), let img = NSImage(data: d) {
                if upgradedFor == title, !title.isEmpty, let best = artCache[title] {
                    show(best)   // عندنا غلاف واضح — ما نرجع للمصغرة
                } else {
                    remember(img, for: title)
                    show(img)
                }
            }
        } else if artwork == nil, let cached = artCache[title] {
            show(cached)
        }
    }

    /// لون مميز من غلاف الأغنية (نفتّحه إذا كان غامق) لتلوين الموجات والتوهج.
    private static func averageColor(of image: NSImage) -> Color {
        ColorSampler.vivid(of: image, boost: 1.2, maxSaturation: 0.9, minBrightness: 0.75)
    }
}
