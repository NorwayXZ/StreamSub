import SwiftUI

struct LiveControlView: View {
    @ObservedObject var coordinator: StreamSubCoordinator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Error banner if any
                if case .error(let msg) = coordinator.runState {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(msg)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                        Spacer()
                        Button("关闭") {
                            coordinator.runState = .idle
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.3), lineWidth: 1)
                    )
                }

                // Permission helper card
                if !coordinator.hasScreenPermission && coordinator.config.audioSourceMode != .microphone {
                    HStack(spacing: 12) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("需要开启「屏幕与系统录音」权限才能听电脑里的直播声音")
                                .font(.system(size: 13, weight: .semibold))
                            Text("勾选 StreamSub 后必须点右侧「重启软件」才生效；若原本已开却仍弹窗，先在系统设置里点减号删掉旧条目再重新添加。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("打开系统设置") {
                            coordinator.openScreenCaptureSettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)

                        Button("重启软件生效") {
                            coordinator.relaunchApp()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(14)
                    .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                    )
                }

                // Click-through lock reminder banner
                if coordinator.config.clickThroughLocked {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(Color.accentColor)
                        Text("悬浮字幕已锁定为「鼠标穿透」模式，点击会直接落到直播播放器上。")
                            .font(.system(size: 12.5))
                        Spacer()
                        Button("解锁并允许拖动") {
                            coordinator.config.clickThroughLocked = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                // Audio source & Live Meter card
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("声音来源", systemImage: "waveform")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button {
                            coordinator.showDemoSubtitles()
                        } label: {
                            Label("预览并定位悬浮字幕", systemImage: "hand.draw")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    // 3 source mode buttons
                    HStack(spacing: 10) {
                        ForEach(AudioSourceMode.allCases) { mode in
                            audioModeButton(mode)
                        }
                    }

                    // Specific app selector
                    if coordinator.config.audioSourceMode == .specificApp {
                        HStack(spacing: 10) {
                            Text("只听这个 App：")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $coordinator.config.selectedAppBundleID) {
                                if coordinator.runningApps.isEmpty {
                                    Text("暂无可选应用（请先打开浏览器并刷新）").tag("")
                                } else {
                                    ForEach(coordinator.runningApps) { app in
                                        Text(app.name).tag(app.bundleID)
                                    }
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 280)

                            Button {
                                Task { await coordinator.refreshRunningApps() }
                            } label: {
                                Label("刷新列表", systemImage: "arrow.clockwise")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    // Quick Language Switcher right on main screen
                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Image(systemName: "globe")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            Text("主播语言")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $coordinator.config.sourceLanguage) {
                                ForEach(SourceLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 230)
                        }

                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 6) {
                            Text("翻译成")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $coordinator.config.targetLanguage) {
                                ForEach(TargetLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 115)
                        }

                        Divider()
                            .frame(height: 16)

                        HStack(spacing: 6) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(coordinator.config.latencyMode == .ultraLow ? .orange : .secondary)
                            Text("响应")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $coordinator.config.latencyMode) {
                                ForEach(LatencyMode.allCases) { mode in
                                    Text(mode.shortName).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 112)
                        }
                        .help("极速低延迟：40ms 发包 + 主动抢跑切句，主播还没说完就先出前半句；均衡模式：等主播停顿再整句翻译。")

                        Spacer()
                    }

                    if coordinator.config.sourceLanguage == .auto && (
                        coordinator.config.provider == .localApple ||
                        (coordinator.config.provider == .deepSeek && coordinator.config.deepSeekSTTMode == .appleStreaming) ||
                        (coordinator.config.provider == .openAICompatible && coordinator.config.transcriptionBackend == .appleNative)
                    ) {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.orange)
                            Text("苹果自带听写默认按英语识别；看西班牙语/意/德语时请手动选对应语种，或切到 Soniox / Gemini / OpenAI 实时流实现免选全自动识别。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    // Real-time audio waveform meter
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("实时音量监听")
                                .font(.system(size: 12, weight: .medium))
                            Text(
                                coordinator.runState == .running
                                    ? (coordinator.isSpeechDetected ? "检测到人声，正在翻译" : "监听中（安静/背景音）")
                                    : "点击右上角「开始实时翻译」激活监听"
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(coordinator.isSpeechDetected ? .green : .secondary)
                        }
                        .frame(width: 175, alignment: .leading)

                        AudioLevelBarView(level: coordinator.audioLevel, active: coordinator.runState == .running)
                            .frame(height: 24)
                    }
                }
                .padding(16)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                // Live Transcript Feed
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("实时字幕记录", systemImage: "text.bubble")
                            .font(.system(size: 14, weight: .semibold))
                        Text("(\(coordinator.entries.count))")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if coordinator.config.showBilingual {
                            Button {
                                coordinator.config.showBilingual = false
                            } label: {
                                Label("隐藏原文", systemImage: "eye.slash")
                                    .font(.system(size: 11.5))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            Button {
                                coordinator.config.showBilingual = true
                            } label: {
                                Label("已隐藏原文", systemImage: "eye.slash.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.indigo)
                            .controlSize(.small)
                        }

                        Button {
                            coordinator.copyAllHistory()
                        } label: {
                            Label("复制全部", systemImage: "doc.on.doc")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(coordinator.entries.isEmpty)

                        Button {
                            coordinator.clearHistory()
                        } label: {
                            Label("清空", systemImage: "trash")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(coordinator.entries.isEmpty)
                    }

                    if coordinator.entries.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "captions.bubble")
                                .font(.system(size: 30))
                                .foregroundStyle(.secondary.opacity(0.55))
                            Text("3 步开始看国外游戏直播")
                                .font(.system(size: 14, weight: .semibold))
                            HStack(spacing: 18) {
                                quickStepBadge(
                                    num: "1",
                                    text: coordinator.config.provider == .localApple
                                        ? "已选纯本地极速（免 Key）"
                                        : "在「翻译引擎」选本地或填 Key"
                                )
                                quickStepBadge(num: "2", text: "把悬浮字幕拖到直播画面上")
                                quickStepBadge(num: "3", text: "点右上角「开始实时翻译」")
                            }
                            HStack(spacing: 10) {
                                if coordinator.config.provider != .localApple {
                                    Button("一键切到 0.5 秒纯本地极速模式") {
                                        coordinator.config.provider = .localApple
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.green)
                                    .controlSize(.small)
                                }
                                if coordinator.config.provider.requiresAPIKey && coordinator.config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Button("去填写云端 API Key") {
                                        coordinator.selectedTab = .cloud
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else {
                        ScrollViewReader { proxy in
                            let displayedEntries = coordinator.entries.filter {
                                coordinator.config.showBilingual
                                    ? (!$0.translatedText.isEmpty || !$0.originalText.isEmpty)
                                    : !$0.translatedText.isEmpty
                            }
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(displayedEntries) { item in
                                    transcriptRow(item)
                                        .id(item.id)
                                }
                            }
                            .onChange(of: displayedEntries.last?.id) { _, lastID in
                                if let lastID {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        proxy.scrollTo(lastID, anchor: .bottom)
                                    }
                                }
                            }
                        }
                        .frame(minHeight: 210)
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

    private func audioModeButton(_ mode: AudioSourceMode) -> some View {
        let selected = coordinator.config.audioSourceMode == mode
        return Button {
            coordinator.config.audioSourceMode = mode
            if mode == .specificApp {
                Task { await coordinator.refreshRunningApps() }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: mode.icon)
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                Text(mode.displayName)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1.2)
            )
        }
        .buttonStyle(.plain)
    }

    private func quickStepBadge(num: String, text: String) -> some View {
        HStack(spacing: 6) {
            Text(num)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func transcriptRow(_ item: SubtitleEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(Self.timeFormatter.string(from: item.timestamp))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                if !item.translatedText.isEmpty {
                    Text(item.translatedText)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
                if coordinator.config.showBilingual && !item.originalText.isEmpty {
                    Text(item.originalText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

struct AudioLevelBarView: View {
    let level: Float
    let active: Bool
    private let barCount = 26

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 3) {
                ForEach(0..<barCount, id: \.self) { index in
                    let threshold = Float(index + 1) / Float(barCount)
                    let lit = active && level >= threshold * 0.85
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(barColor(index: index, lit: lit))
                        .frame(maxWidth: .infinity)
                        .frame(height: barHeight(index: index, lit: lit, maxH: geo.size.height))
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .animation(.linear(duration: 0.06), value: level)
    }

    private func barColor(index: Int, lit: Bool) -> Color {
        guard lit else { return Color.primary.opacity(0.08) }
        if index > Int(Double(barCount) * 0.82) { return .red }
        if index > Int(Double(barCount) * 0.62) { return .orange }
        return .green
    }

    private func barHeight(index: Int, lit: Bool, maxH: CGFloat) -> CGFloat {
        if !lit { return max(5, maxH * 0.28) }
        let ratio = CGFloat(index + 4) / CGFloat(barCount + 4)
        return max(8, maxH * (0.45 + 0.55 * ratio))
    }
}
