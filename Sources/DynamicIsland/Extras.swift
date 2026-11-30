import AppKit
import CoreLocation
import IOKit.pwr_mgt
import SystemConfiguration

// MARK: - لقطات الشاشة

/// يراقب مجلد لقطات الشاشة ويبلّغ أول ما تنحفظ لقطة جديدة.
final class ScreenshotWatcher {
    var onNew: ((URL) -> Void)?
    private var source: DispatchSourceFileSystemObject?
    private var known: Set<String> = []
    private let dir: URL

    init() {
        let custom = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let path = (custom.map { NSString(string: $0).expandingTildeInPath })
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop").path
        dir = URL(fileURLWithPath: path, isDirectory: true)
    }

    func start() {
        known = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { diag("screenshots: can't watch \(dir.lastPathComponent)"); return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: .main)
        src.setEventHandler { [weak self] in self?.scan() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func scan() {
        let now = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        let added = now.subtracting(known)
        known = now
        for name in added where !name.hasPrefix(".") {
            let url = dir.appendingPathComponent(name)
            if Self.isScreenCapture(url) { onNew?(url) }
        }
    }

    /// النظام يعلّم لقطات الشاشة بخاصية (أي لغة كان اسم الملف)
    static func isScreenCapture(_ url: URL) -> Bool {
        let attr = "com.apple.metadata:kMDItemIsScreenCapture"
        if getxattr(url.path, attr, nil, 0, 0, 0) > 0 { return true }
        let n = url.lastPathComponent.lowercased()
        return (n.hasPrefix("screenshot") || n.hasPrefix("screen shot") || n.hasPrefix("لقطة"))
            && ["png", "jpg", "jpeg", "heic", "tiff"].contains(url.pathExtension.lowercased())
    }
}

// MARK: - سجل الحافظة

struct ClipItem: Identifiable, Equatable {
    enum Kind: Equatable { case text(String), link(URL), image(NSImage), file(URL) }
    let id = UUID()
    let kind: Kind
    let date = Date()

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    var preview: String {
        switch kind {
        case .text(let s): return s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        case .link(let u): return u.absoluteString
        case .image: return "Image"
        case .file(let u): return u.lastPathComponent
        }
    }

    var symbol: String {
        switch kind {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        }
    }
}

/// آخر الأشياء المنسوخة (بالذاكرة بس — ما تنحفظ على القرص). ما يسجل كلمات السر.
final class ClipboardStore: ObservableObject {
    @Published private(set) var items: [ClipItem] = []
    private var lastChange = NSPasteboard.general.changeCount
    private var ignoreChange = -1
    private var timer: Timer?
    static let limit = 12

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in self?.poll() }
    }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        if pb.changeCount == ignoreChange { return }
        // برامج كلمات السر تعلّم النسخ إنه سري — ما نسجله
        let types = pb.types ?? []
        let secret = types.contains { ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                                       "com.agilebits.onepassword"].contains($0.rawValue) }
        if secret { return }

        var item: ClipItem?
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let f = urls.first {
            item = ClipItem(kind: .file(f))
        } else if let img = NSImage(pasteboard: pb), types.contains(where: { $0 == .png || $0 == .tiff }) {
            item = ClipItem(kind: .image(img))
        } else if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme?.hasPrefix("http") == true {
                item = ClipItem(kind: .link(u))
            } else {
                item = ClipItem(kind: .text(s))
            }
        }
        guard let item else { return }
        // نشيل التكرار
        items.removeAll { $0.preview == item.preview && $0.symbol == item.symbol }
        items.insert(item, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
    }

    /// يرجّع العنصر للحافظة
    func copy(_ item: ClipItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.kind {
        case .text(let s): pb.setString(s, forType: .string)
        case .link(let u): pb.setString(u.absoluteString, forType: .string)
        case .image(let i): pb.writeObjects([i])
        case .file(let u): pb.writeObjects([u as NSURL])
        }
        ignoreChange = pb.changeCount
        lastChange = pb.changeCount
        // يطلع لأول القائمة
        if let i = items.firstIndex(of: item) { items.insert(items.remove(at: i), at: 0) }
        Haptics.play(.step)
    }

    func remove(_ item: ClipItem) { items.removeAll { $0 == item } }
    /// للمعاينة (Snapshot) بس
    func preview(_ list: [ClipItem]) { items = list }
    func clear() { items.removeAll() }
}

// MARK: - اختصارات سريعة

final class QuickToggles: ObservableObject {
    @Published private(set) var keepAwake = false
    @Published private(set) var darkMode = false
    @Published private(set) var nightShift = false

    private var assertion: IOPMAssertionID = 0
    private var blueLight: NSObject?

    init() {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        if let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type { blueLight = cls.init() }
        refresh()
        DistributedNotificationCenter.default().addObserver(forName: .init("AppleInterfaceThemeChangedNotification"),
                                                            object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        darkMode = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        nightShift = readNightShift()
    }

    /// يمنع الشاشة والماك من النوم
    func toggleKeepAwake() {
        if keepAwake {
            IOPMAssertionRelease(assertion)
            keepAwake = false
        } else {
            let ok = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Dynamic Island keep awake" as CFString, &assertion)
            keepAwake = ok == kIOReturnSuccess
        }
        Haptics.play(.step)
    }

    func toggleDarkMode() {
        let target = !darkMode
        // SkyLight يغيّر المظهر مباشرة (بدون صلاحية أتمتة)، وإذا ما اشتغل نرجع لـ System Events
        if let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
           let sym = dlsym(h, "SLSSetAppearanceThemeLegacy") {
            typealias SetFn = @convention(c) (Bool) -> Void
            unsafeBitCast(sym, to: SetFn.self)(target)
        } else {
            let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(target)"
            var err: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&err)
            if let err { diag("toggles: dark mode failed \(err)") }
        }
        darkMode = target
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.refresh() }
        Haptics.play(.step)
    }

    func toggleNightShift() {
        guard let bl = blueLight else { return }
        let sel = NSSelectorFromString("setEnabled:")
        guard bl.responds(to: sel), let imp = bl.method(for: sel) else { return }
        typealias SetFn = @convention(c) (AnyObject, Selector, Bool) -> Bool
        _ = unsafeBitCast(imp, to: SetFn.self)(bl, sel, !nightShift)
        nightShift.toggle()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refresh() }
        Haptics.play(.step)
    }

    private func readNightShift() -> Bool {
        guard let bl = blueLight else { return false }
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard bl.responds(to: sel), let imp = bl.method(for: sel) else { return false }
        typealias GetFn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let buf = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        defer { buf.deallocate() }
        buf.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
        guard unsafeBitCast(imp, to: GetFn.self)(bl, sel, buf) else { return false }
        // أول خانة: شغال الحين
        return buf.load(fromByteOffset: 0, as: Bool.self)
    }

    func lockScreen() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_NOW),
              let sym = dlsym(h, "SACLockScreenImmediate") else { return }
        typealias LockFn = @convention(c) () -> Int32
        _ = unsafeBitCast(sym, to: LockFn.self)()
    }
}

// MARK: - VPN

/// يراقب الشبكة: كل خدمة VPN (Tailscale / FortiClient / WireGuard…) تتصل أو تنفصل نبلّغ باسمها.
final class VPNMonitor {
    var onChange: ((_ connected: Bool, _ name: String) -> Void)?
    private var store: SCDynamicStore?
    private var active: [String: String] = [:]   // service id → الاسم

    func start() {
        var ctx = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                        retain: nil, release: nil, copyDescription: nil)
        guard let s = SCDynamicStoreCreate(nil, "DynamicIsland.vpn" as CFString, { _, _, info in
            guard let info else { return }
            let me = Unmanaged<VPNMonitor>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async { me.check(notify: true) }
        }, &ctx) else { return }
        SCDynamicStoreSetNotificationKeys(s, ["State:/Network/Global/IPv4"] as CFArray,
                                          ["State:/Network/Service/.*/IPv4"] as CFArray)
        SCDynamicStoreSetDispatchQueue(s, .main)
        store = s
        check(notify: false)
    }

    private func check(notify: Bool) {
        guard let store else { return }
        let keys = (SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String]) ?? []
        var now: [String: String] = [:]
        for key in keys {
            guard let v = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let ifname = v["InterfaceName"] as? String,
                  ["ppp", "ipsec", "utun", "tun", "tap"].contains(where: { ifname.hasPrefix($0) }) else { continue }
            let id = key.components(separatedBy: "/").dropFirst(3).first ?? key
            let setup = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(id)" as CFString) as? [String: Any]
            now[id] = (setup?["UserDefinedName"] as? String).flatMap { $0 == "VPN" ? nil : $0 } ?? "VPN"
        }
        for (id, name) in now where active[id] == nil {
            diag("vpn: \(name) connected")
            if notify { onChange?(true, name) }
        }
        for (id, name) in active where now[id] == nil {
            diag("vpn: \(name) disconnected")
            if notify { onChange?(false, name) }
        }
        active = now
    }
}

// MARK: - إضاءة الكيبورد

/// يقرا ويغيّر إضاءة الكيبورد (CoreBrightness).
final class KeyboardBacklight: ObservableObject {
    @Published private(set) var level: Float = 0
    private var client: NSObject?
    private var keyboardID: UInt64 = 0

    var isAvailable: Bool { client != nil && keyboardID != 0 }

    init() {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return }
        let c = cls.init()
        client = c
        if let ids = c.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?.takeRetainedValue() as? [NSNumber],
           let first = ids.first {
            keyboardID = first.uint64Value
        }
        read()
    }

    func read() {
        guard let c = client, keyboardID != 0 else { return }
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard let imp = c.method(for: sel) else { return }
        typealias GetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
        level = unsafeBitCast(imp, to: GetFn.self)(c, sel, keyboardID)
    }

    func set(_ value: Float) {
        guard let c = client, keyboardID != 0 else { return }
        let v = min(max(value, 0), 1)
        let sel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard let imp = c.method(for: sel) else { return }
        typealias SetFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
        _ = unsafeBitCast(imp, to: SetFn.self)(c, sel, v, keyboardID)
        level = v
        lastSeen = v
    }

    var isAuto: Bool {
        guard let c = client, keyboardID != 0 else { return false }
        let sel = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
        guard let imp = c.method(for: sel) else { return false }
        typealias GetFn = @convention(c) (AnyObject, Selector, UInt64) -> Bool
        return unsafeBitCast(imp, to: GetFn.self)(c, sel, keyboardID)
    }

    /// تغيّر من برّا (مركز التحكم مثلاً) → نعرض الشريط
    var onExternalChange: (() -> Void)?
    private var lastSeen: Float = -1
    private var timer: Timer?

    func startWatching() {
        guard isAvailable else { return }
        lastSeen = level
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.read()
            defer { self.lastSeen = self.level }
            // الإضاءة التلقائية تغيّر المستوى لحالها — ما نعرض شي
            guard self.lastSeen >= 0, abs(self.level - self.lastSeen) >= 0.04, !self.isAuto else { return }
            self.onExternalChange?()
        }
    }
}

// MARK: - الطقس

/// درجة الحرارة الحالية من Open-Meteo (بدون مفتاح) حسب موقعك التقريبي.
final class WeatherStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var temperature: Int?
    @Published private(set) var symbol = "cloud.sun.fill"
    private let location = CLLocationManager()
    private var timer: Timer?
    private var coordinate: CLLocationCoordinate2D?

    func start() {
        // نبدأ بإحداثيات مدينة المنطقة الزمنية (بدون صلاحية) — والموقع يحسّنها إذا سمحت
        if let c = Self.timeZoneCoordinate() { coordinate = c; fetch() }
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyKilometer
        location.requestWhenInUseAuthorization()
        location.startUpdatingLocation()
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in self?.fetch() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let c = locs.last?.coordinate else { return }
        coordinate = c
        manager.stopUpdatingLocation()
        fetch()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        diag("weather: location failed \(error.localizedDescription)")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorized || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    private func fetch() {
        guard let c = coordinate else { return }
        // نقرّب الموقع (حوالي كيلومتر) — ما نرسل موقعك الدقيق
        let lat = String(format: "%.2f", c.latitude), lon = String(format: "%.2f", c.longitude)
        guard let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code,is_day") else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cur = json["current"] as? [String: Any],
                  let t = cur["temperature_2m"] as? Double else { return }
            let code = cur["weather_code"] as? Int ?? 0
            let day = (cur["is_day"] as? Int ?? 1) == 1
            DispatchQueue.main.async {
                self?.temperature = Int(t.rounded())
                self?.symbol = Self.symbol(for: code, day: day)
                diag("weather: \(Int(t.rounded()))° code \(code)")
            }
        }.resume()
    }

    /// إحداثيات مدينة المنطقة الزمنية من zone.tab (مثلاً Asia/Baghdad → بغداد)
    static func timeZoneCoordinate() -> CLLocationCoordinate2D? {
        let tz = TimeZone.current.identifier
        guard let tab = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8),
              let line = tab.split(separator: "\n").first(where: { $0.split(separator: "\t").dropFirst(2).first == Substring(tz) })
        else { return nil }
        let coord = String(line.split(separator: "\t")[1])   // ±DDMM±DDDMM أو ±DDMMSS±DDDMMSS
        guard let split = coord.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        func parse(_ s: Substring, degDigits: Int) -> Double? {
            let sign: Double = s.first == "-" ? -1 : 1
            let d = s.dropFirst()
            guard d.count >= degDigits + 2, let deg = Double(d.prefix(degDigits)),
                  let min = Double(d.dropFirst(degDigits).prefix(2)) else { return nil }
            return sign * (deg + min / 60)
        }
        guard let lat = parse(coord[coord.startIndex..<split], degDigits: 2),
              let lon = parse(coord[split...], degDigits: 3) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    static func symbol(for code: Int, day: Bool) -> String {
        switch code {
        case 0: return day ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return day ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.sun.fill"
        }
    }

    /// للمعاينة (Snapshot) بس
    func preview(_ t: Int, _ s: String) { temperature = t; symbol = s }
}

// MARK: - تجميع

/// يجمع الأشياء الإضافية حتى نمررها للواجهة مرة وحدة.
final class ExtrasHub: ObservableObject {
    let clipboard = ClipboardStore()
    let toggles = QuickToggles()
    let keyboard = KeyboardBacklight()
    let weather = WeatherStore()
}
