import AppKit
import SQLite3
import Contacts
import CoreImage
import SwiftUI

/// إشعار جاهز للعرض بالجزيرة.
struct IslandNotification: Identifiable, Equatable {
    let id: Int64
    let bundleID: String
    let appName: String
    let appIcon: NSImage?
    let accent: Color
    let title: String
    let subtitle: String
    let body: String
    let date: Date
    /// صورة الشخص (من جهات الاتصال) إن وجدت
    var avatar: NSImage?
    /// رسالة من شخص (واتساب، رسائل، تيليجرام...)
    let isMessage: Bool
    /// معرّف إشعار أبل — نستخدمه حتى الضغط يفتح نفس المحادثة بالضبط
    var appleID: String? = nil

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && (a.avatar == nil) == (b.avatar == nil) }

    /// الحروف الأولى من الاسم للصورة البديلة
    var initials: String {
        let words = title.split(whereSeparator: { $0 == " " || $0 == "-" }).prefix(2)
        return words.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

/// يقرا إشعارات النظام من قاعدة بيانات Notification Center (تحتاج Full Disk Access).
final class NotificationMonitor: ObservableObject {
    /// false = ما عندنا Full Disk Access
    @Published private(set) var hasAccess = true

    var onNew: ((IslandNotification) -> Void)?

    private let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db").path
    private var db: OpaquePointer?
    /// آخر وقت تسليم شفناه (ثواني من ٢٠٠١، نفس صيغة قاعدة البيانات).
    /// ما نعتمد على rec_id لأن النظام يعيد استخدام الأرقام بعد ما تنمسح الإشعارات.
    private var lastDate: Double = -1
    /// الإشعارات اللي عرضناها (uuid ← وقتها) حتى ما نكرر
    private var seen: [Data: Double] = [:]
    private var sequence: Int64 = 0
    /// معرّفات الإشعارات المعروضة (من البانر أو من قاعدة البيانات) — حتى ما يطلع نفس الإشعار مرتين
    private var shownUUIDs: [String: Date] = [:]
    private var bannerObserver: AXObserver?
    private var observedPID: pid_t = 0
    private var loggedActions = false
    private var walWatchers: [DispatchSourceFileSystemObject] = []
    // إخفاء بانر أبل: نحرك نافذة NotificationCenter برّا الشاشة ونرجعها بعد ما يخلص البانر
    private var ncWindow: AXUIElement?
    private var ncOriginalPos: CGPoint?
    private var hiddenSince: Date?
    private var restoreTimer: Timer?
    private static let offscreen = CGPoint(x: -20000, y: -20000)
    /// عناصر بانرات أبل (حسب المعرّف) — الضغط عليها يفتح المحادثة نفسها
    private var bannerElements: [String: (el: AXUIElement, at: Date)] = [:]
    /// وقت الرد نخلي نافذة أبل مخفية وما نسكّر البانر
    private var replyHold = false
    private var timer: Timer?
    private let photos = ContactPhotos()
    private var reportedError = false

    static let messagingApps: Set<String> = [
        "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "desktop.WhatsApp", "WhatsApp",
        "ru.keepcoder.Telegram", "org.telegram.desktop", "com.facebook.archon",
        "org.whispersystems.signal-desktop", "com.tinyspeck.slackmacgap", "com.hnc.Discord",
        "com.microsoft.teams2", "com.apple.FaceTime", "com.burbn.instagram", "com.viber.osx",
    ]

    func start() {
        startBannerWatcher()
        // لو انعاد تشغيل NotificationCenter نرجع نراقبه
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == "com.apple.notificationcenterui" { self?.startBannerWatcher() }
        }
        watchDatabaseFiles()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.poll() }
    }

    /// نراقب ملفات قاعدة البيانات: أول ما النظام يكتب، نقرا فوراً (بدل ما ننتظر المؤقت).
    private func watchDatabaseFiles() {
        for suffix in ["", "-wal"] {
            let fd = open(path + suffix, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .main)
            src.setEventHandler { [weak self] in
                self?.poll()
            }
            src.setCancelHandler { close(fd) }
            src.resume()
            walWatchers.append(src)
        }
        diag("db watchers: \(walWatchers.count)")
    }

    /// يفتح صفحة Full Disk Access بالإعدادات
    static func openAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    private func setAccess(_ v: Bool) { if hasAccess != v { hasAccess = v } }

    private func closeDB() {
        if let db { sqlite3_close_v2(db) }   // v2: يسكّر حتى لو فيه statement لسه ما انتهى
        db = nil
    }

    private func poll() {
        if db == nil {
            var h: OpaquePointer?
            guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                if let h { sqlite3_close(h) }
                fail("open")
                return
            }
            db = h
        }

        let first = lastDate < 0
        let dateExpr = "COALESCE(r.delivered_date, r.request_date, 0)"
        let sql = first
            ? "SELECT IFNULL(MAX(\(dateExpr)), 0) FROM record r"
            : """
              SELECT a.identifier, r.data, \(dateExpr) AS d, r.uuid, r.rec_id
              FROM record r JOIN app a ON a.app_id = r.app_id
              WHERE \(dateExpr) >= ? ORDER BY d LIMIT 40
              """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            fail("prepare: \(String(cString: sqlite3_errmsg(db)))")
            closeDB()
            return
        }
        defer { sqlite3_finalize(stmt) }

        if first {
            guard sqlite3_step(stmt) == SQLITE_ROW else { fail("max"); closeDB(); return }
            let maxDate = sqlite3_column_double(stmt, 0)
            lastDate = maxDate > 0 ? maxDate : Date().timeIntervalSinceReferenceDate
            primeSeen()
            setAccess(true)
            reportedError = false
            diag("notifications: connected, last date \(lastDate)")
            return
        }

        // نرجع ثانيتين لورا احتياط، والتكرار نمنعه بالـ uuid
        sqlite3_bind_double(stmt, 1, lastDate - 2)
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let app = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let date = sqlite3_column_double(stmt, 2)
            let recID = sqlite3_column_int64(stmt, 4)
            var key = Data("\(recID)-\(date)".utf8)
            if let u = sqlite3_column_blob(stmt, 3) {
                key = Data(bytes: u, count: Int(sqlite3_column_bytes(stmt, 3)))
            }
            let uuidString = key.count == 16
                ? key.withUnsafeBytes { NSUUID(uuidBytes: $0.bindMemory(to: UInt8.self).baseAddress).uuidString }
                : nil
            if let u = uuidString, shownUUIDs[u] != nil { seen[key] = date }   // انعرض من البانر
            if seen[key] == nil {
                seen[key] = date
                if let u = uuidString { shownUUIDs[u] = Date() }
                lastDate = max(lastDate, date)
                if let blob = sqlite3_column_blob(stmt, 1) {
                    let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 1)))
                    sequence += 1
                    if var item = parse(id: sequence, app: app, data: data) {
                        item.appleID = uuidString
                        diag("notification #\(recID) from \(item.bundleID)")
                        deliver(item)
                    }
                }
            }
            rc = sqlite3_step(stmt)
        }
        seen = seen.filter { $0.value > lastDate - 120 }
        shownUUIDs = shownUUIDs.filter { $0.value.timeIntervalSinceNow > -600 }
        if rc != SQLITE_DONE { fail("step \(rc)") } else { setAccess(true) }
        closeDB()
    }

    /// نعلّم الإشعارات القديمة القريبة كمعروضة (حتى ما تطلع مرة ثانية بعد إعادة التشغيل).
    private func primeSeen() {
        var st: OpaquePointer?
        let q = "SELECT r.uuid, COALESCE(r.delivered_date, r.request_date, 0), r.rec_id FROM record r WHERE COALESCE(r.delivered_date, r.request_date, 0) >= ?"
        guard sqlite3_prepare_v2(db, q, -1, &st, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_double(st, 1, lastDate - 5)
        while sqlite3_step(st) == SQLITE_ROW {
            let date = sqlite3_column_double(st, 1)
            var key = Data("\(sqlite3_column_int64(st, 2))-\(date)".utf8)
            if let u = sqlite3_column_blob(st, 0) { key = Data(bytes: u, count: Int(sqlite3_column_bytes(st, 0))) }
            seen[key] = date
        }
    }

    private func fail(_ why: String) {
        setAccess(false)
        if !reportedError { diag("notifications: no access (\(why))"); reportedError = true }
    }

    private func parse(id: Int64, app: String, data: Data) -> IslandNotification? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            diag("notification #\(id) from \(app): not a plist (\(data.count) bytes)")
            return nil
        }
        let req = plist["req"] as? [String: Any] ?? [:]
        if req.isEmpty { diag("notification #\(id) from \(app): keys \(plist.keys.sorted())") }
        let title = (req["titl"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = (req["subt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (req["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let bundle = app.isEmpty ? (plist["app"] as? String ?? "") : app
        return makeItem(id: id, bundle: bundle, appName: nil, title: title, subtitle: subtitle, body: body)
    }

    private func makeItem(id: Int64, bundle: String, appName: String?, title: String,
                          subtitle: String, body: String) -> IslandNotification? {
        guard !(title.isEmpty && body.isEmpty), bundle != Bundle.main.bundleIdentifier else { return nil }
        let info = Self.appInfo(bundle)
        let name = appName ?? info.name
        return IslandNotification(
            id: id, bundleID: bundle, appName: name, appIcon: info.icon,
            accent: info.icon.map(Self.accentColor) ?? .white,
            title: title.isEmpty ? name : title, subtitle: subtitle, body: body,
            date: Date(), avatar: nil, isMessage: Self.messagingApps.contains(bundle))
    }

    // MARK: - البانر (فوري، عبر Accessibility)

    /// نراقب نوافذ NotificationCenter: أول ما يطلع بانر نقرا نصه ونعرضه بالجزيرة فوراً.
    private func startBannerWatcher() {
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first,
              nc.processIdentifier != observedPID else { return }
        if let old = bannerObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode)
        }
        let pid = nc.processIdentifier
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, element, _, ctx in
            guard let ctx else { return }
            Unmanaged<NotificationMonitor>.fromOpaque(ctx).takeUnretainedValue().scanBanners(in: element)
        }
        guard AXObserverCreate(pid, cb, &obs) == .success, let obs else { diag("banners: observer failed"); return }
        let appEl = AXUIElementCreateApplication(pid)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(obs, appEl, kAXCreatedNotification as CFString, ctx)
        AXObserverAddNotification(obs, appEl, kAXWindowCreatedNotification as CFString, ctx)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        bannerObserver = obs
        observedPID = pid
        ncWindow = nil
        restoreWindow()
        // اللي ظاهر الحين نعتبره قديم
        _ = collectBanners(in: appEl).map { shownUUIDs[$0.uuid] = Date() }
        diag("banners: watching NotificationCenter")
    }

    private struct Banner {
        let uuid: String; let appName: String; let title: String; let subtitle: String; let body: String
        let element: AXUIElement
    }

    private func scanBanners(in element: AXUIElement) {
        // نطلع لأعلى نافذة حتى نشوف كل البانرات
        var root = element
        var parent: CFTypeRef?
        while AXUIElementCopyAttributeValue(root, kAXParentAttribute as CFString, &parent) == .success,
              let p = parent, CFGetTypeID(p) == AXUIElementGetTypeID() {
            let pe = p as! AXUIElement
            if Self.str(pe, kAXRoleAttribute) == kAXApplicationRole as String { break }
            root = pe
        }
        let banners = collectBanners(in: root)
        let fresh = banners.filter { shownUUIDs[$0.uuid] == nil }
        // إذا فتح المستخدم مركز الإشعارات تطلع إشعارات قديمة كثيرة مرة وحدة — نتجاهلها
        if fresh.count > 2 { fresh.forEach { shownUUIDs[$0.uuid] = Date() }; return }
        // أول شي نخفي بانر أبل (قبل أي شغل ثاني) حتى ما يبين
        if Feature.notifications.isOn, Feature.hideAppleBanners.isOn, let first = fresh.first {
            hideAppleBanners(near: first.element)
        }
        for b in fresh {
            shownUUIDs[b.uuid] = Date()
            let bundle = Self.bundleID(forAppNamed: b.appName)
            sequence += 1
            if var item = makeItem(id: sequence, bundle: bundle, appName: b.appName,
                                   title: b.title, subtitle: b.subtitle, body: b.body) {
                item.appleID = b.uuid
                bannerElements[b.uuid] = (b.element, Date())
                diag("banner from \(bundle)")
                deliver(item)
            }
        }
        bannerElements = bannerElements.filter { $0.value.at.timeIntervalSinceNow > -900 }
    }

    /// يسكّر بانر أبل (زر Close) فوراً حتى يطلع الإشعار بالجزيرة بس. إذا ما ضبط نعيد المحاولة.
    private func closeAppleBanner(_ el: AXUIElement, attempt: Int = 0) {
        var names: CFArray?
        AXUIElementCopyActionNames(el, &names)
        guard let close = (names as? [String])?.first(where: { $0.hasPrefix("Name:Close") }) else {
            if attempt < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.closeAppleBanner(el, attempt: attempt + 1) }
            }
            return
        }
        let r = AXUIElementPerformAction(el, close as CFString)
        if r != .success, attempt < 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.closeAppleBanner(el, attempt: attempt + 1) }
        }
    }

    // MARK: - إخفاء بانر أبل

    private static func window(of el: AXUIElement) -> AXUIElement? {
        var cur = el
        var parent: CFTypeRef?
        while AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &parent) == .success,
              let p = parent, CFGetTypeID(p) == AXUIElementGetTypeID() {
            let pe = p as! AXUIElement
            if str(pe, kAXRoleAttribute) == kAXWindowRole as String { return pe }
            cur = pe
        }
        return nil
    }

    private static func position(_ w: AXUIElement) -> CGPoint? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &v) == .success, let v else { return nil }
        var p = CGPoint.zero
        AXValueGetValue(v as! AXValue, .cgPoint, &p)
        return p
    }

    @discardableResult
    private static func setPosition(_ w: AXUIElement, _ p: CGPoint) -> Bool {
        var pt = p
        guard let v = AXValueCreate(.cgPoint, &pt) else { return false }
        return AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) == .success
    }

    /// نحرك نافذة البانر برّا الشاشة فوراً — بدون أنيميشن إغلاق، والإشعار يبقى بمركز الإشعارات.
    /// إذا ما ضبط، نرجع لطريقة زر Close.
    private func hideAppleBanners(near el: AXUIElement) {
        guard let win = Self.window(of: el) else { closeAppleBanner(el); return }
        if let p = Self.position(win), p.x > -10000 {
            ncOriginalPos = p
            UserDefaults.standard.set(NSStringFromPoint(p), forKey: "ncOriginalPos")
        }
        guard Self.setPosition(win, Self.offscreen) else { closeAppleBanner(el); return }
        ncWindow = win
        hiddenSince = Date()
        restoreTimer?.invalidate()
        restoreTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.restoreIfBannersGone()
        }
    }

    /// لما يخلص البانر نرجع النافذة لمكانها (حتى مركز الإشعارات والويدجتس يشتغلون عادي).
    private func restoreIfBannersGone() {
        guard let win = ncWindow, let since = hiddenSince else { restoreTimer?.invalidate(); return }
        let left = collectBanners(in: win)
        let elapsed = -since.timeIntervalSinceNow
        if replyHold { return }
        guard (left.isEmpty && elapsed > 1) || elapsed > 9 else { return }
        // تنبيه دائم (Persistent) ما يختفي لحاله — نسكّره قبل ما نرجع النافذة
        left.forEach { closeAppleBanner($0.element) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (left.isEmpty ? 0 : 0.4)) { [weak self] in
            self?.restoreWindow()
        }
        restoreTimer?.invalidate()
        hiddenSince = nil
    }

    /// يرجّع نافذة NotificationCenter لمكانها (يتنادى أيضاً عند إغلاق التطبيق).
    func restoreWindow() {
        let saved = UserDefaults.standard.string(forKey: "ncOriginalPos").map(NSPointFromString)
        let target = ncOriginalPos ?? saved ?? .zero
        if let win = ncWindow {
            Self.setPosition(win, target)
            return
        }
        // ما عندنا مرجع؟ ندور على نافذة NotificationCenter المخفية
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else { return }
        var v: CFTypeRef?
        let app = AXUIElementCreateApplication(nc.processIdentifier)
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success,
              let wins = v as? [AXUIElement] else { return }
        for w in wins where (Self.position(w)?.x ?? 0) < -10000 {
            Self.setPosition(w, target)
            diag("banners: restored hidden NotificationCenter window")
        }
    }

    private func collectBanners(in el: AXUIElement, depth: Int = 0) -> [Banner] {
        guard depth < 10 else { return [] }
        if Self.str(el, kAXSubroleAttribute) == "AXNotificationCenterBanner" {
            var title = "", subtitle = "", body = ""
            for k in Self.children(el) {
                switch Self.str(k, kAXIdentifierAttribute) {
                case "title": title = Self.str(k, kAXValueAttribute) ?? ""
                case "subtitle": subtitle = Self.str(k, kAXValueAttribute) ?? ""
                case "body": body = Self.str(k, kAXValueAttribute) ?? ""
                default: break
                }
            }
            let desc = Self.str(el, kAXDescriptionAttribute) ?? ""
            // الوصف: "اسم التطبيق, العنوان, ..." — ناخذ اللي قبل العنوان
            let bidi = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")
            var appName = desc.components(separatedBy: ", ").first ?? ""
            if !title.isEmpty, let r = desc.range(of: ", " + title) { appName = String(desc[..<r.lowerBound]) }
            appName = appName.components(separatedBy: bidi).joined().trimmingCharacters(in: .whitespaces)
            let uuid = Self.str(el, kAXIdentifierAttribute) ?? "\(appName)|\(title)|\(body)"
            return [Banner(uuid: uuid.uppercased(), appName: appName, title: title, subtitle: subtitle, body: body,
                           element: el)]
        }
        return Self.children(el).flatMap { collectBanners(in: $0, depth: depth + 1) }
    }

    private static func str(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func children(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
        return v as? [AXUIElement] ?? []
    }

    /// من اسم التطبيق (اللي بالبانر) نطلع الـ bundle id
    static func bundleID(forAppNamed name: String) -> String {
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }),
           let id = app.bundleIdentifier { return id }
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
            if let items = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                for item in items where item.hasSuffix(".app") {
                    let base = item.replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces)
                    if base == name, let b = Bundle(path: dir + "/" + item)?.bundleIdentifier { return b }
                }
            }
        }
        return name
    }

    private func deliver(_ item: IslandNotification) {
        guard item.isMessage else { onNew?(item); return }
        // نحاول نجيب صورة الشخص من جهات الاتصال (بدون ما نأخر الإشعار كثير)
        photos.photo(for: item.title) { [weak self] img in
            var it = item
            it.avatar = img
            self?.onNew?(it)
        }
    }

    // MARK: - معلومات التطبيق

    private static var appCache: [String: (name: String, icon: NSImage?)] = [:]

    static func appInfo(_ bundle: String) -> (name: String, icon: NSImage?) {
        if let c = appCache[bundle] { return c }
        var result: (String, NSImage?) = (bundle.components(separatedBy: ".").last ?? bundle, nil)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            result = (name, NSWorkspace.shared.icon(forFile: url.path))
        }
        appCache[bundle] = result
        return result
    }

    /// الضغط على إشعار بالجزيرة: نضغط إشعار أبل نفسه (يفتح التطبيق على المحادثة بالضبط).
    /// إذا البانر خلص، ندوره بقائمة مركز الإشعارات. وآخر حل: نفتح التطبيق بس.
    func activate(_ n: IslandNotification) {
        if let id = n.appleID {
            if let el = bannerElements[id]?.el, Self.pressNotification(el) { return }
            if let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first,
               let el = Self.find(identifier: id, in: AXUIElementCreateApplication(nc.processIdentifier)),
               Self.pressNotification(el) {
                diag("activate: via list item")
                return
            }
        }
        if let id = n.appleID, let url = chatLink(forAppleID: id, bundle: n.bundleID) {
            diag("activate: opened chat link (\(url.scheme ?? ""))")
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: n.bundleID) {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
            return
        }
        diag("activate: opened app only")
        Self.openApp(n.bundleID)
    }

    /// من سجل الإشعار بقاعدة البيانات نطلع رقم/عنوان المرسل ونسوي رابط يفتح المحادثة نفسها.
    private func chatLink(forAppleID id: String, bundle: String) -> URL? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        var u = uuid.uuid
        let blob = withUnsafeBytes(of: &u) { Data($0) }
        var h: OpaquePointer?
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_close_v2(h) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(h, "SELECT data FROM record WHERE uuid = ? LIMIT 1", -1, &st, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(st) }
        _ = blob.withUnsafeBytes { sqlite3_bind_blob(st, 1, $0.baseAddress, Int32(blob.count), nil) }
        guard sqlite3_step(st) == SQLITE_ROW, let b = sqlite3_column_blob(st, 0) else { return nil }
        let data = Data(bytes: b, count: Int(sqlite3_column_bytes(st, 0)))
        guard let pl = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let req = pl["req"] as? [String: Any],
              let ctx = req["uncc"] as? Data,
              let arch = try? PropertyListSerialization.propertyList(from: ctx, format: nil) as? [String: Any],
              let objs = arch["$objects"] as? [Any] else { return nil }

        let bidi = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")
        let strings = objs.compactMap { $0 as? String }.map { $0.components(separatedBy: bidi).joined() }
        // رقم تلفون: + وأرقام (مع مسافات أو شرطات)
        let phone = strings.first { s in
            let digits = s.filter(\.isNumber)
            return digits.count >= 7 && s.allSatisfy { $0.isNumber || " +-()".contains($0) }
        }
        let email = strings.first { $0.contains("@") && $0.contains(".") && !$0.contains(" ") && !$0.hasSuffix("lid") }

        switch bundle {
        case "net.whatsapp.WhatsApp", "desktop.WhatsApp":
            guard let p = phone?.filter(\.isNumber) else { return nil }
            return URL(string: "whatsapp://send?phone=\(p)")
        case "com.apple.MobileSMS":
            guard let handle = phone ?? email,
                  let enc = handle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
            return URL(string: "sms:\(enc)")
        default:
            return nil
        }
    }

    /// يجرب "Show" ثم AXPress على عنصر إشعار أبل.
    private static func pressNotification(_ el: AXUIElement) -> Bool {
        var names: CFArray?
        let r0 = AXUIElementCopyActionNames(el, &names)
        let actions = (names as? [String]) ?? []
        var tried: [String] = []
        for a in actions.filter({ $0.hasPrefix("Name:Show\n") }) + [kAXPressAction as String] {
            let r = AXUIElementPerformAction(el, a as CFString)
            tried.append("\(a.components(separatedBy: "\n").first ?? a)=\(r.rawValue)")
            if r == .success { diag("activate: ok \(tried)"); return true }
        }
        diag("activate: failed (actions \(r0.rawValue)) \(tried)")
        return false
    }

    // MARK: - الرد

    private static func actionNames(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(el, &names)
        return (names as? [String]) ?? []
    }

    private static let replyWords = ["reply", "رد"]
    private static let sendWords = ["send", "إرسال", "ارسال"]

    private static func matches(_ s: String?, _ words: [String]) -> Bool {
        guard let s = s?.lowercased() else { return false }
        return words.contains { s.contains($0) }
    }

    /// أول عنصر بالشجرة يحقق الشرط
    private static func first(in el: AXUIElement, depth: Int = 0, where ok: (AXUIElement) -> Bool) -> AXUIElement? {
        if ok(el) { return el }
        guard depth < 10 else { return nil }
        for k in children(el) { if let f = first(in: k, depth: depth + 1, where: ok) { return f } }
        return nil
    }

    /// يضغط "Reply" على بانر أبل (يفتح خانة الرد المخفية) — نسويه أول ما المستخدم يضغط رد.
    @discardableResult
    func prepareReply(for n: IslandNotification) -> Bool {
        guard let id = n.appleID, let el = bannerElements[id]?.el else { return false }
        replyHold = true
        guard let action = Self.actionNames(el).first(where: { a in
            let name = a.components(separatedBy: "\n").first ?? a
            return Self.matches(name, Self.replyWords)
        }) else {
            diag("reply: no Reply action \(Self.actionNames(el).map { $0.components(separatedBy: "\n").first ?? $0 })")
            return false
        }
        let r = AXUIElementPerformAction(el, action as CFString)
        diag("reply: opened Apple reply field (\(r.rawValue))")
        return r == .success
    }

    func endReply() {
        replyHold = false
    }

    /// يرسل الرد: عبر خانة رد أبل، وإذا ما تنفع نفتح محادثة الواتساب ونرسل منها.
    func reply(to n: IslandNotification, text: String, completion: @escaping (Bool) -> Void) {
        let done: (Bool) -> Void = { [weak self] ok in
            self?.endReply()
            completion(ok)
        }
        if let id = n.appleID, let el = bannerElements[id]?.el {
            sendThroughBanner(el, text: text, attempt: 0) { [weak self] ok in
                if ok { done(true) } else { self?.sendThroughApp(n, text: text, completion: done) }
            }
        } else {
            sendThroughApp(n, text: text, completion: done)
        }
    }

    private func sendThroughBanner(_ banner: AXUIElement, text: String, attempt: Int, completion: @escaping (Bool) -> Void) {
        let root = Self.window(of: banner) ?? banner
        let field = Self.first(in: root) { e in
            let role = Self.str(e, kAXRoleAttribute)
            return role == kAXTextFieldRole as String || role == kAXTextAreaRole as String
        }
        guard let field else {
            // خانة الرد مو مفتوحة؟ نفتحها ونرجع نحاول
            if attempt < 3 {
                if attempt == 0 { _ = Self.actionNames(banner).first(where: { Self.matches($0.components(separatedBy: "\n").first, Self.replyWords) })
                    .map { AXUIElementPerformAction(banner, $0 as CFString) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    self.sendThroughBanner(banner, text: text, attempt: attempt + 1, completion: completion)
                }
            } else {
                diag("reply: no text field in banner")
                completion(false)
            }
            return
        }
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let setOK = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success
        // زر الإرسال: بالعنوان/الوصف/المعرّف
        let send = Self.first(in: root) { e in
            guard Self.str(e, kAXRoleAttribute) == kAXButtonRole as String else { return false }
            return Self.matches(Self.str(e, kAXTitleAttribute), Self.sendWords)
                || Self.matches(Self.str(e, kAXDescriptionAttribute), Self.sendWords)
                || Self.matches(Self.str(e, kAXIdentifierAttribute), Self.sendWords)
        }
        var sent = false
        if setOK, let send {
            sent = AXUIElementPerformAction(send, kAXPressAction as CFString) == .success
        }
        if setOK && !sent {
            sent = AXUIElementPerformAction(field, kAXConfirmAction as CFString) == .success
        }
        diag("reply: via banner set=\(setOK) sendButton=\(send != nil) sent=\(sent)")
        completion(sent)
    }

    /// احتياط للواتساب: نفتح المحادثة بالرابط مع النص، وبعدين نضغط Enter بالواتساب.
    private func sendThroughApp(_ n: IslandNotification, text: String, completion: @escaping (Bool) -> Void) {
        guard let id = n.appleID, let link = chatLink(forAppleID: id, bundle: n.bundleID), link.scheme == "whatsapp",
              let enc = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: link.absoluteString + "&text=" + enc) else {
            diag("reply: no fallback for \(n.bundleID)")
            completion(false)
            return
        }
        NSWorkspace.shared.open(url)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: n.bundleID).first else {
                completion(false); return
            }
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                CGEvent(keyboardEventSource: src, virtualKey: 0x24, keyDown: down)?.postToPid(app.processIdentifier)
            }
            diag("reply: via WhatsApp link + Enter")
            completion(true)
        }
    }

    private static func find(identifier: String, in el: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 12 else { return nil }
        if str(el, kAXIdentifierAttribute)?.uppercased() == identifier { return el }
        var kids = children(el)
        if depth == 0 {
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &v) == .success,
               let wins = v as? [AXUIElement] { kids += wins }
        }
        for k in kids { if let f = find(identifier: identifier, in: k, depth: depth + 1) { return f } }
        return nil
    }

    static func openApp(_ bundle: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    /// لون مميز من أيقونة التطبيق (للتوهج).
    static func accentColor(of image: NSImage) -> Color {
        ColorSampler.vivid(of: image, boost: 1.4, maxSaturation: 0.85, minBrightness: 0.8)
    }
}

/// صور الأشخاص من جهات الاتصال (تطلب الإذن أول مرة).
final class ContactPhotos {
    private let store = CNContactStore()
    private var cache: [String: NSImage?] = [:]
    private let queue = DispatchQueue(label: "contact-photos")

    func photo(for name: String, completion: @escaping (NSImage?) -> Void) {
        if let cached = cache[name] { completion(cached); return }
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined:
            store.requestAccess(for: .contacts) { _, _ in }
            completion(nil)
        case .authorized:
            queue.async {
                let img = self.lookup(name)
                DispatchQueue.main.async {
                    self.cache[name] = img
                    completion(img)
                }
            }
        default:
            completion(nil)
        }
    }

    private func lookup(_ name: String) -> NSImage? {
        let keys = [CNContactThumbnailImageDataKey, CNContactImageDataAvailableKey] as [CNKeyDescriptor]
        let pred = CNContact.predicateForContacts(matchingName: name)
        guard let contacts = try? store.unifiedContacts(matching: pred, keysToFetch: keys) else { return nil }
        for c in contacts where c.imageDataAvailable {
            if let d = c.thumbnailImageData, let img = NSImage(data: d) { return img }
        }
        return nil
    }
}
