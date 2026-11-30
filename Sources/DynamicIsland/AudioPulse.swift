import Accelerate
import AppKit
import CoreAudio

/// أي شي يتحرك ويه الإيقاع (الموجات، التوهج)
protocol PulseReceiver: AnyObject {
    /// bands: مستوى كل نطاق تردد (٠…١) من الواطي للعالي، bass: قوة البيس، beat: ضربة جديدة
    func pulse(bands: [Float], bass: Float, beat: Bool)
    /// ما عدنا أرقام حقيقية (وقفت الموسيقى أو ما فيه صلاحية) → نرجع للحركة العادية
    func pulseEnded()
}

/// يحلل صوت الماك (اللي طالع من السماعات) حتى الموجات تتحرك ويه الأغنية الحقيقية.
/// يستخدم Core Audio Tap (macOS 14.2+): الصوت يتحلل بالذاكرة بس — ما يتسجل ولا ينحفظ ولا يطلع من الجهاز.
/// خصائص الصوت لكل إطار (للمزامنة التلقائية ويه الكلمات) — أرقام بس، مو صوت
struct AudioFeature {
    let date: Date
    /// طاقة نطاق صوت المغني (٣٠٠–٣٤٠٠ هيرتز)
    let vocal: Float
    /// قد ما زادت الطاقة بهذا النطاق عن الإطار اللي قبله (بداية مقطع/كلمة)
    let flux: Float
    let low: Float
    let total: Float
    /// طاقة نفس النطاق بفرق القناتين (يسار − يمين): المغني بالنص فما يطلع هنا
    let side: Float
}

final class AudioPulse {
    static let shared = AudioPulse()
    /// دفعات من خصائص الصوت (على الـ main)
    var onFeatures: (([AudioFeature]) -> Void)?
    /// عيّنات الصوت الخام (مونو) — على طابور الصوت. لتعرّف الكلمات.
    var onSamples: (([Float], Date, Double) -> Void)?
    private var featBatch: [AudioFeature] = []
    private var prevAmp: [Float] = []
    static let bandCount = 7

    private let receivers = NSHashTable<AnyObject>.weakObjects()
    private let ioQueue = DispatchQueue(label: "audio.pulse", qos: .userInteractive)

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private(set) var isRunning = false
    /// وصلتنا أرقام فيها صوت مؤخراً
    private(set) var isLive = false
    private var stopWork: DispatchWorkItem?

    // التحليل (على طابور الصوت)
    private static let fftSize = 1024
    private let log2n = vDSP_Length(10)
    private var fftSetup: FFTSetup?
    private var window = [Float](repeating: 0, count: AudioPulse.fftSize)
    private var ring = [Float](repeating: 0, count: AudioPulse.fftSize)
    private var sideRing = [Float](repeating: 0, count: AudioPulse.fftSize)
    private var ringFill = 0
    private var sampleRate: Double = 48000
    private var channels = 2
    private var smooth = [Float](repeating: 0, count: AudioPulse.bandCount)
    private var peaks = [Float](repeating: 1e-4, count: AudioPulse.bandCount)
    private var bassAvg: Float = 0
    private var lastBeat = Date.distantPast
    private var lastEmit = Date.distantPast
    private var lastSound = Date.distantPast
    private var loggedLevels = 0

    private init() {
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
    }

    func add(_ r: PulseReceiver) { receivers.add(r) }

    // MARK: - تشغيل / إيقاف

    /// يبدأ (أو يكمل) التحليل
    func start() {
        stopWork?.cancel(); stopWork = nil
        guard !isRunning else { return }
        if #available(macOS 14.2, *) {
            do {
                try createTap()
                isRunning = true
                diag("pulse: started (\(Int(sampleRate)) Hz, \(channels) ch)")
            } catch {
                diag("pulse: failed \(error)")
                teardown()
            }
        }
    }

    /// يوقف بعد مهلة (حتى الوقفات القصيرة ما تعيد كل شي)
    func stop(after delay: TimeInterval = 3) {
        guard isRunning, stopWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopWork = nil
            self.teardown()
            self.isRunning = false
            self.setLive(false)
            diag("pulse: stopped")
        }
        stopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// جهاز الصوت تغيّر (سماعة اتصلت) → نعيد الربط
    func restart() {
        guard isRunning else { return }
        teardown()
        isRunning = false
        start()
    }

    struct TapError: Error, CustomStringConvertible {
        let step: String; let status: OSStatus
        var description: String { "\(step) (\(status))" }
    }

    @available(macOS 14.2, *)
    private func createTap() throws {
        // tap عام على كل الصوت الطالع (ستيريو)، بدون ما نكتم شي
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        var st = AudioHardwareCreateProcessTap(desc, &tap)
        guard st == noErr else { throw TapError(step: "create tap", status: st) }
        tapID = tap

        // صيغة الصوت
        var fmt = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &fmt) == noErr, fmt.mSampleRate > 0 {
            sampleRate = fmt.mSampleRate
            channels = max(Int(fmt.mChannelsPerFrame), 1)
        }

        // جهاز "مجمّع" خاص (ما يبين بالإعدادات) يقرا من الـ tap
        guard let outputUID = Self.defaultOutputUID() else { throw TapError(step: "output uid", status: -1) }
        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DynamicIsland Pulse",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        st = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg)
        guard st == noErr else { throw TapError(step: "aggregate", status: st) }
        aggregateID = agg

        st = AudioDeviceCreateIOProcIDWithBlock(&procID, agg, ioQueue) { [weak self] _, input, _, _, _ in
            self?.process(input)
        }
        guard st == noErr, let procID else { throw TapError(step: "io proc", status: st) }
        st = AudioDeviceStart(agg, procID)
        guard st == noErr else { throw TapError(step: "start", status: st) }
    }

    private func teardown() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if #available(macOS 14.2, *), tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        ioQueue.async { self.ringFill = 0 }
    }

    private static func defaultOutputUID() -> String? {
        var dev = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr
        else { return nil }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        addr.mSelector = kAudioDevicePropertyDeviceUID
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    // MARK: - التحليل (طابور الصوت)

    private func process(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, let data = first.mData else { return }
        let floats = data.assumingMemoryBound(to: Float.self)
        let interleaved = list.count == 1 ? max(Int(first.mNumberChannels), 1) : 1
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / interleaved
        let second = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil

        let wantSamples = onSamples != nil
        var mono: [Float] = []
        if wantSamples { mono.reserveCapacity(frames) }
        defer { if wantSamples, !mono.isEmpty { onSamples?(mono, Date(), sampleRate) } }
        for i in 0..<frames {
            // نخلط القناتين لقناة وحدة
            var v = floats[i * interleaved]
            var sd: Float = 0
            if interleaved > 1 {
                let r = floats[i * interleaved + 1]
                sd = (v - r) * 0.5
                v = (v + r) * 0.5
            } else if let second {
                sd = (v - second[i]) * 0.5
                v = (v + second[i]) * 0.5
            }
            if wantSamples { mono.append(v) }
            ring[ringFill] = v
            sideRing[ringFill] = sd
            ringFill += 1
            if ringFill == Self.fftSize {
                analyze()
                // نص الإطار يتداخل ويه الجاي (أنعم)
                let half = Self.fftSize / 2
                ring.withUnsafeMutableBufferPointer { b in
                    b.baseAddress!.update(from: b.baseAddress! + half, count: half)
                }
                sideRing.withUnsafeMutableBufferPointer { b in
                    b.baseAddress!.update(from: b.baseAddress! + half, count: half)
                }
                ringFill = half
            }
        }
    }

    /// حدود النطاقات (هيرتز): بيس عميق ← بيس ← … ← حدة
    private static let edges: [Double] = [35, 90, 200, 450, 1000, 2400, 5500, 12000]

    /// طيف إشارة (مربعات المقادير)
    private func spectrum(_ signal: [Float]) -> [Float] {
        let n = Self.fftSize
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(signal, 1, window, 1, &windowed, 1, vDSP_Length(n))
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        guard let fftSetup else { return mags }
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }
        return mags
    }

    private func analyze() {
        guard let fftSetup else { return }
        let n = Self.fftSize
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(ring, 1, window, 1, &windowed, 1, vDSP_Length(n))

        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }

        let binHz = sampleRate / Double(n)
        var raw = [Float](repeating: 0, count: Self.bandCount)
        var total: Float = 0
        for b in 0..<Self.bandCount {
            let lo = max(1, Int(Self.edges[b] / binHz)), hi = min(n / 2 - 1, max(lo + 1, Int(Self.edges[b + 1] / binHz)))
            var sum: Float = 0
            vDSP_sve(Array(mags[lo..<hi]), 1, &sum, vDSP_Length(hi - lo))
            let amp = sqrtf(sum / Float(hi - lo))
            raw[b] = amp
            total += amp
        }

        let now = Date()
        // خصائص للمزامنة التلقائية: طاقة نطاق الصوت البشري + الزيادة عن الإطار السابق
        if onFeatures != nil {
            let vLo = max(1, Int(300 / binHz)), vHi = min(n / 2 - 1, Int(3400 / binHz))
            if prevAmp.count != vHi - vLo { prevAmp = [Float](repeating: 0, count: vHi - vLo) }
            var vocal: Float = 0, flux: Float = 0
            for i in vLo..<vHi {
                let a = sqrtf(mags[i])
                vocal += a
                let d = a - prevAmp[i - vLo]
                if d > 0 { flux += d }
                prevAmp[i - vLo] = a
            }
            let k = Float(vHi - vLo)
            let sm = spectrum(sideRing)
            var side: Float = 0
            for i in vLo..<vHi { side += sqrtf(sm[i]) }
            featBatch.append(AudioFeature(date: now, vocal: vocal / k, flux: flux / k, low: raw[0] + raw[1], total: total,
                                          side: side / k))
            if featBatch.count >= 16 {
                let batch = featBatch
                featBatch = []
                DispatchQueue.main.async { self.onFeatures?(batch) }
            }
        }
        // سكوت تقريباً → ما نحرك شي
        let silent = total < 1e-4
        if !silent { lastSound = now }

        var levels = [Float](repeating: 0, count: Self.bandCount)
        for b in 0..<Self.bandCount {
            // كل نطاق يتعلم أعلى مستوى إله ويخفت ببطء — حتى الأغاني الهادية تتحرك
            peaks[b] = max(raw[b], peaks[b] * 0.996, 2e-3)
            var l = raw[b] / peaks[b]
            l = powf(min(l, 1), 1.4)   // نزيد الفرق بين الواطي والعالي
            // صعود سريع ونزول هادي
            let k: Float = l > smooth[b] ? 0.65 : 0.18
            smooth[b] += (l - smooth[b]) * k
            levels[b] = smooth[b]
        }

        // الضربة: البيس قفز فوق معدّله
        let bassRaw = (raw[0] + raw[1]) * 0.5
        let isBeat = !silent && bassRaw > bassAvg * 1.45 && bassRaw > (peaks[0] + peaks[1]) * 0.2
            && now.timeIntervalSince(lastBeat) > 0.22
        bassAvg = bassAvg * 0.94 + bassRaw * 0.06
        if isBeat { lastBeat = now }
        let bass = (levels[0] + levels[1]) * 0.5

        // للواجهة ~٢٤ مرة بالثانية (والحركة بين التحديثات ناعمة)
        guard now.timeIntervalSince(lastEmit) >= 1.0 / 24 || isBeat else { return }
        lastEmit = now
        let live = now.timeIntervalSince(lastSound) < 1.2
        if loggedLevels < 3, !silent {
            loggedLevels += 1
            diag("pulse: levels " + levels.map { String(format: "%.2f", $0) }.joined(separator: " "))
        }
        DispatchQueue.main.async {
            self.setLive(live)
            guard live else { return }
            for case let r as PulseReceiver in self.receivers.allObjects {
                r.pulse(bands: levels, bass: bass, beat: isBeat)
            }
        }
    }

    private func setLive(_ on: Bool) {
        guard on != isLive else { return }
        isLive = on
        if !on { for case let r as PulseReceiver in receivers.allObjects { r.pulseEnded() } }
    }
}
