import Foundation

/// Auto-grouping rules and shared presentation metadata for worktree project tabs.
public enum WorktreeProjectGrouping {
    /// Setting key controlling whether same-repository project tabs merge into a group.
    public static let settingKey = "settings.groupWorktreeProjects"
    /// Persisted collapsed keys for automatic worktree groups.
    public static let collapsedDefaultsKey = "knot.collapsedWorktreeGroups"
    public static let defaultEnabled = true
    /// Distinct from ProjectGroup.systemImage so groups and worktrees stay visually distinct.
    public static let systemImage = "square.stack.3d.down.right"

    public struct Tab<ID: Hashable>: Equatable {
        public let id: ID
        public let commonGitDirectoryPath: String
        public let isLinkedWorktree: Bool

        public init(id: ID, commonGitDirectoryPath: String, isLinkedWorktree: Bool) {
            self.id = id
            self.commonGitDirectoryPath = commonGitDirectoryPath
            self.isLinkedWorktree = isLinkedWorktree
        }
    }

    public enum Entry<ID: Hashable>: Equatable {
        case tab(ID)
        case group(key: String, members: [ID])
    }

    /// Groups project tabs that share a common Git directory when at least one
    /// is a linked worktree and at least two tabs are open. Each group is
    /// emitted at its first member's original position; when disabled every
    /// tab is returned individually.
    public static func ungroupedEntries<ID: Hashable>(
        _ tabs: [Tab<ID>],
        enabled: Bool
    ) -> [Entry<ID>] {
        guard enabled else { return tabs.map { .tab($0.id) } }
        var membersByKey: [String: [ID]] = [:]
        var hasLinkedByKey: [String: Bool] = [:]
        for tab in tabs {
            let key = Self.normalizedKey(tab.commonGitDirectoryPath)
            membersByKey[key, default: []].append(tab.id)
            hasLinkedByKey[key, default: false] = hasLinkedByKey[key, default: false] || tab.isLinkedWorktree
        }
        var groupableKeys = Set<String>()
        for (key, members) in membersByKey where members.count > 1 && hasLinkedByKey[key] == true {
            groupableKeys.insert(key)
        }
        var emitted = Set<String>()
        var result: [Entry<ID>] = []
        result.reserveCapacity(tabs.count)
        for tab in tabs {
            let key = Self.normalizedKey(tab.commonGitDirectoryPath)
            if groupableKeys.contains(key) {
                guard emitted.insert(key).inserted,
                      let members = membersByKey[key] else { continue }
                result.append(.group(key: key, members: members))
            } else {
                result.append(.tab(tab.id))
            }
        }
        return result
    }

    /// Derives a repository display name from the shared `.git` directory path
    /// for worktree tabs whose main project tab is not open.
    public static func repositoryName(fromCommonGitDirectoryPath path: String) -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if url.lastPathComponent == ".git" {
            return url.deletingLastPathComponent().lastPathComponent
        }
        return url.lastPathComponent
    }

    /// Canonical path used as the grouping key for a common Git directory.
    public static func normalizedKey(_ path: String) -> String {
        URL(fileURLWithPath: path)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }
}
