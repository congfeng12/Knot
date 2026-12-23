import Darwin
import Foundation

/// Policy applied when a command exceeds its output limit.
public enum OutputLimitPolicy: Sendable {
    /// Fail with an explicit output-limit error (default for parsers).
    case fail
    /// Keep a prefix and set `truncated` on the result (display-only commands).
    case truncate
}

/// Options for a single git invocation.
public struct GitRunOptions: Sendable {
    /// Data written to the child's stdin (e.g. a commit message via `-F -`).
    public var standardInput: Data?
    /// Extra environment variables merged on top of the executor defaults.
    public var environment: [String: String]
    /// Optional timeout; the process receives SIGTERM and the call throws `.timedOut`.
    public var timeout: TimeInterval?
    /// Optional line callback for stderr (progress/status output).
    public var onStandardErrorLine: (@Sendable (String) -> Void)?
    /// Optional stdout byte limit; nil uses `PipeReader.maxBytes`.
    public var maxOutputBytes: Int?
    /// How to handle stdout exceeding `maxOutputBytes`.
    public var outputLimitPolicy: OutputLimitPolicy
    /// 可选的 HTTPS 认证凭据；提供时通过临时 `GIT_ASKPASS` 提供给 Git。
    public var credential: GitHTTPCredential?

    public init(
        standardInput: Data? = nil,
        environment: [String: String] = [:],
        timeout: TimeInterval? = nil,
        onStandardErrorLine: (@Sendable (String) -> Void)? = nil,
        maxOutputBytes: Int? = nil,
        outputLimitPolicy: OutputLimitPolicy = .fail,
        credential: GitHTTPCredential? = nil
    ) {
        self.standardInput = standardInput
        self.environment = environment
        self.timeout = timeout
        self.onStandardErrorLine = onStandardErrorLine
        self.maxOutputBytes = maxOutputBytes
        self.outputLimitPolicy = outputLimitPolicy
        self.credential = credential
    }
}

/// Result of a git invocation. Non-zero exit codes are not thrown automatically.
public struct GitProcessResult: Sendable {
    public let arguments: [String]
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    /// True when stdout was truncated under `.truncate`.
    public let truncated: Bool

    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrString: String { String(decoding: stderr, as: UTF8.self) }
    public var isSuccess: Bool { exitCode == 0 }

    /// Both streams combined for user-facing failure messages. Some Git
    /// commands (notably `git merge`) write their conflict summary to stdout
    /// and leave stderr empty, so stderr alone loses the actual reason.
    public var diagnosticText: String {
        let err = stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
        let out = stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (err.isEmpty, out.isEmpty) {
        case (true, true): return ""
        case (true, false): return out
        case (false, true): return err
        case (false, false): return err + "\n" + out
        }
    }

    public init(
        arguments: [String],
        exitCode: Int32,
        stdout: Data,
        stderr: Data,
        truncated: Bool = false
    ) {
        self.arguments = arguments
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.truncated = truncated
    }
}

/// Runs the system `git` binary as a child process.
///
/// The executor is deliberately stateless: every call spawns a fresh process so a
/// crash or cancellation can never leave a half-written in-process repository state.
public final class GitExecutor: @unchecked Sendable {
    public let executableURL: URL
    public let baseEnvironment: [String: String]

    public init(executableURL: URL, baseEnvironment: [String: String] = [:]) {
        self.executableURL = executableURL
        self.baseEnvironment = baseEnvironment
    }

    public static func defaultEnvironment(executableURL: URL) -> [String: String] {
        var env: [String: String] = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "TMPDIR": NSTemporaryDirectory(),
            "LC_ALL": "C",
            "LANG": "C",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_OPTIONAL_LOCKS": "0",
            "GIT_PAGER": "cat",
            "GIT_MERGE_AUTOEDIT": "no",
            "TERM": "dumb",
        ]
        // Inherit only the network/credential variables a normal `git` run
        // needs. Do not pass GIT_DIR/GIT_WORK_TREE/GIT_INDEX_FILE: they could
        // silently point every command at the wrong repository.
        let inheritedKeys = [
            "SSH_AUTH_SOCK",
            "TMPDIR",
            "HTTP_PROXY",
            "HTTPS_PROXY",
            "NO_PROXY",
            "ALL_PROXY",
            "http_proxy",
            "https_proxy",
            "no_proxy",
            "all_proxy",
            "GIT_SSH_COMMAND",
            "GIT_CONFIG_GLOBAL",
            "GIT_CONFIG_SYSTEM",
            "SSL_CERT_FILE",
            "SSL_CERT_DIR",
            "GIT_SSL_CAINFO",
        ]
        let processEnv = ProcessInfo.processInfo.environment
        for key in inheritedKeys {
            if let value = processEnv[key], !value.isEmpty {
                env[key] = value
            }
        }
        return env
    }

    /// Runs git and returns stdout/stderr/exit code without throwing on non-zero exit.
    public func run(
        _ arguments: [String],
        in directory: URL,
        options: GitRunOptions = GitRunOptions()
    ) async throws -> GitProcessResult {
        var environment = GitExecutor.defaultEnvironment(executableURL: executableURL)
        for (key, value) in baseEnvironment { environment[key] = value }
        for (key, value) in options.environment { environment[key] = value }

        let askPass: GitAskPassEnvironment?
        if let credential = options.credential {
            let prepared = try GitAskPassEnvironment.make(for: credential)
            for (key, value) in prepared.environment {
                environment[key] = value
            }
            askPass = prepared
        } else {
            askPass = nil
        }
        defer { askPass?.cleanup() }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // A hung git process (network mount, credential helper) should not
        // leave the UI waiting forever. Long operations pass a larger timeout.
        let effectiveTimeout = options.timeout ?? 300
        let startedAt = Date()
        let loggedCommand = Self.loggedCommand(arguments)
        GitLog.record("start git \(loggedCommand) in \(directory.path)")
        let state = ProcessState()
        let group = DispatchGroup()
        let termination = TerminationStatus()
        group.enter()
        let onOutputLimitExceeded: @Sendable () -> Void = { [state] in
            state.markOutputLimitTruncated()
            if let process = state.process, process.isRunning {
                state.markOutputLimitTerminated()
                Self.terminateTree(process)
            }
        }
        let stdoutReader = PipeReader(
            handle: stdoutPipe.fileHandleForReading,
            group: group,
            maxBytes: options.maxOutputBytes ?? PipeReader.maxBytes,
            policy: options.outputLimitPolicy,
            onLimitExceeded: onOutputLimitExceeded
        )
        let stderrReader = PipeReader(
            handle: stderrPipe.fileHandleForReading,
            group: group,
            onLine: options.onStandardErrorLine,
            onLimitExceeded: onOutputLimitExceeded
        )

        let completeProcess: @Sendable () -> Void = {
            let stdout = stdoutReader.collectedData
            let stderr = stderrReader.collectedData
            if state.isFinished { return }
            let stdoutTruncated = stdoutReader.truncated
            let stderrTruncated = stderrReader.truncated
            // A display command intentionally stopped after reaching its
            // truncate limit is still a successful partial result; its
            // process exit status will be the termination signal.
            let exitCode: Int32
            if stdoutTruncated, options.outputLimitPolicy == .truncate,
               state.outputLimitTerminated, !state.cancelled, !state.timedOut {
                exitCode = 0
            } else {
                exitCode = termination.value ?? -1
            }
            let elapsedMS = Int(Date().timeIntervalSince(startedAt) * 1000)
            let outputLimitFailure = stderrTruncated
                || (stdoutTruncated && options.outputLimitPolicy == .fail)
            let outcome: String
            if state.cancelled, exitCode != 0 {
                outcome = "cancelled"
            } else if state.timedOut, exitCode != 0 {
                outcome = "timeout"
            } else if outputLimitFailure {
                outcome = "output-truncated"
            } else if stdoutTruncated {
                outcome = "output-truncated(partial)"
            } else {
                outcome = "exit=\(exitCode)"
            }
            GitLog.record("finish git \(loggedCommand) \(outcome) \(elapsedMS)ms")
            if exitCode != 0, !stderr.isEmpty {
                GitLog.record("git stderr \(loggedCommand): \(Self.stderrSummary(stderr))")
            }
            // A process that already exited successfully must not be
            // reported as cancelled/timed out just because the signal
            // arrived in the narrow window before pipes reached EOF.
            if state.cancelled, exitCode != 0 {
                state.finishWithFailure(GitError.cancelled(arguments: arguments))
            } else if state.timedOut, exitCode != 0 {
                state.finishWithFailure(GitError.timedOut(arguments: arguments, seconds: effectiveTimeout))
            } else if outputLimitFailure {
                let limit = options.maxOutputBytes ?? PipeReader.maxBytes
                state.finishWithFailure(GitError.invalidOutput(
                    command: arguments.first ?? "git",
                    detail: "输出超过 \(limit / (1024 * 1024)) MB（\(limit) 字节）上限，已中止"
                ))
            } else {
                let result = GitProcessResult(
                    arguments: arguments,
                    exitCode: exitCode,
                    stdout: stdout,
                    stderr: stderr,
                    truncated: stdoutTruncated
                )
                state.finish(with: result)
            }
        }
        let completionRelay = CompletionRelay()
        completionRelay.set(completeProcess)
        process.terminationHandler = { finished in
            state.markExited(finished.terminationStatus)
            termination.set(finished.terminationStatus)
            group.leave()
            // If a descendant process escaped the process group and still
            // holds stdout/stderr open, readers never see EOF. Give them a
            // short grace period, then force-close the read ends and complete
            // with what was collected instead of hanging forever.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                guard !state.isFinished else { return }
                try? stdoutPipe.fileHandleForReading.close()
                try? stderrPipe.fileHandleForReading.close()
                completionRelay.runOnce()
            }
        }

        // stdin must be configured before the task is launched; Process forbids
        // replacing standardInput afterwards (raises NSInvalidArgumentException).
        let stdinPipe: Pipe?
        if let input = options.standardInput, !input.isEmpty {
            let pipe = Pipe()
            process.standardInput = pipe
            stdinPipe = pipe
        } else {
            process.standardInput = FileHandle.nullDevice
            stdinPipe = nil
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<GitProcessResult, Error>) in
                state.setContinuation(continuation)
                do {
                    try process.run()
                } catch {
                    if let stdinPipe {
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                    group.leave()
                    stdoutReader.cancel()
                    stderrReader.cancel()
                    GitLog.record("git launch failed \(loggedCommand): \(SecretRedactor.redact(error.localizedDescription))")
                    state.finishWithFailure(GitError.io("无法启动 git：\(error.localizedDescription)"))
                    return
                }
                state.setProcess(process)
                // Best-effort process group so ssh/credential helpers are
                // signalled with git instead of outliving a cancelled call.
                // The child may already have exec'd, in which case this fails
                // harmlessly and we fall back to signalling git alone.
                _ = setpgid(process.processIdentifier, process.processIdentifier)
                // Cancellation may have arrived between `run()` starting and
                // `setProcess`; `onCancel` could not see the process then.
                if state.cancelled {
                    Self.terminateTree(process)
                }

                // The parent must drop its copies of the write ends, otherwise the
                // readers never observe EOF after the child exits.
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()

                if let input = options.standardInput, let stdinPipe, !input.isEmpty {
                    let writeHandle = stdinPipe.fileHandleForWriting
                    // A child that exits before reading stdin closes the read end.
                    // Without this, the parent receives SIGPIPE and the whole app
                    // dies (exit 141) before Swift can report the git failure.
                    if fcntl(writeHandle.fileDescriptor, F_SETNOSIGPIPE, 1) != 0 {
                        signal(SIGPIPE, SIG_IGN)
                    }
                    DispatchQueue.global(qos: .utility).async {
                        defer { try? writeHandle.close() }
                        do {
                            try writeHandle.write(contentsOf: input)
                        } catch {
                            // EPIPE is expected when the child exits early (hooks,
                            // invalid revision, cancelled clone). The termination
                            // handler below still reports the real git error.
                        }
                    }
                }

                stdoutReader.start()
                stderrReader.start()

                if effectiveTimeout > 0 {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + effectiveTimeout) { [weak state, weak process] in
                        guard let state, state.beginTimeout(), let process else { return }
                        Self.terminateTree(process)
                    }
                }

                group.notify(queue: .global(qos: .utility)) {
                    completionRelay.runOnce()
                }
            }
        } onCancel: {
            if state.cancel() {
                if let process = state.process, process.isRunning {
                    Self.terminateTree(process)
                }
            }
        }
    }

    /// Compact, redacted command text for the local log. Arguments are quoted so
/// a path with spaces or an empty argument remains readable.
    private static func loggedCommand(_ arguments: [String]) -> String {
        let quoted = arguments.map { argument -> String in
            if argument.isEmpty { return "\"\"" }
            if argument.contains(where: { $0.isWhitespace || $0 == "\"" }) {
                return "\"\(argument.replacingOccurrences(of: "\"", with: "\\\""))\""
            }
            return argument
        }
        return SecretRedactor.redact(quoted.joined(separator: " "))
    }

    /// Git errors can include a remote URL with credentials. Keep the first
    /// 2 KB for diagnosis and redact it before it reaches the file sink.
    private static func stderrSummary(_ data: Data) -> String {
        let text = String(decoding: data.prefix(2_048), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SecretRedactor.redact(text)
    }

    /// SIGTERM first, SIGKILL after two seconds if git ignores it.
    private static func terminateTree(_ process: Process) {
        let pid = process.processIdentifier
        if getpgid(pid) == pid {
            kill(-pid, SIGTERM)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                if process.isRunning {
                    kill(-pid, SIGKILL)
                }
            }
        } else {
            // `setpgid` can fail when the child has already exec'd (common with
            // Process). Snapshot descendants before git exits so ssh/credential
            // helpers are signalled too instead of outliving a cancelled call.
            let descendants = descendantPIDs(of: pid)
            for child in descendants {
                kill(child, SIGTERM)
            }
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                for child in descendants {
                    kill(child, SIGKILL)
                }
                if process.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
    }

    /// Collects the recursive child process tree using libproc before the
    /// parent exits and the OS reparents its children.
    private static func descendantPIDs(of root: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var queue: [pid_t] = [root]
        var seen = Set<pid_t>([root])
        var iterations = 0
        let maxDepthNodes = 512
        while !queue.isEmpty, iterations < maxDepthNodes {
            let parent = queue.removeFirst()
            iterations += 1
            var buffer = [pid_t](repeating: 0, count: 256)
            let count = proc_listchildpids(
                parent,
                &buffer,
                Int32(buffer.count * MemoryLayout<pid_t>.size)
            )
            guard count > 0 else { continue }
            for index in 0..<min(Int(count), buffer.count) {
                let child = buffer[index]
                guard child > 0, seen.insert(child).inserted else { continue }
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }

    /// Runs git and throws `GitError.commandFailed` on a non-zero exit code.
    @discardableResult
    public func runChecked(
        _ arguments: [String],
        in directory: URL,
        options: GitRunOptions = GitRunOptions()
    ) async throws -> GitProcessResult {
        let result = try await run(arguments, in: directory, options: options)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        return result
    }

    /// Convenience helper returning trimmed stdout.
    public func output(
        _ arguments: [String],
        in directory: URL,
        options: GitRunOptions = GitRunOptions()
    ) async throws -> String {
        let result = try await runChecked(arguments, in: directory, options: options)
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Internals

private final class ProcessState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<GitProcessResult, Error>?
    private var storedProcess: Process?
    private var finished = false
    private var timedOutFlag = false
    private var cancelledFlag = false
    private var exited = false
    private var outputLimitTruncatedFlag = false
    private var outputLimitTerminatedFlag = false

    var process: Process? {
        lock.lock(); defer { lock.unlock() }
        return storedProcess
    }

    var isFinished: Bool {
        lock.lock(); defer { lock.unlock() }
        return finished
    }

    var timedOut: Bool {
        lock.lock(); defer { lock.unlock() }
        return timedOutFlag
    }

    var cancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelledFlag
    }

    var outputLimitTruncated: Bool {
        lock.lock(); defer { lock.unlock() }
        return outputLimitTruncatedFlag
    }

    var outputLimitTerminated: Bool {
        lock.lock(); defer { lock.unlock() }
        return outputLimitTerminatedFlag
    }

    func markOutputLimitTruncated() {
        lock.lock()
        outputLimitTruncatedFlag = true
        lock.unlock()
    }

    func markOutputLimitTerminated() {
        lock.lock()
        outputLimitTerminatedFlag = true
        lock.unlock()
    }

    func setProcess(_ process: Process) {
        lock.lock(); storedProcess = process; lock.unlock()
    }

    func setContinuation(_ continuation: CheckedContinuation<GitProcessResult, Error>) {
        lock.lock(); self.continuation = continuation; lock.unlock()
    }

    func markExited(_ status: Int32) {
        lock.lock()
        exited = true
        lock.unlock()
    }

    /// Atomically claims the timeout transition. Returns false when the
    /// process already exited or another terminal transition won.
    func beginTimeout() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, !exited, !cancelledFlag, !timedOutFlag else { return false }
        timedOutFlag = true
        return true
    }

    /// Atomically claims cancellation. Returns false when the process already
    /// exited, so a successful completion is never relabelled as cancelled.
    func cancel() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, !exited, !timedOutFlag, !cancelledFlag else { return false }
        cancelledFlag = true
        return true
    }

    func finish(with result: GitProcessResult) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        self.storedProcess = nil
        lock.unlock()
        continuation?.resume(returning: result)
    }

    func finishWithFailure(_ error: Error) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        self.storedProcess = nil
        lock.unlock()
        continuation?.resume(throwing: error)
    }
}

/// Runs a completion closure at most once (reader EOF or termination fallback).
private final class CompletionRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?

    func set(_ action: @escaping @Sendable () -> Void) {
        lock.lock()
        self.action = action
        lock.unlock()
    }

    func runOnce() {
        lock.lock()
        let action = self.action
        self.action = nil
        lock.unlock()
        action?()
    }
}

/// Drains a pipe on a background queue, optionally emitting complete lines.
private final class PipeReader: @unchecked Sendable {
    /// Hard cap per stream. A pathological `git show`/`log` must not grow the
    /// app's heap without bound; callers receive a clear error instead.
    static let maxBytes = 64 * 1024 * 1024

    private let handle: FileHandle
    private let group: DispatchGroup
    private let onLine: (@Sendable (String) -> Void)?
    private let maxBytes: Int
    private let policy: OutputLimitPolicy
    private let onLimitExceeded: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var buffer = Data()
    private var data = Data()
    private var started = false
    private var truncatedFlag = false
    private var limitNotified = false

    init(
        handle: FileHandle,
        group: DispatchGroup,
        onLine: (@Sendable (String) -> Void)? = nil,
        maxBytes: Int = PipeReader.maxBytes,
        policy: OutputLimitPolicy = .fail,
        onLimitExceeded: (@Sendable () -> Void)? = nil
    ) {
        self.handle = handle
        self.group = group
        self.onLine = onLine
        self.maxBytes = max(1, maxBytes)
        self.policy = policy
        self.onLimitExceeded = onLimitExceeded
    }

    var truncated: Bool {
        lock.lock(); defer { lock.unlock() }
        return truncatedFlag
    }

    var collectedData: Data {
        lock.lock(); defer { lock.unlock() }
        return data
    }

    func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        group.enter()
        lock.unlock()

        DispatchQueue.global(qos: .utility).async { [self] in
            while true {
                guard let chunk = Self.readAvailable(from: handle, maxCount: 64 * 1024),
                      !chunk.isEmpty else { break }
                lock.lock()
                let remaining = maxBytes - data.count
                if remaining <= 0 {
                    truncatedFlag = true
                    let shouldNotify = !limitNotified
                    limitNotified = true
                    lock.unlock()
                    if shouldNotify { onLimitExceeded?() }
                    break
                }
                if chunk.count > remaining {
                    truncatedFlag = true
                    data.append(chunk.prefix(remaining))
                    let shouldNotify = !limitNotified
                    limitNotified = true
                    lock.unlock()
                    if shouldNotify { onLimitExceeded?() }
                    break
                }
                data.append(chunk)
                var lines: [String] = []
                if onLine != nil {
                    buffer.append(chunk)
                    // Git's transfer progress is written with carriage returns
                    // (`\r`) instead of newlines. Treat both as record
                    // separators so a long fetch/push streams percentages
                    // instead of arriving as one giant line at the end.
                    while let separator = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                        let lineData = buffer[buffer.startIndex..<separator]
                        buffer.removeSubrange(buffer.startIndex...separator)
                        let line = String(decoding: lineData, as: UTF8.self)
                        if !line.isEmpty { lines.append(line) }
                    }
                }
                lock.unlock()
                if let onLine {
                    for line in lines { onLine(line) }
                }
            }
            var trailingLine: String?
            lock.lock()
            if truncatedFlag, policy == .truncate {
                if let newline = data.lastIndex(of: 0x0A) {
                    data = Data(data.prefix(through: newline))
                } else {
                    data = Data()
                }
            }
            if onLine != nil, !buffer.isEmpty {
                let line = String(decoding: buffer, as: UTF8.self)
                if !line.isEmpty { trailingLine = line }
                buffer.removeAll()
            }
            lock.unlock()
            if let onLine, let trailingLine { onLine(trailingLine) }
            try? handle.close()
            group.leave()
        }
    }

    /// Reads whatever bytes are currently available from the pipe.
    ///
    /// `FileHandle.read(upToCount:)` waits until the requested byte count or
    /// EOF on pipes in current Foundation builds, which delayed all `--progress`
    /// lines until Git exited. A direct POSIX read returns each chunk as it
    /// arrives so sync and clone progress update live.
    private static func readAvailable(from handle: FileHandle, maxCount: Int) -> Data? {
        let descriptor = handle.fileDescriptor
        guard descriptor >= 0, maxCount > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: maxCount)
        while true {
            let count = bytes.withUnsafeMutableBytes { storage in
                Darwin.read(descriptor, storage.baseAddress, maxCount)
            }
            if count > 0 {
                return Data(bytes[0..<count])
            }
            if count == 0 {
                return nil
            }
            if errno == EINTR {
                continue
            }
            return nil
        }
    }

    /// Called when the process could not be launched; releases the group.
    func cancel() {
        lock.lock()
        let shouldRelease = started
        started = true
        lock.unlock()
        if shouldRelease { group.leave() }
    }
}


/// Thread-safe termination status captured from `Process.terminationHandler`.
private final class TerminationStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?

    func set(_ value: Int32) {
        lock.lock(); status = value; lock.unlock()
    }

    var value: Int32? {
        lock.lock(); defer { lock.unlock() }
        return status
    }
}
