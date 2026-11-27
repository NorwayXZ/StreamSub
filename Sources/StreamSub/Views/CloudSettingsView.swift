import AppKit
import SwiftUI

struct CloudSettingsView: View {
    @ObservedObject var coordinator: StreamSubCoordinator
    @State private var showAPIKey = false
    @State private var showSTTKey = false
    @State private var showModelPicker = false
    @State private var modelSearchText = ""

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 4 Engine cards in a clean 2x2 grid
                VStack(alignment: .leading, spacing: 10) {
                    Text("选择翻译引擎（可随时一键切换本地极速或云端精翻）")
                        .font(.system(size: 14, weight: .semibold))

                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(CloudProvider.allCases) { provider in
                            providerCard(provider)
                        }
                    }
                }

                // Engine-specific configuration card
                if coordinator.config.provider == .localApple {
                    localAppleCard
                } else {
                    cloudCredentialsCard
                }

                // Language & Gaming Context Card
                VStack(alignment: .leading, spacing: 14) {
                    Label(
                        coordinator.config.provider == .localApple ? "语言设置" : "语言与游戏场景优化",
                        systemImage: coordinator.config.provider == .localApple ? "globe" : "gamecontroller.fill"
                    )
                    .font(.system(size: 14, weight: .semibold))

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("主播说的语言")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $coordinator.config.sourceLanguage) {
                                ForEach(SourceLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("翻译成")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $coordinator.config.targetLanguage) {
                                ForEach(TargetLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .labelsHidden()
                        }

                        if coordinator.config.provider.requiresAPIKey {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("游戏类型（懂黑话）")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Picker("", selection: $coordinator.config.gamePreset) {
                                    ForEach(GamePreset.allCases) { preset in
                                        Text(preset.displayName).tag(preset)
                                    }
                                }
                                .labelsHidden()
                            }
                        }
                    }

                    if coordinator.config.provider.requiresAPIKey {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("自定义游戏专有名词 / 主播常用词（可选，逗号隔开）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextField("例如：Jett=捷风, AWP=大狙, Roshan=肉山", text: $coordinator.config.customGlossary)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    if needsChunkTuning {
                        Divider()
                        HStack(spacing: 24) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("最长分段间隔")
                                        .font(.system(size: 12, weight: .medium))
                                    Spacer()
                                    Text(String(format: "%.1f 秒", coordinator.config.maxChunkSeconds))
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: $coordinator.config.maxChunkSeconds, in: 2.0...6.0, step: 0.5)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("人声触发门槛")
                                        .font(.system(size: 12, weight: .medium))
                                    Spacer()
                                    Text(String(format: "%.3f", coordinator.config.vadSensitivity))
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: $coordinator.config.vadSensitivity, in: 0.002...0.035, step: 0.001)
                            }
                        }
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

    private var needsChunkTuning: Bool {
        switch coordinator.config.provider {
        case .geminiAudio:
            return coordinator.config.geminiTransportMode == .restSegmented
        case .deepSeek:
            return coordinator.config.deepSeekSTTMode == .deepSeekASR
        case .openAICompatible:
            return coordinator.config.transcriptionBackend == .cloudWhisper
        case .localApple, .sonioxRealtime, .stepFunRealtime, .alibabaLiveTranslate, .zhipuGLMRealtime, .tencentRealtime, .openAIRealtime:
            return false
        }
    }

    // MARK: - Local Apple On-Device Card

    private var localAppleCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("苹果本地极速引擎（免 API Key · 0 元）", systemImage: "bolt.shield.fill")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    Task { await coordinator.prepareLocalLanguagePack() }
                } label: {
                    if coordinator.appleTranslationBridge.packStatus == .preparing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("准备中...")
                        }
                    } else {
                        Label(
                            coordinator.appleTranslationBridge.packStatus == .installed ? "已就绪 · 重新验证" : "下载 / 准备本地语言包",
                            systemImage: "arrow.down.circle"
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(coordinator.appleTranslationBridge.packStatus == .installed ? .green : .accentColor)
                .controlSize(.small)
                .disabled(coordinator.appleTranslationBridge.packStatus == .preparing)
            }

            HStack(spacing: 10) {
                Image(systemName: packStatusIcon)
                    .font(.system(size: 16))
                    .foregroundStyle(packStatusColor)
                Text(coordinator.appleTranslationBridge.packStatus.label)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(packStatusColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            Text("原理：主播一开口，Mac 本地流式语音识别立刻逐词出原文，同时交给 Apple Silicon 芯片上的本地翻译引擎在 ~0.05 秒内实时刷新中文。首次使用如果系统提示下载翻译语言包（约 100MB），点「下载」即可，之后完全离线秒出字幕。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var packStatusIcon: String {
        switch coordinator.appleTranslationBridge.packStatus {
        case .installed: return "checkmark.seal.fill"
        case .downloadable, .unknown: return "arrow.down.doc.fill"
        case .preparing: return "clock.arrow.circlepath"
        case .unsupported, .error: return "exclamationmark.triangle.fill"
        }
    }

    private var packStatusColor: Color {
        switch coordinator.appleTranslationBridge.packStatus {
        case .installed: return .green
        case .downloadable, .unknown, .preparing: return .accentColor
        case .unsupported, .error: return .orange
        }
    }

    // MARK: - Cloud Credentials Card

    private var cloudCredentialsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("\(coordinator.config.provider.displayName) · 独立密钥与地址配置", systemImage: "key.fill")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    Task { await coordinator.testCloudConnection() }
                } label: {
                    if coordinator.isTestingConnection {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("测试中...")
                        }
                    } else {
                        Label("测试连接", systemImage: "bolt.horizontal.circle")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(coordinator.isTestingConnection)
            }

            if let msg = coordinator.connectionTestMessage, let ok = coordinator.connectionTestSucceeded {
                HStack(spacing: 8) {
                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(ok ? .green : .red)
                    Text(msg)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (ok ? Color.green : Color.red).opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }

            // Credentials input (Tencent uses AppID + SecretId + SecretKey; others use API Key)
            if coordinator.config.provider == .tencentRealtime {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("AppID（腾讯云账号信息中的纯数字）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("例如：1301234567", text: $coordinator.config.appID)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("SecretId")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("例如：AKID...", text: $coordinator.config.secretID)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("SecretKey")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Group {
                            if showAPIKey {
                                TextField("填入你的腾讯云 SecretKey", text: $coordinator.config.apiKey)
                            } else {
                                SecureField("填入你的腾讯云 SecretKey", text: $coordinator.config.apiKey)
                            }
                        }
                        .textFieldStyle(.roundedBorder)

                        Button {
                            showAPIKey.toggle()
                        } label: {
                            Image(systemName: showAPIKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("API Key")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Group {
                            if showAPIKey {
                                TextField("填入你的 API Key（如 sk-... 或 AIza...）", text: $coordinator.config.apiKey)
                            } else {
                                SecureField("填入你的 API Key（如 sk-... 或 AIza...）", text: $coordinator.config.apiKey)
                            }
                        }
                        .textFieldStyle(.roundedBorder)

                        Button {
                            showAPIKey.toggle()
                        } label: {
                            Image(systemName: showAPIKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                }
            }

            // Base URL + Model
            HStack(spacing: 14) {
                if coordinator.config.provider != .tencentRealtime {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("接口地址 Base URL（留空使用官方默认）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField(coordinator.config.provider.defaultBaseURL, text: $coordinator.config.baseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(coordinator.config.provider == .tencentRealtime ? "翻译模型（留空默认 hunyuan-translation-lite）" : "模型名称（留空使用默认）")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        TextField(coordinator.config.provider.defaultModel, text: $coordinator.config.model)
                            .textFieldStyle(.roundedBorder)

                        Button {
                            Task {
                                let ok = await coordinator.fetchModelsForCurrentProvider()
                                if ok {
                                    modelSearchText = ""
                                    showModelPicker = true
                                }
                            }
                        } label: {
                            if coordinator.isFetchingModels {
                                HStack(spacing: 4) {
                                    ProgressView().controlSize(.small)
                                    Text("获取中")
                                }
                            } else {
                                Label("获取模型", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(coordinator.isFetchingModels)
                        .help("用当前 API Key 在线拉取该平台所有可用模型")

                        Button {
                            modelSearchText = ""
                            showModelPicker.toggle()
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .help("打开模型列表直接点选")
                        .popover(isPresented: $showModelPicker, arrowEdge: .bottom) {
                            modelPickerPopover
                        }
                    }

                    if let fetchErr = coordinator.modelFetchError {
                        Text("获取模型失败：\(fetchErr)")
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
            }

            // Soniox hint & key link
            if coordinator.config.provider == .sonioxRealtime {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.blue)
                    Text("Soniox 原生支持 60+ 语种全自动识别与 0.5～1 秒实时字幕（约 1.2 元/小时），接口地址和模型留空即可。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去获取 Soniox Key") {
                        if let url = URL(string: "https://console.soniox.com") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            }

            // StepFun hint & console link
            if coordinator.config.provider == .stepFunRealtime {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.fill")
                        .foregroundStyle(.blue)
                    Text("国内直连免代理，留空默认使用最新旗舰 stepaudio-3-realtime（实测响应不到 0.5 秒，仅出文字更省钱）。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去获取阶跃 Key") {
                        if let url = URL(string: "https://platform.stepfun.com") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            }

            // Alibaba DashScope LiveTranslate hint & console link
            if coordinator.config.provider == .alibabaLiveTranslate {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.circle.fill")
                        .foregroundStyle(.orange)
                    Text("阿里云百炼通义同传：留空默认最新旗舰 qwen3.8-livetranslate-flash-realtime（免代理、边说边译、仅出文字更省钱）。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去阿里云百炼拿 Key") {
                        if let url = URL(string: "https://bailian.console.aliyun.com") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            }

            // Zhipu GLM Realtime hint & console link
            if coordinator.config.provider == .zhipuGLMRealtime {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.blue)
                    Text("智谱 GLM-Realtime 国内直连免代理，延迟约 1 秒；留空默认 glm-realtime-flash。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去智谱开放平台拿 Key") {
                        if let url = URL(string: "https://open.bigmodel.cn/usercenter/apikeys") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            }

            // Tencent Cloud hint & console link
            if coordinator.config.provider == .tencentRealtime {
                HStack(spacing: 8) {
                    Image(systemName: "cloud.bolt.fill")
                        .foregroundStyle(.blue)
                    Text("需先在腾讯云开通「语音识别 / 实时语音翻译」，自动内置官方 HMAC-SHA1 鉴权；看非英语直播时记得选对应主播语种。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去腾讯云拿密钥") {
                        if let url = URL(string: "https://console.cloud.tencent.com/cam/capi") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            }

            // DeepSeek STT mode selector
            if coordinator.config.provider == .deepSeek {
                VStack(alignment: .leading, spacing: 6) {
                    Text("DeepSeek 听写模式（只需填一个 DeepSeek Key）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $coordinator.config.deepSeekSTTMode) {
                        ForEach(DeepSeekSTTMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if coordinator.config.deepSeekSTTMode == .appleStreaming {
                        Text("苹果本地免费实时听写 + DeepSeek 流式精翻：延迟约 1.5～2.5 秒，中文游戏翻译极地道，国内直连免代理。看西班牙语/意/德语时在下方选对应语种即可。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("纯 DeepSeek 听写（/v1/tools/asr）+ deepseek-chat 流式翻译：自动识别 22 国语种（西/意/德/法/英/日/韩等），无需选语种，延迟约 3～5 秒。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Gemini Live vs Segmented transport selector
            if coordinator.config.provider == .geminiAudio {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Gemini 实时模式")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $coordinator.config.geminiTransportMode) {
                        ForEach(GeminiTransportMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if coordinator.config.geminiTransportMode == .liveWebSocket {
                        Text("模型名称留空即可：连接时会自动查询你的 Google Key，挑出最快的 Gemini Live 实时语音模型（约 1 秒延迟）。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Suggested or live-fetched model quick-pick chips
            let liveFetched = coordinator.currentFetchedModels()
            let quickModels = !liveFetched.isEmpty
                ? Array(liveFetched.prefix(6))
                : coordinator.config.provider.suggestedModels
            if !quickModels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(!liveFetched.isEmpty ? "已获取 (\(liveFetched.count))：" : "常用模型：")
                            .font(.system(size: 11.5))
                            .foregroundStyle(!liveFetched.isEmpty ? .green : .secondary)
                        Button("使用默认") {
                            coordinator.config.model = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        ForEach(quickModels, id: \.self) { m in
                            Button(m) {
                                coordinator.config.model = m
                            }
                            .buttonStyle(.bordered)
                            .tint(coordinator.config.model == m ? .accentColor : nil)
                            .controlSize(.mini)
                        }
                    }
                }
            }

            // Extra STT settings for OpenAI-compatible split mode
            if coordinator.config.provider == .openAICompatible {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("语音听写方式（先听出原文，再流式发给上面的云端模型翻译）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Picker("", selection: $coordinator.config.transcriptionBackend) {
                        ForEach(TranscriptionBackend.allCases) { backend in
                            Text(backend.displayName).tag(backend)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if coordinator.config.transcriptionBackend == .appleNative {
                        Text("已升级为「流式实时听写 + 云端流式吐字」，不用干等 3.5 秒，主播说完一句停顿 0.6 秒立刻流式翻出中文。建议搭配响应快的非思考模型延迟更低。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("听写模型 (Whisper)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                TextField("gpt-4o-mini-transcribe", text: $coordinator.config.transcriptionModel)
                                    .textFieldStyle(.roundedBorder)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("听写 Base URL（可选，如 Groq）")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                TextField("留空同主接口", text: $coordinator.config.transcriptionBaseURL)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }

                        HStack(spacing: 8) {
                            Group {
                                if showSTTKey {
                                    TextField("听写专用 API Key（可选，留空同主 Key）", text: $coordinator.config.transcriptionAPIKey)
                                } else {
                                    SecureField("听写专用 API Key（可选，留空同主 Key）", text: $coordinator.config.transcriptionAPIKey)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            Button {
                                showSTTKey.toggle()
                            } label: {
                                Image(systemName: showSTTKey ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var modelPickerPopover: some View {
        let fetched = coordinator.currentFetchedModels()
        let baseList = !fetched.isEmpty ? fetched : coordinator.config.provider.suggestedModels
        let query = modelSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty
            ? baseList
            : baseList.filter { $0.lowercased().contains(query) }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(!fetched.isEmpty ? "已获取 \(fetched.count) 个在线模型" : "推荐模型（点右侧可在线获取全部）")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button {
                    Task { _ = await coordinator.fetchModelsForCurrentProvider() }
                } label: {
                    if coordinator.isFetchingModels {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("刷新", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(coordinator.isFetchingModels)
            }

            if baseList.count > 5 {
                TextField("搜索模型名...", text: $modelSearchText)
                    .textFieldStyle(.roundedBorder)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Button {
                        coordinator.config.model = ""
                        showModelPicker = false
                    } label: {
                        HStack {
                            Text("留空（自动默认：\(coordinator.config.provider.defaultModel)）")
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            if coordinator.config.model.isEmpty {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            coordinator.config.model.isEmpty ? Color.accentColor.opacity(0.12) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Divider()

                    if filtered.isEmpty {
                        Text("没有匹配的模型")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(8)
                    } else {
                        ForEach(filtered, id: \.self) { m in
                            Button {
                                coordinator.config.model = m
                                showModelPicker = false
                            } label: {
                                HStack {
                                    Text(m)
                                        .font(.system(size: 12, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    if coordinator.config.model == m {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    coordinator.config.model == m ? Color.accentColor.opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(12)
        .frame(width: 340)
    }

    private func providerCard(_ provider: CloudProvider) -> some View {
        let selected = coordinator.config.provider == provider
        let isLocal = provider == .localApple
        let configured = provider.requiresAPIKey && coordinator.config.hasSavedKey(for: provider)
        return Button {
            coordinator.config.provider = provider
            coordinator.connectionTestMessage = nil
            coordinator.modelFetchError = nil
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(provider.displayName)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary)
                    if configured {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                            .help("已保存该平台的 API Key")
                    }
                    Spacer()
                    Text(provider.badge)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            selected
                                ? (isLocal ? Color.green : Color.accentColor)
                                : (isLocal ? Color.green.opacity(0.16) : Color.primary.opacity(0.08)),
                            in: Capsule()
                        )
                        .foregroundStyle(selected ? .white : (isLocal ? .green : .secondary))
                }

                Text(provider.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        selected
                            ? (isLocal ? Color.green.opacity(0.11) : Color.accentColor.opacity(0.11))
                            : Color(nsColor: .controlBackgroundColor)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected ? (isLocal ? Color.green : Color.accentColor) : Color.primary.opacity(0.09),
                        lineWidth: selected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
    }
}
