import AppKit
import ApplicationServices

/// سجل تشخيص بسيط: ~/Library/Logs/DynamicIsland.log
private let diagFormatter: DateFormatter = {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; f.timeZone = TimeZone(identifier: "UTC"); return f
}()

func diag(_ msg: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland.log")
    let line = "\(diagFormatter.string(from: Date())) \(msg)\n"
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// يلتقط أزرار الصوت والسطوع قبل النظام حتى ما يطلع HUD أبل،
/// ونغيّر المستوى بأنفسنا ونعرضه بالجزيرة. يحتاج صلاحية Accessibility.
final class MediaKeyTap {
    enum Key { case volumeUp, volumeDown, mute, brightnessUp, brightnessDown, keyboardUp, keyboardDown, keyboardToggle }

    /// يرجع true إذا تعاملنا مع الزر (فنبلعه)، false نخليه يكمل للنظام.
    var handler: ((_ key: Key, _ fine: Bool) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retryTimer: Timer?
    private var swallowed = Set<Int>()
    private var loggedEvents = 0

    // NX_KEYTYPE_* من IOKit/hidsystem/ev_keymap.h
    private static let keyMap: [Int: Key] = [0: .volumeUp, 1: .volumeDown, 7: .mute,
                                            2: .brightnessUp, 3: .brightnessDown,
                                            21: .keyboardUp, 22: .keyboardDown, 23: .keyboardToggle]

    var isActive: Bool { tap != nil }

    func start() {
        // يطلب الصلاحية (مرة وحدة) — ونحاول كل ثانيتين لين يوافق المستخدم
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        diag("start: trusted=\(trusted)")
        if trusted, install() { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if AXIsProcessTrusted() {
                if self.install() { t.invalidate() } else { diag("trusted but tapCreate failed") }
            }
        }
    }

    private func install() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                        options: .defaultTap, eventsOfInterest: mask,
                                        callback: { _, type, event, ctx in
            guard let ctx else { return Unmanaged.passUnretained(event) }
            return Unmanaged<MediaKeyTap>.fromOpaque(ctx).takeUnretainedValue().handle(type: type, event: event)
        }, userInfo: ctx) else { diag("tapCreate returned nil"); return false }

        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        diag("tap installed")
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // النظام يوقف الـ tap إذا تأخر؛ نرجع نشغله
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard let ns = NSEvent(cgEvent: event) else { return Unmanaged.passUnretained(event) }
        let code = (ns.data1 & 0xFFFF0000) >> 16
        let state = ((ns.data1 & 0xFFFF) & 0xFF00) >> 8   // 0xA ضغط، 0xB رفع
        if loggedEvents < 40 {
            loggedEvents += 1
            diag("event subtype=\(ns.subtype.rawValue) code=\(code) state=\(state)")
        }
        guard ns.subtype.rawValue == 8, let key = Self.keyMap[code] else {
            return Unmanaged.passUnretained(event)
        }

        let flags = ns.modifierFlags
        // Option لحاله = يفتح إعدادات الصوت/الشاشة — نخليه للنظام
        if flags.contains(.option) && !flags.contains(.shift) { return Unmanaged.passUnretained(event) }
        let fine = flags.contains(.option) && flags.contains(.shift)

        // الـ tap على الـ main run loop، فنقدر ننادي مباشرة
        if state == 0xA {
            let handled = handler?(key, fine) ?? false
            if handled { swallowed.insert(code) } else { swallowed.remove(code) }
            return handled ? nil : Unmanaged.passUnretained(event)
        }
        // "الرفع" نبلعه بس إذا بلعنا الضغطة
        return swallowed.remove(code) != nil ? nil : Unmanaged.passUnretained(event)
    }
}
