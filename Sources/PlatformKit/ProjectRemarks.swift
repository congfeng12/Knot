import Foundation

/// Visible project names for a sidebar row or recent-project cell.
public struct ProjectDisplayNames: Equatable, Sendable {
    public let primary: String
    public let secondary: String?

    public init(primary: String, secondary: String?) {
        self.primary = primary
        self.secondary = secondary
    }
}

/// Resolves the project-column naming hierarchy:
/// custom remark > folder name > remote repository name (lighter second line).
public enum ProjectDisplayNameResolver {
    public static func resolve(
        folderName: String,
        serviceName: String?,
        remark: String?
    ) -> ProjectDisplayNames {
        let folder = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedRemark = remark?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let primary = cleanedRemark.isEmpty ? folderName : cleanedRemark
        let remote = serviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // A different remote repository name is the project's real name and
        // gets the lighter second line, matching the worktree folder use case.
        if !remote.isEmpty, differs(remote, primary) {
            return ProjectDisplayNames(primary: primary, secondary: remote)
        }
        // When a custom remark replaces the folder name and there is no
        // distinct remote name, keep the actual folder visible underneath.
        if !cleanedRemark.isEmpty, !folder.isEmpty, differs(folder, primary) {
            return ProjectDisplayNames(primary: primary, secondary: folder)
        }
        return ProjectDisplayNames(primary: primary, secondary: nil)
    }

    private static func differs(_ lhs: String, _ rhs: String) -> Bool {
        lhs.caseInsensitiveCompare(rhs) != .orderedSame
    }
}

/// Persists user-defined project remarks in UserDefaults, keyed by canonical
/// repository path. WorkspaceSnapshotStore backs the same key for updates.
public struct ProjectRemarkStore {
    public static let storageKey = "knot.projectRemarks"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> [String: String] {
        guard let raw = defaults.dictionary(forKey: Self.storageKey) else {
            return [:]
        }
        var result: [String: String] = [:]
        for (key, value) in raw {
            guard !key.isEmpty, let text = value as? String else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result[key] = trimmed
            }
        }
        return result
    }

    public func save(_ remarks: [String: String]) {
        var cleaned: [String: String] = [:]
        for (key, value) in remarks {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, !trimmed.isEmpty {
                cleaned[key] = trimmed
            }
        }
        if cleaned.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else {
            defaults.set(cleaned, forKey: Self.storageKey)
        }
    }
}
