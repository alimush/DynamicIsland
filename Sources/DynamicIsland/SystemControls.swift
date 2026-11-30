import AppKit
import CoreAudio
import AudioToolbox

// MARK: - الصوت

/// يراقب صوت جهاز الإخراج الافتراضي (CoreAudio) ويقدر يغيّره.
final class VolumeMonitor: ObservableObject {
    @Published private(set) var volume: Float = 0
    @Published private(set) var isMuted = false
    @Published private(set) var isAvailable = false
    @Published private(set) var deviceName = ""
    @Published private(set) var isBuiltIn = true

    /// يتنادى لما يتغير الصوت من برّا التطبيق (أزرار الكيبورد مثلاً)
    var onExternalChange: (() -> Void)?

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var lastSelfSet = Date.distantPast
    private let queue = DispatchQueue.main

    private var volumeAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private var muteAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private var defaultAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private lazy var changeBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        guard let self else { return }
        let before = (self.volume, self.isMuted)
        self.read()
        if (self.volume, self.isMuted) != before && Date().timeIntervalSince(self.lastSelfSet) > 0.5 {
            self.onExternalChange?()
        }
    }

    private lazy var deviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.attach()
    }

    init() {
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, queue, deviceBlock)
        attach()
    }

    /// يربط المستمع بجهاز الإخراج الحالي (ويعيد الربط لما تغيّر السماعة).
    private func attach() {
        if device != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(device, &volumeAddr, queue, changeBlock)
            AudioObjectRemovePropertyListenerBlock(device, &muteAddr, queue, changeBlock)
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, 0, nil, &size, &id)
        device = id
        AudioObjectAddPropertyListenerBlock(device, &volumeAddr, queue, changeBlock)
        AudioObjectAddPropertyListenerBlock(device, &muteAddr, queue, changeBlock)
        readDeviceInfo()
        read()
    }

    private func readDeviceInfo() {
        // النوع أول، بعدين الاسم: اللي يراقبون الاسم لازم يلقون النوع محدّث
        var transAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                   mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
        var transport = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(device, &transAddr, 0, nil, &size, &transport)
        let builtIn = transport == kAudioDeviceTransportTypeBuiltIn
        if builtIn != isBuiltIn { isBuiltIn = builtIn }

        var nameAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var newName = ""
        if AudioObjectGetPropertyData(device, &nameAddr, 0, nil, &size, &name) == noErr, let n = name {
            newName = n.takeRetainedValue() as String
        }
        if newName != deviceName { deviceName = newName }
    }

    /// أيقونة جهاز الإخراج (AirPods / سماعات / سماعات الماك)
    var deviceSymbol: String { Self.symbol(for: deviceName, builtIn: isBuiltIn) }

    /// أيقونة حسب الاسم — نستخدمها مع الاسم الجديد مباشرة (لأن @Published يبلّغ قبل ما تتحدث القيمة)
    static func symbol(for name: String, builtIn: Bool) -> String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") || n.contains("headphone") || n.contains("buds") { return "headphones" }
        if builtIn { return "laptopcomputer" }
        return "hifispeaker.fill"
    }

    private func read() {
        var v = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
        // ننشر بس اللي تغيّر (كل نشر يعيد رسم الجزيرة)
        let ok = AudioObjectHasProperty(device, &volumeAddr)
            && AudioObjectGetPropertyData(device, &volumeAddr, 0, nil, &size, &v) == noErr
        if ok != isAvailable { isAvailable = ok }
        if abs(v - volume) >= 0.001 { volume = v }
        var m = UInt32(0); size = UInt32(MemoryLayout<UInt32>.size)
        var muted = false
        if AudioObjectHasProperty(device, &muteAddr),
           AudioObjectGetPropertyData(device, &muteAddr, 0, nil, &size, &m) == noErr {
            muted = m != 0
        }
        if muted != isMuted { isMuted = muted }
    }

    func setVolume(_ value: Float) {
        lastSelfSet = Date()
        var v = Float32(min(max(value, 0), 1))
        AudioObjectSetPropertyData(device, &volumeAddr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
        if isMuted && v > 0 { setMuted(false) }
        read()
    }

    func setMuted(_ muted: Bool) {
        lastSelfSet = Date()
        var m = UInt32(muted ? 1 : 0)
        AudioObjectSetPropertyData(device, &muteAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
        read()
    }

    var symbol: String {
        if isMuted || volume == 0 { return "speaker.slash.fill" }
        if volume < 0.33 { return "speaker.wave.1.fill" }
        if volume < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

// MARK: - السطوع

/// يقرا ويغيّر سطوع الشاشة المدمجة عبر DisplayServices (إطار خاص من أبل).
final class BrightnessMonitor: ObservableObject {
    @Published private(set) var brightness: Float = 0
    @Published private(set) var isAvailable = false

    /// big = تغيير كبير وسريع (غالباً من الكيبورد)، مو السطوع التلقائي
    var onExternalChange: ((_ big: Bool) -> Void)?

    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias Callback = @convention(c) (CFNotificationCenter?, UnsafeMutableRawPointer?,
                                                 CFNotificationName?, UnsafeRawPointer?, CFDictionary?) -> Void
    private typealias RegisterFn = @convention(c) (CGDirectDisplayID, UnsafeMutableRawPointer?, Callback) -> Int32

    private var getFn: GetFn?
    private var setFn: SetFn?
    private var display: CGDirectDisplayID = CGMainDisplayID()
    private var lastSelfSet = Date.distantPast
    private var history: [(Date, Float)] = []

    init() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let g = dlsym(h, "DisplayServicesGetBrightness"),
              let s = dlsym(h, "DisplayServicesSetBrightness") else { return }
        getFn = unsafeBitCast(g, to: GetFn.self)
        setFn = unsafeBitCast(s, to: SetFn.self)

        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        display = ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()

        read()

        if let r = dlsym(h, "DisplayServicesRegisterForBrightnessChangeNotifications") {
            let register = unsafeBitCast(r, to: RegisterFn.self)
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            _ = register(display, ctx) { _, observer, _, _, _ in
                guard let observer else { return }
                let me = Unmanaged<BrightnessMonitor>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { me.changed() }
            }
        }
    }

    private func read() {
        guard let getFn else { return }
        var b: Float = 0
        let ok = getFn(display, &b) == 0
        // ننشر بس لو تغيّر فعلاً — النظام يبعث إشعارات كثيرة (السطوع التلقائي) وكل نشر يعيد رسم الجزيرة
        if ok != isAvailable { isAvailable = ok }
        if abs(b - brightness) >= 0.002 { brightness = b }
    }

    private func changed() {
        read()
        let now = Date()
        history.append((now, brightness))
        history.removeAll { now.timeIntervalSince($0.0) > 0.5 }
        guard now.timeIntervalSince(lastSelfSet) > 0.5 else { return }
        // السطوع التلقائي يغيّر شوي شوي؛ أزرار الكيبورد تغيّر ~٦٪ دفعة وحدة.
        // نعرض الشريط بس لو التغيير خلال نص ثانية ≥ ٣٪.
        let swing = history.map { abs(brightness - $0.1) }.max() ?? 0
        onExternalChange?(swing >= 0.03)
    }

    func setBrightness(_ value: Float) {
        guard let setFn else { return }
        lastSelfSet = Date()
        _ = setFn(display, min(max(value, 0), 1))
        read()
    }

    var symbol: String { brightness < 0.5 ? "sun.min.fill" : "sun.max.fill" }
}

// MARK: - تأخير السماعة

/// كم يتأخر الصوت من الماك لين تسمعه (سماعات البلوتوث تتأخر ~٠٫١٥–٠٫٢٥ ثانية) — نقراه من جهاز الصوت نفسه.
enum OutputLatency {
    static func seconds() -> Double {
        var dev = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr,
              dev != kAudioObjectUnknown else { return 0 }

        func u32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> Double {
            var v: UInt32 = 0
            var s = UInt32(MemoryLayout<UInt32>.size)
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyData(obj, &a, 0, nil, &s, &v) == noErr ? Double(v) : 0
        }
        var rate: Float64 = 48000
        size = UInt32(MemoryLayout<Float64>.size)
        addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                          mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &rate)
        guard rate > 0 else { return 0 }

        var frames = u32(dev, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput)
        frames += u32(dev, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput)
        frames += u32(dev, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal)
        // أول stream للإخراج
        addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                                          mElement: kAudioObjectPropertyElementMain)
        var ssize: UInt32 = 0
        if AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &ssize) == noErr, ssize >= UInt32(MemoryLayout<AudioStreamID>.size) {
            var streams = [AudioStreamID](repeating: 0, count: Int(ssize) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(dev, &addr, 0, nil, &ssize, &streams) == noErr, let first = streams.first {
                frames += u32(first, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal)
            }
        }
        return min(max(frames / rate, 0), 0.6)
    }
}
