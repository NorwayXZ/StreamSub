import Foundation

/// Dedicated DeepSeek live translation engine supporting two modes:
/// 1. Apple Streaming Speech + DeepSeek Chat SSE streaming (1.5-2.5s latency, free STT)
/// 2. Pure DeepSeek ASR (`/v1/tools/asr`, 22-language auto-detect) + DeepSeek Chat SSE streaming (3-5s latency, zero Apple STT)
final class DeepSeekTranslationEngine: CloudTranslationEngine, @unchecked Sendable {
    var preferredSampleRate: Int { 16000 }

    private var config: AppConfig = AppConfig()
    private var onEvent: ((TranslationEngineEvent) -> Void)?
    private let speechStream = ContinuousSpeechStream()
    private let segmenter = SpeechSegmenter(sampleRate: 16000, rmsThreshold: 0.008, maxChunkSeconds: 2.8)
    private let workerQueue = DispatchQueue(label: "com.streamsub.deepseek.worker")
    private var isStopped = false
    private var recentContext: [String] = []
    private var inFlightCount = 0
    private var useAppleStreaming = true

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
            maxChunkSeconds: min(3.5, config.maxChunkSeconds)
        )

        if config.deepSeekSTTMode == .appleStreaming {
            useAppleStreaming = true
            try await speechStream.start(
                language: config.sourceLanguage,
                ultraLowLatency: config.latencyMode == .ultraLow
            ) { [weak self] output in
                self?.handleAppleSpeechOutput(output)
            }
        } else {
            useAppleStreaming = false
        }

        onEvent(.connected)
    }

    func updateConfig(_ config: AppConfig) {
        self.config = config
        speechStream.updateLanguage(config.sourceLanguage)
        speechStream.updateLatencyMode(ultraLowLatency: config.latencyMode == .ultraLow)
        segmenter.updateParameters(
            rmsThreshold: Float(config.vadSensitivity),
            maxChunkSeconds: min(3.5, config.maxChunkSeconds)
        )
    }

    func processAudio(_ chunk: CapturedAudioChunk) {
        guard !isStopped else { return }

        if useAppleStreaming {
            speechStream.appendAudio(chunk)
            return
        }

        let result = segmenter.append(samples: chunk.samples, rms: chunk.rmsLevel)
        guard let segment = result.segment else { return }

        workerQueue.async { [weak self] in
            guard let self, !self.isStopped else { return }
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
                await self?.processPureDeepSeekSegment(segment, config: currentConfig, context: ctx)
            }
        }
    }

    func stop() async {
        isStopped = true
        speechStream.stop()
        segmenter.reset()
    }

    // MARK: - Mode 1: Apple Streaming Speech -> DeepSeek Chat SSE

    private func handleAppleSpeechOutput(_ output: SpeechStreamOutput) {
        guard !isStopped else { return }
        switch output {
        case .partialPhrase(let id, let text):
            if config.showBilingual {
                onEvent?(.partialUpdate(id: id, original: text, translated: "DeepSeek 翻译中..."))
            }

        case .committedPhrase(let id, let text):
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count > 1 else { return }

            workerQueue.async { [weak self] in
                guard let self, !self.isStopped else { return }
                guard self.inFlightCount < 3 else { return }
                self.inFlightCount += 1

                let currentConfig = self.config
                let ctx = self.recentContext
                Task { [weak self] in
                    defer {
                        self?.workerQueue.async {
                            self?.inFlightCount = max(0, (self?.inFlightCount ?? 1) - 1)
                        }
                    }
                    await self?.translateAndEmit(entryID: id, original: cleaned, config: currentConfig, context: ctx)
                }
            }

        case .error(let msg):
            onEvent?(.error(msg))
        }
    }

    // MARK: - Mode 2: Pure DeepSeek ASR (/v1/tools/asr) -> DeepSeek Chat SSE

    private func processPureDeepSeekSegment(_ segment: AudioSpeechSegment, config: AppConfig, context: [String]) async {
        do {
            let transcript = try await transcribeViaDeepSeekASR(wavData: segment.wavData, config: config)
            let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count > 1 else { return }

            await translateAndEmit(entryID: UUID(), original: cleaned, config: config, context: context)
        } catch {
            if !isStopped {
                onEvent?(.error(error.localizedDescription))
            }
        }
    }

    private func transcribeViaDeepSeekASR(wavData: Data, config: AppConfig) async throws -> String {
        var base = config.effectiveBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/tools/asr") ? base : "\(base)/tools/asr"
        guard let url = URL(string: endpoint) else {
            throw CloudEngineError.invalidURL(endpoint)
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudEngineError.malformedResponse("DeepSeek 听写接口无响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = obj["text"] as? String {
            return text
        }
        return ""
    }

    // MARK: - Streaming Chat Translation (deepseek-chat)

    private func translateAndEmit(entryID: UUID, original: String, config: AppConfig, context: [String]) async {
        do {
            if config.showBilingual {
                onEvent?(.partialUpdate(id: entryID, original: original, translated: "翻译中..."))
            }

            let translated = try await streamDeepSeekChat(original, config: config, context: context) { [weak self] liveText in
                guard let self, !self.isStopped else { return }
                self.onEvent?(.partialUpdate(id: entryID, original: original, translated: liveText))
            }

            let cleaned = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }

            workerQueue.async { [weak self] in
                guard let self else { return }
                self.recentContext.append("\(original) -> \(cleaned)")
                if self.recentContext.count > 3 {
                    self.recentContext.removeFirst(self.recentContext.count - 3)
                }
            }

            onEvent?(.completedEntry(id: entryID, original: original, translated: cleaned))
        } catch {
            if !isStopped {
                onEvent?(.error(error.localizedDescription))
            }
        }
    }

    private func streamDeepSeekChat(
        _ text: String,
        config: AppConfig,
        context: [String],
        onPartial: @escaping (String) -> Void
    ) async throws -> String {
        var base = config.effectiveBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpoint) else {
            throw CloudEngineError.invalidURL(endpoint)
        }

        let payload: [String: Any] = [
            "model": config.effectiveModel,
            "stream": true,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": config.buildTranslationSystemPrompt(recentContext: context)],
                ["role": "user", "content": text]
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudEngineError.malformedResponse("DeepSeek 翻译无响应")
        }
        if !(200...299).contains(http.statusCode) {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count > 512 { break }
            }
            throw CloudEngineError.httpError(http.statusCode, String(data: errData, encoding: .utf8) ?? "")
        }

        var accumulated = ""
        for try await line in bytes.lines {
            if isStopped { break }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let payloadStr = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payloadStr == "[DONE]" { break }
            guard let data = payloadStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let piece = delta["content"] as? String,
                  !piece.isEmpty else {
                continue
            }
            accumulated += piece
            let live = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
            if !live.isEmpty {
                onPartial(live)
            }
        }
        return accumulated
    }
}
