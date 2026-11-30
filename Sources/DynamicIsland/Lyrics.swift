import AppKit
import SwiftUI

// MARK: - كلمات الأغنية (متزامنة)

struct LyricWord: Equatable {
    let text: String
    let start: Double
    let end: Double
}

struct LyricLine: Equatable {
    let time: Double
    let end: Double
    let text: String
    var words: [LyricWord]
}

/// يجيب كلمات الأغنية المتزامنة من LRCLIB (مجاني بدون حساب) — يرسل اسم الأغنية والفنان بس.
/// - يعرف نسخ slowed / sped up ويمط التوقيت على طول الأغنية الحقيقي.
/// - إذا النسخة مختلفة (فيديو بمقدمة طويلة) ما يعرض كلمات غلط.
final class LyricsStore: ObservableObject {
    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var status: Status = .idle
    @Published private(set) var displayTitle = ""
    @Published private(set) var displayArtist = ""

    enum Status: Equatable { case idle, loading, found, missing }

    /// نعرض الكلمة قبل وقتها بشوية (وقت الرسم + الحركة) حتى تبين بالضبط ويه الصوت
    static let lead: Double = 0.18

    /// ضبط يدوي للتزامن (ثواني): موجب = الكلمات تتأخر. ينحفظ لكل أغنية.
    @Published private(set) var userOffset: Double = 0

    func nudge(_ d: Double) {
        userOffset = ((userOffset + d) * 10).rounded() / 10
        if !key.isEmpty { UserDefaults.standard.set(userOffset, forKey: "lyricsOffset.\(key)") }
    }

    /// الفرق اللي لقاه التحليل التلقائي بين الكلمات والصوت الحقيقي (ثواني)
    @Published private(set) var autoOffset: Double = 0
    @Published private(set) var autoLocked = false
    /// تأخير السماعة (بلوتوث مثلاً) — اللي تسمعه يتأخر عن اللي يطلع من الماك
    @Published var outputLatency: Double = 0

    func setAuto(_ offset: Double, locked: Bool) {
        let v = (offset * 100).rounded() / 100
        if abs(v - autoOffset) >= 0.03 { autoOffset = v }
        if locked != autoLocked { autoLocked = locked }
    }

    var offsetLabel: String {
        if userOffset != 0 { return String(format: "Sync %+.1fs", userOffset) }
        if autoLocked { return autoOffset == 0 ? "Auto ✓" : String(format: "Auto %+.2fs", autoOffset) }
        return "Sync 0.0s"
    }

    /// كل ما تغيّر شي بالتزامن هذا الرقم يتغير (حتى الحركات تنعاد جدولتها)
    var syncToken: Int { Int(((userOffset + autoOffset + outputLatency) * 100).rounded()) &+ Int(scaleFix * 100_000) }

    /// وقت الأغنية اللي نعرض عليه الكلمات
    func songTime(_ elapsed: Double) -> Double { elapsed + Self.lead - userOffset - autoOffset - outputLatency }
    /// العكس: وين لازم توصل الأغنية حتى يبدأ هذا الوقت
    func elapsed(forSongTime t: Double) -> Double { t - Self.lead + userOffset + autoOffset + outputLatency }

    // الترجمة (على الجهاز) — سطر مقابل كل سطر
    enum TranslationState: Equatable { case idle, working, done, failed, notNeeded }
    @Published private(set) var translations: [String] = []
    @Published private(set) var translationState: TranslationState = .idle
    private var translationCache: [String: [String]] = [:]
    var translationKey: String { key }

    /// أغلب الأسطر عربية → ما تحتاج ترجمة
    var isArabic: Bool {
        let texts = lines.filter { !$0.text.isEmpty }
        guard !texts.isEmpty else { return false }
        return texts.filter { TextLayout.isRTL($0.text) }.count * 2 > texts.count
    }

    func setTranslations(_ t: [String], forKey k: String) {
        translationCache[k] = t
        guard k == key, t.count == lines.count else { return }
        translations = t
        translationState = .done
    }

    func markTranslation(_ state: TranslationState) { translationState = state }

    private var key = ""
    private var cache: [String: (lrc: String, scale: Double, title: String, artist: String)] = [:]
    /// النص الأصلي ومقياس الوقت (حتى نعيد التوقيت لو تغيّرت السرعة)
    private var rawLRC = ""
    private var baseScale = 1.0
    /// تصحيح سرعة الكلمات (للنسخ slowed/sped up اللي سرعتها مو معروفة بالضبط) — ينحفظ لكل أغنية
    @Published private(set) var scaleFix = 1.0
    private var lastTap: (elapsed: Double, raw: Double)?
    /// السرعة انضبطت باليد (ضغطتين) → التلقائي ما يغيّرها
    private(set) var manualScale = false

    /// المزامنة التلقائية لقت إن سرعة الكلمات لازم تتغير (نسخ slowed / sped up)
    func applyAutoScale(_ m: Double) {
        guard m > 0.85, m < 1.15, !rawLRC.isEmpty else { return }
        scaleFix *= m
        UserDefaults.standard.set(scaleFix, forKey: "lyricsScale.\(key)")
        autoOffset = 0
        autoLocked = false
        retime()
    }

    var hasLyrics: Bool { !lines.isEmpty }

    private func retime() { lines = rawLRC.isEmpty ? [] : Self.parse(rawLRC, scale: baseScale * scaleFix) }

    /// "اضغط لما يبدأ السطر": نخلي أقرب سطر يبدأ هسه بالضبط.
    /// ضغطة ثانية بعد نص دقيقة أو أكثر تصلّح السرعة هم (حتى ما يرجع ينحرف).
    /// يرجع نص يوصف اللي صار.
    func tapSync(elapsed: Double) -> String {
        guard !lines.isEmpty else { return "No lyrics" }
        let now = songTime(elapsed)
        guard let j = lines.indices.filter({ !lines[$0].words.isEmpty })
            .min(by: { abs(lines[$0].time - now) < abs(lines[$1].time - now) }) else { return "No lyrics" }
        return anchor(line: j, elapsed: elapsed)
    }

    /// "هذا السطر ينغنّى هسه": نخلي السطر j يبدأ بهاي اللحظة (حتى لو الكلمات بعيدة كلش عن الصوت).
    /// نقطة ثانية بعد نص دقيقة أو أكثر تضبط السرعة هم.
    func anchor(line j: Int, elapsed: Double) -> String {
        guard j >= 0, j < lines.count else { return "No lyrics" }
        let scale = baseScale * scaleFix
        let raw = lines[j].time / scale
        var note = ""
        if let a = lastTap, elapsed - a.elapsed >= 25, abs(raw - a.raw) > 10 {
            // نقطتين متباعدتين → نحسب السرعة الحقيقية
            let s2 = (elapsed - a.elapsed) / (raw - a.raw)
            if abs(s2 / scale - 1) < 0.08 {
                scaleFix = s2 / baseScale
                manualScale = true
                UserDefaults.standard.set(scaleFix, forKey: "lyricsScale.\(key)")
                retime()
                note = String(format: " · speed ×%.3f", scaleFix)
            }
        }
        lastTap = (elapsed, raw)
        let lineTime = raw * baseScale * scaleFix
        userOffset = ((elapsed + Self.lead - autoOffset - outputLatency - lineTime) * 100).rounded() / 100
        if !key.isEmpty { UserDefaults.standard.set(userOffset, forKey: "lyricsOffset.\(key)") }
        return String(format: "Synced %+.2fs", userOffset) + note
    }

    func resetSync() {
        userOffset = 0; scaleFix = 1; lastTap = nil; manualScale = false
        UserDefaults.standard.removeObject(forKey: "lyricsOffset.\(key)")
        UserDefaults.standard.removeObject(forKey: "lyricsScale.\(key)")
        retime()
    }

    func load(title: String, artist: String, album: String, duration: Double, fromBrowser: Bool) {
        let k = "\(title)|\(artist)|\(Int(duration))"
        guard k != key else { return }
        key = k
        userOffset = UserDefaults.standard.double(forKey: "lyricsOffset.\(k)")
        let savedScale = UserDefaults.standard.double(forKey: "lyricsScale.\(k)")
        scaleFix = savedScale > 0.5 ? savedScale : 1
        manualScale = false
        lastTap = nil
        rawLRC = ""
        baseScale = 1
        autoOffset = 0
        autoLocked = false
        let info = Self.analyze(title: title, artist: artist, fromBrowser: fromBrowser)
        displayTitle = info.track
        displayArtist = info.artist
        lines = []
        translations = []
        translationState = .idle
        guard !info.track.isEmpty else { status = .idle; return }
        if let c = cache[k] {
            rawLRC = c.lrc; baseScale = c.scale
            retime()
            displayTitle = c.title; displayArtist = c.artist
            if let t = translationCache[k], t.count == lines.count { translations = t; translationState = .done }
            status = lines.isEmpty ? .missing : .found
            return
        }
        status = .loading
        Task {
            let result = await Self.fetch(info, duration: duration)
            await MainActor.run { [weak self] in
                guard let self, self.key == k else { return }
                let t = result?.title ?? info.track, a = result?.artist ?? info.artist
                self.cache[k] = (result?.lrc ?? "", result?.scale ?? 1, t, a)
                self.rawLRC = result?.lrc ?? ""
                self.baseScale = result?.scale ?? 1
                self.retime()
                self.displayTitle = t
                self.displayArtist = a
                self.status = self.lines.isEmpty ? .missing : .found
            }
        }
    }

    /// السطر الحالي (أو nil قبل أول سطر)
    func lineIndex(at t: Double) -> Int? {
        let t = t + Self.lead
        var lo = 0, hi = lines.count - 1, ans: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= t { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    // MARK: تحليل العنوان

    struct TitleInfo {
        var track: String
        var artist: String
        /// العنوان كامل بعد التنظيف (للبحث)
        var query: String
        /// نسخة سرعتها متغيّرة (slowed / sped up / nightcore)
        var tempoChanged: Bool { tempo != 0 }
        /// +1 أبطأ (slowed) / -1 أسرع (sped up, nightcore) / 0 عادي
        var tempo: Int
        /// "الأغنية - الفنان" محتمل (يوتيوب) — نجرب الترتيبين
        var swappable: Bool
        /// عناوين بديلة للبحث (الجزء العربي لحاله، الجزء اللاتيني لحاله…)
        var alternates: [String] = []
        /// كل كلمات العنوان الأصلي بعد التنظيف (لمطابقة النتائج)
        var allWords: String = ""
    }

    /// كلمات زايدة بعناوين يوتيوب (إنكليزي / إسباني / عربي)
    static let junk = #"official\s+(music\s+)?video|official\s+audio|official\s+lyric\s+video|lyric\s+video|lyrics?|visuali[sz]er|audio|hd|4k|video\s+oficial|audio\s+oficial|videoclip|v[ií]deo\s+lyric|con\s+letra|letra|oficial|فيديو\s*كليب|كليب|حصري[اًا]*|حصريا|مع\s+الكلمات|بالكلمات|النسخة\s+الأصلية|official"#

    static func analyze(title: String, artist: String, fromBrowser: Bool) -> TitleInfo {
        let slower = title.range(of: #"slowed|daycore"#, options: [.regularExpression, .caseInsensitive]) != nil
        let faster = title.range(of: #"sped\s*up|speed\s*up|nightcore"#, options: [.regularExpression, .caseInsensitive]) != nil
        let tempo = slower ? 1 : (faster ? -1 : 0)
        var t = title, a = artist
        t = t.replacingOccurrences(of: #"\s*[\(\[【「][^\)\]】」]*[\)\]】」]"#, with: "", options: .regularExpression)
        // كلمات زايدة برّا الأقواس
        t = t.replacingOccurrences(of: "(?i)(^|\\s)(" + junk + ")(?=\\s|$|[-–—|])", with: " ", options: .regularExpression)
        // نحتفظ بالعنوان كامل (بالخطين) للبحث البديل والمطابقة
        let full = t.replacingOccurrences(of: #"\s*(\||//).*$"#, with: "", options: .regularExpression)
        if let r = t.range(of: #"\s*(\||//).*$"#, options: .regularExpression) { t.removeSubrange(r) }
        // كلمات slowed/reverb اللي برّا الأقواس
        t = t.replacingOccurrences(of: #"\s*[-–—]?\s*(super\s+)?(slowed|sped\s*up|speed\s*up|nightcore|daycore)(\s*(\+|&|and)\s*reverb)?.*$"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
        var swappable = false
        if fromBrowser, let r = t.range(of: #"\s+[-–—]\s+"#, options: .regularExpression) {
            let left = String(t[..<r.lowerBound]), right = String(t[r.upperBound...])
            if !left.isEmpty, !right.isEmpty { a = left; t = right; swappable = true }
        }
        // عنوان بلغتين ("Song - الأغنية"): ناخذ الجزء الأول، ونشيل الكلمات اللي بخط ثاني
        if swappable, let r = t.range(of: #"\s+[-–—]\s+"#, options: .regularExpression) { t = String(t[..<r.lowerBound]) }
        let ws = t.split(separator: " ")
        if let first = ws.first(where: { $0.contains(where: \.isLetter) }) {
            let rtl = TextLayout.isRTL(String(first))
            let keep = ws.prefix { !$0.contains(where: \.isLetter) || TextLayout.isRTL(String($0)) == rtl }
            if !keep.isEmpty, keep.count < ws.count { t = keep.joined(separator: " ") }
        }
        let feat = #"\s+[\(\[]?(ft\.?|feat\.?|featuring)\s.*$"#
        t = t.replacingOccurrences(of: feat, with: "", options: [.regularExpression, .caseInsensitive])
        a = a.replacingOccurrences(of: feat, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"\s+(official\s+(music\s+)?video|official\s+audio|lyrics?|lyric video|audio|hd|4k)\s*$"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
        a = a.replacingOccurrences(of: #"\s*(- Topic|VEVO)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        if let r = a.range(of: #"\s*(,|&| x | and )\s*"#, options: [.regularExpression, .caseInsensitive]) {
            a = String(a[..<r.lowerBound])
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        a = a.trimmingCharacters(in: .whitespacesAndNewlines)
        // عنوان بخطين (لاتيني + عربي): كل جزء بحث لحاله
        var alternates: [String] = []
        let words = full.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "–" || $0 == "—" }).map(String.init)
            .filter { $0.contains(where: \.isLetter) }
        let arabic = words.filter { TextLayout.isRTL($0) }.joined(separator: " ")
        let latin = words.filter { !TextLayout.isRTL($0) }.joined(separator: " ")
        if !arabic.isEmpty, !latin.isEmpty { alternates = [arabic, latin] }
        if !t.isEmpty { alternates.append(t) }
        var info = TitleInfo(track: t, artist: a, query: "\(a) \(t)".trimmingCharacters(in: .whitespaces),
                             tempo: tempo, swappable: swappable)
        info.alternates = alternates
        info.allWords = "\(artist) \(full)"
        return info
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            // العربي: ى/ي و ة/ه و ؤ/و و ئ/ي نفس الشي بالمطابقة
            .replacingOccurrences(of: "ى", with: "ي").replacingOccurrences(of: "ة", with: "ه")
            .replacingOccurrences(of: "ؤ", with: "و").replacingOccurrences(of: "ئ", with: "ي")
            .replacingOccurrences(of: #"[^\p{L}\p{N} ]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: الجلب

    private struct Entry: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let syncedLyrics: String?
    }

    private static func get<T: Decodable>(_ path: String, _ items: [URLQueryItem], as: T.Type) async -> T? {
        var c = URLComponents(string: "https://lrclib.net/api/\(path)")
        c?.queryItems = items
        guard let u = c?.url else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 10)
        req.setValue("DynamicIsland (local app)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// مقياس الوقت إذا النسخة تطابق، أو nil إذا ما تطابق
    private static func timeScale(playing: Double, lyrics: Double?, tempo: Int) -> Double? {
        guard playing > 0, let l = lyrics, l > 0 else { return tempo == 0 ? 1 : nil }
        let r = playing / l
        switch tempo {
        case 1: return (1.02...1.45).contains(r) ? r : nil    // slowed: النسخة أطول
        case -1: return (0.68...0.98).contains(r) ? r : nil   // sped up: أقصر
        default: return abs(playing - l) <= 5 ? 1 : nil
        }
    }

    private static func fetch(_ info: TitleInfo, duration: Double) async -> (lrc: String, scale: Double, title: String, artist: String)? {
        func accept(_ e: Entry) -> (lrc: String, scale: Double, title: String, artist: String)? {
            guard let s = e.syncedLyrics, !s.isEmpty,
                  let scale = timeScale(playing: duration, lyrics: e.duration, tempo: info.tempo) else { return nil }
            diag("lyrics: matched (scale \(String(format: "%.3f", scale)), \(Int(e.duration ?? 0))s vs \(Int(duration))s)")
            let clean = cleanName(e.trackName ?? "", artist: e.artistName ?? "")
            return (s, scale, clean.isEmpty ? info.track : clean,
                    (e.artistName ?? info.artist).replacingOccurrences(of: "\u{FEFF}", with: ""))
        }

        // ٠) نسخ slowed / sped up: الموقع عنده كلمات موقّتة لنسخ كثيرة منها نفسها —
        //    لو لقينا وحدة بنفس طول الفيديو نستخدمها مباشرة (بدون تخمين سرعة)
        if info.tempo != 0, duration > 0 {
            let words = info.tempo > 0 ? ["slowed", "slowed reverb"] : ["sped up", "nightcore"]
            var pool: [Entry] = []
            for w in words {
                if let r = await get("search", [URLQueryItem(name: "q", value: "\(info.track) \(w)")], as: [Entry].self) { pool += r }
            }
            let want = normalize(info.track)
            let artistFirst = normalize(info.artist).split(separator: " ").first.map(String.init) ?? ""
            let exact = pool
                .filter { e in
                    guard !(e.syncedLyrics ?? "").isEmpty, let d = e.duration, abs(d - duration) <= 2.5 else { return false }
                    let name = normalize(e.trackName ?? "")
                    return !want.isEmpty && name.contains(want)
                }
                .sorted { a, b in
                    // نفضّل اللي فنانها مذكور، وبعدين الأقرب بالطول
                    let fa = !artistFirst.isEmpty && normalize(a.artistName ?? "").contains(artistFirst)
                    let fb = !artistFirst.isEmpty && normalize(b.artistName ?? "").contains(artistFirst)
                    if fa != fb { return fa }
                    return abs((a.duration ?? 0) - duration) < abs((b.duration ?? 0) - duration)
                }
            if let e = exact.first, let s = e.syncedLyrics {
                diag("lyrics: matched a \(info.tempo > 0 ? "slowed" : "sped-up") release directly (\(Int(e.duration ?? 0))s vs \(Int(duration))s)")
                return (s, 1, info.track, e.artistName ?? info.artist)
            }
        }

        // ١) مطابقة مباشرة — والترتيب المعكوس (يوتيوب: "الأغنية - الفنان")
        var tries = [(info.track, info.artist)]
        if info.swappable { tries.append((info.artist, info.track)) }
        for (track, artist) in tries {
            var items = [URLQueryItem(name: "track_name", value: track)]
            if !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
            if !info.tempoChanged, duration > 0 {
                items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
            }
            if let e = await get("get", items, as: Entry.self), let ok = accept(e) { return ok }
        }

        // ٢) بحث — بأكثر من صيغة (العنوان كامل، الجزء العربي، الجزء اللاتيني، اسم الأغنية لحاله)
        var queries: [String] = []
        for q in [info.query] + info.alternates where !q.isEmpty && !queries.contains(q) { queries.append(q) }
        let hay = Set(tokens(info.allWords + " " + info.query))
        let myArtist = Set(tokens(info.artist))
        var seen = Set<String>()
        var best: (entry: Entry, score: Double, gap: Double)?
        var total = 0
        for q in queries.prefix(4) {
            guard let results = await get("search", [URLQueryItem(name: "q", value: q)], as: [Entry].self) else { continue }
            total += results.count
            for e in results {
                guard let lrc = e.syncedLyrics, !lrc.isEmpty else { continue }
                let id = "\(e.trackName ?? "")|\(e.artistName ?? "")|\(Int(e.duration ?? 0))"
                guard seen.insert(id).inserted else { continue }
                // كلمات اسم الأغنية بالموقع (بدون اسم الفنان والكلمات الزايدة) — لازم أغلبها موجود بعنواننا
                let artistWords = Set(tokens(e.artistName ?? ""))
                let core = tokens(cleanName(e.trackName ?? "", artist: e.artistName ?? "")).filter { !artistWords.contains($0) }
                guard !core.isEmpty else { continue }
                var titleScore = Double(core.filter { hay.contains($0) }.count) / Double(core.count)
                let artistOK = !artistWords.isDisjoint(with: hay) || !artistWords.isDisjoint(with: myArtist)
                // اسم الأغنية بخط ثاني (عربي ↔ لاتيني) ما يتطابق حرفياً — نقبله لو الفنان نفسه والطول نفسه بالضبط
                if titleScore < 0.6, artistOK, info.tempo == 0, let d = e.duration, abs(d - duration) <= 3 { titleScore = 0.6 }
                guard titleScore >= 0.6, artistOK || titleScore >= 0.99 else { continue }
                guard let scale = timeScale(playing: duration, lyrics: e.duration, tempo: info.tempo) else { continue }
                // نفضّل النسبة الطبيعية: slowed ≈ ١.١٥، sped up ≈ ٠.٨٥
                let ideal = info.tempo == 1 ? 1.15 : (info.tempo == -1 ? 0.85 : 1)
                let score = titleScore * 2 + (artistOK ? 1 : 0)
                let gap = abs(scale - ideal)
                if best == nil || score > best!.score || (score == best!.score && gap < best!.gap) { best = (e, score, gap) }
            }
            if let b = best, b.score >= 2.9 { break }   // لقينا مطابقة واثقة — ما نحتاج بحث ثاني
        }
        if let b = best, let ok = accept(b.entry) {
            return (ok.lrc, ok.scale, ok.title, ok.artist)
        }
        // ٣) احتياط: البحث باسم الفنان (وبالاسم العربي من iTunes لو موجود) + طول الأغنية بالضبط
        if duration > 0, let found = await artistFallback(info, duration: duration), let ok = accept(found) {
            diag("lyrics: matched by fallback")
            return ok
        }
        diag("lyrics: no matching version (\(total) results, \(queries.count) queries)")
        return nil
    }

    /// لما الاسم ما يتطابق (مثلاً عنوان يوتيوب بحروف إنكليزية والموقع كاتبه بالعربي):
    /// نبحث بأسماء الفنان، ونقبل بس الأغنية اللي طولها نفس الفيديو بالضبط ومعها دليل ثاني (الفنان أو تشابه لفظ الاسم).
    private static func artistFallback(_ info: TitleInfo, duration: Double) async -> Entry? {
        let latinOnly = !(info.allWords + info.artist).contains(where: { TextLayout.isRTL(String($0)) })
        let catalog = latinOnly ? await arabicNames(info) : (titles: [String](), artists: [String]())
        let myArtist = Set(tokens(info.artist))
        let artistSkel = skeleton(info.artist)
        let hay = Set(tokens(info.allWords + " " + info.query))
        func artistMatches(_ name: String) -> Bool {
            let w = Set(tokens(name))
            return !w.isDisjoint(with: hay) || !w.isDisjoint(with: myArtist)
                || similarity(skeleton(name), artistSkel) >= 0.7
                || catalog.artists.contains { normalize($0) == normalize(name) }
        }
        func fits(_ e: Entry) -> Bool {
            guard let lrc = e.syncedLyrics, !lrc.isEmpty else { return false }
            return timeScale(playing: duration, lyrics: e.duration, tempo: info.tempo) != nil
        }

        // أ) الاسم العربي للأغنية (من Deezer / iTunes) → نبحث بيه بالموقع
        for name in catalog.titles.prefix(3) {
            let want = Set(tokens(normalize(name)))
            guard !want.isEmpty else { continue }
            for q in [name + " " + (catalog.artists.first ?? ""), name] {
                guard let results = await get("search", [URLQueryItem(name: "q", value: q.trimmingCharacters(in: .whitespaces))],
                                              as: [Entry].self) else { continue }
                let hits = results.filter { e in
                    let have = Set(tokens(normalize(cleanName(e.trackName ?? "", artist: e.artistName ?? ""))))
                    let overlap = Double(want.intersection(have).count) / Double(want.count)
                    return fits(e) && overlap >= 0.6 && artistMatches(e.artistName ?? "")
                }
                if let best = hits.min(by: { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }) {
                    diag("lyrics: found by Arabic title from catalog")
                    return best
                }
            }
        }

        // ب) باسم الفنان بس (أول ٢٠ أغنية له) + الطول بالضبط — وبدون غموض
        guard info.tempo == 0 else { return nil }
        var queries: [String] = []
        for q in catalog.artists + [info.artist] where !q.isEmpty && !queries.contains(q) { queries.append(q) }
        let mySkeleton = skeleton(info.track)
        var pool: [(e: Entry, gap: Double, named: Bool)] = []
        var seen = Set<String>()
        for q in queries.prefix(3) {
            guard let results = await get("search", [URLQueryItem(name: "q", value: q)], as: [Entry].self) else { continue }
            for e in results where fits(e) {
                let gap = abs((e.duration ?? 0) - duration)
                guard gap <= 2, artistMatches(e.artistName ?? ""),
                      seen.insert("\(normalize(e.trackName ?? ""))|\(Int(e.duration ?? 0))").inserted else { continue }
                let sim = similarity(skeleton(cleanName(e.trackName ?? "", artist: e.artistName ?? "")), mySkeleton)
                pool.append((e, gap, sim >= 0.6))
            }
        }
        pool.sort { a, b in a.named != b.named ? a.named : a.gap < b.gap }
        guard let best = pool.first else { return nil }
        if !best.named, pool.dropFirst().contains(where: { normalize($0.e.trackName ?? "") != normalize(best.e.trackName ?? "") && $0.gap - best.gap < 0.6 }) {
            diag("lyrics: artist fallback ambiguous")
            return nil
        }
        return best.e
    }

    /// Deezer و iTunes أحياناً يكتبون الاسم العربي جنب الإنكليزي ("زيديني عشقا Zidini 'ishqan").
    /// نرسل بس اسم الأغنية والفنان (ما يطلع أي شي شخصي).
    private static func arabicNames(_ info: TitleInfo) async -> (titles: [String], artists: [String]) {
        var titles: [String] = [], artists: [String] = []
        let artistSkel = skeleton(info.artist)
        let trackSkel = skeleton(info.track)
        func arabicPart(_ s: String) -> String {
            let noBrackets = s.replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]"#, with: "", options: .regularExpression)
            return noBrackets.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "|" })
                .filter { TextLayout.isRTL(String($0)) }.joined(separator: " ")
                // بدون تشكيل (عشقاً → عشقا) — الموقع يبحث بالحروف بالضبط
                .replacingOccurrences(of: "[\u{064B}-\u{0652}\u{0670}\u{0640}]", with: "", options: .regularExpression)
        }
        func consider(track: String, artist: String) {
            let latin = track.split(separator: " ").filter { !TextLayout.isRTL(String($0)) }.joined(separator: " ")
            let artistOK = similarity(skeleton(artist), artistSkel) >= 0.7 || !Set(tokens(artist)).isDisjoint(with: Set(tokens(info.artist)))
            let titleOK = similarity(skeleton(latin), trackSkel) >= 0.6 || similarity(skeleton(arabicPart(track)), trackSkel) >= 0.6
            guard artistOK, titleOK else { return }
            let t = arabicPart(track)
            if !t.isEmpty, !titles.contains(t) { titles.append(t) }
            let a = arabicPart(artist)
            if !a.isEmpty, !artists.contains(a) { artists.append(a) }
        }
        func fetchJSON(_ base: String, _ items: [URLQueryItem]) async -> [String: Any]? {
            var c = URLComponents(string: base)
            c?.queryItems = items
            guard let u = c?.url, let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: 8)) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        let firstWord = info.track.split(separator: " ").first.map(String.init) ?? ""
        let terms = [info.artist + " " + info.track, info.artist + " " + firstWord]
        for term in terms where titles.isEmpty {
            if let root = await fetchJSON("https://api.deezer.com/search", [URLQueryItem(name: "q", value: term)]),
               let data = root["data"] as? [[String: Any]] {
                for r in data.prefix(10) {
                    consider(track: r["title"] as? String ?? "", artist: (r["artist"] as? [String: Any])?["name"] as? String ?? "")
                }
            }
            guard titles.isEmpty else { break }
            for country in ["sa", "iq"] where titles.isEmpty {
                if let root = await fetchJSON("https://itunes.apple.com/search", [
                    URLQueryItem(name: "term", value: term), URLQueryItem(name: "entity", value: "song"),
                    URLQueryItem(name: "limit", value: "10"), URLQueryItem(name: "country", value: country)]),
                   let results = root["results"] as? [[String: Any]] {
                    for r in results { consider(track: r["trackName"] as? String ?? "", artist: r["artistName"] as? String ?? "") }
                }
            }
        }
        if !titles.isEmpty { diag("lyrics: catalog Arabic names \(titles.count)") }
        return (titles, artists)
    }

    /// "هيكل" اللفظ: نحول العربي والعربيزي (٣، ٧…) لنفس الحروف الساكنة بدون حركات — حتى نقارن اسم بخطين مختلفين
    static func skeleton(_ s: String) -> String {
        let arabic: [Character: String] = [
            "ب": "b", "ت": "t", "ث": "t", "ج": "j", "ح": "h", "خ": "k", "د": "d", "ذ": "d", "ر": "r", "ز": "z",
            "س": "s", "ش": "s", "ص": "s", "ض": "d", "ط": "t", "ظ": "z", "ع": "", "غ": "g", "ف": "f", "ق": "k",
            "ك": "k", "ل": "l", "م": "m", "ن": "n", "ه": "h", "ة": "", "و": "", "ي": "", "ى": "", "ا": "", "أ": "",
            "إ": "", "آ": "", "ء": "", "ئ": "", "ؤ": "", "گ": "g", "چ": "j", "پ": "b", "ڤ": "f",
        ]
        let latin: [Character: String] = [
            "b": "b", "p": "b", "t": "t", "j": "j", "g": "g", "h": "h", "k": "k", "q": "k", "c": "k", "x": "k",
            "d": "d", "r": "r", "z": "z", "s": "s", "f": "f", "v": "f", "l": "l", "m": "m", "n": "n",
            "7": "h", "5": "k", "6": "t", "9": "s", "8": "g",
        ]
        let folded = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "sh", with: "s").replacingOccurrences(of: "kh", with: "k")
            .replacingOccurrences(of: "th", with: "t").replacingOccurrences(of: "dh", with: "d")
            .replacingOccurrences(of: "gh", with: "g").replacingOccurrences(of: "ch", with: "j")
        var out = ""
        for ch in folded {
            if let m = arabic[ch] ?? latin[ch] { out += m }
        }
        // "ال" بالعربي → "l"، وبالإنكليزي "al/el" → "l" (نفس الشي)
        var collapsed = ""
        for ch in out where collapsed.last != ch { collapsed.append(ch) }   // حروف مكررة (شدة/دبل) = وحدة
        return collapsed
    }

    /// تشابه بين ٠ و ١ (مسافة التعديل)
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + [Int](repeating: 0, count: y.count)
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// كلمات (بدون الكلمات الزايدة والقصيرة) للمطابقة
    static func tokens(_ s: String) -> [String] {
        normalize(s).split(separator: " ").map(String.init)
            .filter { $0.count >= 2 && !["official", "audio", "video", "lyrics", "lyric", "paused", "oficial", "letra",
                                         "remastered", "version", "remix", "feat", "ft", "the"].contains($0) }
    }

    /// اسم الأغنية من الموقع بشكل نظيف: بدون أقواس، بدون اسم الفنان، وبخط واحد
    static func cleanName(_ name: String, artist: String = "") -> String {
        let n = name.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: #"\s*[\(\[【][^\)\]】]*[\)\]】]"#, with: "", options: .regularExpression)
        let artistWords = Set(tokens(artist))
        // نقسم على " - " ونشيل الأجزاء اللي هي اسم الفنان بس
        var parts = n.components(separatedBy: " - ").flatMap { $0.components(separatedBy: " – ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains(where: \.isLetter) }
        let notArtist = parts.filter { p in
            let t = Set(tokens(p))
            return t.isEmpty || !t.isSubset(of: artistWords)
        }
        if !notArtist.isEmpty { parts = notArtist }
        guard var first = parts.first else { return n.trimmingCharacters(in: .whitespacesAndNewlines) }
        // جزء بخطين ("El Bosla Da3et مروان موسى") → نخلي خط أول كلمة بس
        let ws = first.split(separator: " ")
        if let lead = ws.first(where: { $0.contains(where: \.isLetter) }) {
            let rtl = TextLayout.isRTL(String(lead))
            let keep = ws.prefix { !$0.contains(where: \.isLetter) || TextLayout.isRTL(String($0)) == rtl }
            if !keep.isEmpty { first = keep.joined(separator: " ") }
        }
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// صيغة LRC: [mm:ss.xx] النص — والوقت يتضرب بالمقياس (للنسخ البطيئة/السريعة)
    static func parse(_ lrc: String, scale: Double = 1) -> [LyricLine] {
        let tag = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#)
        var raw: [(Double, String)] = []
        for line in lrc.split(whereSeparator: \.isNewline) {
            let s = String(line), ns = s as NSString
            let matches = tag.matches(in: s, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let text = ns.substring(from: last.range.upperBound).trimmingCharacters(in: .whitespaces)
            for m in matches {
                let t = Double(ns.substring(with: m.range(at: 1)))! * 60 + Double(ns.substring(with: m.range(at: 2)))!
                raw.append((t * scale, text))
            }
        }
        raw.sort { $0.0 < $1.0 }

        var out: [LyricLine] = []
        for (i, (t, text)) in raw.enumerated() {
            let next = i + 1 < raw.count ? raw[i + 1].0 : t + 5
            let tokens = text.split(separator: " ").map(String.init)
            // مدة الغناء: لحد السطر الجاي، بس ما نمطها على فترة موسيقى طويلة
            let natural = (Double(tokens.count) * 0.5 + 0.8) * scale
            let sung = max(0.6, min(next - t - 0.1, natural))
            let weights = tokens.map { Double($0.count) + 2 }
            let total = max(weights.reduce(0, +), 1)
            var acc = 0.0
            var words: [LyricWord] = []
            for (k, w) in tokens.enumerated() {
                let s = t + sung * acc / total
                acc += weights[k]
                words.append(LyricWord(text: w, start: s, end: t + sung * acc / total))
            }
            out.append(LyricLine(time: t, end: t + sung, text: text, words: words))
        }
        return out
    }

    /// للمعاينة (Snapshot)
    func preview(title: String, artist: String, lrc: String) {
        displayTitle = title; displayArtist = artist
        rawLRC = lrc; baseScale = 1
        lines = Self.parse(lrc); status = .found
    }
}

// MARK: - شاشة القفل

/// نافذة فوق شاشة القفل (SkyLight — نفس مستوى إشعارات شاشة القفل).
/// شفافة وما تستقبل الماوس، وتغطي بس وسط الشاشة (مو الساعة ولا خانة الباسورد).
final class LockScreenLyrics {
    private var window: NSWindow?
    private var attached = false
    private var visible = false
    private let music: NowPlayingMonitor
    private let lyrics: LyricsStore
    private(set) var isLocked = false

    init(music: NowPlayingMonitor, lyrics: LyricsStore) {
        self.music = music
        self.lyrics = lyrics
        // يمكن التطبيق اشتغل والشاشة مقفلة أصلاً
        if let d = CGSessionCopyCurrentDictionary() as? [String: Any], d["CGSSessionScreenIsLocked"] as? Bool == true {
            isLocked = true
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.isLocked = true
            self?.update()
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.isLocked = false
            self?.update()
        }
    }

    func update() {
        let show = isLocked && Feature.lockLyrics.isOn && music.hasTrack && music.isPlaying
        if show { present() } else { dismiss() }
    }

    private func present() {
        guard !visible else { return }   // طالعة أصلاً — ما نعيد الظهور (كان يرمش)
        visible = true
        let screen = NSScreen.notchScreen ?? NSScreen.screens[0]
        let f = screen.frame
        // وسط الشاشة: بين الساعة وخانة الباسورد
        let frame = NSRect(x: f.minX, y: f.minY + f.height * 0.27, width: f.width, height: f.height * 0.40)
        if window == nil {
            let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: LockLyricsView(music: music, lyrics: lyrics))
            host.wantsLayer = true
            host.layer?.backgroundColor = .clear
            w.contentView = host
            window = w
        }
        guard let w = window else { return }
        if w.contentView == nil {
            let host = NSHostingView(rootView: LockLyricsView(music: music, lyrics: lyrics))
            host.wantsLayer = true
            host.layer?.backgroundColor = .clear
            w.contentView = host
        }
        w.setFrame(frame, display: true)
        w.alphaValue = 0
        w.orderFrontRegardless()
        if !attached { attached = LockScreenSpace.shared.add(w) }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.7; w.animator().alphaValue = 1 }
        diag("lockscreen: lyrics shown (space=\(attached), lyrics=\(lyrics.status))")
    }

    private func dismiss() {
        guard visible, let w = window else { return }
        visible = false
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.35; w.animator().alphaValue = 0 }) { [weak self] in
            guard self?.visible == false else { return }
            w.orderOut(nil)
            w.contentView = nil   // نشيل الواجهة حتى ما يضل شي يترسم بالخلفية
        }
    }
}

/// "مساحة" SkyLight خاصة فوق شاشة القفل (مستوى ٤٠٠ = إشعارات شاشة القفل)
final class LockScreenSpace {
    static let shared = LockScreenSpace()
    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias SpaceCreateFn = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetLevelFn = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpacesFn = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindowsFn = @convention(c) (Int32, Int32, CFArray, Int32) -> Void

    private var connection: Int32 = 0
    private var space: Int32 = 0
    private var addWindows: AddWindowsFn?

    private init() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW),
              let mc = dlsym(h, "SLSMainConnectionID"), let sc = dlsym(h, "SLSSpaceCreate"),
              let sl = dlsym(h, "SLSSpaceSetAbsoluteLevel"), let ss = dlsym(h, "SLSShowSpaces"),
              let aw = dlsym(h, "SLSSpaceAddWindowsAndRemoveFromSpaces") else {
            diag("lockscreen: SkyLight symbols missing")
            return
        }
        connection = unsafeBitCast(mc, to: MainConnFn.self)()
        space = unsafeBitCast(sc, to: SpaceCreateFn.self)(connection, 1, 0)
        _ = unsafeBitCast(sl, to: SetLevelFn.self)(connection, space, 400)
        _ = unsafeBitCast(ss, to: ShowSpacesFn.self)(connection, [space] as CFArray)
        addWindows = unsafeBitCast(aw, to: AddWindowsFn.self)
        diag("lockscreen: space \(space) ready")
    }

    /// ينقل النافذة للمساحة (الدالة ما ترجع نتيجة مفيدة — نعتبرها نجحت إذا المساحة موجودة)
    func add(_ window: NSWindow) -> Bool {
        guard let addWindows, space != 0 else { return false }
        addWindows(connection, space, [window.windowNumber] as CFArray, 7)
        return true
    }
}

// MARK: - واجهة شاشة القفل

/// نفس محرك الكلمات مال شاشة Now Playing (ونفس النمط اللي تختاره هناك)، بس بحجم مضغوط بوسط شاشة القفل.
struct LockLyricsView: View {
    @ObservedObject var music: NowPlayingMonitor
    @ObservedObject var lyrics: LyricsStore
    @ObservedObject var model = NowPlayingModel.shared

    var body: some View {
        GeometryReader { g in
            let u = max(min(g.size.width / 1512, 1.3), 0.6)
            let palette = ArtPalette.extract(from: music.hasTrack ? music.artwork : nil)
            ZStack {
                // ظل ناعم ورا الكلام حتى ينقرا على أي خلفية
                EllipticalGradient(colors: [.black.opacity(0.36), .black.opacity(0.14), .clear],
                                   center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                    .frame(width: min(g.size.width, 1150 * u))

                VStack(spacing: 10 * u) {
                    header(u)
                    if lyrics.hasLyrics {
                        LyricsCanvas(lines: lyrics.lines, style: model.style, accent: palette.accent,
                                     fontScale: u * CGFloat(model.lyricScale), intensity: model.intensityValue,
                                     token: lyrics.syncToken,
                                     translations: model.translate ? lyrics.translations : [],
                                     compact: true,
                                     clock: { [weak music, weak lyrics] in
                                         guard let music, let lyrics else { return 0 }
                                         return lyrics.songTime(music.elapsed())
                                     },
                                     onSeek: { _ in }, onShare: { _ in }, font: model.lyricFont)
                            .frame(width: min(g.size.width * 0.72, 1040 * u))
                            .transition(.opacity)
                    } else {
                        Spacer()
                    }
                }
                .padding(.top, 6 * u)
                .animation(.easeInOut(duration: 0.5), value: lyrics.hasLyrics)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .environment(\.colorScheme, .dark)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func header(_ u: CGFloat) -> some View {
        HStack(spacing: 12 * u) {
            if let art = music.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 38 * u, height: 38 * u)
                    .clipShape(RoundedRectangle(cornerRadius: 8 * u, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8 * u, style: .continuous).strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(lyrics.displayTitle.isEmpty ? music.title : lyrics.displayTitle)
                    .font(.system(size: 15 * u, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95))
                Text((lyrics.displayArtist.isEmpty ? music.artist : lyrics.displayArtist).uppercased())
                    .font(.system(size: 10 * u, weight: .semibold))
                    .tracking(2)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
        }
        .shadow(color: .black.opacity(0.35), radius: 8)
        .animation(.easeInOut(duration: 0.4), value: lyrics.displayTitle)
    }
}
