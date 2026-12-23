import Foundation
import GitKit
import PlatformKit

extension ReleaseProjectProfileStore {
    @MainActor
    static func identity(for model: RepoViewModel) -> ReleaseProjectIdentity {
        ReleaseProjectIdentity.resolve(
            remotes: model.snapshot.remotes,
            repositoryURL: model.repositoryURL,
            preferredName: model.repositoryName
        )
    }
}

/// 多发布配置在设置页、触发发布选择弹窗等处的展示标题。
enum ReleaseConfigurationPresentation {
    static func title(for configuration: ReleaseConfiguration, index: Int) -> String {
        let name = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let fallback = L10n.tFormat("发布配置 %d", index + 1)
        let prefixes = ReleaseAutomationSettings.normalizedPrefixes(configuration.branchPrefixes)
        let prefixText = prefixes.isEmpty
            ? L10n.t("全部分支")
            : prefixes.joined(separator: ", ")
        return "\(fallback) · \(prefixText)"
    }
}
