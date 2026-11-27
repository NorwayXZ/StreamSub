import AppKit
import Foundation

@MainActor
final class AppUpdater: ObservableObject {
    @Published var status: UpdateStatus = .idle

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    static var buildNumber: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }

    private struct GitHubReleaseDTO: Decodable {
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let published_at: String?
        let assets: [GitHubAssetDTO]
    }

    private struct GitHubAssetDTO: Decodable {
        let name: String
        let browser_download_url: String
    }

    func checkForUpdates(repo: String, silent: Bool = false) async {
        let cleanedRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedRepo.isEmpty, cleanedRepo.contains("/") else {
            if !silent {
                status = .error("GitHub 仓库格式不正确（应为 用户名/仓库名）")
            }
            return
        }

        if !silent {
            status = .checking
        }

        guard let url = URL(string: "https://api.github.com/repos/\(cleanedRepo)/releases/latest") else {
            if !silent { status = .error("更新地址无效") }
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("StreamSub/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let release: ReleaseInfo?
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                if !silent { status = .error("无法连接到 GitHub") }
                return
            }

            if http.statusCode == 404 {
                status = .upToDate(currentVersion: Self.currentVersion, checkedAt: Date())
                return
            } else if (200...299).contains(http.statusCode) {
                let dto = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
                let remoteVersion = Self.normalizeVersion(dto.tag_name)
                let zipAsset = dto.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
                release = ReleaseInfo(
                    version: remoteVersion,
                    tagName: dto.tag_name,
                    name: (dto.name?.isEmpty == false ? dto.name! : dto.tag_name),
                    notes: (dto.body?.isEmpty == false ? dto.body! : "包含性能优化与问题修复。"),
                    htmlURL: URL(string: dto.html_url) ?? URL(string: "https://github.com/\(cleanedRepo)/releases")!,
                    downloadURL: zipAsset.flatMap { URL(string: $0.browser_download_url) },
                    publishedAt: dto.published_at ?? ""
                )
            } else if http.statusCode == 403 || http.statusCode == 429 {
                // Fallback when shared IP hits unauthenticated api.github.com rate limit
                release = try await fetchLatestViaWebRedirect(repo: cleanedRepo)
            } else {
                if !silent { status = .error("检查更新失败（状态码 \(http.statusCode)）") }
                return
            }

            guard let release else {
                status = .upToDate(currentVersion: Self.currentVersion, checkedAt: Date())
                return
            }

            let localVersion = Self.normalizeVersion(Self.currentVersion)
            if Self.isNewer(remote: release.version, local: localVersion) {
                status = .updateAvailable(release)
            } else {
                status = .upToDate(currentVersion: Self.currentVersion, checkedAt: Date())
            }
        } catch {
            if !silent {
                status = .error("检查更新失败：\(error.localizedDescription)")
            }
        }
    }

    private func fetchLatestViaWebRedirect(repo: String) async throws -> ReleaseInfo? {
        guard let url = URL(string: "https://github.com/\(repo)/releases/latest") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 12
        req.setValue("StreamSub/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        let (_, response) = try await URLSession.shared.data(for: req)
        guard let finalURL = response.url else { return nil }
        let path = finalURL.path
        guard let range = path.range(of: "/releases/tag/") else { return nil }
        let tag = String(path[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !tag.isEmpty else { return nil }

        let version = Self.normalizeVersion(tag)
        let zipURL = URL(string: "https://github.com/\(repo)/releases/download/\(tag)/StreamSub-v\(version)-macOS.zip")
        return ReleaseInfo(
            version: version,
            tagName: tag,
            name: "StreamSub \(tag)",
            notes: "从 GitHub Releases 检测到新版本 \(tag)，点击即可下载升级。",
            htmlURL: finalURL,
            downloadURL: zipURL,
            publishedAt: ""
        )
    }

    func downloadAndInstall(_ release: ReleaseInfo) async {
        guard let downloadURL = release.downloadURL else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        // If running via `swift run` (not inside a .app bundle), open release page directly
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else {
            NSWorkspace.shared.open(release.htmlURL)
            status = .error("当前是开发调试模式运行，已为你打开下载页面。")
            return
        }

        status = .downloading(progress: 0.05)

        do {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("StreamSubUpdate-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            let zipPath = tempRoot.appendingPathComponent("StreamSub-update.zip")

            let (asyncBytes, response) = try await URLSession.shared.bytes(from: downloadURL)
            let expectedLength = response.expectedContentLength
            var downloaded = Data()
            if expectedLength > 0 {
                downloaded.reserveCapacity(Int(expectedLength))
            }

            var received: Int64 = 0
            for try await byte in asyncBytes {
                downloaded.append(byte)
                received += 1
                if expectedLength > 0 && (received % 32768 == 0) {
                    let pct = min(0.95, Double(received) / Double(expectedLength))
                    status = .downloading(progress: pct)
                }
            }
            try downloaded.write(to: zipPath)

            status = .installing

            // Extract with ditto (preserves macOS bundle signatures & symlinks)
            let extractDir = tempRoot.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-xk", zipPath.path, extractDir.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else {
                throw NSError(domain: "AppUpdater", code: 1, userInfo: [NSLocalizedDescriptionKey: "解压更新包失败"])
            }

            guard let newAppURL = findAppBundle(in: extractDir) else {
                throw NSError(domain: "AppUpdater", code: 2, userInfo: [NSLocalizedDescriptionKey: "更新包内未找到 StreamSub.app"])
            }

            try launchSelfReplaceScript(newAppPath: newAppURL.path, currentAppPath: bundlePath, cleanupDir: tempRoot.path)
            AppDelegate.allowExplicitQuit = true
            NSApplication.shared.terminate(nil)
        } catch {
            status = .error("自动更新失败：\(error.localizedDescription)")
        }
    }

    private func findAppBundle(in dir: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        for case let item as URL in enumerator {
            if item.pathExtension == "app" {
                return item
            }
        }
        return nil
    }

    private func launchSelfReplaceScript(newAppPath: String, currentAppPath: String, cleanupDir: String) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptPath = "\(cleanupDir)/apply_update.sh"
        let backupPath = "\(currentAppPath).backup-\(pid)"

        let script = """
        #!/bin/sh
        # Wait for running StreamSub process to exit cleanly
        while kill -0 \(pid) 2>/dev/null; do
            sleep 0.25
        done

        # Atomic swap with rollback safety
        mv "\(currentAppPath)" "\(backupPath)" || exit 1
        if cp -R "\(newAppPath)" "\(currentAppPath)"; then
            rm -rf "\(backupPath)"
            xattr -dr com.apple.quarantine "\(currentAppPath)" 2>/dev/null || true
            open -n "\(currentAppPath)"
        else
            mv "\(backupPath)" "\(currentAppPath)"
        fi
        rm -rf "\(cleanupDir)"
        """

        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptPath]
        try proc.run()
    }

    static func normalizeVersion(_ raw: String) -> String {
        var v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.hasPrefix("v") || v.hasPrefix("V") {
            v.removeFirst()
        }
        return v
    }

    static func isNewer(remote: String, local: String) -> Bool {
        let rParts = remote.split(separator: ".").map { Int($0) ?? 0 }
        let lParts = local.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(rParts.count, lParts.count)
        for i in 0..<count {
            let r = i < rParts.count ? rParts[i] : 0
            let l = i < lParts.count ? lParts[i] : 0
            if r != l { return r > l }
        }
        return false
    }
}
