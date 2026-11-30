import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - الرف (سحب الملفات)

/// يستقبل الملفات المسحوبة (نطفيه بوضع الصور لأنه ما يترسم فيه)
struct FileDrop: ViewModifier {
    let enabled: Bool
    let onFiles: ([URL]) -> Void
    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
                ShelfStore.loadURLs(from: providers, completion: onFiles)
                return true
            }
        } else {
            content
        }
    }
}

/// إطار منقّط "يمشي" وينبض بلطف — يبين إن المكان يستقبل ملفات.
struct MarchingBorder: View {
    var radius: CGFloat
    var color: Color = .white
    @State private var phase: CGFloat = 0
    @State private var breathe = false

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4], dashPhase: phase))
            .foregroundStyle(color.opacity(breathe ? 0.6 : 0.3))
            .onAppear {
                guard !Motion.reduced, !Snapshotter.active else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { phase = -10 }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathe = true }
            }
    }
}

/// وقت تسحب ملف فوق النوتش وهي مسكّرة
struct DropZone: View {
    let notchHeight: CGFloat
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: notchHeight)
            HStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .symbolEffect(.bounce, options: .repeating.speed(0.6), value: pulse)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Drop here")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Keep it on the shelf for later")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card - 4, style: .continuous).fill(.white.opacity(0.04)))
            .overlay(MarchingBorder(radius: Theme.Radius.card - 4))
            .padding(.horizontal, 14)
            .padding(.bottom, Theme.Space.m)
            .padding(.top, Theme.Space.xs)
        }
        .onAppear { pulse = true }
    }
}

/// صف ملفات الرف داخل الجزيرة المفتوحة
struct ShelfRow: View {
    static let height: CGFloat = 82
    @ObservedObject var shelf: ShelfStore
    let targeted: Bool

    var body: some View {
        HStack(spacing: 10) {
            if shelf.items.isEmpty {
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: "tray.and.arrow.down.fill")
                    Text("Drop files here")
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let tiles = HStack(spacing: 6) {
                    ForEach(shelf.items) { item in
                        ShelfTile(item: item, shelf: shelf)
                            // الملف "يطيح" بمكانه من فوق
                            .transition(.asymmetric(
                                insertion: .offset(y: -34).combined(with: .scale(scale: 1.25)).combined(with: .opacity),
                                removal: .scale(scale: 0.5).combined(with: .opacity)))
                    }
                }
                .padding(.horizontal, Theme.Space.s)
                .animation(Motion.bounce, value: shelf.items)
                if Snapshotter.active {
                    tiles.frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) { tiles }
                }
                // أزرار: AirDrop للكل + مسح الكل
                VStack(spacing: 6) {
                    IslandIconButton(symbol: "airplayaudio", size: 28, iconSize: 12, help: "AirDrop all") {
                        shelf.airDrop()
                    }
                    IslandIconButton(symbol: "trash", size: 28, iconSize: 12, hoverFill: .red.opacity(0.7), help: "Clear shelf") {
                        withAnimation(Motion.micro) { shelf.clear() }
                    }
                }
                .padding(.trailing, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .islandCard(tint: targeted ? .blue : nil)
        .overlay {
            if targeted {
                MarchingBorder(radius: Theme.Radius.card).transition(.opacity)
            }
        }
        .scaleEffect(targeted ? 1.012 : 1)
        .animation(Motion.micro, value: targeted)
    }
}

struct ShelfTile: View {
    let item: ShelfItem
    @ObservedObject var shelf: ShelfStore
    @State private var hovering = false

    var body: some View {
        let thumb = shelf.thumbnails[item.url]
        VStack(spacing: Theme.Space.xs) {
            Group {
                if let thumb {
                    // صورة مصغرة حقيقية (صور / PDF / فيديو)
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                        .transition(.opacity)
                } else {
                    Image(nsImage: shelf.icon(for: item)).resizable()
                }
            }
            .frame(width: 40, height: 38)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 2)
            .scaleEffect(hovering ? 1.08 : 1)
            .offset(y: hovering ? -1.5 : 0)

            Text(item.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textPrimary.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 66)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
            .fill(.white.opacity(hovering ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { withAnimation(Motion.micro) { shelf.remove(item) } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(PressScale())
                .offset(x: 2, y: -2)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Motion.micro, value: hovering)
        .animation(Motion.fade, value: thumb != nil)
        // اسحبه من الرف لأي مكان
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(item.url) }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(item.url) }
            Button("Show in Finder") { shelf.reveal(item) }
            Button("AirDrop") { shelf.airDrop([item.url]) }
            Divider()
            Button("Remove from Shelf") { shelf.remove(item) }
        }
        .help(item.name)
    }
}
