import AppKit

signal(SIGPIPE, SIG_IGN) // حتى ما ينهار التطبيق لو المساعد وقف

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // بدون أيقونة بالـ Dock
app.run()
