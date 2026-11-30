import AVFoundation
import CoreMedia
import Foundation
import Speech

/// كلمة مسموعة من الأغنية ومتى انقالت
struct HeardWord {
    let text: String
    let date: Date
}

/// "يسمع" الأغنية: يحوّل الصوت الطالع من الماك لكلمات بمحرك التفريغ مال النظام (SpeechAnalyzer — على الجهاز نفسه،
/// ما يطلع شي للإنترنت) حتى نعرف أي سطر ينغنّى هسه بالضبط، مهما كانت سرعة النسخة أو مقدمتها.
final class LyricListener {
    /// كلمات مسموعة بأوقاتها (على الـ main)
    var onWords: (([HeardWord]) -> Void)?
    private(set) var running = false
    private(set) var localeID = ""
    private var session: AnyObject?

    /// هل موديل هاي اللغة منزّل على الجهاز؟
    static func isInstalled(_ locale: Locale) async -> Bool {
        guard #available(macOS 26.0, *) else { return false }
        let lang = locale.language.languageCode?.identifier
        return await SpeechTranscriber.installedLocales.contains { $0.language.languageCode?.identifier == lang }
    }

    func start(locale: Locale) {
        guard #available(macOS 26.0, *) else { diag("listen: needs macOS 26"); return }
        if running, locale.identifier == localeID { return }
        stop()
        running = true
        localeID = locale.identifier
        let s = Session(locale: locale) { [weak self] words in
            DispatchQueue.main.async { self?.onWords?(words) }
        }
        session = s
        AudioPulse.shared.onSamples = { [weak s] samples, date, rate in s?.feed(samples, date: date, rate: rate) }
        Task { await s.run() }
    }

    func stop() {
        guard running else { return }
        running = false
        AudioPulse.shared.onSamples = nil
        if #available(macOS 26.0, *), let s = session as? Session { s.finish() }
        session = nil
    }

    @available(macOS 26.0, *)
    private final class Session: @unchecked Sendable {
        private let locale: Locale
        private let deliver: ([HeardWord]) -> Void
        private var continuation: AsyncStream<AnalyzerInput>.Continuation?
        private var target: AVAudioFormat?
        private var converter: AVAudioConverter?
        private var sourceFormat: AVAudioFormat?
        private var t0: Date?
        private var fed: Int64 = 0
        private let lock = NSLock()
        private var analyzer: SpeechAnalyzer?

        init(locale: Locale, deliver: @escaping ([HeardWord]) -> Void) {
            self.locale = locale
            self.deliver = deliver
        }

        func run() async {
            guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                diag("listen: language not supported (\(locale.identifier))"); return
            }
            let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [],
                                                attributeOptions: [.audioTimeRange])
            var status = await AssetInventory.status(forModules: [transcriber])
            if status != .installed {
                // اللغة منزّلة على الجهاز أصلاً بس لازم "تتفعّل" لهذا التطبيق (ما ننزّل لغات جديدة من عدنا)
                let onDisk = await SpeechTranscriber.installedLocales.contains { $0.identifier == supported.identifier }
                guard onDisk else {
                    diag("listen: speech model for \(supported.identifier) is not on this Mac (status \(status))"); return
                }
                if let req = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    do { try await req.downloadAndInstall() } catch { diag("listen: activating model failed (\(error.localizedDescription))") }
                }
                status = await AssetInventory.status(forModules: [transcriber])
                guard status == .installed else { diag("listen: model still not ready (status \(status))"); return }
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                diag("listen: no audio format"); return
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
            lock.lock()
            target = format
            continuation = cont
            self.analyzer = analyzer
            lock.unlock()
            do {
                try await analyzer.start(inputSequence: stream)
                diag("listen: started (\(supported.identifier), \(Int(format.sampleRate)) Hz)")
                for try await result in transcriber.results {
                    var words: [HeardWord] = []
                    lock.lock(); let start = t0; lock.unlock()
                    guard let start else { continue }
                    for run in result.text.runs {
                        guard let range = run.audioTimeRange else { continue }
                        let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        words.append(HeardWord(text: text, date: start.addingTimeInterval(range.start.seconds)))
                    }
                    if !words.isEmpty { deliver(words) }
                }
            } catch {
                diag("listen: stopped (\(error.localizedDescription))")
            }
        }

        func finish() {
            lock.lock()
            continuation?.finish()
            continuation = nil
            let a = analyzer
            analyzer = nil
            lock.unlock()
            Task { await a?.cancelAndFinishNow() }
        }

        /// من طابور الصوت: عيّنات مونو → نحولها لصيغة الموديل ونبعثها
        func feed(_ samples: [Float], date: Date, rate: Double) {
            lock.lock()
            defer { lock.unlock() }
            guard let cont = continuation, let target, !samples.isEmpty else { return }
            if sourceFormat?.sampleRate != rate {
                sourceFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
                converter = sourceFormat.flatMap { AVAudioConverter(from: $0, to: target) }
            }
            guard let sourceFormat, let converter,
                  let inBuf = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            inBuf.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { inBuf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            let cap = AVAudioFrameCount(Double(samples.count) * target.sampleRate / rate) + 32
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
            var given = false
            var err: NSError?
            converter.convert(to: outBuf, error: &err) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return inBuf
            }
            guard err == nil, outBuf.frameLength > 0 else { return }
            if t0 == nil { t0 = date.addingTimeInterval(-Double(samples.count) / rate) }
            let start = CMTime(value: fed, timescale: CMTimeScale(target.sampleRate))
            fed += Int64(outBuf.frameLength)
            cont.yield(AnalyzerInput(buffer: outBuf, bufferStartTime: start))
        }
    }
}
