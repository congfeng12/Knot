import Foundation
import GitKit

/// 发布分支工作流设置与版本号文件规则持久化。
enum ReleaseAutomationSettings {
    static let prefixesKey = "settings.release.branchPrefixes"
    static let baseBranchKey = "settings.release.baseBranch"
    static let versionRulesKey = "settings.release.versionRules"
    static let mergeSourceKey = "settings.release.step.mergeSource"
    static let updateVersionKey = "settings.release.step.updateVersion"
    static let pushKey = "settings.release.step.push"
    static let createPullRequestKey = "settings.release.step.createPullRequest"
    static let commitMessageKey = "settings.release.commitMessage"
    static let pullRequestTitleKey = "settings.release.pullRequestTitle"

    static let defaultPrefixes = "release/"
    static let defaultCommitMessage = "chore(release): {version}"
    static let defaultPullRequestTitle = "Release {version}"
    static let defaultMergeSource = true
    static let defaultUpdateVersion = true
    static let defaultPush = true
    static let defaultCreatePullRequest = true

    static func normalizedPrefixes(_ raw: String) -> [String] {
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

    static func matchesBranch(_ name: String, prefixesRaw: String) -> Bool {
        let prefixes = normalizedPrefixes(prefixesRaw)
        guard !prefixes.isEmpty else { return true }
        return prefixes.contains { name.hasPrefix($0) }
    }

    static func loadVersionRules(from defaults: UserDefaults = .standard) -> [ReleaseVersionFileRule] {
        guard let data = defaults.data(forKey: versionRulesKey) else { return [] }
        return (try? JSONDecoder().decode([ReleaseVersionFileRule].self, from: data)) ?? []
    }

    static func saveVersionRules(
        _ rules: [ReleaseVersionFileRule],
        to defaults: UserDefaults = .standard
    ) {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        defaults.set(data, forKey: versionRulesKey)
    }

    static func applyTemplate(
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
