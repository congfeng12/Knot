import Foundation

/// A handle to a repository on disk. All git access goes through `GitExecutor`.
public final class GitRepository: @unchecked Sendable {
    public let rootURL: URL
    public let gitDirectoryURL: URL
    public let executor: GitExecutor
    public let isBare: Bool

    public init(executor: GitExecutor, rootURL: URL, gitDirectoryURL: URL, isBare: Bool = false) {
        self.executor = executor
        self.rootURL = rootURL
        self.gitDirectoryURL = gitDirectoryURL
        self.isBare = isBare
    }

    public var displayName: String {
        rootURL.lastPathComponent.isEmpty ? rootURL.path : rootURL.lastPathComponent
    }

    /// Resolves a usable git executor or throws `.executableNotFound`.
    public static func locateExecutor() async throws -> GitExecutor {
        if let found = await GitExecutableLocator.locateWorking() {
            return found.executor
        }
        throw GitError.executableNotFound(searched: GitExecutableLocator.candidates().map(\.path))
    }

    /// Opens an existing repository. `url` may be the repository root or any directory inside it.
    public static func open(at url: URL, executor: GitExecutor? = nil) async throws -> GitRepository {
        let resolvedExecutor: GitExecutor
        if let executor {
            resolvedExecutor = executor
        } else {
            resolvedExecutor = try await GitRepository.locateExecutor()
        }
        let directory = url.standardizedFileURL

        do {
            let topLevel = try await resolvedExecutor.output(["rev-parse", "--show-toplevel"], in: directory)
            let root = URL(fileURLWithPath: topLevel).standardizedFileURL
            let gitDirRaw = try await resolvedExecutor.output(["rev-parse", "--git-dir"], in: directory)
            let gitDir = GitRepository.absoluteURL(forGitPath: gitDirRaw, relativeTo: root)
            return GitRepository(executor: resolvedExecutor, rootURL: root, gitDirectoryURL: gitDir, isBare: false)
        } catch {
            // Bare repositories have no work tree; fall back to the git directory itself.
            if let gitDirPath = try? await resolvedExecutor.output(["rev-parse", "--absolute-git-dir"], in: directory) {
                let gitDir = URL(fileURLWithPath: gitDirPath).standardizedFileURL
                let bare = (try? await resolvedExecutor.output(["rev-parse", "--is-bare-repository"], in: directory)) == "true"
                return GitRepository(executor: resolvedExecutor, rootURL: gitDir, gitDirectoryURL: gitDir, isBare: bare)
            }
            throw GitError.notARepository(path: directory.path)
        }
    }

    /// Creates a new repository at `url` (directory is created when missing).
    public static func initialize(at url: URL, executor: GitExecutor? = nil) async throws -> GitRepository {
        let resolvedExecutor: GitExecutor
        if let executor {
            resolvedExecutor = executor
        } else {
            resolvedExecutor = try await GitRepository.locateExecutor()
        }
        let directory = url.standardizedFileURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await resolvedExecutor.runChecked(["init", "-b", "main"], in: directory)
        return try await GitRepository.open(at: directory, executor: resolvedExecutor)
    }

    /// Clones `remote` into `destination`. Progress lines are forwarded on a best-effort basis.
    public static func clone(
        from remote: String,
        to destination: URL,
        executor: GitExecutor? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> GitRepository {
        let resolvedExecutor: GitExecutor
        if let executor {
            resolvedExecutor = executor
        } else {
            resolvedExecutor = try await GitRepository.locateExecutor()
        }
        let remote = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remote.isEmpty else {
            throw GitError.invalidOutput(command: "clone", detail: "远程仓库地址为空")
        }
        let destination = destination.standardizedFileURL
        guard !destination.path.isEmpty, destination.path != "/" else {
            throw GitError.invalidOutput(command: "clone", detail: "目标目录为空或为根目录")
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
            guard contents.isEmpty else {
                throw GitError.invalidOutput(
                    command: "clone",
                    detail: "目标目录已存在且不为空：\(destination.path)"
                )
            }
        }
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let options = GitRunOptions(timeout: 3_600, onStandardErrorLine: { line in
            progress?(line)
        })
        let result = try await resolvedExecutor.run(
            ["clone", "--progress", "--", remote, destination.path],
            in: parent,
            options: options
        )
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(arguments: ["clone", "--", remote, destination.path], exitCode: result.exitCode, message: result.stderrString)
        }
        return try await GitRepository.open(at: destination, executor: resolvedExecutor)
    }

    // MARK: - Command helpers

    @discardableResult
    public func run(_ arguments: [String], options: GitRunOptions = GitRunOptions()) async throws -> GitProcessResult {
        try await executor.run(arguments, in: rootURL, options: options)
    }

    @discardableResult
    public func runChecked(_ arguments: [String], options: GitRunOptions = GitRunOptions()) async throws -> GitProcessResult {
        let result = try await run(arguments, options: options)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(arguments: arguments, exitCode: result.exitCode, message: result.stderrString)
        }
        return result
    }

    public func output(_ arguments: [String], options: GitRunOptions = GitRunOptions()) async throws -> String {
        let result = try await runChecked(arguments, options: options)
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Path helpers

    /// Filesystem URL for a path reported by git (which may be relative to
    /// root or absolute). Paths escaping the repository are rejected so a
    /// malicious or corrupt `git status` output cannot delete outside it.
    public func fileURL(forRelativePath path: String) throws -> URL {
        guard !path.isEmpty, path != ".", path != ".." else {
            throw GitError.invalidOutput(command: "path", detail: "非法仓库路径：\(path)")
        }
        let candidate = path.hasPrefix("/")
            ? URL(fileURLWithPath: path)
            : rootURL.appendingPathComponent(path)
        let root = rootURL.standardizedFileURL.path
        let resolved = candidate.standardizedFileURL.path
        guard resolved == root || resolved.hasPrefix(root + "/") else {
            throw GitError.invalidOutput(command: "path", detail: "路径越出仓库根目录：\(path)")
        }
        return candidate.standardizedFileURL
    }

    private static func absoluteURL(forGitPath path: String, relativeTo root: URL) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        return root.appendingPathComponent(path).standardizedFileURL
    }
}
