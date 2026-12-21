import Foundation

/// Native Git worktree management for a repository handle.
extension GitRepository {
    /// Lists all worktrees sharing this repository's common Git directory.
    /// The first entry is the main worktree. Requires a Git version with
    /// `git worktree`; read errors are surfaced as `GitError`.
    public func listWorktrees() async throws -> [GitWorktree] {
        let zeroArgs = ["worktree", "list", "--porcelain", "-z"]
        let zeroResult = try await self.executor.run(zeroArgs, in: self.rootURL)
        if zeroResult.exitCode == 0 {
            return try WorktreeParser.parseZeroDelimited(String(decoding: zeroResult.stdout, as: UTF8.self))
        }

        // Older Git versions may not understand `-z`; fall back to the classic
        // porcelain format before giving up with a readable error.
        let plainArgs = ["worktree", "list", "--porcelain"]
        let plainResult = try await self.executor.run(plainArgs, in: self.rootURL)
        guard plainResult.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: plainArgs,
                exitCode: plainResult.exitCode,
                message: Self.worktreeErrorText(
                    plainResult.stderrString.isEmpty ? plainResult.diagnosticText : plainResult.stderrString
                )
            )
        }
        return try WorktreeParser.parseLineDelimited(String(decoding: plainResult.stdout, as: UTF8.self))
    }

    /// Lists worktrees, first pruning registrations whose directories no longer
    /// exist. Git still refuses branch checkout or worktree creation while a
    /// stale registration remains, so clearing missing entries is safe and only
    /// removes Git metadata (never user files).
    private func listWorktreesPruningStale() async throws -> [GitWorktree] {
        let current = try await self.listWorktrees()
        guard current.contains(where: \.isPrunable) else { return current }
        return try await self.pruneWorktrees()
    }

    /// Creates a linked worktree at `path` from an existing local `branch`, or
    /// creates a new branch at `branch` starting from `startPoint`.
    ///
    /// Target validation rejects relative/root paths, existing non-empty
    /// directories, nested worktree paths, branches already checked out in
    /// another worktree, invalid branch names, and unsafe (`-`-prefixed) start
    /// points. No `--force` is ever passed.
    @discardableResult
    public func addWorktree(
        path: String,
        branch: String?,
        createBranch: Bool,
        startPoint: String?,
        lock: Bool = false
    ) async throws -> GitWorktree {
        let targetPath = try Self.validatedWorktreePath(path)
        guard let rawBranch = branch?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawBranch.isEmpty else {
            throw GitError.invalidOutput(command: "worktree add", detail: "分支名不能为空")
        }
        let branchName = rawBranch
        if createBranch {
            try BranchName.validate(branchName)
            try await BranchName.gitCheck(branchName, repository: self)
        } else {
            try BranchName.validate(branchName)
            try await BranchName.gitCheck(branchName, repository: self)
        }

        let existingWorktrees = try await self.listWorktreesPruningStale()
        try Self.validateWorktreeTargetPath(targetPath, existing: existingWorktrees)
        try Self.validateTargetDoesNotExistNonEmpty(targetPath)

        if !createBranch {
            guard existingWorktrees.contains(where: { $0.branchName == branchName }) == false else {
                let occupied = existingWorktrees.first(where: { $0.branchName == branchName })?.path ?? ""
                throw GitError.invalidOutput(
                    command: "worktree add",
                    detail: "分支 \(branchName) 已在工作树（\(occupied)）中检出，请打开该工作树或先移除它。"
                )
            }
            let branchExists = try await self.localBranchExists(branchName)
            guard branchExists else {
                throw GitError.invalidOutput(
                    command: "worktree add",
                    detail: "本地分支不存在：\(branchName)"
                )
            }
        } else {
            let branchExists = try await self.localBranchExists(branchName)
            guard !branchExists else {
                throw GitError.invalidOutput(
                    command: "worktree add",
                    detail: "本地分支已存在：\(branchName)"
                )
            }
            let resolvedStartPoint = try Self.validatedStartPoint(startPoint ?? "HEAD")
            try await self.verifyStartPoint(resolvedStartPoint)
        }

        var arguments = ["worktree", "add"]
        if lock { arguments.append("--lock") }
        if createBranch {
            let resolvedStartPoint = try Self.validatedStartPoint(startPoint ?? "HEAD")
            arguments += ["-b", branchName, targetPath, resolvedStartPoint]
        } else {
            arguments += [targetPath, branchName]
        }

        let result = try await self.executor.run(arguments, in: self.rootURL, options: GitRunOptions(timeout: 120))
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: Self.enrichedWorktreeFailureMessage(
                    action: "创建",
                    output: result.diagnosticText
                )
            )
        }

        let updated = try await self.listWorktrees()
        let expectedPath = targetPath
        if let created = updated.first(where: { $0.path == expectedPath }) {
            return created
        }
        if let created = updated.first(where: { $0.branchName == branchName && !$0.isMain }) {
            return created
        }
        throw GitError.invalidOutput(
            command: "worktree add",
            detail: "worktree 创建成功，但无法在列表中定位新工作树：\(expectedPath)"
        )
    }

    /// Removes a linked, clean, unlocked worktree. Never passes `--force`.
    /// Git refuses dirty/untracked/submodule-containing worktrees; the error
    /// carries an actionable explanation while preserving Git's output.
    public func removeWorktree(path: String) async throws {
        let targetPath = try Self.validatedWorktreePath(path)
        let existingWorktrees = try await self.listWorktrees()
        guard let target = existingWorktrees.first(where: { $0.path == targetPath }) else {
            throw GitError.invalidOutput(
                command: "worktree remove",
                detail: "工作树不存在：\(targetPath)"
            )
        }
        guard !target.isMain else {
            throw GitError.invalidOutput(
                command: "worktree remove",
                detail: "主工作区不能移除：\(targetPath)"
            )
        }
        guard !target.isBare else {
            throw GitError.invalidOutput(
                command: "worktree remove",
                detail: "bare 仓库不能作为工作树移除：\(targetPath)"
            )
        }
        guard !target.isLocked else {
            let reason = target.lockReason?.isEmpty == false ? "（原因：\(target.lockReason ?? "")）" : ""
            throw GitError.invalidOutput(
                command: "worktree remove",
                detail: "工作树已锁定，无法移除：\(targetPath)\(reason)。请先在终端解锁后再操作。"
            )
        }
        let currentRoot = self.rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedTargetPath = URL(fileURLWithPath: targetPath)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        if currentRoot == resolvedTargetPath || currentRoot.hasPrefix(resolvedTargetPath + "/") {
            throw GitError.invalidOutput(
                command: "worktree remove",
                detail: "不能从待移除的工作树内部执行移除；请先切换到其他工作区。"
            )
        }
        guard FileManager.default.fileExists(atPath: targetPath) else {
            throw GitError.invalidOutput(
                command: "worktree remove",
                detail: "工作树目录不存在（记录已失效）：\(targetPath)。请使用“清理失效记录”移除元数据。"
            )
        }

        let arguments = ["worktree", "remove", targetPath]
        let result = try await self.executor.run(arguments, in: self.rootURL, options: GitRunOptions(timeout: 120))
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: Self.enrichedWorktreeFailureMessage(
                    action: "移除",
                    output: result.diagnosticText
                )
            )
        }
    }

    /// Prunes stale worktree metadata whose directories no longer exist.
    /// Existing directories are never deleted.
    @discardableResult
    public func pruneWorktrees() async throws -> [GitWorktree] {
        let arguments = ["worktree", "prune"]
        let result = try await self.executor.run(arguments, in: self.rootURL, options: GitRunOptions(timeout: 120))
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: Self.enrichedWorktreeFailureMessage(
                    action: "清理失效记录",
                    output: result.diagnosticText
                )
            )
        }
        return try await self.listWorktrees()
    }

    // MARK: - Validation helpers

    private static func validatedWorktreePath(_ rawPath: String) throws -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/") else {
            throw GitError.invalidOutput(
                command: "worktree",
                detail: "工作树路径必须是绝对路径：\(rawPath)"
            )
        }
        guard trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw GitError.invalidOutput(
                command: "worktree",
                detail: "工作树路径包含非法字符：\(rawPath)"
            )
        }
        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        guard standardized != "/" else {
            throw GitError.invalidOutput(
                command: "worktree",
                detail: "工作树路径不能是根目录"
            )
        }
        return standardized
    }

    private static func validateTargetDoesNotExistNonEmpty(_ path: String) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { return }
        guard isDirectory.boolValue else {
            throw GitError.invalidOutput(
                command: "worktree add",
                detail: "目标路径已是文件，不能创建工作树：\(path)"
            )
        }
        let contents: [String]
        do {
            contents = try fileManager.contentsOfDirectory(atPath: path)
        } catch {
            throw GitError.invalidOutput(
                command: "worktree add",
                detail: "无法检查目标目录：\(path)（\(error.localizedDescription)）"
            )
        }
        guard contents.isEmpty else {
            throw GitError.invalidOutput(
                command: "worktree add",
                detail: "目标目录已存在且不为空，拒绝覆盖：\(path)"
            )
        }
    }

    private static func validateWorktreeTargetPath(
        _ target: String,
        existing: [GitWorktree]
    ) throws {
        for worktree in existing {
            let path = URL(fileURLWithPath: worktree.path).standardizedFileURL.path
            if target == path {
                throw GitError.invalidOutput(
                    command: "worktree add",
                    detail: "目标路径已是工作树：\(target)"
                )
            }
            if target.hasPrefix(path + "/") {
                throw GitError.invalidOutput(
                    command: "worktree add",
                    detail: "目标路径不能位于现有工作树（\(path)）内部：\(target)"
                )
            }
            if path.hasPrefix(target + "/") {
                throw GitError.invalidOutput(
                    command: "worktree add",
                    detail: "目标路径不能是现有工作树（\(path)）的父目录：\(target)"
                )
            }
        }
    }

    private static func validatedStartPoint(_ rawStartPoint: String) throws -> String {
        let startPoint = rawStartPoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !startPoint.isEmpty else {
            throw GitError.invalidOutput(command: "worktree add", detail: "起点不能为空")
        }
        guard !startPoint.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "worktree add", detail: "起点不能以 - 开头：\(startPoint)")
        }
        guard startPoint.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              startPoint.rangeOfCharacter(from: .controlCharacters) == nil,
              !startPoint.contains(".."), !startPoint.contains("@{") else {
            throw GitError.invalidOutput(command: "worktree add", detail: "起点不是合法引用：\(startPoint)")
        }
        return startPoint
    }

    private func localBranchExists(_ branch: String) async throws -> Bool {
        let result = try await self.executor.run(
            ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"],
            in: self.rootURL
        )
        if result.exitCode == 0 { return true }
        if result.exitCode == 1 { return false }
        throw GitError.commandFailed(
            arguments: ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"],
            exitCode: result.exitCode,
            message: result.diagnosticText
        )
    }

    private func verifyStartPoint(_ startPoint: String) async throws {
        let result = try await self.executor.run(
            ["rev-parse", "--verify", "--quiet", "\(startPoint)^{commit}"],
            in: self.rootURL
        )
        if result.exitCode == 0 { return }
        if startPoint == "HEAD" {
            throw GitError.invalidOutput(
                command: "worktree add",
                detail: "当前仓库还没有提交（HEAD 未创建），无法从 HEAD 创建 worktree；请先完成首次提交。"
            )
        }
        throw GitError.invalidOutput(
            command: "worktree add",
            detail: "起点不存在或不是有效提交：\(startPoint)"
        )
    }

    // MARK: - Error text

    private static func worktreeErrorText(_ raw: String) -> String {
        let trimmed = SecretRedactor.redact(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.localizedCaseInsensitiveContains("is not a git command") {
            return "当前 Git 版本不支持 worktree 命令，请升级 Git 后重试。\n\(trimmed)"
        }
        return trimmed
    }

    private static func enrichedWorktreeFailureMessage(action: String, output: String) -> String {
        let trimmed = worktreeErrorText(output)
        let lowercased = trimmed.lowercased()
        var guidance: String?
        if lowercased.contains("locked") {
            guidance = "工作树已锁定，请先在终端解锁后再\(action)。"
        } else if lowercased.contains("submodule") {
            guidance = "工作树包含已初始化的子模块，Git 拒绝直接\(action)；请在终端处理子模块后重试。"
        } else if lowercased.contains("dirty") ||
                    lowercased.contains("modified or untracked") ||
                    lowercased.contains("use --force") ||
                    lowercased.contains("untracked working tree") {
            guidance = "工作树包含未提交修改或未跟踪文件，已保留目录；请先提交、暂存或清理后再\(action)。"
        } else if lowercased.contains("already checked out") ||
                    lowercased.contains("already used by worktree") {
            guidance = "分支已在其他工作树中检出，请打开对应工作树操作。"
        }
        guard let guidance else { return trimmed }
        return trimmed.isEmpty ? guidance : trimmed + "\n" + guidance
    }
}
