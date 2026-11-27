import Foundation

enum ModelListFetcher {
    static func fetchModels(for config: AppConfig) async -> Result<[String], Error> {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        switch config.provider {
        case .localApple:
            return .success(["Apple On-Device"])

        case .tencentRealtime:
            return .success(["hunyuan-translation-lite", "hunyuan-translation"])

        case .sonioxRealtime:
            guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }
            return await fetchSonioxModels(baseURL: config.effectiveBaseURL, apiKey: key)

        case .geminiAudio:
            guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }
            return await fetchGeminiModels(config: config, apiKey: key)

        case .alibabaLiveTranslate:
            guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }
            return await fetchAlibabaModels(baseURL: config.effectiveBaseURL, apiKey: key)

        case .stepFunRealtime:
            guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }
            return await fetchOpenAIStyleModels(
                baseURL: config.effectiveBaseURL,
                apiKey: key,
                filterKeywords: ["realtime", "step-audio", "stepaudio", "1o-audio"],
                preferredOrder: ["stepaudio-3-realtime", "stepaudio-2.5-realtime", "step-audio-2", "step-audio-2-mini"]
            )

        case .openAIRealtime:
            guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }
            let cleanBase = config.effectiveBaseURL.replacingOccurrences(of: "platform.openai.com", with: "api.openai.com")
            return await fetchOpenAIStyleModels(
                baseURL: cleanBase,
                apiKey: key,
                filterKeywords: ["realtime"],
                preferredOrder: ["gpt-realtime-2.1", "gpt-realtime-2.1-mini", "gpt-realtime", "gpt-realtime-mini"]
            )

        case .zhipuGLMRealtime:
            guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }
            let base = "https://open.bigmodel.cn/api/paas/v4"
            let res = await fetchOpenAIStyleModels(
                baseURL: base,
                apiKey: key,
                filterKeywords: ["realtime"],
                preferredOrder: ["glm-realtime-flash", "glm-realtime-air", "glm-realtime"]
            )
            switch res {
            case .success(let list) where !list.isEmpty:
                return .success(list)
            default:
                return .success(["glm-realtime-flash", "glm-realtime-air", "glm-realtime"])
            }

        case .deepSeek:
            guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }
            return await fetchOpenAIStyleModels(
                baseURL: config.effectiveBaseURL,
                apiKey: key,
                filterKeywords: [],
                preferredOrder: ["deepseek-chat", "deepseek-reasoner"]
            )

        case .openAICompatible:
            guard !key.isEmpty else { return .failure(CloudEngineError.missingAPIKey) }
            return await fetchOpenAIStyleModels(
                baseURL: config.effectiveBaseURL,
                apiKey: key,
                filterKeywords: [],
                preferredOrder: ["gpt-4o-mini", "deepseek-chat", "gemini-2.5-flash"]
            )
        }
    }

    // MARK: - Soniox `/v1/models`

    private static func fetchSonioxModels(baseURL: String, apiKey: String) async -> Result<[String], Error> {
        let host = baseURL.lowercased().contains(".eu.") ? "https://api.eu.soniox.com" : "https://api.soniox.com"
        guard let url = URL(string: "\(host)/v1/models") else {
            return .failure(CloudEngineError.invalidURL(host))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(CloudEngineError.malformedResponse("网络无响应"))
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? ""))
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["models"] as? [[String: Any]] else {
                return .failure(CloudEngineError.malformedResponse("未能解析 Soniox 模型列表"))
            }

            var rtIDs: [String] = []
            var allIDs: [String] = []
            for item in arr {
                guard let id = item["id"] as? String, !id.isEmpty else { continue }
                allIDs.append(id)
                let mode = (item["transcription_mode"] as? String) ?? ""
                if mode == "real_time" || id.lowercased().contains("rt") {
                    rtIDs.append(id)
                }
            }
            let final = rtIDs.isEmpty ? allIDs : rtIDs
            let sorted = sortWithPreferred(final, preferred: ["stt-rt-v6", "stt-rt-v4", "stt-rt-v3", "stt-rt-preview"])
            return .success(sorted)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Gemini `/v1beta/models`

    private static func fetchGeminiModels(config: AppConfig, apiKey: String) async -> Result<[String], Error> {
        var base = config.effectiveBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.isEmpty { base = "https://generativelanguage.googleapis.com" }

        guard let url = URL(string: "\(base)/v1beta/models?key=\(apiKey)&pageSize=200") else {
            return .failure(CloudEngineError.invalidURL(base))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(CloudEngineError.malformedResponse("网络无响应"))
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? ""))
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["models"] as? [[String: Any]] else {
                return .failure(CloudEngineError.malformedResponse("未能解析 Gemini 模型列表"))
            }

            let targetMethod = config.geminiTransportMode == .liveWebSocket ? "bidiGenerateContent" : "generateContent"
            var result: [String] = []
            for m in arr {
                guard let rawName = m["name"] as? String,
                      let methods = m["supportedGenerationMethods"] as? [String],
                      methods.contains(targetMethod) else {
                    continue
                }
                let id = GeminiLiveEngine.stripModelsPrefix(rawName)
                if config.geminiTransportMode == .restSegmented && !id.lowercased().contains("gemini") {
                    continue
                }
                result.append(id)
            }
            let sorted = sortWithPreferred(result, preferred: [
                "gemini-2.5-flash-native-audio-latest",
                "gemini-2.5-flash-native-audio-preview-12-2025",
                "gemini-2.5-flash",
                "gemini-2.5-flash-lite"
            ])
            return .success(sorted)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Alibaba DashScope `/compatible-mode/v1/models`

    private static func fetchAlibabaModels(baseURL: String, apiKey: String) async -> Result<[String], Error> {
        let host = baseURL.lowercased().contains("intl")
            ? "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
            : "https://dashscope.aliyuncs.com/compatible-mode/v1"
        return await fetchOpenAIStyleModels(
            baseURL: host,
            apiKey: apiKey,
            filterKeywords: ["livetranslate", "realtime", "omni"],
            preferredOrder: [
                "qwen3.8-livetranslate-flash-realtime",
                "qwen3.5-livetranslate-flash-realtime",
                "qwen3.8-omni-flash-realtime",
                "qwen3.5-omni-flash-realtime"
            ]
        )
    }

    // MARK: - Generic OpenAI-Compatible `GET /models`

    private static func fetchOpenAIStyleModels(
        baseURL: String,
        apiKey: String,
        filterKeywords: [String],
        preferredOrder: [String]
    ) async -> Result<[String], Error> {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasPrefix("wss://") { base = "https://" + base.dropFirst(6) }
        if base.hasPrefix("ws://") { base = "http://" + base.dropFirst(5) }
        if base.hasSuffix("/realtime") { base = String(base.dropLast("/realtime".count)) }

        let endpoint = base.hasSuffix("/models") ? base : "\(base)/models"
        guard let url = URL(string: endpoint) else {
            return .failure(CloudEngineError.invalidURL(endpoint))
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(CloudEngineError.malformedResponse("网络无响应"))
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(CloudEngineError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? ""))
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["data"] as? [[String: Any]] else {
                return .failure(CloudEngineError.malformedResponse("接口返回的不是标准模型列表 JSON"))
            }

            let allIDs = Array(Set(arr.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }))
            let filtered: [String]
            if filterKeywords.isEmpty {
                filtered = allIDs
            } else {
                let matched = allIDs.filter { id in
                    let lower = id.lowercased()
                    return filterKeywords.contains(where: { lower.contains($0) })
                }
                filtered = matched.isEmpty ? allIDs : matched
            }
            return .success(sortWithPreferred(filtered, preferred: preferredOrder))
        } catch {
            return .failure(error)
        }
    }

    private static func sortWithPreferred(_ models: [String], preferred: [String]) -> [String] {
        let unique = Array(Set(models))
        return unique.sorted { a, b in
            let ia = preferred.firstIndex(of: a) ?? 9999
            let ib = preferred.firstIndex(of: b) ?? 9999
            if ia != ib { return ia < ib }
            // Put newer version numbers / realtime first
            return a.localizedStandardCompare(b) == .orderedDescending
        }
    }
}
