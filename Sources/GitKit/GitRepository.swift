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
        let destination = destination.standardizedFileURL
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let options = GitRunOptions(timeout: nil, onStandardErrorLine: { line in
            progress?(line)
        })
        let result = try await resolvedExecutor.run(
            ["clone", "--progress", remote, destination.path],
            in: parent,
            options: options
        )
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(arguments: ["clone", remote, destination.path], exitCode: result.exitCode, message: result.stderrString)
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

    /// Filesystem URL for a path reported by git (which may be relative to root or absolute).
    public func fileURL(forRelativePath path: String) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return rootURL.appendingPathComponent(path)
    }

    private static func absoluteURL(forGitPath path: String, relativeTo root: URL) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        return root.appendingPathComponent(path).standardizedFileURL
    }
}
