import AppKit
import CoreAudio

/// نوع التسجيل الشغال
enum RecordingKind: Equatable {
    case screen   // تسجيل/مشاركة الشاشة
    case mic      // المايك شغال (تسجيل صوت، مكالمة…)
}

/// يراقب تسجيل الشاشة (عبر SkyLight) واستخدام المايك (عبر CoreAudio).
final class RecordingMonitor: ObservableObject {
    @Published private(set) var screenSince: Date?
    @Published private(set) var micSince: Date?
    /// التطبيق اللي يستخدم المايك (واتساب، فيس تايم، زوم…)
    @Published private(set) var micApp: MicApp?

    var isScreenRecording: Bool { screenSince != nil }
    var isMicInUse: Bool { micSince != nil }

    private typealias WatcherFn = @convention(c) () -> Bool
    private var isWatched: WatcherFn?
    private var timer: Timer?

    private var inputDevice = AudioObjectID(kAudioObjectUnknown)
    private var runningAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var defaultInputAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private lazy var micBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readMic() }
    private lazy var inputChangeBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.attachInput() }

    init() {
        // دالة خاصة من أبل: true لما أحد "يتفرج" على الشاشة (تسجيل أو مشاركة)
        if let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
           let sym = dlsym(h, "SLSIsScreenWatcherPresent") ?? dlsym(h, "CGSIsScreenWatcherPresent") {
            isWatched = unsafeBitCast(sym, to: WatcherFn.self)
        }
    }

    func start() {
        pollScreen()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.pollScreen() }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultInputAddr, .main, inputChangeBlock)
        attachInput()
    }

    /// يوقف تسجيل الشاشة باختصار النظام (⌘⌃⎋) — يشتغل مع تسجيل ⌘⇧5 و QuickTime.
    /// يرجع true إذا وقف فعلاً.
    func stopScreenRecording(completion: @escaping (Bool) -> Void) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0x35, keyDown: down)   // Escape
            e?.flags = [.maskCommand, .maskControl]
            e?.post(tap: .cghidEventTap)
        }
        diag("recording: sent stop shortcut")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.pollScreen()
            completion(!self.isScreenRecording)
        }
    }

    private func pollScreen() {
        // وقت المايك شغال: نتأكد منو يستخدمه (يتغير لو انتقلت المكالمة لتطبيق ثاني)
        if micSince != nil {
            let app = CallController.currentMicApp()
            if app != micApp { micApp = app }
        }
        let on = isWatched?() ?? false
        if on && screenSince == nil { screenSince = Date(); diag("recording: screen started") }
        if !on && screenSince != nil { screenSince = nil; diag("recording: screen stopped") }
    }

    private func attachInput() {
        if inputDevice != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(inputDevice, &runningAddr, .main, micBlock)
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultInputAddr, 0, nil, &size, &id)
        inputDevice = id
        if id != kAudioObjectUnknown {
            AudioObjectAddPropertyListenerBlock(id, &runningAddr, .main, micBlock)
        }
        readMic()
    }

    private func readMic() {
        var running = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        let ok = inputDevice != kAudioObjectUnknown
            && AudioObjectGetPropertyData(inputDevice, &runningAddr, 0, nil, &size, &running) == noErr
        let on = ok && running != 0
        if on && micSince == nil {
            micApp = CallController.currentMicApp()
            micSince = Date()
            diag("recording: mic started by \(micApp?.bundleID ?? "?") call=\(micApp?.isCall ?? false)")
        }
        if !on && micSince != nil { micSince = nil; micApp = nil; diag("recording: mic stopped") }
    }

    /// للمعاينة (Snapshot) بس
    func previewCall(_ app: MicApp) { micApp = app; micSince = Date().addingTimeInterval(-83) }

    static func format(since: Date, at now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(since)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}
