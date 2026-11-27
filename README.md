# StreamSub — macOS 游戏直播实时翻译悬浮字幕（纯本地极速 + 云端精翻）

专为在 Mac 上看国外英文/日文/韩文游戏直播打造的原生悬浮字幕 App。直接听你电脑里正在播放的声音，支持 **苹果纯本地 0.5 秒极速翻译（免 Key 免费）** 与 **云端大模型流式精翻** 一键切换，把透明字幕条直接拖到直播画面上就能看。

🌐 **APP 介绍与下载页**：<https://norwayxz.github.io/StreamSub/>  
📦 **最新版下载**：[GitHub Releases](https://github.com/NorwayXZ/StreamSub/releases/latest)

## 主要功能

- **苹果纯本地 0.5 秒极速模式（v1.1.0 新增）**：Mac 原生流式语音识别 + 苹果离线翻译引擎（~0.05 秒/句），无需 API Key、0 元免费、边说边出中文。
- **可拖动悬浮字幕条**：透明悬浮在浏览器和全屏视频上方，鼠标按住就能挪到直播画面任意位置，自动记住位置与大小。
- **一键鼠标穿透锁定**：位置摆好后点锁定，鼠标点击会直接落到下方的直播播放器（点暂停、调音量、切全屏完全不挡手）。
- **免装虚拟声卡**：直接用 macOS 原生 `ScreenCaptureKit` 捕获系统声音，支持监听「全部电脑声音」或只监听「指定单个 App（如 Chrome / Safari）」，还带麦克风测试模式。
- **十套引擎自由切换，独立保存密钥（v1.6.0）**：
  1. **苹果纯本地极速**：Mac 流式听写 + 苹果离线秒译（0.5～1 秒，0 元免 Key）。
  2. **Soniox 实时语音翻译**：60+ 语种全自动识别（支持混说），0.5～1 秒延迟，仅约 1.2 元/小时。
  3. **阶跃星辰 StepAudio 3 Realtime**：国内直连免代理，实测不到 0.5 秒出字。
  4. **阿里云百炼通义同传**：`qwen3.8-livetranslate-flash-realtime` 专职实时语音同传，国内直连免代理。
  5. **智谱 GLM 实时流（v1.6.0 新增）**：`glm-realtime-flash` / `glm-realtime-air` 国内直连实时语音流。
  6. **腾讯云实时语音翻译（v1.6.0 新增）**：内置官方 HMAC-SHA1 签名，搭载混元翻译引擎（`hunyuan-translation-lite` / `hunyuan-translation`），国内直连极稳。
  7. **Google Gemini Live 实时语音流**：WebSocket 实时语音直连（约 1 秒延迟），自动匹配账号可用的 Gemini Live 模型。
  8. **OpenAI 实时流（Realtime WebSocket）**：云端旗舰，自动续期不掉线。
  9. **DeepSeek 翻译**：国内直连免代理，支持「苹果流式听写 + DeepSeek 流式精翻（1.5～2.5 秒）」与「纯 DeepSeek 22 语种自动识别（3～5 秒）」。
  10. **OpenAI 兼容中转接口**：支持任意文本中转站（如 sub2api / Groq / OpenRouter），苹果流式听写 + SSE 流式吐字翻译。
- **内置「检查更新」按钮**：App 顶部与「更新与关于」页面都有更新按钮，直接对接 GitHub Releases，有新版本可在 App 内一键下载替换并重启。

## 下载与使用

1. 前往 [Releases 页面](https://github.com/NorwayXZ/StreamSub/releases/latest) 下载最新的 `StreamSub-v*-macOS.zip`。
2. 解压后把 `StreamSub.app` 拖入「应用程序」文件夹打开。
   - 首次打开若 macOS 提示未验证开发者，右键点「打开」或在终端执行 `xattr -dr com.apple.quarantine /Applications/StreamSub.app`。
3. 在「云端接口」页填入你的 API Key 并点击「测试连接」。
4. 回到「实时翻译」页，点击「打开悬浮字幕」把字幕条拖到直播画面上，再点「开始实时翻译」即可。

## 本地自行编译打包

需要 macOS 14+ 和 Xcode / Swift 5.10+：

```bash
chmod +x scripts/build_app.sh
./scripts/build_app.sh 1.0.0
```

编译产物位于 `dist/StreamSub.app` 和 `dist/StreamSub-v1.0.0-macOS.zip`。

## 自动发布新版本

仓库已配置 `.github/workflows/release.yml`。每次推送新版本号标签（例如 `git tag v1.0.1 && git push --tags`），GitHub Actions 会自动编译打包并发布新的 Release，用户点 App 里的「检查更新」即可一键升级。
