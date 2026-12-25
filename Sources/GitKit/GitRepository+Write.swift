import Foundation

/// Strategies for `git reset`.
public enum ResetMode: String, Sendable, CaseIterable {
    case soft
    case mixed
    case hard

    public var displayName: String {
        switch self {
        case .soft: return "Soft（保留暂存区与工作区）"
        case .mixed: return "Mixed（保留工作区）"
        case .hard: return "Hard（丢弃所有改动）"
        }
    }
}

/// Resolved upstream target for a non-checked-out branch Pull.
public struct PullTarget: Equatable, Sendable {
    public let remote: String
    public let remoteBranch: String
    public let localBranch: String

    public init(remote: String, remoteBranch: String, localBranch: String) {
        self.remote = remote
        self.remoteBranch = remoteBranch
        self.localBranch = localBranch
    }
}

// MARK: - Mutating operations

extension GitRepository {
    // MARK: Path-level staging

    /// Stages whole files, including deletions (`git add -A`).
    public func stage(paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await runChecked(["--literal-pathspecs", "add", "-A", "--"] + paths)
    }

    /// Unstages whole files (`git restore --staged`, falling back to `git reset HEAD`).
    public func unstage(paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        do {
            try await runChecked(["--literal-pathspecs", "restore", "--staged", "--"] + paths)
        } catch {
            // `git restore` needs git ≥ 2.23; older versions only know `git reset`.
            // The fallback also covers an unborn HEAD, where `restore --staged` fails.
            guard Self.shouldFallbackToResetUnstage(error) else { throw error }
            let primaryError = error
            try Task.checkCancellation()
            do {
                try await runChecked(["--literal-pathspecs", "reset", "-q", "HEAD", "--"] + paths)
            } catch {
                throw primaryError
            }
        }
    }

    /// Only fall back to `git reset HEAD` for git versions without `restore`
    /// or an unborn HEAD; cancellation/timeouts and real errors must propagate.
    private static func shouldFallbackToResetUnstage(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let gitError = error as? GitError else { return false }
        switch gitError {
        case .cancelled, .timedOut:
            return false
        case .commandFailed(_, _, let message):
            let lower = message.lowercased()
                .replacingOccurrences(of: "'", with: "")
                .replacingOccurrences(of: "\"", with: "")
            return lower.contains("unknown option")
                || lower.contains("unknown switch")
                || lower.contains("usage:")
                || lower.contains("could not resolve head")
                || lower.contains("not a valid object name")
                || lower.contains("ambiguous argument head")
                || lower.contains("bad revision head")
                || lower.contains("unborn")
        default:
            return false
        }
    }

    /// Paths affected by a discard request, shared by backup and execution so
    /// mixed directories are split exactly like Git sees them.
    public struct DiscardPlan: Sendable {
        public let requestedPaths: [String]
        /// Original paths classified as tracked (passed to `restore --worktree`).
        public let trackedRequestPaths: [String]
        /// Expanded tracked file list under those paths, including missing files.
        public let trackedFiles: [String]
        /// Original untracked file/directory paths removed from disk.
        public let untrackedPaths: [String]
    }

    /// Builds a discard plan without modifying the work tree.
    public func prepareDiscard(paths: [String]) async throws -> DiscardPlan {
        guard !paths.isEmpty else {
            return DiscardPlan(
                requestedPaths: [],
                trackedRequestPaths: [],
                trackedFiles: [],
                untrackedPaths: []
            )
        }
        let listed = try await runChecked(["--literal-pathspecs", "ls-files", "-z", "--"] + paths)
        let trackedSet = Set(
            listed.stdoutString
                .split(separator: "\0", omittingEmptySubsequences: true)
                .map(String.init)
        )
        let sortedTracked = trackedSet.sorted()
        func hasTrackedDescendant(_ path: String) -> Bool {
            let prefix = path.hasSuffix("/") ? path : path + "/"
            var low = 0
            var high = sortedTracked.count
            while low < high {
                let mid = low + (high - low) / 2
                if sortedTracked[mid] < prefix {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            return low < sortedTracked.count && sortedTracked[low].hasPrefix(prefix)
        }
        var trackedRequests: [String] = []
        var untracked: [String] = []
        for path in paths {
            if trackedSet.contains(path) || hasTrackedDescendant(path) {
                trackedRequests.append(path)
            } else {
                untracked.append(path)
            }
        }
        return DiscardPlan(
            requestedPaths: paths,
            trackedRequestPaths: trackedRequests,
            trackedFiles: sortedTracked,
            untrackedPaths: untracked
        )
    }

    /// Executes a prepared discard plan.
    public func executeDiscard(plan: DiscardPlan) async throws {
        if !plan.trackedRequestPaths.isEmpty {
            try await runChecked(
                ["--literal-pathspecs", "restore", "--worktree", "--"] + plan.trackedRequestPaths
            )
        }
        for path in plan.untrackedPaths {
            let url = try safeEntryURL(forRelativePath: path)
            guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else {
                continue
            }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw GitError.io("无法删除未跟踪路径 \(path)：\(error.localizedDescription)")
            }
        }
    }

    /// Discards work-tree changes for whole files.
    ///
    /// Tracked paths are restored from the index (`git restore --worktree`); paths that
    /// are not in the index are untracked and are removed from disk with `FileManager`.
    public func discard(paths: [String]) async throws {
        let plan = try await prepareDiscard(paths: paths)
        try await executeDiscard(plan: plan)
    }

    /// Validates a repo-relative entry path without resolving a symlink in the
    /// final component. This lets callers delete/backup a symlink itself instead
    /// of rejecting or following a link that points outside the repository.
    public func safeEntryURL(forRelativePath path: String) throws -> URL {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              path != ".",
              path != "..",
              !path.split(separator: "/").contains("..") else {
            throw GitError.invalidOutput(command: "path", detail: "非法仓库路径：\(path)")
        }
        let url = rootURL.appendingPathComponent(path)
        let root = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let parent = url.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL.path
        let contained = root == "/"
            ? parent.hasPrefix("/")
            : (parent == root || parent.hasPrefix(root + "/"))
        guard contained else {
            throw GitError.invalidOutput(command: "path", detail: "路径越出仓库根目录：\(path)")
        }
        return url
    }

    // MARK: Hunk-level staging

    /// Stages one hunk by applying a zero-context patch to the index.
    public func stage(hunk: DiffHunk, in file: FileDiff) async throws {
        try await applyHunk(
            hunk,
            in: file,
            arguments: ["apply", "--cached", "--unidiff-zero", "--whitespace=nowarn", "-"]
        )
    }

    /// Unstages one hunk by reverse-applying a zero-context patch to the index.
    public func unstage(hunk: DiffHunk, in file: FileDiff) async throws {
        try await applyHunk(
            hunk,
            in: file,
            arguments: ["apply", "--cached", "-R", "--unidiff-zero", "--whitespace=nowarn", "-"]
        )
    }

    /// Discards one hunk in the work tree (reverse apply against the work tree).
    public func discard(hunk: DiffHunk, in file: FileDiff) async throws {
        try await applyHunk(
            hunk,
            in: file,
            arguments: ["apply", "-R", "--unidiff-zero", "--whitespace=nowarn", "-"]
        )
    }

    // MARK: Commit

    /// Creates a commit using stdin for the message (`git commit -F -`).
    public func commit(message: String, amend: Bool = false, allowEmpty: Bool = false) async throws {
        var arguments = ["commit", "-F", "-"]
        if amend { arguments.append("--amend") }
        if allowEmpty { arguments.append("--allow-empty") }

        // `git commit -F -` reads the message from stdin; a trailing newline keeps
        // editors/hooks that expect a newline-terminated file happy.
        var text = message
        if !text.hasSuffix("\n") { text += "\n" }
        try await runChecked(arguments, options: GitRunOptions(standardInput: Data(text.utf8)))
    }

    // MARK: Branches

    public func createBranch(_ name: String, startPoint: String? = nil, checkout: Bool = true) async throws {
        try BranchName.validate(name)
        try await BranchName.gitCheck(name, repository: self)
        var arguments = checkout ? ["switch", "-c", name] : ["branch", name]
        if let startPoint, !startPoint.isEmpty {
            guard !startPoint.hasPrefix("-"),
                  startPoint.rangeOfCharacter(from: .newlines) == nil else {
                throw GitError.invalidOutput(command: "branch", detail: "起始点非法：\(startPoint)")
            }
            arguments.append(startPoint)
        }
        try await runChecked(arguments)
    }

    /// Checks out a remote-tracking branch as a new local branch and records
    /// the remote branch as its upstream.
    public func createTrackingBranch(localName: String, remoteRef: String) async throws {
        guard !localName.isEmpty, !remoteRef.isEmpty, !remoteRef.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "switch --track", detail: "本地或远端分支名为空/非法")
        }
        try BranchName.validate(localName)
        try await BranchName.gitCheck(localName, repository: self)
        try await runChecked(["switch", "-c", localName, "--track", remoteRef])
    }

    public func deleteBranch(_ name: String, force: Bool = false) async throws {
        try BranchName.validate(name)
        let defaultBranch: String?
        do {
            defaultBranch = try await resolveDefaultBranchName(
                remote: "origin",
                allowNetwork: false
            )
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            if let gitError = error as? GitError, case .cancelled = gitError { throw error }
            defaultBranch = nil
        }
        guard !BranchProtection.isProtectedLocalBranch(name, defaultBranch: defaultBranch) else {
            throw GitError.protectedBranch(name: name)
        }
        try Task.checkCancellation()
        // 目录已缺失的失效 worktree 记录仍会让 git branch -d 误判分支被占用；
        // 删除分支前先清理这类元数据，有效工作树目录不会被触碰。
        try await self.pruneStaleWorktreesBeforeBranchMutation()
        if force {
            try await runChecked(["branch", "-D", "--", name])
            return
        }

        let deleteArguments = ["branch", "-d", "--", name]
        let result = try await run(deleteArguments)
        guard result.exitCode == 0 else {
            // Git refuses `branch -d` when a branch is not merged into its
            // configured upstream, even when it is already merged into HEAD
            // (e.g. a merged PR whose remote-tracking ref still points to an
            // older or rewritten commit). Verify the branch tip is reachable
            // from HEAD before using -D; truly unmerged branches still fail.
            if result.exitCode == 1,
               Self.isUpstreamOnlyMergeRefusal(result.diagnosticText),
               try await isAncestorForFastForward("refs/heads/\(name)", "HEAD") {
                try Task.checkCancellation()
                try await runChecked(["branch", "-D", "--", name])
                return
            }
            throw GitError.commandFailed(
                arguments: deleteArguments,
                exitCode: result.exitCode,
                message: result.diagnosticText.isEmpty ? result.stderrString : result.diagnosticText
            )
        }
    }

    /// Detects Git's safe-delete refusal caused only by the branch's upstream
    /// not yet containing the branch tip.
    private static func isUpstreamOnlyMergeRefusal(_ message: String) -> Bool {
        let lowercased = message.lowercased()
        let mentionsUpstreamRefusal = lowercased.contains("not yet merged to")
            || lowercased.contains("not fully merged")
        let mentionsHeadMerge = lowercased.contains("even though it is merged to head")
            || lowercased.contains("merged to head")
            || lowercased.contains("refs/remotes/")
        return mentionsUpstreamRefusal && mentionsHeadMerge
    }

    /// Reads the remote's default branch.
    ///
    /// Prefers the local `refs/remotes/<remote>/HEAD` symref. That ref is often
    /// missing in clones created by tooling, so fall back to asking the remote
    /// (`ls-remote --symref`) before giving up. Returns nil only when neither
    /// source can name a default branch.
    public func defaultBranchName(remote: String = "origin") async -> String? {
        try? await resolveDefaultBranchName(remote: remote, allowNetwork: true)
    }

    /// Resolves the remote default branch; `allowNetwork` is false for local
    /// branch deletion so an unreachable remote cannot block for 15 seconds.
    private func resolveDefaultBranchName(
        remote: String,
        allowNetwork: Bool
    ) async throws -> String? {
        guard Self.isValidRemoteName(remote) else { return nil }
        let localResult = try await run([
            "symbolic-ref", "--short", "refs/remotes/\(remote)/HEAD",
        ])
        if localResult.exitCode == 0 {
            let value = localResult.stdoutString
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                let prefix = "\(remote)/"
                return value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
            }
        }
        guard allowNetwork else { return nil }
        try Task.checkCancellation()

        // `ls-remote --symref <remote> HEAD` prints:
        //   ref: refs/heads/main\tHEAD
        //   <oid>\tHEAD
        let credential = await remoteCredential(named: remote, push: false)
        let listingResult = try await run(
            ["ls-remote", "--symref", remote, "HEAD"],
            options: GitRunOptions(timeout: 15, credential: credential)
        )
        guard listingResult.exitCode == 0 else { return nil }
        let listing = listingResult.stdoutString
        for line in listing.split(separator: "\n") {
            guard line.hasPrefix("ref: ") else { continue }
            let fields = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard fields.count >= 2, fields[1].hasPrefix("refs/heads/") else { continue }
            return String(fields[1].dropFirst("refs/heads/".count))
        }
        return nil
    }

    /// Deletes a branch on a remote. This is intentionally separate from
    /// `deleteBranch` because it affects every collaborator and cannot be
    /// undone locally. Callers must still require an explicit typed-name
    /// confirmation before invoking it.
    public func deleteRemoteBranch(
        _ branch: String,
        remote: String = "origin"
    ) async throws {
        guard !branch.isEmpty, !branch.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "push --delete", detail: "远端分支名为空或非法")
        }
        try Self.validateRemoteName(remote, command: "push --delete")
        let defaultBranch: String?
        do {
            defaultBranch = try await resolveDefaultBranchName(
                remote: remote,
                allowNetwork: true
            )
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            if let gitError = error as? GitError, case .cancelled = gitError { throw error }
            defaultBranch = nil
        }
        try Task.checkCancellation()
        guard !BranchProtection.isProtectedRemoteBranch(
            branch,
            defaultBranch: defaultBranch
        ) else {
            throw GitError.protectedBranch(name: "\(remote)/\(branch)")
        }
        try await runChecked(
            ["push", remote, "--delete", branch],
            options: GitRunOptions(
                timeout: 600,
                credential: await remoteCredential(named: remote, push: true)
            )
        )
    }

    public func switchTo(branch name: String) async throws {
        try BranchName.validate(name)
        // 失效工作树记录会让 Git 误判分支已被占用，检出前先清理指向不存在目录的元数据。
        try await self.pruneStaleWorktreesBeforeBranchMutation()
        try await runChecked(["switch", "--", name])
    }

    /// Best-effort cleanup of stale worktree registrations before branch
    /// mutations. Failures from older Git without worktree support are ignored,
    /// while cancellation is always propagated.
    private func pruneStaleWorktreesBeforeBranchMutation() async throws {
        try Task.checkCancellation()
        do {
            _ = try await self.listWorktreesPruningStale()
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            if let gitError = error as? GitError, case .cancelled = gitError { throw error }
        }
    }

    /// Merges `source` into any local branch without changing the user's
    /// checked-out branch. The current branch is merged in place; every other
    /// branch is merged in a temporary worktree and cleaned up afterwards.
    public func mergeIntoBranch(
        source: String,
        target: String,
        conflictResolver: GitConflictResolver? = nil
    ) async throws {
        try BranchName.validate(source)
        try BranchName.validate(target)
        guard source != target else { return }
        if let current = try? await output(["symbolic-ref", "--short", "HEAD"]),
           current == target {
            let result = try await executor.run(
                ["merge", "--no-edit", source],
                in: rootURL,
                options: GitRunOptions(timeout: 600)
            )
            if result.exitCode == 0 { return }
            if result.exitCode == 1, let conflictResolver {
                do {
                    try await resolveMergeConflictsAndCommit(
                        in: rootURL,
                        resolver: conflictResolver
                    )
                    return
                } catch {
                    throw GitError.commandFailed(
                        arguments: ["merge", "--no-edit", source],
                        exitCode: result.exitCode,
                        message: result.diagnosticText + "\n" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                    )
                }
            }
            throw GitError.commandFailed(
                arguments: ["merge", "--no-edit", source],
                exitCode: result.exitCode,
                message: result.diagnosticText
            )
        }
        if let path = try await worktreeBranchCheckout(branch: target), !path.isEmpty {
            throw GitError.invalidOutput(
                command: "merge",
                detail: "分支 \(target) 已在工作区（\(path)）中检出，无法自动合并；请切换到该分支后重试。"
            )
        }
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-merge-\(UUID().uuidString)", isDirectory: true)
        var addedWorktree = false
        do {
            try await runChecked(["worktree", "add", "--quiet", tempDirectory.path, target])
            addedWorktree = true
            let result = try await executor.run(
                ["merge", "--no-edit", source],
                in: tempDirectory,
                options: GitRunOptions(timeout: 600)
            )
            if result.exitCode != 0 {
                if result.exitCode == 1, let conflictResolver {
                    do {
                        try await resolveMergeConflictsAndCommit(
                            in: tempDirectory,
                            resolver: conflictResolver
                        )
                        await self.cleanupTemporaryMergeWorktree(
                            directory: tempDirectory,
                            abortMerge: false
                        )
                        addedWorktree = false
                        return
                    } catch {
                        await self.cleanupTemporaryMergeWorktree(
                            directory: tempDirectory,
                            abortMerge: true
                        )
                        addedWorktree = false
                        throw GitError.commandFailed(
                            arguments: ["merge", "--no-edit", source],
                            exitCode: result.exitCode,
                            message: result.diagnosticText + "\n" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                        )
                    }
                }
                await self.cleanupTemporaryMergeWorktree(
                    directory: tempDirectory,
                    abortMerge: true
                )
                addedWorktree = false
                var detail = result.diagnosticText
                if result.exitCode == 1 {
                    let note = "已自动中止对分支 \(target) 的临时合并，该分支保持不变；请检出该分支后手动合并并解决冲突。"
                    detail = detail.isEmpty ? note : detail + "\n" + note
                }
                throw GitError.commandFailed(
                    arguments: ["merge", "--no-edit", source],
                    exitCode: result.exitCode,
                    message: detail
                )
            }
            await self.cleanupTemporaryMergeWorktree(directory: tempDirectory, abortMerge: false)
            addedWorktree = false
        } catch {
            if addedWorktree {
                await self.cleanupTemporaryMergeWorktree(
                    directory: tempDirectory,
                    abortMerge: true
                )
            }
            try? FileManager.default.removeItem(at: tempDirectory)
            throw error
        }
    }

    /// Cleanup runs in a detached, non-cancelled task so a cancelled caller
    /// can still abort the temporary merge and remove the worktree registration.
    private func cleanupTemporaryMergeWorktree(directory: URL, abortMerge: Bool) async {
        let executor = self.executor
        let rootURL = self.rootURL
        let path = directory.path
        let task = Task.detached(priority: .utility) {
            if abortMerge {
                _ = try? await executor.run(
                    ["merge", "--abort"],
                    in: directory,
                    options: GitRunOptions(timeout: 60)
                )
            }
            _ = try? await executor.run(
                ["worktree", "remove", "--force", path],
                in: rootURL,
                options: GitRunOptions(timeout: 60)
            )
            try? FileManager.default.removeItem(at: directory)
        }
        await task.value
    }

    /// Reads the global author identity, if configured.
    public func globalIdentity() async -> (name: String, email: String)? {
        await Self.globalIdentity(using: executor)
    }

    /// Reads the global identity through any executor. Settings needs this
    /// before a repository is open, so it cannot depend on an instance.
    public static func globalIdentity(
        using executor: GitExecutor
    ) async -> (name: String, email: String)? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard
            let nameResult = try? await executor.run(
                ["config", "--global", "--get", "user.name"],
                in: home
            ),
            nameResult.exitCode == 0,
            let emailResult = try? await executor.run(
                ["config", "--global", "--get", "user.email"],
                in: home
            ),
            emailResult.exitCode == 0
        else { return nil }
        let name = nameResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = emailResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !email.isEmpty else { return nil }
        return (name, email)
    }

    /// Writes the global author identity. Values are passed as separate
    /// arguments (never through a shell) and cannot start with `-`.
    ///
    /// The two `git config` calls cannot share a single lock. If the email
    /// write fails after the name write, the previous name is restored so a
    /// failed save does not leave a half-applied identity behind.
    public func setGlobalIdentity(name: String, email: String) async throws {
        try await Self.setGlobalIdentity(name: name, email: email, using: executor)
    }

    public static func setGlobalIdentity(
        name: String,
        email: String,
        using executor: GitExecutor
    ) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !email.isEmpty, !name.hasPrefix("-"), !email.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "config", detail: "姓名或邮箱为空/非法")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let previousName = await globalConfigValue("user.name", using: executor, in: home)
        let previousEmail = await globalConfigValue("user.email", using: executor, in: home)
        try await runGlobalConfig(
            ["config", "--global", "user.name", name],
            using: executor,
            in: home
        )
        do {
            try await runGlobalConfig(
                ["config", "--global", "user.email", email],
                using: executor,
                in: home
            )
        } catch {
            if let previousName {
                _ = try? await runGlobalConfig(
                    ["config", "--global", "user.name", previousName],
                    using: executor,
                    in: home
                )
            } else {
                _ = try? await runGlobalConfig(
                    ["config", "--global", "--unset-all", "user.name"],
                    using: executor,
                    in: home
                )
            }
            if let previousEmail {
                _ = try? await runGlobalConfig(
                    ["config", "--global", "user.email", previousEmail],
                    using: executor,
                    in: home
                )
            } else {
                _ = try? await runGlobalConfig(
                    ["config", "--global", "--unset-all", "user.email"],
                    using: executor,
                    in: home
                )
            }
            throw error
        }
    }

    private static func globalConfigValue(
        _ key: String,
        using executor: GitExecutor,
        in home: URL
    ) async -> String? {
        guard let result = try? await executor.run(
            ["config", "--global", "--get", key],
            in: home
        ), result.exitCode == 0 else { return nil }
        let value = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func runGlobalConfig(
        _ arguments: [String],
        using executor: GitExecutor,
        in home: URL
    ) async throws {
        let result = try await executor.run(arguments, in: home)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
    }

    /// Reads the repository-local author identity from `.git/config`.
    public func localIdentity() async -> (name: String, email: String)? {
        guard
            let name = try? await output(["config", "--local", "--get", "user.name"]),
            let email = try? await output(["config", "--local", "--get", "user.email"]),
            !name.isEmpty, !email.isEmpty
        else { return nil }
        return (name, email)
    }

    /// Writes `user.name` and `user.email` into this repository's config.
    /// The previous pair is restored if the second write fails.
    public func setLocalIdentity(name: String, email: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !email.isEmpty, !name.hasPrefix("-"), !email.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "config --local", detail: "姓名或邮箱为空/非法")
        }

        let previousName = await localConfigValue("user.name")
        let previousEmail = await localConfigValue("user.email")
        try await runChecked(["config", "--local", "user.name", name])
        do {
            try await runChecked(["config", "--local", "user.email", email])
        } catch {
            if let previousName {
                _ = try? await runChecked(["config", "--local", "user.name", previousName])
            } else {
                _ = try? await run(["config", "--local", "--unset-all", "user.name"])
            }
            if let previousEmail {
                _ = try? await runChecked(["config", "--local", "user.email", previousEmail])
            } else {
                _ = try? await run(["config", "--local", "--unset-all", "user.email"])
            }
            throw error
        }
    }

    private func localConfigValue(_ key: String) async -> String? {
        guard let result = try? await run(["config", "--local", "--get", key]),
              result.exitCode == 0 else { return nil }
        let value = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Removes the local override so the repository inherits the global
    /// identity again. Missing keys are not an error.
    public func clearLocalIdentity() async throws {
        for key in ["user.name", "user.email"] {
            let arguments = ["config", "--local", "--unset-all", key]
            let result = try await run(arguments)
            // 5 means "key not found"; any other non-zero result is real.
            guard result.exitCode == 0 || result.exitCode == 5 else {
                throw GitError.commandFailed(
                    arguments: arguments,
                    exitCode: result.exitCode,
                    message: result.stderrString
                )
            }
        }
    }

    public func renameBranch(_ old: String, to new: String) async throws {
        try BranchName.validate(old)
        try BranchName.validate(new)
        try await BranchName.gitCheck(new, repository: self)
        try await runChecked(["branch", "-m", "--", old, new])
    }

    // MARK: Synchronisation

    public func fetch(
        remote: String? = nil,
        prune: Bool = true,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        var arguments = ["fetch"]
        let credential: GitHTTPCredential?
        if let remote, !remote.isEmpty {
            try Self.validateRemoteName(remote, command: "fetch")
            arguments.append(remote)
            credential = await remoteCredential(named: remote, push: false)
        } else {
            arguments.append("--all")
            credential = await firstRemoteCredential(push: false)
        }
        if prune { arguments.append("--prune") }
        if progress != nil { arguments.append("--progress") }
        try await runChecked(
            arguments,
            options: GitRunOptions(
                timeout: 600,
                onStandardErrorLine: progress,
                credential: credential
            )
        )
    }

    public func pull(progress: (@Sendable (String) -> Void)? = nil) async throws {
        try await pull(autostash: false, strategy: .merge, progress: progress)
    }

    /// Pulls the current branch. `autostash` is deliberately required on this
    /// overload so it cannot collide with the legacy `pull(progress:)` call.
    /// `strategy` makes merge/rebase/ff-only explicit instead of depending on
    /// the user's global git pull configuration.
    public func pull(
        autostash: Bool,
        strategy: PullStrategy = .merge,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        let currentBranch = (try? await output(["symbolic-ref", "--short", "HEAD"])) ?? ""
        var explicitTarget: PullTarget?
        if !currentBranch.isEmpty {
            let configuredRemote = try await configValue("branch.\(currentBranch).remote")
            let configuredMerge = try await configValue("branch.\(currentBranch).merge")
            if let configuredRemote, configuredRemote != "." {
                try Self.validateRemoteName(configuredRemote, command: "pull")
            }
            if configuredRemote == nil && configuredMerge == nil {
                // 未配置 upstream 的本地分支（如仅本地创建、尚未推送）不应因缺少
                // tracking information 直接报错。仅在远端已有同名跟踪分支时按
                // 该远端分支显式拉取，否则视为无需拉取。
                let target = try await resolvePullTarget(for: currentBranch)
                let trackingRef = "refs/remotes/\(target.remote)/\(target.remoteBranch)"
                guard try await referenceExists(trackingRef) else { return }
                explicitTarget = target
            }
        }
        var arguments = ["pull"]
        switch strategy {
        case .merge:
            arguments += ["--no-edit", "--no-rebase"]
        case .rebase:
            arguments += ["--rebase"]
        case .fastForwardOnly:
            arguments += ["--ff-only"]
        }
        if autostash { arguments.append("--autostash") }
        if progress != nil { arguments.append("--progress") }
        if let explicitTarget {
            arguments += [explicitTarget.remote, explicitTarget.remoteBranch]
        }
        let credential: GitHTTPCredential?
        let resolvedTarget: PullTarget?
        if let explicitTarget {
            resolvedTarget = explicitTarget
        } else if !currentBranch.isEmpty {
            resolvedTarget = try? await resolvePullTarget(for: currentBranch)
        } else {
            resolvedTarget = nil
        }
        if let resolvedTarget,
           let url = try? await remoteURL(named: resolvedTarget.remote, push: false) {
            credential = await GitCredentialRegistry.shared.credential(for: url)
        } else {
            credential = await firstRemoteCredential(push: false)
        }
        try await runChecked(
            arguments,
            options: GitRunOptions(
                timeout: 600,
                onStandardErrorLine: progress,
                credential: credential
            )
        )
    }

    /// Pushes a branch even when it is not checked out, as used by the
    /// sidebar's per-branch and batch Push actions.
    public func push(
        branch: String,
        setUpstream: Bool = false,
        forceWithLease: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil,
        credential: GitHTTPCredential? = nil
    ) async throws {
        try BranchName.validate(branch)
        var arguments = ["push"]
        if forceWithLease { arguments.append("--force-with-lease") }
        if progress != nil { arguments.append("--progress") }
        let remote = try await resolvePushRemote(for: branch)
        if setUpstream {
            arguments += ["--set-upstream", remote, branch]
        } else {
            arguments += [remote, "refs/heads/\(branch):refs/heads/\(branch)"]
        }
        let resolvedCredential: GitHTTPCredential?
        if let credential {
            resolvedCredential = credential
        } else {
            resolvedCredential = await remoteCredential(named: remote, push: true)
        }
        try await runChecked(
            arguments,
            options: GitRunOptions(
                timeout: 600,
                onStandardErrorLine: progress,
                credential: resolvedCredential
            )
        )
    }

    /// 返回 `git push` 对该分支实际使用的远端地址，供上层匹配并注入 Gitea HTTPS 凭据。
    public func pushRemoteURL(for branch: String) async throws -> String? {
        try BranchName.validate(branch)
        let remote = try await resolvePushRemote(for: branch)
        return try await remoteURL(named: remote, push: true)
    }

    private func remoteURL(named remote: String, push: Bool) async throws -> String? {
        var arguments = ["remote", "get-url"]
        if push { arguments.append("--push") }
        arguments.append(remote)
        let result = try await run(arguments, options: GitRunOptions(timeout: 15))
        guard result.exitCode == 0 else { return nil }
        let url = result.stdoutString
            .split(whereSeparator: { $0.isNewline })
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return url.isEmpty ? nil : url
    }

    private func remoteCredential(named remote: String, push: Bool) async -> GitHTTPCredential? {
        guard let url = try? await remoteURL(named: remote, push: push) else {
            return nil
        }
        return await GitCredentialRegistry.shared.credential(for: url)
    }

    private func firstRemoteCredential(push: Bool) async -> GitHTTPCredential? {
        let names = ((try? await output(["remote"])) ?? "")
            .split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for name in names {
            if let credential = await remoteCredential(named: name, push: push) {
                return credential
            }
        }
        return nil
    }

    /// Fast-forwards a non-checked-out local branch from its remote branch.
    /// This is the legacy branch-menu Pull operation with the historical
    /// `origin` + same-name default; new callers should use
    /// `fastForwardToUpstream(branch:progress:)` so custom upstreams work.
    public func fastForward(
        branch: String,
        remote: String = "origin",
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        try await fastForwardBranch(
            branch: branch,
            remote: remote,
            remoteBranch: branch,
            progress: progress
        )
    }

    /// Resolves `branch.<name>.remote` / `branch.<name>.merge`, falling back
    /// only when neither value is configured. A half-configured branch (remote
    /// present, merge missing) is an explicit error rather than a guess.
    public func resolvePullTarget(for branch: String) async throws -> PullTarget {
        try BranchName.validate(branch)
        let remoteValue = try await configValue("branch.\(branch).remote")
        let mergeValue = try await configValue("branch.\(branch).merge")

        if let remoteValue {
            guard remoteValue != "." else {
                throw GitError.invalidOutput(
                    command: "config",
                    detail: "分支 \(branch) 指向本地跟踪（remote=\".\"），不适用于远端 Pull"
                )
            }
            guard let mergeValue else {
                throw GitError.invalidOutput(
                    command: "config",
                    detail: "分支 \(branch) 的上游配置不完整：缺少 branch.\(branch).merge"
                )
            }
            try Self.validateRemoteName(remoteValue, command: "pull")
            let remoteBranch = try Self.remoteBranchName(fromMerge: mergeValue, branch: branch)
            return PullTarget(remote: remoteValue, remoteBranch: remoteBranch, localBranch: branch)
        }
        guard mergeValue == nil else {
            throw GitError.invalidOutput(
                command: "config",
                detail: "分支 \(branch) 的上游配置不完整：缺少 branch.\(branch).remote"
            )
        }

        let names = ((try? await output(["remote"])) ?? "")
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty }
        let remote: String
        if names.count == 1 {
            remote = names[0]
        } else if names.contains("origin") {
            remote = "origin"
        } else {
            throw GitError.invalidOutput(
                command: "pull",
                detail: "分支 \(branch) 没有配置上游，也没有可用远端"
            )
        }
        guard !remote.hasPrefix("-"), remote.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw GitError.invalidOutput(command: "pull", detail: "远端名称非法：\(remote)")
        }
        return PullTarget(remote: remote, remoteBranch: branch, localBranch: branch)
    }

    /// 将指定远端分支拉取到对应的远端跟踪引用，不修改本地分支。
    public func fetchRemoteBranch(
        remote: String,
        remoteBranch: String,
        progress: (@Sendable (String) -> Void)? = nil,
        credentialProvider: GitCredentialProvider? = nil
    ) async throws {
        try BranchName.validate(remoteBranch)
        guard !remote.hasPrefix("-"),
              remote.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw GitError.invalidOutput(command: "fetch", detail: "远端名称非法：\(remote)")
        }
        let trackingRef = "refs/remotes/\(remote)/\(remoteBranch)"
        var arguments = ["fetch"]
        if progress != nil { arguments.append("--progress") }
        arguments += [remote, "+refs/heads/\(remoteBranch):\(trackingRef)"]
        let credential: GitHTTPCredential?
        if let credentialProvider,
           let url = try? await remoteURL(named: remote, push: false) {
            credential = await credentialProvider(url)
        } else {
            credential = await remoteCredential(named: remote, push: false)
        }
        try await runChecked(
            arguments,
            options: GitRunOptions(
                timeout: 600,
                onStandardErrorLine: progress,
                credential: credential
            )
        )
    }

    /// Resolves a non-checked-out branch's configured upstream, fetches the
    /// remote branch into its remote-tracking ref, and fast-forwards the local
    /// branch only when that is lossless. Diverged histories are never
    /// overwritten and report an actionable error instead of a raw fetch
    /// non-fast-forward rejection.
    public func fastForwardToUpstream(
        branch: String,
        progress: (@Sendable (String) -> Void)? = nil,
        credentialProvider: GitCredentialProvider? = nil
    ) async throws {
        try BranchName.validate(branch)
        let configuredRemote = try await configValue("branch.\(branch).remote")
        let configuredMerge = try await configValue("branch.\(branch).merge")
        let target = try await resolvePullTarget(for: branch)
        if configuredRemote == nil && configuredMerge == nil {
            let trackingRef = "refs/remotes/\(target.remote)/\(target.remoteBranch)"
            guard try await referenceExists(trackingRef) else { return }
        }
        try await fastForwardBranch(
            branch: target.localBranch,
            remote: target.remote,
            remoteBranch: target.remoteBranch,
            progress: progress,
            credentialProvider: credentialProvider
        )
    }

    private func fastForwardBranch(
        branch: String,
        remote: String,
        remoteBranch: String,
        progress: (@Sendable (String) -> Void)? = nil,
        credentialProvider: GitCredentialProvider? = nil
    ) async throws {
        try BranchName.validate(branch)
        try BranchName.validate(remoteBranch)
        guard !remote.hasPrefix("-"),
              remote.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw GitError.invalidOutput(command: "fetch", detail: "远端名称非法：\(remote)")
        }
        if let path = try await worktreeBranchCheckout(branch: branch), !path.isEmpty {
            throw GitError.invalidOutput(
                command: "fetch",
                detail: "分支 \(branch) 已在工作区（\(path)）中检出，无法直接更新；请切换到该分支后执行拉取。"
            )
        }

        let localRef = "refs/heads/\(branch)"
        let trackingRef = "refs/remotes/\(remote)/\(remoteBranch)"
        let localTip = try await output(["rev-parse", "--verify", localRef])
        guard !localTip.isEmpty else {
            throw GitError.invalidOutput(command: "pull", detail: "本地分支 \(branch) 不存在")
        }

        // Remote-tracking refs mirror the remote and must accept force-push
        // updates; the local branch is updated separately only if fast-forward.
        try await fetchRemoteBranch(
            remote: remote,
            remoteBranch: remoteBranch,
            progress: progress,
            credentialProvider: credentialProvider
        )

        let remoteTip = try await output(["rev-parse", "--verify", trackingRef])
        guard !remoteTip.isEmpty else {
            throw GitError.invalidOutput(command: "fetch", detail: "无法解析远端分支 \(remote)/\(remoteBranch)")
        }
        if localTip == remoteTip { return }
        if try await isAncestorForFastForward(localTip, remoteTip) {
            try await runChecked([
                "update-ref",
                "-m",
                "knot: pull fast-forward",
                localRef,
                remoteTip,
                localTip,
            ])
            return
        }
        if try await isAncestorForFastForward(remoteTip, localTip) {
            // Local branch already contains everything from upstream.
            return
        }
        throw GitError.invalidOutput(
            command: "pull",
            detail: "分支 \(branch) 与 \(remote)/\(remoteBranch) 已分叉，无法直接快进。请切换到该分支后使用合并（Merge）或变基（Rebase）拉取。"
        )
    }

    private func isAncestorForFastForward(_ ancestor: String, _ descendant: String) async throws -> Bool {
        let result = try await run(["merge-base", "--is-ancestor", ancestor, descendant])
        if result.exitCode == 0 { return true }
        if result.exitCode == 1 { return false }
        throw GitError.commandFailed(
            arguments: ["merge-base", "--is-ancestor", ancestor, descendant],
            exitCode: result.exitCode,
            message: result.stderrString
        )
    }

    /// Returns the worktree path where `branch` is checked out, if any.
    public func worktreeBranchCheckout(branch: String) async throws -> String? {
        try BranchName.validate(branch)
        let worktrees = try await self.listWorktrees()
        return worktrees.first(where: {
            $0.branchName == branch && !$0.isMissingOnDisk
        })?.path
    }

    private func referenceExists(_ ref: String) async throws -> Bool {
        let result = try await run(
            ["rev-parse", "--verify", "--quiet", ref],
            options: GitRunOptions(timeout: 15)
        )
        if result.exitCode == 0 { return true }
        if result.exitCode == 1 { return false }
        throw GitError.commandFailed(
            arguments: ["rev-parse", "--verify", "--quiet", ref],
            exitCode: result.exitCode,
            message: result.stderrString
        )
    }

    private func configValue(_ key: String) async throws -> String? {
        let result = try await run(["config", "--get", key])
        if result.exitCode != 0 { return nil }
        let value = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func remoteBranchName(fromMerge merge: String, branch: String) throws -> String {
        let prefix = "refs/heads/"
        guard merge.hasPrefix(prefix) else {
            throw GitError.invalidOutput(
                command: "config",
                detail: "分支 \(branch) 的上游 merge 不是 refs/heads/ 引用：\(merge)"
            )
        }
        let name = String(merge.dropFirst(prefix.count))
        guard !name.isEmpty else {
            throw GitError.invalidOutput(
                command: "config",
                detail: "分支 \(branch) 的上游分支名为空"
            )
        }
        do {
            try BranchName.validate(name)
        } catch {
            throw GitError.invalidOutput(
                command: "config",
                detail: "分支 \(branch) 的上游分支名非法：\(name)"
            )
        }
        return name
    }

    public func push(
        setUpstream: Bool = false,
        forceWithLease: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil,
        credential: GitHTTPCredential? = nil
    ) async throws {
        var arguments = ["push"]
        if forceWithLease { arguments.append("--force-with-lease") }
        if progress != nil { arguments.append("--progress") }
        let branch = (try? await output(["symbolic-ref", "--short", "HEAD"])) ?? ""
        if setUpstream {
            guard !branch.isEmpty else {
                throw GitError.invalidOutput(command: "symbolic-ref", detail: "游离 HEAD 无法设置上游分支")
            }
            let remote = try await resolvePushRemote(for: branch)
            arguments += ["--set-upstream", remote, branch]
        }
        let resolvedCredential: GitHTTPCredential?
        if let credential {
            resolvedCredential = credential
        } else if !branch.isEmpty, let remote = try? await resolvePushRemote(for: branch) {
            resolvedCredential = await remoteCredential(named: remote, push: true)
        } else {
            resolvedCredential = await firstRemoteCredential(push: true)
        }
        try await runChecked(
            arguments,
            options: GitRunOptions(
                timeout: 600,
                onStandardErrorLine: progress,
                credential: resolvedCredential
            )
        )
    }

    // MARK: Remotes and tags

    public func addRemote(name: String, url: String) async throws {
        guard !name.isEmpty, !name.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "remote add", detail: "远端名称非法：\(name)")
        }
        try await runChecked(["remote", "add", "--", name, url])
    }

    public func removeRemote(name: String) async throws {
        guard !name.isEmpty, !name.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "remote remove", detail: "远端名称非法：\(name)")
        }
        try await runChecked(["remote", "remove", "--", name])
    }

    public func createTag(name: String, reference: String? = nil) async throws {
        guard !name.isEmpty, !name.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "tag", detail: "标签名称非法：\(name)")
        }
        var arguments = ["tag", "--", name]
        if let reference, !reference.isEmpty { arguments.append(reference) }
        try await runChecked(arguments)
    }

    public func deleteTag(name: String) async throws {
        guard !name.isEmpty, !name.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "tag -d", detail: "标签名称非法：\(name)")
        }
        try await runChecked(["tag", "-d", "--", name])
    }

    /// Resolves the remote Git would use for `branch`, instead of assuming
    /// `origin`. Order: branch.<name>.remote → remote.pushDefault → the only
    /// configured remote → origin when present.
    private func resolvePushRemote(for branch: String) async throws -> String {
        for key in ["branch.\(branch).remote", "remote.pushDefault"] {
            if let value = try? await output(["config", "--get", key]),
               !value.isEmpty {
                try Self.validateRemoteName(value, command: "push")
                return value
            }
        }
        let names = ((try? await output(["remote"])) ?? "")
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty }
        if names.count == 1 {
            try Self.validateRemoteName(names[0], command: "push")
            return names[0]
        }
        if names.contains("origin") { return "origin" }
        throw GitError.invalidOutput(
            command: "push",
            detail: "分支 \(branch) 没有可用的远端，请先添加 remote"
        )
    }

    // MARK: Stash

    public func stash(message: String? = nil, includeUntracked: Bool = false) async throws {
        var arguments = ["stash", "push"]
        if includeUntracked { arguments.append("-u") }
        if let message, !message.isEmpty { arguments += ["-m", message] }
        try await runChecked(arguments)
    }

    public func applyStash(index: Int, pop: Bool = false) async throws {
        guard index >= 0 else {
            throw GitError.invalidOutput(command: "stash", detail: "stash 索引不能为负数：\(index)")
        }
        let reference = "stash@{\(index)}"
        try await runChecked(["stash", pop ? "pop" : "apply", reference])
    }

    public func dropStash(index: Int) async throws {
        guard index >= 0 else {
            throw GitError.invalidOutput(command: "stash", detail: "stash 索引不能为负数：\(index)")
        }
        try await runChecked(["stash", "drop", "stash@{\(index)}"])
    }

    // MARK: Reset and detached checkout

    public func reset(to oid: String, mode: ResetMode) async throws {
        guard !oid.isEmpty, !oid.hasPrefix("-"), oid.rangeOfCharacter(from: .newlines) == nil else {
            throw GitError.invalidOutput(command: "reset", detail: "目标修订号非法：\(oid)")
        }
        try await runChecked(["reset", "--\(mode.rawValue)", oid])
    }

    public func checkoutDetached(oid: String) async throws {
        guard !oid.isEmpty, !oid.hasPrefix("-"), oid.rangeOfCharacter(from: .newlines) == nil else {
            throw GitError.invalidOutput(command: "checkout", detail: "目标修订号非法：\(oid)")
        }
        try await runChecked(["checkout", "--detach", oid])
    }

    // MARK: - Internal helpers

    /// Feeds a hunk patch to `git apply` through stdin.
    private func applyHunk(_ hunk: DiffHunk, in file: FileDiff, arguments: [String]) async throws {
        // The public `HunkPatchBuilder.patch` output follows the documented four-line
        // header format. `git apply` additionally needs a git-extension mode line to
        // recognise `/dev/null` creations/deletions, so the internal patch includes it.
        let text = try HunkPatchBuilder.patchText(file: file, hunk: hunk, includeModeHeaders: true)
        // `runChecked` wraps git's stderr in `.commandFailed`, which is exactly what the
        // UI needs to display (e.g. "patch does not apply").
        try await runChecked(arguments, options: GitRunOptions(standardInput: Data(text.utf8)))
    }
}

/// Builds `git apply` patches for hunk-level staging.
public enum HunkPatchBuilder {
    /// Full hunk patch (all lines of the hunk), in the plain unified-diff format:
    ///
    ///     diff --git a/<oldPath> b/<newPath>
    ///     --- a/<oldPath>          (/dev/null for a created file)
    ///     +++ b/<newPath>          (/dev/null for a deleted file)
    ///     @@ -oldStart,oldCount +newStart,newCount @@[ section]
    ///     <prefix><text>           (prefix is " ", "+" or "-")
    ///
    /// Every line is newline terminated. Binary diffs cannot be expressed as a text
    /// patch and throw `GitError.invalidOutput`.
    public static func patch(file: FileDiff, hunk: DiffHunk) throws -> Data {
        Data(try patchText(file: file, hunk: hunk, includeModeHeaders: true).utf8)
    }

    /// Builds the hunk patch text.
    ///
    /// - Parameter includeModeHeaders: when `true`, emits `new file mode 100644` /
    ///   `deleted file mode 100644` headers for `/dev/null` sides. `git apply`
    ///   requires those git-extension headers to treat the patch as a
    ///   creation/deletion, so the public `patch(file:hunk:)` includes them.
    static func patchText(file: FileDiff, hunk: DiffHunk, includeModeHeaders: Bool) throws -> String {
        guard file.kind == .text || file.kind == .untracked else {
            throw GitError.invalidOutput(
                command: "apply",
                detail: "不支持的 diff 类型 \(file.kind.rawValue)，无法构造文本补丁"
            )
        }

        let isCreation = file.isNewFile
            || file.kind == .untracked
            || file.oldPath.isEmpty
            || file.oldPath == "/dev/null"
        let isDeletion = !isCreation && (
            file.isDeletedFile
                || file.newPath.isEmpty
                || file.newPath == "/dev/null"
        )

        // Resolve the real repository paths, ignoring the `/dev/null` placeholders.
        let oldName = isCreation ? file.newPath : file.oldPath
        let newName = isDeletion ? file.oldPath : file.newPath
        guard !oldName.isEmpty, !newName.isEmpty, oldName != "/dev/null", newName != "/dev/null" else {
            throw GitError.invalidOutput(command: "apply", detail: "文件路径为空，无法构造补丁")
        }

        var lines: [String] = []
        lines.append("diff --git \(patchPath("a", oldName)) \(patchPath("b", newName))")
        if includeModeHeaders {
            if isCreation {
                lines.append("new file mode \(file.newMode ?? "100644")")
            } else if isDeletion {
                lines.append("deleted file mode \(file.oldMode ?? "100644")")
            } else if let oldMode = file.oldMode, let newMode = file.newMode, oldMode != newMode {
                lines.append("old mode \(oldMode)")
                lines.append("new mode \(newMode)")
            }
        }
        lines.append(isCreation ? "--- /dev/null" : "--- \(patchPath("a", oldName))")
        lines.append(isDeletion ? "+++ /dev/null" : "+++ \(patchPath("b", newName))")

        var hunkHeader = "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@"
        let section = hunk.section.trimmingCharacters(in: .whitespaces)
        if !section.isEmpty { hunkHeader += " \(section)" }
        lines.append(hunkHeader)

        for line in hunk.lines {
            let prefix: String
            switch line.kind {
            case .context: prefix = " "
            case .addition: prefix = "+"
            case .deletion: prefix = "-"
            }
            lines.append(prefix + line.text)
            if line.hasNoNewlineAtEOF {
                lines.append("\\ No newline at end of file")
            }
        }

        // Each hunk line must be newline terminated; the joined string ends with one.
        return lines.joined(separator: "\n") + "\n"
    }

    /// Formats an `a/` or `b/` path for a unified diff header. Git's parser
    /// splits unquoted paths on whitespace, so names containing spaces, tabs,
    /// quotes or backslashes must use the quoted C-style form.
    private static func patchPath(_ prefix: String, _ path: String) -> String {
        let value = "\(prefix)/\(path)"
        let needsQuoting = value.contains { character in
            character == " "
                || character == "\t"
                || character == "\n"
                || character == "\""
                || character == "\\"
        }
        guard needsQuoting else { return value }
        var escaped = ""
        for character in value {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\t": escaped += "\\t"
            case "\n": escaped += "\\n"
            default: escaped.append(character)
            }
        }
        return "\"\(escaped)\""
    }
}


private extension GitRepository {
    /// Rejects remote names that Git could interpret as options or that cannot
    /// be safely placed in a command argument.
    static func isValidRemoteName(_ remote: String) -> Bool {
        !remote.isEmpty
            && !remote.hasPrefix("-")
            && remote.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            && !remote.contains("\u{0}")
    }

    static func validateRemoteName(_ remote: String, command: String) throws {
        guard isValidRemoteName(remote) else {
            throw GitError.invalidOutput(command: command, detail: "远端名称非法：\(remote)")
        }
    }
}
