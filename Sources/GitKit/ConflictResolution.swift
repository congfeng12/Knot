import Foundation

/// Which side of an unmerged conflict to keep.
public enum ConflictSide: Sendable {
    /// The currently checked-out side (`--ours`).
    case current
    /// The side being merged/picked/reverted in (`--theirs`).
    case incoming
}

/// 合并冲突文件内容，供外部（例如 AI 协助）生成解决后的完整文件内容。
public struct GitConflictFile: Sendable, Equatable {
    public let path: String
    public let content: String

    public init(path: String, content: String) {
        self.path = path
        self.content = content
    }
}

/// 返回解决后的完整文件内容；返回 nil 表示无法自动解决。
public typealias GitConflictResolver = @Sendable (GitConflictFile) async -> String?

public struct ConflictResolutionFailure: Sendable, Equatable {
    public let path: String
    public let message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

public struct ConflictResolutionOutcome: Sendable, Equatable {
    public let resolved: [String]
    public let failures: [ConflictResolutionFailure]

    public init(resolved: [String], failures: [ConflictResolutionFailure]) {
        self.resolved = resolved
        self.failures = failures
    }
}

struct ConflictStageEntry: Sendable, Equatable {
    let mode: String
    let oid: String
    let stage: Int
}

public extension GitRepository {
    /// Shared unmerged-stage parser used by conflict diff and resolution.
    internal func unmergedStages(for path: String) async throws -> [ConflictStageEntry] {
        guard !path.isEmpty else { return [] }
        let listing = try await runChecked([
            "--literal-pathspecs",
            "ls-files",
            "-u",
            "-z",
            "--",
            path,
        ])
        var stages: [ConflictStageEntry] = []
        for record in listing.stdout.split(separator: UInt8(0)) {
            let text = String(decoding: record, as: UTF8.self)
            guard let tab = text.firstIndex(of: "\t") else { continue }
            let recordPath = String(text[text.index(after: tab)...])
            guard recordPath == path else { continue }
            let metadata = text[..<tab].split(separator: " ", omittingEmptySubsequences: true)
            guard metadata.count >= 3, let stage = Int(metadata[2]) else { continue }
            stages.append(
                ConflictStageEntry(
                    mode: String(metadata[0]),
                    oid: String(metadata[1]),
                    stage: stage
                )
            )
        }
        return stages
    }

    /// 对已产生合并冲突的工作区调用解决器（例如 AI 合并代码协助），写回并暂存全部冲突文件，
    /// 然后完成合并提交。`directory` 可以是当前仓库工作区或临时 release worktree。
    func resolveMergeConflictsAndCommit(
        in directory: URL,
        resolver: @escaping GitConflictResolver
    ) async throws {
        let listing = try await executor.runChecked(
            ["--literal-pathspecs", "diff", "--name-only", "--diff-filter=U", "-z"],
            in: directory,
            options: GitRunOptions(timeout: 30)
        )
        var paths: [String] = []
        var seen = Set<String>()
        for record in listing.stdout.split(separator: UInt8(0)) {
            let path = String(decoding: record, as: UTF8.self)
            guard !path.isEmpty, seen.insert(path).inserted else { continue }
            guard Self.isSafeConflictPath(path) else {
                throw GitError.invalidOutput(
                    command: "merge",
                    detail: "非法冲突路径：\(path)"
                )
            }
            paths.append(path)
        }
        guard !paths.isEmpty else {
            throw GitError.invalidOutput(
                command: "merge",
                detail: "合并失败但未找到可自动解决的冲突文件。"
            )
        }
        let rootURL = directory.standardizedFileURL.resolvingSymlinksInPath()
        for path in paths {
            try Task.checkCancellation()
            let fileURL = rootURL.appendingPathComponent(path).standardizedFileURL
            guard fileURL.path.hasPrefix(rootURL.path + "/") else {
                throw GitError.invalidOutput(command: "merge", detail: "非法冲突路径：\(path)")
            }
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
                throw GitError.invalidOutput(
                    command: "merge",
                    detail: "冲突文件不是 UTF-8 文本，无法自动解决：\(path)"
                )
            }
            guard let resolved = await resolver(GitConflictFile(path: path, content: content)),
                  !resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !ConflictMarkerScanner.containsMarkers(in: resolved) else {
                throw GitError.invalidOutput(
                    command: "merge",
                    detail: "AI 无法自动解决冲突文件：\(path)"
                )
            }
            try resolved.write(to: fileURL, atomically: true, encoding: .utf8)
            _ = try await executor.runChecked(
                ["--literal-pathspecs", "add", "--", path],
                in: directory,
                options: GitRunOptions(timeout: 60)
            )
        }
        _ = try await executor.runChecked(
            ["commit", "--no-edit"],
            in: directory,
            options: GitRunOptions(environment: ["GIT_EDITOR": "true"], timeout: 120)
        )
    }

    /// Resolves conflicting paths by keeping the selected side. Existing sides
    /// are checked out and then staged; a selected deletion side is applied
    /// with `git rm -f`. Successes are kept even if another path fails.
    func resolveConflict(
        paths: [String],
        side: ConflictSide
    ) async throws -> ConflictResolutionOutcome {
        var resolved: [String] = []
        var failures: [ConflictResolutionFailure] = []
        for path in paths {
            try Task.checkCancellation()
            guard Self.isSafeConflictPath(path) else {
                failures.append(ConflictResolutionFailure(path: path, message: "非法路径"))
                continue
            }
            do {
                let stages = try await unmergedStages(for: path)
                let hasOurs = stages.contains { $0.stage == 2 }
                let hasTheirs = stages.contains { $0.stage == 3 }
                guard hasOurs || hasTheirs else {
                    failures.append(
                        ConflictResolutionFailure(path: path, message: "路径不在冲突状态")
                    )
                    continue
                }
                let desiredExists = side == .current ? hasOurs : hasTheirs
                if desiredExists {
                    let flag = side == .current ? "--ours" : "--theirs"
                    try await runChecked([
                        "--literal-pathspecs", "checkout", flag, "--", path,
                    ])
                    try await runChecked([
                        "--literal-pathspecs", "add", "--", path,
                    ])
                } else {
                    try await runChecked([
                        "--literal-pathspecs", "rm", "-f", "--", path,
                    ])
                }
                resolved.append(path)
            } catch {
                if error is CancellationError {
                    throw error
                }
                if let gitError = error as? GitError {
                    switch gitError {
                    case .cancelled, .timedOut:
                        throw error
                    default:
                        break
                    }
                }
                failures.append(
                    ConflictResolutionFailure(path: path, message: Self.describeConflictError(error))
                )
            }
        }
        return ConflictResolutionOutcome(resolved: resolved, failures: failures)
    }

    /// Continues the current merge/rebase/cherry-pick/revert operation.
    func continueOperation() async throws {
        let conflicts = try await status().conflicts
        guard conflicts.isEmpty else {
            throw GitError.invalidOutput(
                command: "continue",
                detail: "仍有未解决的冲突文件：\(conflicts.count) 个"
            )
        }
        let operation = await operationState()
        let environment = [
            "GIT_EDITOR": "true",
            "GIT_SEQUENCE_EDITOR": "true",
        ]
        let options = GitRunOptions(environment: environment)
        switch operation {
        case .merging:
            try await runChecked(["merge", "--continue"], options: options)
        case .rebasing:
            try await runChecked(["rebase", "--continue"], options: options)
        case .cherryPicking:
            try await runChecked(["cherry-pick", "--continue"], options: options)
        case .reverting:
            try await runChecked(["revert", "--continue"], options: options)
        case .applying, .bisecting:
            throw GitError.invalidOutput(
                command: "continue",
                detail: "该操作不支持在 Knot 内继续，请在终端处理"
            )
        case .idle:
            throw GitError.invalidOutput(command: "continue", detail: "当前没有进行中的合并/变基操作")
        }
    }

    /// Aborts the current merge/rebase/cherry-pick/revert operation.
    func abortOperation() async throws {
        let operation = await operationState()
        switch operation {
        case .merging:
            try await runChecked(["merge", "--abort"])
        case .rebasing:
            try await runChecked(["rebase", "--abort"])
        case .cherryPicking:
            try await runChecked(["cherry-pick", "--abort"])
        case .reverting:
            try await runChecked(["revert", "--abort"])
        case .applying, .bisecting:
            throw GitError.invalidOutput(
                command: "abort",
                detail: "该操作不支持在 Knot 内中止，请在终端处理"
            )
        case .idle:
            throw GitError.invalidOutput(command: "abort", detail: "当前没有进行中的操作")
        }
    }

    private static func isSafeConflictPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), path != ".", path != ".." else {
            return false
        }
        return !path.split(separator: "/").contains("..")
    }

    private static func describeConflictError(_ error: Error) -> String {
        if let gitError = error as? GitError {
            return gitError.localizedDescription
        }
        return error.localizedDescription
    }
}
