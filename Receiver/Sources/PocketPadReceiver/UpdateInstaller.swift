import AppKit
import Foundation

struct UpdateInstallError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Downloads the latest release zip from GitHub, verifies it and swaps it in for the running
/// `.app` bundle, then relaunches. Works for the ad-hoc signed menu bar app installed in
/// /Applications (the app bundle is replaced in place).
@MainActor
final class UpdateInstaller: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case extracting
        case installing
        case done
        case failed(String)
    }

    @Published var phase: Phase = .idle

    func reset() {
        phase = .idle
    }

    func start(release: ReleaseInfo, relaunch: Bool = true) async {
        if case .done = phase { return }
        if case .downloading = phase { return }

        guard let url = release.updateArchiveURL else {
            phase = .failed("这个版本没有提供可自动安装的 Mac 压缩包，请手动下载安装")
            return
        }

        phase = .downloading(0)
        let archive = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketPad-\(release.version)-update.zip")

        do {
            try? FileManager.default.removeItem(at: archive)
            try await Self.download(url: url, to: archive) { [weak self] progress in
                Task { @MainActor in
                    guard let self, case .downloading = self.phase else { return }
                    self.phase = .downloading(progress)
                }
            }

            phase = .extracting
            let extractedApp = try await Task.detached(priority: .userInitiated) {
                try Self.extract(archive: archive)
            }.value

            phase = .installing
            let installedApp = try await Task.detached(priority: .userInitiated) {
                try Self.replaceCurrentApp(with: extractedApp, expectedVersion: release.version)
            }.value

            try? FileManager.default.removeItem(at: archive)
            phase = .done

            if relaunch {
                try? await Task.sleep(nanoseconds: 900_000_000)
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                task.arguments = ["-n", installedApp.path]
                try? task.run()
                try? await Task.sleep(nanoseconds: 300_000_000)
                NSApp.terminate(nil)
            }
        } catch {
            try? FileManager.default.removeItem(at: archive)
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: - Steps

    private nonisolated static func download(
        url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var request = URLRequest(url: url)
        request.setValue("PocketPad/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateInstallError("服务器没有响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateInstallError("下载更新失败（HTTP \(http.statusCode)）")
        }

        let total = http.expectedContentLength
        let fm = FileManager.default
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw UpdateInstallError("无法创建临时下载文件")
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var received: Int64 = 0
        var buffer = Data()
        buffer.reserveCapacity(128 * 1024)

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 128 * 1024 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if total > 0 {
                    progress(min(1.0, Double(received) / Double(total)))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
        }
        progress(1.0)
    }

    private nonisolated static func extract(archive: URL) throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("PocketPad-install-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, work.path])
        guard let app = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else {
            throw UpdateInstallError("更新包内容异常：没有找到应用")
        }
        return app
    }

    private nonisolated static func replaceCurrentApp(with newApp: URL, expectedVersion: String) throws -> URL {
        let fm = FileManager.default
        let current = Bundle.main.bundleURL

        guard current.pathExtension == "app" else {
            throw UpdateInstallError("当前不是从 .app 应用启动，无法自动更新")
        }
        if current.path.contains("/AppTranslocation/") {
            throw UpdateInstallError("请先把「口袋触控板」拖进「应用程序」文件夹，再使用应用内更新")
        }

        // Validate the downloaded bundle before touching the installed app.
        guard let plist = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")) as? [String: Any] else {
            throw UpdateInstallError("更新包信息读取失败")
        }
        guard let newID = plist["CFBundleIdentifier"] as? String, newID == Bundle.main.bundleIdentifier else {
            throw UpdateInstallError("更新包与当前应用不匹配")
        }
        guard let newVersion = plist["CFBundleShortVersionString"] as? String, newVersion == expectedVersion else {
            throw UpdateInstallError("更新包版本不正确")
        }
        do {
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
        } catch {
            throw UpdateInstallError("更新包签名校验失败，已取消更新")
        }

        let parent = current.deletingLastPathComponent()
        let staged = parent.appendingPathComponent(".PocketPad-update-\(UUID().uuidString).app")
        let backup = parent.appendingPathComponent(".PocketPad-backup-\(UUID().uuidString).app")

        do {
            try fm.copyItem(at: newApp, to: staged)
        } catch {
            throw UpdateInstallError("无法写入「\(parent.path)」，请检查文件夹权限，或手动下载安装")
        }
        try? fm.removeItem(at: newApp.deletingLastPathComponent())

        do {
            try fm.moveItem(at: current, to: backup)
        } catch {
            try? fm.removeItem(at: staged)
            throw UpdateInstallError("无法替换正在运行的应用：\(error.localizedDescription)")
        }

        do {
            try fm.moveItem(at: staged, to: current)
        } catch {
            try? fm.moveItem(at: backup, to: current)
            try? fm.removeItem(at: staged)
            throw UpdateInstallError("替换应用失败：\(error.localizedDescription)")
        }

        try? fm.removeItem(at: backup)
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", current.path])
        return current
    }

    @discardableResult
    private nonisolated static func run(_ path: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateInstallError("\(URL(fileURLWithPath: path).lastPathComponent) 执行失败（\(process.terminationStatus)）")
        }
        return process.terminationStatus
    }
}
