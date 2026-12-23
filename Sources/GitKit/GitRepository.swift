import Foundation

/// A handle to a repository on disk. All git access goes through `GitExecutor`.
public final class GitRepository: @unchecked Sendable {
    /// Root count above which revision arguments are passed via `--stdin`.
    static let stdinRootThreshold = 256
    public let rootURL: URL
    public let gitDirectoryURL: URL
    /// Shared Git directory (`git rev-parse --git-common-dir`). For a main
    /// worktree this equals `gitDirectoryURL`; linked worktrees point at the
    /// main repository's `.git` directory so refs/objects are shared.
    public let commonGitDirectoryURL: URL
    /// True when this handle was opened from a linked worktree rather than the
    /// main working tree or a bare repository.
    public let isLinkedWorktree: Bool
    public let executor: GitExecutor
    public let isBare: Bool
    /// Bounded per-repository detail cache; cleared when the repository handle
    /// is replaced (repository/session close).
    let detailCache = CommitDetailCache()
    let graphCache = CommitGraphCache()

    public init(
        executor: GitExecutor,
        rootURL: URL,
        gitDirectoryURL: URL,
        commonGitDirectoryURL: URL? = nil,
        isLinkedWorktree: Bool? = nil,
        isBare: Bool = false
    ) {
        self.executor = executor
        self.rootURL = rootURL
        self.gitDirectoryURL = gitDirectoryURL
        let common = (commonGitDirectoryURL ?? gitDirectoryURL).standardizedFileURL
        self.commonGitDirectoryURL = common
        self.isLinkedWorktree = isLinkedWorktree
            ?? (common.path != gitDirectoryURL.standardizedFileURL.path)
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
            // Resolve git paths from the repository root rather than the
            // user-supplied directory. In a subdirectory `--git-dir` can be
            // reported relative to that subdirectory (e.g. `../.git`), which
            // would otherwise be resolved against `root` incorrectly.
            let gitDir = try await GitRepository.resolveGitDirectory(
                executor: resolvedExecutor,
                root: root
            )
            let commonDir = try await GitRepository.resolveCommonGitDirectory(
                executor: resolvedExecutor,
                root: root,
                fallback: gitDir
            )
            return GitRepository(
                executor: resolvedExecutor,
                rootURL: root,
                gitDirectoryURL: gitDir,
                commonGitDirectoryURL: commonDir,
                isBare: false
            )
        } catch {
            // Bare repositories have no work tree; fall back to the git directory itself.
            if let gitDirPath = try? await resolvedExecutor.output(["rev-parse", "--absolute-git-dir"], in: directory) {
                let gitDir = URL(fileURLWithPath: gitDirPath).standardizedFileURL
                let bare = (try? await resolvedExecutor.output(["rev-parse", "--is-bare-repository"], in: directory)) == "true"
                return GitRepository(
                    executor: resolvedExecutor,
                    rootURL: gitDir,
                    gitDirectoryURL: gitDir,
                    commonGitDirectoryURL: gitDir,
                    isLinkedWorktree: false,
                    isBare: bare
                )
            }

            // Only a genuine "not a repository" response becomes
            // `.notARepository`. Timeouts, cancellation, permission failures and
            // a missing git binary must keep their own meaning so the UI does
            // not tell the user to pick another folder.
            if case .commandFailed(_, _, let message) = error as? GitError,
               message.localizedCaseInsensitiveContains("not a git repository") {
                throw GitError.notARepository(path: directory.path)
            }
            throw error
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
        let destinationExisted = FileManager.default.fileExists(atPath: destination.path)
        if destinationExisted {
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

        let options = GitRunOptions(
            timeout: 3_600,
            onStandardErrorLine: { line in
                progress?(line)
            },
            credential: await GitCredentialRegistry.shared.credential(for: remote)
        )
        do {
            let result = try await resolvedExecutor.run(
                ["clone", "--progress", "--", remote, destination.path],
                in: parent,
                options: options
            )
            guard result.exitCode == 0 else {
                throw GitError.commandFailed(arguments: ["clone", "--", remote, destination.path], exitCode: result.exitCode, message: result.stderrString)
            }
            return try await GitRepository.open(at: destination, executor: resolvedExecutor)
        } catch {
            // A canceled/failed clone otherwise leaves a half-populated folder
            // that blocks the next attempt ("destination already exists").
            // Only remove a folder this call created; an empty folder chosen by
            // the user is left in place.
            if !destinationExisted {
                try? FileManager.default.removeItem(at: destination)
            }
            throw error
        }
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
        // Resolve symlinks before the containment check: `standardizedFileURL`
        // only removes `..` lexically, so `repo/link -> /etc` would otherwise
        // pass while reads/writes land outside the repository.
        let root = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL.path
        let isContained = root == "/"
            ? resolved.hasPrefix("/")
            : (resolved == root || resolved.hasPrefix(root + "/"))
        guard isContained else {
            throw GitError.invalidOutput(command: "path", detail: "路径越出仓库根目录：\(path)")
        }
        return candidate.standardizedFileURL
    }

    private static func absoluteURL(forGitPath path: String, relativeTo root: URL) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        return root.appendingPathComponent(path).standardizedFileURL
    }

    /// Resolves the current worktree's git dir. Prefer Git's absolute output
    /// and fall back to running inside `root` so relative output is anchored
    /// correctly.
    private static func resolveGitDirectory(
        executor: GitExecutor,
        root: URL
    ) async throws -> URL {
        if let absolute = try? await executor.output(
            ["rev-parse", "--path-format=absolute", "--git-dir"],
            in: root
        ), !absolute.isEmpty {
            return URL(fileURLWithPath: absolute).standardizedFileURL
        }
        let raw = try await executor.output(["rev-parse", "--git-dir"], in: root)
        return absoluteURL(forGitPath: raw, relativeTo: root)
    }

    /// Resolves the shared git dir. Always run at `root` (never the original
    /// subdirectory), because Git may print a path relative to the cwd such as
    /// `../.git`; resolving that against the repository root would be wrong.
    private static func resolveCommonGitDirectory(
        executor: GitExecutor,
        root: URL,
        fallback: URL
    ) async throws -> URL {
        if let absolute = try? await executor.output(
            ["rev-parse", "--path-format=absolute", "--git-common-dir"],
            in: root
        ), !absolute.isEmpty {
            return URL(fileURLWithPath: absolute).standardizedFileURL
        }
        if let raw = try? await executor.output(["rev-parse", "--git-common-dir"], in: root),
           !raw.isEmpty {
            return absoluteURL(forGitPath: raw, relativeTo: root)
        }
        return fallback
    }
}
