import Foundation
import SwiftUI
import Translation

enum LocalPackStatus: Equatable {
    case unknown
    case installed
    case downloadable
    case unsupported
    case preparing
    case error(String)

    var label: String {
        switch self {
        case .unknown: return "正在检测本地翻译包..."
        case .installed: return "本地语言包已就绪（离线秒译 ~0.05 秒）"
        case .downloadable: return "支持本地翻译（首次使用需点右侧下载语言包）"
        case .unsupported: return "当前语言组合暂不支持苹果本地翻译"
        case .preparing: return "正在准备/下载苹果离线翻译语言包..."
        case .error(let msg): return "本地翻译准备失败：\(msg)"
        }
    }
}

/// Bridges SwiftUI's `.translationTask` into an always-ready async translator (~30-60ms per sentence on Apple Silicon).
@MainActor
final class AppleTranslationBridge: ObservableObject {
    @Published var sessionConfig: TranslationSession.Configuration? = nil
    @Published var packStatus: LocalPackStatus = .unknown
    @Published var isSessionReady: Bool = false

    private struct PendingRequest {
        let text: String
        let continuation: CheckedContinuation<String, Error>
    }

    private var requestContinuation: AsyncStream<PendingRequest>.Continuation?
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []
    private var currentPair: (source: String, target: String)?

    /// Always returns an explicit non-nil source language matching the active Apple Speech recognizer locale.
    /// Passing `nil` causes macOS Translation to pop a blocking "无法自动检测语言" modal on short live partials.
    func sourceLocaleLanguage(for lang: SourceLanguage) -> Locale.Language {
        switch lang {
        case .auto, .english: return Locale.Language(identifier: "en")
        case .spanish: return Locale.Language(identifier: "es")
        case .italian: return Locale.Language(identifier: "it")
        case .german: return Locale.Language(identifier: "de")
        case .french: return Locale.Language(identifier: "fr")
        case .portuguese: return Locale.Language(identifier: "pt")
        case .russian: return Locale.Language(identifier: "ru")
        case .japanese: return Locale.Language(identifier: "ja")
        case .korean: return Locale.Language(identifier: "ko")
        case .chinese: return Locale.Language(identifier: "zh-Hans")
        }
    }

    func targetLocaleLanguage(for lang: TargetLanguage) -> Locale.Language {
        switch lang {
        case .simplifiedChinese: return Locale.Language(identifier: "zh-Hans")
        case .traditionalChinese: return Locale.Language(identifier: "zh-Hant")
        case .english: return Locale.Language(identifier: "en")
        }
    }

    func refreshAvailability(source: SourceLanguage, target: TargetLanguage) async {
        let src = sourceLocaleLanguage(for: source)
        let tgt = targetLocaleLanguage(for: target)
        if src.languageCode == tgt.languageCode {
            packStatus = .installed
            return
        }
        let avail = LanguageAvailability()
        let status = await avail.status(from: src, to: tgt)
        switch status {
        case .installed:
            packStatus = .installed
        case .supported:
            packStatus = .downloadable
        case .unsupported:
            packStatus = .unsupported
        @unknown default:
            packStatus = .downloadable
        }
    }

    /// Triggers `.translationTask` on the host SwiftUI view, prompting macOS to download the offline pack if needed.
    func prepare(source: SourceLanguage, target: TargetLanguage) async throws {
        let src = sourceLocaleLanguage(for: source)
        let tgt = targetLocaleLanguage(for: target)
        let pair = (src.minimalIdentifier, tgt.minimalIdentifier)

        if src.languageCode == tgt.languageCode {
            currentPair = pair
            packStatus = .installed
            isSessionReady = true
            return
        }

        if isSessionReady, currentPair?.source == pair.0, currentPair?.target == pair.1 {
            return
        }

        packStatus = .preparing
        isSessionReady = false
        requestContinuation?.finish()
        requestContinuation = nil
        currentPair = pair

        // Trigger SwiftUI `.translationTask(bridge.sessionConfig)`
        if sessionConfig != nil {
            sessionConfig = nil
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        sessionConfig = TranslationSession.Configuration(source: src, target: tgt)

        // Wait until `runSessionLoop` finishes `prepareTranslation()` (or user cancels download)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            if isSessionReady {
                cont.resume()
            } else {
                readyWaiters.append(cont)
            }
        }
    }

    /// Runs inside `.translationTask(bridge.sessionConfig)` and stays alive processing translation requests in ~40ms.
    func runSessionLoop(_ session: TranslationSession) async {
        do {
            try await session.prepareTranslation()
            packStatus = .installed
            isSessionReady = true
            let waiters = readyWaiters
            readyWaiters.removeAll()
            waiters.forEach { $0.resume() }
        } catch {
            packStatus = .error(error.localizedDescription)
            isSessionReady = false
            let waiters = readyWaiters
            readyWaiters.removeAll()
            waiters.forEach { $0.resume(throwing: error) }
            return
        }

        let stream = AsyncStream<PendingRequest> { cont in
            self.requestContinuation = cont
        }

        for await req in stream {
            if Task.isCancelled {
                req.continuation.resume(throwing: CancellationError())
                break
            }
            do {
                let response = try await session.translate(req.text)
                req.continuation.resume(returning: response.targetText)
            } catch {
                req.continuation.resume(throwing: error)
            }
        }

        isSessionReady = false
        requestContinuation = nil
    }

    func translate(_ text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let pair = currentPair, pair.source == pair.target {
            return trimmed
        }
        guard isSessionReady, let cont = requestContinuation else {
            throw CloudEngineError.malformedResponse("本地翻译会话尚未就绪，请先点击准备语言包或重新开始翻译。")
        }
        return try await withCheckedThrowingContinuation { continuation in
            cont.yield(PendingRequest(text: trimmed, continuation: continuation))
        }
    }

    func stopSession() {
        requestContinuation?.finish()
        requestContinuation = nil
        isSessionReady = false
        sessionConfig = nil
    }
}
