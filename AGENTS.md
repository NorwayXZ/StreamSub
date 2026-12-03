# StreamSub — AI 开发交接与项目地图（AGENTS.md）

> 给所有接手本项目的 AI 编程助手（Claude Code / Cursor / Codex / Antigravity / Gemini 等）的必读说明。

## 1. 项目概览

- **应用名称**：`StreamSub`（macOS 原生直播实时翻译悬浮字幕 App）
- **当前版本**：`v1.7.1`（Build `22`）
- **运行平台**：macOS 15.0+（Apple Silicon / Intel 均可，纯 SwiftPM 工程，**零第三方依赖**）
- **技术栈**：Swift 6 tools (`swiftLanguageMode(.v5)`)、SwiftUI、AppKit (`NSPanel`)、`ScreenCaptureKit`、`AVFoundation`、`Speech`、`Translation`、`CryptoKit`
- **GitHub 仓库**：`NorwayXZ/StreamSub`（内置「检查更新」直接拉取该仓库 GitHub Releases）
- **运行时用户配置文件**（**严禁提交到仓库**）：`~/Library/Application Support/StreamSub/config.json`（权限 `0600`，保存所有引擎 API Key 与用户外观设置）

---

## 2. 目录与文件地图（按修改目的速查）

### 🎨 想改界面、配色、排版、悬浮字幕样式 → 看 `Sources/StreamSub/Views/`

| 文件 | 负责内容 |
|---|---|
| `Sources/StreamSub/StreamSubApp.swift` | App 入口、主窗口关闭隐藏到顶部菜单栏 (`MainWindowCloseProxy`)、顶部 `MenuBarExtra` 菜单 |
| `Sources/StreamSub/Views/MainWindowView.swift` | 主窗口整体框架：左侧导航栏、顶部操作栏（检查更新 / 隐藏原文 / 悬浮字幕开关 / 开始停止翻译） |
| `Sources/StreamSub/Views/LiveControlView.swift` | 「实时翻译」主界面：声音来源选择、主播语言/目标语言/响应速度切换、实时音量条、历史字幕记录 |
| `Sources/StreamSub/Views/CloudSettingsView.swift` | 「翻译引擎」设置页：10 套引擎卡片、API Key/BaseURL/模型输入框、「获取模型」下拉搜索弹窗、「测试连接」、游戏黑话预设 |
| `Sources/StreamSub/Views/SubtitleStyleView.swift` | 「字幕外观」设置页：实时预览卡片、字号/透明度/圆角/配色/保留行数/安静自动隐藏/鼠标穿透锁定 |
| `Sources/StreamSub/Views/SubtitleOverlayWindow.swift` | **悬浮字幕条本体**：置顶无边框 `FloatingSubtitlePanel (NSPanel)`、拖动与缩放、悬停工具条、字幕排版渲染 |
| `Sources/StreamSub/Views/UpdatesView.swift` | 「更新与关于」页面：版本检测、Release Notes、App 内一键下载安装更新 |
| `scripts/generate_icon.swift` | 代码生成 App 图标 (`AppIcon.icns`)，想换图标直接改这里 |

### ⚙️ 想改配置字段、新增引擎、调延迟/音频采集 → 看 `Models/` 与 `Services/`

| 文件 | 负责内容 |
|---|---|
| `Sources/StreamSub/Models/SubtitleModels.swift` | 核心枚举与数据模型：`CloudProvider`（10 套引擎元数据）、`SourceLanguage`、`TargetLanguage`、`LatencyMode`、`GamePreset` 等 |
| `Sources/StreamSub/Models/AppConfig.swift` | 持久化配置 `AppConfig`（各引擎独立凭据 `providerCredentials` + 向后兼容解码 + 系统提示词构建） |
| `Sources/StreamSub/Services/StreamSubCoordinator.swift` | 全局 `@MainActor` 状态协调器：启动/停止翻译、悬浮窗自动弹出/关闭、引擎事件分发、音量节流、热重连 |
| `Sources/StreamSub/Services/SystemAudioCapture.swift` | 系统声音捕获（`ScreenCaptureKit` + `AVAudioEngine` 麦克风）、线性重采样、PCM16 转换 |
| `Sources/StreamSub/Services/ContinuousSpeechStream.swift` | 苹果本地流式听写（`SFSpeechAudioBufferRecognitionRequest` + 自动断句 + 轮转续期） |
| `Sources/StreamSub/Services/AppleTranslationBridge.swift` | 苹果离线 `Translation` 框架桥接（供纯本地极速模式使用） |
| `Sources/StreamSub/Services/SpeechSegmenter.swift` | 能量 VAD 分段与 16kHz WAV 编码（供 REST 分段模式使用） |
| `Sources/StreamSub/Services/TranslationEngine.swift` | 引擎协议 `CloudTranslationEngine`、`SubtitleTextSplitter`、`OpenAIRealtimeEngine`、`GeminiAudioEngine`、`LocalAppleTranslationEngine`、`OpenAICompatibleEngine`、`CloudConnectionTester` |
| `Sources/StreamSub/Services/SonioxRealtimeEngine.swift` | Soniox 实时语音翻译 WebSocket（默认 `stt-rt-v6`、自适应 `finalize` 抢跑结算） |
| `Sources/StreamSub/Services/DomesticRealtimeEngines.swift` | `StepFunRealtimeEngine`（阶跃星辰本地快速 VAD 抢跑切句）与 `AlibabaLiveTranslateEngine`（阿里云百炼 `qwen3.8-livetranslate-flash-realtime`） |
| `Sources/StreamSub/Services/ZhipuTencentEngines.swift` | `ZhipuGLMRealtimeEngine`（智谱 GLM 实时流）与 `TencentRealtimeEngine`（腾讯云混元同传 + 官方 HMAC-SHA1 签名） |
| `Sources/StreamSub/Services/GeminiLiveEngine.swift` | Google Gemini Multimodal Live API（`BidiGenerateContent`、模型自动发现、`thinkingBudget=0` + 高敏 VAD） |
| `Sources/StreamSub/Services/DeepSeekEngine.swift` | DeepSeek 引擎（苹果流式听写 + SSE / 纯 DeepSeek ASR + SSE） |
| `Sources/StreamSub/Services/ModelListFetcher.swift` | 「获取模型」联网查询各平台真实可用模型列表 |
| `Sources/StreamSub/Services/AppUpdater.swift` | GitHub Releases 检查更新（带 403 限流网页重定向兜底）+ 自动下载解压替换重启 |

### 📦 构建、发布与网页

| 文件 | 负责内容 |
|---|---|
| `Package.swift` | SwiftPM 包配置（macOS 15+，纯系统框架） |
| `scripts/build_app.sh` | 编译 Release、生成图标、写 `Info.plist`、自动使用本地 `Apple Development` 证书签名并打 `.zip` |
| `scripts/install_local.sh` | **一键编译 + 签名 + 安装到 `/Applications/StreamSub.app` + 自动重启**（改完代码测试用它最省事） |
| `docs/index.html` | GitHub Pages 展示与下载页 |
| `.github/workflows/release.yml` | 推送 `v*` tag 自动构建并发布 GitHub Release |

---

## 3. 常用命令（改完代码直接跑）

### 快速语法编译检查
```bash
swift build
```

### 一键编译、签名、安装到 `/Applications` 并重启
```bash
./scripts/install_local.sh 1.7.1 22
```
（不传参数时默认沿用当前 `Info.plist` 版本或 `1.7.0`）

### 仅打包不安装
```bash
./scripts/build_app.sh 1.7.1 22
# 产物：dist/StreamSub.app 与 dist/StreamSub-v1.7.1-macOS.zip
```

### 发布新版本到 GitHub Releases（让 App 内「检查更新」自动拉取）
```bash
git add -A
git commit -m "feat: 你的改动说明 (v1.7.1)"
git push origin main
gh release create v1.7.1 dist/StreamSub-v1.7.1-macOS.zip --title "StreamSub v1.7.1" --notes "更新说明"
```

---

## 4. 接手开发必看避坑清单（Critical Invariants）

1. **代码签名不能退回 ad-hoc (`--sign -`)**：
   - 本机已安装 `Apple Development` 证书，`scripts/build_app.sh` 会自动识别并用它签名。
   - 使用稳定证书签名可确保每次重新编译安装后，macOS 的**屏幕与系统录音权限（TCC）**不会失效、不会反复弹窗。
2. **不要在启动时调用 `SCShareableContent` 列举应用**：
   - 应用列表已改用 `NSWorkspace.shared.runningApplications`，只在真正开始捕获系统音频时才调用 `SCShareableContent`，避免未操作就触发系统权限弹窗。
3. **主窗口关闭逻辑不要破坏**：
   - 点左上角红叉或 `Cmd+Q` 是隐藏到顶部菜单栏并移除 Dock 图标（`.accessory`），只有菜单栏里的「退出 StreamSub」才会设置 `AppDelegate.allowExplicitQuit = true` 并真正退出。
4. **本地翻译不要传 `source: nil`**：
   - macOS `TranslationSession.Configuration` 若传 `source: nil` 会弹出系统“无法自动检测语言”模态框，必须传入明确的非空 `Locale.Language`。
5. **配置向后兼容与密钥安全**：
   - `AppConfig` 新增字段时必须在 `init(from decoder:)` 中使用 `decodeIfPresent(... ) ?? default` 保证老配置文件不丢失已有 API Key。
   - **严禁**将 `~/Library/Application Support/StreamSub/config.json` 复制到仓库或打印其中的明文 API Key。
6. **新增 AI 翻译引擎的标准步骤**：
   1. 在 `Models/SubtitleModels.swift` 的 `CloudProvider` 添加枚举项及默认 URL / 默认模型 / 推荐模型。
   2. 在 `Services/` 实现遵循 `CloudTranslationEngine` 的引擎类（推荐 40ms PCM 切片发包，遵循 `config.latencyMode`）。
   3. 在 `StreamSubCoordinator.startTranslation()`、`CloudConnectionTester.test()`、`ModelListFetcher.fetchModels()` 和 `CloudSettingsView.swift` 接入。
