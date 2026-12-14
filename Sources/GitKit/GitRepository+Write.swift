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

// MARK: - Mutating operations

extension GitRepository {
    // MARK: Path-level staging

    /// Stages whole files, including deletions (`git add -A`).
    public func stage(paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await runChecked(["add", "-A", "--"] + paths)
    }

    /// Unstages whole files (`git restore --staged`, falling back to `git reset HEAD`).
    public func unstage(paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        do {
            try await runChecked(["restore", "--staged", "--"] + paths)
        } catch {
            // `git restore` needs git ≥ 2.23; older versions only know `git reset`.
            // The fallback also covers an unborn HEAD, where `restore --staged` fails.
            let primaryError = error
            do {
                try await runChecked(["reset", "-q", "HEAD", "--"] + paths)
            } catch {
                throw primaryError
            }
        }
    }

    /// Discards work-tree changes for whole files.
    ///
    /// Tracked paths are restored from the index (`git restore --worktree`); paths that
    /// are not in the index are untracked and are removed from disk with `FileManager`.
    /// Directories are removed with `FileManager.removeItem`.
    public func discard(paths: [String]) async throws {
        guard !paths.isEmpty else { return }

        var tracked: [String] = []
        var untracked: [String] = []
        for path in paths {
            // A non-zero exit code means the path is not known to the index.
            let result = try await run(["ls-files", "--error-unmatch", "--", path])
            if result.exitCode == 0 {
                tracked.append(path)
            } else {
                untracked.append(path)
            }
        }

        if !tracked.isEmpty {
            try await runChecked(["restore", "--worktree", "--"] + tracked)
        }

        for path in untracked {
            let url = fileURL(forRelativePath: path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw GitError.io("无法删除未跟踪路径 \(path)：\(error.localizedDescription)")
            }
        }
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
        var arguments = checkout ? ["switch", "-c", name] : ["branch", name]
        if let startPoint, !startPoint.isEmpty { arguments.append(startPoint) }
        try await runChecked(arguments)
    }

    /// Checks out a remote-tracking branch as a new local branch and records
    /// the remote branch as its upstream.
    public func createTrackingBranch(localName: String, remoteRef: String) async throws {
        guard !localName.isEmpty, !remoteRef.isEmpty else {
            throw GitError.invalidOutput(command: "switch --track", detail: "本地或远端分支名为空")
        }
        try await runChecked(["switch", "-c", localName, "--track", remoteRef])
    }

    public func deleteBranch(_ name: String, force: Bool = false) async throws {
        guard !BranchProtection.isProtectedLocalBranch(name) else {
            throw GitError.protectedBranch(name: name)
        }
        try await runChecked(["branch", force ? "-D" : "-d", name])
    }

    /// Deletes a branch on a remote. This is intentionally separate from
    /// `deleteBranch` because it affects every collaborator and cannot be
    /// undone locally. Callers must still require an explicit typed-name
    /// confirmation before invoking it.
    public func deleteRemoteBranch(
        _ branch: String,
        remote: String = "origin"
    ) async throws {
        guard !branch.isEmpty else {
            throw GitError.invalidOutput(command: "push --delete", detail: "远端分支名为空")
        }
        guard !BranchProtection.isProtectedRemoteBranch(branch) else {
            throw GitError.protectedBranch(name: "\(remote)/\(branch)")
        }
        try await runChecked(
            ["push", remote, "--delete", branch],
            options: GitRunOptions(timeout: 600)
        )
    }

    public func switchTo(branch name: String) async throws {
        try await runChecked(["switch", name])
    }

    public func renameBranch(_ old: String, to new: String) async throws {
        try await runChecked(["branch", "-m", old, new])
    }

    // MARK: Synchronisation

    public func fetch(
        remote: String? = nil,
        prune: Bool = true,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        var arguments = ["fetch"]
        if let remote, !remote.isEmpty {
            arguments.append(remote)
        } else {
            arguments.append("--all")
        }
        if prune { arguments.append("--prune") }
        if progress != nil { arguments.append("--progress") }
        try await runChecked(
            arguments,
            options: GitRunOptions(timeout: 600, onStandardErrorLine: progress)
        )
    }

    public func pull(progress: (@Sendable (String) -> Void)? = nil) async throws {
        var arguments = ["pull", "--no-edit"]
        if progress != nil { arguments.append("--progress") }
        try await runChecked(
            arguments,
            options: GitRunOptions(timeout: 600, onStandardErrorLine: progress)
        )
    }

    /// Pushes a branch even when it is not checked out, as used by the
    /// sidebar's per-branch and batch Push actions.
    public func push(
        branch: String,
        setUpstream: Bool = false,
        forceWithLease: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        var arguments = ["push"]
        if forceWithLease { arguments.append("--force-with-lease") }
        if progress != nil { arguments.append("--progress") }
        if setUpstream {
            arguments += ["--set-upstream", "origin", branch]
        } else {
            arguments += ["origin", "refs/heads/\(branch):refs/heads/\(branch)"]
        }
        try await runChecked(
            arguments,
            options: GitRunOptions(timeout: 600, onStandardErrorLine: progress)
        )
    }

    /// Fast-forwards a non-checked-out local branch from its remote branch.
    /// This is the branch-menu Pull operation for branches that cannot use
    /// `git pull` without changing the working tree.
    public func fastForward(
        branch: String,
        remote: String = "origin",
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        var arguments = ["fetch"]
        if progress != nil { arguments.append("--progress") }
        arguments += [remote, "refs/heads/\(branch):refs/heads/\(branch)"]
        try await runChecked(
            arguments,
            options: GitRunOptions(timeout: 600, onStandardErrorLine: progress)
        )
    }

    public func push(
        setUpstream: Bool = false,
        forceWithLease: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        var arguments = ["push"]
        if forceWithLease { arguments.append("--force-with-lease") }
        if progress != nil { arguments.append("--progress") }
        if setUpstream {
            let branch = try await output(["symbolic-ref", "--short", "HEAD"])
            guard !branch.isEmpty else {
                throw GitError.invalidOutput(command: "symbolic-ref", detail: "游离 HEAD 无法设置上游分支")
            }
            arguments += ["--set-upstream", "origin", branch]
        }
        try await runChecked(
            arguments,
            options: GitRunOptions(timeout: 600, onStandardErrorLine: progress)
        )
    }

    // MARK: Remotes and tags

    public func addRemote(name: String, url: String) async throws {
        try await runChecked(["remote", "add", name, url])
    }

    public func removeRemote(name: String) async throws {
        try await runChecked(["remote", "remove", name])
    }

    public func createTag(name: String, reference: String? = nil) async throws {
        var arguments = ["tag", name]
        if let reference, !reference.isEmpty { arguments.append(reference) }
        try await runChecked(arguments)
    }

    public func deleteTag(name: String) async throws {
        try await runChecked(["tag", "-d", name])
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
        try await runChecked(["reset", "--\(mode.rawValue)", oid])
    }

    public func checkoutDetached(oid: String) async throws {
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
        Data(try patchText(file: file, hunk: hunk, includeModeHeaders: false).utf8)
    }

    /// Builds the hunk patch text.
    ///
    /// - Parameter includeModeHeaders: when `true`, emits `new file mode 100644` /
    ///   `deleted file mode 100644` headers for `/dev/null` sides. `git apply` requires
    ///   those git-extension headers to treat the patch as a creation/deletion; the
    ///   public `patch(file:hunk:)` output intentionally stays free of them.
    static func patchText(file: FileDiff, hunk: DiffHunk, includeModeHeaders: Bool) throws -> String {
        guard file.kind == .text || file.kind == .untracked else {
            throw GitError.invalidOutput(
                command: "apply",
                detail: "不支持的 diff 类型 \(file.kind.rawValue)，无法构造文本补丁"
            )
        }

        let isCreation = file.kind == .untracked || file.oldPath.isEmpty || file.oldPath == "/dev/null"
        let isDeletion = !isCreation && (file.newPath.isEmpty || file.newPath == "/dev/null")

        // Resolve the real repository paths, ignoring the `/dev/null` placeholders.
        let oldName = isCreation ? file.newPath : file.oldPath
        let newName = isDeletion ? file.oldPath : file.newPath
        guard !oldName.isEmpty, !newName.isEmpty, oldName != "/dev/null", newName != "/dev/null" else {
            throw GitError.invalidOutput(command: "apply", detail: "文件路径为空，无法构造补丁")
        }

        var lines: [String] = []
        lines.append("diff --git a/\(oldName) b/\(newName)")
        if includeModeHeaders {
            if isCreation { lines.append("new file mode 100644") }
            if isDeletion { lines.append("deleted file mode 100644") }
        }
        lines.append(isCreation ? "--- /dev/null" : "--- a/\(oldName)")
        lines.append(isDeletion ? "+++ /dev/null" : "+++ b/\(newName)")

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
        }

        // Each hunk line must be newline terminated; the joined string ends with one.
        return lines.joined(separator: "\n") + "\n"
    }
}
