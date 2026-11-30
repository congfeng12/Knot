import Foundation

/// Locates the user's git installation and reports its version.
public enum GitExecutableLocator {
    public static let trackedLocations = [
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
        "/usr/bin/git",
    ]

    /// Returns candidate executables in priority order.
    public static func candidates(environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        var urls: [URL] = []
        if let custom = environment["GIT_EXECUTABLE"], !custom.isEmpty {
            urls.append(URL(fileURLWithPath: custom))
        }
        urls.append(contentsOf: trackedLocations.map { URL(fileURLWithPath: $0) })
        return urls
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
        for url in candidates(environment: environment) where FileManager.default.isExecutableFile(atPath: url.path) {
            let executor = GitExecutor(executableURL: url)
            if let version = await version(using: executor) {
                return (executor, version)
            }
        }
        return nil
    }

    /// Parses `git --version`; returns nil when the tool is unusable.
    public static func version(using executor: GitExecutor) async -> GitVersion? {
        do {
            let result = try await executor.run(["--version"], in: URL(fileURLWithPath: NSTemporaryDirectory()), options: GitRunOptions(timeout: 10))
            guard result.exitCode == 0 else { return nil }
            return GitVersion(parsing: result.stdoutString)
        } catch {
            return nil
        }
    }
}

/// Parsed `git --version` output.
public struct GitVersion: Sendable, Hashable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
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
