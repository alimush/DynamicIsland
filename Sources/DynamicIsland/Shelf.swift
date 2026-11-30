import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// ملف محفوظ بالرف.
struct ShelfItem: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

/// الرف: ملفات تسحبها للنوتش وتنحفظ (كمراجع للملف الأصلي) لين تسحبها لمكان ثاني.
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem] = []
    /// صور مصغرة حقيقية (صور / PDF / فيديو…) — تنحمل بالخلفية
    @Published private(set) var thumbnails: [URL: NSImage] = [:]
    private var icons: [URL: NSImage] = [:]
    private let key = "shelfItems"

    init() {
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        items = paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .map(ShelfItem.init)
        items.forEach { loadThumbnail($0.url) }
    }

    /// أيقونة الملف (مع كاش حتى ما نطلبها كل رسمة)
    func icon(for item: ShelfItem) -> NSImage {
        if let i = icons[item.url] { return i }
        let i = NSWorkspace.shared.icon(forFile: item.url.path)
        icons[item.url] = i
        return i
    }

    private func loadThumbnail(_ url: URL) {
        guard !Snapshotter.active, thumbnails[url] == nil else { return }
        // المجلدات والتطبيقات أيقونتها أحلى من المصغرة
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
           type.conforms(to: .directory) || type.conforms(to: .application) || type.conforms(to: .bundle) { return }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 80, height: 76),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let image = rep?.nsImage else { return }
            DispatchQueue.main.async { self?.thumbnails[url] = image }
        }
    }

    func add(_ urls: [URL]) {
        for u in urls where !items.contains(where: { $0.url == u }) {
            items.append(ShelfItem(url: u))
            loadThumbnail(u)
        }
        save()
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0 == item }
        thumbnails[item.url] = nil
        save()
    }

    func clear() {
        items.removeAll()
        thumbnails.removeAll()
        save()
    }

    /// الملفات اللي انمسحت أو انتقلت من مكانها نشيلها
    func pruneMissing() {
        let before = items.count
        items.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) }
        if items.count != before { save() }
    }

    func airDrop(_ urls: [URL]? = nil) {
        let list = urls ?? items.map(\.url)
        guard !list.isEmpty, let s = NSSharingService(named: .sendViaAirDrop) else { return }
        NSApp.activate(ignoringOtherApps: true)
        s.perform(withItems: list)
    }

    func reveal(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    private func save() {
        UserDefaults.standard.set(items.map(\.url.path), forKey: key)
    }

    /// نطلع روابط الملفات من اللي انسحب
    static func loadURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                defer { group.leave() }
                var url: URL?
                if let d = data as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
                else if let u = data as? URL { url = u }
                if let url { lock.lock(); urls.append(url); lock.unlock() }
            }
        }
        group.notify(queue: .main) { completion(urls) }
    }
}
