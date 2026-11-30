import AppKit
import CoreImage
import SwiftUI

/// نظام التصميم الموحد — ألوان، مسافات، زوايا، خطوط.
enum Theme {
    // النصوص
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.62)
    static let textTertiary = Color.white.opacity(0.42)

    // الأسطح
    static let track = Color.white.opacity(0.13)       // خلفية الأشرطة
    static let fill = Color.white.opacity(0.08)        // خلفية زر عادي
    static let fillHover = Color.white.opacity(0.17)   // خلفية زر وقت الهوفر
    static let hairline = Color.white.opacity(0.08)    // الفواصل

    // ألوان مميزة
    static let warm = Color(red: 1, green: 0.88, blue: 0.55)       // السطوع
    static let accentRed = Color(red: 1, green: 0.42, blue: 0.38)  // يوم الأسبوع
    static let timer = Color.orange
    static let keyboard = Color(red: 0.72, green: 0.86, blue: 1)   // إضاءة الكيبورد

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
    }

    enum Radius {
        static let card: CGFloat = 20
        static let tile: CGFloat = 12
        static let chip: CGFloat = 9
    }
}

extension Font {
    /// 11 — عناوين صغيرة جنب النوتش
    static let islandCaption = Font.system(size: 11, weight: .semibold)
    /// 12 — نصوص الأنشطة
    static let islandLabel = Font.system(size: 12, weight: .semibold)
    /// 12 — نص ثانوي
    static let islandSub = Font.system(size: 12, weight: .medium)
    /// 13 — نص عادي
    static let islandBody = Font.system(size: 13)
    /// 14 — عناوين
    static let islandTitle = Font.system(size: 14, weight: .semibold)

    /// أرقام: SF Pro Rounded بعرض ثابت
    static func islandDigits(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

// MARK: - الكروت

/// خلفية الكروت: تدرّج خفيف يعطي عمق + حد داخلي رفيع + لون اختياري.
struct IslandCard: ViewModifier {
    var tint: Color?
    var radius: CGFloat = Theme.Radius.card

    func body(content: Content) -> some View {
        content.background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            ZStack {
                shape.fill(LinearGradient(colors: [.white.opacity(0.095), .white.opacity(0.04)],
                                          startPoint: .top, endPoint: .bottom))
                if let tint {
                    shape.fill(LinearGradient(colors: [tint.opacity(0.3), tint.opacity(0.04)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                        .transition(.opacity)
                }
                // حد داخلي: فاتح من فوق (ضوء) ويختفي لتحت
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.03)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
            }
        }
    }
}

extension View {
    func islandCard(tint: Color? = nil) -> some View { modifier(IslandCard(tint: tint)) }
}

// MARK: - الأزرار

/// ضغطة ناعمة — نفس الأسلوب لكل أزرار الجزيرة.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(Motion.micro, value: configuration.isPressed)
    }
}

/// زر أيقونة دائري موحد (إعدادات، إيقاف، أزرار الرف…).
struct IslandIconButton: View {
    let symbol: String
    var size: CGFloat = 22
    var iconSize: CGFloat = 10
    var hoverFill: Color = Theme.fillHover
    var rotateOnHover: Double = 0
    var help: String = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .rotationEffect(.degrees(hovering ? rotateOnHover : 0))
                .frame(width: size, height: size)
                .background(Circle().fill(hovering ? hoverFill : Theme.fill))
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
        .help(help)
    }
}

// MARK: - ألوان من الصور

/// يطلع لون مميز من صورة (غلاف أغنية / أيقونة تطبيق) — بسياق واحد وكاش.
enum ColorSampler {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let cache = NSCache<NSImage, NSColor>()

    private static func average(of image: NSImage) -> NSColor? {
        if let c = cache.object(forKey: image) { return c }
        guard let tiff = image.tiffRepresentation, let ci = CIImage(data: tiff),
              let filter = CIFilter(name: "CIAreaAverage",
                                    parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)]),
              let output = filter.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &px, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let c = NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        cache.setObject(c, forKey: image)
        return c
    }

    /// اللون المتوسط بعد ما نقوّي تشبّعه ونفتّحه (حتى يبين على الأسود).
    static func vivid(of image: NSImage, boost: CGFloat, maxSaturation: CGFloat, minBrightness: CGFloat) -> Color {
        guard let c = average(of: image)?.usingColorSpace(.deviceRGB) else { return .white }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(nsColor: NSColor(hue: h, saturation: min(s * boost, maxSaturation),
                                      brightness: max(b, minBrightness), alpha: 1))
    }
}

// MARK: - تخطيط جنب النوتش

/// عنصر يسار النوتش وعنصر يمينه — الاثنين "ينبثقون" من جهة النوتش.
struct NotchSplit<Leading: View, Trailing: View>: View {
    let notchWidth: CGFloat
    var inset: CGFloat = 14
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @State private var appeared = false

    var body: some View {
        HStack(spacing: 0) {
            leading()
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(SideReveal(on: appeared, dx: 16))
            Spacer().frame(width: notchWidth)
            trailing()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .modifier(SideReveal(on: appeared, dx: -16))
        }
        .padding(.horizontal, inset)
        .frame(maxHeight: .infinity)
        .onAppear { appeared = true }
    }
}
