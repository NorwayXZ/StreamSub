import AppKit
import SwiftUI

struct UpdatesView: View {
    @ObservedObject var coordinator: StreamSubCoordinator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // App Identity & Update Action Card
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(red: 0.09, green: 0.14, blue: 0.24))
                                .frame(width: 64, height: 64)
                            Image(systemName: "captions.bubble.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(Color(red: 0.35, green: 0.72, blue: 1.0))
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("StreamSub")
                                    .font(.system(size: 20, weight: .bold))
                                Text("v\(AppUpdater.currentVersion)")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                            Text("macOS 游戏直播实时翻译悬浮字幕 · 本地 0.5 秒极速 + 云端精翻")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        primaryUpdateActionButton
                    }

                    Divider()

                    updateStatusDetailView
                }
                .padding(18)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                // Update Settings & GitHub Links
                VStack(alignment: .leading, spacing: 14) {
                    Label("更新来源与项目页面", systemImage: "link")
                        .font(.system(size: 14, weight: .semibold))

                    Toggle("启动软件时自动检查 GitHub 新版本", isOn: $coordinator.config.autoCheckUpdates)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("GitHub 更新仓库（格式：用户名/仓库名）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("NorwayXZ/StreamSub", text: $coordinator.config.githubRepo)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 320)
                    }

                    HStack(spacing: 10) {
                        Button {
                            openURL("https://github.com/\(coordinator.config.githubRepo)")
                        } label: {
                            Label("打开 GitHub 仓库", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            openURL("https://github.com/\(coordinator.config.githubRepo)/releases")
                        } label: {
                            Label("查看所有发行版本", systemImage: "shippingbox")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            let parts = coordinator.config.githubRepo.split(separator: "/")
                            if parts.count == 2 {
                                openURL("https://\(parts[0].lowercased()).github.io/\(parts[1])/")
                            }
                        } label: {
                            Label("打开 APP 介绍页", systemImage: "globe")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(18)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private var primaryUpdateActionButton: some View {
        switch coordinator.updater.status {
        case .checking:
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在检查...")
                }
            }
            .buttonStyle(.bordered)
            .disabled(true)

        case .updateAvailable(let release):
            Button {
                Task { await coordinator.updater.downloadAndInstall(release) }
            } label: {
                Label("立即更新到 v\(release.version)", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.large)

        case .downloading(let progress):
            VStack(alignment: .trailing, spacing: 4) {
                ProgressView(value: progress)
                    .frame(width: 140)
                Text("正在下载更新 \(Int(progress * 100))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

        case .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在替换并重启...")
                    .font(.system(size: 12.5, weight: .medium))
            }

        default:
            Button {
                Task { await coordinator.checkForUpdates() }
            } label: {
                Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    @ViewBuilder
    private var updateStatusDetailView: some View {
        switch coordinator.updater.status {
        case .idle:
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("点击「检查更新」按钮，会自动查询 GitHub Releases 并在应用内一键下载升级。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在连接 GitHub 查询最新版本...")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

        case .upToDate(let current, let checkedAt):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Text("当前已是最新版本 (v\(current))")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text("检查时间：\(Self.timeFormatter.string(from: checkedAt))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

        case .updateAvailable(let release):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.orange)
                    Text("发现新版本：\(release.name)")
                        .font(.system(size: 13.5, weight: .bold))
                    Spacer()
                    Button("前往 GitHub 查看") {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                }

                Text(release.notes)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                Text("正在从 GitHub 下载最新版安装包（\(Int(progress * 100))%）...")
                    .font(.system(size: 12.5, weight: .medium))
                ProgressView(value: progress)
            }

        case .installing:
            Text("下载完成，正在解压并自动重启到新版本...")
                .font(.system(size: 12.5, weight: .medium))

        case .error(let msg):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(msg)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.red)
            }
        }
    }

    private func openURL(_ raw: String) {
        if let url = URL(string: raw) {
            NSWorkspace.shared.open(url)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
