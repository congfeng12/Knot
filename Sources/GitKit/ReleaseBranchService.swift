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

    /// 根据文件后缀推断默认的文件格式。
    public static func inferredKind(forPath path: String) -> Kind {
        switch (path as NSString).pathExtension.lowercased() {
        case "json", "jsonc", "json5":
            return .json
        case "yaml", "yml":
            return .yaml
        case "plist":
            return .plist
        default:
            return .regex
        }
    }

    /// 对应格式的默认字段名；正则模式默认需要用户框选生成。
    public static func defaultField(for kind: Kind) -> String {
        switch kind {
        case .json, .yaml: return "version"
        case .plist: return "CFBundleShortVersionString"
        case .regex: return ""
        }
    }

    /// 在文件内容中定位并替换版本号。返回更新后的完整文件内容。
    public func applying(to content: String, version: String) throws -> String {
        // 正则规则中的行首缩进和行尾空格可能参与匹配，不能裁剪；
        // JSON/YAML/Plist 的字段名则忽略首尾空白。
        let field: String
        switch kind {
        case .regex:
            field = fieldOrPattern
        case .json, .yaml, .plist:
            field = fieldOrPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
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
    case versionFileWriteFailed(String)
    case externalRepositoryDetached(String)
    case externalRepositoryPushFailed(path: String, detail: String)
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
        case .versionFileWriteFailed(let path):
            return "无法写入版本号文件：\(path)"
        case .externalRepositoryDetached(let path):
            return "版本文件所在项目处于分离 HEAD 状态，无法保存并推送：\(path)"
        case .externalRepositoryPushFailed(let path, let detail):
            return "版本文件所在项目保存或推送失败（\(path)）：\(detail)"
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
        commitMessage: String? = nil,
        credentialProvider: GitCredentialProvider? = nil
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
        // 发布分支可能已存在于远端且领先或分叉于本地；准备前先同步远端最新提交，
        // 避免本地生成的发布提交落后于远端而在推送时被 non-fast-forward 拒绝。
        let remoteTip = try await remoteReleaseBranchTip(
            branch: releaseBranch,
            credentialProvider: credentialProvider
        )
        let startRef: String
        var remoteTipToMerge: String?
        if localExists {
            let localTip = try await executor.output(
                ["rev-parse", "--verify", localRef],
                in: rootURL,
                options: GitRunOptions(timeout: 15)
            )
            if let remoteTip, remoteTip != localTip {
                if try await isAncestor(localTip, of: remoteTip) {
                    // 本地落后远端：直接以远端最新提交为起点。
                    startRef = remoteTip
                } else if try await isAncestor(remoteTip, of: localTip) {
                    // 本地已包含远端全部提交：以本地为起点即可快进推送。
                    startRef = localRef
                } else {
                    // 本地与远端口径分叉：先保留本地提交并合并远端提交。
                    startRef = localRef
                    remoteTipToMerge = remoteTip
                }
            } else {
                startRef = localRef
            }
        } else if let remoteTip {
            startRef = remoteTip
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
        let releaseCommitMessage = (commitMessage?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? "chore(release): \(version ?? releaseBranch)"
        var addedWorktree = false
        var externalBackups: [URL: Data] = [:]
        var externalRepositoryGroups: [ExternalVersionRepositoryGroup] = []
        var previousReleaseOID: String?
        var releaseNewOID: String?
        var didUpdateReleaseRef = false
        do {
            try await executor.runChecked(
                ["worktree", "add", "--detach", "--quiet", tempDirectory.path, startRef],
                in: rootURL,
                options: GitRunOptions(timeout: 120)
            )
            addedWorktree = true

            if let remoteTipToMerge {
                let remoteMerge = try await executor.run(
                    ["merge", "--no-edit", remoteTipToMerge],
                    in: tempDirectory,
                    options: GitRunOptions(timeout: 600)
                )
                guard remoteMerge.exitCode == 0 else {
                    await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: true)
                    addedWorktree = false
                    throw ReleaseBranchError.mergeFailed(remoteMerge.diagnosticText)
                }
            }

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
            if !versionRules.isEmpty {
                guard let version, !version.isEmpty else {
                    await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: true)
                    addedWorktree = false
                    throw GitError.invalidOutput(
                        command: "release",
                        detail: "缺少发布版本号"
                    )
                }
                let originalRootPath = rootURL
                    .standardizedFileURL
                    .resolvingSymlinksInPath()
                    .path
                let tempRootPath = tempDirectory
                    .standardizedFileURL
                    .resolvingSymlinksInPath()
                    .path

                func resolveTarget(_ rawPath: String) throws -> ReleaseVersionTarget {
                    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else {
                        throw ReleaseBranchError.invalidVersionRule(rawPath)
                    }
                    let expanded = (trimmed as NSString).expandingTildeInPath
                    if expanded.hasPrefix("/") {
                        let absolute = URL(fileURLWithPath: expanded).standardizedFileURL
                        let resolvedAbsolute = absolute
                            .resolvingSymlinksInPath()
                            .standardizedFileURL
                        if resolvedAbsolute.path.hasPrefix(originalRootPath + "/") {
                            let relative = String(
                                resolvedAbsolute.path.dropFirst(originalRootPath.count + 1)
                            )
                            let targetURL = URL(fileURLWithPath: tempRootPath)
                                .appendingPathComponent(relative)
                                .standardizedFileURL
                            guard targetURL.path.hasPrefix(tempRootPath + "/") else {
                                throw ReleaseBranchError.invalidVersionFilePath(trimmed)
                            }
                            return ReleaseVersionTarget(
                                url: targetURL,
                                worktreeRelativePath: relative,
                                displayPath: trimmed
                            )
                        }
                        return ReleaseVersionTarget(
                            url: absolute,
                            worktreeRelativePath: nil,
                            displayPath: trimmed
                        )
                    }
                    let targetURL = URL(fileURLWithPath: tempRootPath)
                        .appendingPathComponent(expanded)
                        .standardizedFileURL
                    guard targetURL.path.hasPrefix(tempRootPath + "/") else {
                        throw ReleaseBranchError.invalidVersionFilePath(trimmed)
                    }
                    let resolvedTarget = targetURL
                        .resolvingSymlinksInPath()
                        .standardizedFileURL
                    guard resolvedTarget.path.hasPrefix(tempRootPath + "/") else {
                        throw ReleaseBranchError.invalidVersionFilePath(trimmed)
                    }
                    return ReleaseVersionTarget(
                        url: targetURL,
                        worktreeRelativePath: expanded,
                        displayPath: trimmed
                    )
                }

                var pending: [String: PendingVersionWrite] = [:]
                var pendingOrder: [String] = []
                for rule in versionRules {
                    let target = try resolveTarget(rule.filePath)
                    let pathKey = target.url.path
                    let baseContent: String
                    let originalContent: String
                    let originalData: Data
                    if let existing = pending[pathKey] {
                        baseContent = existing.newContent
                        originalContent = existing.originalContent
                        originalData = existing.originalData
                    } else {
                        guard FileManager.default.fileExists(atPath: target.url.path) else {
                            throw ReleaseBranchError.versionFileMissing(
                                rule.filePath.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                        }
                        guard let data = try? Data(contentsOf: target.url),
                              let content = String(data: data, encoding: .utf8) else {
                            throw ReleaseBranchError.versionFileUnreadable(
                                rule.filePath.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                        }
                        baseContent = content
                        originalContent = content
                        originalData = data
                    }
                    let updated = try rule.applying(to: baseContent, version: version)
                    if let existing = pending[pathKey] {
                        if updated != existing.newContent {
                            var changed = existing
                            changed.newContent = updated
                            pending[pathKey] = changed
                        }
                    } else if updated != originalContent {
                        pendingOrder.append(pathKey)
                        pending[pathKey] = PendingVersionWrite(
                            target: target,
                            originalContent: originalContent,
                            originalData: originalData,
                            newContent: updated
                        )
                    }
                }

                let changedUpdates = pendingOrder
                    .compactMap { pending[$0] }
                    .filter { $0.newContent != $0.originalContent }

                for update in changedUpdates {
                    guard let data = update.newContent.data(using: .utf8) else {
                        throw ReleaseBranchError.versionFileWriteFailed(update.target.displayPath)
                    }
                    if update.target.worktreeRelativePath == nil {
                        externalBackups[update.target.url] = update.originalData
                        if let externalRepo = try? await GitRepository.open(
                            at: update.target.url.deletingLastPathComponent(),
                            executor: executor
                        ) {
                            let repoRootPath = externalRepo.rootURL
                                .standardizedFileURL
                                .resolvingSymlinksInPath()
                                .path
                            let filePath = update.target.url
                                .standardizedFileURL
                                .resolvingSymlinksInPath()
                                .path
                            if filePath.hasPrefix(repoRootPath + "/") {
                                let relativePath = String(
                                    filePath.dropFirst(repoRootPath.count + 1)
                                )
                                if let index = externalRepositoryGroups.firstIndex(where: {
                                    $0.rootPath == repoRootPath
                                }) {
                                    if !externalRepositoryGroups[index].relativePaths.contains(relativePath) {
                                        externalRepositoryGroups[index].relativePaths.append(relativePath)
                                    }
                                } else {
                                    let branch: String
                                    do {
                                        branch = try await externalRepo.output(
                                            ["symbolic-ref", "--short", "HEAD"]
                                        )
                                    } catch {
                                        throw ReleaseBranchError.externalRepositoryDetached(
                                            update.target.displayPath
                                        )
                                    }
                                    guard !branch.isEmpty else {
                                        throw ReleaseBranchError.externalRepositoryDetached(
                                            update.target.displayPath
                                        )
                                    }
                                    let previousHead = try await externalRepo.output(
                                        ["rev-parse", "HEAD"]
                                    )
                                    externalRepositoryGroups.append(
                                        ExternalVersionRepositoryGroup(
                                            repository: externalRepo,
                                            rootPath: repoRootPath,
                                            repositoryRootURL: externalRepo.rootURL,
                                            branch: branch,
                                            previousHead: previousHead,
                                            relativePaths: [relativePath],
                                            displayPath: update.target.displayPath
                                        )
                                    )
                                }
                            }
                        }
                    }
                    do {
                        try data.write(to: update.target.url, options: .atomic)
                    } catch {
                        throw ReleaseBranchError.versionFileWriteFailed(update.target.displayPath)
                    }
                }
                updatedFiles = changedUpdates.map(\.target.displayPath)

                let worktreePaths = changedUpdates.compactMap(\.target.worktreeRelativePath)
                if !worktreePaths.isEmpty {
                    var addArguments = ["add", "--"]
                    addArguments.append(contentsOf: worktreePaths)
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
                let commit = try await executor.run(
                    ["commit", "-m", releaseCommitMessage],
                    in: tempDirectory,
                    options: GitRunOptions(timeout: 120)
                )
                guard commit.exitCode == 0 else {
                    throw GitError.commandFailed(
                        arguments: ["commit", "-m", releaseCommitMessage],
                        exitCode: commit.exitCode,
                        message: commit.diagnosticText
                    )
                }
            }

            let newOID = try await executor.output(
                ["rev-parse", "HEAD"],
                in: tempDirectory
            )
            releaseNewOID = newOID
            let message = "knot: release \(releaseBranch)"
            if localExists {
                let oldOID = try await executor.output(["rev-parse", localRef], in: rootURL)
                previousReleaseOID = oldOID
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
            didUpdateReleaseRef = true
            if !externalRepositoryGroups.isEmpty {
                try await commitAndPushExternalRepositories(
                    externalRepositoryGroups,
                    commitMessage: releaseCommitMessage,
                    credentialProvider: credentialProvider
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
            if didUpdateReleaseRef, let newOID = releaseNewOID {
                if let previousReleaseOID {
                    _ = try? await executor.run(
                        ["update-ref", localRef, previousReleaseOID, newOID],
                        in: rootURL,
                        options: GitRunOptions(timeout: 60)
                    )
                } else {
                    _ = try? await executor.run(
                        ["update-ref", "-d", localRef, newOID],
                        in: rootURL,
                        options: GitRunOptions(timeout: 60)
                    )
                }
            }
            for (url, originalData) in externalBackups {
                try? originalData.write(to: url, options: .atomic)
            }
            if addedWorktree {
                await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: true)
            }
            try? FileManager.default.removeItem(at: tempDirectory)
            throw error
        }
    }
}

private struct ReleaseVersionTarget {
    let url: URL
    let worktreeRelativePath: String?
    let displayPath: String
}

private struct PendingVersionWrite {
    let target: ReleaseVersionTarget
    let originalContent: String
    let originalData: Data
    var newContent: String
}

public extension GitRepository {
    /// 测试环境发布第一步：确保本地测试分支存在（缺失时从远端跟踪分支创建），
    /// 然后从 upstream 拉取并快进到最新；不会切换当前分支。
    func prepareTestBranch(
        name: String,
        progress: (@Sendable (String) -> Void)? = nil,
        credentialProvider: GitCredentialProvider? = nil
    ) async throws {
        try BranchName.validate(name)
        try await BranchName.gitCheck(name, repository: self)
        if let path = try await worktreeBranchCheckout(branch: name), !path.isEmpty {
            throw GitError.invalidOutput(
                command: "pull",
                detail: "测试分支 \(name) 已在工作区（\(path)）中检出，请切换到发布分支后再发布到测试环境。"
            )
        }
        _ = try await listWorktreesPruningStale()
        let localRef = "refs/heads/\(name)"
        if !(try await refExists(localRef)) {
            let result = try await executor.run(
                ["for-each-ref", "--format=%(refname)", "refs/remotes"],
                in: rootURL,
                options: GitRunOptions(timeout: 15)
            )
            guard result.exitCode == 0 else {
                throw GitError.commandFailed(
                    arguments: ["for-each-ref", "--format=%(refname)", "refs/remotes"],
                    exitCode: result.exitCode,
                    message: result.stderrString
                )
            }
            let suffix = "/\(name)"
            let candidates = result.stdoutString
                .split(separator: "\n")
                .map(String.init)
                .filter { $0.hasSuffix(suffix) && !$0.hasSuffix("/HEAD") }
            let preferred = "refs/remotes/origin/\(name)"
            guard let remoteRef = candidates.first(where: { $0 == preferred }) ?? candidates.first else {
                throw GitError.invalidOutput(
                    command: "pull",
                    detail: "找不到本地或远端的测试分支：\(name)"
                )
            }
            let create = try await executor.run(
                ["branch", "--track", name, remoteRef],
                in: rootURL,
                options: GitRunOptions(timeout: 60)
            )
            guard create.exitCode == 0 else {
                throw GitError.commandFailed(
                    arguments: ["branch", "--track", name, remoteRef],
                    exitCode: create.exitCode,
                    message: create.diagnosticText
                )
            }
        }
        try await fastForwardToUpstream(
            branch: name,
            progress: progress,
            credentialProvider: credentialProvider
        )
    }
}

private struct ExternalVersionRepositoryGroup {
    let repository: GitRepository
    let rootPath: String
    let repositoryRootURL: URL
    let branch: String
    let previousHead: String
    var relativePaths: [String]
    let displayPath: String
}

private struct ExternalVersionRepositoryRollback {
    let repositoryRootURL: URL
    let branch: String
    let previousHead: String
    let commitOID: String
    let relativePaths: [String]
}

private extension GitRepository {
    /// 将外部项目（其他本地仓库）的版本文件修改保存为提交并推送；
    /// 失败时回滚已经创建的本地提交，交由外层恢复文件内容与发布分支。
    func commitAndPushExternalRepositories(
        _ groups: [ExternalVersionRepositoryGroup],
        commitMessage: String,
        credentialProvider: GitCredentialProvider? = nil
    ) async throws {
        var rollbacks: [ExternalVersionRepositoryRollback] = []
        var committedGroups: [ExternalVersionRepositoryGroup] = []
        var hardResetRoots: Set<String> = []
        do {
            for group in groups {
                var addArguments = ["add", "--"]
                addArguments.append(contentsOf: group.relativePaths)
                let add = try await group.repository.run(
                    addArguments,
                    options: GitRunOptions(timeout: 60)
                )
                guard add.exitCode == 0 else {
                    throw ReleaseBranchError.externalRepositoryPushFailed(
                        path: group.displayPath,
                        detail: add.diagnosticText
                    )
                }
                var diffArguments = ["diff", "--cached", "--quiet", "--"]
                diffArguments.append(contentsOf: group.relativePaths)
                let diff = try await group.repository.run(
                    diffArguments,
                    options: GitRunOptions(timeout: 60)
                )
                if diff.exitCode == 1 {
                    var commitArguments = ["commit", "-m", commitMessage, "--"]
                    commitArguments.append(contentsOf: group.relativePaths)
                    let commit = try await group.repository.run(
                        commitArguments,
                        options: GitRunOptions(timeout: 120)
                    )
                    guard commit.exitCode == 0 else {
                        throw ReleaseBranchError.externalRepositoryPushFailed(
                            path: group.displayPath,
                            detail: commit.diagnosticText
                        )
                    }
                    let newOID = try await group.repository.output(["rev-parse", "HEAD"])
                    rollbacks.append(
                        ExternalVersionRepositoryRollback(
                            repositoryRootURL: group.repositoryRootURL,
                            branch: group.branch,
                            previousHead: group.previousHead,
                            commitOID: newOID,
                            relativePaths: group.relativePaths
                        )
                    )
                    committedGroups.append(group)
                } else if diff.exitCode != 0 {
                    throw ReleaseBranchError.externalRepositoryPushFailed(
                        path: group.displayPath,
                        detail: diff.diagnosticText
                    )
                }
            }
            // 推送前先将外部项目分支同步到远端最新提交；本地版本提交会自动
            // 变基到远端新提交之上，避免非快进推送被远端拒绝。
            for group in committedGroups {
                do {
                    let target = try await group.repository.resolvePullTarget(for: group.branch)
                    do {
                        try await group.repository.fetchRemoteBranch(
                            remote: target.remote,
                            remoteBranch: target.remoteBranch,
                            credentialProvider: credentialProvider
                        )
                    } catch {
                        if Self.isMissingRemoteReference(error) {
                            continue
                        }
                        throw error
                    }
                    let trackingRef = "refs/remotes/\(target.remote)/\(target.remoteBranch)"
                    let upstreamTip = try await group.repository.output(
                        ["rev-parse", "--verify", trackingRef]
                    )
                    let currentHead = try await group.repository.output(
                        ["rev-parse", "HEAD"]
                    )
                    if upstreamTip == currentHead { continue }
                    let ancestor = try await group.repository.run(
                        ["merge-base", "--is-ancestor", upstreamTip, currentHead],
                        options: GitRunOptions(timeout: 30)
                    )
                    if ancestor.exitCode == 0 { continue }
                    guard ancestor.exitCode == 1 else {
                        throw GitError.commandFailed(
                            arguments: ["merge-base", "--is-ancestor", upstreamTip, currentHead],
                            exitCode: ancestor.exitCode,
                            message: ancestor.stderrString
                        )
                    }
                    let dirty = try await group.repository.output(
                        ["status", "--porcelain", "--untracked-files=no"]
                    )
                    guard dirty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw ReleaseBranchError.externalRepositoryPushFailed(
                            path: group.displayPath,
                            detail: "远端分支已有新提交；自动变基前请先提交或暂存外部项目的本地改动。"
                        )
                    }
                    let rebase = try await group.repository.run(
                        ["rebase", upstreamTip],
                        options: GitRunOptions(timeout: 300)
                    )
                    guard rebase.exitCode == 0 else {
                        _ = try? await group.repository.run(
                            ["rebase", "--abort"],
                            options: GitRunOptions(timeout: 60)
                        )
                        throw ReleaseBranchError.externalRepositoryPushFailed(
                            path: group.displayPath,
                            detail: "远端分支已有新提交，自动变基失败：\(rebase.diagnosticText)"
                        )
                    }
                    hardResetRoots.insert(Self.canonicalPath(group.repositoryRootURL))
                } catch {
                    if let pushError = error as? ReleaseBranchError {
                        throw pushError
                    }
                    throw ReleaseBranchError.externalRepositoryPushFailed(
                        path: group.displayPath,
                        detail: (error as? LocalizedError)?.errorDescription
                            ?? error.localizedDescription
                    )
                }
            }
            for group in committedGroups {
                do {
                    let credential: GitHTTPCredential?
                    if let credentialProvider,
                       let url = try? await group.repository.pushRemoteURL(for: group.branch) {
                        credential = await credentialProvider(url)
                    } else {
                        credential = nil
                    }
                    try await group.repository.push(
                        branch: group.branch,
                        setUpstream: true,
                        credential: credential
                    )
                } catch {
                    throw ReleaseBranchError.externalRepositoryPushFailed(
                        path: group.displayPath,
                        detail: (error as? LocalizedError)?.errorDescription
                            ?? error.localizedDescription
                    )
                }
            }
        } catch {
            for rollback in rollbacks.reversed() {
                if hardResetRoots.contains(Self.canonicalPath(rollback.repositoryRootURL)) {
                    _ = try? await executor.run(
                        ["reset", "--hard", rollback.previousHead],
                        in: rollback.repositoryRootURL,
                        options: GitRunOptions(timeout: 60)
                    )
                    continue
                }
                _ = try? await executor.run(
                    ["update-ref", "refs/heads/\(rollback.branch)", rollback.previousHead, rollback.commitOID],
                    in: rollback.repositoryRootURL,
                    options: GitRunOptions(timeout: 60)
                )
                var resetArguments = ["reset", "-q", rollback.previousHead, "--"]
                resetArguments.append(contentsOf: rollback.relativePaths)
                _ = try? await executor.run(
                    resetArguments,
                    in: rollback.repositoryRootURL,
                    options: GitRunOptions(timeout: 60)
                )
            }
            throw error
        }
    }

    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func isMissingRemoteReference(_ error: Error) -> Bool {
        let text = ((error as? LocalizedError)?.errorDescription
            ?? error.localizedDescription).lowercased()
        return text.contains("couldn't find remote ref")
            || text.contains("could not find remote ref")
            || text.contains("remote ref does not exist")
    }

    /// 拉取发布分支对应的远端引用并返回最新提交；远端尚不存在该分支时返回 nil。
    func remoteReleaseBranchTip(
        branch: String,
        credentialProvider: GitCredentialProvider?
    ) async throws -> String? {
        guard let target = try? await resolvePullTarget(for: branch) else { return nil }
        let trackingRef = "refs/remotes/\(target.remote)/\(target.remoteBranch)"
        do {
            try await fetchRemoteBranch(
                remote: target.remote,
                remoteBranch: target.remoteBranch,
                credentialProvider: credentialProvider
            )
        } catch {
            guard Self.isMissingRemoteReference(error) else { throw error }
            return nil
        }
        guard try await refExists(trackingRef) else { return nil }
        let tip = try await executor.output(
            ["rev-parse", "--verify", trackingRef],
            in: rootURL,
            options: GitRunOptions(timeout: 15)
        )
        return tip.isEmpty ? nil : tip
    }

    func isAncestor(_ ancestor: String, of descendant: String) async throws -> Bool {
        let result = try await executor.run(
            ["merge-base", "--is-ancestor", ancestor, descendant],
            in: rootURL,
            options: GitRunOptions(timeout: 30)
        )
        if result.exitCode == 0 { return true }
        if result.exitCode == 1 { return false }
        throw GitError.commandFailed(
            arguments: ["merge-base", "--is-ancestor", ancestor, descendant],
            exitCode: result.exitCode,
            message: result.stderrString
        )
    }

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
