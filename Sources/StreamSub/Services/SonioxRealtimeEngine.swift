import Foundation

/// Soniox Real-Time Speech Translation WebSocket engine (`wss://stt-rt.soniox.com/transcribe-websocket`).
/// Supports 60+ languages auto-identification (including mid-sentence language switching),
/// sub-second token streaming (~$0.18/hr), semantic endpoint detection, keepalive, and auto-reconnect.
final class SonioxRealtimeEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 16000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?

    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var isStopped = false

    private let stateQueue = DispatchQueue(label: "com.streamsub.soniox.state")
    private var audioSendBuffer = Data()
    private var lastAudioSentAt: Date = Date()
    private var activeModel: String = "stt-rt-v6"
    private var useMinimalLatencyParams = false

    // Adaptive low-latency finalize state (protected by stateQueue)
    private var hasPendingNonFinalOrig = false
    private var nonFinalStartedAt: Date? = nil
    private var lastFinalTransAt: Date = .distantPast
    private var lastFinalizeSentAt: Date = .distantPast
    private var localSpeechActiveMs: Double = 0
    private var localSilenceAfterSpeechMs: Double = 0

    // Rolling token accumulators for the current live subtitle line
    private var activeEntryID = UUID()
    private var finalOriginal = ""
    private var finalTranslation = ""
    private var nonFinalOriginal = ""
    private var nonFinalTranslation = ""

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudEngineError.missingAPIKey }

        self.config = config
        self.onEvent = onEvent
        self.isStopped = false
        self.useMinimalLatencyParams = false

        let userModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeModel = userModel.isEmpty ? CloudProvider.sonioxRealtime.defaultModel : userModel

        try await openSocket(model: activeModel)
        startKeepaliveLoop()
        onEvent(.connected)
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        let pcm16 = SystemAudioCapture.floatToPCM16Data(chunk.samples)
        let chunkMs = Double(chunk.samples.count) * 1000.0 / Double(max(1, chunk.sampleRate))
        let rms = chunk.rmsLevel

        stateQueue.async { [weak self] in
            guard let self, !self.isStopped, let ws = self.webSocketTask else { return }
            self.audioSendBuffer.append(pcm16)
            // Send ~40ms raw PCM16 binary frames (16000 Hz * 2 bytes * 0.04s = 1280 bytes)
            guard self.audioSendBuffer.count >= 1280 else { return }
            let packet = self.audioSendBuffer
            self.audioSendBuffer.removeAll(keepingCapacity: true)
            let now = Date()
            self.lastAudioSentAt = now
            ws.send(.data(packet)) { _ in }

            // Adaptive low-latency finalize in ultraLow mode:
            // Forces Soniox to flush translated Chinese right on brief 240ms pauses OR during nonstop 1.8s rants
            guard self.config.latencyMode == .ultraLow else { return }
            let threshold = max(0.005, Float(self.config.vadSensitivity))
            if rms >= threshold {
                self.localSpeechActiveMs += max(40.0, chunkMs)
                self.localSilenceAfterSpeechMs = 0
            } else if self.localSpeechActiveMs > 0 {
                self.localSilenceAfterSpeechMs += max(40.0, chunkMs)
            }

            guard self.hasPendingNonFinalOrig else { return }
            let pauseFlush = self.localSpeechActiveMs >= 280 &&
                self.localSilenceAfterSpeechMs >= 240 &&
                now.timeIntervalSince(self.lastFinalizeSentAt) >= 0.70
            let nonstopFlush: Bool
            if let started = self.nonFinalStartedAt {
                nonstopFlush = now.timeIntervalSince(started) >= 1.80 &&
                    now.timeIntervalSince(self.lastFinalTransAt) >= 1.50 &&
                    now.timeIntervalSince(self.lastFinalizeSentAt) >= 1.55
            } else {
                nonstopFlush = false
            }

            if pauseFlush || nonstopFlush {
                self.lastFinalizeSentAt = now
                self.nonFinalStartedAt = now
                if pauseFlush {
                    self.localSpeechActiveMs = 0
                    self.localSilenceAfterSpeechMs = 0
                }
                let trailing = pauseFlush ? 200 : 150
                ws.send(.string("{\"type\":\"finalize\",\"trailing_silence_ms\":\(trailing)}")) { _ in }
            }
        }
    }

    func stop() async {
        isStopped = true
        keepaliveTask?.cancel()
        keepaliveTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        // Send empty binary frame to gracefully finish Soniox stream before closing
        if let ws = webSocketTask {
            try? await ws.send(.data(Data()))
            ws.cancel(with: .normalClosure, reason: nil)
        }
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    // MARK: - Socket Lifecycle

    private func openSocket(model: String) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let wsURL = try Self.buildWebSocketURL(baseURL: config.effectiveBaseURL)

        var request = URLRequest(url: wsURL)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: request)
        self.session = urlSession
        self.webSocketTask = task
        task.resume()

        let initJSON = try Self.buildInitJSON(config: config, apiKey: key, model: model, minimalLatencyParams: useMinimalLatencyParams)
        try await task.send(.string(initJSON))

        stateQueue.sync {
            self.audioSendBuffer.removeAll(keepingCapacity: true)
            self.lastAudioSentAt = Date()
            self.hasPendingNonFinalOrig = false
            self.nonFinalStartedAt = nil
            self.lastFinalTransAt = .distantPast
            self.lastFinalizeSentAt = .distantPast
            self.localSpeechActiveMs = 0
            self.localSilenceAfterSpeechMs = 0
            self.activeEntryID = UUID()
            self.finalOriginal = ""
            self.finalTranslation = ""
            self.nonFinalOriginal = ""
            self.nonFinalTranslation = ""
        }

        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func startKeepaliveLoop() {
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 12 * 1_000_000_000)
                guard let self, !self.isStopped else { return }
                self.stateQueue.async {
                    guard !self.isStopped, let ws = self.webSocketTask else { return }
                    if Date().timeIntervalSince(self.lastAudioSentAt) >= 10 {
                        ws.send(.string("{\"type\":\"keepalive\"}")) { _ in }
                    }
                }
            }
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        var activeTask = task
        var retryCount = 0
        var fallbackModels = ["stt-rt-v6", "stt-rt-v4", "stt-rt-v3", "stt-rt-preview"].filter { $0 != activeModel }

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

                let action = handleServerMessage(text)
                switch action {
                case .continueReading:
                    continue
                case .rotateSession(let notice):
                    onEvent?(.statusNotice(notice))
                    activeTask.cancel(with: .normalClosure, reason: nil)
                    session?.invalidateAndCancel()
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !isStopped else { return }
                    try await openSocketForReuse(model: activeModel)
                    if let newTask = self.webSocketTask { activeTask = newTask }
                case .retryMinimalParams:
                    useMinimalLatencyParams = true
                    activeTask.cancel(with: .normalClosure, reason: nil)
                    session?.invalidateAndCancel()
                    guard !isStopped else { return }
                    try await openSocketForReuse(model: activeModel)
                    if let newTask = self.webSocketTask { activeTask = newTask }
                case .tryNextModel(let errMsg):
                    if !fallbackModels.isEmpty {
                        let nextModel = fallbackModels.removeFirst()
                        activeModel = nextModel
                        onEvent?(.statusNotice("正在自动切换 Soniox 可用模型：\(nextModel)..."))
                        activeTask.cancel(with: .normalClosure, reason: nil)
                        session?.invalidateAndCancel()
                        try await openSocketForReuse(model: activeModel)
                        if let newTask = self.webSocketTask { activeTask = newTask }
                    } else {
                        onEvent?(.error("Soniox 报错：\(errMsg)"))
                        return
                    }
                case .fatalError(let errMsg):
                    onEvent?(.error("Soniox 报错：\(errMsg)"))
                    return
                }
            } catch {
                guard !isStopped && !Task.isCancelled else { break }
                retryCount += 1
                if retryCount > 5 {
                    onEvent?(.error("Soniox 实时连接中断：\(error.localizedDescription)"))
                    break
                }
                onEvent?(.statusNotice("Soniox 实时连接波动，正在自动重连（第 \(retryCount)/5 次）..."))
                activeTask.cancel(with: .goingAway, reason: nil)
                session?.invalidateAndCancel()
                try? await Task.sleep(nanoseconds: UInt64(min(4, retryCount)) * 800_000_000)
                guard !isStopped && !Task.isCancelled else { break }
                do {
                    try await openSocketForReuse(model: activeModel)
                    if let newTask = self.webSocketTask {
                        activeTask = newTask
                        onEvent?(.statusNotice("已自动重连 Soniox 实时翻译"))
                    }
                } catch {
                    if retryCount >= 5 {
                        onEvent?(.error("Soniox 自动重连失败：\(error.localizedDescription)"))
                        break
                    }
                }
            }
        }
    }

    private func openSocketForReuse(model: String) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let wsURL = try Self.buildWebSocketURL(baseURL: config.effectiveBaseURL)
        var request = URLRequest(url: wsURL)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: request)
        self.session = urlSession
        self.webSocketTask = task
        task.resume()

        let initJSON = try Self.buildInitJSON(config: config, apiKey: key, model: model, minimalLatencyParams: useMinimalLatencyParams)
        try await task.send(.string(initJSON))
        onEvent?(.connected)
    }

    private enum MessageAction {
        case continueReading
        case rotateSession(String)
        case retryMinimalParams
        case tryNextModel(String)
        case fatalError(String)
    }

    private func handleServerMessage(_ text: String) -> MessageAction {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .continueReading
        }

        // Structured Soniox error handling
        if let errCode = json["error_code"] as? Int {
            let errMsg = (json["error_message"] as? String) ?? "未知错误 (\(errCode))"
            let errType = (json["error_type"] as? String) ?? ""
            if errCode == 413 || errType == "max_duration_reached" {
                commitCurrentLine()
                return .rotateSession("Soniox 单次会话已达上限，正在无感续期...")
            }
            if errCode == 400 && !useMinimalLatencyParams &&
                (errMsg.lowercased().contains("endpoint") || errMsg.lowercased().contains("adjustment")) {
                return .retryMinimalParams
            }
            if errCode == 400 && (errMsg.lowercased().contains("model") || errType.contains("model")) {
                return .tryNextModel(errMsg)
            }
            return .fatalError("\(errMsg) (代码 \(errCode))")
        }

        guard let tokens = json["tokens"] as? [[String: Any]] else {
            return .continueReading
        }

        let targetCode = Self.sonioxTargetCode(for: config.targetLanguage)
        var nextNonFinalOrig = ""
        var nextNonFinalTrans = ""
        var hitEndpoint = false
        var gotFinalTranslation = false

        for token in tokens {
            guard let tokText = token["text"] as? String, !tokText.isEmpty else { continue }
            if tokText == "<end>" || tokText == "<fin>" {
                hitEndpoint = true
                continue
            }

            let isFinal = (token["is_final"] as? Bool) ?? false
            let status = (token["translation_status"] as? String) ?? "original"
            let tokLang = (token["language"] as? String)?.lowercased()

            if status == "translation" {
                if isFinal {
                    finalTranslation += tokText
                    gotFinalTranslation = true
                } else {
                    nextNonFinalTrans += tokText
                }
            } else if status == "none", let tokLang, (tokLang == targetCode || tokLang.hasPrefix("\(targetCode)-")) {
                // Speaker is already speaking the target language; Soniox marks these tokens as "none" with language matching targetCode
                if isFinal {
                    finalTranslation += tokText
                    gotFinalTranslation = true
                } else {
                    nextNonFinalTrans += tokText
                }
            } else {
                // "original" foreign speech waiting to be translated: strictly keep in original buffer, NEVER copy into translatedText
                if isFinal {
                    finalOriginal += tokText
                } else {
                    nextNonFinalOrig += tokText
                }
            }
        }

        nonFinalOriginal = nextNonFinalOrig
        nonFinalTranslation = nextNonFinalTrans

        let hasNF = !nextNonFinalOrig.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.hasPendingNonFinalOrig = hasNF
            if hasNF {
                if self.nonFinalStartedAt == nil {
                    self.nonFinalStartedAt = Date()
                }
            } else {
                self.nonFinalStartedAt = nil
            }
            if gotFinalTranslation || hitEndpoint {
                self.lastFinalTransAt = Date()
                if hitEndpoint {
                    self.nonFinalStartedAt = nil
                }
            }
        }

        // Split completed sentences cleanly during nonstop esports commentary
        while let split = SubtitleTextSplitter.extractCompletedSentence(from: finalTranslation) {
            let origSlice = SubtitleTextSplitter.extractMatchingPrefix(from: &finalOriginal)
            onEvent?(.completedEntry(id: activeEntryID, original: origSlice, translated: split.completed))
            finalTranslation = split.remainder
            activeEntryID = UUID()
        }

        if hitEndpoint {
            commitCurrentLine()
        } else {
            let liveTrans = (finalTranslation + nonFinalTranslation).trimmingCharacters(in: .whitespacesAndNewlines)
            let liveOrig = (finalOriginal + nonFinalOriginal).trimmingCharacters(in: .whitespacesAndNewlines)
            if !liveTrans.isEmpty {
                onEvent?(.partialUpdate(
                    id: activeEntryID,
                    original: liveOrig.isEmpty ? nil : liveOrig,
                    translated: liveTrans
                ))
            } else if config.showBilingual && !liveOrig.isEmpty {
                // Only display pending source speech in the original line when bilingual mode is enabled
                onEvent?(.partialUpdate(
                    id: activeEntryID,
                    original: liveOrig,
                    translated: ""
                ))
            }
        }

        return .continueReading
    }

    private func commitCurrentLine() {
        let trans = (finalTranslation + nonFinalTranslation).trimmingCharacters(in: .whitespacesAndNewlines)
        let orig = (finalOriginal + nonFinalOriginal).trimmingCharacters(in: .whitespacesAndNewlines)
        if !trans.isEmpty {
            onEvent?(.completedEntry(id: activeEntryID, original: orig, translated: trans))
        }
        activeEntryID = UUID()
        finalOriginal = ""
        finalTranslation = ""
        nonFinalOriginal = ""
        nonFinalTranslation = ""
    }

    // MARK: - Helpers & Connection Test

    static func buildWebSocketURL(baseURL: String) throws -> URL {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }
        if normalized.isEmpty {
            normalized = "wss://stt-rt.soniox.com/transcribe-websocket"
        }
        if normalized.hasPrefix("https://") {
            normalized = "wss://" + normalized.dropFirst("https://".count)
        } else if normalized.hasPrefix("http://") {
            normalized = "ws://" + normalized.dropFirst("http://".count)
        }
        if !normalized.contains("transcribe-websocket") {
            normalized += "/transcribe-websocket"
        }
        guard let url = URL(string: normalized) else {
            throw CloudEngineError.invalidURL(normalized)
        }
        return url
    }

    static func sonioxTargetCode(for target: TargetLanguage) -> String {
        switch target {
        case .simplifiedChinese, .traditionalChinese:
            return "zh"
        case .english:
            return "en"
        }
    }

    static func buildInitJSON(config: AppConfig, apiKey: String, model: String, minimalLatencyParams: Bool = false) throws -> String {
        var payload: [String: Any] = [
            "api_key": apiKey,
            "model": model,
            "audio_format": "pcm_s16le",
            "sample_rate": 16000,
            "num_channels": 1,
            "enable_language_identification": true,
            "enable_endpoint_detection": true,
            "translation": [
                "type": "one_way",
                "target_language": sonioxTargetCode(for: config.targetLanguage)
            ]
        ]

        if !minimalLatencyParams {
            payload["max_endpoint_delay_ms"] = config.latencyMode == .ultraLow ? 500 : 1200
            if config.latencyMode == .ultraLow {
                payload["endpoint_latency_adjustment_level"] = 3
            }
        }

        if config.sourceLanguage != .auto {
            payload["language_hints"] = [config.sourceLanguage.rawValue]
        }

        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let str = String(data: data, encoding: .utf8) else {
            throw CloudEngineError.malformedResponse("无法编码 Soniox 配置")
        }
        return str
    }

    static func testConnection(config: AppConfig) async -> Result<String, Error> {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }

        let userModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateModels = userModel.isEmpty
            ? ["stt-rt-v6", "stt-rt-v4", "stt-rt-v3", "stt-rt-preview"]
            : [userModel]

        var lastErr: Error = CloudEngineError.malformedResponse("连接 Soniox 失败")

        for model in candidateModels {
            do {
                let wsURL = try buildWebSocketURL(baseURL: config.effectiveBaseURL)
                var req = URLRequest(url: wsURL)
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                let urlSession = URLSession(configuration: .default)
                let task = urlSession.webSocketTask(with: req)
                task.resume()
                defer {
                    task.cancel(with: .normalClosure, reason: nil)
                    urlSession.invalidateAndCancel()
                }

                let initJSON = try buildInitJSON(config: config, apiKey: key, model: model)
                try await task.send(.string(initJSON))
                // Send 100ms silent PCM + empty EOS frame to validate auth & model cleanly
                try await task.send(.data(Data(count: 3200)))
                try await task.send(.data(Data()))

                let msg = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
                    group.addTask { try await task.receive() }
                    group.addTask {
                        try await Task.sleep(nanoseconds: 8_000_000_000)
                        throw CloudEngineError.malformedResponse("连接 Soniox 超时，请检查网络或代理。")
                    }
                    let res = try await group.next()!
                    group.cancelAll()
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
                   let code = obj["error_code"] as? Int {
                    let msgStr = (obj["error_message"] as? String) ?? "错误码 \(code)"
                    lastErr = CloudEngineError.malformedResponse("Soniox 报错 (\(code))：\(msgStr)")
                    if code == 400 && msgStr.lowercased().contains("model") {
                        continue
                    }
                    return .failure(lastErr)
                }

                return .success("连接成功！Soniox 实时语音翻译已打通（模型：\(model)，60+ 语种全自动识别）。")
            } catch {
                lastErr = error
            }
        }

        return .failure(lastErr)
    }
}
