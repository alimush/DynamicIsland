import AppKit
import SwiftUI

/// نظام الحركة الموحد — كل الـ springs والمدد بمكان واحد.
/// إذا المستخدم مفعّل "تقليل الحركة" بالنظام، كل شي يصير fade بسيط.
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private static let calm = Animation.easeInOut(duration: 0.2)

    /// فتح الجزيرة: نابض مع تجاوز بسيط (squash & stretch)
    static var open: Animation { reduced ? calm : .spring(response: 0.46, dampingFraction: 0.74) }
    /// التسكير: أسرع وبدون ارتداد
    static var close: Animation { reduced ? calm : .spring(response: 0.38, dampingFraction: 0.92) }
    /// رجوع الجزيرة لحجم النوتش بعد ما يخلص نشاط: ناعم وبدون ارتداد
    static var collapse: Animation { reduced ? calm : .spring(response: 0.5, dampingFraction: 1.0) }
    /// التنقل بين الأنشطة (موسيقى / إشعار / صوت…)
    static var activity: Animation { reduced ? calm : .spring(response: 0.42, dampingFraction: 0.76) }
    /// الهوفر على الجزيرة
    static var hover: Animation { reduced ? calm : .spring(response: 0.3, dampingFraction: 0.66) }
    /// دخول المحتوى داخل الجزيرة
    static var content: Animation { reduced ? calm : .spring(response: 0.4, dampingFraction: 0.84) }
    /// حركات صغيرة (هوفر أزرار، ضغطات)
    static var micro: Animation { reduced ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.72) }
    /// ارتداد واضح (صور، أيقونات تدخل)
    static var bounce: Animation { reduced ? calm : .spring(response: 0.45, dampingFraction: 0.6) }
    /// تلاشي بسيط
    static let fade = Animation.easeOut(duration: 0.18)

    /// تأخير دخول العناصر وحدة ورا الثانية
    static func stagger(_ index: Int) -> Double { reduced ? 0 : 0.1 + Double(index) * 0.045 }
}

/// خريطة الاهتزاز — نوع لكل حدث، مع منع التكرار المزعج.
enum Haptics {
    enum Kind { case hover, open, notify, edge, drop, step }

    private static var last: [Kind: Date] = [:]

    static func play(_ kind: Kind) {
        let now = Date()
        let gap: TimeInterval = kind == .hover ? 0.7 : 0.12
        if let l = last[kind], now.timeIntervalSince(l) < gap { return }
        last[kind] = now
        let pattern: NSHapticFeedbackManager.FeedbackPattern
        switch kind {
        case .hover, .step: pattern = .alignment     // أخف شي
        case .open, .drop, .edge: pattern = .levelChange
        case .notify: pattern = .generic
        }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

// MARK: - انتقالات

/// ظهور/اختفاء ناعم: شفافية + ضباب + تصغير بسيط من فوق.
struct BlurFade: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .blur(radius: active ? 8 : 0)
            .opacity(active ? 0 : 1)
            .scaleEffect(active ? 0.94 : 1, anchor: .top)
    }
}

/// الخروج: يتلاشى بضباب خفيف وينضم لجهة النوتش (يصغر بالعرض أكثر من الطول)
struct CollapseFade: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .blur(radius: active ? 6 : 0)
            .opacity(active ? 0 : 1)
            .scaleEffect(x: active ? 0.82 : 1, y: active ? 0.9 : 1, anchor: .top)
    }
}

extension AnyTransition {
    /// المحتوى يدخل بعد ما الشكل يبدأ يكبر، ويطلع بهدوء قبل ما يصغر.
    static var islandContent: AnyTransition {
        if Motion.reduced { return .opacity.animation(.easeInOut(duration: 0.15)) }
        return .asymmetric(
            insertion: .modifier(active: BlurFade(active: true), identity: BlurFade(active: false))
                .animation(.spring(response: 0.38, dampingFraction: 0.86).delay(0.09)),
            removal: .modifier(active: CollapseFade(active: true), identity: CollapseFade(active: false))
                .animation(.easeOut(duration: 0.24)))
    }
}

/// ظهور عنصر: يطلع من تحت مع ضباب يختفي (بترتيب).
struct Reveal: ViewModifier {
    let on: Bool
    var index = 0
    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(y: on || Motion.reduced ? 0 : 7)
            .blur(radius: on || Motion.reduced ? 0 : 5)
            .animation(Motion.content.delay(Motion.stagger(index)), value: on)
    }
}

/// ظهور جانبي: العنصر "ينبثق" من جهة النوتش.
struct SideReveal: ViewModifier {
    let on: Bool
    let dx: CGFloat
    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(x: on || Motion.reduced ? 0 : dx)
            .scaleEffect(on || Motion.reduced ? 1 : 0.7)
            .blur(radius: on || Motion.reduced ? 0 : 4)
            .animation(Motion.bounce.delay(0.08), value: on)
    }
}

/// نبضة squash & stretch للجزيرة كلها (إشعار جديد / فتح).
struct Pop: ViewModifier {
    let trigger: Int
    func body(content: Content) -> some View {
        if Motion.reduced {
            content
        } else {
            content.keyframeAnimator(initialValue: CGSize(width: 1, height: 1), trigger: trigger) { view, s in
                view.scaleEffect(x: s.width, y: s.height, anchor: .top)
            } keyframes: { _ in
                KeyframeTrack(\.width) {
                    CubicKeyframe(1.035, duration: 0.11)
                    SpringKeyframe(1, duration: 0.5, spring: .bouncy)
                }
                KeyframeTrack(\.height) {
                    CubicKeyframe(0.96, duration: 0.11)
                    SpringKeyframe(1, duration: 0.5, spring: .bouncy)
                }
            }
        }
    }
}

/// ارتجاف أفقي (فشل الإرسال).
struct Shake: ViewModifier {
    let trigger: Int
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(0), trigger: trigger) { view, x in
            view.offset(x: x)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-7, duration: 0.06)
                CubicKeyframe(6, duration: 0.08)
                CubicKeyframe(-4, duration: 0.08)
                SpringKeyframe(0, duration: 0.3, spring: .bouncy)
            }
        }
    }
}
