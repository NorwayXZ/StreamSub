import CryptoKit
import Foundation

// MARK: - 1. Zhipu AI (智谱开放平台) GLM-Realtime WebSocket Engine

final class ZhipuGLMRealtimeEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 16000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?

    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var isStopped = false
    private var isReady = false
    private var usedAudioModalityFallback = false
    private var useWavFormat = false
    private var useMinimalVADFallback = false

    private let stateQueue = DispatchQueue(label: "com.streamsub.zhipu.state")
    private var audioSendBuffer: [Float] = []
    private var activeEntryID = UUID()
    private var activeTranslatedText = ""
    private var pendingOriginalText = ""

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudEngineError.missingAPIKey }

        self.config = config
        self.onEvent = onEvent
        self.isStopped = false
        self.isReady = false
        self.usedAudioModalityFallback = false
        self.useWavFormat = false
        self.useMinimalVADFallback = false

        try await openSocket(textOnly: true)
        scheduleSessionRefresh()
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        stateQueue.async { [weak self] in
            guard let self, !self.isStopped, self.isReady, let ws = self.webSocketTask else { return }
            self.audioSendBuffer.append(contentsOf: chunk.samples)
            // Send ~40ms chunks (16000 * 0.04s = 640 float samples) for minimum latency
            guard self.audioSendBuffer.count >= 640 else { return }
            let slice = self.audioSendBuffer
            self.audioSendBuffer.removeAll(keepingCapacity: true)

            let encodedAudio: String
            if self.useWavFormat {
                encodedAudio = SpeechSegmenter.encodeWAV(samples: slice, sampleRate: 16000).base64EncodedString()
            } else {
                encodedAudio = SystemAudioCapture.floatToPCM16Data(slice).base64EncodedString()
            }

            let payload: [String: Any] = [
                "event_id": "evt_\(UUID().uuidString.prefix(8))",
                "client_timestamp": Int(Date().timeIntervalSince1970 * 1000),
                "type": "input_audio_buffer.append",
                "audio": encodedAudio
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let jsonString = String(data: data, encoding: .utf8) {
                ws.send(.string(jsonString)) { _ in }
            }
        }
    }

    func stop() async {
        isStopped = true
        isReady = false
        refreshTask?.cancel()
        refreshTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func openSocket(textOnly: Bool) async throws {
        try await openSocketOnly(textOnly: textOnly)
        guard let task = self.webSocketTask else { return }
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func openSocketOnly(textOnly: Bool) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let wsURL = try Self.buildRealtimeURL(baseURL: config.effectiveBaseURL)

        var req = URLRequest(url: wsURL)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: req)
        self.session = urlSession
        self.webSocketTask = task
        self.isReady = false
        task.resume()

        try await sendSessionUpdate(task: task, model: config.effectiveModel, textOnly: textOnly)
        onEvent?(.connected)
    }

    private func sendSessionUpdate(task: URLSessionWebSocketTask, model: String, textOnly: Bool) async throws {
        var betaFields: [String: Any] = [
            "chat_mode": "audio",
            "auto_search": false
        ]
        if !textOnly {
            betaFields["tts_source"] = "e2e"
        }

        let turnDetection: [String: Any]
        if !useMinimalVADFallback && config.latencyMode == .ultraLow {
            turnDetection = [
                "type": "server_vad",
                "threshold": 0.5,
                "prefix_padding_ms": 150,
                "silence_duration_ms": 240
            ]
        } else {
            turnDetection = ["type": "server_vad"]
        }

        var sessionObj: [String: Any] = [
            "model": model,
            "modalities": textOnly ? ["text"] : ["text", "audio"],
            "instructions": config.buildRealtimeTranslationPrompt(),
            "input_audio_format": useWavFormat ? "wav" : "pcm16",
            "output_audio_format": "pcm",
            "turn_detection": turnDetection,
            "beta_fields": betaFields
        ]
        if !textOnly {
            sessionObj["voice"] = "tongtong"
        }

        let payload: [String: Any] = [
            "event_id": "evt_setup_\(UUID().uuidString.prefix(8))",
            "client_timestamp": Int(Date().timeIntervalSince1970 * 1000),
            "type": "session.update",
            "session": sessionObj
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let str = String(data: data, encoding: .utf8) else { return }
        try await task.send(.string(str))
    }

    private func scheduleSessionRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25 * 60 * 1_000_000_000)
                guard let self, !self.isStopped else { return }
                self.onEvent?(.statusNotice("正在无感续期智谱 GLM 实时流..."))
                self.receiveTask?.cancel()
                self.webSocketTask?.cancel(with: .normalClosure, reason: nil)
                self.session?.invalidateAndCancel()
                do {
                    try await self.openSocket(textOnly: !self.usedAudioModalityFallback)
                } catch {
                    self.onEvent?(.error("智谱 GLM 续期失败：\(error.localizedDescription)"))
                    return
                }
            }
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        var activeTask = task
        var retryCount = 0

        while !isStopped && !Task.isCancelled {
            do {
                let message = try await activeTask.receive()
                retryCount = 0
                let text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                guard let text else { continue }
                await handleServerMessage(text, task: activeTask)
            } catch {
                guard !isStopped && !Task.isCancelled else { break }
                retryCount += 1
                if retryCount > 5 {
                    onEvent?(.error("智谱 GLM 实时连接中断：\(error.localizedDescription)"))
                    break
                }
                onEvent?(.statusNotice("智谱 GLM 连接波动，正在自动重连（第 \(retryCount)/5 次）..."))
                activeTask.cancel(with: .goingAway, reason: nil)
                session?.invalidateAndCancel()
                try? await Task.sleep(nanoseconds: UInt64(min(4, retryCount)) * 900_000_000)
                guard !isStopped && !Task.isCancelled else { break }
                do {
                    try await openSocketOnly(textOnly: !usedAudioModalityFallback)
                    if let newTask = self.webSocketTask {
                        activeTask = newTask
                        onEvent?(.statusNotice("已自动重连智谱 GLM 实时流"))
                    }
                } catch {
                    if retryCount >= 5 {
                        onEvent?(.error("智谱 GLM 重连失败：\(error.localizedDescription)"))
                        break
                    }
                }
            }
        }
    }

    private func handleServerMessage(_ text: String, task: URLSessionWebSocketTask) async {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "session.created":
            break

        case "session.updated":
            stateQueue.sync {
                self.isReady = true
                self.audioSendBuffer.removeAll(keepingCapacity: true)
            }
            onEvent?(.statusNotice("智谱 GLM 实时流已就绪（\(config.effectiveModel)）"))

        case "response.created":
            activeEntryID = UUID()
            activeTranslatedText = ""

        case "response.text.delta", "response.output_text.delta",
             "response.audio_transcript.delta", "response.output_audio_transcript.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                activeTranslatedText += delta
                while let split = SubtitleTextSplitter.extractCompletedSentence(from: activeTranslatedText) {
                    let origSlice = SubtitleTextSplitter.extractMatchingPrefix(from: &pendingOriginalText)
                    onEvent?(.completedEntry(id: activeEntryID, original: origSlice, translated: split.completed))
                    activeTranslatedText = split.remainder
                    activeEntryID = UUID()
                }
                let cleaned = activeTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    onEvent?(.partialUpdate(
                        id: activeEntryID,
                        original: pendingOriginalText.isEmpty ? nil : pendingOriginalText,
                        translated: cleaned
                    ))
                }
            }

        case "response.text.done", "response.output_text.done",
             "response.audio_transcript.done", "response.output_audio_transcript.done":
            let remaining = activeTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !remaining.isEmpty {
                onEvent?(.completedEntry(id: activeEntryID, original: pendingOriginalText, translated: remaining))
            } else if let doneText = ((json["transcript"] as? String) ?? (json["text"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !doneText.isEmpty {
                onEvent?(.completedEntry(id: activeEntryID, original: pendingOriginalText, translated: doneText))
            }
            activeTranslatedText = ""
            pendingOriginalText = ""
            activeEntryID = UUID()

        case "conversation.item.input_audio_transcription.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                pendingOriginalText += delta
            }

        case "conversation.item.input_audio_transcription.completed":
            if let transcript = json["transcript"] as? String {
                let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { pendingOriginalText = cleaned }
            }

        case "error":
            if let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                let lower = msg.lowercased()
                if !usedAudioModalityFallback && (lower.contains("modalit") || lower.contains("audio")) {
                    usedAudioModalityFallback = true
                    try? await sendSessionUpdate(task: task, model: config.effectiveModel, textOnly: false)
                } else if !useWavFormat && lower.contains("pcm16") {
                    useWavFormat = true
                    try? await sendSessionUpdate(task: task, model: config.effectiveModel, textOnly: !usedAudioModalityFallback)
                } else if !useMinimalVADFallback && (lower.contains("vad") || lower.contains("silence") || lower.contains("turn_detection")) {
                    useMinimalVADFallback = true
                    try? await sendSessionUpdate(task: task, model: config.effectiveModel, textOnly: !usedAudioModalityFallback)
                } else {
                    onEvent?(.error("智谱 GLM 实时接口报错：\(msg)"))
                }
            }

        default:
            break
        }
    }

    static func buildRealtimeURL(baseURL: String) throws -> URL {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }
        if normalized.isEmpty {
            normalized = "wss://open.bigmodel.cn/api/paas/v4/realtime"
        }
        if normalized.hasPrefix("https://") {
            normalized = "wss://" + normalized.dropFirst("https://".count)
        } else if normalized.hasPrefix("http://") {
            normalized = "ws://" + normalized.dropFirst("http://".count)
        }
        if !normalized.contains("/realtime") {
            normalized += "/realtime"
        }
        guard let url = URL(string: normalized) else {
            throw CloudEngineError.invalidURL(normalized)
        }
        return url
    }

    static func testConnection(config: AppConfig) async -> Result<String, Error> {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }

        do {
            let wsURL = try buildRealtimeURL(baseURL: config.effectiveBaseURL)
            var req = URLRequest(url: wsURL)
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

            let urlSession = URLSession(configuration: .default)
            let task = urlSession.webSocketTask(with: req)
            task.resume()
            defer {
                task.cancel(with: .normalClosure, reason: nil)
                urlSession.invalidateAndCancel()
            }

            func recvWithTimeout() async throws -> String {
                let msg = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { g in
                    g.addTask { try await task.receive() }
                    g.addTask {
                        try await Task.sleep(nanoseconds: 8_000_000_000)
                        throw CloudEngineError.malformedResponse("连接智谱 GLM 实时接口超时，请检查 API Key 或网络。")
                    }
                    let res = try await g.next()!
                    g.cancelAll()
                    return res
                }
                switch msg {
                case .string(let s): return s
                case .data(let d): return String(data: d, encoding: .utf8) ?? ""
                @unknown default: return ""
                }
            }

            let created = try await recvWithTimeout()
            if let d = created.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let type = obj["type"] as? String, type == "error",
               let err = obj["error"] as? [String: Any],
               let msg = err["message"] as? String {
                return .failure(CloudEngineError.malformedResponse("智谱返回错误：\(msg)"))
            }

            let payload: [String: Any] = [
                "event_id": "evt_test",
                "client_timestamp": Int(Date().timeIntervalSince1970 * 1000),
                "type": "session.update",
                "session": [
                    "model": config.effectiveModel,
                    "modalities": ["text", "audio"],
                    "voice": "tongtong",
                    "input_audio_format": "pcm16",
                    "output_audio_format": "pcm",
                    "turn_detection": ["type": "server_vad"],
                    "beta_fields": ["chat_mode": "audio", "tts_source": "e2e", "auto_search": false]
                ]
            ]
            let pData = try JSONSerialization.data(withJSONObject: payload)
            try await task.send(.string(String(data: pData, encoding: .utf8)!))

            let updated = try await recvWithTimeout()
            if let d = updated.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let type = obj["type"] as? String, type == "error",
               let err = obj["error"] as? [String: Any],
               let msg = err["message"] as? String {
                return .failure(CloudEngineError.malformedResponse("智谱配置报错：\(msg)"))
            }

            return .success("连接成功！智谱 GLM 实时语音流已打通（模型：\(config.effectiveModel)）。")
        } catch {
            return .failure(error)
        }
    }
}

// MARK: - 2. Tencent Cloud (腾讯云) Real-Time Speech Translation Engine

final class TencentRealtimeEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 16000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?

    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var isStopped = false

    private let stateQueue = DispatchQueue(label: "com.streamsub.tencent.state")
    private var audioSendBuffer = Data()
    private var sentenceUUIDMap: [String: UUID] = [:]

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        try Self.validateCredentials(config: config)
        self.config = config
        self.onEvent = onEvent
        self.isStopped = false

        try await openSocket()
        onEvent(.connected)
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        let pcm16 = SystemAudioCapture.floatToPCM16Data(chunk.samples)
        stateQueue.async { [weak self] in
            guard let self, !self.isStopped, let ws = self.webSocketTask else { return }
            self.audioSendBuffer.append(pcm16)
            // Send 80ms slices (2560 bytes @ 16kHz PCM16) in ultraLow mode, 160ms (5120 bytes) in balanced mode
            let targetBytes = self.config.latencyMode == .ultraLow ? 2560 : 5120
            guard self.audioSendBuffer.count >= targetBytes else { return }
            let packet = self.audioSendBuffer
            self.audioSendBuffer.removeAll(keepingCapacity: true)
            ws.send(.data(packet)) { _ in }
        }
    }

    func stop() async {
        isStopped = true
        receiveTask?.cancel()
        receiveTask = nil
        if let ws = webSocketTask {
            try? await ws.send(.string("{\"type\":\"end\"}"))
            ws.cancel(with: .normalClosure, reason: nil)
        }
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func openSocket() async throws {
        try await openSocketOnly()
        guard let task = self.webSocketTask else { return }
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func openSocketOnly() async throws {
        let signedURL = try Self.buildSignedWebSocketURL(config: config)
        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: signedURL)
        self.session = urlSession
        self.webSocketTask = task
        task.resume()

        stateQueue.sync {
            self.audioSendBuffer.removeAll(keepingCapacity: true)
            self.sentenceUUIDMap.removeAll(keepingCapacity: true)
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        var activeTask = task
        var retryCount = 0

        while !isStopped && !Task.isCancelled {
            do {
                let message = try await activeTask.receive()
                retryCount = 0
                let text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                guard let text else { continue }

                if let fatalError = handleServerMessage(text) {
                    onEvent?(.error(fatalError))
                    break
                }
            } catch {
                guard !isStopped && !Task.isCancelled else { break }
                retryCount += 1
                if retryCount > 5 {
                    onEvent?(.error("腾讯云实时翻译连接中断：\(error.localizedDescription)"))
                    break
                }
                onEvent?(.statusNotice("腾讯云连接波动，正在用新 voice_id 自动重连（第 \(retryCount)/5 次）..."))
                activeTask.cancel(with: .goingAway, reason: nil)
                session?.invalidateAndCancel()
                try? await Task.sleep(nanoseconds: UInt64(min(4, retryCount)) * 900_000_000)
                guard !isStopped && !Task.isCancelled else { break }
                do {
                    try await openSocketOnly()
                    if let newTask = self.webSocketTask {
                        activeTask = newTask
                        onEvent?(.statusNotice("已自动重连腾讯云实时翻译"))
                    }
                } catch {
                    if retryCount >= 5 {
                        onEvent?(.error("腾讯云重连失败：\(error.localizedDescription)"))
                        break
                    }
                }
            }
        }
    }

    private func handleServerMessage(_ text: String) -> String? {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let code = (json["code"] as? Int) ?? 0
        if code != 0 {
            let msg = (json["message"] as? String) ?? "错误码 \(code)"
            return "腾讯云实时翻译报错 (\(code))：\(msg)"
        }

        guard let result = json["result"] as? [String: Any] else { return nil }
        let sourceText = ((result["source_text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetText = ((result["target_text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sentenceEnd = (result["sentence_end"] as? Bool) ?? false

        let rawSentenceID: String
        if let s = json["sentence_id"] as? String, !s.isEmpty {
            rawSentenceID = s
        } else if let n = json["sentence_id"] as? Int {
            rawSentenceID = String(n)
        } else {
            rawSentenceID = "current"
        }

        let entryID: UUID
        if let existing = sentenceUUIDMap[rawSentenceID] {
            entryID = existing
        } else {
            let created = UUID()
            sentenceUUIDMap[rawSentenceID] = created
            entryID = created
        }

        if sentenceEnd {
            if !targetText.isEmpty {
                onEvent?(.completedEntry(id: entryID, original: sourceText, translated: targetText))
            }
            sentenceUUIDMap.removeValue(forKey: rawSentenceID)
        } else if !targetText.isEmpty {
            onEvent?(.partialUpdate(
                id: entryID,
                original: sourceText.isEmpty ? nil : sourceText,
                translated: targetText
            ))
        } else if config.showBilingual && !sourceText.isEmpty {
            onEvent?(.partialUpdate(
                id: entryID,
                original: sourceText,
                translated: ""
            ))
        }

        return nil
    }

    // MARK: - Signature & URL Builder (matches TencentCloud/tencentcloud-speech-sdk-python)

    static func validateCredentials(config: AppConfig) throws {
        let appID = config.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretID = config.secretID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if appID.isEmpty {
            throw CloudEngineError.malformedResponse("请填写腾讯云 AppID（纯数字，在腾讯云控制台右上角账号信息中查看）。")
        }
        if secretID.isEmpty || secretKey.isEmpty {
            throw CloudEngineError.malformedResponse("请填写腾讯云 SecretId 与 SecretKey。")
        }
    }

    static func tencentSourceCode(for source: SourceLanguage) -> String {
        switch source {
        case .auto, .english: return "en"
        case .spanish: return "es"
        case .italian: return "it"
        case .german: return "de"
        case .french: return "fr"
        case .portuguese: return "pt"
        case .russian: return "ru"
        case .japanese: return "ja"
        case .korean: return "ko"
        case .chinese: return "zh"
        }
    }

    static func tencentTargetCode(for target: TargetLanguage) -> String {
        switch target {
        case .simplifiedChinese, .traditionalChinese: return "zh"
        case .english: return "en"
        }
    }

    static func buildSignedWebSocketURL(config: AppConfig) throws -> URL {
        try validateCredentials(config: config)
        let appID = config.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretID = config.secretID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let transModel = config.effectiveModel

        let now = Int(Date().timeIntervalSince1970)
        let expired = now + 24 * 60 * 60
        let nonce = String(Int.random(in: 100000...999999999))
        let voiceID = UUID().uuidString.lowercased()

        let params: [(String, String)] = [
            ("expired", String(expired)),
            ("nonce", nonce),
            ("secretid", secretID),
            ("source", tencentSourceCode(for: config.sourceLanguage)),
            ("target", tencentTargetCode(for: config.targetLanguage)),
            ("timestamp", String(now)),
            ("trans_model", transModel),
            ("voice_format", "1"),
            ("voice_id", voiceID)
        ].sorted { $0.0 < $1.0 }

        let queryString = params.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let hostAndPath = "asr.cloud.tencent.com/asr/speech_translate/\(appID)"
        let signSource = "\(hostAndPath)?\(queryString)"

        // HMAC-SHA1 + Base64 + strict URL encoding (+, /, =)
        let keyData = SymmetricKey(data: Data(secretKey.utf8))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(signSource.utf8), using: keyData)
        let base64Sig = Data(mac).base64EncodedString()
        let encodedSig = Self.rfc3986Encode(base64Sig)

        let fullURLStr = "wss://\(hostAndPath)?\(queryString)&signature=\(encodedSig)"
        guard let url = URL(string: fullURLStr) else {
            throw CloudEngineError.invalidURL(fullURLStr)
        }
        return url
    }

    private static func rfc3986Encode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    static func testConnection(config: AppConfig) async -> Result<String, Error> {
        do {
            let signedURL = try buildSignedWebSocketURL(config: config)
            let urlSession = URLSession(configuration: .default)
            let task = urlSession.webSocketTask(with: signedURL)
            task.resume()
            defer {
                task.cancel(with: .normalClosure, reason: nil)
                urlSession.invalidateAndCancel()
            }

            // Send 200ms silent PCM + end signal to verify signature and Tencent service enablement
            try await task.send(.data(Data(count: 6400)))
            try await task.send(.string("{\"type\":\"end\"}"))

            let msg = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { g in
                g.addTask { try await task.receive() }
                g.addTask {
                    try await Task.sleep(nanoseconds: 8_000_000_000)
                    throw CloudEngineError.malformedResponse("连接腾讯云超时，请检查网络或密钥。")
                }
                let res = try await g.next()!
                g.cancelAll()
                return res
            }

            let text: String
            switch msg {
            case .string(let s): text = s
            case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
            @unknown default: text = ""
            }

            if let d = text.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let code = obj["code"] as? Int, code != 0 {
                let errMsg = (obj["message"] as? String) ?? "错误码 \(code)"
                return .failure(CloudEngineError.malformedResponse("腾讯云校验失败 (\(code))：\(errMsg)"))
            }

            return .success("连接成功！腾讯云实时语音翻译已打通（模型：\(config.effectiveModel)）。")
        } catch {
            return .failure(error)
        }
    }
}
