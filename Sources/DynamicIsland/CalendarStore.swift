import AppKit
import EventKit
import SwiftUI

/// موعد قريب للعرض بالجزيرة.
struct UpcomingEvent: Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let color: Color
    /// رابط الاجتماع (Zoom / Teams / Meet / Webex) إن وجد
    let meetingURL: URL?
}

/// يقرا التقويم وينبه قبل الموعد بخمس دقايق.
final class CalendarStore: ObservableObject {
    @Published private(set) var next: UpcomingEvent?
    @Published private(set) var authorized = false

    /// قبل الموعد (٥ دقايق) وعند بدايته
    var onReminder: ((UpcomingEvent, _ minutesLeft: Int) -> Void)?

    private let store = EKEventStore()
    private var timer: Timer?
    private var reminded: Set<String> = []

    func start() {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .fullAccess {
            authorized = true
            begin()
        } else if status == .notDetermined {
            store.requestFullAccessToEvents { [weak self] ok, _ in
                DispatchQueue.main.async {
                    self?.authorized = ok
                    if ok { self?.begin() }
                }
            }
        }
    }

    private func begin() {
        refresh()
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let now = Date()
        let pred = store.predicateForEvents(withStart: now.addingTimeInterval(-60), end: now.addingTimeInterval(24 * 3600), calendars: nil)
        let events = store.events(matching: pred)
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
        guard let e = events.first(where: { $0.startDate > now.addingTimeInterval(-5 * 60) }) else {
            if next != nil { next = nil }
            return
        }
        let ev = UpcomingEvent(id: e.eventIdentifier ?? UUID().uuidString, title: e.title ?? "Event",
                               start: e.startDate, end: e.endDate,
                               color: Color(nsColor: e.calendar.color ?? .systemBlue),
                               meetingURL: Self.meetingLink(e))
        if next != ev { next = ev }

        // تنبيه قبل ٥ دقايق، وتنبيه ثاني عند البداية
        let left = ev.start.timeIntervalSince(now)
        if left <= 5 * 60 && left > 60, !reminded.contains(ev.id + "-5") {
            reminded.insert(ev.id + "-5")
            onReminder?(ev, Int((left / 60).rounded()))
        } else if left <= 30 && left > -120, !reminded.contains(ev.id + "-0") {
            reminded.insert(ev.id + "-0")
            onReminder?(ev, 0)
        }
    }

    /// يدور على رابط اجتماع بالرابط أو الملاحظات أو المكان
    static func meetingLink(_ e: EKEvent) -> URL? {
        let hosts = ["zoom.us", "teams.microsoft.com", "teams.live.com", "meet.google.com", "webex.com", "facetime.apple.com"]
        if let u = e.url, hosts.contains(where: { u.host?.contains($0) == true }) { return u }
        let text = [e.location, e.notes].compactMap { $0 }.joined(separator: " ")
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for m in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let u = m.url, hosts.contains(where: { u.host?.contains($0) == true }) { return u }
        }
        return nil
    }

    static func open(_ ev: UpcomingEvent) {
        if let u = ev.meetingURL {
            NSWorkspace.shared.open(u)
        } else if let cal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: cal, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
