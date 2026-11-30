import Foundation
import GitKit

/// Creates throwaway git repositories for self tests.
public struct GitFixture {
    public let url: URL
    public let executor: GitExecutor

    public static func make() async throws -> GitFixture {
        let executor = try await GitRepository.locateExecutor()
        // Container lives directly under the system temp dir; the repository is
        // nested inside it so cleanup never removes the shared temp directory.
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-fixture-\(UUID().uuidString)", isDirectory: true)
        let repositoryURL = container.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let result = try await executor.run(
            ["init", "-b", "main", repositoryURL.path],
            in: container
        )
        guard result.exitCode == 0 else {
            try? FileManager.default.removeItem(at: container)
            throw GitError.commandFailed(arguments: ["init"], exitCode: result.exitCode, message: result.stderrString)
        }
        let fixture = GitFixture(url: repositoryURL, executor: executor)
        try await fixture.configure()
        return fixture
    }

    private func configure() async throws {
        for pair in [
            ("user.name", "Knot Tests"),
            ("user.email", "tests@knot.local"),
            ("commit.gpgsign", "false"),
            ("tag.gpgsign", "false"),
            ("core.autocrlf", "false"),
            ("init.defaultBranch", "main"),
        ] {
            _ = try await git(["config", pair.0, pair.1])
        }
    }

    @discardableResult
    public func git(_ arguments: [String], stdin: Data? = nil) async throws -> GitProcessResult {
        try await executor.run(arguments, in: url, options: GitRunOptions(standardInput: stdin))
    }

    @discardableResult
    public func gitChecked(_ arguments: [String], stdin: Data? = nil) async throws -> GitProcessResult {
        let result = try await git(arguments, stdin: stdin)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(arguments: arguments, exitCode: result.exitCode, message: result.stderrString)
        }
        return result
    }

    public func write(_ path: String, _ contents: String) throws {
        let fileURL = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    public func read(_ path: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
    }

    public func delete(_ path: String) throws {
        try FileManager.default.removeItem(at: url.appendingPathComponent(path))
    }

    /// Stages every change and commits it as the configured test author.
    public func commitAll(_ message: String) async throws {
        try await gitChecked(["add", "-A"])
        let result = try await git(["commit", "-m", message])
        if result.exitCode != 0 {
            // "nothing to commit" is not a failure for fixture setup.
            let stderr = result.stderrString + result.stdoutString
            if !stderr.contains("nothing to commit") {
                throw GitError.commandFailed(arguments: ["commit", "-m", message], exitCode: result.exitCode, message: stderr)
            }
        }
    }

    public func repository() async throws -> GitRepository {
        try await GitRepository.open(at: url, executor: executor)
    }

    /// Removes the repository and its dedicated container directory.
    /// Never removes the shared system temporary directory.
    public func destroy() {
        let container = url.deletingLastPathComponent()
        if container.lastPathComponent.hasPrefix("knot-fixture-") {
            try? FileManager.default.removeItem(at: container)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
