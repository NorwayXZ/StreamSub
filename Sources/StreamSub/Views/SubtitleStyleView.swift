import SwiftUI

struct SubtitleStyleView: View {
    @ObservedObject var coordinator: StreamSubCoordinator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Live interactive preview box
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("实时外观预览", systemImage: "eye")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button("在屏幕上预览悬浮字幕") {
                            coordinator.showDemoSubtitles()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    ZStack {
                        // Simulated dark game scene canvas
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.11, green: 0.14, blue: 0.19),
                                        Color(red: 0.17, green: 0.21, blue: 0.26),
                                        Color(red: 0.08, green: 0.10, blue: 0.13)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(height: 150)

                        // Preview subtitle card
                        VStack(spacing: 4) {
                            if coordinator.config.showBilingual {
                                Text("Watch the flank! He's rotating through mid right now!")
                                    .font(.system(size: coordinator.config.originalFontSize, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.76))
                                    .shadow(
                                        color: coordinator.config.textShadowEnabled ? .black.opacity(0.95) : .clear,
                                        radius: 2.5, x: 0, y: 1
                                    )
                            }
                            Text("小心绕后！他现在正从中路转点过来！")
                                .font(.system(size: coordinator.config.fontSize, weight: .bold))
                                .foregroundStyle(coordinator.config.textColorPreset.color)
                                .shadow(
                                    color: coordinator.config.textShadowEnabled ? .black.opacity(0.95) : .clear,
                                    radius: 3.5, x: 0, y: 1.5
                                )
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: coordinator.config.cornerRadius, style: .continuous)
                                .fill(Color.black.opacity(coordinator.config.backgroundOpacity))
                                .overlay(
                                    RoundedRectangle(cornerRadius: coordinator.config.cornerRadius, style: .continuous)
                                        .strokeBorder(
                                            Color.white.opacity(coordinator.config.backgroundOpacity > 0.08 ? 0.14 : 0.0),
                                            lineWidth: 1
                                        )
                                )
                        )
                        .padding(.horizontal, 24)
                    }
                }

                // Typography & Backdrop Settings
                VStack(alignment: .leading, spacing: 14) {
                    Label("文字与底板样式", systemImage: "textformat")
                        .font(.system(size: 14, weight: .semibold))

                    Toggle("显示中英双语（上方显示原文，下方显示中文）", isOn: $coordinator.config.showBilingual)
                    Toggle("文字外阴影（背景很亮时也能看清）", isOn: $coordinator.config.textShadowEnabled)

                    HStack(spacing: 24) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("中文字号")
                                    .font(.system(size: 12.5))
                                Spacer()
                                Text("\(Int(coordinator.config.fontSize)) pt")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $coordinator.config.fontSize, in: 16...42, step: 1)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("原文字号")
                                    .font(.system(size: 12.5))
                                Spacer()
                                Text("\(Int(coordinator.config.originalFontSize)) pt")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $coordinator.config.originalFontSize, in: 11...24, step: 1)
                                .disabled(!coordinator.config.showBilingual)
                        }
                    }

                    HStack(spacing: 24) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("底板透明度")
                                    .font(.system(size: 12.5))
                                Spacer()
                                Text("\(Int(coordinator.config.backgroundOpacity * 100))%")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $coordinator.config.backgroundOpacity, in: 0.0...0.95, step: 0.05)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("圆角大小")
                                    .font(.system(size: 12.5))
                                Spacer()
                                Text("\(Int(coordinator.config.cornerRadius)) px")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $coordinator.config.cornerRadius, in: 0...26, step: 2)
                        }
                    }

                    HStack(spacing: 16) {
                        Text("字幕文字颜色：")
                            .font(.system(size: 12.5))
                        ForEach(SubtitleTextColorPreset.allCases) { preset in
                            Button {
                                coordinator.config.textColorPreset = preset
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(preset.color)
                                        .frame(width: 12, height: 12)
                                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                                    Text(preset.displayName)
                                        .font(.system(size: 12))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    coordinator.config.textColorPreset == preset
                                        ? Color.accentColor.opacity(0.16)
                                        : Color.primary.opacity(0.05),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 24) {
                        Stepper(
                            "同时保留字幕条数：\(coordinator.config.maxVisibleLines) 条",
                            value: $coordinator.config.maxVisibleLines,
                            in: 1...4
                        )
                        .font(.system(size: 12.5))

                        HStack {
                            Text("安静自动隐藏：")
                                .font(.system(size: 12.5))
                            Picker("", selection: $coordinator.config.autoFadeSeconds) {
                                Text("不隐藏").tag(0.0)
                                Text("8 秒后").tag(8.0)
                                Text("14 秒后").tag(14.0)
                                Text("25 秒后").tag(25.0)
                            }
                            .labelsHidden()
                            .frame(width: 110)
                        }
                    }
                }
                .padding(16)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                // Position & Click-Through Card
                VStack(alignment: .leading, spacing: 12) {
                    Label("悬浮位置与防误触", systemImage: "macwindow.on.rectangle")
                        .font(.system(size: 14, weight: .semibold))

                    Toggle(isOn: $coordinator.config.clickThroughLocked) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("锁定字幕位置（开启鼠标点击穿透）")
                                .font(.system(size: 13, weight: .medium))
                            Text("开启后，鼠标点到字幕区域会直接点到下方的直播播放器（暂停、全屏不受影响）。想重新拖动时取消勾选即可。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            coordinator.resetOverlayPosition()
                        } label: {
                            Label("重置到屏幕下方居中", systemImage: "arrow.uturn.backward.circle")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            coordinator.toggleOverlay()
                        } label: {
                            Label(
                                coordinator.isOverlayVisible ? "隐藏悬浮字幕" : "显示悬浮字幕",
                                systemImage: coordinator.isOverlayVisible ? "eye.slash" : "eye"
                            )
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(16)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
            .padding(20)
        }
    }
}
