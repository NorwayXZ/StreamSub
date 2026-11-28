import Foundation

struct ProviderCredentials: Codable, Equatable {
    var apiKey: String = ""
    var baseURL: String = ""
    var model: String = ""
    var appID: String = ""
    var secretID: String = ""

    init(apiKey: String = "", baseURL: String = "", model: String = "", appID: String = "", secretID: String = "") {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.model = model
        self.appID = appID
        self.secretID = secretID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        appID = try c.decodeIfPresent(String.self, forKey: .appID) ?? ""
        secretID = try c.decodeIfPresent(String.self, forKey: .secretID) ?? ""
    }
}

struct AppConfig: Codable, Equatable {
    // Active engine
    var provider: CloudProvider = .openAIRealtime
    var geminiTransportMode: GeminiTransportMode = .liveWebSocket
    var deepSeekSTTMode: DeepSeekSTTMode = .appleStreaming

    // Independent saved credentials per provider (keyed by CloudProvider.rawValue)
    var providerCredentials: [String: ProviderCredentials] = [:]

    // OpenAI-compatible STT settings
    var transcriptionBackend: TranscriptionBackend = .appleNative
    var transcriptionModel: String = "gpt-4o-mini-transcribe"
    var transcriptionBaseURL: String = ""
    var transcriptionAPIKey: String = ""

    // Language & gaming context
    var sourceLanguage: SourceLanguage = .auto
    var targetLanguage: TargetLanguage = .simplifiedChinese
    var gamePreset: GamePreset = .general
    var customGlossary: String = ""

    // Audio & segmentation
    var audioSourceMode: AudioSourceMode = .systemAudio
    var selectedAppBundleID: String = ""
    var latencyMode: LatencyMode = .ultraLow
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

    // MARK: - Per-Provider Convenience Accessors

    var apiKey: String {
        get { providerCredentials[provider.rawValue]?.apiKey ?? "" }
        set {
            var creds = providerCredentials[provider.rawValue] ?? ProviderCredentials()
            creds.apiKey = newValue
            providerCredentials[provider.rawValue] = creds
        }
    }

    var baseURL: String {
        get { providerCredentials[provider.rawValue]?.baseURL ?? "" }
        set {
            var creds = providerCredentials[provider.rawValue] ?? ProviderCredentials()
            creds.baseURL = newValue
            providerCredentials[provider.rawValue] = creds
        }
    }

    var model: String {
        get { providerCredentials[provider.rawValue]?.model ?? "" }
        set {
            var creds = providerCredentials[provider.rawValue] ?? ProviderCredentials()
            creds.model = newValue
            providerCredentials[provider.rawValue] = creds
        }
    }

    var appID: String {
        get { providerCredentials[provider.rawValue]?.appID ?? "" }
        set {
            var creds = providerCredentials[provider.rawValue] ?? ProviderCredentials()
            creds.appID = newValue
            providerCredentials[provider.rawValue] = creds
        }
    }

    var secretID: String {
        get { providerCredentials[provider.rawValue]?.secretID ?? "" }
        set {
            var creds = providerCredentials[provider.rawValue] ?? ProviderCredentials()
            creds.secretID = newValue
            providerCredentials[provider.rawValue] = creds
        }
    }

    func hasSavedKey(for targetProvider: CloudProvider) -> Bool {
        guard targetProvider.requiresAPIKey else { return true }
        let creds = providerCredentials[targetProvider.rawValue]
        let key = (creds?.apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if targetProvider == .tencentRealtime {
            let aid = (creds?.appID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sid = (creds?.secretID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !key.isEmpty && !aid.isEmpty && !sid.isEmpty
        }
        return !key.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case provider
        case geminiTransportMode
        case deepSeekSTTMode
        case providerCredentials
        // Legacy flat keys (read-only migration from <= v1.2.0)
        case apiKey
        case baseURL
        case model
        case transcriptionBackend
        case transcriptionModel
        case transcriptionBaseURL
        case transcriptionAPIKey
        case sourceLanguage
        case targetLanguage
        case gamePreset
        case customGlossary
        case audioSourceMode
        case selectedAppBundleID
        case latencyMode
        case vadSensitivity
        case maxChunkSeconds
        case showBilingual
        case fontSize
        case originalFontSize
        case backgroundOpacity
        case cornerRadius
        case maxVisibleLines
        case textColorPreset
        case textShadowEnabled
        case autoFadeSeconds
        case clickThroughLocked
        case overlayX
        case overlayY
        case overlayWidth
        case overlayHeight
        case autoCheckUpdates
        case githubRepo
    }

    init() {}

    // Backward-compatible decoding: migrates old flat apiKey/baseURL/model cleanly into per-provider storage
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        provider = try c.decodeIfPresent(CloudProvider.self, forKey: .provider) ?? d.provider
        geminiTransportMode = try c.decodeIfPresent(GeminiTransportMode.self, forKey: .geminiTransportMode) ?? d.geminiTransportMode
        deepSeekSTTMode = try c.decodeIfPresent(DeepSeekSTTMode.self, forKey: .deepSeekSTTMode) ?? d.deepSeekSTTMode
        providerCredentials = try c.decodeIfPresent([String: ProviderCredentials].self, forKey: .providerCredentials) ?? [:]

        // Migrate legacy flat credentials if providerCredentials doesn't yet hold the active provider
        if providerCredentials[provider.rawValue] == nil {
            let legacyKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
            let legacyURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
            let legacyModel = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
            if !legacyKey.isEmpty || !legacyURL.isEmpty || !legacyModel.isEmpty {
                providerCredentials[provider.rawValue] = ProviderCredentials(
                    apiKey: legacyKey,
                    baseURL: legacyURL,
                    model: legacyModel
                )
            }
        }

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
        latencyMode = try c.decodeIfPresent(LatencyMode.self, forKey: .latencyMode) ?? d.latencyMode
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

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(geminiTransportMode, forKey: .geminiTransportMode)
        try c.encode(deepSeekSTTMode, forKey: .deepSeekSTTMode)
        try c.encode(providerCredentials, forKey: .providerCredentials)
        try c.encode(transcriptionBackend, forKey: .transcriptionBackend)
        try c.encode(transcriptionModel, forKey: .transcriptionModel)
        try c.encode(transcriptionBaseURL, forKey: .transcriptionBaseURL)
        try c.encode(transcriptionAPIKey, forKey: .transcriptionAPIKey)
        try c.encode(sourceLanguage, forKey: .sourceLanguage)
        try c.encode(targetLanguage, forKey: .targetLanguage)
        try c.encode(gamePreset, forKey: .gamePreset)
        try c.encode(customGlossary, forKey: .customGlossary)
        try c.encode(audioSourceMode, forKey: .audioSourceMode)
        try c.encode(selectedAppBundleID, forKey: .selectedAppBundleID)
        try c.encode(latencyMode, forKey: .latencyMode)
        try c.encode(vadSensitivity, forKey: .vadSensitivity)
        try c.encode(maxChunkSeconds, forKey: .maxChunkSeconds)
        try c.encode(showBilingual, forKey: .showBilingual)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(originalFontSize, forKey: .originalFontSize)
        try c.encode(backgroundOpacity, forKey: .backgroundOpacity)
        try c.encode(cornerRadius, forKey: .cornerRadius)
        try c.encode(maxVisibleLines, forKey: .maxVisibleLines)
        try c.encode(textColorPreset, forKey: .textColorPreset)
        try c.encode(textShadowEnabled, forKey: .textShadowEnabled)
        try c.encode(autoFadeSeconds, forKey: .autoFadeSeconds)
        try c.encode(clickThroughLocked, forKey: .clickThroughLocked)
        try c.encodeIfPresent(overlayX, forKey: .overlayX)
        try c.encodeIfPresent(overlayY, forKey: .overlayY)
        try c.encode(overlayWidth, forKey: .overlayWidth)
        try c.encode(overlayHeight, forKey: .overlayHeight)
        try c.encode(autoCheckUpdates, forKey: .autoCheckUpdates)
        try c.encode(githubRepo, forKey: .githubRepo)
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
            sourceLanguage == .auto
                ? "Automatically detect whatever language the streamer is speaking (Spanish, Italian, German, French, English, Japanese, Korean, Portuguese, Russian, etc.) and accurately translate it into \(targetLanguage.promptName)."
                : "Translate spoken \(sourceLanguage.promptName) into \(targetLanguage.promptName).",
            targetLanguage == .english
                ? "Use natural, punchy English gaming commentary phrasing."
                : gamePreset.contextHint,
            "Rules:",
            "- ALWAYS output strictly in \(targetLanguage.promptName), never answer in the source language.",
            "- If the speaker is already speaking \(targetLanguage.promptName), simply clean it up into concise subtitles.",
            "- Output ONLY concise, natural subtitle text that is easy to read in 1 second. Keep each sentence short and punctuated.",
            "- Never add explanations, language labels, markdown, brackets, or notes.",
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

    /// Ultra-compact prompt for real-time WebSocket audio models to minimize TTFT latency.
    func buildRealtimeTranslationPrompt() -> String {
        let srcRule = sourceLanguage == .auto
            ? "Auto-detect any spoken language"
            : "Translate spoken \(sourceLanguage.promptName)"
        let slangHint: String
        switch gamePreset {
        case .fps: slangHint = "Use concise Chinese FPS slang (残血/绕后/开大/冲点/翻盘)."
        case .moba: slangHint = "Use concise Chinese MOBA slang (抓人/对线/补刀/大龙/开大)."
        case .actionRpg: slangHint = "Use concise Chinese gaming terms (弹反/硬直/翻滚/流派)."
        case .chatting: slangHint = "Keep conversational and punchy."
        case .general: slangHint = "Use natural gaming slang when fitting."
        }
        var lines = [
            "Real-time livestream subtitle translator. \(srcRule) into \(targetLanguage.promptName) ONLY.",
            targetLanguage == .english ? "Output short punchy English subtitles only." : slangHint,
            "Output ONLY concise translated subtitle text with punctuation. No notes, no explanations, no source language. Output empty string if no human speech."
        ]
        let glossary = customGlossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !glossary.isEmpty {
            lines.append("Terms: \(glossary)")
        }
        return lines.joined(separator: " ")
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
