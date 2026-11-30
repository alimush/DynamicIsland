import AppKit
import ApplicationServices
import CoreAudio

/// التطبيق اللي يستخدم المايك (مكالمة أو غيرها)
struct MicApp: Equatable {
    let bundleID: String
    let pid: pid_t
    let name: String
    let icon: NSImage?
    /// مكالمة نعرف نسدها (واتساب، فيس تايم، زوم…)
    let isCall: Bool

    static func == (a: Self, b: Self) -> Bool { a.bundleID == b.bundleID && a.pid == b.pid }
}

/// يعرف منو يستخدم المايك، ويسد المكالمة بزر التطبيق نفسه.
enum CallController {
    /// تطبيقات المكالمات المعروفة
    static let callApps: Set<String> = [
        "net.whatsapp.WhatsApp", "desktop.WhatsApp", "com.apple.FaceTime", "us.zoom.xos",
        "com.microsoft.teams2", "com.microsoft.teams", "ru.keepcoder.Telegram", "com.tdesktop.Telegram",
        "org.telegram.desktop", "com.hnc.Discord", "com.tinyspeck.slackmacgap", "com.cisco.webexmeetingsapp",
        "com.skype.skype", "com.facebook.archon", "org.whispersystems.signal-desktop", "com.viber.osx",
        // المتصفحات (Google Meet وغيره)
        "com.google.Chrome", "com.apple.Safari", "com.brave.Browser", "company.thebrowser.Browser",
        "com.microsoft.edgemac", "org.mozilla.firefox", "com.operasoftware.Opera",
    ]

    /// خدمات النظام اللي تسوي المكالمة نيابة عن فيس تايم (ومكالمات الآيفون)
    private static let faceTimeServices = ["com.apple.avconferenced", "com.apple.TelephonyUtilities",
                                           "com.apple.callservicesd", "com.apple.FaceTime"]

    // MARK: - منو يستخدم المايك

    /// من قائمة عمليات الصوت (macOS 14+): أول تطبيق يسجّل من المايك الحين
    static func currentMicApp() -> MicApp? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr
        else { return nil }

        var candidates: [(bundle: String, pid: pid_t)] = []
        for id in ids {
            var input: UInt32 = 0
            var s = UInt32(MemoryLayout<UInt32>.size)
            var ia = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &ia, 0, nil, &s, &input) == noErr, input != 0 else { continue }
            var pid: pid_t = 0
            s = UInt32(MemoryLayout<pid_t>.size)
            var pa = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(id, &pa, 0, nil, &s, &pid)
            var bid: Unmanaged<CFString>?
            s = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var ba = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(id, &ba, 0, nil, &s, &bid)
            // تطبيقنا نفسه (تحليل إيقاع الأغاني) مو مكالمة
            let bundleID = (bid?.takeRetainedValue() as String?) ?? ""
            if pid == getpid() || bundleID == Bundle.main.bundleIdentifier { continue }
            candidates.append((bundleID, pid))
        }
        // نفضّل تطبيق مكالمات معروف
        let pick = candidates.first { callApps.contains(appBundle(for: $0.bundle)) } ?? candidates.first
        guard let pick else { return nil }

        let bundle = appBundle(for: pick.bundle)
        // نجيب التطبيق الأساسي (مو عملية مساعدة مثل "Google Chrome Helper")
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
            ?? NSRunningApplication(processIdentifier: pick.pid)
        let name = app?.localizedName ?? bundle.components(separatedBy: ".").last ?? bundle
        return MicApp(bundleID: bundle, pid: app?.processIdentifier ?? pick.pid, name: name, icon: app?.icon,
                      isCall: callApps.contains(bundle))
    }

    /// عمليات مساعدة → التطبيق الأساسي
    private static func appBundle(for b: String) -> String {
        if faceTimeServices.contains(b) { return "com.apple.FaceTime" }
        if b.hasPrefix("com.google.Chrome") { return "com.google.Chrome" }
        if b.hasPrefix("com.microsoft.teams2") { return "com.microsoft.teams2" }
        if b.hasPrefix("com.hnc.Discord") { return "com.hnc.Discord" }
        if b.hasPrefix("com.tinyspeck.slackmacgap") { return "com.tinyspeck.slackmacgap" }
        if b.hasPrefix("us.zoom") { return "us.zoom.xos" }
        if b.hasPrefix("com.brave.Browser") { return "com.brave.Browser" }
        if b.hasPrefix("com.microsoft.edgemac") { return "com.microsoft.edgemac" }
        if b.hasPrefix("com.apple.WebKit") { return "com.apple.Safari" }
        return b
    }

    // MARK: - سد المكالمة

    /// كلمات زر الإنهاء (مرتبة: الأدق أول). exact = لازم الزر اسمه بالضبط هالكلمة
    /// (حتى "leave" ما تطابق "Leave group" مثلاً)
    private static let endWords: [(word: String, exact: Bool)] = [
        ("end call", false), ("hang up", false), ("leave call", false), ("leave meeting", false),
        ("end meeting", false), ("إنهاء المكالمة", false), ("مغادرة الاجتماع", false), ("إغلاق الخط", false),
        ("end", true), ("leave", true), ("disconnect", true), ("إنهاء", true), ("مغادرة", true), ("قطع الاتصال", true),
    ]

    /// أي زر فيه هالكلمات ما نلمسه أبداً
    private static let forbidden = ["group", "chat", "community", "channel", "server", "مجموعة", "محادثة", "قناة", "مجتمع"]

    /// يدور على زر الإنهاء بنوافذ التطبيق ويضغطه. وإذا ما لقى، يجرب اختصار التطبيق.
    static func endCall(_ app: MicApp) -> Bool {
        let el = AXUIElementCreateApplication(app.pid)
        // المتصفحات: نفعّل شجرة الويب للـ Accessibility حتى نشوف أزرار الصفحة (Meet)
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var wins: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &wins)
        var buttons: [(AXUIElement, Int)] = []
        for w in (wins as? [AXUIElement]) ?? [] { collectEndButtons(w, depth: 0, into: &buttons) }
        buttons.sort { $0.1 < $1.1 }
        diag("call: candidates in \(app.bundleID): " + buttons.prefix(6).map { "[\($0.1)] \(describe($0.0))" }.joined(separator: " | "))
        lastCandidates = buttons.map(\.0)
        if let best = buttons.first {
            let r = AXUIElementPerformAction(best.0, kAXPressAction as CFString)
            diag("call: pressed end button (rank \(best.1)) in \(app.bundleID) → \(r.rawValue)")
            if r == .success { return true }
        }
        // احتياط: اختصار التطبيق
        if let shortcut = shortcuts[app.bundleID] {
            postKey(shortcut.key, flags: shortcut.flags, to: app.pid)
            diag("call: sent hang-up shortcut to \(app.bundleID)")
            return true
        }
        diag("call: no end button found in \(app.bundleID) (\(buttons.count) candidates)")
        return false
    }

    /// المرشحين من آخر محاولة (للمحاولة الثانية بالنقر)
    private static var lastCandidates: [AXUIElement] = []

    /// المحاولة الثانية: نقرة ماوس حقيقية على مكان الزر (بعض التطبيقات ما تستجيب لـ AXPress)
    static func clickFallback(_ app: MicApp) -> Bool {
        guard let btn = lastCandidates.first, let f = frame(btn) else { return false }
        let p = CGPoint(x: f.midX, y: f.midY)
        let src = CGEventSource(stateID: .hidSystemState)
        // نجيب التطبيق للأمام حتى النقرة توصل لزره
        NSRunningApplication(processIdentifier: app.pid)?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
            }
            diag("call: clicked end button at \(Int(p.x)),\(Int(p.y))")
        }
        return true
    }

    private static func describe(_ el: AXUIElement) -> String {
        let parts = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXHelpAttribute]
            .compactMap { str(el, $0) }.filter { !$0.isEmpty }
        let fr = frame(el).map { " @\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? ""
        return parts.joined(separator: "/") + fr
    }

    private static func frame(_ el: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success,
              let p, let s else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    private static func collectEndButtons(_ el: AXUIElement, depth: Int, into out: inout [(AXUIElement, Int)]) {
        guard depth < 25, out.count < 30 else { return }
        let role = str(el, kAXRoleAttribute)
        if role == kAXButtonRole as String || role == "AXLink" {
            let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
                .compactMap { str(el, $0)?.lowercased().trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if let rank = rank(labels) { out.append((el, rank)) }
        }
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success,
           let kids = v as? [AXUIElement] {
            for k in kids { collectEndButtons(k, depth: depth + 1, into: &out) }
        }
    }

    /// أصغر رقم = أدق تطابق
    private static func rank(_ labels: [String]) -> Int? {
        if labels.contains(where: { l in forbidden.contains { l.contains($0) } }) { return nil }
        for (i, entry) in endWords.enumerated() {
            for l in labels {
                if l == entry.word { return i * 2 }
                if !entry.exact {
                    let pattern = "(^|[^a-z])" + NSRegularExpression.escapedPattern(for: entry.word) + "($|[^a-z])"
                    if l.range(of: pattern, options: .regularExpression) != nil { return i * 2 + 1 }
                }
            }
        }
        return nil
    }

    private static let shortcuts: [String: (key: CGKeyCode, flags: CGEventFlags)] = [
        "com.microsoft.teams2": (0x04, [.maskCommand, .maskShift]),       // ⌘⇧H
        "com.microsoft.teams": (0x04, [.maskCommand, .maskShift]),
        "com.tinyspeck.slackmacgap": (0x04, [.maskCommand, .maskShift]),  // ⌘⇧H (هَدل)
    ]

    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags, to pid: pid_t) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
            e?.flags = flags
            e?.postToPid(pid)
        }
    }

    private static func str(_ el: AXUIElement, _ a: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, a as CFString, &v) == .success else { return nil }
        return v as? String
    }
}
