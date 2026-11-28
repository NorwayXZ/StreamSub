# StreamSub — macOS 游戏直播实时翻译悬浮字幕（极速低延迟 · 本地 + 云端十引擎）

专为在 Mac 上看国外游戏直播、外语视频与会议打造的原生悬浮字幕 App。直接捕获电脑系统声音，免装虚拟声卡，支持 **苹果纯本地 0.5 秒极速翻译（免 Key 免费）** 与 **9 大云端实时语音翻译引擎** 一键切换。

🌐 **APP 介绍与下载页**：<https://norwayxz.github.io/StreamSub/>  
📦 **最新版下载**：[GitHub Releases](https://github.com/NorwayXZ/StreamSub/releases/latest)  
🤖 **AI 接手开发说明**：详见 [AGENTS.md](./AGENTS.md) 与 [CLAUDE.md](./CLAUDE.md)

## 核心特性（v1.7.0）

- **全链路极速低延迟（v1.7.0）**：40ms 音频极速发包、ScreenCaptureKit 零缓冲队列、阶跃星辰本地快速 VAD 抢跑切句、Soniox 自适应 `finalize` 抢跑结算、UI 零动画拖尾；主界面支持「⚡ 极速低延迟 / 均衡模式」一键切换。
- **悬浮字幕条自动联动（v1.6.3）**：开始实时翻译自动弹出并置顶，停止翻译自动关闭；支持任意拖动、拉伸、记住位置、一键鼠标穿透锁定、一键「隐藏原文 / 显示原文」。
- **内置「获取模型」实时选择器（v1.6.2）**：每个云端引擎支持用你的 Key 实时拉取账号真实可用模型并搜索点选。
- **十套引擎自由切换，独立保存密钥**：
  1. **苹果纯本地极速**：Mac 流式听写 + 苹果离线秒译（0.3～0.5 秒，0 元免 Key）。
  2. **Soniox 实时语音翻译**：`stt-rt-v6`，60+ 语种全自动识别（支持混说），边说边出中文。
  3. **阶跃星辰 StepAudio 3 Realtime**：国内直连免代理，极速抢跑切句，游戏黑话地道。
  4. **阿里云百炼通义同传**：`qwen3.8-livetranslate-flash-realtime` 专职实时语音同传，国内直连。
  5. **智谱 GLM 实时流**：`glm-realtime-flash` / `glm-realtime-air` 国内直连实时语音流。
  6. **腾讯云实时语音翻译**：内置官方 HMAC-SHA1 签名，搭载混元翻译引擎，国内直连极稳。
  7. **Google Gemini Live 实时语音流**：WebSocket 实时语音直连，自动匹配账号可用 Live 模型。
  8. **OpenAI 实时流（Realtime WebSocket）**：云端旗舰，自动续期不掉线。
  9. **DeepSeek 翻译**：国内直连，支持「苹果流式听写 + DeepSeek SSE」与「纯 DeepSeek ASR（22 语种自动识别）」。
  10. **OpenAI 兼容中转接口**：支持任意文本中转站（如 sub2api / Groq / OpenRouter），苹果流式听写 + SSE 流式吐字翻译。
- **顶部菜单栏常驻 + App 内一键检查更新**：关闭主窗口自动缩进顶部菜单栏，内置「检查更新」直接对接 GitHub Releases 一键下载替换重启。

## 项目目录结构

```text
StreamSub/
├── AGENTS.md                        # AI 编程助手交接指南（架构/改样式/避坑全地图）
├── CLAUDE.md                        # Claude Code 快速入口说明
├── Package.swift                    # SwiftPM 工程配置（macOS 15+，零第三方依赖）
├── README.md                        # 项目说明
├── Sources/StreamSub/
│   ├── StreamSubApp.swift           # App 入口与顶部菜单栏管理
│   ├── Models/
│   │   ├── AppConfig.swift          # 配置持久化与多引擎独立密钥存储
│   │   └── SubtitleModels.swift     # 引擎、语言、延迟档位、字幕数据结构
│   ├── Services/
│   │   ├── StreamSubCoordinator.swift    # 核心调度器
│   │   ├── SystemAudioCapture.swift      # ScreenCaptureKit / 麦克风音频采集
│   │   ├── ContinuousSpeechStream.swift  # 苹果本地连续流式语音识别
│   │   ├── AppleTranslationBridge.swift  # 苹果离线 Translation 桥接
│   │   ├── SpeechSegmenter.swift         # VAD 分段与 WAV 编码
│   │   ├── TranslationEngine.swift       # OpenAI / Gemini REST / 本地 / 兼容中转引擎
│   │   ├── SonioxRealtimeEngine.swift    # Soniox 实时语音翻译
│   │   ├── DomesticRealtimeEngines.swift # 阶跃星辰 + 阿里云百炼通义同传
│   │   ├── ZhipuTencentEngines.swift     # 智谱 GLM + 腾讯云实时翻译
│   │   ├── GeminiLiveEngine.swift        # Google Gemini Live WebSocket
│   │   ├── DeepSeekEngine.swift          # DeepSeek 翻译引擎
│   │   ├── ModelListFetcher.swift        # 各平台可用模型列表拉取
│   │   └── AppUpdater.swift              # GitHub Releases 自动更新
│   └── Views/
│       ├── MainWindowView.swift          # 主界面框架（侧边栏 + 顶部操作栏）
│       ├── LiveControlView.swift         # 实时翻译控制页
│       ├── CloudSettingsView.swift       # 翻译引擎与密钥配置页
│       ├── SubtitleStyleView.swift       # 字幕外观设置页
│       ├── SubtitleOverlayWindow.swift   # 悬浮置顶字幕条窗口
│       └── UpdatesView.swift             # 更新与关于页面
├── scripts/
│   ├── build_app.sh                 # 编译、生成图标、自动签名、打包 .zip
│   ├── install_local.sh             # 一键编译 + 签名 + 安装到 /Applications 并重启
│   └── generate_icon.swift          # App 图标生成脚本
├── docs/
│   └── index.html                   # GitHub Pages 宣传下载页
└── .github/workflows/
    └── release.yml                  # 推 tag 自动发布 GitHub Release
```

## 本地编译与一键安装

需要 **macOS 15.0+** 和 **Xcode / Swift 6.0+**：

```bash
# 一键编译、自动签名、安装到 /Applications/StreamSub.app 并重启
./scripts/install_local.sh 1.7.1 22

# 或者仅打包到 dist/
./scripts/build_app.sh 1.7.1 22
```

## 自动发布新版本

推送新版本号标签（例如 `git tag v1.7.1 && git push --tags`），或使用 `gh release create`，GitHub Releases 更新后即可在 App 内点击「检查更新」一键升级。
