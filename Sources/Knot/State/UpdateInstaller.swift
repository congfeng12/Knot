import AppKit
import Foundation

/// Progress snapshot emitted while the update archive is downloading.
struct UpdateDownloadProgress: Sendable {
    let fraction: Double
    let receivedBytes: Int64
    let totalBytes: Int64

    var formattedByteProgress: String? {
        guard totalBytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        let received = formatter.string(fromByteCount: receivedBytes)
        let total = formatter.string(fromByteCount: totalBytes)
        return "\(received) / \(total)"
    }
}

enum UpdateInstallError: LocalizedError, Sendable {
    case missingDownloadURL
    case httpStatus(Int)
    case downloadIncomplete
    case extractionFailed(String)
    case invalidBundle
    case versionMismatch(expected: String, actual: String)
    case destinationNotWritable(String)
    case installLaunchFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingDownloadURL:
            return L10n.t("当前发布未提供可自动安装的更新包，请打开下载页面。")
        case .httpStatus(let code):
            return L10n.tFormat("更新包下载失败（HTTP %d）", code)
        case .downloadIncomplete:
            return L10n.t("更新包下载未完成，请重试。")
        case .extractionFailed(let detail):
            return detail.isEmpty
                ? L10n.t("更新包解压失败，请重试。")
                : L10n.tFormat("更新包解压失败：%@", detail)
        case .invalidBundle:
            return L10n.t("更新包内容无效，未找到可安装的 Knot.app。")
        case .versionMismatch(let expected, let actual):
            return L10n.tFormat("更新包版本不匹配：期望 %@，实际 %@。", expected, actual)
        case .destinationNotWritable(let path):
            return L10n.tFormat("没有权限替换当前应用（%@），请打开下载页面手动安装。", path)
        case .installLaunchFailed(let detail):
            return L10n.tFormat("无法启动更新安装进程：%@", detail)
        }
    }
}

/// Downloads a GitHub release zip, extracts the contained app bundle and asks
/// a detached shell helper to swap it into place once the current process
/// exits, then relaunch. The helper is deliberately outside the app bundle so
/// it survives the running process being replaced.
enum AppUpdateInstaller {
    static func download(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (UpdateDownloadProgress) -> Void
    ) async throws {
        let operation = UpdateDownloadOperation()
        _ = try await operation.download(from: url, to: destination, onProgress: onProgress)
    }

    static func extractApp(from zipURL: URL, expectedVersion: String) async throws -> URL {
        let fileManager = FileManager.default
        let extractRoot = zipURL.deletingLastPathComponent().appendingPathComponent("extracted", isDirectory: true)
        if fileManager.fileExists(atPath: extractRoot.path) {
            try fileManager.removeItem(at: extractRoot)
        }
        try fileManager.createDirectory(at: extractRoot, withIntermediateDirectories: true)
        try await runProcess(
            executablePath: "/usr/bin/ditto",
            arguments: ["-x", "-k", zipURL.path, extractRoot.path]
        )
        let contents = try fileManager.contentsOfDirectory(
            at: extractRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        guard let appURL = contents.first(where: { $0.pathExtension.lowercased() == "app" })
            ?? contents.flatMap({ nestedApps(in: $0) }).first else {
            throw UpdateInstallError.invalidBundle
        }
        try validateApp(at: appURL, expectedVersion: expectedVersion)
        return appURL
    }

    private static func nestedApps(in directory: URL) -> [URL] {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return children.filter { $0.pathExtension.lowercased() == "app" }
    }

    static func validateApp(at appURL: URL, expectedVersion: String) throws {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID == (Bundle.main.bundleIdentifier ?? "com.knot.gitclient") else {
            throw UpdateInstallError.invalidBundle
        }
        let actualVersion = plist["CFBundleShortVersionString"] as? String ?? ""
        guard UpdateChecker.normalizedVersion(actualVersion)
            == UpdateChecker.normalizedVersion(expectedVersion) else {
            throw UpdateInstallError.versionMismatch(expected: expectedVersion, actual: actualVersion)
        }
    }

    /// Writes and launches a helper that waits for the current process to exit,
    /// swaps the new `.app` into the current bundle location, and reopens it.
    /// The actual swap happens after this process terminates so the old bundle
    /// is never overwritten while it is still executing.
    static func scheduleInstallAndRelaunch(sourceApp: URL) throws {
        let fileManager = FileManager.default
        let destination = Bundle.main.bundleURL
        guard destination.pathExtension.lowercased() == "app" else {
            throw UpdateInstallError.invalidBundle
        }
        let parent = destination.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parent.path),
              fileManager.isWritableFile(atPath: destination.path) else {
            throw UpdateInstallError.destinationNotWritable(destination.path)
        }

        let scriptURL = sourceApp
            .deletingLastPathComponent()
            .appendingPathComponent("install-update.sh")
        let script = """
        #!/bin/bash
        set -u
        APP_PID="$1"
        SOURCE_APP="$2"
        DEST_APP="$3"
        BACKUP_APP="${DEST_APP}.update-backup-$$"

        for _ in $(seq 1 200); do
          if ! kill -0 "$APP_PID" 2>/dev/null; then
            break
          fi
          sleep 0.1
        done
        sleep 0.25

        if [ -d "$BACKUP_APP" ]; then
          rm -rf "$BACKUP_APP"
        fi
        if ! mv "$DEST_APP" "$BACKUP_APP"; then
          /usr/bin/open -n "$DEST_APP" >/dev/null 2>&1 || true
          exit 1
        fi
        if ! mv "$SOURCE_APP" "$DEST_APP"; then
          mv "$BACKUP_APP" "$DEST_APP" >/dev/null 2>&1 || true
          /usr/bin/open -n "$DEST_APP" >/dev/null 2>&1 || true
          exit 1
        fi
        rm -rf "$BACKUP_APP"
        /usr/bin/xattr -dr com.apple.quarantine "$DEST_APP" >/dev/null 2>&1 || true
        /usr/bin/open -n "$DEST_APP"
        """
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        } catch {
            throw UpdateInstallError.installLaunchFailed(error.localizedDescription)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            sourceApp.path,
            destination.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw UpdateInstallError.installLaunchFailed(error.localizedDescription)
        }
    }

    private static func runProcess(executablePath: String, arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice

        // Drain stderr while the tool runs. Reading only after termination can
        // deadlock once `ditto` fills the pipe buffer with diagnostics.
        let readHandle = stderrPipe.fileHandleForReading
        let writeHandle = stderrPipe.fileHandleForWriting
        let stderrReader = Task.detached(priority: .utility) { () -> Data in
            (try? readHandle.readToEnd()) ?? Data()
        }

        let state = UpdateProcessState()
        let status: Int32
        do {
            status = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    guard state.install(continuation) else {
                        try? writeHandle.close()
                        return
                    }
                    process.terminationHandler = { finished in
                        _ = state.finish(.success(finished.terminationStatus))
                    }
                    do {
                        try process.run()
                        // Drop the parent's write end so the reader sees EOF
                        // when the child exits.
                        try? writeHandle.close()
                    } catch {
                        try? writeHandle.close()
                        _ = state.finish(.failure(error))
                        return
                    }
                    state.setProcess(process)
                    let timeout: TimeInterval = 120
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                        _ = state.finish(.failure(
                            UpdateInstallError.extractionFailed("解压超时，请重试。")
                        ))
                    }
                }
            } onCancel: {
                try? writeHandle.close()
                state.cancel()
            }
        } catch {
            throw error
        }
        let stderrData = await stderrReader.value
        guard status == 0 else {
            let text = String(decoding: stderrData.prefix(16 * 1024), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateInstallError.extractionFailed(text)
        }
    }
}

private final class UpdateProcessState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Error>?
    private var process: Process?
    private var finished = false
    private var cancelled = false

    func install(_ continuation: CheckedContinuation<Int32, Error>) -> Bool {
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func setProcess(_ process: Process) {
        lock.lock()
        self.process = process
        let shouldTerminate = cancelled && !finished
        lock.unlock()
        if shouldTerminate {
            process.terminate()
        }
    }

    func cancel() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        cancelled = true
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let process = self.process
        self.process = nil
        lock.unlock()
        process?.terminate()
        continuation?.resume(throwing: CancellationError())
    }

    @discardableResult
    func finish(_ result: Result<Int32, Error>) -> Bool {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return false
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let process = self.process
        self.process = nil
        lock.unlock()
        if case .failure = result {
            process?.terminate()
        }
        switch result {
        case .success(let code):
            continuation?.resume(returning: code)
        case .failure(let error):
            continuation?.resume(throwing: error)
        }
        return true
    }
}

/// URLSession delegate bridging download progress to an async call.
private final class UpdateDownloadOperation: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var destination: URL?
    private var onProgress: (@Sendable (UpdateDownloadProgress) -> Void)?
    private var lastReportedFraction: Double = -1
    private var lastReportedBytes: Int64 = -1
    private var cancelled = false

    func download(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (UpdateDownloadProgress) -> Void
    ) async throws -> URL {
        if Task.isCancelled { throw CancellationError() }
        self.resetCancelledFlag()
        let request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 60
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.lock.lock()
                if self.cancelled {
                    self.lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                self.destination = destination
                self.onProgress = onProgress
                self.lastReportedFraction = -1
                self.lastReportedBytes = -1
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 30
                configuration.timeoutIntervalForResource = 600
                configuration.httpShouldSetCookies = false
                configuration.urlCache = nil
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.downloadTask(with: request)
                self.task = task
                self.lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func resetCancelledFlag() {
        lock.lock()
        cancelled = false
        lock.unlock()
    }

    func cancel() {
        self.lock.lock()
        self.cancelled = true
        let task = self.task
        self.lock.unlock()
        task?.cancel()
        self.finish(.failure(CancellationError()))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 0
        let fraction = total > 0
            ? min(max(Double(totalBytesWritten) / Double(total), 0), 1)
            : 0
        self.lock.lock()
        let shouldReport: Bool
        if total > 0 {
            shouldReport = fraction >= 1
                || self.lastReportedFraction < 0
                || fraction - self.lastReportedFraction >= 0.01
            if shouldReport { self.lastReportedFraction = fraction }
        } else {
            shouldReport = self.lastReportedBytes < 0
                || totalBytesWritten - self.lastReportedBytes >= 64 * 1024
            if shouldReport { self.lastReportedBytes = totalBytesWritten }
        }
        let callback = self.onProgress
        self.lock.unlock()
        if shouldReport {
            callback?(
                UpdateDownloadProgress(
                    fraction: fraction,
                    receivedBytes: totalBytesWritten,
                    totalBytes: total
                )
            )
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let http = downloadTask.response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
            self.finish(.failure(UpdateInstallError.httpStatus(code)))
            return
        }
        self.lock.lock()
        let destination = self.destination
        self.lock.unlock()
        guard let destination else {
            self.finish(.failure(UpdateInstallError.downloadIncomplete))
            return
        }
        do {
            let fileManager = FileManager.default
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: location, to: destination)
            self.finish(.success(destination))
        } catch {
            self.finish(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            self.finish(.failure(error))
        } else {
            self.finish(.failure(UpdateInstallError.downloadIncomplete))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        self.lock.lock()
        guard let continuation = self.continuation else {
            self.lock.unlock()
            return
        }
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.task = nil
        self.onProgress = nil
        self.lock.unlock()
        session?.invalidateAndCancel()
        continuation.resume(with: result)
    }
}
