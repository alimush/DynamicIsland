import AppKit
import UserNotifications

// تطبيق تجربة: يرسل إشعار فيه خانة رد (مثل واتساب) ويسجل الرد اللي يوصله.
let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ReplyTester.log")
func note(_ s: String) {
    let line = "\(Date()) \(s)\n"
    if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
    else { try? line.write(to: log, atomically: true, encoding: .utf8) }
}

final class Delegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        c.setNotificationCategories([UNNotificationCategory(identifier: "msg", actions: [reply], intentIdentifiers: [])])
        c.requestAuthorization(options: [.alert, .sound]) { ok, err in
            note("auth \(ok) \(String(describing: err))")
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Sara"
            content.body = "Hey! Test message for the reply feature 👋"
            content.categoryIdentifier = "msg"
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { e in
                note("posted \(String(describing: e))")
            }
        }
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) {
        h([.banner, .sound])
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler h: @escaping () -> Void) {
        if let t = r as? UNTextInputNotificationResponse { note("REPLY: \(t.userText)") }
        else { note("response \(r.actionIdentifier)") }
        h()
    }
}
let app = NSApplication.shared
let d = Delegate()
app.delegate = d
app.setActivationPolicy(.accessory)
app.run()
