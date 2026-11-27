import AVFoundation
import CoreAudio
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

struct CapturedAudioChunk: Sendable {
    let samples: [Float]      // Mono normalized [-1.0, 1.0] at targetSampleRate
    let sampleRate: Int
    let rmsLevel: Float       // Normalized 0.0 ... 1.0
}

enum AudioCaptureError: LocalizedError {
    case permissionDenied
    case noDisplayFound
    case selectedAppNotFound(String)
    case microphonePermissionDenied
    case failedToStart(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得「屏幕与系统录音」权限。请点击上方「打开系统设置」授权后，重新启动 StreamSub。"
        case .noDisplayFound:
            return "未检测到可用的显示器，无法捕获系统音频。"
        case .selectedAppNotFound(let name):
            return "未找到目标应用「\(name)」，请刷新应用列表或切换为「全部电脑声音」。"
        case .microphonePermissionDenied:
            return "未获得麦克风权限，请在系统设置 -> 隐私与安全性 -> 麦克风中开启。"
        case .failedToStart(let msg):
            return "启动声音捕获失败：\(msg)"
        }
    }
}

final class SystemAudioCapture: NSObject {
    private var scStream: SCStream?
    private var audioEngine: AVAudioEngine?
    private let audioQueue = DispatchQueue(label: "com.streamsub.audio.capture", qos: .userInteractive)

    private var targetSampleRate: Int = 16000
    private var onAudioChunk: ((CapturedAudioChunk) -> Void)?
    private var onStreamError: ((Error) -> Void)?

    static func hasScreenCapturePermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestScreenCapturePermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    static func fetchRunningApps() async -> [RunningAudioApp] {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let myBundleID = Bundle.main.bundleIdentifier ?? ""
            var seen = Set<String>()
            var result: [RunningAudioApp] = []

            for app in content.applications {
                let bid = app.bundleIdentifier
                let name = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bid.isEmpty, !name.isEmpty, bid != myBundleID else { continue }
                // Skip invisible system helpers
                if bid.hasPrefix("com.apple.WebKit") || bid.hasPrefix("com.apple.SecurityAgent") {
                    continue
                }
                if seen.insert(bid).inserted {
                    result.append(RunningAudioApp(bundleID: bid, name: name, processID: app.processID))
                }
            }

            // Put common browsers & media players at the top for convenience
            let preferredPrefixes = [
                "com.google.Chrome",
                "com.apple.Safari",
                "company.thebrowser.Browser", // Arc
                "org.mozilla.firefox",
                "com.microsoft.edgemac",
                "com.brave.Browser",
                "com.operasoftware.Opera",
                "com.colliderli.iina",
                "org.videolan.vlc",
                "tv.twitch"
            ]

            return result.sorted { a, b in
                let rankA = preferredPrefixes.firstIndex(where: { a.bundleID.hasPrefix($0) }) ?? 999
                let rankB = preferredPrefixes.firstIndex(where: { b.bundleID.hasPrefix($0) }) ?? 999
                if rankA != rankB { return rankA < rankB }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        } catch {
            return []
        }
    }

    func start(
        mode: AudioSourceMode,
        appBundleID: String,
        targetSampleRate: Int,
        onChunk: @escaping (CapturedAudioChunk) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws {
        await stop()
        self.targetSampleRate = targetSampleRate
        self.onAudioChunk = onChunk
        self.onStreamError = onError

        switch mode {
        case .systemAudio:
            try await startScreenCapture(appBundleID: nil)
        case .specificApp:
            try await startScreenCapture(appBundleID: appBundleID.isEmpty ? nil : appBundleID)
        case .microphone:
            try await startMicrophoneCapture()
        }
    }

    func stop() async {
        if let stream = scStream {
            scStream = nil
            try? await stream.stopCapture()
        }
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
        onAudioChunk = nil
        onStreamError = nil
    }

    private func startScreenCapture(appBundleID: String?) async throws {
        if !Self.hasScreenCapturePermission() {
            _ = Self.requestScreenCapturePermission()
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw AudioCaptureError.permissionDenied
        }

        guard let display = content.displays.first else {
            throw AudioCaptureError.noDisplayFound
        }

        let myBundleID = Bundle.main.bundleIdentifier ?? ""
        let filter: SCContentFilter

        if let targetBundle = appBundleID, !targetBundle.isEmpty {
            guard let targetApp = content.applications.first(where: { $0.bundleIdentifier == targetBundle }) else {
                throw AudioCaptureError.selectedAppNotFound(targetBundle)
            }
            filter = SCContentFilter(display: display, including: [targetApp], exceptingWindows: [])
        } else {
            let excluded = content.applications.filter { $0.bundleIdentifier == myBundleID }
            filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = targetSampleRate
        config.channelCount = 1
        // Minimal video frame configuration so SCStream stays ultra-lightweight
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        // Add lightweight video output sink so macOS does not log dropped video frame warnings
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: audioQueue)

        do {
            try await stream.startCapture()
            self.scStream = stream
        } catch {
            throw AudioCaptureError.failedToStart(error.localizedDescription)
        }
    }

    private func startMicrophoneCapture() async throws {
        let granted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            granted = true
        case .notDetermined:
            granted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            granted = false
        }
        guard granted else {
            throw AudioCaptureError.microphonePermissionDenied
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0 else {
            throw AudioCaptureError.failedToStart("未检测到可用麦克风输入设备。")
        }

        let desiredRate = self.targetSampleRate
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let mono = Self.extractMonoFloat(from: buffer)
            guard !mono.isEmpty else { return }
            let resampled = Self.resampleLinear(samples: mono, fromRate: hwFormat.sampleRate, toRate: Double(desiredRate))
            let rms = Self.computeRMS(resampled)
            self.onAudioChunk?(CapturedAudioChunk(samples: resampled, sampleRate: desiredRate, rmsLevel: rms))
        }

        do {
            engine.prepare()
            try engine.start()
            self.audioEngine = engine
        } catch {
            throw AudioCaptureError.failedToStart(error.localizedDescription)
        }
    }

    // MARK: - PCM Extraction & Resampling

    private static func extractMonoFloat(from buffer: AVAudioPCMBuffer) -> [Float] {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return [] }
        let channelCount = Int(buffer.format.channelCount)
        guard let channelData = buffer.floatChannelData else { return [] }

        if channelCount == 1 {
            return Array(UnsafeBufferPointer(start: channelData[0], count: frameCount))
        }

        var mono = [Float](repeating: 0, count: frameCount)
        let scale = 1.0 / Float(max(1, channelCount))
        for ch in 0..<channelCount {
            let ptr = channelData[ch]
            for i in 0..<frameCount {
                mono[i] += ptr[i] * scale
            }
        }
        return mono
    }

    private static func extractMonoFloat(from sampleBuffer: CMSampleBuffer) -> (samples: [Float], sampleRate: Double)? {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }

        let asbd = asbdPtr.pointee
        let sampleRate = asbd.mSampleRate
        let channels = Int(max(1, asbd.mChannelsPerFrame))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0

        // Query needed AudioBufferList size
        var listSize: Int = 0
        var status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &listSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard status == noErr, listSize > 0 else { return nil }

        let rawABL = UnsafeMutableRawPointer.allocate(
            byteCount: listSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawABL.deallocate() }
        let ablPtr = rawABL.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: listSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        guard !buffers.isEmpty else { return nil }

        if isFloat && asbd.mBitsPerChannel == 32 {
            if isNonInterleaved {
                guard let firstData = buffers[0].mData else { return nil }
                let frameCount = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                guard frameCount > 0 else { return nil }
                if buffers.count == 1 {
                    let ptr = firstData.assumingMemoryBound(to: Float.self)
                    return (Array(UnsafeBufferPointer(start: ptr, count: frameCount)), sampleRate)
                }
                var mono = [Float](repeating: 0, count: frameCount)
                let scale = 1.0 / Float(buffers.count)
                for buf in buffers {
                    guard let mData = buf.mData else { continue }
                    let count = min(frameCount, Int(buf.mDataByteSize) / MemoryLayout<Float>.size)
                    let ptr = mData.assumingMemoryBound(to: Float.self)
                    for i in 0..<count {
                        mono[i] += ptr[i] * scale
                    }
                }
                return (mono, sampleRate)
            } else {
                guard let mData = buffers[0].mData else { return nil }
                let totalSamples = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                let frameCount = totalSamples / channels
                guard frameCount > 0 else { return nil }
                let ptr = mData.assumingMemoryBound(to: Float.self)
                if channels == 1 {
                    return (Array(UnsafeBufferPointer(start: ptr, count: frameCount)), sampleRate)
                }
                var mono = [Float](repeating: 0, count: frameCount)
                let scale = 1.0 / Float(channels)
                for f in 0..<frameCount {
                    var sum: Float = 0
                    for c in 0..<channels {
                        sum += ptr[f * channels + c]
                    }
                    mono[f] = sum * scale
                }
                return (mono, sampleRate)
            }
        } else if isSignedInt && asbd.mBitsPerChannel == 16 {
            let norm: Float = 1.0 / 32768.0
            if isNonInterleaved {
                guard buffers[0].mData != nil else { return nil }
                let frameCount = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
                guard frameCount > 0 else { return nil }
                var mono = [Float](repeating: 0, count: frameCount)
                let scale = norm / Float(max(1, buffers.count))
                for buf in buffers {
                    guard let mData = buf.mData else { continue }
                    let count = min(frameCount, Int(buf.mDataByteSize) / MemoryLayout<Int16>.size)
                    let ptr = mData.assumingMemoryBound(to: Int16.self)
                    for i in 0..<count {
                        mono[i] += Float(ptr[i]) * scale
                    }
                }
                return (mono, sampleRate)
            } else {
                guard let mData = buffers[0].mData else { return nil }
                let totalSamples = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
                let frameCount = totalSamples / channels
                guard frameCount > 0 else { return nil }
                let ptr = mData.assumingMemoryBound(to: Int16.self)
                var mono = [Float](repeating: 0, count: frameCount)
                let scale = norm / Float(channels)
                for f in 0..<frameCount {
                    var sum: Float = 0
                    for c in 0..<channels {
                        sum += Float(ptr[f * channels + c])
                    }
                    mono[f] = sum * scale
                }
                return (mono, sampleRate)
            }
        }

        return nil
    }

    static func resampleLinear(samples: [Float], fromRate: Double, toRate: Double) -> [Float] {
        guard !samples.isEmpty, fromRate > 0, toRate > 0 else { return samples }
        if abs(fromRate - toRate) < 1.0 {
            return samples
        }
        let ratio = fromRate / toRate
        let outCount = max(1, Int(Double(samples.count) / ratio))
        var out = [Float](repeating: 0, count: outCount)
        let lastIndex = samples.count - 1
        for i in 0..<outCount {
            let srcPos = Double(i) * ratio
            let idx = Int(srcPos)
            let frac = Float(srcPos - Double(idx))
            if idx >= lastIndex {
                out[i] = samples[lastIndex]
            } else {
                out[i] = samples[idx] * (1.0 - frac) + samples[idx + 1] * frac
            }
        }
        return out
    }

    static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples {
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(samples.count))
        return min(1.0, rms)
    }

    static func floatToPCM16Data(_ samples: [Float]) -> Data {
        var pcm = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let clamped = max(-1.0, min(1.0, samples[i]))
            pcm[i] = Int16(clamped * 32767.0)
        }
        return pcm.withUnsafeBytes { Data($0) }
    }
}

extension SystemAudioCapture: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard let extracted = Self.extractMonoFloat(from: sampleBuffer) else { return }
        let resampled = Self.resampleLinear(
            samples: extracted.samples,
            fromRate: extracted.sampleRate,
            toRate: Double(targetSampleRate)
        )
        let rms = Self.computeRMS(resampled)
        onAudioChunk?(CapturedAudioChunk(samples: resampled, sampleRate: targetSampleRate, rmsLevel: rms))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamError?(error)
    }
}
