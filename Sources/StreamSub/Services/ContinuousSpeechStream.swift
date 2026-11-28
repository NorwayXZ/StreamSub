import AVFoundation
import Foundation
import Speech

enum SpeechStreamOutput: Sendable {
    case partialPhrase(id: UUID, text: String)
    case committedPhrase(id: UUID, text: String)
    case error(String)
}

/// True continuous streaming speech recognizer using Apple's on-device `SFSpeechAudioBufferRecognitionRequest`.
/// Emits live words in ~300ms (zero 3.5s chunk buffering wait!) and slices natural clauses cleanly.
final class ContinuousSpeechStream: @unchecked Sendable {
    private let sampleRate: Double = 16000
    private let stateQueue = DispatchQueue(label: "com.streamsub.speech.stream")

    private var language: SourceLanguage = .english
    private var onOutput: ((SpeechStreamOutput) -> Void)?
    private var isRunning = false

    private var recognizer: SFSpeechRecognizer?
    private var audioFormat: AVAudioFormat?
    private var currentRequest: SFSpeechAudioBufferRecognitionRequest?
    private var currentTask: SFSpeechRecognitionTask?
    private var taskGeneration: Int = 0
    private var sessionStartedAt: Date = Date()

    // Live clause tracking within the current recognition task
    private var committedUTF16Count: Int = 0
    private var activePhraseID: UUID = UUID()
    private var lastLiveTail: String = ""
    private var lastWordUpdateAt: Date = Date()
    private var pauseTimer: DispatchSourceTimer?

    private var pauseCommitDelay: TimeInterval = 0.36
    private var maxWordsPerClause: Int = 10
    private var maxCharsPerClause: Int = 68
    private let softRotateSeconds: TimeInterval = 34.0
    private let hardRotateSeconds: TimeInterval = 48.0

    func start(
        language: SourceLanguage,
        ultraLowLatency: Bool = true,
        onOutput: @escaping (SpeechStreamOutput) -> Void
    ) async throws {
        try await AppleSpeechTranscriber.ensureAuthorized()

        let loc = AppleSpeechTranscriber.locale(for: language)
        guard let rec = SFSpeechRecognizer(locale: loc), rec.isAvailable else {
            throw CloudEngineError.malformedResponse("Mac 系统语音识别当前不可用（语言：\(loc.identifier)）。")
        }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw CloudEngineError.malformedResponse("无法创建语音识别音频格式。")
        }

        stateQueue.sync {
            self.language = language
            self.applyLatencyLocked(ultraLowLatency)
            self.onOutput = onOutput
            self.recognizer = rec
            self.audioFormat = format
            self.isRunning = true
            self.startNewRecognitionSessionLocked()
            self.startPauseMonitorLocked()
        }
    }

    func updateLatencyMode(ultraLowLatency: Bool) {
        stateQueue.async { [weak self] in
            self?.applyLatencyLocked(ultraLowLatency)
        }
    }

    private func applyLatencyLocked(_ ultraLow: Bool) {
        pauseCommitDelay = ultraLow ? 0.36 : 0.65
        maxWordsPerClause = ultraLow ? 10 : 13
        maxCharsPerClause = ultraLow ? 68 : 88
    }

    func updateLanguage(_ newLanguage: SourceLanguage) {
        stateQueue.async { [weak self] in
            guard let self, self.isRunning, self.language != newLanguage else { return }
            self.language = newLanguage
            let loc = AppleSpeechTranscriber.locale(for: newLanguage)
            if let rec = SFSpeechRecognizer(locale: loc), rec.isAvailable {
                self.recognizer = rec
                self.rotateRecognitionSessionLocked()
            }
        }
    }

    func appendAudio(_ chunk: CapturedAudioChunk) {
        stateQueue.async { [weak self] in
            guard let self, self.isRunning,
                  let request = self.currentRequest,
                  let format = self.audioFormat,
                  !chunk.samples.isEmpty else { return }

            guard let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(chunk.samples.count)
            ) else { return }

            pcmBuffer.frameLength = AVAudioFrameCount(chunk.samples.count)
            if let dst = pcmBuffer.floatChannelData?[0] {
                chunk.samples.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress {
                        dst.update(from: base, count: chunk.samples.count)
                    }
                }
            }
            request.append(pcmBuffer)
        }
    }

    func stop() {
        stateQueue.sync {
            isRunning = false
            pauseTimer?.cancel()
            pauseTimer = nil
            currentRequest?.endAudio()
            currentRequest = nil
            currentTask?.cancel()
            currentTask = nil
            taskGeneration += 1
            lastLiveTail = ""
            committedUTF16Count = 0
            onOutput = nil
        }
    }

    // MARK: - Internal Session Lifecycle (must run on stateQueue)

    private func startNewRecognitionSessionLocked() {
        guard isRunning, let recognizer else { return }

        currentRequest?.endAudio()
        currentTask?.cancel()

        taskGeneration += 1
        let gen = taskGeneration
        sessionStartedAt = Date()
        committedUTF16Count = 0
        lastLiveTail = ""
        activePhraseID = UUID()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.currentRequest = request

        self.currentTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            self.stateQueue.async {
                guard self.isRunning, self.taskGeneration == gen else { return }

                if let result {
                    self.handleTranscriptUpdateLocked(
                        fullText: result.bestTranscription.formattedString,
                        isFinal: result.isFinal
                    )
                }

                if let error {
                    let nsErr = error as NSError
                    let msg = nsErr.localizedDescription.lowercased()
                    // Normal timeout / no-speech / cancellation during long streams -> seamlessly rotate
                    if nsErr.code == 1110 || nsErr.code == 203 || nsErr.code == 216 || nsErr.code == 301 || msg.contains("no speech") || msg.contains("cancel") {
                        self.commitActiveTailLocked()
                        self.startNewRecognitionSessionLocked()
                    } else {
                        self.commitActiveTailLocked()
                        self.startNewRecognitionSessionLocked()
                    }
                } else if result?.isFinal == true {
                    self.commitActiveTailLocked()
                    self.startNewRecognitionSessionLocked()
                }
            }
        }
    }

    private func rotateRecognitionSessionLocked() {
        commitActiveTailLocked()
        startNewRecognitionSessionLocked()
    }

    private func startPauseMonitorLocked() {
        pauseTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: stateQueue)
        timer.schedule(deadline: .now() + 0.12, repeating: 0.10)
        timer.setEventHandler { [weak self] in
            guard let self, self.isRunning else { return }
            let now = Date()
            let sessionAge = now.timeIntervalSince(self.sessionStartedAt)

            // Commit phrase after brief natural pause (0.65s)
            if !self.lastLiveTail.isEmpty, now.timeIntervalSince(self.lastWordUpdateAt) >= self.pauseCommitDelay {
                self.commitActiveTailLocked()
                if sessionAge >= self.softRotateSeconds {
                    self.startNewRecognitionSessionLocked()
                }
                return
            }

            // Rotate long idle or long active session before Apple's 60s limit
            if sessionAge >= self.hardRotateSeconds || (self.lastLiveTail.isEmpty && sessionAge >= self.softRotateSeconds) {
                self.rotateRecognitionSessionLocked()
            }
        }
        timer.resume()
        self.pauseTimer = timer
    }

    private func handleTranscriptUpdateLocked(fullText: String, isFinal: Bool) {
        let nsFull = fullText as NSString
        if committedUTF16Count > nsFull.length {
            // Speech recognizer revised earlier text shorter than our offset; recover cleanly
            committedUTF16Count = max(0, nsFull.length)
        }

        let rawTail = nsFull.substring(from: committedUTF16Count)
        let tail = rawTail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return }

        if tail != lastLiveTail {
            lastLiveTail = tail
            lastWordUpdateAt = Date()
        }

        let wordCount = tail.split(whereSeparator: { $0.isWhitespace }).count
        let endsWithSentencePunct = tail.last.map { ".?!。？！".contains($0) } ?? false
        let shouldCommit =
            isFinal ||
            (endsWithSentencePunct && (wordCount >= 3 || tail.count >= 12)) ||
            wordCount >= maxWordsPerClause ||
            tail.count >= maxCharsPerClause

        if shouldCommit {
            let committedID = activePhraseID
            committedUTF16Count = nsFull.length
            lastLiveTail = ""
            activePhraseID = UUID()
            onOutput?(.committedPhrase(id: committedID, text: tail))

            if Date().timeIntervalSince(sessionStartedAt) >= softRotateSeconds {
                startNewRecognitionSessionLocked()
            }
        } else {
            onOutput?(.partialPhrase(id: activePhraseID, text: tail))
        }
    }

    private func commitActiveTailLocked() {
        let tail = lastLiveTail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return }
        let committedID = activePhraseID
        lastLiveTail = ""
        activePhraseID = UUID()
        onOutput?(.committedPhrase(id: committedID, text: tail))
    }
}
