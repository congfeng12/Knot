import Foundation

/// 一键发布时用于替换版本号的单个文件规则。
public struct ReleaseVersionFileRule: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case json
        case yaml
        case plist
        case regex
    }

    public let id: UUID
    public var filePath: String
    public var kind: Kind
    public var fieldOrPattern: String

    public init(
        id: UUID = UUID(),
        filePath: String,
        kind: Kind,
        fieldOrPattern: String
    ) {
        self.id = id
        self.filePath = filePath
        self.kind = kind
        self.fieldOrPattern = fieldOrPattern
    }

    /// 在文件内容中定位并替换版本号。返回更新后的完整文件内容。
    public func applying(to content: String, version: String) throws -> String {
        let field = fieldOrPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !field.isEmpty else {
            throw ReleaseBranchError.invalidVersionRule(filePath)
        }
        let pattern: String
        let options: NSRegularExpression.Options
        let replacementEscape: (String) -> String
        switch kind {
        case .json:
            let escapedKey = NSRegularExpression.escapedPattern(for: field)
            pattern = "\"(\(escapedKey))\"\\s*:\\s*\"([^\"]*)\""
            options = []
            replacementEscape = { value in
                value
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
            }
        case .yaml:
            let escapedKey = NSRegularExpression.escapedPattern(for: field)
            pattern = "^([ \\t]*\(escapedKey)[ \\t]*:[ \\t]*[\"']?)([^\\s\"'#]+)([\"']?[ \\t]*(?:#.*)?$)"
            options = [.anchorsMatchLines]
            replacementEscape = { $0 }
        case .plist:
            let escapedKey = NSRegularExpression.escapedPattern(for: field)
            pattern = "(<key>\\s*\(escapedKey)\\s*</key>\\s*<string>)([^<]*)(</string>)"
            options = []
            replacementEscape = { value in
                value
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
            }
        case .regex:
            pattern = field
            options = []
            replacementEscape = { $0 }
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            throw ReleaseBranchError.invalidVersionRule(filePath)
        }
        let ns = content as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: content, range: range) else {
            throw ReleaseBranchError.versionFieldNotFound(
                filePath: filePath,
                field: field
            )
        }
        let valueRange: NSRange
        switch kind {
        case .json, .yaml, .plist:
            // JSON uses capture 1 = key and capture 2 = value; YAML/plist
            // use capture 1 = prefix, capture 2 = value, capture 3 = suffix.
            valueRange = match.range(at: 2)
        case .regex:
            guard match.numberOfRanges >= 2 else {
                throw ReleaseBranchError.invalidVersionRule(filePath)
            }
            valueRange = match.range(at: 1)
        }
        guard valueRange.location != NSNotFound else {
            throw ReleaseBranchError.versionFieldNotFound(
                filePath: filePath,
                field: field
            )
        }
        let mutable = NSMutableString(string: content)
        mutable.replaceCharacters(
            in: valueRange,
            with: replacementEscape(version)
        )
        return mutable as String
    }
}

/// 发布分支操作失败原因。
public enum ReleaseBranchError: Error, LocalizedError, Sendable {
    case invalidVersionRule(String)
    case invalidVersionFilePath(String)
    case versionFileMissing(String)
    case versionFileUnreadable(String)
    case versionFieldNotFound(filePath: String, field: String)
    case releaseBranchCheckedOut(String)
    case baseBranchMissing(String)
    case startPointMissing(String)
    case mergeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidVersionRule(let path):
            return "版本号规则无效：\(path) 的字段名或匹配正则不能为空且必须包含捕获组。"
        case .invalidVersionFilePath(let path):
            return "版本号文件路径越出仓库范围：\(path)"
        case .versionFileMissing(let path):
            return "找不到版本号文件：\(path)"
        case .versionFileUnreadable(let path):
            return "版本号文件不是 UTF-8 文本：\(path)"
        case .versionFieldNotFound(let filePath, let field):
            return "在 \(filePath) 中找不到字段或匹配内容：\(field)"
        case .releaseBranchCheckedOut(let branch):
            return "发布分支 \(branch) 已在工作区中检出，请切换到其他分支或使用独立工作树重试。"
        case .baseBranchMissing(let branch):
            return "找不到发布基线分支：\(branch)"
        case .startPointMissing(let ref):
            return "找不到远端发布分支：\(ref)"
        case .mergeFailed(let message):
            return "合并到发布分支失败：\(message)"
        }
    }
}

/// 发布分支准备结果。
public struct ReleaseBranchOperationResult: Sendable, Equatable {
    public let releaseBranch: String
    public let createdBranch: Bool
    public let updatedFiles: [String]
    public let commitOID: String

    public init(
        releaseBranch: String,
        createdBranch: Bool,
        updatedFiles: [String],
        commitOID: String
    ) {
        self.releaseBranch = releaseBranch
        self.createdBranch = createdBranch
        self.updatedFiles = updatedFiles
        self.commitOID = commitOID
    }
}

public extension GitRepository {
    /// 将 `source` 合并到 `releaseBranch`，可选替换版本号文件并提交；
    /// 操作在临时 detached worktree 中完成，失败时不会改动任何已有分支，
    /// 也不会触碰用户当前检出的工作区。
    func mergeIntoReleaseBranch(
        source: String,
        releaseBranch: String,
        baseBranch: String,
        startPoint: String? = nil,
        version: String? = nil,
        versionRules: [ReleaseVersionFileRule] = [],
        commitMessage: String? = nil
    ) async throws -> ReleaseBranchOperationResult {
        try BranchName.validate(source)
        try BranchName.validate(releaseBranch)
        try await BranchName.gitCheck(releaseBranch, repository: self)
        guard source != releaseBranch else {
            throw GitError.invalidOutput(
                command: "release",
                detail: "来源分支与发布分支相同：\(source)"
            )
        }
        if let path = try await worktreeBranchCheckout(branch: releaseBranch), !path.isEmpty {
            throw ReleaseBranchError.releaseBranchCheckedOut(releaseBranch)
        }
        _ = try await listWorktreesPruningStale()

        let localRef = "refs/heads/\(releaseBranch)"
        let localExists = try await refExists(localRef)
        let startRef: String
        if localExists {
            startRef = localRef
        } else if let startPoint, !startPoint.isEmpty {
            guard try await refExists(startPoint) else {
                throw ReleaseBranchError.startPointMissing(startPoint)
            }
            startRef = startPoint
        } else {
            guard let resolved = try await resolveBaseBranchRef(baseBranch) else {
                throw ReleaseBranchError.baseBranchMissing(baseBranch)
            }
            startRef = resolved
        }

        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-release-\(UUID().uuidString)", isDirectory: true)
        var addedWorktree = false
        do {
            try await executor.runChecked(
                ["worktree", "add", "--detach", "--quiet", tempDirectory.path, startRef],
                in: rootURL,
                options: GitRunOptions(timeout: 120)
            )
            addedWorktree = true

            let merge = try await executor.run(
                ["merge", "--no-edit", source],
                in: tempDirectory,
                options: GitRunOptions(timeout: 600)
            )
            guard merge.exitCode == 0 else {
                await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: true)
                addedWorktree = false
                throw ReleaseBranchError.mergeFailed(merge.diagnosticText)
            }

            var updatedFiles: [String] = []
            var seenPaths = Set<String>()
            if !versionRules.isEmpty {
                guard let version, !version.isEmpty else {
                    await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: true)
                    addedWorktree = false
                    throw GitError.invalidOutput(
                        command: "release",
                        detail: "缺少发布版本号"
                    )
                }
                for rule in versionRules {
                    let relativePath = rule.filePath
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !relativePath.isEmpty else {
                        throw ReleaseBranchError.invalidVersionRule(rule.filePath)
                    }
                    let fileURL = tempDirectory
                        .appendingPathComponent(relativePath)
                        .standardizedFileURL
                    let rootPath = tempDirectory.standardizedFileURL.path
                    guard fileURL.path.hasPrefix(rootPath + "/") else {
                        throw ReleaseBranchError.invalidVersionFilePath(relativePath)
                    }
                    guard FileManager.default.fileExists(atPath: fileURL.path) else {
                        throw ReleaseBranchError.versionFileMissing(relativePath)
                    }
                    guard let data = try? Data(contentsOf: fileURL),
                          let content = String(data: data, encoding: .utf8) else {
                        throw ReleaseBranchError.versionFileUnreadable(relativePath)
                    }
                    let updated = try rule.applying(to: content, version: version)
                    if updated != content {
                        try updated.write(to: fileURL, atomically: true, encoding: .utf8)
                        if seenPaths.insert(relativePath).inserted {
                            updatedFiles.append(relativePath)
                        }
                    }
                }
                if !updatedFiles.isEmpty {
                    var addArguments = ["add", "--"]
                    addArguments.append(contentsOf: updatedFiles)
                    let add = try await executor.run(
                        addArguments,
                        in: tempDirectory,
                        options: GitRunOptions(timeout: 60)
                    )
                    guard add.exitCode == 0 else {
                        throw GitError.commandFailed(
                            arguments: addArguments,
                            exitCode: add.exitCode,
                            message: add.diagnosticText
                        )
                    }
                }
            }

            let diff = try await executor.run(
                ["diff", "--cached", "--quiet"],
                in: tempDirectory,
                options: GitRunOptions(timeout: 60)
            )
            let hasStagedChanges: Bool
            if diff.exitCode == 0 {
                hasStagedChanges = false
            } else if diff.exitCode == 1 {
                hasStagedChanges = true
            } else {
                throw GitError.commandFailed(
                    arguments: ["diff", "--cached", "--quiet"],
                    exitCode: diff.exitCode,
                    message: diff.diagnosticText
                )
            }
            if hasStagedChanges {
                let message = (commitMessage?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                    $0.isEmpty ? nil : $0
                } ?? "chore(release): \(version ?? releaseBranch)"
                let commit = try await executor.run(
                    ["commit", "-m", message],
                    in: tempDirectory,
                    options: GitRunOptions(timeout: 120)
                )
                guard commit.exitCode == 0 else {
                    throw GitError.commandFailed(
                        arguments: ["commit", "-m", message],
                        exitCode: commit.exitCode,
                        message: commit.diagnosticText
                    )
                }
            }

            let newOID = try await executor.output(
                ["rev-parse", "HEAD"],
                in: tempDirectory
            )
            let message = "knot: release \(releaseBranch)"
            if localExists {
                let oldOID = try await executor.output(["rev-parse", localRef], in: rootURL)
                _ = try await executor.runChecked(
                    ["update-ref", "-m", message, localRef, newOID, oldOID],
                    in: rootURL,
                    options: GitRunOptions(timeout: 60)
                )
            } else {
                _ = try await executor.runChecked(
                    ["update-ref", "-m", message, localRef, newOID],
                    in: rootURL,
                    options: GitRunOptions(timeout: 60)
                )
            }
            await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: false)
            addedWorktree = false
            return ReleaseBranchOperationResult(
                releaseBranch: releaseBranch,
                createdBranch: !localExists,
                updatedFiles: updatedFiles,
                commitOID: newOID
            )
        } catch {
            if addedWorktree {
                await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: true)
            }
            try? FileManager.default.removeItem(at: tempDirectory)
            throw error
        }
    }
}

private extension GitRepository {
    func refExists(_ ref: String) async throws -> Bool {
        let result = try await executor.run(
            ["rev-parse", "--verify", "--quiet", ref],
            in: rootURL,
            options: GitRunOptions(timeout: 15)
        )
        if result.exitCode == 0 {
            return !result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if result.exitCode == 1 { return false }
        throw GitError.commandFailed(
            arguments: ["rev-parse", "--verify", "--quiet", ref],
            exitCode: result.exitCode,
            message: result.stderrString
        )
    }

    func resolveBaseBranchRef(_ baseBranch: String) async throws -> String? {
        let base = baseBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return nil }
        let candidates = [
            "refs/heads/\(base)",
            "refs/remotes/\(base)",
            "refs/remotes/origin/\(base)",
        ]
        for candidate in candidates where try await refExists(candidate) {
            return candidate
        }
        // 兼容非 origin 远端名称：查找匹配后缀的远端跟踪分支。
        let result = try await executor.run(
            ["for-each-ref", "--format=%(refname)", "refs/remotes"],
            in: rootURL,
            options: GitRunOptions(timeout: 15)
        )
        guard result.exitCode == 0 else { return nil }
        let suffix = "/\(base)"
        return result.stdoutString
            .split(separator: "\n")
            .map(String.init)
            .first { $0.hasSuffix(suffix) && !$0.hasSuffix("/HEAD") }
    }

    func cleanupReleaseWorktree(directory: URL, abortMerge: Bool) async {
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
}
