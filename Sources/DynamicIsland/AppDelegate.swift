import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: NotchController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // وضع تطوير: يرسم الجزيرة لصور ويطلع (بدون ما يشغّل الجزيرة الحقيقية)
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Snapshotter.run(outputDir: CommandLine.arguments[i + 1])
            return
        }
        // وضع قياس الأداء (محلي بس): يعرض حالة وحدة ثابتة حتى نقيس المعالج
        if let i = CommandLine.arguments.firstIndex(of: "--bench"), i + 1 < CommandLine.arguments.count {
            Snapshotter.bench(CommandLine.arguments[i + 1])
            return
        }
        controller = NotchController()
        controller?.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()   // نرجّع نافذة إشعارات أبل لمكانها
    }
}
