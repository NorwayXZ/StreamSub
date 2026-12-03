import AppKit
import SwiftUI

/// Forwarding NSWindowDelegate proxy that intercepts the red Close button (✕) to hide into the menu bar
/// without breaking SwiftUI's internal window delegate or tearing down active translation sessions.
final class MainWindowCloseProxy: NSObject, NSWindowDelegate {
    weak var originalDelegate: NSWindowDelegate?
    var onHideToMenuBar: (() -> Void)?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        onHideToMenuBar?()
        return false
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
            return true
        }
        return super.responds(to: aSelector) || (originalDelegate?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let orig = originalDelegate, orig.responds(to: aSelector) {
            return orig
        }
        return super.forwardingTarget(for: aSelector)
    }
}

/// Captures the hosting NSWindow of MainWindowView so we can hide/restore it cleanly.
struct MainWindowAccessor: NSViewRepresentable {
    let onWindowAttached: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                onWindowAttached(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                onWindowAttached(window)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var allowExplicitQuit = false
    weak var mainWindow: NSWindow?
    private let closeProxy = MainWindowCloseProxy()
    var onReopen: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // Never block macOS system restart / shutdown
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { _ in
            Self.allowExplicitQuit = true
        }
    }

    func attachMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        mainWindow = window
        if window.delegate !== closeProxy {
            closeProxy.originalDelegate = window.delegate
            closeProxy.onHideToMenuBar = { [weak self] in
                self?.shrinkToMenuBar()
            }
            window.delegate = closeProxy
        }
    }

    func shrinkToMenuBar() {
        mainWindow?.orderOut(nil)
        // Remove app icon from Dock while staying alive in the top macOS menu bar
        NSApp.setActivationPolicy(.accessory)
    }

    func restoreMainWindow() {
        NSApp.setActivationPolicy(.regular)
        if let win = mainWindow {
            win.makeKeyAndOrderFront(nil)
        } else {
            onReopen?()
        }
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            self.mainWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func quitFromMenuBar() {
        Self.allowExplicitQuit = true
        NSApplication.shared.terminate(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.allowExplicitQuit {
            return .terminateNow
        }
        // Only quitting via the top menu bar truly terminates; Cmd+Q / close shrinks into menu bar
        shrinkToMenuBar()
        return .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        restoreMainWindow()
        return true
    }
}

@main
struct StreamSubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = StreamSubCoordinator()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("StreamSub — 直播实时翻译字幕", id: "main") {
            MainWindowView(coordinator: coordinator)
                .background(
                    MainWindowAccessor { window in
                        appDelegate.attachMainWindow(window)
                    }
                )
                .onAppear {
                    coordinator.openMainWindowHandler = {
                        appDelegate.restoreMainWindow()
                        if appDelegate.mainWindow == nil {
                            openWindow(id: "main")
                        }
                    }
                    appDelegate.onReopen = {
                        openWindow(id: "main")
                    }
                }
        }
        .defaultSize(width: 940, height: 640)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新...") {
                    coordinator.selectedTab = .updates
                    appDelegate.restoreMainWindow()
                    Task { await coordinator.checkForUpdates() }
                }
            }
            CommandGroup(replacing: .appTermination) {
                Button("隐藏到顶部菜单栏") {
                    appDelegate.shrinkToMenuBar()
                }
                .keyboardShortcut("q")
            }
        }

        MenuBarExtra("StreamSub", systemImage: coordinator.runState.isActive ? "captions.bubble.fill" : "captions.bubble") {
            Button(coordinator.runState.isActive ? "停止实时翻译" : "开始实时翻译") {
                coordinator.toggleTranslation()
            }

            Button(coordinator.isOverlayVisible ? "隐藏悬浮字幕" : "打开悬浮字幕") {
                coordinator.toggleOverlay()
            }

            Button(coordinator.config.showBilingual ? "隐藏原文（切换为仅看译文）" : "✓ 已隐藏原文（点击恢复双语）") {
                coordinator.config.showBilingual.toggle()
            }

            if coordinator.config.clickThroughLocked {
                Button("解锁悬浮字幕（恢复拖动）") {
                    coordinator.config.clickThroughLocked = false
                }
            }

            Divider()

            Button("打开主界面") {
                appDelegate.restoreMainWindow()
            }

            Button("检查更新 (v\(AppUpdater.currentVersion))") {
                coordinator.selectedTab = .updates
                appDelegate.restoreMainWindow()
                Task { await coordinator.checkForUpdates() }
            }

            Divider()

            Button("退出 StreamSub") {
                appDelegate.quitFromMenuBar()
            }
        }
    }
}
