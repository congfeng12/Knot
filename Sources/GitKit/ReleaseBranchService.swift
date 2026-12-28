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
    /// 设置页展示与节点摘要使用的自定义名称；留空时回退为文件路径尾部。
    public var displayName: String

    public init(
        id: UUID = UUID(),
        filePath: String,
        kind: Kind,
        fieldOrPattern: String,
        displayName: String = ""
    ) {
        self.id = id
        self.filePath = filePath
        self.kind = kind
        self.fieldOrPattern = fieldOrPattern
        self.displayName = displayName
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case filePath
        case kind
        case fieldOrPattern
        case displayName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let decodedPath = try container.decodeIfPresent(String.self, forKey: .filePath) ?? ""
        filePath = decodedPath
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind)
            ?? Self.inferredKind(forPath: decodedPath)
        fieldOrPattern = try container.decodeIfPresent(String.self, forKey: .fieldOrPattern) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(filePath, forKey: .filePath)
        try container.encode(kind, forKey: .kind)
        try container.encode(fieldOrPattern, forKey: .fieldOrPattern)
        try container.encode(displayName, forKey: .displayName)
    }

    /// 设置页和节点摘要展示的短路径：只保留末尾最多三个路径组件。
    public static func compactPath(_ raw: String, maxComponents: Int = 3) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let isAbsolute = trimmed.hasPrefix("/")
        let components = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard !components.isEmpty else { return trimmed }
        let limit = max(1, maxComponents)
        if components.count <= limit {
            return isAbsolute ? "/" + components.joined(separator: "/") : components.joined(separator: "/")
        }
        return "…/" + components.suffix(limit).joined(separator: "/")
    }

    public var compactFilePath: String {
        Self.compactPath(filePath)
    }

    /// 自定义名称优先；未命名时显示路径尾部。
    public var displayTitle: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let compact = compactFilePath
        return compact.isEmpty ? "—" : compact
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

    /// 从已选文件内容中自动识别版本号字段或正则模式，用于选择文件后自动生成规则。
    public static func detectedConfiguration(
        filePath: String,
        content: String
    ) -> (kind: Kind, fieldOrPattern: String)? {
        let kind = inferredKind(forPath: filePath)
        switch kind {
        case .json:
            if let key = firstMatch(pattern: "\"([A-Za-z0-9_.-]*version[A-Za-z0-9_.-]*)\"\\s*:\\s*\"([^\"]+)\"", in: content, capture: 1) {
                return (.json, key)
            }
            return nil
        case .yaml:
            // Kustomize 使用 images[].newTag 记录镜像版本，优先于普通 version 字段识别。
            if let key = firstMatch(pattern: "^[ \\t]*(newTag)[ \\t]*:[ \\t]*[\"']?([^\\s\"'#]+)", in: content, capture: 1) {
                return (.yaml, key)
            }
            if let key = firstMatch(pattern: "^[ \\t]*([A-Za-z0-9_.-]*version[A-Za-z0-9_.-]*)[ \\t]*:[ \\t]*[\"']?([^\\s\"'#]+)", in: content, capture: 1) {
                return (.yaml, key)
            }
            return nil
        case .plist:
            if let key = firstMatch(pattern: "<key>\\s*([^<]*version[^<]*)\\s*</key>\\s*<string>([^<]+)</string>", in: content, capture: 1) {
                return (.plist, key.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return nil
        case .regex:
            // Maven/Gradle 风格：先移除 parent 块，再匹配项目 artifactId 紧随其后的版本号，
            // 避免误把 parent.version 当成项目版本。
            let withoutParent = content.replacingOccurrences(
                of: "<parent>[\\s\\S]*?</parent>",
                with: "",
                options: .regularExpression
            )
            if let match = firstMatchAndRange(
                pattern: "<artifactId>([^<]+)</artifactId>\\s*<version>([^<]+)</version>",
                in: withoutParent,
                capture: 2
            ), !match.value.isEmpty,
               let artifact = match.key?.trimmingCharacters(in: .whitespacesAndNewlines),
               !artifact.isEmpty {
                let escapedArtifact = NSRegularExpression.escapedPattern(for: artifact)
                return (
                    .regex,
                    "<artifactId>\(escapedArtifact)</artifactId>\\s*<version>([^<]+)</version>"
                )
            }
            if let match = firstMatchAndRange(
                pattern: "^[ \\t]*([A-Za-z0-9_.-]*version[A-Za-z0-9_.-]*)[ \\t]*[=:][ \\t]*[\"']?([^\\s\"'#,]+)",
                in: content,
                capture: 2
            ), !match.value.isEmpty {
                let key = match.key ?? "version"
                return (.regex, "^[ \\t]*\(NSRegularExpression.escapedPattern(for: key))[ \\t]*[=:][ \\t]*[\"']?([^\\s\"'#,]+)")
            }
            return nil
        }
    }

    /// 读取文件中当前命中的版本号文本，不修改内容。
    public func readingVersion(from content: String) throws -> String {
        let (regex, valueCaptureIndex) = try compiledMatcher()
        let ns = content as NSString
        guard let match = regex.firstMatch(
            in: content,
            range: NSRange(location: 0, length: ns.length)
        ) else {
            throw ReleaseBranchError.versionFieldNotFound(
                filePath: filePath,
                field: normalizedField
            )
        }
        guard match.numberOfRanges > valueCaptureIndex else {
            throw ReleaseBranchError.invalidVersionRule(filePath)
        }
        let range = match.range(at: valueCaptureIndex)
        guard range.location != NSNotFound else {
            throw ReleaseBranchError.versionFieldNotFound(
                filePath: filePath,
                field: normalizedField
            )
        }
        return ns.substring(with: range)
    }

    /// 返回当前规则在文件内容中命中的版本号值范围（UTF-16）。
    public func matchedValueRange(in content: String) -> NSRange? {
        guard let (regex, valueCaptureIndex) = try? compiledMatcher() else { return nil }
        let ns = content as NSString
        guard let match = regex.firstMatch(
            in: content,
            range: NSRange(location: 0, length: ns.length)
        ), match.numberOfRanges > valueCaptureIndex else {
            return nil
        }
        let range = match.range(at: valueCaptureIndex)
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        return range
    }

    /// 在文件内容中定位并替换版本号。返回更新后的完整文件内容。
    public func applying(to content: String, version: String) throws -> String {
        let (regex, valueCaptureIndex) = try compiledMatcher()
        let ns = content as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: content, range: range) else {
            throw ReleaseBranchError.versionFieldNotFound(
                filePath: filePath,
                field: normalizedField
            )
        }
        guard match.numberOfRanges > valueCaptureIndex else {
            throw ReleaseBranchError.invalidVersionRule(filePath)
        }
        let valueRange = match.range(at: valueCaptureIndex)
        guard valueRange.location != NSNotFound else {
            throw ReleaseBranchError.versionFieldNotFound(
                filePath: filePath,
                field: normalizedField
            )
        }
        let mutable = NSMutableString(string: content)
        mutable.replaceCharacters(
            in: valueRange,
            with: Self.replacementValue(version, kind: kind)
        )
        return mutable as String
    }

    private var normalizedField: String {
        switch kind {
        case .regex:
            return fieldOrPattern
        case .json, .yaml, .plist:
            return fieldOrPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func compiledMatcher() throws -> (NSRegularExpression, Int) {
        let field = normalizedField
        guard !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReleaseBranchError.invalidVersionRule(filePath)
        }
        let pattern: String
        let options: NSRegularExpression.Options
        let valueCaptureIndex: Int
        switch kind {
        case .json:
            let escapedKey = NSRegularExpression.escapedPattern(for: field)
            pattern = "\"(\(escapedKey))\"\\s*:\\s*\"([^\"]*)\""
            options = []
            valueCaptureIndex = 2
        case .yaml:
            let escapedKey = NSRegularExpression.escapedPattern(for: field)
            pattern = "^([ \\t]*\(escapedKey)[ \\t]*:[ \\t]*[\"']?)([^\\s\"'#]+)([\"']?[ \\t]*(?:#.*)?$)"
            options = [.anchorsMatchLines]
            valueCaptureIndex = 2
        case .plist:
            let escapedKey = NSRegularExpression.escapedPattern(for: field)
            pattern = "(<key>\\s*\(escapedKey)\\s*</key>\\s*<string>)([^<]*)(</string>)"
            options = []
            valueCaptureIndex = 2
        case .regex:
            pattern = field
            options = []
            valueCaptureIndex = 1
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            throw ReleaseBranchError.invalidVersionRule(filePath)
        }
        if kind == .regex, regex.numberOfCaptureGroups < 1 {
            throw ReleaseBranchError.invalidVersionRule(filePath)
        }
        return (regex, valueCaptureIndex)
    }

    private static func replacementValue(_ version: String, kind: Kind) -> String {
        switch kind {
        case .json:
            return version
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        case .plist:
            return version
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        case .yaml, .regex:
            return version
        }
    }

    private static func firstMatch(pattern: String, in content: String, capture: Int) -> String? {
        firstMatchAndRange(pattern: pattern, in: content, capture: capture)?.value
    }

    private static func firstMatchAndRange(
        pattern: String,
        in content: String,
        capture: Int
    ) -> (value: String, key: String?)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines, .caseInsensitive]) else {
            return nil
        }
        let ns = content as NSString
        guard let match = regex.firstMatch(
            in: content,
            range: NSRange(location: 0, length: ns.length)
        ), match.numberOfRanges > capture else {
            return nil
        }
        let range = match.range(at: capture)
        guard range.location != NSNotFound else { return nil }
        let keyRange = match.numberOfRanges > 1 ? match.range(at: 1) : NSRange(location: 0, length: 0)
        let key = keyRange.location != NSNotFound ? ns.substring(with: keyRange) : nil
        return (ns.substring(with: range), key)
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
    case releaseBranchMissing(String)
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
        case .releaseBranchMissing(let branch):
            return "找不到本地发布分支：\(branch)"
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
        credentialProvider: GitCredentialProvider? = nil,
        conflictResolver: GitConflictResolver? = nil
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
        // 发布分支、基线分支与来源分支都先拉取远端最新提交；任何合并与版本号修改
        // 都基于最新分支执行，避免本地陈旧引用生成落后的发布提交。
        let remoteTip = try await remoteReleaseBranchTip(
            branch: releaseBranch,
            credentialProvider: credentialProvider
        )
        let normalizedBase = baseBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteBaseTip: String? = normalizedBase.isEmpty
            ? nil
            : try await remoteBranchTip(
                branch: normalizedBase,
                credentialProvider: credentialProvider
            )
        let remoteSourceTip = try await remoteBranchTip(
            branch: source,
            credentialProvider: credentialProvider
        )
        let startRef: String
        var remoteTipToMerge: String?
        var baseRemoteTipToMerge: String?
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
            if let remoteBaseTip, remoteBaseTip != resolved {
                baseRemoteTipToMerge = remoteBaseTip
            }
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

            var mergeRefs: [String] = []
            if let remoteTipToMerge { mergeRefs.append(remoteTipToMerge) }
            if let baseRemoteTipToMerge { mergeRefs.append(baseRemoteTipToMerge) }

            let localSourceRef = "refs/heads/\(source)"
            if try await refExists(localSourceRef) {
                mergeRefs.append(source)
            }
            if let remoteSourceTip,
               !mergeRefs.contains(remoteSourceTip) {
                mergeRefs.append(remoteSourceTip)
            }
            if mergeRefs.isEmpty {
                mergeRefs.append(source)
            }
            for ref in mergeRefs {
                let merge = try await executor.run(
                    ["merge", "--no-edit", ref],
                    in: tempDirectory,
                    options: GitRunOptions(timeout: 600)
                )
                if merge.exitCode != 0 {
                    if merge.exitCode == 1, let conflictResolver {
                        do {
                            try await resolveMergeConflictsAndCommit(
                                in: tempDirectory,
                                resolver: conflictResolver
                            )
                            continue
                        } catch {
                            await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: true)
                            addedWorktree = false
                            let resolution = (error as? LocalizedError)?.errorDescription
                                ?? error.localizedDescription
                            let detail = merge.diagnosticText.isEmpty
                                ? resolution
                                : merge.diagnosticText + "\n" + resolution
                            throw ReleaseBranchError.mergeFailed(detail)
                        }
                    }
                    await cleanupReleaseWorktree(directory: tempDirectory, abortMerge: true)
                    addedWorktree = false
                    throw ReleaseBranchError.mergeFailed(merge.diagnosticText)
                }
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
                updatedFiles = try await applyVersionRulesInWorktree(
                    tempDirectory: tempDirectory,
                    originalRootURL: rootURL,
                    version: version,
                    versionRules: versionRules,
                    credentialProvider: credentialProvider,
                    externalBackups: &externalBackups,
                    externalRepositoryGroups: &externalRepositoryGroups
                )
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

    /// 在已有发布分支的最新提交上按传入规则修改版本号并提交，只改给定规则对应的文件。
    /// 与合并步骤分离，供生产发布执行到「修改版本号」节点时按用户选择的文件执行；
    /// 操作在临时 detached worktree 中完成，不会触碰当前工作区。
    func applyVersionRulesToReleaseBranch(
        releaseBranch: String,
        version: String,
        versionRules: [ReleaseVersionFileRule],
        commitMessage: String? = nil,
        credentialProvider: GitCredentialProvider? = nil
    ) async throws -> ReleaseBranchOperationResult {
        try BranchName.validate(releaseBranch)
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVersion.isEmpty else {
            throw GitError.invalidOutput(command: "release", detail: "缺少发布版本号")
        }
        guard !versionRules.isEmpty else {
            throw ReleaseBranchError.invalidVersionRule("")
        }
        let localRef = "refs/heads/\(releaseBranch)"
        guard try await refExists(localRef) else {
            throw ReleaseBranchError.releaseBranchMissing(releaseBranch)
        }
        _ = try await listWorktreesPruningStale()
        let baseOID = try await executor.output(
            ["rev-parse", "--verify", localRef],
            in: rootURL,
            options: GitRunOptions(timeout: 15)
        )
        let releaseCommitMessage = (commitMessage?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? "chore(release): \(trimmedVersion)"
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-release-version-\(UUID().uuidString)", isDirectory: true)
        var addedWorktree = false
        var externalBackups: [URL: Data] = [:]
        var externalRepositoryGroups: [ExternalVersionRepositoryGroup] = []
        var didUpdateReleaseRef = false
        var releaseNewOID: String?
        do {
            try await executor.runChecked(
                ["worktree", "add", "--detach", "--quiet", tempDirectory.path, baseOID],
                in: rootURL,
                options: GitRunOptions(timeout: 120)
            )
            addedWorktree = true
            let updatedFiles = try await applyVersionRulesInWorktree(
                tempDirectory: tempDirectory,
                originalRootURL: rootURL,
                version: trimmedVersion,
                versionRules: versionRules,
                credentialProvider: credentialProvider,
                externalBackups: &externalBackups,
                externalRepositoryGroups: &externalRepositoryGroups
            )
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
            let newOID = try await executor.output(["rev-parse", "HEAD"], in: tempDirectory)
            releaseNewOID = newOID
            if newOID != baseOID {
                let message = "knot: release \(releaseBranch)"
                _ = try await executor.runChecked(
                    ["update-ref", "-m", message, localRef, newOID, baseOID],
                    in: rootURL,
                    options: GitRunOptions(timeout: 60)
                )
                didUpdateReleaseRef = true
            }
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
                createdBranch: false,
                updatedFiles: updatedFiles,
                commitOID: newOID
            )
        } catch {
            if didUpdateReleaseRef, let newOID = releaseNewOID {
                _ = try? await executor.run(
                    ["update-ref", localRef, baseOID, newOID],
                    in: rootURL,
                    options: GitRunOptions(timeout: 60)
                )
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

private extension GitRepository {
    /// 在临时 worktree 中按规则替换版本号、写回文件并暂存，返回实际修改的显示路径。
    /// 调用方负责 worktree 的创建/清理、提交与引用更新，以及外部项目备份恢复。
    func applyVersionRulesInWorktree(
        tempDirectory: URL,
        originalRootURL: URL,
        version: String,
        versionRules: [ReleaseVersionFileRule],
        credentialProvider: GitCredentialProvider?,
        externalBackups: inout [URL: Data],
        externalRepositoryGroups: inout [ExternalVersionRepositoryGroup]
    ) async throws -> [String] {
        let originalRootPath = originalRootURL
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
        var preparedExternalRoots: Set<String> = []
        for rule in versionRules {
            let target = try resolveTarget(rule.filePath)
            if target.worktreeRelativePath == nil {
                try await prepareExternalRepositoryForVersionEdit(
                    fileURL: target.url,
                    displayPath: target.displayPath,
                    preparedRoots: &preparedExternalRoots,
                    credentialProvider: credentialProvider
                )
            }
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
        return changedUpdates.map(\.target.displayPath)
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


    /// 修改外部项目版本文件前，先拉取并同步其当前分支到远端最新提交。
    func prepareExternalRepositoryForVersionEdit(
        fileURL: URL,
        displayPath: String,
        preparedRoots: inout Set<String>,
        credentialProvider: GitCredentialProvider?
    ) async throws {
        let directory = fileURL.deletingLastPathComponent()
        guard let externalRepo = try? await GitRepository.open(
            at: directory,
            executor: executor
        ) else { return }
        let rootPath = Self.canonicalPath(externalRepo.rootURL)
        let filePath = Self.canonicalPath(fileURL)
        guard filePath.hasPrefix(rootPath + "/") else { return }
        guard preparedRoots.insert(rootPath).inserted else { return }

        let branch: String
        do {
            branch = try await externalRepo.output(["symbolic-ref", "--short", "HEAD"])
        } catch {
            throw ReleaseBranchError.externalRepositoryDetached(displayPath)
        }
        guard !branch.isEmpty else {
            throw ReleaseBranchError.externalRepositoryDetached(displayPath)
        }
        guard let remoteTip = try await externalRepo.remoteBranchTip(
            branch: branch,
            credentialProvider: credentialProvider
        ) else { return }
        let head = try await externalRepo.output(["rev-parse", "HEAD"])
        if head == remoteTip { return }
        if try await externalRepo.isAncestor(remoteTip, of: head) { return }

        let dirty = try await externalRepo.output(
            ["status", "--porcelain", "--untracked-files=no"]
        )
        guard dirty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReleaseBranchError.externalRepositoryPushFailed(
                path: displayPath,
                detail: "外部项目工作区存在未提交改动，无法在修改版本号前拉取最新分支，请先提交或暂存。"
            )
        }
        let rebase = try await externalRepo.run(
            ["rebase", remoteTip],
            options: GitRunOptions(timeout: 300)
        )
        guard rebase.exitCode == 0 else {
            _ = try? await externalRepo.run(
                ["rebase", "--abort"],
                options: GitRunOptions(timeout: 60)
            )
            throw ReleaseBranchError.externalRepositoryPushFailed(
                path: displayPath,
                detail: "修改版本号前拉取外部项目最新分支失败：\(rebase.diagnosticText)"
            )
        }
    }

    /// 拉取指定分支对应的远端跟踪引用并返回最新提交；远端尚不存在该分支时返回 nil。
    func remoteBranchTip(
        branch: String,
        credentialProvider: GitCredentialProvider? = nil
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

    /// 拉取发布分支对应的远端引用并返回最新提交；远端尚不存在该分支时返回 nil。
    func remoteReleaseBranchTip(
        branch: String,
        credentialProvider: GitCredentialProvider?
    ) async throws -> String? {
        try await remoteBranchTip(
            branch: branch,
            credentialProvider: credentialProvider
        )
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
