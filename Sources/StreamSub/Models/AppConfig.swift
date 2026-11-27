import Foundation

struct AppConfig: Codable, Equatable {
    // Cloud engine
    var provider: CloudProvider = .openAIRealtime
    var apiKey: String = ""
    var baseURL: String = ""
    var model: String = ""

    // OpenAI-compatible split STT settings (optional override; falls back to apiKey/baseURL)
    var transcriptionModel: String = "gpt-4o-mini-transcribe"
    var transcriptionBaseURL: String = ""
    var transcriptionAPIKey: String = ""

    // Language & gaming context
    var sourceLanguage: SourceLanguage = .english
    var targetLanguage: TargetLanguage = .simplifiedChinese
    var gamePreset: GamePreset = .general
    var customGlossary: String = ""

    // Audio & segmentation
    var audioSourceMode: AudioSourceMode = .systemAudio
    var selectedAppBundleID: String = ""
    var vadSensitivity: Double = 0.008      // RMS threshold (0.002 ... 0.04)
    var maxChunkSeconds: Double = 3.5       // Max segment length for REST engines (2.0 ... 6.0)

    // Subtitle overlay appearance
    var showBilingual: Bool = true
    var fontSize: Double = 24
    var originalFontSize: Double = 14
    var backgroundOpacity: Double = 0.72
    var cornerRadius: Double = 14
    var maxVisibleLines: Int = 2
    var textColorPreset: SubtitleTextColorPreset = .pureWhite
    var textShadowEnabled: Bool = true
    var autoFadeSeconds: Double = 14        // 0 = never fade
    var clickThroughLocked: Bool = false

    // Persisted overlay frame
    var overlayX: Double? = nil
    var overlayY: Double? = nil
    var overlayWidth: Double = 780
    var overlayHeight: Double = 132

    // Updates
    var autoCheckUpdates: Bool = true
    var githubRepo: String = "NorwayXZ/StreamSub"

    var effectiveBaseURL: String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
    }

    var effectiveModel: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultModel : trimmed
    }

    var effectiveTranscriptionBaseURL: String {
        let trimmed = transcriptionBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? effectiveBaseURL : trimmed
    }

    var effectiveTranscriptionAPIKey: String {
        let trimmed = transcriptionAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? apiKey.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    func buildTranslationSystemPrompt(recentContext: [String] = []) -> String {
        var parts: [String] = [
            "You are a real-time livestream subtitle translator.",
            "Translate spoken \(sourceLanguage.promptName) into \(targetLanguage.promptName).",
            gamePreset.contextHint,
            "Rules:",
            "- Output ONLY concise, natural subtitle text that is easy to read in 1 second.",
            "- Never add explanations, markdown, brackets, or notes.",
            "- If the audio is purely game sound effects, music, coughing, or unintelligible noise with no human speech, output nothing (empty string)."
        ]
        let glossary = customGlossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !glossary.isEmpty {
            parts.append("Custom game terms / names to keep accurate: \(glossary)")
        }
        if !recentContext.isEmpty {
            parts.append("Recent subtitle context for continuity (do NOT repeat these, only use for pronoun/topic consistency):\n" + recentContext.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n")
    }
}

enum ConfigStore {
    static var configDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("StreamSub", isDirectory: true)
    }

    static var configURL: URL {
        configDirectory.appendingPathComponent("config.json")
    }

    static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: configURL),
              let config = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return config
    }

    static func save(_ config: AppConfig) {
        do {
            try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: configURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        } catch {
            NSLog("[StreamSub] Failed to save config: \(error.localizedDescription)")
        }
    }
}
