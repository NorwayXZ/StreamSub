import Foundation

/// Google Gemini Multimodal Live API (`BidiGenerateContent`) real-time WebSocket audio translation engine.
/// Automatically discovers the best `bidiGenerateContent`-capable model on the user's API key,
/// handles both TEXT-only and native-AUDIO (+ outputAudioTranscription) models, and seamlessly rotates
/// sessions before Google's 15-minute WebSocket lifetime limit.
final class GeminiLiveEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 16000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?
    private var onDiscoveredModels: (([String]) -> Void)?

    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var isStopped = false
    private var isSetupComplete = false

    private let stateQueue = DispatchQueue(label: "com.streamsub.geminilive.state")
    private var resolvedModel: String = ""
    private var audioSendBuffer = Data()

    private var activeEntryID = UUID()
    private var activeTranslatedText = ""
    private var activeOriginalText = ""

    init(onDiscoveredModels: (([String]) -> Void)? = nil) {
        self.onDiscoveredModels = onDiscoveredModels
    }

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudEngineError.missingAPIKey }

        self.config = config
        self.onEvent = onEvent
        self.isStopped = false
        self.isSetupComplete = false

        let userModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !userModel.isEmpty && userModel.lowercased().contains("gemini") {
            self.resolvedModel = Self.stripModelsPrefix(userModel)
        } else {
            onEvent(.statusNotice("正在自动匹配你账号支持的 Gemini Live 实时模型..."))
            let discovered = try await Self.discoverLiveModels(baseURL: config.effectiveBaseURL, apiKey: key)
            if !discovered.isEmpty {
                onDiscoveredModels?(discovered)
            }
            guard let best = Self.pickBestLiveModel(from: discovered) else {
                throw CloudEngineError.malformedResponse(
                    "当前 Gemini API Key 暂未查到支持实时语音流（bidiGenerateContent）的模型。你可以切换为「分段直译」模式，或手动填入模型名。"
                )
            }
            self.resolvedModel = best
        }

        try await connectWithModalityFallback(model: resolvedModel)
        scheduleSessionRefresh()
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        let pcm16 = SystemAudioCapture.floatToPCM16Data(chunk.samples)
        stateQueue.async { [weak self] in
            guard let self, !self.isStopped, self.isSetupComplete, let ws = self.webSocketTask else { return }
            self.audioSendBuffer.append(pcm16)
            // Send ~40ms chunks (16000 Hz * 2 bytes * 0.04s = 1280 bytes) for minimum latency
            guard self.audioSendBuffer.count >= 1280 else { return }
            let packet = self.audioSendBuffer
            self.audioSendBuffer.removeAll(keepingCapacity: true)

            let payload: [String: Any] = [
                "realtimeInput": [
                    "mediaChunks": [
                        [
                            "mimeType": "audio/pcm;rate=16000",
                            "data": packet.base64EncodedString()
                        ]
                    ]
                ]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let jsonString = String(data: data, encoding: .utf8) {
                ws.send(.string(jsonString)) { _ in }
            }
        }
    }

    func stop() async {
        isStopped = true
        isSetupComplete = false
        refreshTask?.cancel()
        refreshTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    // MARK: - Handshake & Modality Auto-Negotiation

    private func connectWithModalityFallback(model: String) async throws {
        // Native-audio models require AUDIO modality + outputAudioTranscription;
        // classic multimodal live models work directly with TEXT modality.
        let prefersAudioModality = model.lowercased().contains("native-audio")
        let modalities: [Bool] = prefersAudioModality ? [true, false] : [false, true]
        // Try tuned ultra-low-latency setup first (thinkingBudget=0 + aggressive VAD), then clean fallback
        let latencyVariants: [Bool] = config.latencyMode == .ultraLow ? [true, false] : [false]

        var lastError: Error?
        for useAudioModality in modalities {
            for includeLatencyHints in latencyVariants {
                do {
                    try await openAndHandshake(
                        model: model,
                        useAudioModality: useAudioModality,
                        includeLatencyHints: includeLatencyHints
                    )
                    onEvent?(.statusNotice("Gemini Live 已连接（\(model)）"))
                    onEvent?(.connected)
                    return
                } catch {
                    lastError = error
                    closeSocketOnly()
                    if isStopped { throw error }
                }
            }
        }

        throw lastError ?? CloudEngineError.malformedResponse("连接 Gemini Live 实时流失败。")
    }

    private func openAndHandshake(model: String, useAudioModality: Bool, includeLatencyHints: Bool) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let wsURL = try Self.buildLiveWebSocketURL(baseURL: config.effectiveBaseURL, apiKey: key)

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: wsURL)
        self.session = urlSession
        self.webSocketTask = task
        self.isSetupComplete = false
        task.resume()

        let setupJSON = try Self.buildSetupJSON(
            model: model,
            instructions: config.buildRealtimeTranslationPrompt(),
            useAudioModality: useAudioModality,
            includeLatencyHints: includeLatencyHints
        )
        try await task.send(.string(setupJSON))

        // Mandatory First Frame Rule: wait for `setupComplete` before streaming audio
        let firstMsg = try await receiveWithTimeout(task: task, seconds: 10)
        guard let firstText = Self.extractText(from: firstMsg),
              let firstData = firstText.data(using: .utf8),
              let firstObj = try? JSONSerialization.jsonObject(with: firstData) as? [String: Any] else {
            throw CloudEngineError.malformedResponse("Gemini Live 握手响应格式异常")
        }

        if let err = firstObj["error"] as? [String: Any],
           let msg = err["message"] as? String {
            throw CloudEngineError.malformedResponse(msg)
        }

        guard firstObj["setupComplete"] != nil else {
            throw CloudEngineError.malformedResponse("未收到 Gemini Live setupComplete：\(firstText.prefix(200))")
        }

        stateQueue.sync {
            self.isSetupComplete = true
            self.audioSendBuffer.removeAll(keepingCapacity: true)
            self.activeEntryID = UUID()
            self.activeTranslatedText = ""
            self.activeOriginalText = ""
        }

        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func closeSocketOnly() {
        isSetupComplete = false
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func scheduleSessionRefresh() {
        refreshTask?.cancel()
        // Gemini Live audio connections have a ~15 minute cap; proactively rotate every 9 minutes
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 9 * 60 * 1_000_000_000)
                guard let self, !self.isStopped else { return }
                await self.seamlessReconnect(reason: "正在无感续期 Gemini 实时流...")
            }
        }
    }

    private func seamlessReconnect(reason: String) async {
        guard !isStopped else { return }
        onEvent?(.statusNotice(reason))
        closeSocketOnly()
        do {
            try await connectWithModalityFallback(model: resolvedModel)
        } catch {
            if !isStopped {
                onEvent?(.error("Gemini 实时流续期失败：\(error.localizedDescription)"))
            }
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !isStopped && !Task.isCancelled {
            do {
                let message = try await task.receive()
                guard let text = Self.extractText(from: message) else { continue }
                handleServerMessage(text)
            } catch {
                if !isStopped && !Task.isCancelled {
                    // Attempt one automatic transparent reconnect on sudden network hiccup
                    onEvent?(.statusNotice("Gemini 实时流波动，正在自动重连..."))
                    closeSocketOnly()
                    do {
                        try await Task.sleep(nanoseconds: 800_000_000)
                        guard !isStopped else { return }
                        try await connectWithModalityFallback(model: resolvedModel)
                    } catch {
                        if !isStopped {
                            onEvent?(.error("Gemini 实时流断开：\(error.localizedDescription)"))
                        }
                    }
                }
                break
            }
        }
    }

    private func handleServerMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        // Graceful server rotation warning (`goAway`)
        if json["goAway"] != nil {
            Task { [weak self] in
                await self?.seamlessReconnect(reason: "收到服务器续期提示，正在无感重连...")
            }
            return
        }

        if let errObj = json["error"] as? [String: Any],
           let msg = errObj["message"] as? String {
            onEvent?(.error("Gemini Live 报错：\(msg)"))
            return
        }

        guard let serverContent = json["serverContent"] as? [String: Any] else { return }

        // 1. Live English/original input audio transcription
        if let inputTrans = serverContent["inputTranscription"] as? [String: Any],
           let delta = inputTrans["text"] as? String, !delta.isEmpty {
            activeOriginalText += delta
        }

        // 2. Output audio transcription (for native-audio models)
        var gotOutputDelta = false
        if let outputTrans = serverContent["outputTranscription"] as? [String: Any],
           let delta = outputTrans["text"] as? String, !delta.isEmpty {
            activeTranslatedText += delta
            gotOutputDelta = true
        }

        // 3. Direct TEXT response parts (for text-modality models; filter out internal thinking parts)
        if let modelTurn = serverContent["modelTurn"] as? [String: Any],
           let parts = modelTurn["parts"] as? [[String: Any]] {
            for part in parts {
                if let isThought = part["thought"] as? Bool, isThought { continue }
                if let delta = part["text"] as? String, !delta.isEmpty {
                    activeTranslatedText += delta
                    gotOutputDelta = true
                }
            }
        }

        if gotOutputDelta {
            // Split nonstop esports commentary into crisp rolling subtitle sentences
            while let split = SubtitleTextSplitter.extractCompletedSentence(from: activeTranslatedText) {
                let origSlice = SubtitleTextSplitter.extractMatchingPrefix(from: &activeOriginalText)
                onEvent?(.completedEntry(id: activeEntryID, original: origSlice, translated: split.completed))
                activeTranslatedText = split.remainder
                activeEntryID = UUID()
            }

            let cleanedZh = activeTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedEn = activeOriginalText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedZh.isEmpty {
                onEvent?(.partialUpdate(
                    id: activeEntryID,
                    original: cleanedEn.isEmpty ? nil : cleanedEn,
                    translated: cleanedZh
                ))
            }
        }

        // 4. Turn completion or interruption -> commit line and prepare next subtitle ID
        let turnComplete = (serverContent["turnComplete"] as? Bool) == true
        let generationComplete = (serverContent["generationComplete"] as? Bool) == true
        let interrupted = (serverContent["interrupted"] as? Bool) == true

        if turnComplete || generationComplete || interrupted {
            let finalZh = activeTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalEn = activeOriginalText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !finalZh.isEmpty {
                onEvent?(.completedEntry(id: activeEntryID, original: finalEn, translated: finalZh))
            }
            activeEntryID = UUID()
            activeTranslatedText = ""
            activeOriginalText = ""
        }
    }

    private func receiveWithTimeout(task: URLSessionWebSocketTask, seconds: Double) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask {
                try await task.receive()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw CloudEngineError.malformedResponse("连接 Gemini Live 超时，请确认代理节点支持 Google 服务。")
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    // MARK: - Static Helpers & Live Model Discovery

    static func stripModelsPrefix(_ name: String) -> String {
        name.hasPrefix("models/") ? String(name.dropFirst("models/".count)) : name
    }

    static func buildLiveWebSocketURL(baseURL: String, apiKey: String) throws -> URL {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }
        if normalized.isEmpty {
            normalized = "https://generativelanguage.googleapis.com"
        }

        if normalized.hasPrefix("https://") {
            normalized = "wss://" + normalized.dropFirst("https://".count)
        } else if normalized.hasPrefix("http://") {
            normalized = "ws://" + normalized.dropFirst("http://".count)
        } else if !normalized.hasPrefix("wss://") && !normalized.hasPrefix("ws://") {
            normalized = "wss://" + normalized
        }

        let endpoint: String
        if normalized.contains("BidiGenerateContent") {
            endpoint = normalized
        } else {
            endpoint = "\(normalized)/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        }

        var comps = URLComponents(string: endpoint)
        var items = comps?.queryItems ?? []
        if !items.contains(where: { $0.name == "key" }) {
            items.append(URLQueryItem(name: "key", value: apiKey))
        }
        comps?.queryItems = items
        guard let url = comps?.url else {
            throw CloudEngineError.invalidURL(endpoint)
        }
        return url
    }

    static func buildSetupJSON(
        model: String,
        instructions: String,
        useAudioModality: Bool,
        includeLatencyHints: Bool = false
    ) throws -> String {
        let modelPath = model.hasPrefix("models/") ? model : "models/\(model)"
        var genConfig: [String: Any] = [
            "responseModalities": useAudioModality ? ["AUDIO"] : ["TEXT"]
        ]
        if includeLatencyHints {
            genConfig["thinkingConfig"] = ["thinkingBudget": 0]
        }

        var setup: [String: Any] = [
            "model": modelPath,
            "generationConfig": genConfig,
            "systemInstruction": [
                "parts": [
                    ["text": instructions]
                ]
            ],
            "inputAudioTranscription": [:] as [String: Any]
        ]

        if includeLatencyHints {
            setup["realtimeInputConfig"] = [
                "automaticActivityDetection": [
                    "disabled": false,
                    "startOfSpeechSensitivity": "START_SENSITIVITY_HIGH",
                    "endOfSpeechSensitivity": "END_SENSITIVITY_HIGH",
                    "prefixPaddingMs": 100,
                    "silenceDurationMs": 220
                ]
            ]
        }

        if useAudioModality {
            setup["outputAudioTranscription"] = [:] as [String: Any]
        }

        let payload: [String: Any] = ["setup": setup]
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let str = String(data: data, encoding: .utf8) else {
            throw CloudEngineError.malformedResponse("无法编码 Gemini Live setup 请求")
        }
        return str
    }

    static func extractText(from message: URLSessionWebSocketTask.Message) -> String? {
        switch message {
        case .string(let s):
            return s
        case .data(let d):
            return String(data: d, encoding: .utf8)
        @unknown default:
            return nil
        }
    }

    /// Queries `/v1beta/models` and returns all model IDs supporting `bidiGenerateContent`.
    static func discoverLiveModels(baseURL: String, apiKey: String) async throws -> [String] {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.isEmpty { base = "https://generativelanguage.googleapis.com" }

        guard let url = URL(string: "\(base)/v1beta/models?key=\(apiKey)&pageSize=200") else {
            throw CloudEngineError.invalidURL(base)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudEngineError.malformedResponse("无法连接 Google API 服务器")
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else {
            return []
        }

        var liveIDs: [String] = []
        for m in models {
            guard let name = m["name"] as? String,
                  let methods = m["supportedGenerationMethods"] as? [String],
                  methods.contains("bidiGenerateContent") else {
                continue
            }
            liveIDs.append(stripModelsPrefix(name))
        }
        return liveIDs
    }

    static func pickBestLiveModel(from models: [String]) -> String? {
        guard !models.isEmpty else { return nil }
        let scored = models.sorted { a, b in
            rankLiveModel(a) < rankLiveModel(b)
        }
        return scored.first
    }

    private static func rankLiveModel(_ id: String) -> Int {
        let lower = id.lowercased()
        // Prefer dedicated translate or fast flash live models without heavy thinking overhead
        if lower.contains("live-translate") { return 1 }
        if lower.contains("thinking") { return 50 }
        if lower.contains("2.5-flash") && lower.contains("native-audio") && !lower.contains("dialog") { return 2 }
        if lower.contains("2.5-flash") && lower.contains("live") { return 3 }
        if lower.contains("2.5-flash") && lower.contains("native-audio") { return 4 }
        if lower.contains("flash") && lower.contains("live") { return 5 }
        if lower.contains("live") { return 6 }
        if lower.contains("2.0-flash") { return 10 }
        return 20
    }

    /// Lightweight end-to-end connection test for the "测试连接" button in Gemini Live mode.
    static func testLiveConnection(config: AppConfig) async -> Result<(model: String, discovered: [String]), Error> {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }

        do {
            let discovered = try await discoverLiveModels(baseURL: config.effectiveBaseURL, apiKey: key)
            let userModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetModel: String
            if !userModel.isEmpty && userModel.lowercased().contains("gemini") {
                targetModel = stripModelsPrefix(userModel)
            } else if let best = pickBestLiveModel(from: discovered) {
                targetModel = best
            } else {
                return .failure(CloudEngineError.malformedResponse("未查到支持实时语音流的 Gemini 模型，可切换为「分段直译」模式。"))
            }

            // Perform real WebSocket handshake check
            let engine = GeminiLiveEngine()
            var testConfig = config
            testConfig.model = targetModel
            try await engine.start(config: testConfig) { _ in }
            await engine.stop()
            return .success((targetModel, discovered))
        } catch {
            return .failure(error)
        }
    }
}
