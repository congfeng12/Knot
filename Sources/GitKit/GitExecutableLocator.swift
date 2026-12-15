import Foundation
import os

/// Locates the user's git installation and reports its version.
public enum GitExecutableLocator {
    private static let logger = Logger(subsystem: "com.knot.gitclient", category: "git-locator")

    public static let trackedLocations = [
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
        "/usr/bin/git",
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    ]

    /// Returns candidate executables in priority order.
    public static func candidates(environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        var urls: [URL] = []
        if let custom = environment["GIT_EXECUTABLE"], !custom.isEmpty {
            urls.append(URL(fileURLWithPath: custom))
        }
        urls.append(contentsOf: trackedLocations.map { URL(fileURLWithPath: $0) })
        if let path = environment["PATH"], !path.isEmpty {
            urls.append(contentsOf: path.split(separator: ":").map {
                URL(fileURLWithPath: String($0)).appendingPathComponent("git")
            })
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// First executable that exists on disk.
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let manager = FileManager.default
        for url in candidates(environment: environment) where manager.isExecutableFile(atPath: url.path) {
            return url
        }
        return nil
    }

    /// Locates git and verifies it can actually run (Command Line Tools installed).
    public static func locateWorking(environment: [String: String] = ProcessInfo.processInfo.environment) async -> (executor: GitExecutor, version: GitVersion)? {
        #if DEBUG
        // Testing hook: lets the UI review the "git is missing" state on a
        // machine that does have git installed.
        if environment["KNOT_SIMULATE_NO_GIT"] == "1" {
            record("simulated missing git")
            return nil
        }
        #endif
        for url in candidates(environment: environment) where FileManager.default.isExecutableFile(atPath: url.path) {
            let executor = GitExecutor(executableURL: url)
            switch await probe(using: executor) {
            case .success(let version):
                record("git at \(url.path) works: \(version.raw)")
                return (executor, version)
            case .failure(let reason):
                record("git at \(url.path) rejected: \(reason)")
            }
        }
        record("no working git found")
        return nil
    }

    /// Outcome of a `git --version` probe.
    enum ProbeResult {
        case success(GitVersion)
        case failure(String)
    }

    static func probe(using executor: GitExecutor) async -> ProbeResult {
        do {
            let result = try await executor.run(
                ["--version"],
                in: URL(fileURLWithPath: NSTemporaryDirectory()),
                // Spawning the xcrun shim can be slow right after login or while
                // the machine is busy; a slow first launch must not be reported
                // as "git is missing".
                options: GitRunOptions(timeout: 20)
            )
            guard result.exitCode == 0 else {
                let detail = result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure("exit \(result.exitCode)\(detail.isEmpty ? "" : ": \(detail)")")
            }
            guard let version = GitVersion(parsing: result.stdoutString) else {
                return .failure("unparsable output: \(result.stdoutString.debugDescription)")
            }
            return .success(version)
        } catch {
            return .failure("launch failed: \(error.localizedDescription)")
        }
    }

    /// Parses `git --version`; returns nil when the tool is unusable.
    public static func version(using executor: GitExecutor) async -> GitVersion? {
        if case .success(let version) = await probe(using: executor) { return version }
        return nil
    }

    private static func record(_ message: String) {
        logger.info("\(message, privacy: .public)")
        #if DEBUG
        guard let logPath = ProcessInfo.processInfo.environment["KNOT_GIT_LOG"], !logPath.isEmpty else { return }
        #else
        return
        #endif
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(message)\n"
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(toFile: logPath, atomically: true, encoding: .utf8)
        }
    }
}

/// Parsed `git --version` output.
public struct GitVersion: Sendable, Hashable, CustomStringConvertible {
    /// Major component, e.g. `2` in `git version 2.54.0`.
    public let major: Int
    /// Minor component, e.g. `54`.
    public let minor: Int
    /// Patch component, `0` when the vendor omits it.
    public let patch: Int
    /// Complete original line, retained for diagnostics and About.
    public let raw: String

    public init(major: Int, minor: Int, patch: Int, raw: String) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.raw = raw
    }

    public init?(parsing text: String) {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let versionRange = raw.range(of: "git version ") else { return nil }
        let remainder = raw[versionRange.upperBound...]
        let token = remainder.split(separator: " ").first.map(String.init) ?? String(remainder)
        let components = token.split(separator: ".").map(String.init)
        guard components.count >= 2, let major = Int(components[0]), let minor = Int(components[1]) else {
            return nil
        }
        let patch = components.count > 2 ? (Int(components[2]) ?? 0) : 0
        self.init(major: major, minor: minor, patch: patch, raw: raw)
    }

    public var description: String { raw }
}