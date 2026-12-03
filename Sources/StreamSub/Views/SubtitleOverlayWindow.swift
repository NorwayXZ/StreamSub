import AppKit
import SwiftUI

/// Borderless always-on-top panel that floats above browsers & fullscreen videos.
final class FloatingSubtitlePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Ensures hover bar buttons on the non-activating floating panel respond on the very first click
/// even while another app (e.g. browser or game) is focused.
final class InteractiveOverlayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class SubtitleOverlayWindowController: NSObject, NSWindowDelegate {
    private weak var coordinator: StreamSubCoordinator?
    private var panel: FloatingSubtitlePanel?

    init(coordinator: StreamSubCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    func show(with config: AppConfig) {
        if let existing = panel {
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(existing.frame) }) {
                existing.setFrame(initialFrame(for: config), display: true)
            }
            applyConfig(config)
            existing.orderFrontRegardless()
            return
        }

        let frame = initialFrame(for: config)
        let panel = FloatingSubtitlePanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )

        // Floats above regular windows and fullscreen browser videos
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 340, height: 76)
        panel.maxSize = NSSize(width: 1800, height: 420)
        panel.delegate = self

        if let coordinator {
            let rootView = SubtitleOverlayContentView(
                coordinator: coordinator,
                onDragWindow: { [weak panel] delta in
                    guard let panel else { return }
                    var origin = panel.frame.origin
                    origin.x += delta.width
                    origin.y -= delta.height
                    panel.setFrameOrigin(origin)
                },
                onEndDrag: { [weak self, weak panel] in
                    guard let panel else { return }
                    self?.coordinator?.persistOverlayFrame(panel.frame)
                },
                onResizeBy: { [weak self, weak panel] deltaW, deltaH in
                    guard let panel else { return }
                    var rect = panel.frame
                    let newW = max(340, min(1800, rect.size.width + deltaW))
                    let newH = max(76, min(420, rect.size.height + deltaH))
                    let dy = newH - rect.size.height
                    rect.size.width = newW
                    rect.size.height = newH
                    rect.origin.y -= dy
                    panel.setFrame(rect, display: true)
                    self?.coordinator?.persistOverlayFrame(rect)
                }
            )
            let hosting = InteractiveOverlayHostingView(rootView: rootView)
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            panel.contentView = hosting
        }

        self.panel = panel
        applyConfig(config)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func applyConfig(_ config: AppConfig) {
        guard let panel else { return }
        panel.ignoresMouseEvents = config.clickThroughLocked
        panel.isMovableByWindowBackground = !config.clickThroughLocked
    }

    func resetToBottomCenter(config: AppConfig) {
        guard let panel else { return }
        let frame = defaultBottomCenterFrame(width: config.overlayWidth, height: config.overlayHeight)
        panel.setFrame(frame, display: true, animate: true)
        coordinator?.persistOverlayFrame(frame)
    }

    private func initialFrame(for config: AppConfig) -> NSRect {
        if let x = config.overlayX, let y = config.overlayY {
            let saved = NSRect(x: x, y: y, width: config.overlayWidth, height: config.overlayHeight)
            // Make sure saved frame intersects at least one visible screen
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(saved) }) {
                return saved
            }
        }
        return defaultBottomCenterFrame(width: config.overlayWidth, height: config.overlayHeight)
    }

    private func defaultBottomCenterFrame(width: Double, height: Double) -> NSRect {
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = min(width, screenFrame.width - 80)
        let h = height
        let x = screenFrame.midX - w / 2
        let y = screenFrame.minY + 64
        return NSRect(x: x, y: y, width: w, height: h)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel else { return }
        coordinator?.persistOverlayFrame(panel.frame)
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel else { return }
        coordinator?.persistOverlayFrame(panel.frame)
    }
}

struct SubtitleOverlayContentView: View {
    @ObservedObject var coordinator: StreamSubCoordinator
    let onDragWindow: (CGSize) -> Void
    let onEndDrag: () -> Void
    let onResizeBy: (CGFloat, CGFloat) -> Void

    @State private var isHovering = false
    @State private var lastResizeDrag: CGSize = .zero

    private var visibleEntries: [SubtitleEntry] {
        let filtered = coordinator.overlayEntries.filter { entry in
            if coordinator.config.showBilingual {
                return !entry.translatedText.isEmpty || !entry.originalText.isEmpty
            } else {
                return !entry.translatedText.isEmpty
            }
        }
        return Array(filtered.suffix(max(1, coordinator.config.maxVisibleLines)))
    }

    var body: some View {
        ZStack {
            // Translucent cinema subtitle backdrop
            RoundedRectangle(cornerRadius: coordinator.config.cornerRadius, style: .continuous)
                .fill(Color.black.opacity(coordinator.config.backgroundOpacity))
                .overlay(
                    RoundedRectangle(cornerRadius: coordinator.config.cornerRadius, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(isHovering ? 0.34 : (coordinator.config.backgroundOpacity > 0.08 ? 0.14 : 0.0)),
                            lineWidth: isHovering ? 1.5 : 1
                        )
                )

            // Subtitle lines
            VStack(spacing: 6) {
                if visibleEntries.isEmpty {
                    idlePlaceholder
                } else {
                    ForEach(visibleEntries) { entry in
                        VStack(spacing: 3) {
                            if coordinator.config.showBilingual && !entry.originalText.isEmpty {
                                Text(Self.displayTail(entry.originalText, maxChars: 110))
                                    .font(.system(size: coordinator.config.originalFontSize, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.76))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .shadow(
                                        color: coordinator.config.textShadowEnabled ? .black.opacity(0.95) : .clear,
                                        radius: 2.5, x: 0, y: 1
                                    )
                            }

                            if !entry.translatedText.isEmpty {
                                Text(Self.displayTail(entry.translatedText, maxChars: 68))
                                    .font(.system(size: coordinator.config.fontSize, weight: .bold))
                                    .foregroundStyle(coordinator.config.textColorPreset.color)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(3)
                                    .shadow(
                                        color: coordinator.config.textShadowEnabled ? .black.opacity(0.95) : .clear,
                                        radius: 3.5, x: 0, y: 1.5
                                    )
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Floating hover controls (completely hidden while watching)
            if isHovering && !coordinator.config.clickThroughLocked {
                VStack {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                                .font(.system(size: 10, weight: .semibold))
                            Text("按住任意处拖到直播画面")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.55), in: Capsule())

                        Spacer()

                        HStack(spacing: 4) {
                            overlayMiniButton(
                                title: coordinator.config.showBilingual ? "隐藏原文" : "已隐藏原文",
                                isActive: !coordinator.config.showBilingual,
                                help: coordinator.config.showBilingual ? "点击隐藏外语原文，只看译文" : "当前仅显示译文，点击恢复双语"
                            ) {
                                coordinator.config.showBilingual.toggle()
                            }

                            overlayIconButton(systemName: "textformat.size.smaller", help: "缩小字号") {
                                coordinator.config.fontSize = max(14, coordinator.config.fontSize - 2)
                            }

                            overlayIconButton(systemName: "textformat.size.larger", help: "放大字号") {
                                coordinator.config.fontSize = min(44, coordinator.config.fontSize + 2)
                            }

                            overlayIconButton(systemName: "lock.fill", help: "锁定位置（鼠标点击穿透到底层直播）") {
                                coordinator.config.clickThroughLocked = true
                            }

                            overlayIconButton(systemName: "xmark", help: "隐藏悬浮字幕") {
                                coordinator.hideOverlay()
                            }
                        }
                        .padding(3)
                        .background(Color.black.opacity(0.62), in: Capsule())
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 7)

                    Spacer()

                    // Bottom-right resize grip
                    HStack {
                        Spacer()
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.6))
                            .padding(6)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture()
                                    .onChanged { value in
                                        let dw = value.translation.width - lastResizeDrag.width
                                        let dh = value.translation.height - lastResizeDrag.height
                                        lastResizeDrag = value.translation
                                        onResizeBy(dw, dh)
                                    }
                                    .onEnded { _ in
                                        lastResizeDrag = .zero
                                    }
                            )
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: isHovering)
        .animation(.easeOut(duration: 0.06), value: visibleEntries.map(\.id))
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private static func displayTail(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let start = text.index(text.endIndex, offsetBy: -maxChars)
        return "…" + String(text[start...]).trimmingCharacters(in: .whitespaces)
    }

    @ViewBuilder
    private var idlePlaceholder: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(
                    coordinator.runState == .running
                        ? Color.green
                        : (coordinator.runState == .connecting ? Color.orange : Color.white.opacity(0.45))
                )
                .frame(width: 8, height: 8)
            Text(
                coordinator.runState == .running
                    ? "正在听直播声音，主播开口后自动出字幕..."
                    : (coordinator.runState == .connecting
                        ? "正在连接翻译引擎..."
                        : "悬浮字幕条 · 按住可拖到直播视频上方")
            )
            .font(.system(size: max(14, coordinator.config.fontSize * 0.68), weight: .medium))
            .foregroundStyle(.white.opacity(0.75))
            .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 1)
        }
    }

    private func overlayMiniButton(title: String, isActive: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    (isActive ? Color.accentColor.opacity(0.88) : Color.white.opacity(0.16)),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func overlayIconButton(systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 22, height: 20)
                .background(Color.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
