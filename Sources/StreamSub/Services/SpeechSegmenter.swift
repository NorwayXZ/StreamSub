import Foundation

struct AudioSpeechSegment: Sendable {
    let samples: [Float]
    let sampleRate: Int
    let wavData: Data
    let durationSeconds: Double
}

/// Smart energy-based VAD segmenter with pre-roll ring buffer and WAV encoder.
/// Keeps latency low during nonstop speech while skipping silent moments to save API costs.
final class SpeechSegmenter {
    private let sampleRate: Int
    private var rmsThreshold: Float
    private var maxChunkSeconds: Double
    private let minSpeechSeconds: Double = 0.75
    private let silenceHangoverSeconds: Double = 0.55
    private let preRollSeconds: Double = 0.25

    private var preRollBuffer: [Float] = []
    private var speechBuffer: [Float] = []
    private var isCollectingSpeech = false
    private var silenceSampleCount = 0
    private var activeVoiceSampleCount = 0

    private let lock = NSLock()

    init(sampleRate: Int = 16000, rmsThreshold: Float = 0.008, maxChunkSeconds: Double = 3.5) {
        self.sampleRate = sampleRate
        self.rmsThreshold = rmsThreshold
        self.maxChunkSeconds = max(1.5, min(8.0, maxChunkSeconds))
    }

    func updateParameters(rmsThreshold: Float, maxChunkSeconds: Double) {
        lock.lock()
        self.rmsThreshold = max(0.001, min(0.1, rmsThreshold))
        self.maxChunkSeconds = max(1.5, min(8.0, maxChunkSeconds))
        lock.unlock()
    }

    func reset() {
        lock.lock()
        preRollBuffer.removeAll(keepingCapacity: true)
        speechBuffer.removeAll(keepingCapacity: true)
        isCollectingSpeech = false
        silenceSampleCount = 0
        activeVoiceSampleCount = 0
        lock.unlock()
    }

    /// Feeds new mono Float32 samples and returns a ready WAV segment if a phrase completed.
    func append(samples: [Float], rms: Float) -> (segment: AudioSpeechSegment?, isSpeechActive: Bool) {
        lock.lock()
        defer { lock.unlock() }

        let maxPreRoll = Int(Double(sampleRate) * preRollSeconds)
        let maxChunkSamples = Int(Double(sampleRate) * maxChunkSeconds)
        let minSpeechSamples = Int(Double(sampleRate) * minSpeechSeconds)
        let silenceLimitSamples = Int(Double(sampleRate) * silenceHangoverSeconds)

        let loud = rms >= rmsThreshold

        if !isCollectingSpeech {
            if loud {
                isCollectingSpeech = true
                speechBuffer.removeAll(keepingCapacity: true)
                speechBuffer.append(contentsOf: preRollBuffer)
                speechBuffer.append(contentsOf: samples)
                activeVoiceSampleCount = samples.count
                silenceSampleCount = 0
                return (nil, true)
            } else {
                preRollBuffer.append(contentsOf: samples)
                if preRollBuffer.count > maxPreRoll {
                    preRollBuffer.removeFirst(preRollBuffer.count - maxPreRoll)
                }
                return (nil, false)
            }
        } else {
            speechBuffer.append(contentsOf: samples)
            if loud {
                activeVoiceSampleCount += samples.count
                silenceSampleCount = 0
            } else {
                silenceSampleCount += samples.count
            }

            let reachedNaturalPause = silenceSampleCount >= silenceLimitSamples
            let reachedMaxDuration = speechBuffer.count >= maxChunkSamples

            if reachedNaturalPause || reachedMaxDuration {
                let enoughVoice = activeVoiceSampleCount >= Int(Double(sampleRate) * 0.35)
                let enoughLength = speechBuffer.count >= minSpeechSamples

                var readySegment: AudioSpeechSegment? = nil
                if enoughVoice && enoughLength {
                    let duration = Double(speechBuffer.count) / Double(sampleRate)
                    let capturedSamples = speechBuffer
                    let wav = Self.encodeWAV(samples: capturedSamples, sampleRate: sampleRate)
                    readySegment = AudioSpeechSegment(
                        samples: capturedSamples,
                        sampleRate: sampleRate,
                        wavData: wav,
                        durationSeconds: duration
                    )
                }

                // Keep tiny overlap if split mid-speech so we don't drop transitions
                if reachedMaxDuration && loud {
                    let overlapCount = min(speechBuffer.count, Int(Double(sampleRate) * 0.25))
                    let tail = Array(speechBuffer.suffix(overlapCount))
                    speechBuffer = tail
                    activeVoiceSampleCount = overlapCount
                    silenceSampleCount = 0
                    isCollectingSpeech = true
                } else {
                    speechBuffer.removeAll(keepingCapacity: true)
                    preRollBuffer.removeAll(keepingCapacity: true)
                    isCollectingSpeech = false
                    silenceSampleCount = 0
                    activeVoiceSampleCount = 0
                }
                return (readySegment, isCollectingSpeech)
            }

            return (nil, true)
        }
    }

    /// Standard 16-bit mono PCM RIFF/WAVE encoder.
    static func encodeWAV(samples: [Float], sampleRate: Int) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = numChannels * (bitsPerSample / 8)
        let pcmData = SystemAudioCapture.floatToPCM16Data(samples)
        let dataSize = UInt32(pcmData.count)
        let riffChunkSize = 36 + dataSize

        var data = Data(capacity: 44 + pcmData.count)
        data.append(contentsOf: "RIFF".utf8)
        data.append(littleEndian: riffChunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.append(littleEndian: UInt32(16))           // PCM fmt chunk size
        data.append(littleEndian: UInt16(1))            // AudioFormat = PCM
        data.append(littleEndian: numChannels)
        data.append(littleEndian: UInt32(sampleRate))
        data.append(littleEndian: byteRate)
        data.append(littleEndian: blockAlign)
        data.append(littleEndian: bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.append(littleEndian: dataSize)
        data.append(pcmData)
        return data
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
