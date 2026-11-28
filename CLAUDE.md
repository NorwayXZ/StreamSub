# CLAUDE.md — StreamSub 项目指引

请优先阅读同目录下的 [AGENTS.md](./AGENTS.md)，里面包含完整的架构地图、文件职责与避坑清单。

## 快速上手

- **改外观 / UI / 悬浮窗样式**：直接改 `Sources/StreamSub/Views/`（`MainWindowView.swift`、`LiveControlView.swift`、`CloudSettingsView.swift`、`SubtitleStyleView.swift`、`SubtitleOverlayWindow.swift`、`UpdatesView.swift`）。
- **改图标**：`scripts/generate_icon.swift`。
- **新增或修改 AI 翻译引擎**：`Sources/StreamSub/Models/SubtitleModels.swift` + `Sources/StreamSub/Services/` 对应引擎文件。
- **改完一键编译、签名、安装并重启测试**：
  ```bash
  ./scripts/install_local.sh <版本号> <构建号>
  # 例如：./scripts/install_local.sh 1.7.1 22
  ```
- **不要触碰或提交用户密钥文件**：`~/Library/Application Support/StreamSub/config.json`。
- **沟通习惯**：默认用通俗易懂的语言（少术语、像日常聊天一样讲清楚改了什么），除非用户主动要求深入技术细节。
