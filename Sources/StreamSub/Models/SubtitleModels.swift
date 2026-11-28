import Foundation
import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case live = "live"
    case cloud = "cloud"
    case style = "style"
    case updates = "updates"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .live: return "实时翻译"
        case .cloud: return "翻译引擎"
        case .style: return "字幕外观"
        case .updates: return "更新与关于"
        }
    }

    var icon: String {
        switch self {
        case .live: return "waveform.badge.mic"
        case .cloud: return "cpu.fill"
        case .style: return "captions.bubble.fill"
        case .updates: return "arrow.triangle.2.circlepath.circle.fill"
        }
    }
}

enum CloudProvider: String, Codable, CaseIterable, Identifiable {
    case localApple = "local_apple"
    case sonioxRealtime = "soniox_realtime"
    case stepFunRealtime = "stepfun_realtime"
    case alibabaLiveTranslate = "alibaba_livetranslate"
    case zhipuGLMRealtime = "zhipu_glm_realtime"
    case tencentRealtime = "tencent_realtime"
    case geminiAudio = "gemini_audio"
    case openAIRealtime = "openai_realtime"
    case deepSeek = "deepseek"
    case openAICompatible = "openai_compatible"

    var id: String { rawValue }

    var requiresAPIKey: Bool {
        self != .localApple
    }

    var displayName: String {
        switch self {
        case .localApple: return "苹果纯本地极速"
        case .sonioxRealtime: return "Soniox 实时翻译"
        case .stepFunRealtime: return "阶跃星辰 实时流"
        case .alibabaLiveTranslate: return "阿里云通义同传"
        case .zhipuGLMRealtime: return "智谱 GLM 实时流"
        case .tencentRealtime: return "腾讯云实时翻译"
        case .geminiAudio: return "Gemini 实时流"
        case .openAIRealtime: return "OpenAI 实时流"
        case .deepSeek: return "DeepSeek 翻译"
        case .openAICompatible: return "OpenAI 兼容中转"
        }
    }

    var badge: String {
        switch self {
        case .localApple: return "0.5秒 · 免费"
        case .sonioxRealtime: return "0.5秒 · 1.2元/时"
        case .stepFunRealtime: return "0.4秒 · 国内直连"
        case .alibabaLiveTranslate: return "国内同传 · 免代理"
        case .zhipuGLMRealtime: return "约1秒 · 国内直连"
        case .tencentRealtime: return "混元同传 · 国内"
        case .geminiAudio: return "1秒 · 超划算"
        case .openAIRealtime: return "云端旗舰"
        case .deepSeek: return "超便宜 · 免代理"
        case .openAICompatible: return "通用流式"
        }
    }

    var summary: String {
        switch self {
        case .localApple:
            return "Mac 本地流式听写 + 苹果离线秒译，0 元免 Key，边说边出字幕，延迟不到 1 秒。"
        case .sonioxRealtime:
            return "专为实时字幕打造，60+ 语种全自动识别（支持混说），延迟 0.5～1 秒，仅约 1.2 元/小时。"
        case .stepFunRealtime:
            return "阶跃星辰 StepAudio 3 Realtime，国内直连免代理，实测不到 0.5 秒出字，仅出文字超省钱。"
        case .alibabaLiveTranslate:
            return "阿里云百炼通义千问 3.8 同传大模型，国内直连支付宝充值，边听边逐句滚动。"
        case .zhipuGLMRealtime:
            return "智谱开放平台 GLM-Realtime 实时语音大模型，国内直连免代理，延迟约 1 秒。"
        case .tencentRealtime:
            return "腾讯云实时语音翻译（混元翻译引擎），专为直播与会议字幕打造，国内直连极稳。"
        case .geminiAudio:
            return "谷歌 Gemini Live 实时语音流（约 1 秒延迟），全自动识别多语种，懂游戏黑话。"
        case .openAIRealtime:
            return "OpenAI WebSocket 实时语音流，边听边吐字幕，延迟约 1 秒。"
        case .deepSeek:
            return "国内直连免代理，中文游戏翻译极地道；可选「苹果流式听写（1.5秒）」或「纯 DeepSeek 听写（22语种自动识别）」。"
        case .openAICompatible:
            return "支持任意中转站（如 sub2api / Groq / OpenRouter），本地流式听写 + 云端流式吐字翻译。"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .localApple: return ""
        case .sonioxRealtime: return "wss://stt-rt.soniox.com/transcribe-websocket"
        case .stepFunRealtime: return "https://api.stepfun.com/v1"
        case .alibabaLiveTranslate: return "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
        case .zhipuGLMRealtime: return "wss://open.bigmodel.cn/api/paas/v4/realtime"
        case .tencentRealtime: return "wss://asr.cloud.tencent.com/asr/speech_translate"
        case .geminiAudio: return "https://generativelanguage.googleapis.com"
        case .openAIRealtime: return "https://api.openai.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .openAICompatible: return "https://api.openai.com/v1"
        }
    }

    var defaultModel: String {
        switch self {
        case .localApple: return "Apple On-Device"
        case .sonioxRealtime: return "stt-rt-v6"
        case .stepFunRealtime: return "stepaudio-3-realtime"
        case .alibabaLiveTranslate: return "qwen3.8-livetranslate-flash-realtime"
        case .zhipuGLMRealtime: return "glm-realtime-flash"
        case .tencentRealtime: return "hunyuan-translation-lite"
        case .geminiAudio: return "自动匹配最佳 Live 模型"
        case .openAIRealtime: return "gpt-realtime-mini"
        case .deepSeek: return "deepseek-chat"
        case .openAICompatible: return "gpt-4o-mini"
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .localApple:
            return []
        case .sonioxRealtime:
            return ["stt-rt-v6", "stt-rt-v4", "stt-rt-v3", "stt-rt-preview"]
        case .stepFunRealtime:
            return ["stepaudio-3-realtime", "stepaudio-2.5-realtime", "step-audio-2", "step-audio-2-mini"]
        case .alibabaLiveTranslate:
            return ["qwen3.8-livetranslate-flash-realtime", "qwen3.5-livetranslate-flash-realtime", "qwen3.8-omni-flash-realtime", "qwen3.5-omni-flash-realtime"]
        case .zhipuGLMRealtime:
            return ["glm-realtime-flash", "glm-realtime-air", "glm-realtime"]
        case .tencentRealtime:
            return ["hunyuan-translation-lite", "hunyuan-translation"]
        case .geminiAudio:
            return ["gemini-2.5-flash-native-audio-latest", "gemini-2.5-flash-native-audio-preview-12-2025", "gemini-2.5-flash"]
        case .openAIRealtime:
            return ["gpt-realtime-mini", "gpt-realtime-2.1-mini", "gpt-realtime", "gpt-realtime-2.1"]
        case .deepSeek:
            return ["deepseek-chat"]
        case .openAICompatible:
            return ["gpt-4o-mini", "deepseek-chat", "gemini-2.5-flash", "gpt-4.1-mini"]
        }
    }
}

enum DeepSeekSTTMode: String, Codable, CaseIterable, Identifiable {
    case appleStreaming = "apple_streaming"
    case deepSeekASR = "deepseek_asr"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleStreaming: return "苹果流式听写 + DeepSeek 翻译（1.5～2.5秒 · 推荐）"
        case .deepSeekASR: return "纯 DeepSeek 听写 + 翻译（22语种自动认 · 3～5秒）"
        }
    }
}

enum GeminiTransportMode: String, Codable, CaseIterable, Identifiable {
    case liveWebSocket = "live_ws"
    case restSegmented = "rest_segmented"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .liveWebSocket: return "Live 实时语音流（推荐 · 约 1 秒）"
        case .restSegmented: return "分段直译（2～4 秒 · 兼容中转）"
        }
    }
}

enum TranscriptionBackend: String, Codable, CaseIterable, Identifiable {
    case appleNative = "apple_native"
    case cloudWhisper = "cloud_whisper"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleNative: return "苹果自带听写（免费 · 通用中转站）"
        case .cloudWhisper: return "云端 Whisper 接口"
        }
    }
}

enum SourceLanguage: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case english = "en"
    case spanish = "es"
    case italian = "it"
    case german = "de"
    case french = "fr"
    case portuguese = "pt"
    case russian = "ru"
    case japanese = "ja"
    case korean = "ko"
    case chinese = "zh"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动识别（西/意/德/法/英/日/韩等）"
        case .english: return "英语 (English)"
        case .spanish: return "西班牙语 (Español)"
        case .italian: return "意大利语 (Italiano)"
        case .german: return "德语 (Deutsch)"
        case .french: return "法语 (Français)"
        case .portuguese: return "葡萄牙语 (Português)"
        case .russian: return "俄语 (Русский)"
        case .japanese: return "日语 (日本語)"
        case .korean: return "韩语 (한국어)"
        case .chinese: return "中文 (中文)"
        }
    }

    var shortName: String {
        switch self {
        case .auto: return "自动识别"
        case .english: return "英语"
        case .spanish: return "西班牙语"
        case .italian: return "意大利语"
        case .german: return "德语"
        case .french: return "法语"
        case .portuguese: return "葡萄牙语"
        case .russian: return "俄语"
        case .japanese: return "日语"
        case .korean: return "韩语"
        case .chinese: return "中文"
        }
    }

    var speechLocaleID: String {
        switch self {
        case .auto, .english: return "en-US"
        case .spanish: return "es-ES"
        case .italian: return "it-IT"
        case .german: return "de-DE"
        case .french: return "fr-FR"
        case .portuguese: return "pt-BR"
        case .russian: return "ru-RU"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        case .chinese: return "zh-CN"
        }
    }

    var promptName: String {
        switch self {
        case .auto: return "ANY spoken language (automatically detect Spanish, Italian, German, French, English, Portuguese, Russian, Japanese, Korean, Chinese, etc.)"
        case .english: return "English"
        case .spanish: return "Spanish"
        case .italian: return "Italian"
        case .german: return "German"
        case .french: return "French"
        case .portuguese: return "Portuguese"
        case .russian: return "Russian"
        case .japanese: return "Japanese"
        case .korean: return "Korean"
        case .chinese: return "Chinese"
        }
    }
}

enum TargetLanguage: String, Codable, CaseIterable, Identifiable {
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "英语 (English)"
        }
    }

    var promptName: String {
        switch self {
        case .simplifiedChinese: return "Simplified Chinese (自然口语化的简体中文)"
        case .traditionalChinese: return "Traditional Chinese (自然口語化的繁體中文)"
        case .english: return "natural, idiomatic English"
        }
    }
}

enum GamePreset: String, Codable, CaseIterable, Identifiable {
    case general = "general"
    case fps = "fps"
    case moba = "moba"
    case actionRpg = "action_rpg"
    case chatting = "chatting"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .general: return "综合游戏直播"
        case .fps: return "FPS 射击 (CS2/瓦/Apex)"
        case .moba: return "MOBA (LOL/Dota2)"
        case .actionRpg: return "动作 / 魂类 / 肉鸽"
        case .chatting: return "杂谈 / 剧情解说"
        }
    }

    var contextHint: String {
        switch self {
        case .general:
            return "This is a live video game stream. Translate naturally using authentic Chinese gaming slang (e.g., 残血, 开大, 拉扯, 翻盘, 离谱, 666, 寄了) when appropriate."
        case .fps:
            return "This is an FPS game stream (CS2, Valorant, Apex, Overwatch). Translate callouts accurately: one-shot/low=残血, eco=经济局, clutch=残局翻盘, peek=对枪/架枪, flank=绕后, smoke=烟, flash=闪, ult=大招, push/rush=冲点, rotate=转点."
        case .moba:
            return "This is a MOBA game stream (League of Legends / Dota 2). Use standard Chinese MOBA terminology: gank=抓人, lane=对线, CS/farm=补刀/刷钱, baron/roshan=大龙/肉山, feed=送头, carry=凯瑞, ult=大招, TP=传送, inting=送人头/开演."
        case .actionRpg:
            return "This is an Action RPG / Soulslike / Roguelike stream. Use natural terms: boss=Boss, parry=弹反, dodge/roll=翻滚躲避, stagger=打出硬直/处决, build=流派/构筑, aggro=仇恨, nerf/buff=削弱/加强."
        case .chatting:
            return "This is a casual Just Chatting or story game livestream. Translate conversationally, keeping the streamer's humor, reactions, and pacing."
        }
    }
}

enum SubtitleTextColorPreset: String, Codable, CaseIterable, Identifiable {
    case pureWhite = "white"
    case warmYellow = "yellow"
    case mintCyan = "cyan"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pureWhite: return "纯净白"
        case .warmYellow: return "影院黄"
        case .mintCyan: return "清爽青"
        }
    }

    var color: Color {
        switch self {
        case .pureWhite: return .white
        case .warmYellow: return Color(red: 1.0, green: 0.92, blue: 0.55)
        case .mintCyan: return Color(red: 0.62, green: 0.96, blue: 0.92)
        }
    }
}

enum LatencyMode: String, Codable, CaseIterable, Identifiable {
    case ultraLow = "ultra_low"
    case balanced = "balanced"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ultraLow: return "极速抢跑（最低延迟）"
        case .balanced: return "均衡自然（整句完整）"
        }
    }

    var shortName: String {
        switch self {
        case .ultraLow: return "极速低延迟"
        case .balanced: return "均衡模式"
        }
    }
}

enum AudioSourceMode: String, Codable, CaseIterable, Identifiable {
    case systemAudio = "system"
    case specificApp = "app"
    case microphone = "microphone"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .systemAudio: return "全部电脑声音"
        case .specificApp: return "指定单个 App"
        case .microphone: return "麦克风（测试用）"
        }
    }

    var icon: String {
        switch self {
        case .systemAudio: return "speaker.wave.3.fill"
        case .specificApp: return "app.badge.checkmark.fill"
        case .microphone: return "mic.fill"
        }
    }
}

struct RunningAudioApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let processID: pid_t

    var id: String { "\(bundleID)-\(processID)" }
}

struct SubtitleEntry: Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    var originalText: String
    var translatedText: String
    var isPartial: Bool

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        originalText: String = "",
        translatedText: String = "",
        isPartial: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.originalText = originalText
        self.translatedText = translatedText
        self.isPartial = isPartial
    }
}

enum TranslationRunState: Equatable {
    case idle
    case connecting
    case running
    case error(String)

    var isActive: Bool {
        switch self {
        case .connecting, .running: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return "未启动"
        case .connecting: return "连接中..."
        case .running: return "实时翻译中"
        case .error: return "出错"
        }
    }
}

enum UpdateStatus: Equatable {
    case idle
    case checking
    case upToDate(currentVersion: String, checkedAt: Date)
    case updateAvailable(ReleaseInfo)
    case downloading(progress: Double)
    case installing
    case error(String)
}

struct ReleaseInfo: Equatable {
    let version: String
    let tagName: String
    let name: String
    let notes: String
    let htmlURL: URL
    let downloadURL: URL?
    let publishedAt: String
}
