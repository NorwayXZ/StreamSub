import AVFoundation
import Foundation
import Speech

enum TranslationEngineEvent: Sendable {
    case connected
    case partialUpdate(id: UUID, original: String?, translated: String)
    case completedEntry(id: UUID, original: String, translated: String)
    case statusNotice(String)
    case error(String)
}

protocol CloudTranslationEngine: AnyObject {
    var preferredSampleRate: Int { get }
    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws
    func processAudio(_ chunk: CapturedAudioChunk)
    func updateConfig(_ config: AppConfig)
    func stop() async
}

enum CloudEngineError: LocalizedError {
    case missingAPIKey
    case invalidURL(String)
    case httpError(Int, String)
    case malformedResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先在「云端接口」页面填写 API Key。"
        case .invalidURL(let url):
            return "接口地址无效：\(url)"
        case .httpError(let code, let body):
            let shortBody = body.prefix(240)
            return "云端接口返回错误 (\(code))：\(shortBody)"
        case .malformedResponse(let msg):
            return "解析云端响应失败：\(msg)"
        }
    }
}

// MARK: - 1. OpenAI Realtime WebSocket Engine (Lowest Latency)

final class OpenAIRealtimeEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 24000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?
    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var isStopped = false

    private let stateQueue = DispatchQueue(label: "com.streamsub.realtime.state")
    private var activeEntryID = UUID()
    private var activeTranslatedText = ""
    private var pendingOriginalText = ""
    private var audioSendBuffer = Data()

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudEngineError.missingAPIKey }

        self.config = config
        self.onEvent = onEvent
        self.isStopped = false

        try await openSocket()
        scheduleSessionRefresh()
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        let pcm16 = SystemAudioCapture.floatToPCM16Data(chunk.samples)
        stateQueue.async { [weak self] in
            guard let self, !self.isStopped, let ws = self.webSocketTask else { return }
            self.audioSendBuffer.append(pcm16)
            // Send ~100ms frames (24000 Hz * 2 bytes * 0.1s = 4800 bytes)
            guard self.audioSendBuffer.count >= 4800 else { return }
            let packet = self.audioSendBuffer
            self.audioSendBuffer.removeAll(keepingCapacity: true)

            let payload: [String: Any] = [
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
        refreshTask?.cancel()
        refreshTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func openSocket() async throws {
        let model = config.effectiveModel
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let wsURL = try buildRealtimeWebSocketURL(baseURL: config.effectiveBaseURL, model: model)
        let isBetaModel = model.lowercased().contains("preview")

        var request = URLRequest(url: wsURL)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if isBetaModel {
            request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
        }

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: request)
        self.session = urlSession
        self.webSocketTask = task
        task.resume()

        // Send session configuration immediately
        try await sendSessionUpdate(task: task, model: model, isBeta: isBetaModel)
        onEvent?(.connected)

        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func scheduleSessionRefresh() {
        refreshTask?.cancel()
        // OpenAI Realtime sessions have a maximum lifetime (~30-60 min).
        // Quietly rotate connection every 25 minutes so marathon livestreams never disconnect.
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25 * 60 * 1_000_000_000)
                guard let self, !self.isStopped else { return }
                self.onEvent?(.statusNotice("正在无感续期实时连接..."))
                self.receiveTask?.cancel()
                self.webSocketTask?.cancel(with: .normalClosure, reason: nil)
                self.session?.invalidateAndCancel()
                do {
                    try await self.openSocket()
                } catch {
                    self.onEvent?(.error("自动重连失败：\(error.localizedDescription)"))
                    return
                }
            }
        }
    }

    private func sendSessionUpdate(task: URLSessionWebSocketTask, model: String, isBeta: Bool) async throws {
        let instructions = config.buildTranslationSystemPrompt()
        let langCode = config.sourceLanguage == .auto ? nil : config.sourceLanguage.rawValue

        let sessionObject: [String: Any]
        if isBeta {
            var transcription: [String: Any] = ["model": "whisper-1"]
            if let langCode { transcription["language"] = langCode }
            sessionObject = [
                "modalities": ["text"],
                "instructions": instructions,
                "input_audio_format": "pcm16",
                "input_audio_transcription": transcription,
                "turn_detection": [
                    "type": "server_vad",
                    "threshold": 0.45,
                    "prefix_padding_ms": 250,
                    "silence_duration_ms": 480,
                    "create_response": true
                ]
            ]
        } else {
            var transcription: [String: Any] = ["model": "gpt-4o-mini-transcribe"]
            if let langCode { transcription["language"] = langCode }
            sessionObject = [
                "type": "realtime",
                "model": model,
                "instructions": instructions,
                "output_modalities": ["text"],
                "audio": [
                    "input": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": 24000
                        ],
                        "transcription": transcription,
                        "turn_detection": [
                            "type": "server_vad",
                            "threshold": 0.45,
                            "prefix_padding_ms": 250,
                            "silence_duration_ms": 480,
                            "create_response": true
                        ]
                    ]
                ]
            ]
        }

        let payload: [String: Any] = [
            "type": "session.update",
            "session": sessionObject
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let str = String(data: data, encoding: .utf8) else { return }
        try await task.send(.string(str))
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !isStopped && !Task.isCancelled {
            do {
                let message = try await task.receive()
                switch message {
                case .string(let text):
                    handleServerMessage(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handleServerMessage(text)
                    }
                @unknown default:
                    break
                }
            } catch {
                if !isStopped && !Task.isCancelled {
                    onEvent?(.error("实时连接中断：\(error.localizedDescription)"))
                }
                break
            }
        }
    }

    private func handleServerMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "response.created":
            activeEntryID = UUID()
            activeTranslatedText = ""

        case "response.text.delta", "response.output_text.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                activeTranslatedText += delta
                let cleaned = activeTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    onEvent?(.partialUpdate(
                        id: activeEntryID,
                        original: pendingOriginalText.isEmpty ? nil : pendingOriginalText,
                        translated: cleaned
                    ))
                }
            }

        case "response.text.done", "response.output_text.done":
            let finalText = ((json["text"] as? String) ?? activeTranslatedText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !finalText.isEmpty {
                onEvent?(.completedEntry(
                    id: activeEntryID,
                    original: pendingOriginalText,
                    translated: finalText
                ))
            }
            activeTranslatedText = ""
            pendingOriginalText = ""
            activeEntryID = UUID()

        case "conversation.item.input_audio_transcription.completed":
            if let transcript = json["transcript"] as? String {
                let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    pendingOriginalText = cleaned
                }
            }

        case "error":
            if let errObj = json["error"] as? [String: Any],
               let message = errObj["message"] as? String {
                onEvent?(.error("OpenAI 实时接口报错：\(message)"))
            }

        default:
            break
        }
    }

    private func buildRealtimeWebSocketURL(baseURL: String, model: String) throws -> URL {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }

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
}

// MARK: - 2. Google Gemini Native Audio Engine (Super Cheap + Game Slang Aware)

final class GeminiAudioEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 16000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?
    private let segmenter = SpeechSegmenter(sampleRate: 16000)
    private let workerQueue = DispatchQueue(label: "com.streamsub.gemini.worker")
    private var isStopped = false
    private var recentContext: [String] = []
    private var inFlightCount = 0

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudEngineError.missingAPIKey }

        self.config = config
        self.onEvent = onEvent
        self.isStopped = false
        self.recentContext = []
        self.inFlightCount = 0
        segmenter.reset()
        segmenter.updateParameters(
            rmsThreshold: Float(config.vadSensitivity),
            maxChunkSeconds: config.maxChunkSeconds
        )
        onEvent(.connected)
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
        segmenter.updateParameters(
            rmsThreshold: Float(config.vadSensitivity),
            maxChunkSeconds: config.maxChunkSeconds
        )
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        guard !isStopped else { return }
        let result = segmenter.append(samples: chunk.samples, rms: chunk.rmsLevel)
        guard let segment = result.segment else { return }

        workerQueue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            // Drop oldest overflow if cloud is severely backed up so subtitles stay real-time
            guard self.inFlightCount < 2 else { return }
            self.inFlightCount += 1

            let currentConfig = self.config
            let ctx = self.recentContext
            Task { [weak self] in
                defer {
                    self?.workerQueue.async {
                        self?.inFlightCount = max(0, (self?.inFlightCount ?? 1) - 1)
                    }
                }
                await self?.translateSegment(segment, config: currentConfig, context: ctx)
            }
        }
    }

    func stop() async {
        isStopped = true
        segmenter.reset()
    }

    private func translateSegment(_ segment: AudioSpeechSegment, config: AppConfig, context: [String]) async {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var base = config.effectiveBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let model = config.effectiveModel

        let endpointString = "\(base)/v1beta/models/\(model):generateContent?key=\(key)"
        guard let url = URL(string: endpointString) else {
            onEvent?(.error("Gemini 接口地址无效：\(base)"))
            return
        }

        let prompt = """
        \(config.buildTranslationSystemPrompt(recentContext: context))

        Listen to the audio clip and return a JSON object with exactly two string keys:
        {"en": "<brief transcript in original spoken language>", "zh": "<natural subtitle translation in \(config.targetLanguage.promptName)>"}
        If there is NO human speech (only game sound effects, music, breathing, or silence), return:
        {"en": "", "zh": ""}
        """

        let body: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt],
                        [
                            "inline_data": [
                                "mime_type": "audio/wav",
                                "data": segment.wavData.base64EncodedString()
                            ]
                        ]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.2,
                "responseMimeType": "application/json"
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return }
            guard (200...299).contains(http.statusCode) else {
                let errText = String(data: data, encoding: .utf8) ?? ""
                onEvent?(.error("Gemini 返回错误 (\(http.statusCode))：\(errText.prefix(200))"))
                return
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]],
                  let rawText = parts.first?["text"] as? String else {
                return
            }

            let parsed = Self.parseTranslationJSON(rawText)
            let zh = parsed.zh.trimmingCharacters(in: .whitespacesAndNewlines)
            let en = parsed.en.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !zh.isEmpty else { return }

            workerQueue.async { [weak self] in
                guard let self else { return }
                self.recentContext.append(en.isEmpty ? zh : "\(en) -> \(zh)")
                if self.recentContext.count > 3 {
                    self.recentContext.removeFirst(self.recentContext.count - 3)
                }
            }

            onEvent?(.completedEntry(id: UUID(), original: en, translated: zh))
        } catch {
            if !isStopped {
                onEvent?(.error("Gemini 请求失败：\(error.localizedDescription)"))
            }
        }
    }

    static func parseTranslationJSON(_ raw: String) -> (en: String, zh: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let data = cleaned.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let en = (obj["en"] as? String) ?? ""
            let zh = (obj["zh"] as? String) ?? ""
            return (en, zh)
        }
        return ("", cleaned)
    }
}

// MARK: - Apple Native Speech Transcriber (Free, On-Device, Works with Text-Only Relays)

enum AppleSpeechTranscriber {
    static func ensureAuthorized() async throws {
        let current = SFSpeechRecognizer.authorizationStatus()
        switch current {
        case .authorized:
            return
        case .notDetermined:
            let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { newStatus in
                    cont.resume(returning: newStatus)
                }
            }
            guard status == .authorized else {
                throw CloudEngineError.malformedResponse("未获得「语音识别」权限，请在系统设置 -> 隐私与安全性 -> 语音识别中允许 StreamSub。")
            }
        default:
            throw CloudEngineError.malformedResponse("未获得「语音识别」权限，请在系统设置 -> 隐私与安全性 -> 语音识别中允许 StreamSub。")
        }
    }

    static func locale(for lang: SourceLanguage) -> Locale {
        switch lang {
        case .auto, .english: return Locale(identifier: "en-US")
        case .japanese: return Locale(identifier: "ja-JP")
        case .korean: return Locale(identifier: "ko-KR")
        }
    }

    static func transcribe(samples: [Float], sampleRate: Int, language: SourceLanguage) async throws -> String {
        guard !samples.isEmpty else { return "" }
        try await ensureAuthorized()

        let loc = locale(for: language)
        guard let recognizer = SFSpeechRecognizer(locale: loc), recognizer.isAvailable else {
            throw CloudEngineError.malformedResponse("Mac 系统语音识别当前不可用（语言：\(loc.identifier)）。")
        }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(sampleRate),
            channels: 1,
            interleaved: false
        ), let pcmBuffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(samples.count)
        ) else {
            return ""
        }

        pcmBuffer.frameLength = AVAudioFrameCount(samples.count)
        if let dst = pcmBuffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    dst.update(from: base, count: samples.count)
                }
            }
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        request.append(pcmBuffer)
        request.endAudio()

        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var finished = false
            var taskRef: SFSpeechRecognitionTask?

            func finishOnce(_ result: Result<String, Error>) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                let t = taskRef
                taskRef = nil
                lock.unlock()
                t?.cancel()
                continuation.resume(with: result)
            }

            taskRef = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    finishOnce(.success(result.bestTranscription.formattedString))
                    return
                }
                if let error {
                    let nsErr = error as NSError
                    let msg = nsErr.localizedDescription.lowercased()
                    // Normal when audio clip contains only game SFX / music / no human speech
                    if nsErr.code == 1110 || nsErr.code == 203 || nsErr.code == 216 || msg.contains("no speech") {
                        finishOnce(.success(""))
                    } else {
                        finishOnce(.failure(error))
                    }
                }
            }

            // Safety timeout so an audio clip never stalls the pipeline
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6.5) {
                finishOnce(.success(""))
            }
        }
    }
}

// MARK: - 3. OpenAI-Compatible Pipeline Engine (Apple STT or Cloud Whisper + Cloud Chat Translation)

final class OpenAICompatibleEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 16000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?
    private let segmenter = SpeechSegmenter(sampleRate: 16000)
    private let workerQueue = DispatchQueue(label: "com.streamsub.compat.worker")
    private var isStopped = false
    private var recentContext: [String] = []
    private var inFlightCount = 0
    private var forcedAppleSTTFallback = false

    // Common Whisper silence-hallucination phrases to suppress cleanly
    private static let hallucinationBlocklist: Set<String> = [
        "thank you.",
        "thank you!",
        "thank you for watching.",
        "thanks for watching.",
        "thanks for watching!",
        "you",
        "bye.",
        "bye!",
        "...",
        "subtitle by",
        "subtitles by",
        "amara.org"
    ]

    func start(config: AppConfig, onEvent: @escaping (TranslationEngineEvent) -> Void) async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudEngineError.missingAPIKey }

        self.config = config
        self.onEvent = onEvent
        self.isStopped = false
        self.recentContext = []
        self.inFlightCount = 0
        self.forcedAppleSTTFallback = false

        if config.transcriptionBackend == .appleNative {
            try await AppleSpeechTranscriber.ensureAuthorized()
        }

        segmenter.reset()
        segmenter.updateParameters(
            rmsThreshold: Float(config.vadSensitivity),
            maxChunkSeconds: config.maxChunkSeconds
        )
        onEvent(.connected)
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
        if config.transcriptionBackend == .appleNative {
            forcedAppleSTTFallback = false
        }
        segmenter.updateParameters(
            rmsThreshold: Float(config.vadSensitivity),
            maxChunkSeconds: config.maxChunkSeconds
        )
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        guard !isStopped else { return }
        let result = segmenter.append(samples: chunk.samples, rms: chunk.rmsLevel)
        guard let segment = result.segment else { return }

        workerQueue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            guard self.inFlightCount < 2 else { return }
            self.inFlightCount += 1

            let currentConfig = self.config
            let ctx = self.recentContext
            let useAppleFallback = self.forcedAppleSTTFallback
            Task { [weak self] in
                defer {
                    self?.workerQueue.async {
                        self?.inFlightCount = max(0, (self?.inFlightCount ?? 1) - 1)
                    }
                }
                await self?.processSegment(segment, config: currentConfig, context: ctx, useAppleFallback: useAppleFallback)
            }
        }
    }

    func stop() async {
        isStopped = true
        segmenter.reset()
    }

    private func processSegment(
        _ segment: AudioSpeechSegment,
        config: AppConfig,
        context: [String],
        useAppleFallback: Bool
    ) async {
        do {
            let transcript: String
            if config.transcriptionBackend == .appleNative || useAppleFallback {
                transcript = try await AppleSpeechTranscriber.transcribe(
                    samples: segment.samples,
                    sampleRate: segment.sampleRate,
                    language: config.sourceLanguage
                )
            } else {
                do {
                    transcript = try await transcribeAudioViaWhisper(wavData: segment.wavData, config: config)
                } catch let err as CloudEngineError {
                    // Auto-fallback when user's relay does not implement /v1/audio/transcriptions (404/405)
                    if case .httpError(let code, _) = err, (code == 404 || code == 405) {
                        workerQueue.async { [weak self] in
                            self?.forcedAppleSTTFallback = true
                        }
                        onEvent?(.statusNotice("当前中转站不支持 Whisper 接口，已自动切换为「苹果自带听写 + 云端翻译」"))
                        transcript = try await AppleSpeechTranscriber.transcribe(
                            samples: segment.samples,
                            sampleRate: segment.sampleRate,
                            language: config.sourceLanguage
                        )
                    } else {
                        throw err
                    }
                }
            }

            let cleanedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedTranscript.isEmpty, !Self.isLikelyHallucination(cleanedTranscript) else {
                return
            }

            let entryID = UUID()
            if config.showBilingual {
                onEvent?(.partialUpdate(id: entryID, original: cleanedTranscript, translated: "翻译中..."))
            }

            let translated = try await translateText(cleanedTranscript, config: config, context: context)
            let cleanedTranslated = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedTranslated.isEmpty else { return }

            workerQueue.async { [weak self] in
                guard let self else { return }
                self.recentContext.append("\(cleanedTranscript) -> \(cleanedTranslated)")
                if self.recentContext.count > 3 {
                    self.recentContext.removeFirst(self.recentContext.count - 3)
                }
            }

            onEvent?(.completedEntry(id: entryID, original: cleanedTranscript, translated: cleanedTranslated))
        } catch {
            if !isStopped {
                onEvent?(.error(error.localizedDescription))
            }
        }
    }

    private func transcribeAudioViaWhisper(wavData: Data, config: AppConfig) async throws -> String {
        var base = config.effectiveTranscriptionBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/audio/transcriptions") ? base : "\(base)/audio/transcriptions"
        guard let url = URL(string: endpoint) else {
            throw CloudEngineError.invalidURL(endpoint)
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        let sttModel = config.transcriptionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        appendField("model", sttModel.isEmpty ? "whisper-1" : sttModel)
        if config.sourceLanguage != .auto {
            appendField("language", config.sourceLanguage.rawValue)
        }
        appendField("response_format", "json")

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"chunk.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(config.effectiveTranscriptionAPIKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudEngineError.malformedResponse("无效的听写响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = obj["text"] as? String {
            return text
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func translateText(_ text: String, config: AppConfig, context: [String]) async throws -> String {
        var base = config.effectiveBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpoint) else {
            throw CloudEngineError.invalidURL(endpoint)
        }

        // Omit `temperature` so reasoning models (gpt-5/gpt-6/o-series) and chat models both work smoothly
        let payload: [String: Any] = [
            "model": config.effectiveModel,
            "messages": [
                ["role": "system", "content": config.buildTranslationSystemPrompt(recentContext: context)],
                ["role": "user", "content": text]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudEngineError.malformedResponse("无效的翻译响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw CloudEngineError.malformedResponse("未在返回中找到翻译内容")
        }

        return content
    }

    private static func isLikelyHallucination(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lower.count <= 1 { return true }
        if hallucinationBlocklist.contains(lower) { return true }
        if lower.contains("amara.org") || lower.contains("subtitles by") { return true }
        return false
    }
}

// MARK: - Connection Tester

enum CloudConnectionTester {
    static func test(config: AppConfig) async -> Result<String, Error> {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            return .failure(CloudEngineError.missingAPIKey)
        }

        var base = config.effectiveBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }

        switch config.provider {
        case .geminiAudio:
            let model = config.effectiveModel
            guard let url = URL(string: "\(base)/v1beta/models/\(model):generateContent?key=\(key)") else {
                return .failure(CloudEngineError.invalidURL(base))
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 12
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
                "contents": [["parts": [["text": "Translate to Chinese: Nice shot!"]]]]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    return .failure(CloudEngineError.malformedResponse("网络无响应"))
                }
                guard (200...299).contains(http.statusCode) else {
                    return .failure(CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? ""))
                }
                return .success("连接成功！Gemini 模型 \(model) 可正常使用。")
            } catch {
                return .failure(error)
            }

        case .openAIRealtime:
            let modelsEndpoint = base.hasSuffix("/models") ? base : "\(base)/models"
            guard let url = URL(string: modelsEndpoint) else {
                return .failure(CloudEngineError.invalidURL(modelsEndpoint))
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
                return .success("连接成功！API Key 校验通过，可以开始实时翻译。")
            } catch {
                return .failure(error)
            }

        case .openAICompatible:
            let endpoint = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
            guard let url = URL(string: endpoint) else {
                return .failure(CloudEngineError.invalidURL(endpoint))
            }
            let payload: [String: Any] = [
                "model": config.effectiveModel,
                "messages": [
                    ["role": "user", "content": "Translate to Simplified Chinese (output translation only): Nice shot!"]
                ]
            ]
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    return .failure(CloudEngineError.malformedResponse("网络无响应"))
                }
                guard (200...299).contains(http.statusCode) else {
                    return .failure(CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? ""))
                }
                var sample = ""
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let choices = obj["choices"] as? [[String: Any]],
                   let msg = choices.first?["message"] as? [String: Any],
                   let text = msg["content"] as? String {
                    sample = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return .success("连接成功！模型 \(config.effectiveModel) 测试翻译：Nice shot! → \(sample.isEmpty ? "正常" : sample)")
            } catch {
                return .failure(error)
            }
        }
    }
}
