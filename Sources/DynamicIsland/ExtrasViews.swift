import AppKit
import AVFoundation
import ImageIO
import SwiftUI

// MARK: - لقطة الشاشة

/// كرت لقطة الشاشة: صورة مصغرة تنسحب لأي مكان + نسخ / للرف / حذف.
struct ScreenshotActivity: View {
    let url: URL
    let notchSize: CGSize
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var shelf: ShelfStore
    @State private var thumb: NSImage?
    @State private var appeared = false
    @State private var done: String?

    var body: some View {
        VStack(spacing: 0) {
            // الصف العلوي جنب النوتش
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.cyan)
                    Text("Screenshot").font(.islandCaption).foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: notchSize.width + 16)
                Text(done ?? "Drag to use")
                    .font(.islandCaption)
                    .foregroundStyle(done == nil ? Theme.textTertiary : .green)
                    .contentTransition(.opacity)
            }
            .padding(.horizontal, 20)
            .frame(height: notchSize.height)

            HStack(spacing: Theme.Space.m) {
                thumbnail
                VStack(alignment: .leading, spacing: 8) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .modifier(Reveal(on: appeared, index: 0))
                    HStack(spacing: 6) {
                        PillButton(symbol: "doc.on.doc.fill", title: "Copy") { copy() }
                        PillButton(symbol: "tray.and.arrow.down.fill", title: "Shelf") {
                            shelf.add([url]); finish("Added to Shelf")
                        }
                        PillButton(symbol: "trash.fill", title: "Delete", destructive: true) { delete() }
                    }
                    .modifier(Reveal(on: appeared, index: 1))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
            .padding(.bottom, 10)
        }
        .animation(Motion.micro, value: done)
        .onAppear {
            appeared = true
            Self.loadThumb(url) { thumb = $0 }
        }
    }

    private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return ZStack {
            shape.fill(Theme.fill)
            if let thumb {
                Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Image(systemName: "photo").foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(width: 104, height: 64)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.5), radius: 5, y: 3)
        // تدخل من النوتش: تكبر وتنزل
        .scaleEffect(appeared || Motion.reduced ? 1 : 0.5, anchor: .top)
        .offset(y: appeared || Motion.reduced ? 0 : -24)
        .opacity(appeared ? 1 : 0)
        .animation(Motion.bounce.delay(0.06), value: appeared)
        .animation(Motion.fade, value: thumb != nil)
        .contentShape(shape)
        .onTapGesture { NSWorkspace.shared.open(url); vm.clearTransient() }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help("Click to open · drag anywhere")
    }

    private func copy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let img = NSImage(contentsOf: url) { pb.writeObjects([img, url as NSURL]) }
        finish("Copied")
    }

    private func delete() {
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        finish("Moved to Trash")
    }

    private func finish(_ text: String) {
        Haptics.play(.step)
        done = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { vm.clearTransient() }
    }

    /// صورة مصغرة بدون ما نحمّل الصورة كاملة
    static func loadThumb(_ url: URL, size: CGFloat = 320, _ done: @escaping (NSImage?) -> Void) {
        let q = Snapshotter.active ? nil : DispatchQueue.global(qos: .userInitiated)
        let run = { (work: @escaping () -> Void) in if let q { q.async(execute: work) } else { work() } }
        run {
            var img: NSImage?
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: size,
                   kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) {
                img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            if q == nil { done(img) } else { DispatchQueue.main.async { done(img) } }
        }
    }
}

/// زر صغير بأيقونة واسم
struct PillButton: View {
    let symbol: String
    let title: String
    var destructive = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .bold))
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(hovering && destructive ? .white : Theme.textPrimary.opacity(0.9))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(hovering ? (destructive ? Color.red.opacity(0.75) : Theme.fillHover) : Theme.fill))
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
    }
}

// MARK: - التبويبات

/// تبويبات الجزيرة المفتوحة (الرئيسية / الحافظة / الكاميرا)
struct IslandTabBar: View {
    @ObservedObject var vm: IslandViewModel
    @Namespace private var ns

    private func symbol(_ t: IslandViewModel.Tab) -> String {
        switch t {
        case .home: return "house.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .camera: return "camera.fill"
        }
    }

    private func help(_ t: IslandViewModel.Tab) -> String {
        switch t {
        case .home: return "Home"
        case .clipboard: return "Clipboard history"
        case .camera: return "Mirror"
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(IslandViewModel.Tab.allCases, id: \.self) { t in
                let on = vm.tab == t
                Button {
                    withAnimation(Motion.activity) { vm.tab = t }
                    Haptics.play(.step)
                } label: {
                    Image(systemName: symbol(t))
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(on ? Color.black : Theme.textSecondary)
                        .frame(width: 26, height: 20)
                        .background {
                            if on {
                                Capsule().fill(Color(white: 0.92))
                                    .matchedGeometryEffect(id: "tab", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScale())
                .help(help(t))
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.fill))
    }
}

// MARK: - الحافظة

struct ClipboardTab: View {
    @ObservedObject var clipboard: ClipboardStore

    var body: some View {
        HStack(spacing: 8) {
            if clipboard.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 20, weight: .semibold))
                    Text("Copy something — it shows up here")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Theme.textTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let tiles = HStack(spacing: 8) {
                    ForEach(clipboard.items) { item in
                        ClipTile(item: item, clipboard: clipboard)
                            .transition(.asymmetric(insertion: .scale(scale: 0.7).combined(with: .opacity),
                                                    removal: .scale(scale: 0.6).combined(with: .opacity)))
                    }
                }
                .padding(Theme.Space.s)
                .animation(Motion.bounce, value: clipboard.items)
                if Snapshotter.active {
                    tiles.frame(maxWidth: .infinity, alignment: .leading).clipped()
                } else {
                    ScrollView(.horizontal, showsIndicators: false) { tiles }
                }
                IslandIconButton(symbol: "trash", size: 28, iconSize: 12, hoverFill: .red.opacity(0.7), help: "Clear history") {
                    withAnimation(Motion.micro) { clipboard.clear() }
                }
                .padding(.trailing, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .islandCard()
    }
}

struct ClipTile: View {
    let item: ClipItem
    @ObservedObject var clipboard: ClipboardStore
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : item.symbol)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(copied ? .green : Theme.textTertiary)
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? "Copied" : Self.age(item.date))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(copied ? .green : Theme.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            Group {
                if case .image(let img) = item.kind {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Text(item.preview)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(item.symbol == "link" ? Color.cyan.opacity(0.9) : Theme.textPrimary.opacity(0.88))
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .padding(8)
        .frame(width: 128, height: 86)
        .background(shape.fill(.white.opacity(hovering ? 0.12 : 0.06)))
        .overlay(shape.strokeBorder(copied ? Color.green.opacity(0.6) : .white.opacity(hovering ? 0.18 : 0.06), lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { withAnimation(Motion.micro) { clipboard.remove(item) } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(PressScale())
                .offset(x: 4, y: -4)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .scaleEffect(hovering ? 1.03 : 1)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture {
            clipboard.copy(item)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        }
        .animation(Motion.micro, value: hovering)
        .animation(Motion.micro, value: copied)
        .help("Click to copy again")
    }

    static func age(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        if s < 60 { return "Just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        return d.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - الكاميرا (مراية)

/// كاميرا الماك كمراية — تشتغل بس وهي معروضة.
final class CameraMirror: ObservableObject {
    static let shared = CameraMirror()
    let session = AVCaptureSession()
    @Published private(set) var status: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    private let queue = DispatchQueue(label: "camera.mirror")
    private var configured = false
    private var users = 0

    func start() {
        users += 1
        status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    self.status = AVCaptureDevice.authorizationStatus(for: .video)
                    if ok, self.users > 0 { self.run() }
                }
            }
        case .authorized: run()
        default: break
        }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func run() {
        queue.async {
            if !self.configured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .high
                if let dev = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: dev),
                   self.session.canAddInput(input) {
                    self.session.addInput(input)
                }
                self.session.commitConfiguration()
                self.configured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    static func openSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(u)
        }
    }
}

private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        if let c = layer.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer = layer
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        // الاتصال يتكوّن بعد ما تبدأ الجلسة — نتأكد إنه مقلوب مثل المراية
        if let c = (v.layer as? AVCaptureVideoPreviewLayer)?.connection, c.isVideoMirroringSupported, !c.isVideoMirrored {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
    }
}

struct CameraTab: View {
    @ObservedObject var camera = CameraMirror.shared
    @State private var appeared = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        ZStack {
            shape.fill(Color(white: 0.08))
            if Snapshotter.active {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.white.opacity(0.35))
            } else if camera.status == .authorized {
                CameraPreview(session: camera.session)
                    .opacity(appeared ? 1 : 0)
                    .animation(.easeOut(duration: 0.35).delay(0.25), value: appeared)
            } else if camera.status == .notDetermined {
                ProgressView().controlSize(.small)
            } else {
                Button { CameraMirror.openSettings() } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "video.slash.fill").font(.system(size: 18, weight: .semibold))
                        Text("Allow camera in Settings").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(PressScale())
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
        .onAppear {
            appeared = true
            if !Snapshotter.active { camera.start() }
        }
        .onDisappear { if !Snapshotter.active { camera.stop() } }
    }
}

// MARK: - الاختصارات السريعة

struct QuickToggleButton: View {
    let symbol: String
    let on: Bool
    let tint: Color
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? Color.white : (hovering ? Theme.textPrimary : Theme.textSecondary))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: on)
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(hovering ? Theme.fillHover : Theme.fill)))
                .overlay(Circle().strokeBorder(.white.opacity(on ? 0.25 : 0.07), lineWidth: 0.5))
                .shadow(color: on ? tint.opacity(0.5) : .clear, radius: 5)
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
        .animation(Motion.micro, value: on)
        .help(help)
    }
}

struct QuickTogglesRow: View {
    @ObservedObject var toggles: QuickToggles

    var body: some View {
        HStack(spacing: 6) {
            QuickToggleButton(symbol: "cup.and.heat.waves.fill", on: toggles.keepAwake, tint: .orange,
                              help: toggles.keepAwake ? "Keep Awake: on" : "Keep Awake") { toggles.toggleKeepAwake() }
            QuickToggleButton(symbol: "circle.lefthalf.filled", on: toggles.darkMode, tint: .indigo,
                              help: "Dark Mode") { toggles.toggleDarkMode() }
            QuickToggleButton(symbol: "sun.horizon.fill", on: toggles.nightShift, tint: Color(red: 1, green: 0.62, blue: 0.2),
                              help: "Night Shift") { toggles.toggleNightShift() }
            QuickToggleButton(symbol: "lock.fill", on: false, tint: .gray, help: "Lock Screen") { toggles.lockScreen() }
        }
    }
}

// MARK: - الطقس

struct WeatherBadge: View {
    @ObservedObject var weather: WeatherStore

    var body: some View {
        if let t = weather.temperature {
            HStack(spacing: 3) {
                Image(systemName: weather.symbol)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 10.5))
                Text("\(t)°")
                    .font(.islandDigits(11))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText(value: Double(t)))
            }
            .frame(height: 22)
            .padding(.horizontal, 4)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .help("Current weather")
        }
    }
}
