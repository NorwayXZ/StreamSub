import SwiftUI

struct CloudSettingsView: View {
    @ObservedObject var coordinator: StreamSubCoordinator
    @State private var showAPIKey = false
    @State private var showSTTKey = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Provider cards
                VStack(alignment: .leading, spacing: 10) {
                    Text("选择云端翻译引擎")
                        .font(.system(size: 14, weight: .semibold))

                    HStack(spacing: 12) {
                        ForEach(CloudProvider.allCases) { provider in
                            providerCard(provider)
                        }
                    }
                }

                // Credentials & Endpoint Card
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("接口与密钥配置", systemImage: "key.fill")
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

                    // API Key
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

                    // Base URL + Model
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("接口地址 Base URL（留空使用官方默认）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextField(coordinator.config.provider.defaultBaseURL, text: $coordinator.config.baseURL)
                                .textFieldStyle(.roundedBorder)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("模型名称（留空使用默认）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextField(coordinator.config.provider.defaultModel, text: $coordinator.config.model)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    // Suggested model quick-pick chips
                    HStack(spacing: 6) {
                        Text("常用模型：")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        ForEach(coordinator.config.provider.suggestedModels, id: \.self) { m in
                            Button(m) {
                                coordinator.config.model = m
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    // Extra STT settings for OpenAI-compatible split mode
                    if coordinator.config.provider == .openAICompatible {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("语音听写方式（先听出原文，再发给上面的云端模型翻译）")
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
                                Text("使用 Mac 系统自带语音识别把直播声音转成文字（免费、无需中转站支持 Whisper），再把文字发给你的云端模型实时翻译成中文。")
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

                // Language & Gaming Context Card
                VStack(alignment: .leading, spacing: 14) {
                    Label("语言与游戏场景优化", systemImage: "gamecontroller.fill")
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

                    VStack(alignment: .leading, spacing: 5) {
                        Text("自定义游戏专有名词 / 主播常用词（可选，逗号隔开）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("例如：Jett=捷风, AWP=大狙, Roshan=肉山", text: $coordinator.config.customGlossary)
                            .textFieldStyle(.roundedBorder)
                    }

                    if coordinator.config.provider != .openAIRealtime {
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

    private func providerCard(_ provider: CloudProvider) -> some View {
        let selected = coordinator.config.provider == provider
        return Button {
            coordinator.config.provider = provider
            coordinator.config.baseURL = ""
            coordinator.config.model = ""
            coordinator.connectionTestMessage = nil
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(provider.displayName)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(provider.badge)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            selected ? Color.accentColor : Color.primary.opacity(0.08),
                            in: Capsule()
                        )
                        .foregroundStyle(selected ? .white : .secondary)
                }

                Text(provider.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.11) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}
