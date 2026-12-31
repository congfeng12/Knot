import Foundation
import GitKit

/// 发布工作流按 Git 地址区分项目后使用的项目标识。
public struct ReleaseProjectIdentity: Hashable, Sendable, Codable {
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

/// 发布流程中可被节点引用的 Drone 监控配置。
public struct ReleaseDroneConfiguration: Codable, Hashable, Identifiable, Sendable {
    /// 旧版单配置迁移使用的固定 ID，对应旧钥匙串令牌账户。
    public static let legacyID = UUID(uuidString: "D0000000-0000-4000-8000-000000000001")!

    public let id: UUID
    public var name: String
    public var serverURL: String
    public var repository: String
    public var promoteTargets: [String]

    public init(
        id: UUID = UUID(),
        name: String = "",
        serverURL: String = "",
        repository: String = "",
        promoteTargets: [String] = [ReleaseAutomationSettings.defaultDronePromoteTarget]
    ) {
        self.id = id
        self.name = name
        self.serverURL = serverURL
        self.repository = repository
        self.promoteTargets = Self.normalizedTargets(promoteTargets)
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let repo = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        return repo.isEmpty ? "Drone" : repo
    }

    public var normalizedPromoteTargets: [String] {
        Self.normalizedTargets(promoteTargets)
    }

    private static func normalizedTargets(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            for part in item.components(separatedBy: CharacterSet(charactersIn: ",，;；\n\r、")) {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                result.append(trimmed)
            }
        }
        return result
    }
}

/// 发布流程中可被节点引用的 Argo CD 部署监控配置。
public struct ReleaseArgoCDConfiguration: Codable, Hashable, Identifiable, Sendable {
    /// 旧版单配置迁移使用的固定 ID，对应旧钥匙串令牌账户。
    public static let legacyID = UUID(uuidString: "A0000000-0000-4000-8000-000000000001")!

    public let id: UUID
    public var name: String
    public var serverURL: String
    public var application: String
    public var target: String

    public init(
        id: UUID = UUID(),
        name: String = "",
        serverURL: String = "",
        application: String = "",
        target: String = ""
    ) {
        self.id = id
        self.name = name
        self.serverURL = serverURL
        self.application = application
        self.target = target
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let app = application.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.isEmpty ? "Argo CD" : app
    }
}

/// 一键创建发布流程中的单个节点。
public struct ReleaseWorkflowNode: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case modifyVersion
        case createPullRequest
        case waitVersionTagBuild
        case pullTestBranch
        case mergeSourceToTest
        case pushTestBranch
        case droneBuild
        case dronePromote
        case argocdDeploy
    }

    public static let defaultPullTestNodeID = UUID(uuidString: "20000000-0000-4000-8000-000000000001")!
    public static let defaultMergeTestNodeID = UUID(uuidString: "20000000-0000-4000-8000-000000000002")!
    public static let defaultPushTestNodeID = UUID(uuidString: "20000000-0000-4000-8000-000000000003")!
    private static let legacyDroneBuildNodeID = UUID(uuidString: "20000000-0000-4000-8000-000000000004")!
    private static let legacyDronePromoteNodeID = UUID(uuidString: "20000000-0000-4000-8000-000000000005")!
    private static let legacyArgoCDNodeID = UUID(uuidString: "20000000-0000-4000-8000-000000000006")!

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
    /// Drone / Argo CD 节点引用的服务配置 ID。
    public var integrationID: UUID?
    /// 等待标签构建节点使用的标签名模板，默认 `{version}`。
    public var tagTemplate: String
    /// Drone Promote 节点指定的 Promote 目标；留空时使用配置目标（多目标需运行时选择）。
    public var promoteTarget: String

    private enum CodingKeys: String, CodingKey {
        case id
        case kind
        case versionRules
        case targetProjectKey
        case sourceBranch
        case targetBranch
        case integrationID
        case tagTemplate
        case promoteTarget
    }

    public init(
        id: UUID = UUID(),
        kind: Kind,
        versionRules: [ReleaseVersionFileRule] = [],
        targetProjectKey: String = "",
        sourceBranch: String = "{branch}",
        targetBranch: String = "{base}",
        integrationID: UUID? = nil,
        tagTemplate: String = "{version}",
        promoteTarget: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.versionRules = versionRules
        self.targetProjectKey = targetProjectKey
        self.sourceBranch = sourceBranch
        self.targetBranch = targetBranch
        self.integrationID = integrationID
        self.tagTemplate = tagTemplate
        self.promoteTarget = promoteTarget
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

    public static func waitVersionTagBuild(
        id: UUID = UUID(),
        droneConfigID: UUID?,
        tagTemplate: String = "{version}"
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(
            id: id,
            kind: .waitVersionTagBuild,
            integrationID: droneConfigID,
            tagTemplate: tagTemplate.isEmpty ? "{version}" : tagTemplate
        )
    }

    public static func pullTestBranch(
        id: UUID = ReleaseWorkflowNode.defaultPullTestNodeID
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(id: id, kind: .pullTestBranch)
    }

    public static func mergeSourceToTest(
        id: UUID = ReleaseWorkflowNode.defaultMergeTestNodeID
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(id: id, kind: .mergeSourceToTest)
    }

    public static func pushTestBranch(
        id: UUID = ReleaseWorkflowNode.defaultPushTestNodeID
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(id: id, kind: .pushTestBranch)
    }

    public static func droneBuild(
        id: UUID = UUID(),
        droneConfigID: UUID?
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(id: id, kind: .droneBuild, integrationID: droneConfigID)
    }

    public static func dronePromote(
        id: UUID = UUID(),
        droneConfigID: UUID?,
        promoteTarget: String = ""
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(
            id: id,
            kind: .dronePromote,
            integrationID: droneConfigID,
            promoteTarget: promoteTarget
        )
    }

    public static func argocdDeploy(
        id: UUID = UUID(),
        argoCDConfigID: UUID?
    ) -> ReleaseWorkflowNode {
        ReleaseWorkflowNode(id: id, kind: .argocdDeploy, integrationID: argoCDConfigID)
    }

    /// 旧版测试发布步骤键到新节点 ID 的迁移辅助。
    static func legacyTestWorkflowNodes(
        droneEnabled: Bool,
        droneConfigID: UUID?,
        argocdEnabled: Bool,
        argoCDConfigID: UUID?
    ) -> [ReleaseWorkflowNode] {
        var nodes = ReleaseAutomationSettings.defaultTestWorkflowNodes
        if droneEnabled, let droneConfigID {
            nodes.append(.droneBuild(id: legacyDroneBuildNodeID, droneConfigID: droneConfigID))
            nodes.append(.dronePromote(id: legacyDronePromoteNodeID, droneConfigID: droneConfigID))
        }
        if argocdEnabled, let argoCDConfigID {
            nodes.append(.argocdDeploy(id: legacyArgoCDNodeID, argoCDConfigID: argoCDConfigID))
        }
        return nodes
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
        integrationID = try container.decodeIfPresent(UUID.self, forKey: .integrationID)
        let decodedTagTemplate = try container.decodeIfPresent(String.self, forKey: .tagTemplate)
            ?? "{version}"
        tagTemplate = decodedTagTemplate.isEmpty ? "{version}" : decodedTagTemplate
        promoteTarget = try container.decodeIfPresent(String.self, forKey: .promoteTarget) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(versionRules, forKey: .versionRules)
        try container.encode(targetProjectKey, forKey: .targetProjectKey)
        try container.encode(sourceBranch, forKey: .sourceBranch)
        try container.encode(targetBranch, forKey: .targetBranch)
        try container.encodeIfPresent(integrationID, forKey: .integrationID)
        try container.encode(tagTemplate, forKey: .tagTemplate)
        try container.encode(promoteTarget, forKey: .promoteTarget)
    }
}

public extension ReleaseWorkflowNode.Kind {
    var isProductionWorkflowKind: Bool {
        switch self {
        case .modifyVersion, .createPullRequest, .waitVersionTagBuild:
            return true
        default:
            return false
        }
    }

    var isTestWorkflowKind: Bool {
        switch self {
        case .pullTestBranch, .mergeSourceToTest, .pushTestBranch,
             .droneBuild, .dronePromote, .argocdDeploy:
            return true
        default:
            return false
        }
    }

    var isTestGitStep: Bool {
        switch self {
        case .pullTestBranch, .mergeSourceToTest, .pushTestBranch:
            return true
        default:
            return false
        }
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
    /// 可在发布流程节点中引用的命名 Drone 配置。
    public var droneConfigurations: [ReleaseDroneConfiguration]
    /// 可在发布流程节点中引用的命名 Argo CD 配置。
    public var argoCDConfigurations: [ReleaseArgoCDConfiguration]
    /// 测试环境发布流程节点；默认包含拉取、合并与推送测试分支。
    public var testWorkflowNodes: [ReleaseWorkflowNode]

    public func droneConfiguration(id: UUID?) -> ReleaseDroneConfiguration? {
        if let id {
            return droneConfigurations.first { $0.id == id }
        }
        return droneConfigurations.first
    }

    public func argoCDConfiguration(id: UUID?) -> ReleaseArgoCDConfiguration? {
        if let id {
            return argoCDConfigurations.first { $0.id == id }
        }
        return argoCDConfigurations.first
    }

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
        argocdTarget: String = "",
        droneConfigurations: [ReleaseDroneConfiguration]? = nil,
        argoCDConfigurations: [ReleaseArgoCDConfiguration]? = nil,
        testWorkflowNodes: [ReleaseWorkflowNode]? = nil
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
        if let droneConfigurations {
            self.droneConfigurations = droneConfigurations
        } else if let legacy = Self.legacyDroneConfiguration(
            enabled: droneEnabled,
            serverURL: droneServerURL,
            repository: droneRepository,
            promoteTarget: dronePromoteTarget
        ) {
            self.droneConfigurations = [legacy]
        } else {
            self.droneConfigurations = []
        }
        if let argoCDConfigurations {
            self.argoCDConfigurations = argoCDConfigurations
        } else if let legacy = Self.legacyArgoCDConfiguration(
            enabled: argocdEnabled,
            serverURL: argocdServerURL,
            application: argocdApplication,
            target: argocdTarget
        ) {
            self.argoCDConfigurations = [legacy]
        } else {
            self.argoCDConfigurations = []
        }
        if let testWorkflowNodes {
            self.testWorkflowNodes = Array(
                testWorkflowNodes.prefix(ReleaseAutomationSettings.maximumWorkflowNodes)
            )
        } else {
            self.testWorkflowNodes = ReleaseWorkflowNode.legacyTestWorkflowNodes(
                droneEnabled: droneEnabled,
                droneConfigID: self.droneConfigurations.first?.id,
                argocdEnabled: argocdEnabled,
                argoCDConfigID: self.argoCDConfigurations.first?.id
            )
        }
    }

    private static func legacyDroneConfiguration(
        enabled: Bool,
        serverURL: String,
        repository: String,
        promoteTarget: String
    ) -> ReleaseDroneConfiguration? {
        let server = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled || !server.isEmpty || !repo.isEmpty else { return nil }
        let targets = ReleaseAutomationSettings.normalizedPromoteTargets(promoteTarget)
        return ReleaseDroneConfiguration(
            id: ReleaseDroneConfiguration.legacyID,
            name: "默认 Drone",
            serverURL: serverURL,
            repository: repository,
            promoteTargets: targets.isEmpty
                ? [ReleaseAutomationSettings.defaultDronePromoteTarget]
                : targets
        )
    }

    private static func legacyArgoCDConfiguration(
        enabled: Bool,
        serverURL: String,
        application: String,
        target: String
    ) -> ReleaseArgoCDConfiguration? {
        let server = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = application.trimmingCharacters(in: .whitespacesAndNewlines)
        let container = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled || !server.isEmpty || !app.isEmpty || !container.isEmpty else { return nil }
        return ReleaseArgoCDConfiguration(
            id: ReleaseArgoCDConfiguration.legacyID,
            name: "默认 Argo CD",
            serverURL: serverURL,
            application: application,
            target: target
        )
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
        case droneConfigurations
        case argoCDConfigurations
        case testWorkflowNodes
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
        if let storedDroneConfigs = try container.decodeIfPresent(
            [ReleaseDroneConfiguration].self,
            forKey: .droneConfigurations
        ) {
            droneConfigurations = storedDroneConfigs
        } else if let legacy = Self.legacyDroneConfiguration(
            enabled: droneEnabled,
            serverURL: droneServerURL,
            repository: droneRepository,
            promoteTarget: dronePromoteTarget
        ) {
            droneConfigurations = [legacy]
        } else {
            droneConfigurations = []
        }
        if let storedArgoConfigs = try container.decodeIfPresent(
            [ReleaseArgoCDConfiguration].self,
            forKey: .argoCDConfigurations
        ) {
            argoCDConfigurations = storedArgoConfigs
        } else if let legacy = Self.legacyArgoCDConfiguration(
            enabled: argocdEnabled,
            serverURL: argocdServerURL,
            application: argocdApplication,
            target: argocdTarget
        ) {
            argoCDConfigurations = [legacy]
        } else {
            argoCDConfigurations = []
        }
        if let storedTestNodes = try container.decodeIfPresent(
            [ReleaseWorkflowNode].self,
            forKey: .testWorkflowNodes
        ) {
            testWorkflowNodes = Array(
                storedTestNodes.prefix(ReleaseAutomationSettings.maximumWorkflowNodes)
            )
        } else {
            testWorkflowNodes = ReleaseWorkflowNode.legacyTestWorkflowNodes(
                droneEnabled: droneEnabled,
                droneConfigID: droneConfigurations.first?.id,
                argocdEnabled: argocdEnabled,
                argoCDConfigID: argoCDConfigurations.first?.id
            )
        }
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
        try container.encode(droneConfigurations, forKey: .droneConfigurations)
        try container.encode(argoCDConfigurations, forKey: .argoCDConfigurations)
        try container.encode(testWorkflowNodes, forKey: .testWorkflowNodes)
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
            var profile = record.profile
            var changed = record.metadata != metadata
            if changed {
                record.metadata = metadata
            }
            for index in profile.releaseConfigurations.indices {
                let original = profile.releaseConfigurations[index].workflowNodes
                let normalized = ReleaseAutomationSettings.normalizedProductionWorkflowNodes(original)
                if normalized != original {
                    profile.releaseConfigurations[index].workflowNodes = normalized
                    changed = true
                }
            }
            if changed {
                record.profile = profile
                records[identity.key] = record
                saveRecords(records, to: defaults)
            }
            return profile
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

    /// 将旧版「全局共享配置」中与项目流程节点关联的 Drone / Argo CD 配置
    /// 恢复到各项目自身，随后忽略旧的全局配置存储。
    public static func restoreProjectIntegrationConfigurationsIfNeeded(
        defaults: UserDefaults = .standard
    ) {
        let restoredKey = "settings.release.projectIntegrationConfigurationsRestored"
        guard !defaults.bool(forKey: restoredKey) else { return }

        let legacyDroneKey = "settings.release.sharedDroneConfigurations"
        let legacyArgoCDKey = "settings.release.sharedArgoCDConfigurations"
        let legacyMigrationKey = "settings.release.sharedIntegrationConfigurationsMigrated"
        let legacyDrones = Self.decodeLegacyConfigurations(
            [ReleaseDroneConfiguration].self,
            forKey: legacyDroneKey,
            defaults: defaults
        ) ?? []
        let legacyArgoCDs = Self.decodeLegacyConfigurations(
            [ReleaseArgoCDConfiguration].self,
            forKey: legacyArgoCDKey,
            defaults: defaults
        ) ?? []

        if !legacyDrones.isEmpty || !legacyArgoCDs.isEmpty {
            var records = loadRecords(from: defaults)
            var changed = false
            for key in Array(records.keys) {
                guard var record = records[key] else { continue }
                var profile = record.profile
                let profileChanged = Self.restoreProjectConfigurations(
                    in: &profile,
                    legacyDrones: legacyDrones,
                    legacyArgoCDs: legacyArgoCDs
                )
                if profileChanged {
                    record.profile = profile
                    records[key] = record
                    changed = true
                }
            }
            if changed {
                saveRecords(records, to: defaults)
            }
            defaults.removeObject(forKey: legacyDroneKey)
            defaults.removeObject(forKey: legacyArgoCDKey)
            defaults.removeObject(forKey: legacyMigrationKey)
        }
        defaults.set(true, forKey: restoredKey)
    }

    private static func decodeLegacyConfigurations<T: Decodable>(
        _ type: T.Type,
        forKey key: String,
        defaults: UserDefaults
    ) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func restoreProjectConfigurations(
        in profile: inout ReleaseProjectProfile,
        legacyDrones: [ReleaseDroneConfiguration],
        legacyArgoCDs: [ReleaseArgoCDConfiguration]
    ) -> Bool {
        let droneIDs = Self.referencedDroneConfigIDs(in: profile)
        let argoCDIDs = Self.referencedArgoCDConfigIDs(in: profile)
        let oldDrones = profile.droneConfigurations
        let oldArgoCDs = profile.argoCDConfigurations

        var drones = oldDrones
        for id in droneIDs {
            guard let shared = legacyDrones.first(where: { $0.id == id }) else { continue }
            if let index = drones.firstIndex(where: { $0.id == id }) {
                drones[index] = shared
            } else {
                drones.append(shared)
            }
        }
        var argoCDs = oldArgoCDs
        for id in argoCDIDs {
            guard let shared = legacyArgoCDs.first(where: { $0.id == id }) else { continue }
            if let index = argoCDs.firstIndex(where: { $0.id == id }) {
                argoCDs[index] = shared
            } else {
                argoCDs.append(shared)
            }
        }

        let referencedDroneSet = Set(droneIDs)
        let referencedArgoCDSet = Set(argoCDIDs)
        let restoredDroneContents = drones.filter { referencedDroneSet.contains($0.id) }
        let restoredArgoCDContents = argoCDs.filter { referencedArgoCDSet.contains($0.id) }
        // 旧版冲突重映射可能留下同一配置的旧副本（不同 ID、内容相同且未被节点引用）。
        drones.removeAll { config in
            guard !referencedDroneSet.contains(config.id) else { return false }
            return restoredDroneContents.contains { $0.hasSameContent(as: config) }
        }
        argoCDs.removeAll { config in
            guard !referencedArgoCDSet.contains(config.id) else { return false }
            return restoredArgoCDContents.contains { $0.hasSameContent(as: config) }
        }

        var changed = false
        if drones != oldDrones {
            profile.droneConfigurations = drones
            changed = true
        }
        if argoCDs != oldArgoCDs {
            profile.argoCDConfigurations = argoCDs
            changed = true
        }
        return changed
    }

    private static func referencedDroneConfigIDs(in profile: ReleaseProjectProfile) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        func collect(_ nodes: [ReleaseWorkflowNode]) {
            for node in nodes {
                guard let id = node.integrationID else { continue }
                switch node.kind {
                case .waitVersionTagBuild, .droneBuild, .dronePromote:
                    if seen.insert(id).inserted { result.append(id) }
                default:
                    break
                }
            }
        }
        collect(profile.testWorkflowNodes)
        for configuration in profile.releaseConfigurations {
            collect(configuration.workflowNodes)
        }
        return result
    }

    private static func referencedArgoCDConfigIDs(in profile: ReleaseProjectProfile) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        func collect(_ nodes: [ReleaseWorkflowNode]) {
            for node in nodes where node.kind == .argocdDeploy {
                guard let id = node.integrationID else { continue }
                if seen.insert(id).inserted { result.append(id) }
            }
        }
        collect(profile.testWorkflowNodes)
        for configuration in profile.releaseConfigurations {
            collect(configuration.workflowNodes)
        }
        return result
    }
}

private extension ReleaseDroneConfiguration {
    func hasSameContent(as other: ReleaseDroneConfiguration) -> Bool {
        self.name == other.name
            && self.serverURL == other.serverURL
            && self.repository == other.repository
            && self.promoteTargets == other.promoteTargets
    }
}

private extension ReleaseArgoCDConfiguration {
    func hasSameContent(as other: ReleaseArgoCDConfiguration) -> Bool {
        self.name == other.name
            && self.serverURL == other.serverURL
            && self.application == other.application
            && self.target == other.target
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

    public static var defaultTestWorkflowNodes: [ReleaseWorkflowNode] {
        [.pullTestBranch(), .mergeSourceToTest(), .pushTestBranch()]
    }

    /// 生产发布流程的固定执行项与可配置节点。
    public enum ProductionWorkflowStep: Hashable, Sendable {
        case mergeSourceBranch
        case node(ReleaseWorkflowNode)
        case pushReleaseBranch
    }

    /// 生产发布节点的有效顺序：版本号节点固定在合并之后、推送之前，
    /// 合并请求与标签构建等待节点保留配置顺序。
    public static func normalizedProductionWorkflowNodes(
        _ nodes: [ReleaseWorkflowNode]
    ) -> [ReleaseWorkflowNode] {
        let versionNode = nodes.first { $0.kind == .modifyVersion }
        let postPushNodes = nodes.filter {
            $0.kind == .createPullRequest || $0.kind == .waitVersionTagBuild
        }
        var result: [ReleaseWorkflowNode] = []
        if let versionNode {
            result.append(versionNode)
        }
        result.append(contentsOf: postPushNodes)
        return Array(result.prefix(maximumWorkflowNodes))
    }

    /// 生产发布的完整执行计划，包含固定的合并来源分支与推送发布分支步骤，
    /// 设置页预览与一键发布任务共用同一顺序，避免配置展示与实际执行不一致。
    public static func productionWorkflowSteps(
        for nodes: [ReleaseWorkflowNode]
    ) -> [ProductionWorkflowStep] {
        let normalized = normalizedProductionWorkflowNodes(nodes)
        var steps: [ProductionWorkflowStep] = [.mergeSourceBranch]
        if let versionNode = normalized.first(where: { $0.kind == .modifyVersion }) {
            steps.append(.node(versionNode))
        }
        steps.append(.pushReleaseBranch)
        for node in normalized where node.kind != .modifyVersion {
            steps.append(.node(node))
        }
        return steps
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
