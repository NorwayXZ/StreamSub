import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class StreamSubCoordinator: ObservableObject {
    @Published var config: AppConfig {
        didSet {
            guard !isLoadingConfig else { return }
            ConfigStore.save(config)
            if oldValue.provider != config.provider && runState.isActive {
                Task {
                    await stopTranslation()
                    statusNotice = "已切换为「\(config.provider.displayName)」，请点击右上角「开始实时翻译」重新启动。"
                }
            } else {
                activeEngine?.updateConfig(config)
            }
            overlayController.applyConfig(config)
            let langChanged = oldValue.sourceLanguage != config.sourceLanguage || oldValue.targetLanguage != config.targetLanguage
            let latencyChanged = oldValue.latencyMode != config.latencyMode
            if langChanged || latencyChanged {
                Task {
                    if langChanged {
                        await appleTranslationBridge.refreshAvailability(
                            source: config.sourceLanguage,
                            target: config.targetLanguage
                        )
                    }
                    // Hot-reconnect realtime cloud sessions so new language or latency mode takes effect right away
                    let isRealtimeSocket =
                        config.provider == .openAIRealtime ||
                        config.provider == .sonioxRealtime ||
                        config.provider == .stepFunRealtime ||
                        config.provider == .alibabaLiveTranslate ||
                        config.provider == .zhipuGLMRealtime ||
                        config.provider == .tencentRealtime ||
                        (config.provider == .geminiAudio && config.geminiTransportMode == .liveWebSocket)
                    if runState == .running && isRealtimeSocket {
                        statusNotice = latencyChanged
                            ? "已切换为「\(config.latencyMode.shortName)」，正在应用..."
                            : "已切换为「\(config.sourceLanguage.shortName) → \(config.targetLanguage.displayName)」，正在应用新语言..."
                        await stopTranslation(hideSubtitleOverlay: false)
                        await startTranslation()
                    }
                }
            }
        }
    }

    @Published var selectedTab: AppTab = .live
    @Published var runState: TranslationRunState = .idle
    @Published var audioLevel: Float = 0
    @Published var isSpeechDetected: Bool = false
    @Published var entries: [SubtitleEntry] = []
    @Published var overlayEntries: [SubtitleEntry] = []
    @Published var runningApps: [RunningAudioApp] = []
    @Published var hasScreenPermission: Bool = SystemAudioCapture.hasScreenCapturePermission()
    @Published var isOverlayVisible: Bool = false
    @Published var statusNotice: String? = nil

    // Connection test & model list UI state
    @Published var isTestingConnection: Bool = false
    @Published var connectionTestMessage: String? = nil
    @Published var connectionTestSucceeded: Bool? = nil
    @Published var discoveredGeminiLiveModels: [String] = []
    @Published var fetchedModelsByProvider: [String: [String]] = [:]
    @Published var isFetchingModels: Bool = false
    @Published var modelFetchError: String? = nil

    let updater = AppUpdater()
    let appleTranslationBridge = AppleTranslationBridge()

    private let audioCapture = SystemAudioCapture()
    private var activeEngine: CloudTranslationEngine?
    private lazy var overlayController = SubtitleOverlayWindowController(coordinator: self)
    private var isLoadingConfig = false
    private var fadeTask: Task<Void, Never>?
    private var sessionGeneration: UInt64 = 0
    private var lastSubtitleUpdateAt: Date = .distantPast
    private var updaterCancellable: AnyCancellable?
    private var bridgeCancellable: AnyCancellable?

    init() {
        isLoadingConfig = true
        self.config = ConfigStore.load()
        isLoadingConfig = false

        // Forward nested ObservableObjects so views refresh immediately
        updaterCancellable = updater.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        bridgeCancellable = appleTranslationBridge.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }

        Task {
            await refreshRunningApps()
            await appleTranslationBridge.refreshAvailability(
                source: config.sourceLanguage,
                target: config.targetLanguage
            )
            if config.autoCheckUpdates {
                await updater.checkForUpdates(repo: config.githubRepo, silent: true)
            }
        }
    }

    // MARK: - Translation Lifecycle

    func toggleTranslation() {
        if runState.isActive {
            Task { await stopTranslation() }
        } else {
            Task { await startTranslation() }
        }
    }

    func startTranslation() async {
        guard !runState.isActive else { return }
        if config.provider.requiresAPIKey {
            if config.provider == .tencentRealtime {
                if config.appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    config.secretID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    runState = .error("请先在「翻译引擎」页面填齐腾讯云的 AppID、SecretId 和 SecretKey。")
                    selectedTab = .cloud
                    return
                }
            } else {
                let trimmedKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedKey.isEmpty else {
                    runState = .error("请先在「翻译引擎」页面填入 API Key，或切换为免费的「苹果纯本地极速」模式。")
                    selectedTab = .cloud
                    return
                }
            }
        }

        sessionGeneration &+= 1
        let myGen = sessionGeneration

        statusNotice = nil
        runState = .connecting
        fadeTask?.cancel()
        fadeTask = nil
        overlayEntries.removeAll()
        showOverlay()

        let engine: CloudTranslationEngine
        switch config.provider {
        case .localApple:
            engine = LocalAppleTranslationEngine(bridge: appleTranslationBridge)
        case .sonioxRealtime:
            engine = SonioxRealtimeEngine()
        case .stepFunRealtime:
            engine = StepFunRealtimeEngine()
        case .alibabaLiveTranslate:
            engine = AlibabaLiveTranslateEngine()
        case .zhipuGLMRealtime:
            engine = ZhipuGLMRealtimeEngine()
        case .tencentRealtime:
            engine = TencentRealtimeEngine()
        case .openAIRealtime:
            engine = OpenAIRealtimeEngine()
        case .geminiAudio:
            if config.geminiTransportMode == .liveWebSocket {
                engine = GeminiLiveEngine { [weak self] models in
                    Task { @MainActor [weak self] in
                        self?.discoveredGeminiLiveModels = models
                    }
                }
            } else {
                engine = GeminiAudioEngine()
            }
        case .deepSeek:
            engine = DeepSeekTranslationEngine()
        case .openAICompatible:
            engine = OpenAICompatibleEngine()
        }
        self.activeEngine = engine

        do {
            try await engine.start(config: config) { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == myGen else { return }
                    self.handleEngineEvent(event)
                }
            }

            guard sessionGeneration == myGen else {
                await engine.stop()
                return
            }

            var lastMeterPush = CFAbsoluteTimeGetCurrent()
            try await audioCapture.start(
                mode: config.audioSourceMode,
                appBundleID: config.selectedAppBundleID,
                targetSampleRate: engine.preferredSampleRate,
                onChunk: { [weak self, weak engine] chunk in
                    engine?.processAudio(chunk)
                    // Throttle UI meter updates to ~16fps so CoreAudio's 50-100Hz callbacks never choke MainActor subtitle rendering
                    let now = CFAbsoluteTimeGetCurrent()
                    guard now - lastMeterPush >= 0.06 else { return }
                    lastMeterPush = now
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionGeneration == myGen else { return }
                        let boosted = min(1.0, chunk.rmsLevel * 7.5)
                        self.audioLevel = self.audioLevel * 0.45 + boosted * 0.55
                        self.isSpeechDetected = Double(chunk.rmsLevel) >= self.config.vadSensitivity
                    }
                },
                onError: { [weak self] error in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionGeneration == myGen else { return }
                        await self.stopTranslation()
                        self.runState = .error("声音捕获中断：\(error.localizedDescription)")
                    }
                }
            )

            guard sessionGeneration == myGen else {
                await audioCapture.stop()
                await engine.stop()
                return
            }

            hasScreenPermission = SystemAudioCapture.hasScreenCapturePermission()
            runState = .running
        } catch {
            await engine.stop()
            await audioCapture.stop()
            guard sessionGeneration == myGen else { return }
            self.activeEngine = nil
            self.audioLevel = 0
            self.isSpeechDetected = false
            self.hasScreenPermission = SystemAudioCapture.hasScreenCapturePermission()
            self.overlayEntries.removeAll()
            self.hideOverlay()
            self.runState = .error(error.localizedDescription)
        }
    }

    func stopTranslation(hideSubtitleOverlay: Bool = true) async {
        sessionGeneration &+= 1
        fadeTask?.cancel()
        fadeTask = nil

        if hideSubtitleOverlay {
            overlayEntries.removeAll()
            hideOverlay()
        }

        let engineToStop = activeEngine
        activeEngine = nil
        audioLevel = 0
        isSpeechDetected = false
        statusNotice = nil
        if case .error = runState {
            // Keep error visible if stopping due to error
        } else {
            runState = .idle
        }

        await audioCapture.stop()
        if let engineToStop {
            await engineToStop.stop()
        }
    }

    private func handleEngineEvent(_ event: TranslationEngineEvent) {
        switch event {
        case .connected:
            if runState == .connecting {
                runState = .running
            }
            statusNotice = nil

        case .statusNotice(let msg):
            statusNotice = msg

        case .partialUpdate(let id, let original, let translated):
            upsertSubtitle(id: id, original: original ?? "", translated: translated, isPartial: true)

        case .completedEntry(let id, let original, let translated):
            upsertSubtitle(id: id, original: original, translated: translated, isPartial: false)

        case .error(let msg):
            statusNotice = msg
            if runState == .connecting {
                Task {
                    await stopTranslation()
                    self.runState = .error(msg)
                }
            }
        }
    }

    private func upsertSubtitle(id: UUID, original: String, translated: String, isPartial: Bool) {
        if !config.showBilingual && translated.isEmpty {
            return
        }
        lastSubtitleUpdateAt = Date()
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            if !original.isEmpty {
                entries[idx].originalText = original
            }
            entries[idx].translatedText = translated
            entries[idx].isPartial = isPartial
        } else {
            // Drop any stale partial entry that never received a translation before starting a new line
            entries.removeAll { $0.isPartial && $0.translatedText.isEmpty && $0.id != id }
            let entry = SubtitleEntry(
                id: id,
                originalText: original,
                translatedText: translated,
                isPartial: isPartial
            )
            entries.append(entry)
            if entries.count > 200 {
                entries.removeFirst(entries.count - 200)
            }
        }

        if let oIdx = overlayEntries.firstIndex(where: { $0.id == id }) {
            if !original.isEmpty {
                overlayEntries[oIdx].originalText = original
            }
            overlayEntries[oIdx].translatedText = translated
            overlayEntries[oIdx].isPartial = isPartial
        } else {
            overlayEntries.removeAll { $0.isPartial && $0.translatedText.isEmpty && $0.id != id }
            let entry = SubtitleEntry(
                id: id,
                originalText: original,
                translatedText: translated,
                isPartial: isPartial
            )
            overlayEntries.append(entry)
            let maxKeep = max(1, config.maxVisibleLines)
            if overlayEntries.count > maxKeep {
                overlayEntries.removeFirst(overlayEntries.count - maxKeep)
            }
        }

        scheduleAutoFade()
    }

    private func scheduleAutoFade() {
        fadeTask?.cancel()
        let timeout = config.autoFadeSeconds
        guard timeout > 0 else { return }
        fadeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if Date().timeIntervalSince(self.lastSubtitleUpdateAt) >= timeout - 0.1 {
                withAnimation(.easeOut(duration: 0.35)) {
                    self.overlayEntries.removeAll()
                }
            }
        }
    }

    // MARK: - Floating Overlay Controls

    func showOverlay() {
        overlayController.show(with: config)
        isOverlayVisible = true
    }

    func hideOverlay() {
        overlayController.hide()
        isOverlayVisible = false
    }

    func toggleOverlay() {
        if isOverlayVisible {
            hideOverlay()
        } else {
            showOverlay()
        }
    }

    func resetOverlayPosition() {
        config.overlayX = nil
        config.overlayY = nil
        config.overlayWidth = 780
        config.overlayHeight = 132
        overlayController.resetToBottomCenter(config: config)
        if !isOverlayVisible {
            showOverlay()
        }
    }

    func persistOverlayFrame(_ rect: NSRect) {
        isLoadingConfig = true
        config.overlayX = rect.origin.x
        config.overlayY = rect.origin.y
        config.overlayWidth = rect.size.width
        config.overlayHeight = rect.size.height
        isLoadingConfig = false
        ConfigStore.save(config)
    }

    func showDemoSubtitles() {
        if !isOverlayVisible {
            showOverlay()
        }
        let samples: [(String, String)] = [
            ("He's literally one-shot behind the box, push him now!", "他就在箱子后面残血了，快冲他！"),
            ("OH NO WAY! What an insane clutch!", "卧槽不可能吧！这波残局翻盘太离谱了！")
        ]
        overlayEntries = samples.map { SubtitleEntry(originalText: $0.0, translatedText: $0.1, isPartial: false) }
        lastSubtitleUpdateAt = Date()
        scheduleAutoFade()
    }

    func clearHistory() {
        entries.removeAll()
        overlayEntries.removeAll()
    }

    func copyAllHistory() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let text = entries.compactMap { item -> String? in
            if !config.showBilingual && item.translatedText.isEmpty { return nil }
            let ts = formatter.string(from: item.timestamp)
            if !config.showBilingual || item.originalText.isEmpty {
                return "[\(ts)] \(item.translatedText)"
            }
            return "[\(ts)] \(item.translatedText)\n    \(item.originalText)"
        }.joined(separator: "\n")

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Permissions & Apps

    func refreshPermissionStatus() {
        hasScreenPermission = SystemAudioCapture.hasScreenCapturePermission()
    }

    func openScreenCaptureSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func relaunchApp() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; open -n \"\(bundlePath)\""]
        try? proc.run()
        AppDelegate.allowExplicitQuit = true
        NSApplication.shared.terminate(nil)
    }

    func refreshRunningApps() async {
        let apps = await SystemAudioCapture.fetchRunningApps()
        runningApps = apps
        if config.selectedAppBundleID.isEmpty, let first = apps.first {
            config.selectedAppBundleID = first.bundleID
        }
    }

    func prepareLocalLanguagePack() async {
        do {
            try await appleTranslationBridge.prepare(
                source: config.sourceLanguage,
                target: config.targetLanguage
            )
            statusNotice = "苹果离线翻译语言包已就绪，可以直接体验 0.5 秒极速本地翻译！"
        } catch {
            statusNotice = "准备本地语言包失败：\(error.localizedDescription)"
        }
    }

    func currentFetchedModels() -> [String] {
        let key = config.provider.rawValue
        if let list = fetchedModelsByProvider[key], !list.isEmpty {
            return list
        }
        if config.provider == .geminiAudio && !discoveredGeminiLiveModels.isEmpty {
            return discoveredGeminiLiveModels
        }
        return []
    }

    @discardableResult
    func fetchModelsForCurrentProvider() async -> Bool {
        isFetchingModels = true
        modelFetchError = nil
        let targetProvider = config.provider
        let res = await ModelListFetcher.fetchModels(for: config)
        isFetchingModels = false
        switch res {
        case .success(let models):
            fetchedModelsByProvider[targetProvider.rawValue] = models
            if targetProvider == .geminiAudio {
                discoveredGeminiLiveModels = models
            }
            if models.isEmpty {
                modelFetchError = "未查询到可用模型，请检查 API Key 或手动填写。"
                return false
            }
            return true
        case .failure(let err):
            modelFetchError = err.localizedDescription
            return false
        }
    }

    // MARK: - Cloud Test

    func testCloudConnection() async {
        isTestingConnection = true
        connectionTestMessage = nil
        connectionTestSucceeded = nil
        if config.provider == .geminiAudio && config.geminiTransportMode == .liveWebSocket {
            let liveResult = await GeminiLiveEngine.testLiveConnection(config: config)
            isTestingConnection = false
            switch liveResult {
            case .success(let info):
                if !info.discovered.isEmpty {
                    discoveredGeminiLiveModels = info.discovered
                }
                connectionTestSucceeded = true
                connectionTestMessage = "连接成功！Gemini Live 实时语音流已打通（自动匹配模型：\(info.model)）。"
            case .failure(let err):
                connectionTestSucceeded = false
                connectionTestMessage = err.localizedDescription
            }
            return
        }
        let result = await CloudConnectionTester.test(config: config)
        isTestingConnection = false
        switch result {
        case .success(let msg):
            connectionTestSucceeded = true
            connectionTestMessage = msg
        case .failure(let err):
            connectionTestSucceeded = false
            connectionTestMessage = err.localizedDescription
        }
    }

    // MARK: - Updates

    func checkForUpdates() async {
        await updater.checkForUpdates(repo: config.githubRepo, silent: false)
    }

    var openMainWindowHandler: (() -> Void)?

    func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openMainWindowHandler?()
        if let mainWin = NSApp.windows.first(where: { !($0 is FloatingSubtitlePanel) && $0.canBecomeKey }) {
            mainWin.makeKeyAndOrderFront(nil)
        }
    }
}
