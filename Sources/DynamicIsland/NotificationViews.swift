import AppKit
import SwiftUI

// MARK: - الإشعارات

struct NotificationBanner: View {
    let item: IslandNotification
    let notchSize: CGSize
    /// عرض الجزيرة (حتى الصورة تدخل من جهة الكاميرا)
    let width: CGFloat
    let queued: Int
    let hovering: Bool
    @ObservedObject var vm: IslandViewModel

    @State private var appeared = false
    @State private var failures = 0
    @FocusState private var replyFocused: Bool

    private var replying: Bool { vm.replyingTo?.id == item.id }
    private var selecting: Bool { vm.selectingText?.id == item.id }
    @State private var showCopied = false

    var body: some View {
        ZStack {
            if selecting {
                selectView.transition(.opacity)
            } else {
                bannerView.transition(.opacity)
            }
        }
        .animation(Motion.activity, value: selecting)
        // علامة "Copied" لحظة
        .onChange(of: vm.copied) { _, _ in
            showCopied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { showCopied = false }
        }
    }

    // MARK: نسخ وتحديد (بالصف العلوي وقت الهوفر)

    private var copyTools: some View {
        HStack(spacing: 5) {
            if showCopied {
                Label("Copied", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.green)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else {
                MiniToolButton(symbol: "doc.on.doc", help: "Copy message") { vm.copyNotification() }
                MiniToolButton(symbol: "text.cursor", help: "Select part of the message") { vm.startSelecting() }
            }
        }
        .animation(Motion.micro, value: showCopied)
    }

    private var bannerView: some View {
        VStack(spacing: 0) {
            // الصف جنب النوتش: التطبيق يسار، والوقت/العدد يمين
            HStack(spacing: 6) {
                if let icon = item.appIcon {
                    Image(nsImage: icon).resizable().frame(width: 15, height: 15)
                }
                Text(item.appName)
                    .font(.islandCaption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: notchSize.width + 8)
                if queued > 0 {
                    Text("+\(queued)")
                        .font(.islandDigits(10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(item.accent))
                        .contentTransition(.numericText())
                        .transition(.scale.combined(with: .opacity))
                }
                ZStack(alignment: .trailing) {
                    Text("now")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .opacity((hovering || showCopied) && !replying ? 0 : 1)
                    // وقت الهوفر: نسخ الرسالة / تحديد جزء منها
                    if (hovering || showCopied) && !replying && !item.body.isEmpty {
                        copyTools.transition(.scale(scale: 0.7, anchor: .trailing).combined(with: .opacity))
                    }
                }
                .animation(Motion.micro, value: hovering)
            }
            .padding(.horizontal, Theme.Space.xl)
            .frame(height: notchSize.height)
            .modifier(Reveal(on: appeared, index: 0))

            HStack(alignment: .center, spacing: 13) {
                avatarStack
                texts
                hoverActions
            }
            .padding(.horizontal, Theme.Space.xl)
            .frame(maxHeight: .infinity)
            .padding(.bottom, replying ? 0 : 6)
            .contentShape(Rectangle())
            .onTapGesture { if !replying { vm.activateNotification() } }

            if replying {
                replyBar
                    .padding(.horizontal, Theme.Space.l)
                    .padding(.bottom, 14)
                    .modifier(Shake(trigger: failures))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.activity, value: replying)
        .background(alignment: .bottom) {
            // توهج خفيف بلون التطبيق
            Ellipse()
                .fill(item.accent.opacity(0.22))
                .frame(width: 260, height: 70)
                .blur(radius: 30)
                .offset(y: 30)
                .opacity(appeared ? 1 : 0)
                .animation(.easeOut(duration: 0.5).delay(0.15), value: appeared)
        }
        // خط رفيع يبين متى يختفي الإشعار (يوقف وقت الهوفر)
        .overlay(alignment: .bottom) {
            if !replying {
                CountdownLine(deadline: vm.notificationDeadline, tint: item.accent)
                    .padding(.horizontal, 44)
                    .padding(.bottom, 5)
                    .transition(.opacity)
            }
        }
        .onAppear { appeared = true }
        .onChange(of: vm.replyStatus) { _, s in if s == .failed { failures += 1 } }
        .animation(Motion.micro, value: queued)
    }

    // MARK: وضع التحديد: الرسالة كاملة، تسحب عليها وتنسخ اللي تريده

    private var selectView: some View {
        VStack(spacing: 0) {
            // الصف جنب النوتش
            HStack(spacing: 6) {
                if let icon = item.appIcon { Image(nsImage: icon).resizable().frame(width: 15, height: 15) }
                Text(item.appName).font(.islandCaption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer(minLength: notchSize.width + 8)
                if showCopied {
                    Label("Copied", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.green)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .padding(.horizontal, Theme.Space.xl)
            .frame(height: notchSize.height)
            .animation(Motion.micro, value: showCopied)

            // مين أرسل
            HStack(spacing: 10) {
                NotificationAvatar(item: item)
                    .scaleEffect(30 / 46)
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                    if !item.subtitle.isEmpty && item.isMessage {
                        Text(item.subtitle).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Space.xl)
            .frame(height: 46)

            // الرسالة كاملة — تنحدد بالسحب
            SelectableMessage(text: IslandViewModel.copyText(item), accent: NSColor(item.accent), vm: vm)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(item.accent.opacity(vm.hasTextSelection ? 0.5 : 0.14), lineWidth: 1))
                .padding(.horizontal, Theme.Space.xl)
                .animation(Motion.micro, value: vm.hasTextSelection)

            // الأزرار
            HStack(spacing: 8) {
                Text(vm.hasTextSelection ? "⌘C copies the selection" : "Drag over the text to pick a part")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.opacity)
                    .lineLimit(1)
                Spacer(minLength: 6)
                PillButton(symbol: "selection.pin.in.out", title: "Select All") { vm.selectAllText() }
                Button { vm.copySelection() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc.fill").font(.system(size: 10, weight: .bold))
                        Text(vm.hasTextSelection ? "Copy Selection" : "Copy All")
                            .font(.system(size: 11.5, weight: .bold))
                            .contentTransition(.opacity)
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background(Capsule().fill(item.accent))
                }
                .buttonStyle(PressScale())
                IslandIconButton(symbol: "xmark", size: 26, iconSize: 10, help: "Done (Esc)") { vm.endSelecting() }
            }
            .padding(.horizontal, Theme.Space.l)
            .frame(height: 50)
            .animation(Motion.micro, value: vm.hasTextSelection)
        }
    }

    // MARK: الصورة (مع كومة خفيفة لو فيه إشعارات تنتظر)

    private var avatarStack: some View {
        // الصورة تبدأ من مكان الكاميرا (فوق بالنص) وتطيح لمكانها
        let fromX = width / 2 - (Theme.Space.xl + 23)
        let fromY = -(notchSize.height / 2 + 30)
        return ZStack {
            if queued > 1 {
                Circle().fill(.white.opacity(0.08))
                    .frame(width: 46, height: 46)
                    .scaleEffect(0.8).offset(x: -13)
                    .transition(.scale.combined(with: .opacity))
            }
            if queued > 0 {
                Circle().fill(.white.opacity(0.16))
                    .frame(width: 46, height: 46)
                    .scaleEffect(0.9).offset(x: -7)
                    .transition(.scale.combined(with: .opacity))
            }
            NotificationAvatar(item: item)
        }
        .frame(width: 46, height: 46)
        .scaleEffect(appeared ? 1 : 0.15)
        .offset(x: appeared || Motion.reduced ? 0 : fromX, y: appeared || Motion.reduced ? 0 : fromY)
        .opacity(appeared ? 1 : 0)
        .animation(Motion.bounce.delay(0.06), value: appeared)
    }

    // MARK: النصوص (تدخل سطر سطر)

    private var texts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .modifier(Reveal(on: appeared, index: 1))
            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(.islandLabel)
                    .foregroundStyle(Theme.textPrimary.opacity(0.78))
                    .lineLimit(1)
                    .modifier(Reveal(on: appeared, index: 2))
            }
            Text(item.body)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textPrimary.opacity(0.72))
                .lineLimit(item.subtitle.isEmpty ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(Reveal(on: appeared, index: 3))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: وقت الهوفر: زر رد (للرسائل) + سهم يبين إن الضغط يفتح المحادثة

    private var hoverActions: some View {
        HStack(spacing: Theme.Space.s) {
            if item.isMessage && !replying {
                Button { vm.startReply() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrowshape.turn.up.left.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("Reply").font(.islandLabel)
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(item.accent))
                }
                .buttonStyle(PressScale())
            }
            if !replying {
                Image(systemName: "arrow.up.forward.app.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary.opacity(0.8))
            }
        }
        .opacity(hovering || replying ? 1 : 0)
        .scaleEffect(hovering || replying ? 1 : 0.6, anchor: .trailing)
        .animation(Motion.micro, value: hovering)
    }

    // MARK: خانة الرد + زر الإرسال (وحالة الإرسال)

    @ViewBuilder private var replyBar: some View {
        let empty = vm.replyText.trimmingCharacters(in: .whitespaces).isEmpty
        HStack(spacing: Theme.Space.s) {
            ZStack(alignment: .leading) {
                switch vm.replyStatus {
                case .sent:
                    Label("Sent", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.green)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                case .failed:
                    Label("Couldn’t send — tap to retry", systemImage: "exclamationmark.triangle.fill")
                        .font(.islandLabel)
                        .foregroundStyle(.orange)
                        .transition(.opacity)
                        .onTapGesture { vm.sendReply() }
                default:
                    TextField("", text: $vm.replyText, prompt: Text("Reply to \(item.title)…")
                        .foregroundStyle(Theme.textTertiary))
                        .textFieldStyle(.plain)
                        .font(.islandBody)
                        .foregroundStyle(Theme.textPrimary)
                        .tint(item.accent)   // مؤشر الكتابة بلون التطبيق
                        .focused($replyFocused)
                        .onSubmit { vm.sendReply() }
                        .onExitCommand { vm.cancelReply() }
                        .disabled(vm.replyStatus == .sending)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Capsule().fill(Theme.fill))
            .overlay(Capsule().strokeBorder(item.accent.opacity(replyFocused ? 0.65 : 0.15), lineWidth: 1))
            .animation(Motion.micro, value: replyFocused)

            Button { vm.sendReply() } label: {
                ZStack {
                    Circle().fill(vm.replyStatus == .sent ? Color.green : (empty ? Theme.track : item.accent))
                    if vm.replyStatus == .sending {
                        ProgressView().controlSize(.small).tint(.black)
                    } else {
                        Image(systemName: vm.replyStatus == .sent ? "checkmark" : "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(empty && vm.replyStatus != .sent ? Theme.textTertiary : .black)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 34, height: 34)
                .scaleEffect(vm.replyStatus == .sent ? 1.12 : 1)
            }
            .buttonStyle(PressScale())
            .disabled(empty || vm.replyStatus == .sending)
        }
        .animation(Motion.bounce, value: vm.replyStatus)
        .animation(Motion.micro, value: empty)
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { replyFocused = true } }
    }
}

/// خط العد التنازلي للإشعار: يقصر لين يختفي، ويرجع كامل وقت الهوفر.
struct CountdownLine: View {
    let deadline: Date?
    let tint: Color
    @State private var fraction: CGFloat = 1

    var body: some View {
        Capsule()
            .fill(tint.opacity(0.75))
            .frame(height: 2)
            .scaleEffect(x: fraction, y: 1, anchor: .leading)
            .opacity(deadline == nil ? 0.3 : 1)
            .onChange(of: deadline, initial: true) { _, d in
                guard !Snapshotter.active else { return }
                if let d {
                    withAnimation(.linear(duration: max(0.1, d.timeIntervalSinceNow))) { fraction = 0 }
                } else {
                    withAnimation(Motion.micro) { fraction = 1 }
                }
            }
    }
}

/// صورة الشخص (أو حروف اسمه) مع أيقونة التطبيق بالزاوية — أو أيقونة التطبيق لحالها.
struct NotificationAvatar: View {
    let item: IslandNotification

    private var personStyle: Bool { item.isMessage || item.avatar != nil }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let photo = item.avatar {
                    Image(nsImage: photo).resizable().aspectRatio(contentMode: .fill)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 1))
                } else if personStyle {
                    Circle()
                        .fill(LinearGradient(colors: Self.colors(for: item.title),
                                             startPoint: .top, endPoint: .bottom))
                        .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                        .overlay(
                            Text(item.initials)
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white))
                } else if let icon = item.appIcon {
                    Image(nsImage: icon).resizable()
                } else {
                    Circle().fill(Theme.fillHover)
                        .overlay(Image(systemName: "bell.fill").foregroundStyle(.white))
                }
            }
            .frame(width: 46, height: 46)
            .shadow(color: item.accent.opacity(0.45), radius: 8)

            if personStyle, let icon = item.appIcon {
                Image(nsImage: icon).resizable()
                    .frame(width: 19, height: 19)
                    .background(Circle().fill(.black).padding(-2))
                    .offset(x: 3, y: 3)
            }
        }
    }

    /// لون ثابت لكل اسم (مثل الآيفون)
    static func colors(for name: String) -> [Color] {
        let palette: [(Color, Color)] = [
            (Color(red: 0.98, green: 0.55, blue: 0.35), Color(red: 0.92, green: 0.33, blue: 0.29)),
            (Color(red: 0.45, green: 0.7, blue: 1.0), Color(red: 0.25, green: 0.45, blue: 0.95)),
            (Color(red: 0.55, green: 0.85, blue: 0.5), Color(red: 0.2, green: 0.65, blue: 0.4)),
            (Color(red: 0.8, green: 0.6, blue: 1.0), Color(red: 0.55, green: 0.35, blue: 0.9)),
            (Color(red: 1.0, green: 0.75, blue: 0.35), Color(red: 0.95, green: 0.55, blue: 0.15)),
            (Color(white: 0.62), Color(white: 0.42)),
        ]
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let p = palette[h % palette.count]
        return [p.0, p.1]
    }
}

/// زر صغير دائري بالصف العلوي (نسخ / تحديد)
struct MiniToolButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: 22, height: 20)
                .background(Capsule().fill(hovering ? Theme.fillHover : Theme.fill))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
        .help(help)
    }
}

/// نص الرسالة كامل بخانة تنحدد بالماوس (يدعم العربي من اليمين لليسار) — ⌘C / ⌘A يشتغلن
struct SelectableMessage: View {
    let text: String
    let accent: NSColor
    let vm: IslandViewModel

    var body: some View {
        if Snapshotter.active {
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(Theme.textPrimary.opacity(0.92))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            SelectableTextRep(text: text, accent: accent, vm: vm)
        }
    }
}

private struct SelectableTextRep: NSViewRepresentable {
    let text: String
    let accent: NSColor
    let vm: IslandViewModel

    func makeCoordinator() -> Coordinator { Coordinator(vm: vm) }

    func makeNSView(context: Context) -> NSScrollView {
        let tv = MessageTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isRichText = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.onEscape = { [weak vm] in vm?.endSelecting() }
        tv.insertionPointColor = accent
        tv.selectedTextAttributes = [.backgroundColor: accent.withAlphaComponent(0.45), .foregroundColor: NSColor.white]
        let para = NSMutableParagraphStyle()
        para.alignment = .natural
        para.baseWritingDirection = .natural
        para.lineSpacing = 2
        tv.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: IslandViewModel.messageFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.92),
            .paragraphStyle: para,
        ]))
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = tv
        vm.selectionView = tv
        // نخلي المؤشر بالخانة حتى ⌘A / ⌘C يشتغلن مباشرة
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ v: NSScrollView, context: Context) {}

    final class Coordinator: NSObject, NSTextViewDelegate {
        let vm: IslandViewModel
        init(vm: IslandViewModel) { self.vm = vm }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let has = tv.selectedRange().length > 0
            if has != vm.hasTextSelection { vm.hasTextSelection = has }
        }
    }
}

private final class MessageTextView: NSTextView {
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override var acceptsFirstResponder: Bool { true }
}
