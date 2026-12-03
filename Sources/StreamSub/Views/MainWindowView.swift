import SwiftUI
import Translation

struct MainWindowView: View {
    @ObservedObject var coordinator: StreamSubCoordinator

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                topActionBar
                Divider()
                Group {
                    switch coordinator.selectedTab {
                    case .live:
                        LiveControlView(coordinator: coordinator)
                    case .cloud:
                        CloudSettingsView(coordinator: coordinator)
                    case .style:
                        SubtitleStyleView(coordinator: coordinator)
                    case .updates:
                        UpdatesView(coordinator: coordinator)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 860, minHeight: 580)
        .translationTask(coordinator.appleTranslationBridge.sessionConfig) { session in
            await coordinator.appleTranslationBridge.runSessionLoop(session)
        }
    }

    // MARK: - Left Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(red: 0.09, green: 0.14, blue: 0.24))
                        .frame(width: 34, height: 34)
                    Image(systemName: "captions.bubble.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(red: 0.35, green: 0.72, blue: 1.0))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("StreamSub")
                        .font(.system(size: 15, weight: .bold))
                    Text("云端直播实时字幕")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 16)

            // Navigation items
            VStack(spacing: 4) {
                ForEach(AppTab.allCases) { tab in
                    sidebarItem(tab)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // Bottom quick status + version card
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                    Text(coordinator.runState.label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("v\(AppUpdater.currentVersion)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Text(coordinator.config.provider.displayName)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(12)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(12)
        }
        .frame(width: 204)
        .background(.regularMaterial)
    }

    private func sidebarItem(_ tab: AppTab) -> some View {
        let isSelected = coordinator.selectedTab == tab
        return Button {
            coordinator.selectedTab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)

                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)

                Spacer()

                if tab == .updates, case .updateAvailable = coordinator.updater.status {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Top Action Bar (with always-visible Update Button)

    private var topActionBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(coordinator.selectedTab.title)
                    .font(.system(size: 16, weight: .bold))
                if let notice = coordinator.statusNotice {
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }

            Spacer()

            // Prominent Update Button directly in the App header
            headerUpdateButton

            // 1-click Hide / Show Original Text toggle
            if coordinator.config.showBilingual {
                Button {
                    coordinator.config.showBilingual = false
                } label: {
                    Label("隐藏原文", systemImage: "eye.slash")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("当前显示双语，点击隐藏外语原文（仅看译文）")
            } else {
                Button {
                    coordinator.config.showBilingual = true
                } label: {
                    Label("已隐藏原文", systemImage: "eye.slash.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.regular)
                .help("当前仅显示译文，点击恢复显示外语原文")
            }

            // Floating subtitle bar toggle
            Button {
                coordinator.toggleOverlay()
            } label: {
                Label(
                    coordinator.isOverlayVisible ? "隐藏悬浮字幕" : "打开悬浮字幕",
                    systemImage: coordinator.isOverlayVisible ? "rectangle.inset.filled.on.rectangle" : "captions.bubble"
                )
                .font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            // Start / Stop live translation
            Button {
                coordinator.toggleTranslation()
            } label: {
                Label(
                    coordinator.runState.isActive ? "停止翻译" : "开始实时翻译",
                    systemImage: coordinator.runState.isActive ? "stop.fill" : "play.fill"
                )
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(coordinator.runState.isActive ? .red : .accentColor)
            .controlSize(.regular)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    @ViewBuilder
    private var headerUpdateButton: some View {
        switch coordinator.updater.status {
        case .checking:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("检查更新中")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))

        case .updateAvailable(let release):
            Button {
                coordinator.selectedTab = .updates
            } label: {
                Label("发现新版本 v\(release.version)", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.regular)

        case .downloading(let progress):
            HStack(spacing: 6) {
                ProgressView(value: progress)
                    .frame(width: 54)
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 11.5, design: .monospaced))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))

        case .installing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在更新...")
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)

        default:
            Button {
                Task { await coordinator.checkForUpdates() }
            } label: {
                Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help("从 GitHub 检查是否有新版本")
        }
    }

    private var statusDotColor: Color {
        switch coordinator.runState {
        case .idle: return .secondary.opacity(0.55)
        case .connecting: return .orange
        case .running: return .green
        case .error: return .red
        }
    }
}
