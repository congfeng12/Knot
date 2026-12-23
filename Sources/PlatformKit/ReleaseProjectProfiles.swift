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

/// 单个项目的一键发布/发布分支配置。
public struct ReleaseProjectProfile: Codable, Hashable, Sendable {
    public var branchPrefixes: String
    public var baseBranch: String
    public var updateVersionEnabled: Bool
    public var pushEnabled: Bool
    public var createPullRequestEnabled: Bool
    public var commitMessageTemplate: String
    public var pullRequestTitleTemplate: String
    public var versionRules: [ReleaseVersionFileRule]
    public var testBranch: String
    public var droneEnabled: Bool
    public var droneServerURL: String
    public var droneRepository: String
    public var dronePromoteTarget: String

    public init(
        branchPrefixes: String = ReleaseAutomationSettings.defaultPrefixes,
        baseBranch: String = "",
        updateVersionEnabled: Bool = ReleaseAutomationSettings.defaultUpdateVersion,
        pushEnabled: Bool = ReleaseAutomationSettings.defaultPush,
        createPullRequestEnabled: Bool = ReleaseAutomationSettings.defaultCreatePullRequest,
        commitMessageTemplate: String = ReleaseAutomationSettings.defaultCommitMessage,
        pullRequestTitleTemplate: String = ReleaseAutomationSettings.defaultPullRequestTitle,
        versionRules: [ReleaseVersionFileRule] = [],
        testBranch: String = ReleaseAutomationSettings.defaultTestBranch,
        droneEnabled: Bool = false,
        droneServerURL: String = ReleaseAutomationSettings.defaultDroneServerURL,
        droneRepository: String = "",
        dronePromoteTarget: String = ReleaseAutomationSettings.defaultDronePromoteTarget
    ) {
        self.branchPrefixes = branchPrefixes
        self.baseBranch = baseBranch
        self.updateVersionEnabled = updateVersionEnabled
        self.pushEnabled = pushEnabled
        self.createPullRequestEnabled = createPullRequestEnabled
        self.commitMessageTemplate = commitMessageTemplate
        self.pullRequestTitleTemplate = pullRequestTitleTemplate
        self.versionRules = versionRules
        self.testBranch = testBranch
        self.droneEnabled = droneEnabled
        self.droneServerURL = droneServerURL
        self.droneRepository = droneRepository
        self.dronePromoteTarget = dronePromoteTarget
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        branchPrefixes = try container.decodeIfPresent(String.self, forKey: .branchPrefixes)
            ?? ReleaseAutomationSettings.defaultPrefixes
        baseBranch = try container.decodeIfPresent(String.self, forKey: .baseBranch) ?? ""
        updateVersionEnabled = try container.decodeIfPresent(Bool.self, forKey: .updateVersionEnabled)
            ?? ReleaseAutomationSettings.defaultUpdateVersion
        pushEnabled = try container.decodeIfPresent(Bool.self, forKey: .pushEnabled)
            ?? ReleaseAutomationSettings.defaultPush
        createPullRequestEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .createPullRequestEnabled
        ) ?? ReleaseAutomationSettings.defaultCreatePullRequest
        commitMessageTemplate = try container.decodeIfPresent(
            String.self,
            forKey: .commitMessageTemplate
        ) ?? ReleaseAutomationSettings.defaultCommitMessage
        pullRequestTitleTemplate = try container.decodeIfPresent(
            String.self,
            forKey: .pullRequestTitleTemplate
        ) ?? ReleaseAutomationSettings.defaultPullRequestTitle
        versionRules = try container.decodeIfPresent(
            [ReleaseVersionFileRule].self,
            forKey: .versionRules
        ) ?? []
        testBranch = try container.decodeIfPresent(String.self, forKey: .testBranch)
            ?? ReleaseAutomationSettings.defaultTestBranch
        droneEnabled = try container.decodeIfPresent(Bool.self, forKey: .droneEnabled) ?? false
        droneServerURL = try container.decodeIfPresent(String.self, forKey: .droneServerURL)
            ?? ReleaseAutomationSettings.defaultDroneServerURL
        droneRepository = try container.decodeIfPresent(String.self, forKey: .droneRepository) ?? ""
        dronePromoteTarget = try container.decodeIfPresent(String.self, forKey: .dronePromoteTarget)
            ?? ReleaseAutomationSettings.defaultDronePromoteTarget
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
    public static let defaultDroneServerURL = "https://drone-inc.dingteam.com"
    public static let defaultDronePromoteTarget = "production"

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
