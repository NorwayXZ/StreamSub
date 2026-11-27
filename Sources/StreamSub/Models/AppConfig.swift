import Foundation

struct AppConfig: Codable, Equatable {
    // Cloud engine
    var provider: CloudProvider = .openAIRealtime
    var apiKey: String = ""
    var baseURL: String = ""
    var model: String = ""
    var geminiTransportMode: GeminiTransportMode = .liveWebSocket

    // OpenAI-compatible STT settings
    var transcriptionBackend: TranscriptionBackend = .appleNative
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

    init() {}

    // Backward-compatible decoding so app updates never wipe saved API keys or settings
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        provider = try c.decodeIfPresent(CloudProvider.self, forKey: .provider) ?? d.provider
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? d.apiKey
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        geminiTransportMode = try c.decodeIfPresent(GeminiTransportMode.self, forKey: .geminiTransportMode) ?? d.geminiTransportMode
        transcriptionBackend = try c.decodeIfPresent(TranscriptionBackend.self, forKey: .transcriptionBackend) ?? d.transcriptionBackend
        transcriptionModel = try c.decodeIfPresent(String.self, forKey: .transcriptionModel) ?? d.transcriptionModel
        transcriptionBaseURL = try c.decodeIfPresent(String.self, forKey: .transcriptionBaseURL) ?? d.transcriptionBaseURL
        transcriptionAPIKey = try c.decodeIfPresent(String.self, forKey: .transcriptionAPIKey) ?? d.transcriptionAPIKey
        sourceLanguage = try c.decodeIfPresent(SourceLanguage.self, forKey: .sourceLanguage) ?? d.sourceLanguage
        targetLanguage = try c.decodeIfPresent(TargetLanguage.self, forKey: .targetLanguage) ?? d.targetLanguage
        gamePreset = try c.decodeIfPresent(GamePreset.self, forKey: .gamePreset) ?? d.gamePreset
        customGlossary = try c.decodeIfPresent(String.self, forKey: .customGlossary) ?? d.customGlossary
        audioSourceMode = try c.decodeIfPresent(AudioSourceMode.self, forKey: .audioSourceMode) ?? d.audioSourceMode
        selectedAppBundleID = try c.decodeIfPresent(String.self, forKey: .selectedAppBundleID) ?? d.selectedAppBundleID
        vadSensitivity = try c.decodeIfPresent(Double.self, forKey: .vadSensitivity) ?? d.vadSensitivity
        maxChunkSeconds = try c.decodeIfPresent(Double.self, forKey: .maxChunkSeconds) ?? d.maxChunkSeconds
        showBilingual = try c.decodeIfPresent(Bool.self, forKey: .showBilingual) ?? d.showBilingual
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        originalFontSize = try c.decodeIfPresent(Double.self, forKey: .originalFontSize) ?? d.originalFontSize
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? d.backgroundOpacity
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? d.cornerRadius
        maxVisibleLines = try c.decodeIfPresent(Int.self, forKey: .maxVisibleLines) ?? d.maxVisibleLines
        textColorPreset = try c.decodeIfPresent(SubtitleTextColorPreset.self, forKey: .textColorPreset) ?? d.textColorPreset
        textShadowEnabled = try c.decodeIfPresent(Bool.self, forKey: .textShadowEnabled) ?? d.textShadowEnabled
        autoFadeSeconds = try c.decodeIfPresent(Double.self, forKey: .autoFadeSeconds) ?? d.autoFadeSeconds
        clickThroughLocked = try c.decodeIfPresent(Bool.self, forKey: .clickThroughLocked) ?? d.clickThroughLocked
        overlayX = try c.decodeIfPresent(Double.self, forKey: .overlayX)
        overlayY = try c.decodeIfPresent(Double.self, forKey: .overlayY)
        overlayWidth = try c.decodeIfPresent(Double.self, forKey: .overlayWidth) ?? d.overlayWidth
        overlayHeight = try c.decodeIfPresent(Double.self, forKey: .overlayHeight) ?? d.overlayHeight
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? d.autoCheckUpdates
        githubRepo = try c.decodeIfPresent(String.self, forKey: .githubRepo) ?? d.githubRepo
    }

    var effectiveBaseURL: String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
    }

    var effectiveModel: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if provider == .geminiAudio && geminiTransportMode == .restSegmented {
            return "gemini-2.5-flash"
        }
        return provider.defaultModel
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
            "- If the audio or transcript is purely game sound effects, music, or unintelligible noise with no human speech, output nothing (empty string)."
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
