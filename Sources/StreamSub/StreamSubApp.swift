import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onReopen: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in menu bar when user closes main window while watching streams
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopen?()
        }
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
                .onAppear {
                    coordinator.openMainWindowHandler = {
                        openWindow(id: "main")
                    }
                    appDelegate.onReopen = {
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
        }
        .defaultSize(width: 940, height: 640)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新...") {
                    coordinator.selectedTab = .updates
                    openWindow(id: "main")
                    coordinator.openMainWindow()
                    Task { await coordinator.checkForUpdates() }
                }
            }
        }

        MenuBarExtra("StreamSub", systemImage: coordinator.runState.isActive ? "captions.bubble.fill" : "captions.bubble") {
            Button(coordinator.runState.isActive ? "停止实时翻译" : "开始实时翻译") {
                coordinator.toggleTranslation()
            }

            Button(coordinator.isOverlayVisible ? "隐藏悬浮字幕" : "打开悬浮字幕") {
                coordinator.toggleOverlay()
            }

            if coordinator.config.clickThroughLocked {
                Button("解锁悬浮字幕（恢复拖动）") {
                    coordinator.config.clickThroughLocked = false
                }
            }

            Divider()

            Button("打开主界面") {
                openWindow(id: "main")
                coordinator.openMainWindow()
            }

            Button("检查更新 (v\(AppUpdater.currentVersion))") {
                coordinator.selectedTab = .updates
                openWindow(id: "main")
                coordinator.openMainWindow()
                Task { await coordinator.checkForUpdates() }
            }

            Divider()

            Button("退出 StreamSub") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}
