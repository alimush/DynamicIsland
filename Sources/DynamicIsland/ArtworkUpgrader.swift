import AppKit
import CoreImage

/// المتصفحات (يوتيوب) تعطي النظام صورة مصغرة صغيرة جداً (١٥٠×٨٣ بكسل) — تطلع مغبشة.
/// هنا نجيب غلاف الأغنية الحقيقي بدقة عالية (١٠٠٠×١٠٠٠) من iTunes أو Deezer (مجاني، بدون حساب؛ ينرسل اسم الأغنية والفنان بس).
/// وإذا ما لقينا، نحسّن الصورة الموجودة (تكبير ناعم + توضيح).
enum ArtworkUpgrader {
    private static var cache: [String: NSImage] = [:]
    private static var order: [String] = []
    private static var inFlight = ""
    /// الأغاني اللي لقينا لها غلاف حقيقي (مو بس تحسين المصغرة)
    private static var online: Set<String> = []

    static func pixelSize(_ image: NSImage?) -> CGSize {
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .zero }
        return CGSize(width: cg.width, height: cg.height)
    }

    /// hint: الاسم والفنان المضبوطين (من مطابقة الكلمات) — نبحث بيهم لو البحث الأول ما لقى
    static func upgrade(music: NowPlayingMonitor, fromBrowser: Bool, hint: (track: String, artist: String)? = nil) {
        let title = music.title
        guard !title.isEmpty else { return }
        let key = "\(title)|\(music.artist)"
        if let c = cache[key], hint == nil || online.contains(key) { music.upgradeArtwork(c, for: title); return }
        let size = pixelSize(music.artwork)
        // الغلاف أصلاً واضح ومربع (Spotify / Music) → ما نحتاج شي
        if hint == nil, min(size.width, size.height) >= 500, abs(size.width - size.height) < size.width * 0.1 { return }
        let flight = key + (hint == nil ? "" : "|hint")
        guard inFlight != flight else { return }
        inFlight = flight
        var info = LyricsStore.analyze(title: title, artist: music.artist, fromBrowser: fromBrowser)
        if let hint, !hint.track.isEmpty {
            info.track = hint.track
            info.artist = hint.artist
            info.query = "\(hint.artist) \(hint.track)".trimmingCharacters(in: .whitespaces)
        }
        let lowRes = hint == nil ? music.artwork : nil
        Task {
            var found = await search(info)
            var source = "online"
            if found == nil, let lowRes { found = enhance(lowRes); source = "enhanced" }
            let image = found
            let isOnline = source == "online"
            await MainActor.run {
                if inFlight == flight { inFlight = "" }
                guard let image else { if hint == nil { diag("artwork: nothing better for this track") }; return }
                if isOnline { online.insert(key) }
                cache[key] = image
                order.append(key)
                if order.count > 24 { cache[order.removeFirst()] = nil }
                let p = pixelSize(image)
                diag("artwork: \(source) \(Int(p.width))×\(Int(p.height)) (was \(Int(size.width))×\(Int(size.height)))")
                music.upgradeArtwork(image, for: title)
            }
        }
    }

    // MARK: البحث

    private static func json(_ url: URL?) async -> Any? {
        guard let url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("DynamicIsland (local app)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func image(_ url: String?) async -> NSImage? {
        guard let url, let u = URL(string: url), let (data, resp) = try? await URLSession.shared.data(from: u),
              (resp as? HTTPURLResponse)?.statusCode == 200, let img = NSImage(data: data) else { return nil }
        return pixelSize(img).width >= 400 ? img : nil
    }

    /// يتأكد إن النتيجة فعلاً نفس الأغنية (الاسم موجود بالعنوان، والفنان يطابق)
    private static func matches(track: String, artist: String, info: LyricsStore.TitleInfo) -> Bool {
        let hay = LyricsStore.normalize(info.query)
        let name = LyricsStore.normalize(track)
        guard name.count >= 2, hay.contains(name) else { return false }
        let first = LyricsStore.normalize(artist).split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty || info.artist.isEmpty || hay.contains(first)
    }

    private static func search(_ info: LyricsStore.TitleInfo) async -> NSImage? {
        guard !info.track.isEmpty else { return nil }
        // iTunes
        var c = URLComponents(string: "https://itunes.apple.com/search")
        c?.queryItems = [URLQueryItem(name: "term", value: info.query), URLQueryItem(name: "entity", value: "song"),
                         URLQueryItem(name: "limit", value: "8")]
        if let root = await json(c?.url) as? [String: Any], let results = root["results"] as? [[String: Any]] {
            for r in results {
                guard let track = r["trackName"] as? String, let artist = r["artistName"] as? String,
                      matches(track: track, artist: artist, info: info), let art = r["artworkUrl100"] as? String else { continue }
                if let img = await image(art.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")) { return img }
            }
        }
        // Deezer
        var d = URLComponents(string: "https://api.deezer.com/search")
        d?.queryItems = [URLQueryItem(name: "q", value: info.query), URLQueryItem(name: "limit", value: "8")]
        if let root = await json(d?.url) as? [String: Any], let results = root["data"] as? [[String: Any]] {
            for r in results {
                guard let track = r["title"] as? String, let artist = (r["artist"] as? [String: Any])?["name"] as? String,
                      matches(track: track, artist: artist, info: info),
                      let art = (r["album"] as? [String: Any])?["cover_xl"] as? String else { continue }
                if let img = await image(art) { return img }
            }
        }
        return nil
    }

    // MARK: تحسين الصورة الصغيرة

    /// تكبير Lanczos (أنعم من التكبير العادي) + توضيح خفيف
    static func enhance(_ image: NSImage) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let ci = CIImage(cgImage: cg)
        let target: CGFloat = 900
        let scale = target / min(ci.extent.width, ci.extent.height)
        guard scale > 1.2 else { return nil }
        let out = ci
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            .applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.02, "inputSharpness": 0.6])
            .applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: 2.2, kCIInputIntensityKey: 0.55])
        guard let res = CIContext(options: nil).createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: res, size: NSSize(width: res.width, height: res.height))
    }
}
