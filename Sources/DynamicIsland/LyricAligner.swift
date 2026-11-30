import Foundation

/// المزامنة التلقائية: نقارن صوت الأغنية الحقيقي ويه توقيت الكلمات.
///
/// الفكرة: المغني يسكت لحظة قبل كل سطر وبعدين يبدأ — فعند بداية كل سطر "صوت المغني" يرتفع.
/// لكل سطر نقيس هالارتفاع على إزاحات من −١٫٥ لـ +١٫٥ ثانية، ونجمع على كل الأسطر:
/// الإزاحة اللي يطلع عندها أكبر ارتفاع هي الفرق الحقيقي بين الكلمات والصوت.
///
/// نسخ slowed / sped up: سرعتها تنحسب من طول الفيديو وممكن تكون غلط ١–٢٪ (فالكلمات تنحرف مع الوقت)،
/// فنجرب سرعات قريبة ونختار اللي تخلي الأسطر كلها متفقة.
///
/// الإشارة ضعيفة بسطر واحد، فما نثق إلا بعد أسطر كثيرة متفقة وبدلالة إحصائية عالية (جربناها على أغاني حقيقية).
struct AlignCore {
    static let span = 1.5          // أقصى إزاحة نبحثها (ثانية)
    static let win = 0.7           // نافذة "قبل" و"بعد" بداية السطر
    static let step = 0.02
    static let count = Int((2 * span / step).rounded()) + 1   // ١٥١ إزاحة
    static let minLines = 14
    static let lockT: Float = 5.0
    /// سرعات نجربها (نسبة لتوقيت الكلمات الحالي): ±٨٪ بخطوة ٠٫٢٥٪
    static let scales: [Double] = stride(from: -0.08, through: 0.0801, by: 0.0025).map { 1 + ($0 * 10_000).rounded() / 10_000 }

    struct Result { var scale: Double; var offset: Double; var t: Float; var lines: Int }

    // خصائص الصوت على شبكة زمنية (كل خانة ٢٠ ملي ثانية من وقت الأغنية)
    private var lv: [Float] = []    // لوغاريتم طاقة نطاق الصوت البشري (وسط الستيريو)
    private var vn: [Float] = []    // "صوت المغني": الوسط مقابل الأطراف
    private var has: [Bool] = []
    private var lastBin = -10
    private(set) var filled = 0

    /// كم ثانية صوت عندنا
    var coverage: Double { Double(filled) * Self.step }

    mutating func reset() {
        lv.removeAll(); vn.removeAll(); has.removeAll(); lastBin = -10; filled = 0
    }

    /// عيّنة صوت جديدة (elapsed = وقت الأغنية لحظتها)
    mutating func add(elapsed e: Double, mid: Float, side: Float) {
        guard e >= 0, e < 1800 else { return }
        let bin = Int(e / Self.step)
        if bin >= has.count {
            let grow = bin + 3000 - has.count
            lv.append(contentsOf: [Float](repeating: 0, count: grow))
            vn.append(contentsOf: [Float](repeating: 0, count: grow))
            has.append(contentsOf: [Bool](repeating: false, count: grow))
        }
        let m = logf(1e-7 + mid), v = m - logf(1e-7 + side)
        // نعبي الخانات اللي انقفزت (العيّنات مو دايماً خانة خانة)
        let from = (bin - lastBin >= 1 && bin - lastBin <= 4) ? lastBin + 1 : bin
        for b in from...bin {
            if !has[b] { has[b] = true; filled += 1 }
            lv[b] = m; vn[b] = v
        }
        lastBin = bin
    }

    /// يبحث عن أفضل (سرعة، إزاحة). يرجع النتيجة عند السرعة الحالية (١٫٠) وأفضل نتيجة بكل السرعات.
    func search(lineTimes: [Double], scales: [Double] = AlignCore.scales) -> (base: Result, best: Result)? {
        let n = has.count
        guard n > 500 else { return nil }
        // مجاميع تراكمية (حتى متوسط أي نافذة ينحسب بخطوة وحدة)
        var ca = [Float](repeating: 0, count: n + 1), cb = [Float](repeating: 0, count: n + 1)
        var cc = [Int32](repeating: 0, count: n + 1)
        for i in 0..<n {
            ca[i + 1] = ca[i] + (has[i] ? vn[i] : 0)
            cb[i + 1] = cb[i] + (has[i] ? lv[i] : 0)
            cc[i + 1] = cc[i] + (has[i] ? 1 : 0)
        }
        let w = Int((Self.win / Self.step).rounded())
        let half = Int((Self.span / Self.step).rounded())
        let fw = Float(w)

        func evaluate(_ scale: Double) -> Result? {
            var a: [[Float]] = [], b: [[Float]] = []
            for t in lineTimes {
                let c0 = Int((t * scale / Self.step).rounded())
                let lo = c0 - half - w, hi = c0 + half + w
                guard lo >= 0, hi < n, cc[hi] - cc[lo] == Int32(hi - lo) else { continue }   // لازم الصوت كامل حوالين السطر
                var ra = [Float](repeating: 0, count: Self.count), rb = ra
                for k in 0..<Self.count {
                    let c = c0 - half + k
                    ra[k] = (ca[c + w] - ca[c]) / fw - (ca[c] - ca[c - w]) / fw
                    rb[k] = (cb[c + w] - cb[c]) / fw - (cb[c] - cb[c - w]) / fw
                }
                a.append(ra); b.append(rb)
            }
            // نكتفي بآخر ٦٠ سطر
            if a.count > 60 { a.removeFirst(a.count - 60); b.removeFirst(b.count - 60) }
            let lines = a.count
            guard lines >= 8 else { return nil }
            func sd(_ m: [[Float]]) -> Float {
                var s: Float = 0, s2: Float = 0
                for r in m { for v in r { s += v; s2 += v * v } }
                let c = Float(lines * Self.count), mean = s / c
                return max(sqrtf(max(s2 / c - mean * mean, 0)), 1e-6)
            }
            let sa = sd(a), sb = sd(b)
            var curve = [Float](repeating: 0, count: Self.count)
            for i in 0..<lines { for k in 0..<Self.count { curve[k] += a[i][k] / sa + b[i][k] / sb } }
            guard let best = curve.indices.max(by: { curve[$0] < curve[$1] }) else { return nil }
            // الدلالة: هل الأسطر متفقة على الارتفاع عند هاي الإزاحة؟
            var mean: Float = 0
            let col = (0..<lines).map { a[$0][best] / sa + b[$0][best] / sb }
            for v in col { mean += v }
            mean /= Float(lines)
            var varc: Float = 0
            for v in col { varc += (v - mean) * (v - mean) }
            varc /= Float(max(lines - 1, 1))
            return Result(scale: scale, offset: Double(best) * Self.step - Self.span,
                          t: mean / max(sqrtf(varc / Float(lines)), 1e-6), lines: lines)
        }

        guard let base = evaluate(1) else { return nil }
        var best = base
        for s in scales where s != 1 {
            // حافة البحث مو قمة حقيقية
            if let r = evaluate(s), abs(r.offset) < Self.span - 0.06, r.t > best.t { best = r }
        }
        return (base, best)
    }
}

/// يربط المحلل بالأغنية الشغالة ويطبّق النتيجة على توقيت الكلمات.
final class LyricAligner {
    let music: NowPlayingMonitor
    let lyrics: LyricsStore
    // المزامنة بالسمع
    var matcher = HeardMatcher()
    var matcherSig = 0
    var matcherSong = ""
    var anchors: [HeardMatcher.Anchor] = []
    var lastLoggedAuto: Double?
    /// طول ما السمع يعطي نتائج، التحليل الصوتي البسيط ما يتدخل
    var speechActiveUntil = Date.distantPast
    private var core = AlignCore()
    private var songKey = ""
    private var signature = 0
    private var lineTimes: [Double] = []
    private var offsets: [Double] = []
    private var scaleVotes: [Double] = []
    private var applied: Double?
    private var lastEval = Date.distantPast
    private var lastElapsed = -1.0
    private var lastDate: Date?

    init(music: NowPlayingMonitor, lyrics: LyricsStore) {
        self.music = music
        self.lyrics = lyrics
    }

    func ingest(_ batch: [AudioFeature]) {
        guard Feature.autoSync.isOn, lyrics.hasLyrics, music.isPlaying else { return }
        // أغنية جديدة → نمسح الصوت المسجّل. توقيت جديد لنفس الأغنية → نحتفظ بالصوت ونعيد الحساب.
        if lyrics.translationKey != songKey {
            songKey = lyrics.translationKey
            core.reset()
            signature = 0
        }
        let lines = lyrics.lines
        var h = Hasher()
        h.combine(lines.count); h.combine(lines.last?.time)
        let sig = h.finalize()
        if sig != signature {
            signature = sig
            offsets = []
            scaleVotes = []
            applied = nil
            lineTimes = lines.filter { !$0.words.isEmpty }.map(\.time)
        }
        for f in batch where f.total > 1e-4 {
            let e = music.elapsed(at: f.date)
            // المتصفح يصحح موقع الأغنية كل شوي (قفزة صغيرة بدون ما الصوت يتغير) —
            // نزحزح نقاط السمع والتصحيح بنفس القفزة حتى الكلمات تبقى ثابتة ويه الصوت
            if let ld = lastDate, f.date.timeIntervalSince(ld) < 0.25 {   // الصوت متواصل (مو إيقاف مؤقت)
                let jump = e - (lastElapsed + f.date.timeIntervalSince(ld))
                if abs(jump) > 0.12, abs(jump) < 1.5, !anchors.isEmpty, lyrics.autoLocked, Date() < speechActiveUntil {
                    anchors = anchors.map { HeardMatcher.Anchor(lyricTime: $0.lyricTime, elapsed: $0.elapsed + jump, precise: $0.precise, at: $0.at) }
                    lyrics.setAuto(lyrics.autoOffset + jump, locked: true)
                    diag(String(format: "sync: clock jumped %+.2fs → kept lyrics on the audio", jump))
                }
            }
            lastDate = f.date
            // تصحيح صغير لورا من المتصفح → نتجاهل العيّنات المكررة
            if e <= lastElapsed, lastElapsed - e < 1.2 { lastElapsed = e; continue }
            lastElapsed = e
            core.add(elapsed: e, mid: f.vocal, side: f.side)
        }
        // نحسب كل ٦ ثواني (وبعد ما يتجمع صوت كافي)
        guard Date().timeIntervalSince(lastEval) >= 6, core.coverage >= 40 else { return }
        lastEval = Date()
        // ضبطت بيدك → ما نتدخل
        if lyrics.userOffset != 0 || lyrics.manualScale {
            if lyrics.autoOffset != 0 || lyrics.autoLocked { lyrics.setAuto(0, locked: false) }
            return
        }
        // السمع (مطابقة الكلمات) أدق — لو شغال نخليه هو يقرر
        if Date() < speechActiveUntil { return }
        guard let r = core.search(lineTimes: lineTimes) else { return }
        decide(base: r.base, best: r.best)
    }

    private func decide(base: AlignCore.Result, best: AlignCore.Result) {
        // ١) السرعة: لازم تكون أحسن بوضوح من السرعة الحالية، وثلاث مرات ورا بعض نفس النتيجة
        if best.scale != 1, best.lines >= 18, best.t >= 6.5, best.t - base.t >= 1.5 {
            scaleVotes.append(best.scale)
            if scaleVotes.count > 3 { scaleVotes.removeFirst() }
            if scaleVotes.count == 3, let lo = scaleVotes.min(), let hi = scaleVotes.max(), hi - lo <= 0.0051 {
                let m = scaleVotes.sorted()[1]
                diag(String(format: "sync: auto speed ×%.4f (t=%.1f vs %.1f, %d lines, offset %+.2f)", m, best.t, base.t, best.lines, best.offset))
                scaleVotes = []
                lyrics.applyAutoScale(m)   // الأسطر تنعاد توقيتها → نرجع نقيس الإزاحة على التوقيت الجديد
                lastEval = .distantPast
                return
            }
        } else {
            scaleVotes = []
        }

        // ٢) الإزاحة (على السرعة الحالية): أسطر كافية، دلالة عالية، والقمة مو على حافة البحث
        guard base.lines >= AlignCore.minLines, base.t >= AlignCore.lockT, abs(base.offset) < AlignCore.span - 0.06 else { return }
        offsets.append(base.offset)
        if offsets.count > 3 { offsets.removeFirst() }
        guard offsets.count == 3, let lo = offsets.min(), let hi = offsets.max(), hi - lo <= 0.12 else { return }
        let median = offsets.sorted()[1]
        // فرق صغير = أصلاً مضبوط (دقة القياس ~٠٫١٥ ثانية) → ما نحرّك شي
        let value = abs(median) < 0.2 ? 0 : (median * 20).rounded() / 20
        if applied == nil || abs(value - (applied ?? 0)) >= 0.1 {
            applied = value
            diag(String(format: "sync: auto %+.2fs (measured %+.2f, t=%.1f, %d lines)", value, median, base.t, base.lines))
        }
        lyrics.setAuto(applied ?? 0, locked: true)
    }
}

// MARK: - المزامنة بالسمع (الأدق)

/// يطابق الكلمات المسموعة فعلاً من الأغنية ويه نص الكلمات:
/// "سمعنا هالكلمات بالثانية كذا، وهي بالكلمات مكتوبة بالثانية كذا" → الفرق هو التصحيح.
/// يشتغل ويه أي نسخة (slowed / مقدمة مختلفة) وحتى لو المتصفح يعطي موقع غلط.
struct HeardMatcher {
    struct Token { let text: String; let line: Int; let word: Int; let time: Double }
    /// نقطة تثبيت: السطر اللي وقته بالكلمات lyricTime انسمع فعلاً عند elapsed
    struct Anchor { let lyricTime: Double; let elapsed: Double; let precise: Bool; let at: Date }

    private(set) var tokens: [Token] = []
    private var index: [String: [Int]] = [:]

    static func normalize(_ s: String) -> String {
        let folded = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    mutating func setLyrics(_ lines: [LyricLine]) {
        tokens = []
        index = [:]
        for (li, line) in lines.enumerated() {
            for (wi, w) in line.words.enumerated() {
                let t = Self.normalize(w.text)
                guard !t.isEmpty else { continue }
                index[t, default: []].append(tokens.count)
                tokens.append(Token(text: t, line: li, word: wi, time: w.start))
            }
        }
    }

    /// يطابق جملة مسموعة. expected: وقت الكلمات المتوقع لهاي اللحظة (لاختيار التكرار الصح بالكورس).
    func match(_ heard: [(text: String, elapsed: Double)], expected: (Double) -> Double) -> [Anchor] {
        let h = heard.map { (Self.normalize($0.text), $0.elapsed) }.filter { !$0.0.isEmpty }
        guard h.count >= 3, !tokens.isEmpty else { return [] }
        // كل تطابق كلمة يصوّت لـ "قطر" (فرق الترتيب بين المسموع والمكتوب)
        var diag: [Int: [(i: Int, j: Int)]] = [:]
        for (i, w) in h.enumerated() {
            guard w.0.count >= 2, let js = index[w.0], js.count <= 40 else { continue }   // كلمات تتكرر كثير ما تفيد
            for j in js { diag[j - i, default: []].append((i, j)) }
        }
        // نجمع كل قطر ويه جيرانه (كلمة ناقصة/زايدة تزحزح القطر بواحد)
        var best: (score: Double, pairs: [(i: Int, j: Int)])?
        var second = 0.0
        for d in diag.keys {
            var pairs: [(i: Int, j: Int)] = []
            for dd in (d - 1)...(d + 1) { pairs += diag[dd] ?? [] }
            pairs.sort { $0.i < $1.i }
            // نخليها متصاعدة (كل كلمة مسموعة لكلمة مكتوبة بعدها)
            var mono: [(i: Int, j: Int)] = []
            for p in pairs where mono.isEmpty || (p.i > mono.last!.i && p.j > mono.last!.j) { mono.append(p) }
            guard mono.count >= 3 else { continue }
            let chars = mono.reduce(0) { $0 + tokens[$1.j].text.count }
            guard mono.count >= 4 || chars >= 14 else { continue }
            // قريب من المكان المتوقع؟ (الكورس يتكرر — نختار الأقرب)
            let e0 = h[mono[0].i].1
            let dist = abs(tokens[mono[0].j].time - expected(e0))
            let limit: Double = mono.count >= 6 ? 90 : (mono.count >= 5 ? 45 : 25)
            guard dist <= limit else { continue }
            let score = Double(mono.count) + Double(chars) * 0.05 - dist * 0.02
            if score > (best?.score ?? 0) {
                // نفس القطر تقريباً ما ينحسب منافس
                if let b = best, abs((b.pairs[0].j - b.pairs[0].i) - (mono[0].j - mono[0].i)) > 2 { second = b.score }
                best = (score, mono)
            } else if let b = best, abs((b.pairs[0].j - b.pairs[0].i) - (mono[0].j - mono[0].i)) > 2 {
                second = max(second, score)
            }
        }
        guard let best, best.score - second >= 0.8 else { return [] }   // مكانين محتملين بنفس القوة → ما نخمّن

        // نقطة تثبيت لكل سطر: لو انسمعت أول كلمة بالسطر فهي الأدق، وإلا وسيط الكلمات
        var byLine: [Int: [(word: Int, delta: Double, e: Double, t: Double)]] = [:]
        for p in best.pairs {
            let tk = tokens[p.j]
            byLine[tk.line, default: []].append((tk.word, h[p.i].1 - tk.time, h[p.i].1, tk.time))
        }
        let now = Date()
        return byLine.values.compactMap { ws in
            guard let first = ws.min(by: { $0.word < $1.word }) else { return nil }
            if first.word == 0 { return Anchor(lyricTime: first.t, elapsed: first.e, precise: true, at: now) }
            guard ws.count >= 2 else { return nil }
            let deltas = ws.map(\.delta).sorted()
            let mid = deltas[deltas.count / 2]
            return Anchor(lyricTime: first.t, elapsed: first.t + mid, precise: false, at: now)
        }
    }
}

extension LyricAligner {
    /// كلمات انسمعت من الأغنية → نقاط تثبيت → تصحيح التوقيت (والسرعة لو لزم)
    func heard(_ words: [HeardWord]) {
        guard Feature.autoSync.isOn, lyrics.hasLyrics, !words.isEmpty else { return }
        syncMatcher()
        guard lyrics.userOffset == 0, !lyrics.manualScale else { return }   // ضبطت بيدك → ما نتدخل
        let heard = words.map { (text: $0.text, elapsed: music.elapsed(at: $0.date)) }.filter { $0.elapsed > 0.3 }
        let current = lyrics.autoOffset
        let found = matcher.match(heard) { $0 - current }
        guard !found.isEmpty else { return }
        do {   // أرقام بس (بدون نص) — تفيد لو صار خلل بالتزامن
            diag("anchors: " + found.sorted { $0.lyricTime < $1.lyricTime }
                .map { String(format: "t=%.1f Δ%+.2f%@", $0.lyricTime, $0.elapsed - $0.lyricTime, $0.precise ? "" : "~") }.joined(separator: "  "))
        }
        // نخزن الوقت الخام (قبل تصحيح السرعة) حتى النقاط تبقى صالحة لو تغيّرت السرعة
        let scale = lyrics.scaleFix
        anchors += found.map { HeardMatcher.Anchor(lyricTime: $0.lyricTime / scale, elapsed: $0.elapsed, precise: $0.precise, at: $0.at) }
        if anchors.count > 80 { anchors.removeFirst(anchors.count - 80) }
        speechActiveUntil = Date().addingTimeInterval(90)
        applyAnchors()
    }

    private func syncMatcher() {
        let lines = lyrics.lines
        var h = Hasher()
        h.combine(lyrics.translationKey); h.combine(lines.count); h.combine(lines.last?.time)
        let sig = h.finalize()
        guard sig != matcherSig else { return }
        let sameSong = lyrics.translationKey == matcherSong
        matcherSig = sig
        matcherSong = lyrics.translationKey
        matcher.setLyrics(lines)
        if !sameSong { anchors = []; lastLoggedAuto = nil; speechActiveUntil = .distantPast }
    }

    private func applyAnchors() {
        let scale = lyrics.scaleFix
        // ١) السرعة: نقاط متباعدة تكشف لو الكلمات تنحرف (نسخ slowed اللي سرعتها مخمّنة غلط)
        let pts = anchors.map { (t: $0.lyricTime * scale, e: $0.elapsed) }
        if pts.count >= 6, let tMin = pts.map(\.t).min(), let tMax = pts.map(\.t).max(), tMax - tMin >= 40 {
            var slopes: [Double] = []
            for a in 0..<pts.count { for b in (a + 1)..<pts.count where abs(pts[b].t - pts[a].t) >= 15 {
                slopes.append((pts[b].e - pts[a].e) / (pts[b].t - pts[a].t))
            } }
            slopes.sort()
            if slopes.count >= 6 {
                let s = slopes[slopes.count / 2]
                // هل الخط المايل يفسر النقاط أحسن من الثابت؟
                func spread(_ slope: Double) -> Double {
                    let r = pts.map { $0.e - slope * $0.t }.sorted()
                    return r[r.count * 3 / 4] - r[r.count / 4]
                }
                if abs(s - 1) >= 0.004, abs(s - 1) <= 0.12, spread(s) <= 0.5, spread(s) < spread(1) * 0.6 {
                    diag(String(format: "sync: heard → speed ×%.4f (%d anchors over %.0fs)", s, pts.count, tMax - tMin))
                    lyrics.applyAutoScale(s)
                    return applyAnchors()   // نعيد حساب الإزاحة على السرعة الجديدة
                }
            }
        }
        // ٢) الإزاحة: وسيط أحدث النقاط (المتصفح يغيّر موقعه كل شوي، فالأحدث أصدق)
        let recent = anchors.filter { Date().timeIntervalSince($0.at) < 45 }
        let use = recent.count >= 1 ? Array(recent.suffix(6)) : Array(anchors.suffix(3))
        let precise = use.filter(\.precise)
        let pool = precise.count >= 2 ? precise : use
        let deltas = pool.map { $0.elapsed - $0.lyricTime * scale }.sorted()
        guard !deltas.isEmpty else { return }
        let delta = (deltas[deltas.count / 2] * 20).rounded() / 20
        if lastLoggedAuto == nil || abs(delta - (lastLoggedAuto ?? 0)) >= 0.25 {
            lastLoggedAuto = delta
            diag(String(format: "sync: heard → %+.2fs (%d anchors, %d precise)", delta, pool.count, precise.count))
        }
        lyrics.setAuto(delta, locked: true)
    }
}
