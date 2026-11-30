import AppKit
import NaturalLanguage
import SwiftUI
import Translation

// MARK: - الترجمة (على الجهاز)

/// يترجم كلمات الأغنية للعربي بمحرك الترجمة مال النظام (على الجهاز — ما يطلع شي للإنترنت).
/// أول مرة النظام يطلب منك تنزيل اللغة (انت توافق).
struct LyricsTranslator: ViewModifier {
    @ObservedObject var lyrics: LyricsStore
    let enabled: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.modifier(Impl(lyrics: lyrics, enabled: enabled))
        } else {
            content
        }
    }

    @available(macOS 15.0, *)
    private struct Impl: ViewModifier {
        @ObservedObject var lyrics: LyricsStore
        let enabled: Bool
        @State private var config: TranslationSession.Configuration?

        private var trigger: String { "\(enabled)|\(lyrics.translationKey)|\(lyrics.lines.count)" }

        func body(content: Content) -> some View {
            content
                .translationTask(config) { session in await run(session) }
                .onAppear { update() }
                .onChange(of: trigger) { _, _ in update() }
        }

        private func update() {
            guard enabled, lyrics.hasLyrics, lyrics.translations.isEmpty else { return }
            let sample = lyrics.lines.prefix(40).map(\.text).joined(separator: "\n")
            let lang = NLLanguageRecognizer.dominantLanguage(for: sample)
            // الأغاني العربية تترجم للإنكليزي، والباقي (إسباني، إنكليزي…) للعربي
            let arabicSong = lyrics.isArabic || lang == .arabic
            let target = arabicSong ? "en" : "ar"
            if lang?.rawValue == target { lyrics.markTranslation(.notNeeded); return }
            lyrics.markTranslation(.working)
            let source = lang.map { Locale.Language(identifier: $0.rawValue) }
            let new = TranslationSession.Configuration(source: source, target: Locale.Language(identifier: target))
            if config == new { config?.invalidate() } else { config = new }
        }

        @MainActor private func run(_ session: TranslationSession) async {
            let lines = lyrics.lines
            let key = lyrics.translationKey
            guard !lines.isEmpty else { return }
            let requests = lines.enumerated().filter { !$0.element.text.isEmpty }.map {
                TranslationSession.Request(sourceText: $0.element.text, clientIdentifier: String($0.offset))
            }
            do {
                let responses = try await session.translations(from: requests)
                var out = [String](repeating: "", count: lines.count)
                for r in responses {
                    if let id = r.clientIdentifier, let i = Int(id), i < out.count { out[i] = r.targetText }
                }
                lyrics.setTranslations(out, forKey: key)
                diag("translate: \(responses.count) lines")
            } catch {
                diag("translate: failed \(error.localizedDescription)")
                if lyrics.translationKey == key { lyrics.markTranslation(.failed) }
            }
        }
    }
}

// MARK: - بطاقة المشاركة

/// كرت صورة من سطر بالأغنية: السطر + الغلاف + ألوان الأغنية. ينسخ للحافظة جاهز للّصق.
struct LyricCardView: View {
    let text: String
    let translation: String?
    let title: String
    let artist: String
    let art: NSImage?
    let palette: ArtPalette

    static let size = CGSize(width: 1080, height: 1350)

    var body: some View {
        let rtl = TextLayout.isRTL(text)
        let accent = Color(nsColor: palette.accent)
        let fontSize: CGFloat = text.count < 28 ? 104 : (text.count < 55 ? 86 : (text.count < 90 ? 70 : 58))
        let spots: [CGPoint] = [CGPoint(x: 160, y: 220), CGPoint(x: 960, y: 420), CGPoint(x: 240, y: 1120), CGPoint(x: 900, y: 1240)]
        ZStack {
            Color(nsColor: palette.base)
            ForEach(0..<4, id: \.self) { i in
                Circle()
                    .fill(RadialGradient(colors: [Color(nsColor: palette.blobs[i % palette.blobs.count]).opacity(0.9), .clear],
                                         center: .center, startRadius: 0, endRadius: 560))
                    .frame(width: 1120, height: 1120)
                    .position(spots[i])
            }
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)

            VStack(alignment: rtl ? .trailing : .leading, spacing: 0) {
                Image(systemName: rtl ? "quote.closing" : "quote.opening")
                    .font(.system(size: 76, weight: .black))
                    .foregroundStyle(accent)
                    .padding(.bottom, 30)
                Text(text)
                    .font(.system(size: fontSize, weight: .heavy))
                    .foregroundStyle(.white)
                    .lineSpacing(4)
                    .multilineTextAlignment(rtl ? .trailing : .leading)
                    .minimumScaleFactor(0.5)
                    .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
                if let translation, !translation.isEmpty {
                    Text(translation)
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.78))
                        .multilineTextAlignment(rtl ? .trailing : .leading)
                        .padding(.top, 28)
                        .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
                }
                Spacer(minLength: 40)
                HStack(spacing: 26) {
                    Group {
                        if let art {
                            Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            ZStack {
                                Color.white.opacity(0.14)
                                Image(systemName: "music.note").font(.system(size: 52, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                            }
                        }
                    }
                    .frame(width: 140, height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.2), lineWidth: 2))
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.system(size: 40, weight: .bold)).foregroundStyle(.white)
                        Text(artist).font(.system(size: 30, weight: .semibold)).foregroundStyle(accent)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "waveform")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .padding(90)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.colorScheme, .dark)
        .environment(\.layoutDirection, .leftToRight)
    }
}

@MainActor
enum ShareCard {
    /// يرسم الكرت وينسخه للحافظة. يرجع الصورة للمعاينة.
    static func make(text: String, translation: String?, title: String, artist: String, art: NSImage?) -> NSImage? {
        let view = LyricCardView(text: text, translation: translation, title: title, artist: artist, art: art,
                                 palette: ArtPalette.extract(from: art))
        let r = ImageRenderer(content: view)
        r.scale = 1
        return r.nsImage
    }

    static func copy(_ image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([image])
    }
}
