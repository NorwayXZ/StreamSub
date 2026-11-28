import Foundation

// MARK: - 1. StepFun (阶跃星辰) StepAudio Realtime WebSocket Engine

final class StepFunRealtimeEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 24000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?

    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var isStopped = false
    private var usedAudioModalityFallback = false

    private let stateQueue = DispatchQueue(label: "com.streamsub.stepfun.state")
    private var audioSendBuffer = Data()
    private var preRollPCM = Data()
    private var inSpeechSegment = false
    private var sentAudioMsSinceCommit: Double = 0
    private var speechMsSinceCommit: Double = 0
    private var silenceMs: Double = 0
    private var microDipMs: Double = 0
    private var isResponseInFlight = false
    private var responseStartedAt: Date = .distantPast
    private var pendingResponseCreate = false
    private var activeEntryID = UUID()
    private var activeTranslatedText = ""
    private var pendingOriginalText = ""

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudEngineError.missingAPIKey }

        self.config = config
        self.onEvent = onEvent
        self.isStopped = false
        self.usedAudioModalityFallback = false
        resetLocalVADState()

        try await openSocket(textOnly: true)
        scheduleSessionRefresh()
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
    }

    private func resetLocalVADState() {
        stateQueue.sync {
            audioSendBuffer.removeAll(keepingCapacity: true)
            preRollPCM.removeAll(keepingCapacity: true)
            inSpeechSegment = false
            sentAudioMsSinceCommit = 0
            speechMsSinceCommit = 0
            silenceMs = 0
            microDipMs = 0
            isResponseInFlight = false
            responseStartedAt = .distantPast
            pendingResponseCreate = false
        }
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        let pcm16 = SystemAudioCapture.floatToPCM16Data(chunk.samples)
        let chunkMs = Double(chunk.samples.count) * 1000.0 / Double(max(1, chunk.sampleRate))
        let rms = chunk.rmsLevel

        stateQueue.async { [weak self] in
            guard let self, !self.isStopped, let ws = self.webSocketTask else { return }

            if self.config.latencyMode == .balanced {
                // Balanced mode: rely on tuned server_vad with 40ms low-latency framing (1920 bytes @ 24kHz)
                self.audioSendBuffer.append(pcm16)
                guard self.audioSendBuffer.count >= 1920 else { return }
                let packet = self.audioSendBuffer
                self.audioSendBuffer.removeAll(keepingCapacity: true)
                self.sendAudioPacketLocked(packet, ws: ws)
                return
            }

            // Ultra-Low Latency mode: local fast VAD + mid-speech anti-rant slicer
            // Cuts StepFun latency from ~6.2s (waiting for speaker to finish + 1s server VAD) down to ~2.5s mid-speech!
            let threshold = max(0.005, Float(self.config.vadSensitivity))
            let isVoice = rms >= threshold
            let maxPreRollBytes = 9600 // 200ms @ 24kHz PCM16

            if !self.inSpeechSegment {
                self.preRollPCM.append(pcm16)
                if self.preRollPCM.count > maxPreRollBytes {
                    self.preRollPCM.removeFirst(self.preRollPCM.count - maxPreRollBytes)
                }
                guard isVoice else { return }
                self.inSpeechSegment = true
                self.silenceMs = 0
                self.microDipMs = 0
                self.speechMsSinceCommit = chunkMs
                if !self.preRollPCM.isEmpty {
                    self.audioSendBuffer.append(self.preRollPCM)
                    self.preRollPCM.removeAll(keepingCapacity: true)
                }
            } else {
                self.audioSendBuffer.append(pcm16)
                if isVoice {
                    self.speechMsSinceCommit += chunkMs
                    self.silenceMs = 0
                    if rms < threshold * 1.35 {
                        self.microDipMs += chunkMs
                    } else {
                        self.microDipMs = 0
                    }
                } else {
                    self.silenceMs += chunkMs
                    self.microDipMs += chunkMs
                }
            }

            // Stream 40ms packets immediately (1920 bytes @ 24kHz PCM16)
            if self.audioSendBuffer.count >= 1920 {
                let packet = self.audioSendBuffer
                self.audioSendBuffer.removeAll(keepingCapacity: true)
                self.sendAudioPacketLocked(packet, ws: ws)
                self.sentAudioMsSinceCommit += Double(packet.count) / 48.0
            }

            // Trigger commit on fast 220ms pause, or mid-speech micro-dip after 1.7s, or hard 2.4s cap
            let hasEnoughAudio = self.sentAudioMsSinceCommit >= 360 && self.speechMsSinceCommit >= 240
            let pauseTrigger = hasEnoughAudio && self.silenceMs >= 220
            let midDipTrigger = hasEnoughAudio && self.speechMsSinceCommit >= 1700 && self.microDipMs >= 80
            let hardCapTrigger = hasEnoughAudio && self.speechMsSinceCommit >= 2400

            if pauseTrigger || midDipTrigger || hardCapTrigger {
                if !self.audioSendBuffer.isEmpty {
                    let tail = self.audioSendBuffer
                    self.audioSendBuffer.removeAll(keepingCapacity: true)
                    self.sendAudioPacketLocked(tail, ws: ws)
                    self.sentAudioMsSinceCommit += Double(tail.count) / 48.0
                }
                self.commitAndRequestResponseLocked(ws: ws)
                self.sentAudioMsSinceCommit = 0
                self.speechMsSinceCommit = 0
                self.silenceMs = 0
                self.microDipMs = 0
                if pauseTrigger {
                    self.inSpeechSegment = false
                }
            }
        }
    }

    private func sendAudioPacketLocked(_ packet: Data, ws: URLSessionWebSocketTask) {
        let payload: [String: Any] = [
            "type": "input_audio_buffer.append",
            "audio": packet.base64EncodedString()
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let jsonString = String(data: data, encoding: .utf8) {
            ws.send(.string(jsonString)) { _ in }
        }
    }

    private func commitAndRequestResponseLocked(ws: URLSessionWebSocketTask) {
        ws.send(.string("{\"type\":\"input_audio_buffer.commit\"}")) { _ in }
        // Safety release in case a response.done frame was ever lost
        if isResponseInFlight && Date().timeIntervalSince(responseStartedAt) > 4.5 {
            isResponseInFlight = false
        }
        if !isResponseInFlight {
            isResponseInFlight = true
            responseStartedAt = Date()
            ws.send(.string("{\"type\":\"response.create\"}")) { _ in }
        } else {
            pendingResponseCreate = true
        }
    }

    func stop() async {
        isStopped = true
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
        try await openSocketWithoutReceiveLoop(textOnly: textOnly)
        guard let task = self.webSocketTask else { return }
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func openSocketWithoutReceiveLoop(textOnly: Bool) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.effectiveModel
        let wsURL = try Self.buildRealtimeURL(baseURL: config.effectiveBaseURL, model: model)

        var req = URLRequest(url: wsURL)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: req)
        self.session = urlSession
        self.webSocketTask = task
        task.resume()

        try await sendSessionUpdate(task: task, model: model, textOnly: textOnly)
        resetLocalVADState()
        onEvent?(.connected)
    }

    private func sendSessionUpdate(task: URLSessionWebSocketTask, model: String, textOnly: Bool) async throws {
        let turnDetectionValue: Any = config.latencyMode == .ultraLow
            ? NSNull()
            : [
                "type": "server_vad",
                "threshold": 0.5,
                "prefix_padding_ms": 150,
                "silence_duration_ms": 350
            ]

        var sessionObj: [String: Any] = [
            "model": model,
            "modalities": textOnly ? ["text"] : ["text", "audio"],
            "instructions": config.buildRealtimeTranslationPrompt(),
            "input_audio_format": "pcm16",
            "output_audio_format": "pcm16",
            "turn_detection": turnDetectionValue
        ]
        if !textOnly {
            sessionObj["voice"] = "qingchunshaonv"
        }

        let payload: [String: Any] = [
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
                self.onEvent?(.statusNotice("正在无感续期阶跃星辰实时流..."))
                self.receiveTask?.cancel()
                self.webSocketTask?.cancel(with: .normalClosure, reason: nil)
                self.session?.invalidateAndCancel()
                do {
                    try await self.openSocket(textOnly: !self.usedAudioModalityFallback)
                } catch {
                    self.onEvent?(.error("阶跃星辰自动续期失败：\(error.localizedDescription)"))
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
                    onEvent?(.error("阶跃星辰实时连接中断：\(error.localizedDescription)"))
                    break
                }
                onEvent?(.statusNotice("阶跃星辰连接波动，正在自动重连（第 \(retryCount)/5 次）..."))
                activeTask.cancel(with: .goingAway, reason: nil)
                session?.invalidateAndCancel()
                try? await Task.sleep(nanoseconds: UInt64(min(4, retryCount)) * 900_000_000)
                guard !isStopped && !Task.isCancelled else { break }
                do {
                    try await openSocketWithoutReceiveLoop(textOnly: !usedAudioModalityFallback)
                    if let newTask = self.webSocketTask {
                        activeTask = newTask
                        onEvent?(.statusNotice("已自动重连阶跃星辰实时流"))
                    }
                } catch {
                    if retryCount >= 5 {
                        onEvent?(.error("阶跃星辰重连失败：\(error.localizedDescription)"))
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
            // StepFun emits cumulative partial transcripts in `delta` (not single-word increments)
            if let delta = json["delta"] as? String {
                let cleaned = delta.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    pendingOriginalText = cleaned
                }
            }

        case "conversation.item.input_audio_transcription.completed":
            if let transcript = json["transcript"] as? String {
                let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { pendingOriginalText = cleaned }
            }

        case "response.done":
            stateQueue.async { [weak self] in
                guard let self, !self.isStopped else { return }
                self.isResponseInFlight = false
                if self.pendingResponseCreate, let ws = self.webSocketTask {
                    self.pendingResponseCreate = false
                    self.isResponseInFlight = true
                    self.responseStartedAt = Date()
                    ws.send(.string("{\"type\":\"response.create\"}")) { _ in }
                }
            }

        case "error":
            stateQueue.async { [weak self] in
                self?.isResponseInFlight = false
            }
            if let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                let lower = msg.lowercased()
                // Ignore benign empty-commit / race notices during fast local VAD slicing
                if lower.contains("buffer too small") || lower.contains("commit_empty") || lower.contains("already has an active response") {
                    return
                }
                // If model requires audio modality alongside text, automatically retry with ["text", "audio"]
                if !usedAudioModalityFallback && (lower.contains("modalit") || lower.contains("audio")) {
                    usedAudioModalityFallback = true
                    try? await sendSessionUpdate(task: task, model: config.effectiveModel, textOnly: false)
                } else {
                    onEvent?(.error("阶跃星辰实时接口报错：\(msg)"))
                }
            }

        default:
            break
        }
    }

    static func buildRealtimeURL(baseURL: String, model: String) throws -> URL {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }
        if normalized.isEmpty { normalized = "https://api.stepfun.com/v1" }

        if normalized.hasPrefix("https://") {
            normalized = "wss://" + normalized.dropFirst("https://".count)
        } else if normalized.hasPrefix("http://") {
            normalized = "ws://" + normalized.dropFirst("http://".count)
        } else if !normalized.hasPrefix("wss://") && !normalized.hasPrefix("ws://") {
            normalized = "wss://" + normalized
        }

        let endpoint: String
        if normalized.hasSuffix("/realtime") {
            endpoint = normalized
        } else if normalized.hasSuffix("/v1") {
            endpoint = normalized + "/realtime"
        } else {
            endpoint = normalized + "/v1/realtime"
        }

        var comps = URLComponents(string: endpoint)
        comps?.queryItems = [URLQueryItem(name: "model", value: model)]
        guard let url = comps?.url else {
            throw CloudEngineError.invalidURL(endpoint)
        }
        return url
    }

    static func testConnection(config: AppConfig) async -> Result<String, Error> {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }

        var base = config.effectiveBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasPrefix("wss://") { base = "https://" + base.dropFirst(6) }
        if base.hasSuffix("/realtime") { base = String(base.dropLast("/realtime".count)) }

        guard let url = URL(string: "\(base)/models") else {
            return .failure(CloudEngineError.invalidURL(base))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(CloudEngineError.malformedResponse("网络无响应"))
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? ""))
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["data"] is [[String: Any]] else {
                return .failure(CloudEngineError.malformedResponse("返回格式异常，请确认地址为 https://api.stepfun.com/v1"))
            }
            return .success("连接成功！阶跃星辰 API Key 校验通过，可以开始实时翻译。")
        } catch {
            return .failure(error)
        }
    }
}

// MARK: - 2. Alibaba Cloud DashScope (阿里云百炼 · 通义千问实时同传) Engine

final class AlibabaLiveTranslateEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 16000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?

    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var isStopped = false
    private var isSessionReady = false
    private var usedAudioModalityFallback = false

    private let stateQueue = DispatchQueue(label: "com.streamsub.alibaba.state")
    private var audioSendBuffer = Data()
    private var activeEntryID = UUID()
    private var activeTranslatedText = ""
    private var pendingOriginalText = ""

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudEngineError.missingAPIKey }

        self.config = config
        self.onEvent = onEvent
        self.isStopped = false
        self.isSessionReady = false
        self.usedAudioModalityFallback = false

        try await openAndHandshake(textOnly: true)
        scheduleSessionRefresh()
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        let pcm16 = SystemAudioCapture.floatToPCM16Data(chunk.samples)
        stateQueue.async { [weak self] in
            guard let self, !self.isStopped, self.isSessionReady, let ws = self.webSocketTask else { return }
            self.audioSendBuffer.append(pcm16)
            // Send ~40ms 16kHz mono PCM16 frames (16000 * 2 * 0.04 = 1280 bytes) for minimum latency
            guard self.audioSendBuffer.count >= 1280 else { return }
            let packet = self.audioSendBuffer
            self.audioSendBuffer.removeAll(keepingCapacity: true)

            let payload: [String: Any] = [
                "event_id": "evt_\(UUID().uuidString.prefix(8))",
                "type": "input_audio_buffer.append",
                "audio": packet.base64EncodedString()
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let jsonString = String(data: data, encoding: .utf8) {
                ws.send(.string(jsonString)) { _ in }
            }
        }
    }

    func stop() async {
        isStopped = true
        isSessionReady = false
        refreshTask?.cancel()
        refreshTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func openAndHandshake(textOnly: Bool) async throws {
        try await openSocketOnly(textOnly: textOnly)
        guard let task = self.webSocketTask else { return }
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func openSocketOnly(textOnly: Bool) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.effectiveModel
        let wsURL = try Self.buildRealtimeURL(baseURL: config.effectiveBaseURL, model: model)

        var req = URLRequest(url: wsURL)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: req)
        self.session = urlSession
        self.webSocketTask = task
        self.isSessionReady = false
        task.resume()

        try await sendSessionUpdate(task: task, model: model, textOnly: textOnly)
        onEvent?(.connected)
    }

    private func sendSessionUpdate(task: URLSessionWebSocketTask, model: String, textOnly: Bool) async throws {
        let isLiveTranslate = model.lowercased().contains("livetranslate")
        let targetCode = Self.dashScopeTargetCode(for: config.targetLanguage)
        let mods = textOnly ? ["text"] : ["text", "audio"]

        var sessionObj: [String: Any] = [
            "output_modalities": mods,
            "modalities": mods,
            "input_audio_format": "pcm"
        ]

        if isLiveTranslate {
            sessionObj["translation"] = [
                "language": targetCode
            ]
            if !textOnly {
                sessionObj["voice"] = "Tina"
            }
        } else {
            // Qwen-Omni-Realtime general multimodal model
            sessionObj["instructions"] = config.buildTranslationSystemPrompt()
            sessionObj["turn_detection"] = ["type": "server_vad"]
            if !textOnly {
                sessionObj["voice"] = "Cherry"
            }
        }

        let payload: [String: Any] = [
            "event_id": "evt_setup_\(UUID().uuidString.prefix(6))",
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
                self.onEvent?(.statusNotice("正在无感续期阿里云通义同传连接..."))
                self.receiveTask?.cancel()
                self.webSocketTask?.cancel(with: .normalClosure, reason: nil)
                self.session?.invalidateAndCancel()
                do {
                    try await self.openAndHandshake(textOnly: !self.usedAudioModalityFallback)
                } catch {
                    self.onEvent?(.error("阿里云同传自动续期失败：\(error.localizedDescription)"))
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
                    onEvent?(.error("阿里云通义同传连接中断：\(error.localizedDescription)"))
                    break
                }
                onEvent?(.statusNotice("阿里云同传连接波动，正在自动重连（第 \(retryCount)/5 次）..."))
                activeTask.cancel(with: .goingAway, reason: nil)
                session?.invalidateAndCancel()
                try? await Task.sleep(nanoseconds: UInt64(min(4, retryCount)) * 900_000_000)
                guard !isStopped && !Task.isCancelled else { break }
                do {
                    try await openSocketOnly(textOnly: !usedAudioModalityFallback)
                    if let newTask = self.webSocketTask {
                        activeTask = newTask
                        onEvent?(.statusNotice("已自动重连阿里云通义同传"))
                    }
                } catch {
                    if retryCount >= 5 {
                        onEvent?(.error("阿里云同传重连失败：\(error.localizedDescription)"))
                        break
                    }
                }
            }
        }
    }

    private func handleServerMessage(_ text: String, task: URLSessionWebSocketTask) async {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        // DashScope top-level error payload (e.g. {"code":"InvalidParameter","message":"Model not exist."})
        if let code = json["code"] as? String, let msg = json["message"] as? String {
            onEvent?(.error("阿里云通义同传报错 (\(code))：\(msg)"))
            return
        }

        guard let type = json["type"] as? String else { return }

        switch type {
        case "session.created":
            break

        case "session.updated":
            stateQueue.sync {
                self.isSessionReady = true
                self.audioSendBuffer.removeAll(keepingCapacity: true)
            }
            onEvent?(.statusNotice("阿里云通义同传已就绪（\(config.effectiveModel)）"))

        case "response.created":
            activeEntryID = UUID()
            activeTranslatedText = ""

        case "response.text.delta", "response.output_text.delta",
             "response.audio_transcript.delta", "response.output_audio_transcript.delta":
            let delta = (json["delta"] as? String) ?? (json["stash"] as? String) ?? ""
            if !delta.isEmpty {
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

        case "response.inference_unit_finished",
             "response.text.done", "response.output_text.done",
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

        case "conversation.item.input_audio_transcription.text":
            let txt = (json["text"] as? String) ?? (json["stash"] as? String) ?? ""
            let cleaned = txt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                pendingOriginalText = cleaned
            }

        case "conversation.item.input_audio_transcription.completed":
            if let transcript = json["transcript"] as? String {
                let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { pendingOriginalText = cleaned }
            }

        case "error":
            if let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                if !usedAudioModalityFallback && (msg.lowercased().contains("modalit") || msg.lowercased().contains("audio")) {
                    usedAudioModalityFallback = true
                    try? await sendSessionUpdate(task: task, model: config.effectiveModel, textOnly: false)
                } else {
                    onEvent?(.error("阿里云通义同传报错：\(msg)"))
                }
            }

        default:
            break
        }
    }

    static func dashScopeTargetCode(for target: TargetLanguage) -> String {
        switch target {
        case .simplifiedChinese, .traditionalChinese:
            return "zh"
        case .english:
            return "en"
        }
    }

    static func buildRealtimeURL(baseURL: String, model: String) throws -> URL {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }
        if normalized.isEmpty {
            normalized = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
        }

        if normalized.hasPrefix("https://") {
            normalized = "wss://" + normalized.dropFirst("https://".count)
        } else if normalized.hasPrefix("http://") {
            normalized = "ws://" + normalized.dropFirst("http://".count)
        } else if !normalized.hasPrefix("wss://") && !normalized.hasPrefix("ws://") {
            normalized = "wss://" + normalized
        }

        let endpoint: String
        if normalized.contains("/realtime") {
            endpoint = normalized
        } else {
            endpoint = normalized + "/api-ws/v1/realtime"
        }

        var comps = URLComponents(string: endpoint)
        var items = comps?.queryItems ?? []
        if !items.contains(where: { $0.name == "model" }) {
            items.append(URLQueryItem(name: "model", value: model))
        }
        comps?.queryItems = items
        guard let url = comps?.url else {
            throw CloudEngineError.invalidURL(endpoint)
        }
        return url
    }

    static func testConnection(config: AppConfig) async -> Result<String, Error> {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }

        let model = config.effectiveModel
        do {
            let wsURL = try buildRealtimeURL(baseURL: config.effectiveBaseURL, model: model)
            var req = URLRequest(url: wsURL)
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

            let urlSession = URLSession(configuration: .default)
            let task = urlSession.webSocketTask(with: req)
            task.resume()
            defer {
                task.cancel(with: .normalClosure, reason: nil)
                urlSession.invalidateAndCancel()
            }

            // Wait for session.created first, then send session.update and verify session.updated
            func receiveTextWithTimeout() async throws -> String {
                let msg = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
                    group.addTask { try await task.receive() }
                    group.addTask {
                        try await Task.sleep(nanoseconds: 8_000_000_000)
                        throw CloudEngineError.malformedResponse("连接阿里云百炼超时，请检查网络或 API Key。")
                    }
                    let res = try await group.next()!
                    group.cancelAll()
                    return res
                }
                switch msg {
                case .string(let s): return s
                case .data(let d): return String(data: d, encoding: .utf8) ?? ""
                @unknown default: return ""
                }
            }

            _ = try await receiveTextWithTimeout() // session.created

            var sess: [String: Any] = [
                "output_modalities": ["text"],
                "modalities": ["text"],
                "input_audio_format": "pcm"
            ]
            if model.lowercased().contains("livetranslate") {
                sess["translation"] = ["language": dashScopeTargetCode(for: config.targetLanguage)]
            }
            let sessionPayload: [String: Any] = [
                "event_id": "evt_test",
                "type": "session.update",
                "session": sess
            ]
            let pData = try JSONSerialization.data(withJSONObject: sessionPayload)
            try await task.send(.string(String(data: pData, encoding: .utf8)!))

            let reply = try await receiveTextWithTimeout()
            if let d = reply.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                if let code = obj["code"] as? String, let msgStr = obj["message"] as? String {
                    return .failure(CloudEngineError.malformedResponse("阿里云返回错误 (\(code))：\(msgStr)"))
                }
                if let type = obj["type"] as? String, type == "error",
                   let err = obj["error"] as? [String: Any],
                   let msgStr = err["message"] as? String {
                    return .failure(CloudEngineError.malformedResponse("阿里云返回错误：\(msgStr)"))
                }
            }

            return .success("连接成功！阿里云百炼通义同传已打通（模型：\(model)）。")
        } catch {
            return .failure(error)
        }
    }
}
