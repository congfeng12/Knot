import AppKit
import CryptoKit
import Foundation
import PlatformKit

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
    case downloadTooLarge(Int)
    case downloadSizeMismatch(expected: Int, actual: Int)
    case checksumUnavailable
    case checksumMismatch(expected: String, actual: String)
    case invalidSignature(String)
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
        case .downloadTooLarge(let bytes):
            return L10n.tFormat("更新包超过大小上限（%d 字节），已中止下载。", bytes)
        case .downloadSizeMismatch(let expected, let actual):
            return L10n.tFormat("更新包大小不一致：期望 %d 字节，实际 %d 字节。", expected, actual)
        case .checksumUnavailable:
            return L10n.t("无法获取更新包校验文件，请打开下载页面手动安装。")
        case .checksumMismatch:
            return L10n.t("更新包 SHA256 校验失败，已中止安装，请重试或手动下载。")
        case .invalidSignature(let detail):
            return detail.isEmpty
                ? L10n.t("更新包签名校验失败，已中止安装。")
                : L10n.tFormat("更新包签名校验失败：%@", detail)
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
    /// GitHub release asset URLs redirect to a CDN host; this session is used
    /// for the unauthenticated checksum fetch only.
    private static let checksumFetchSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    static func download(
        from url: URL,
        to destination: URL,
        expectedSize: Int64? = nil,
        onProgress: @escaping @Sendable (UpdateDownloadProgress) -> Void
    ) async throws {
        guard UpdateChecker.isAllowedAssetURL(url) else {
            throw UpdateInstallError.missingDownloadURL
        }
        let operation = UpdateDownloadOperation()
        _ = try await operation.download(
            from: url,
            to: destination,
            expectedSize: expectedSize,
            onProgress: onProgress
        )
    }

    /// Fetches `SHA256SUMS.txt` and returns the digest recorded for the
    /// archive being downloaded. Failures abort automatic installation so an
    /// unverified archive can never replace the running app.
    static func fetchExpectedChecksum(
        from checksumURL: URL,
        archiveName: String
    ) async throws -> String {
        guard UpdateChecker.isAllowedAssetURL(checksumURL) else {
            throw UpdateInstallError.checksumUnavailable
        }
        var request = URLRequest(
            url: checksumURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 15
        )
        request.setValue(
            "Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")",
            forHTTPHeaderField: "User-Agent"
        )
        let (data, http) = try await HTTPResponseReader.read(
            request,
            session: checksumFetchSession,
            maxBytes: 128 * 1024,
            redirectPolicy: .httpsHosts(UpdateChecker.allowedReleaseHosts)
        )
        guard (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            throw UpdateInstallError.checksumUnavailable
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let fields = rawLine.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2 else { continue }
            let digest = String(fields[0]).lowercased()
            guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { continue }
            var fileName = String(fields[1])
            if fileName.hasPrefix("*") { fileName.removeFirst() }
            guard fileName == archiveName || (fileName as NSString).lastPathComponent == archiveName else {
                continue
            }
            return digest
        }
        throw UpdateInstallError.checksumUnavailable
    }

    /// Computes the archive SHA256 on disk and compares it with the published
    /// `SHA256SUMS.txt` entry.
    static func verifyChecksum(of zipURL: URL, expectedHex: String) throws {
        let actual = try sha256Hex(of: zipURL).lowercased()
        let expected = expectedHex.lowercased()
        guard actual == expected else {
            throw UpdateInstallError.checksumMismatch(expected: expected, actual: actual)
        }
    }

    /// 在后台线程校验更新包摘要，避免在主线程同步读取最高 512 MB 的安装包。
    static func verifyChecksumInBackground(
        of zipURL: URL,
        expectedHex: String
    ) async throws {
        let task = Task.detached(priority: .utility) {
            try Self.verifyChecksum(of: zipURL, expectedHex: expectedHex)
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if Task.isCancelled { throw CancellationError() }
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Resolves the update verification mode for the running build.
    ///
    /// Signed/stable builds remain fail-closed: a missing injected Team ID or a
    /// mismatch with the running app's signature rejects the update. Ad-hoc
    /// prerelease builds (no injected Team ID and no signature Team ID) use the
    /// restricted signature + bundle identifier check in `UpdateSignatureValidator`.
    /// Only Debug builds support the explicit `KNOT_ALLOW_UNSIGNED_UPDATE=1`
    /// local simulation switch.
    private static func expectedVerificationMode() throws -> UpdateVerificationMode? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["KNOT_ALLOW_UNSIGNED_UPDATE"] == "1" {
            return nil
        }
        #endif
        let injected = Bundle.main.object(forInfoDictionaryKey: "KnotTeamIdentifier") as? String
        let current = UpdateSignatureValidator.currentAppTeamIdentifier()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        do {
            return try UpdateSignatureValidator.resolveVerificationMode(
                injected: injected,
                current: current,
                currentVersion: version
            )
        } catch let error as UpdateSignatureValidationError {
            throw UpdateInstallError.invalidSignature(Self.signatureErrorMessage(error))
        } catch {
            throw UpdateInstallError.invalidSignature(error.localizedDescription)
        }
    }

    private static func signatureErrorMessage(_ error: UpdateSignatureValidationError) -> String {
        switch error {
        case .missingTeamIdentifier:
            return L10n.t("缺少构建时注入的 Team ID（KnotTeamIdentifier），无法验证更新包签名。")
        case .invalidTeamIdentifier(let value):
            return L10n.tFormat("Team ID 格式无效：%@", value)
        case .currentTeamMismatch(let current, let expected):
            return L10n.tFormat("当前应用签名 Team ID（%@）与 KnotTeamIdentifier（%@）不一致。", current, expected)
        case .requirementCreateFailed(let status):
            return L10n.tFormat("无法创建签名校验要求（%d）。", Int(status))
        case .staticCodeCreateFailed(let status):
            return L10n.tFormat("无法读取更新包代码签名（%d）。", Int(status))
        case .staticCodeCheckFailed(let status):
            return L10n.tFormat("更新包代码签名校验未通过（%d）。", Int(status))
        case .signingInfoUnavailable(let status):
            return L10n.tFormat("无法读取更新包签名信息（%d）。", Int(status))
        case .identifierMismatch(let expected, let actual):
            return L10n.tFormat(
                "签名 Identifier 与期望不一致：期望 %@，实际 %@。",
                expected,
                actual ?? L10n.t("缺失")
            )
        case .missingSignatureTeamIdentifier:
            return L10n.t("更新包签名缺少 Team ID。")
        case .teamMismatch(let expected, let actual):
            return L10n.tFormat("签名 Team ID 与期望不一致：期望 %@，实际 %@。", expected, actual)
        }
    }

    static func extractApp(from zipURL: URL, expectedVersion: String) async throws -> URL {
        let fileManager = FileManager.default
        let extractRoot = zipURL.deletingLastPathComponent().appendingPathComponent("extracted", isDirectory: true)
        if fileManager.fileExists(atPath: extractRoot.path) {
            try fileManager.removeItem(at: extractRoot)
        }
        try fileManager.createDirectory(at: extractRoot, withIntermediateDirectories: true)
        try await validateArchiveLimits(at: zipURL)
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
        let validationTask = Task.detached(priority: .utility) {
            try validateApp(at: appURL, expectedVersion: expectedVersion)
        }
        try await withTaskCancellationHandler {
            try await validationTask.value
        } onCancel: {
            validationTask.cancel()
        }
        return appURL
    }

    private static let maxArchiveEntries = 20_000
    private static let maxArchiveUncompressedBytes: Int64 = 1_500_000_000

    /// Rejects zip bombs by reading `zipinfo -l` metadata in a detached
    /// process before extraction. Fails closed when the listing is unavailable
    /// or truncated so a malformed archive cannot be expanded unchecked.
    private static func validateArchiveLimits(at zipURL: URL) async throws {
        let limits = await Task.detached(priority: .utility) { () -> Result<(Int, Int64), Error> in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
            process.arguments = ["-l", zipURL.path]
            var environment = ProcessInfo.processInfo.environment
            environment["LC_ALL"] = "C"
            process.environment = environment
            let stdoutPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return .failure(UpdateInstallError.extractionFailed("无法校验更新包内容。"))
            }
            let handle = stdoutPipe.fileHandleForReading
            var data = Data()
            let outputLimit = 4 * 1024 * 1024
            while data.count < outputLimit {
                guard let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
                data.append(chunk)
            }
            try? handle.close()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                return .failure(UpdateInstallError.extractionFailed("更新包内容无效或文件数量过多，无法校验。"))
            }
            let text = String(decoding: data, as: UTF8.self)
            let pattern = #"([0-9]+) files?, ([0-9]+) bytes uncompressed"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
                  match.numberOfRanges >= 3,
                  let entriesRange = Range(match.range(at: 1), in: text),
                  let bytesRange = Range(match.range(at: 2), in: text),
                  let entries = Int(text[entriesRange]),
                  let bytes = Int64(text[bytesRange]) else {
                return .failure(UpdateInstallError.extractionFailed("无法校验更新包大小。"))
            }
            return .success((entries, bytes))
        }.value
        let metrics = try limits.get()
        guard metrics.0 <= Self.maxArchiveEntries,
              metrics.1 <= Self.maxArchiveUncompressedBytes else {
            throw UpdateInstallError.extractionFailed("更新包解压后内容过大，已中止安装。")
        }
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
        try Task.checkCancellation()
        let expectedBundleID = Bundle.main.bundleIdentifier ?? "com.knot.gitclient"
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID == expectedBundleID else {
            throw UpdateInstallError.invalidBundle
        }
        let actualVersion = plist["CFBundleShortVersionString"] as? String ?? ""
        guard UpdateChecker.normalizedVersion(actualVersion)
            == UpdateChecker.normalizedVersion(expectedVersion) else {
            throw UpdateInstallError.versionMismatch(expected: expectedVersion, actual: actualVersion)
        }
        // Any missing Team ID or signature validation failure is fail-closed:
        // the candidate bundle must never replace the running app.
        guard let mode = try expectedVerificationMode() else { return }
        try Task.checkCancellation()
        do {
            switch mode {
            case .developerID(let expectedTeamID):
                try UpdateSignatureValidator.validateApp(
                    at: appURL,
                    expectedTeamID: expectedTeamID,
                    expectedBundleID: expectedBundleID
                )
            case .adHocPrerelease:
                try UpdateSignatureValidator.validateAdHocPrereleaseApp(
                    at: appURL,
                    expectedBundleID: expectedBundleID
                )
            }
            try Task.checkCancellation()
        } catch let error as UpdateSignatureValidationError {
            throw UpdateInstallError.invalidSignature(Self.signatureErrorMessage(error))
        } catch {
            throw UpdateInstallError.invalidSignature(error.localizedDescription)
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

        ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
        for _ in $(seq 1 200); do
          if ! kill -0 "$APP_PID" 2>/dev/null; then
            break
          fi
          sleep 0.1
        done
        if kill -0 "$APP_PID" 2>/dev/null; then
          exit 1
        fi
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
        rm -rf "$ROOT_DIR" >/dev/null 2>&1 || true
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

    @discardableResult
    private static func runProcess(
        executablePath: String,
        arguments: [String],
        failure: (String) -> Error = { UpdateInstallError.extractionFailed($0) }
    ) async throws -> String {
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
                    guard state.claimLaunch() else {
                        try? writeHandle.close()
                        return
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
        let text = String(decoding: stderrData.prefix(16 * 1024), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0 else {
            throw failure(text)
        }
        return text
    }
}

/// Terminates an update helper process, escalating to SIGKILL if it ignores
/// SIGTERM (for example a stuck `ditto`).
private func terminateUpdateProcess(_ process: Process) {
    guard process.isRunning else { return }
    let pid = process.processIdentifier
    process.terminate()
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
        if process.isRunning, pid > 0 {
            kill(pid, SIGKILL)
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

    /// Checks immediately before `process.run()` that cancellation has not
    /// already completed the continuation. Any cancellation arriving after
    /// this check is handled by `setProcess` terminating the newly started
    /// process.
    func claimLaunch() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled && !finished
    }

    func setProcess(_ process: Process) {
        lock.lock()
        let shouldTerminate = cancelled || finished
        if shouldTerminate {
            self.process = nil
        } else {
            self.process = process
        }
        lock.unlock()
        if shouldTerminate {
            terminateUpdateProcess(process)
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
        if let process { terminateUpdateProcess(process) }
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
        if case .failure = result, let process {
            terminateUpdateProcess(process)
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
    static let maxDownloadBytes: Int64 = 512 * 1024 * 1024
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var destination: URL?
    private var onProgress: (@Sendable (UpdateDownloadProgress) -> Void)?
    private var expectedSize: Int64?
    private var lastReportedFraction: Double = -1
    private var lastReportedBytes: Int64 = -1
    private var cancelled = false

    func download(
        from url: URL,
        to destination: URL,
        expectedSize: Int64? = nil,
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
                self.expectedSize = expectedSize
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
        if totalBytesWritten > Self.maxDownloadBytes {
            self.finish(.failure(UpdateInstallError.downloadTooLarge(Int(Self.maxDownloadBytes))))
            return
        }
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
        let expectedSize = self.expectedSize
        self.lock.unlock()
        guard let destination else {
            self.finish(.failure(UpdateInstallError.downloadIncomplete))
            return
        }
        let actualSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?
            .int64Value ?? -1
        if actualSize > Self.maxDownloadBytes {
            self.finish(.failure(UpdateInstallError.downloadTooLarge(Int(Self.maxDownloadBytes))))
            return
        }
        if let expectedSize, expectedSize > 0, actualSize != expectedSize {
            self.finish(.failure(UpdateInstallError.downloadSizeMismatch(
                expected: Int(expectedSize),
                actual: Int(max(actualSize, 0))
            )))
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
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let target = request.url, UpdateChecker.isAllowedAssetURL(target) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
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
