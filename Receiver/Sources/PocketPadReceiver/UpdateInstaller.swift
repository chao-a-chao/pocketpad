import AppKit
import CryptoKit
import Foundation

struct UpdateInstallError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Downloads the latest release zip from GitHub, verifies its SHA-256 against the
/// digest published by the GitHub releases API, checks the bundle and swaps it in for
/// the running `.app` bundle, then relaunches. Works for the ad-hoc signed menu bar app
/// installed in /Applications (the app bundle is replaced in place).
@MainActor
final class UpdateInstaller: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case verifying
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

        guard let asset = release.updateArchive, let url = asset.browserDownloadURL as URL? else {
            phase = .failed("这个版本没有提供可自动安装的 Mac 压缩包，请手动下载安装")
            return
        }
        guard let digest = asset.digest, !digest.isEmpty else {
            phase = .failed("更新包缺少校验信息，请手动下载安装")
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

            phase = .verifying
            let expectedDigest = digest
            try await Task.detached(priority: .userInitiated) {
                try Self.verifySHA256(file: archive, digest: expectedDigest)
            }.value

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

        let session = DownloadSession(destination: destination, onProgress: progress)
        let downloaded = try await session.start(request: request)
        progress(1.0)
        _ = downloaded
    }

    /// Compares the archive against GitHub's "sha256:<hex>" asset digest.
    private nonisolated static func verifySHA256(file: URL, digest: String) throws {
        let prefix = "sha256:"
        guard digest.lowercased().hasPrefix(prefix) else {
            throw UpdateInstallError("更新包校验算法不受支持，已取消更新")
        }
        let expected = String(digest.dropFirst(prefix.count)).lowercased()
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw UpdateInstallError("更新包校验失败（内容与发布信息不一致），已取消更新")
        }
    }

    private nonisolated static func extract(archive: URL) throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("PocketPad-install-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, work.path])
        guard let app = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else {
            try? fm.removeItem(at: work)
            throw UpdateInstallError("更新包内容异常：没有找到应用")
        }
        return app
    }

    private nonisolated static func replaceCurrentApp(with newApp: URL, expectedVersion: String) throws -> URL {
        let fm = FileManager.default
        let current = Bundle.main.bundleURL
        defer { try? fm.removeItem(at: newApp.deletingLastPathComponent()) }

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

/// URLSessionDownloadTask wrapper that reports progress and hands back the moved file.
private final class DownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var finished = false

    init(destination: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func start(request: URLRequest) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            self.continuation = continuation
            lock.unlock()
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            lock.lock()
            self.session = session
            lock.unlock()
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse else {
            finish(.failure(UpdateInstallError("服务器没有响应")))
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            finish(.failure(UpdateInstallError("下载更新失败（HTTP \(http.statusCode)）")))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        lock.unlock()
        session?.finishTasksAndInvalidate()
        continuation?.resume(with: result)
    }
}
