import Foundation
import GitKit

/// 发布工作流按 Git 地址区分项目后使用的项目标识。
public struct ReleaseProjectIdentity: Hashable, Sendable {
    public let key: String
    public let displayName: String
    public let remoteLabel: String
    public let repositoryPath: String?

    public init(
        key: String,
        displayName: String,
        remoteLabel: String,
        repositoryPath: String?
    ) {
        self.key = key
        self.displayName = displayName
        self.remoteLabel = remoteLabel
        self.repositoryPath = repositoryPath
    }

    public var metadata: ReleaseProjectMetadata {
        ReleaseProjectMetadata(
            key: key,
            displayName: displayName,
            remoteLabel: remoteLabel,
            repositoryPath: repositoryPath
        )
    }

    public static func resolve(
        remotes: [RemoteInfo],
        repositoryURL: URL,
        preferredName: String? = nil
    ) -> ReleaseProjectIdentity {
        let ordered = remotes.sorted { lhs, rhs in
            if lhs.name == "origin" { return rhs.name != "origin" }
            if rhs.name == "origin" { return false }
            return lhs.name < rhs.name
        }
        for remote in ordered {
            let raw = remote.fetchURL.isEmpty ? remote.pushURL : remote.fetchURL
            if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return resolve(
                    remoteURL: raw,
                    repositoryURL: repositoryURL,
                    preferredName: preferredName
                )
            }
        }
        return resolve(
            remoteURL: nil,
            repositoryURL: repositoryURL,
            preferredName: preferredName
        )
    }

    public static func resolve(
        remoteURL: String?,
        repositoryURL: URL,
        preferredName: String? = nil
    ) -> ReleaseProjectIdentity {
        _ = preferredName
        let folder = repositoryURL.lastPathComponent.isEmpty
            ? repositoryURL.path
            : repositoryURL.lastPathComponent
        let canonicalPath = repositoryURL.standardizedFileURL
            .resolvingSymlinksInPath()
            .path

        if let raw = remoteURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            if let location = RemoteRepositoryLocation(remoteURL: raw) {
                let host = location.host.lowercased()
                let path = location.path
                let normalizedPath = path.precomposedStringWithCanonicalMapping.lowercased()
                let projectName = path.split(separator: "/").last.map(String.init) ?? folder
                return ReleaseProjectIdentity(
                    key: "remote:\(host)/\(normalizedPath)",
                    displayName: projectName,
                    remoteLabel: "\(host)/\(path)",
                    repositoryPath: canonicalPath
                )
            }
            if let localRemote = normalizedLocalRemotePath(raw) {
                let projectName = URL(fileURLWithPath: localRemote).lastPathComponent
                return ReleaseProjectIdentity(
                    key: "path:\(localRemote.precomposedStringWithCanonicalMapping.lowercased())",
                    displayName: projectName.isEmpty ? folder : projectName,
                    remoteLabel: localRemote,
                    repositoryPath: canonicalPath
                )
            }
        }
        return ReleaseProjectIdentity(
            key: "path:\(canonicalPath.precomposedStringWithCanonicalMapping.lowercased())",
            displayName: folder,
            remoteLabel: canonicalPath,
            repositoryPath: canonicalPath
        )
    }

    private static func normalizedLocalRemotePath(_ raw: String) -> String? {
        var path = raw
        if let url = URL(string: raw), url.isFileURL {
            path = url.path
        }
        guard path.hasPrefix("/") || path.hasPrefix("~") else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        var standardized = URL(fileURLWithPath: expanded)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
        if standardized.lowercased().hasSuffix(".git") {
            standardized.removeLast(4)
        }
        while standardized.count > 1, standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }
}

/// 项目发布配置元数据（持久化用）。
public struct ReleaseProjectMetadata: Codable, Hashable, Identifiable, Sendable {
    public let key: String
    public var displayName: String
    public let remoteLabel: String
    public let repositoryPath: String?

    public init(
        key: String,
        displayName: String,
        remoteLabel: String,
        repositoryPath: String?
    ) {
        self.key = key
        self.displayName = displayName
        self.remoteLabel = remoteLabel
        self.repositoryPath = repositoryPath
    }

    public var id: String { key }

    /// 设置下拉列表只展示 Git 地址解析出的仓库项目名称，
    /// 不显示项目组名或用户备注名。
    public var optionTitle: String {
        let source = remoteLabel.isEmpty ? displayName : remoteLabel
        let trimmed = source.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let name = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last,
              !name.isEmpty else {
            return displayName
        }
        return String(name)
    }
}

/// 一键创建发布流程中的单个节点。
public struct ReleaseWorkflowNode: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case modifyVersion
        case createPullRequest
    }

    public let id: UUID
    public var kind: Kind
    /// `modifyVersion` 节点使用的版本号文件规则。
    public var versionRules: [ReleaseVersionFileRule]
    /// `createPullRequest` 节点目标项目；空字符串表示当前发布项目。
    public var targetProjectKey: String
    /// 合并请求来源分支，支持 `{branch}`、`{base}`、`{version}`、`{source}` 占位符。
    public var sourceBranch: String
    /// 合并请求目标分支，支持 `{branch}`、`{base}`、`{version}`、`{source}` 占位符。
    public var targetBranch: String

    public init(
        id: UUID = UUID(),
        kind: Kind,
        versionRules: [ReleaseVersionFileRule] = [],
        targetProjectKey: String = "",
        sourceBranch: String = "{branch}",
        targetBranch: String = "{base}"
    ) {
        self.id = id
        self.kind = kind
        self.versionRules = versionRules
        self.targetProjectKey = targetProjectKey
        self.sourceBranch = sourceBranch
        self.targetBranch = targetBranch
    }

    public static func modifyVersion(
        id: UUID = UUID(),
        versionRules: [ReleaseVersionFileRule] = []
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(id: id, kind: .modifyVersion, versionRules: versionRules)
    }

    public static func createPullRequest(
        id: UUID = UUID(),
        targetProjectKey: String = "",
        sourceBranch: String = "{branch}",
        targetBranch: String = "{base}"
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(
            id: id,
            kind: .createPullRequest,
            targetProjectKey: targetProjectKey,
            sourceBranch: sourceBranch,
            targetBranch: targetBranch
        )
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .modifyVersion
        versionRules = try container.decodeIfPresent(
            [ReleaseVersionFileRule].self,
            forKey: .versionRules
        ) ?? []
        targetProjectKey = try container.decodeIfPresent(
            String.self,
            forKey: .targetProjectKey
        ) ?? ""
        sourceBranch = try container.decodeIfPresent(
            String.self,
            forKey: .sourceBranch
        ) ?? "{branch}"
        targetBranch = try container.decodeIfPresent(
            String.self,
            forKey: .targetBranch
        ) ?? "{base}"
    }
}

/// 单个项目的一套发布配置：分支前缀规则、版本规则节点与模板。
public struct ReleaseConfiguration: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var branchPrefixes: String
    public var baseBranch: String
    public var commitMessageTemplate: String
    public var pullRequestTitleTemplate: String
    public var workflowNodes: [ReleaseWorkflowNode]

    public init(
        id: UUID = UUID(),
        name: String = "",
        branchPrefixes: String = ReleaseAutomationSettings.defaultPrefixes,
        baseBranch: String = "",
        commitMessageTemplate: String = ReleaseAutomationSettings.defaultCommitMessage,
        pullRequestTitleTemplate: String = ReleaseAutomationSettings.defaultPullRequestTitle,
        workflowNodes: [ReleaseWorkflowNode] = ReleaseAutomationSettings.defaultWorkflowNodes
    ) {
        self.id = id
        self.name = name
        self.branchPrefixes = branchPrefixes
        self.baseBranch = baseBranch
        self.commitMessageTemplate = commitMessageTemplate
        self.pullRequestTitleTemplate = pullRequestTitleTemplate
        self.workflowNodes = Array(
            workflowNodes.prefix(ReleaseAutomationSettings.maximumWorkflowNodes)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case branchPrefixes
        case baseBranch
        case commitMessageTemplate
        case pullRequestTitleTemplate
        case workflowNodes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        branchPrefixes = try container.decodeIfPresent(String.self, forKey: .branchPrefixes)
            ?? ReleaseAutomationSettings.defaultPrefixes
        baseBranch = try container.decodeIfPresent(String.self, forKey: .baseBranch) ?? ""
        commitMessageTemplate = try container.decodeIfPresent(
            String.self,
            forKey: .commitMessageTemplate
        ) ?? ReleaseAutomationSettings.defaultCommitMessage
        pullRequestTitleTemplate = try container.decodeIfPresent(
            String.self,
            forKey: .pullRequestTitleTemplate
        ) ?? ReleaseAutomationSettings.defaultPullRequestTitle
        let storedNodes = try container.decodeIfPresent(
            [ReleaseWorkflowNode].self,
            forKey: .workflowNodes
        ) ?? ReleaseAutomationSettings.defaultWorkflowNodes
        workflowNodes = Array(
            storedNodes.prefix(ReleaseAutomationSettings.maximumWorkflowNodes)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(branchPrefixes, forKey: .branchPrefixes)
        try container.encode(baseBranch, forKey: .baseBranch)
        try container.encode(commitMessageTemplate, forKey: .commitMessageTemplate)
        try container.encode(pullRequestTitleTemplate, forKey: .pullRequestTitleTemplate)
        try container.encode(workflowNodes, forKey: .workflowNodes)
    }
}

/// 单个项目的发布配置：生产发布支持多套分支规则与发布流程，测试环境配置保持项目级单份。
public struct ReleaseProjectProfile: Codable, Hashable, Sendable {
    public var releaseConfigurations: [ReleaseConfiguration]
    public var testBranch: String
    public var droneEnabled: Bool
    public var droneServerURL: String
    public var droneRepository: String
    public var dronePromoteTarget: String
    /// 测试环境发布后通过 Argo CD 监控应用与容器启动状态。
    public var argocdEnabled: Bool
    public var argocdServerURL: String
    public var argocdApplication: String
    public var argocdTarget: String

    /// 解析后的 Promote 目标列表（支持英文/中文逗号、分号与换行分隔）。
    public var dronePromoteTargets: [String] {
        ReleaseAutomationSettings.normalizedPromoteTargets(dronePromoteTarget)
    }

    // 兼容旧调用：以下字段代理到第一套发布配置。
    public var branchPrefixes: String {
        get { releaseConfigurations.first?.branchPrefixes ?? ReleaseAutomationSettings.defaultPrefixes }
        set { mutateFirstConfiguration { $0.branchPrefixes = newValue } }
    }

    public var baseBranch: String {
        get { releaseConfigurations.first?.baseBranch ?? "" }
        set { mutateFirstConfiguration { $0.baseBranch = newValue } }
    }

    public var commitMessageTemplate: String {
        get {
            releaseConfigurations.first?.commitMessageTemplate
                ?? ReleaseAutomationSettings.defaultCommitMessage
        }
        set { mutateFirstConfiguration { $0.commitMessageTemplate = newValue } }
    }

    public var pullRequestTitleTemplate: String {
        get {
            releaseConfigurations.first?.pullRequestTitleTemplate
                ?? ReleaseAutomationSettings.defaultPullRequestTitle
        }
        set { mutateFirstConfiguration { $0.pullRequestTitleTemplate = newValue } }
    }

    public var workflowNodes: [ReleaseWorkflowNode] {
        get { releaseConfigurations.first?.workflowNodes ?? [] }
        set {
            mutateFirstConfiguration {
                $0.workflowNodes = Array(
                    newValue.prefix(ReleaseAutomationSettings.maximumWorkflowNodes)
                )
            }
        }
    }

    private mutating func mutateFirstConfiguration(_ body: (inout ReleaseConfiguration) -> Void) {
        if releaseConfigurations.isEmpty {
            releaseConfigurations = [ReleaseConfiguration()]
        }
        body(&releaseConfigurations[0])
    }

    public init(
        releaseConfigurations: [ReleaseConfiguration]? = nil,
        branchPrefixes: String = ReleaseAutomationSettings.defaultPrefixes,
        baseBranch: String = "",
        commitMessageTemplate: String = ReleaseAutomationSettings.defaultCommitMessage,
        pullRequestTitleTemplate: String = ReleaseAutomationSettings.defaultPullRequestTitle,
        workflowNodes: [ReleaseWorkflowNode] = ReleaseAutomationSettings.defaultWorkflowNodes,
        testBranch: String = ReleaseAutomationSettings.defaultTestBranch,
        droneEnabled: Bool = false,
        droneServerURL: String = ReleaseAutomationSettings.defaultDroneServerURL,
        droneRepository: String = "",
        dronePromoteTarget: String = ReleaseAutomationSettings.defaultDronePromoteTarget,
        argocdEnabled: Bool = false,
        argocdServerURL: String = ReleaseAutomationSettings.defaultArgoCDServerURL,
        argocdApplication: String = "",
        argocdTarget: String = ""
    ) {
        if let releaseConfigurations, !releaseConfigurations.isEmpty {
            self.releaseConfigurations = releaseConfigurations
        } else {
            self.releaseConfigurations = [
                ReleaseConfiguration(
                    branchPrefixes: branchPrefixes,
                    baseBranch: baseBranch,
                    commitMessageTemplate: commitMessageTemplate,
                    pullRequestTitleTemplate: pullRequestTitleTemplate,
                    workflowNodes: workflowNodes
                )
            ]
        }
        self.testBranch = testBranch
        self.droneEnabled = droneEnabled
        self.droneServerURL = droneServerURL
        self.droneRepository = droneRepository
        self.dronePromoteTarget = dronePromoteTarget
        self.argocdEnabled = argocdEnabled
        self.argocdServerURL = argocdServerURL
        self.argocdApplication = argocdApplication
        self.argocdTarget = argocdTarget
    }

    private enum CodingKeys: String, CodingKey {
        case releaseConfigurations
        case branchPrefixes
        case baseBranch
        case commitMessageTemplate
        case pullRequestTitleTemplate
        case workflowNodes
        case testBranch
        case droneEnabled
        case droneServerURL
        case droneRepository
        case dronePromoteTarget
        case argocdEnabled
        case argocdServerURL
        case argocdApplication
        case argocdTarget
        case updateVersionEnabled
        case createPullRequestEnabled
        case versionRules
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let stored = try container.decodeIfPresent(
            [ReleaseConfiguration].self,
            forKey: .releaseConfigurations
        ), !stored.isEmpty {
            releaseConfigurations = stored
        } else {
            let legacyPrefixes = try container.decodeIfPresent(
                String.self,
                forKey: .branchPrefixes
            ) ?? ReleaseAutomationSettings.defaultPrefixes
            let legacyBaseBranch = try container.decodeIfPresent(
                String.self,
                forKey: .baseBranch
            ) ?? ""
            let legacyCommit = try container.decodeIfPresent(
                String.self,
                forKey: .commitMessageTemplate
            ) ?? ReleaseAutomationSettings.defaultCommitMessage
            let legacyTitle = try container.decodeIfPresent(
                String.self,
                forKey: .pullRequestTitleTemplate
            ) ?? ReleaseAutomationSettings.defaultPullRequestTitle
            let legacyNodes: [ReleaseWorkflowNode]
            if let storedNodes = try container.decodeIfPresent(
                [ReleaseWorkflowNode].self,
                forKey: .workflowNodes
            ) {
                legacyNodes = storedNodes
            } else {
                // 兼容旧版独立步骤开关与版本规则配置，自动迁移为流程节点。
                let legacyUpdateVersion = try container.decodeIfPresent(
                    Bool.self,
                    forKey: .updateVersionEnabled
                ) ?? ReleaseAutomationSettings.defaultUpdateVersion
                let legacyCreatePullRequest = try container.decodeIfPresent(
                    Bool.self,
                    forKey: .createPullRequestEnabled
                ) ?? ReleaseAutomationSettings.defaultCreatePullRequest
                let legacyRules = try container.decodeIfPresent(
                    [ReleaseVersionFileRule].self,
                    forKey: .versionRules
                ) ?? []
                var migrated: [ReleaseWorkflowNode] = []
                if legacyUpdateVersion {
                    migrated.append(.modifyVersion(versionRules: legacyRules))
                }
                if legacyCreatePullRequest {
                    migrated.append(.createPullRequest())
                }
                legacyNodes = migrated
            }
            releaseConfigurations = [
                ReleaseConfiguration(
                    branchPrefixes: legacyPrefixes,
                    baseBranch: legacyBaseBranch,
                    commitMessageTemplate: legacyCommit,
                    pullRequestTitleTemplate: legacyTitle,
                    workflowNodes: legacyNodes
                )
            ]
        }
        testBranch = try container.decodeIfPresent(String.self, forKey: .testBranch)
            ?? ReleaseAutomationSettings.defaultTestBranch
        droneEnabled = try container.decodeIfPresent(Bool.self, forKey: .droneEnabled) ?? false
        droneServerURL = try container.decodeIfPresent(String.self, forKey: .droneServerURL)
            ?? ReleaseAutomationSettings.defaultDroneServerURL
        droneRepository = try container.decodeIfPresent(String.self, forKey: .droneRepository) ?? ""
        dronePromoteTarget = try container.decodeIfPresent(String.self, forKey: .dronePromoteTarget)
            ?? ReleaseAutomationSettings.defaultDronePromoteTarget
        argocdEnabled = try container.decodeIfPresent(Bool.self, forKey: .argocdEnabled) ?? false
        argocdServerURL = try container.decodeIfPresent(String.self, forKey: .argocdServerURL)
            ?? ReleaseAutomationSettings.defaultArgoCDServerURL
        argocdApplication = try container.decodeIfPresent(String.self, forKey: .argocdApplication) ?? ""
        argocdTarget = try container.decodeIfPresent(String.self, forKey: .argocdTarget) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let configurations = releaseConfigurations.isEmpty
            ? [ReleaseConfiguration()]
            : releaseConfigurations
        try container.encode(configurations, forKey: .releaseConfigurations)
        if let primary = configurations.first {
            try container.encode(primary.branchPrefixes, forKey: .branchPrefixes)
            try container.encode(primary.baseBranch, forKey: .baseBranch)
            try container.encode(primary.commitMessageTemplate, forKey: .commitMessageTemplate)
            try container.encode(primary.pullRequestTitleTemplate, forKey: .pullRequestTitleTemplate)
            try container.encode(primary.workflowNodes, forKey: .workflowNodes)
        }
        try container.encode(testBranch, forKey: .testBranch)
        try container.encode(droneEnabled, forKey: .droneEnabled)
        try container.encode(droneServerURL, forKey: .droneServerURL)
        try container.encode(droneRepository, forKey: .droneRepository)
        try container.encode(dronePromoteTarget, forKey: .dronePromoteTarget)
        try container.encode(argocdEnabled, forKey: .argocdEnabled)
        try container.encode(argocdServerURL, forKey: .argocdServerURL)
        try container.encode(argocdApplication, forKey: .argocdApplication)
        try container.encode(argocdTarget, forKey: .argocdTarget)
    }
}

private struct ReleaseProjectRecord: Codable, Hashable, Sendable {
    var metadata: ReleaseProjectMetadata
    var profile: ReleaseProjectProfile
}

/// 按 Git 地址持久化项目级发布规则；项目下拉列表同时记住已经配置过的仓库。
public enum ReleaseProjectProfileStore {
    public static let storageKey = "settings.release.projectProfiles"

    private static func loadRecords(from defaults: UserDefaults = .standard) -> [String: ReleaseProjectRecord] {
        guard let data = defaults.data(forKey: storageKey),
              let records = try? JSONDecoder().decode([String: ReleaseProjectRecord].self, from: data)
        else { return [:] }
        return records
    }

    private static func saveRecords(_ records: [String: ReleaseProjectRecord], to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: storageKey)
    }

    /// 读取项目配置；首次见到该项目时按需注册到持久化列表。
    public static func profile(
        for identity: ReleaseProjectIdentity,
        registerIfNeeded: Bool = true,
        defaults: UserDefaults = .standard
    ) -> ReleaseProjectProfile {
        var records = loadRecords(from: defaults)
        if var record = records[identity.key] {
            let metadata = identity.metadata
            if record.metadata != metadata {
                record.metadata = metadata
                records[identity.key] = record
                saveRecords(records, to: defaults)
            }
            return record.profile
        }
        let profile = ReleaseProjectProfile()
        if registerIfNeeded {
            records[identity.key] = ReleaseProjectRecord(
                metadata: identity.metadata,
                profile: profile
            )
            saveRecords(records, to: defaults)
        }
        return profile
    }

    public static func save(
        _ profile: ReleaseProjectProfile,
        for identity: ReleaseProjectIdentity,
        defaults: UserDefaults = .standard
    ) {
        var records = loadRecords(from: defaults)
        records[identity.key] = ReleaseProjectRecord(
            metadata: identity.metadata,
            profile: profile
        )
        saveRecords(records, to: defaults)
    }

    public static func allProjects(defaults: UserDefaults = .standard) -> [ReleaseProjectMetadata] {
        loadRecords(from: defaults)
            .values
            .map(\.metadata)
            .sorted { lhs, rhs in
                if lhs.displayName != rhs.displayName {
                    return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
                }
                return lhs.remoteLabel.localizedStandardCompare(rhs.remoteLabel) == .orderedAscending
            }
    }

    public static func removeProject(key: String, defaults: UserDefaults = .standard) {
        var records = loadRecords(from: defaults)
        guard records.removeValue(forKey: key) != nil else { return }
        saveRecords(records, to: defaults)
    }

}

/// 发布分支工作流的通用规则与模板工具。
public enum ReleaseAutomationSettings {
    public static let defaultPrefixes = "release/"
    public static let defaultCommitMessage = "chore(release): {version}"
    public static let defaultPullRequestTitle = "Release {version}"
    public static let defaultUpdateVersion = true
    public static let defaultPush = true
    public static let defaultCreatePullRequest = true
    public static let defaultTestBranch = "test"
    public static let defaultDroneServerURL = ""
    public static let defaultDronePromoteTarget = "test"
    public static let defaultArgoCDServerURL = ""
    /// 一键创建发布流程最多支持的节点数。
    public static let maximumWorkflowNodes = 10

    public static var defaultWorkflowNodes: [ReleaseWorkflowNode] {
        [.modifyVersion(), .createPullRequest()]
    }

    /// 解析项目配置的 Drone Promote 目标列表，按逗号/分号/换行拆分并去重。
    public static func normalizedPromoteTargets(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，;；\n\r、")
        var seen = Set<String>()
        var targets: [String] = []
        for part in raw.components(separatedBy: separators) {
            let target = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty, seen.insert(target).inserted else { continue }
            targets.append(target)
        }
        return targets
    }

    public static func normalizedPrefixes(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { prefix in
                var normalized = prefix
                while normalized.hasSuffix("*") {
                    normalized.removeLast()
                }
                return normalized
            }
            .filter { !$0.isEmpty }
    }

    public static func matchesBranch(_ name: String, prefixesRaw: String) -> Bool {
        let prefixes = normalizedPrefixes(prefixesRaw)
        guard !prefixes.isEmpty else { return true }
        return prefixes.contains { name.hasPrefix($0) }
    }

    public static func applyTemplate(
        _ template: String,
        version: String,
        branch: String,
        base: String,
        source: String
    ) -> String {
        var result = template
        let values = [
            "{version}": version,
            "{branch}": branch,
            "{base}": base,
            "{source}": source,
        ]
        for (token, value) in values {
            result = result.replacingOccurrences(of: token, with: value)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
