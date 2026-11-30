import AppKit
import SwiftUI

enum IslandState: Equatable {
    case closed    // نفس شكل النوتش
    case activity  // نشاط مباشر صغير (موسيقى / شاحن / صوت وسطوع)
    case open      // مفتوحة بالكامل (بالضغط)
}

/// تنبيه عام صغير: أيقونة يسار النوتش ونص يمينه (بطارية، AirPods، مؤقت، مواعيد…)
struct IslandAlert: Equatable {
    var symbol: String
    var tint: Color
    var leading: String? = nil
    var trailing: String
    var id = UUID()
}

enum LiveActivity: Equatable {
    case power(plugged: Bool, level: Int)
    case music
    case volume
    case brightness
    case notification(Int64)
    case drop
    case alert(IslandAlert)
    case timer
    case headphones(HeadphoneBattery)
    case event(UpcomingEvent, minutesLeft: Int)
    case recording(RecordingKind)
    case screenshot(URL)
    case capsLock
    case keyboard
    /// أغنية جديدة بدت — كرت يكبر شوي وبعدين يرجع صغير
    case nowPlaying

    var isLevelHUD: Bool { self == .volume || self == .brightness || self == .keyboard }
    var isScreenshot: Bool { if case .screenshot = self { return true }; return false }
    var isHeadphones: Bool { if case .headphones = self { return true }; return false }

    var key: String {
        switch self {
        case .power: return "power"
        case .music: return "music"
        case .volume, .brightness, .keyboard: return "levels"
        case .screenshot(let u): return "shot-\(u.lastPathComponent)"
        case .capsLock: return "caps"
        case .nowPlaying: return "nowplaying"
        case .notification(let id): return "notification-\(id)"
        case .drop: return "drop"
        case .alert(let a): return "alert-\(a.id)"
        case .timer: return "timer"
        case .headphones: return "headphones"
        case .event(let e, let m): return "event-\(e.id)-\(m)"
        case .recording(let k): return "recording-\(k)"
        }
    }
}

final class IslandViewModel: ObservableObject {
    @Published private(set) var isOpen = false
    @Published private(set) var isHovering = false
    /// تنبيه مؤقت (شاحن / صوت / سطوع) — له أولوية على الموسيقى
    @Published private(set) var transient: LiveActivity?
    /// نشاط الموسيقى المستمر
    @Published var musicActive = false
    /// مؤقت أو ستوب واتش شغال
    @Published var timerActive = false
    /// تسجيل شغال (شاشة أو مايك)
    @Published var recording: RecordingKind?
    /// Caps Lock شغال
    @Published var capsLock = false
    /// تبويب الجزيرة المفتوحة
    enum Tab: String, CaseIterable { case home, clipboard, camera }
    @Published var tab: Tab = .home
    @Published var notchSize: CGSize
    /// يزيد كل ما توصل للحد (١٠٠٪ أو ٠٪) حتى نسوي "ارتداد" صغير
    @Published private(set) var edgeBump = 0
    @Published private(set) var edgeBumpDirection: CGFloat = 1
    /// يزيد مع كل حدث يستاهل "نبضة" للجزيرة كلها (إشعار، تنبيه، فتح)
    @Published private(set) var pop = 0
    /// متى يختفي الإشعار الحالي (nil = واقف، مثلاً وقت الهوفر) — لخط العد التنازلي
    @Published private(set) var notificationDeadline: Date?

    /// الإشعار المعروض حالياً + اللي ينتظرون
    @Published private(set) var notification: IslandNotification?
    @Published private(set) var queuedNotifications = 0
    private var notificationQueue: [IslandNotification] = []

    // الرد من الجزيرة
    enum ReplyStatus: Equatable { case idle, sending, sent, failed }
    @Published private(set) var replyingTo: IslandNotification?
    @Published var replyText = ""
    @Published private(set) var replyStatus: ReplyStatus = .idle
    var isReplying: Bool { replyingTo != nil }

    // نسخ نص الرسالة (كلها، أو تحديد جزء منها)
    @Published private(set) var selectingText: IslandNotification?
    var isSelecting: Bool { selectingText != nil }
    @Published var hasTextSelection = false
    /// يزيد مع كل نسخ (لعلامة "Copied")
    @Published private(set) var copied = 0
    /// خانة النص اللي تنحدد منها (حتى نقرا التحديد)
    weak var selectionView: NSTextView?
    /// بداية/نهاية التحديد (حتى النافذة تاخذ الكيبورد والماوس)
    var onSelectModeChange: ((Bool) -> Void)?

    /// نص الرسالة الكامل (للرسائل: النص بس، وللباقي: العنوان الفرعي + النص)
    static func copyText(_ n: IslandNotification) -> String {
        if n.isMessage || n.subtitle.isEmpty { return n.body }
        return n.subtitle + "\n" + n.body
    }

    /// ينسخ الرسالة كلها
    func copyNotification() {
        guard let n = selectingText ?? notification else { return }
        put(Self.copyText(n))
        // نعطي وقت يشوف "Copied" قبل ما يختفي الإشعار
        if !isSelecting, !isReplying { scheduleNotificationHide(after: 2.5) }
    }

    /// ينسخ اللي محدد (أو الكل لو ما محدد شي)
    func copySelection() {
        guard let n = selectingText else { return }
        if let tv = selectionView, tv.selectedRange().length > 0,
           let r = Range(tv.selectedRange(), in: tv.string) {
            put(String(tv.string[r]))
        } else {
            put(Self.copyText(n))
        }
    }

    func selectAllText() {
        selectionView?.selectAll(nil)
        selectionView.map { $0.window?.makeFirstResponder($0) }
    }

    private func put(_ s: String) {
        let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copied += 1
        Haptics.play(.step)
    }

    func startSelecting() {
        guard let n = notification, !isReplying, !isSelecting else { return }
        notificationHide?.cancel()
        notificationDeadline = nil
        selectingText = n
        hasTextSelection = false
        onSelectModeChange?(true)
        onChange?()
    }

    func endSelecting() {
        guard isSelecting else { return }
        selectingText = nil
        selectionView = nil
        hasTextSelection = false
        onSelectModeChange?(false)
        scheduleNotificationHide(after: 2)
        onChange?()
    }
    /// الضغط على الإشعار (يفتح المحادثة)
    var onActivateNotification: ((IslandNotification) -> Void)?
    /// إرسال الرد — يرجع نجح أو لا
    var onSendReply: ((IslandNotification, String, @escaping (Bool) -> Void) -> Void)?
    /// بداية/نهاية الكتابة (حتى النافذة تاخذ الكيبورد)
    var onReplyModeChange: ((Bool) -> Void)?
    /// ملفات انفلتت على الجزيرة
    var onDropFiles: (([URL]) -> Void)?
    /// الضغط على غلاف الأغنية → شاشة Now Playing
    var onOpenNowPlaying: (() -> Void)?
    /// مكان الغلاف داخل نافذة الجزيرة (حتى يطير منه)
    var artFrame = CGRect.zero
    @Published var artHover = false
    /// إيقاف تسجيل الشاشة
    var onStopRecording: (() -> Void)?
    @Published private(set) var stoppingRecording = false

    func stopRecording() {
        guard !stoppingRecording else { return }
        stoppingRecording = true
        Haptics.play(.open)
        onStopRecording?()
    }

    func finishStoppingRecording() { stoppingRecording = false }

    /// إنهاء المكالمة
    var onEndCall: (() -> Void)?
    @Published private(set) var endingCall = false

    func endCall() {
        guard !endingCall else { return }
        endingCall = true
        Haptics.play(.open)
        onEndCall?()
    }

    func finishEndingCall() { endingCall = false }
    private var notificationHide: DispatchWorkItem?

    /// ملف ينسحب فوق الجزيرة
    @Published private(set) var isDropTarget = false
    /// عدد ملفات الرف (يكبّر الجزيرة المفتوحة)
    @Published var shelfCount = 0

    static let shelfHeight: CGFloat = 92
    var openSize: CGSize {
        CGSize(width: 620, height: 212 + (shelfCount > 0 || (isOpen && isDropTarget) ? Self.shelfHeight : 0))
    }
    /// أكبر حجم ممكن (لحجم النافذة)
    var maxOpenSize: CGSize { CGSize(width: 620, height: 212 + Self.shelfHeight) }
    var onChange: (() -> Void)?

    private var transientHide: DispatchWorkItem?

    init(notchSize: CGSize) { self.notchSize = notchSize }

    /// الأولوية: صوت/سطوع ← إشعار ← شاحن ← موسيقى
    var activity: LiveActivity? {
        if isDropTarget { return .drop }
        if let t = transient, t.isLevelHUD { return t }
        if let n = notification { return .notification(n.id) }
        if let t = transient { return t }
        if capsLock { return .capsLock }
        if let r = recording { return .recording(r) }
        if timerActive { return .timer }
        return musicActive ? .music : nil
    }

    var isShowingNotification: Bool {
        if case .notification = activity, !isOpen { return true }
        return false
    }

    var state: IslandState {
        if isOpen { return .open }
        return activity == nil ? .closed : .activity
    }

    /// حجم الجزيرة بدون تأثير الهوفر.
    var baseSize: CGSize {
        switch state {
        case .closed: return notchSize
        case .open:   return openSize
        case .activity:
            switch activity {
            case .music:
                return CGSize(width: notchSize.width + 104, height: notchSize.height)
            case .volume, .brightness, .keyboard:
                return CGSize(width: max(notchSize.width + 130, 320), height: notchSize.height + 42)
            case .drop:
                return CGSize(width: max(notchSize.width + 170, 360), height: notchSize.height + 74)
            case .timer:
                return CGSize(width: notchSize.width + 130, height: notchSize.height)
            case .headphones(let b):
                // بمستوى النوتش (مثل الآيفون): أيقونة يسار وبطارية يمين — ما ينزل تحت حتى ما يتداخل مع نافذة أبل
                return CGSize(width: notchSize.width + (b.disconnected ? 200 : 230), height: notchSize.height)
            case .event:
                return CGSize(width: notchSize.width + 340, height: notchSize.height)
            case .recording:
                return CGSize(width: notchSize.width + 130, height: notchSize.height)
            case .alert(let a):
                return CGSize(width: notchSize.width + (a.leading == nil ? 150 : 280), height: notchSize.height)
            case .notification:
                if let n = selectingText {
                    // وضع التحديد: الرسالة كاملة بخانة تنحدد
                    let w = max(notchSize.width + 330, 520)
                    let textH = Self.messageHeight(Self.copyText(n), width: w - 40 - 24)
                    return CGSize(width: w, height: notchSize.height + 46 + textH + 24 + 50)
                }
                var extra: CGFloat = (notification?.subtitle.isEmpty ?? true) ? 76 : 92
                if isReplying { extra += 50 }
                return CGSize(width: max(notchSize.width + 240, 430), height: notchSize.height + extra)
            case .power:
                return CGSize(width: notchSize.width + 210, height: notchSize.height)
            case .nowPlaying:
                // بمستوى النوتش — بس أعرض شوي حتى يبين اسم الأغنية
                return CGSize(width: notchSize.width + 290, height: notchSize.height)
            case .capsLock:
                return CGSize(width: notchSize.width + 190, height: notchSize.height)
            case .screenshot:
                return CGSize(width: max(notchSize.width + 250, 440), height: notchSize.height + 86)
            default:
                return CGSize(width: notchSize.width + 156, height: notchSize.height)
            }
        }
    }

    /// الحجم المعروض: يكبر شوي وقت الهوفر.
    var currentSize: CGSize {
        let s = baseSize
        guard isHovering, !isOpen else { return s }
        return CGSize(width: s.width + 20, height: s.height + 5)
    }

    func open() {
        guard !isOpen else { return }
        cancelFade()
        isOpen = true
        isHovering = false
        pop += 1
        Haptics.play(.open)
        onChange?()
    }

    func close() {
        guard isOpen else { return }
        fadeOut { [weak self] in
            self?.isOpen = false
        }
    }

    // MARK: - الخروج المرتب

    /// المحتوى مخفي مؤقتاً (أثناء الخروج)
    @Published private(set) var contentHidden = false
    private var fadeToken = 0
    static let fadeDuration: TimeInterval = 0.16

    /// الخروج بالترتيب: المحتوى يتلاشى بمكانه ← بعدين التغيير (الجزيرة تصغر وهي فاضية) ← بعدين المحتوى الجديد يطلع
    func fadeOut(then change: @escaping () -> Void) {
        if Motion.reduced || Snapshotter.active { change(); onChange?(); return }
        fadeToken += 1
        let token = fadeToken
        contentHidden = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeDuration) { [weak self] in
            guard let self else { return }
            change()
            self.onChange?()
            // نرجّع المحتوى بعد ما يخلص الانكماش (حتى الجديد يطلع بعده، مو فوقه)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                guard self.fadeToken == token else { return }
                self.contentHidden = false
            }
        }
    }

    /// محتوى جديد طلع → نلغي الخروج الشغال
    private func cancelFade() {
        guard contentHidden else { return }
        fadeToken += 1
        contentHidden = false
    }

    /// تغيير ينهي نشاط (موسيقى/مؤقت/تسجيل) — بنفس الخروج المرتب، والتفعيل يصير فوراً
    func endActivity(_ change: @escaping () -> Void, ending: Bool) {
        if ending { fadeOut(then: change) } else { change(); onChange?() }
    }

    func setHovering(_ h: Bool) {
        guard h != isHovering, !isOpen else { return }
        isHovering = h
        if h { Haptics.play(.hover) }
        onChange?()
    }

    /// وقت الهوفر نوقف اختفاء التنبيه (لقطة الشاشة)، ولما يطلع الماوس نكمل.
    func holdTransient(_ hold: Bool) {
        guard let t = transient, t.isScreenshot || t == .nowPlaying else { return }
        transientHide?.cancel()
        if hold { return }
        let work = DispatchWorkItem { [weak self] in self?.fadeOut { self?.transient = nil } }
        transientHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    /// يعرض تنبيه مؤقت ثم يرجع للحالة السابقة.
    func showTransient(_ a: LiveActivity, duration: TimeInterval = 3) {
        // التنبيهات (مو شريط الصوت اللي يتكرر مع كل ضغطة) تدخل بنبضة
        if !a.isLevelHUD, transient?.key != a.key { pop += 1 }
        cancelFade()
        transient = a
        transientHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.fadeOut { self?.transient = nil }
        }
        transientHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        onChange?()
    }

    // MARK: - الإشعارات

    func enqueue(_ n: IslandNotification) {
        if notification == nil {
            present(n)
        } else {
            notificationQueue.append(n)
            queuedNotifications = notificationQueue.count
        }
    }

    private func present(_ n: IslandNotification) {
        cancelFade()
        diag("island showing notification #\(n.id) (\(n.appName)) open=\(isOpen)")
        notification = n
        queuedNotifications = notificationQueue.count
        pop += 1
        Haptics.play(.notify)
        scheduleNotificationHide(after: 5.5)
        onChange?()
    }

    /// وقت الهوفر نوقف المؤقت، ولما يطلع الماوس نكمل.
    /// ارتفاع نص الرسالة كامل (بحد أعلى — والباقي ينزل بالتمرير)
    static let messageFont = NSFont.systemFont(ofSize: 14)
    static func messageHeight(_ text: String, width: CGFloat) -> CGFloat {
        let h = (text as NSString).boundingRect(with: CGSize(width: width, height: 10_000),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                attributes: [.font: messageFont]).height
        return min(max(ceil(h) + 4, 40), 230)
    }

    func pauseNotification(_ paused: Bool) {
        guard notification != nil, !isReplying, !isSelecting else { return }
        if paused {
            notificationHide?.cancel()
            notificationDeadline = nil
        } else {
            scheduleNotificationHide(after: 2.5)
        }
    }

    private func scheduleNotificationHide(after t: TimeInterval) {
        notificationHide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismissNotification() }
        notificationHide = work
        notificationDeadline = Date().addingTimeInterval(t)
        DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: work)
    }

    func activateNotification() {
        guard let n = notification, !isReplying, !isSelecting else { return }
        onActivateNotification?(n)
        dismissNotification()
    }

    func startReply() {
        guard let n = notification, !isReplying else { return }
        notificationHide?.cancel()
        notificationDeadline = nil
        replyingTo = n
        replyText = ""
        replyStatus = .idle
        onReplyModeChange?(true)
        onChange?()
    }

    func cancelReply() {
        guard isReplying else { return }
        replyingTo = nil
        replyText = ""
        replyStatus = .idle
        onReplyModeChange?(false)
        scheduleNotificationHide(after: 1.5)
        onChange?()
    }

    func sendReply() {
        let text = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = replyingTo, !text.isEmpty, replyStatus == .idle || replyStatus == .failed else { return }
        replyStatus = .sending
        onSendReply?(n, text) { [weak self] ok in
            guard let self else { return }
            self.replyStatus = ok ? .sent : .failed
            if !ok {
                // بعد لحظة نرجّع خانة الكتابة (والنص باقي) حتى يعدّل ويعيد
                Haptics.play(.edge)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    if self.replyStatus == .failed { self.replyStatus = .idle }
                }
            }
            if ok {
                Haptics.play(.notify)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                    self.replyingTo = nil
                    self.replyText = ""
                    self.replyStatus = .idle
                    self.onReplyModeChange?(false)
                    self.dismissNotification()
                }
            }
        }
    }

    func dismissNotification() {
        notificationHide?.cancel()
        if isSelecting {
            selectingText = nil
            selectionView = nil
            hasTextSelection = false
            onSelectModeChange?(false)
        }
        if !notificationQueue.isEmpty {
            fadeOut { [weak self] in
                guard let self, !self.notificationQueue.isEmpty else { return }
                self.present(self.notificationQueue.removeFirst())
            }
        } else {
            fadeOut { [weak self] in
                self?.notification = nil
                self?.queuedNotifications = 0
            }
        }
    }

    func setDropTarget(_ on: Bool) {
        guard on != isDropTarget else { return }
        isDropTarget = on
        if on { Haptics.play(.drop) }
        onChange?()
    }

    func clearTransient() {
        transientHide?.cancel()
        fadeOut { [weak self] in self?.transient = nil }
    }

    func bumpEdge(up: Bool) {
        Haptics.play(.edge)
        edgeBumpDirection = up ? 1 : -1
        edgeBump += 1
    }
}
