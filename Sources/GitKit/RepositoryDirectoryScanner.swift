import Foundation

/// Discovers Git repository project folders directly inside a selected parent
/// directory. Only the immediate, visible child directories are considered;
/// a repository itself is never descended into when scanning a parent.
public enum RepositoryDirectoryScanner {
    /// Returns the immediate subdirectories of `parent` that contain a `.git`
    /// marker (directory for a normal repository or file for a linked
    /// worktree/submodule), sorted by display name. Hidden directories and
    /// non-directory entries are ignored.
    ///
    /// Throws when `parent` cannot be listed (for example, missing directory
    /// or permission denied) so the caller can surface the underlying error.
    public static func repositorySubdirectories(in parent: URL) throws -> [URL] {
        let fileManager = FileManager.default
        let children = try fileManager.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        let sortedChildren = children.sorted { lhs, rhs in
            let order = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
            if order == .orderedSame {
                return lhs.path < rhs.path
            }
            return order == .orderedAscending
        }
        var seen = Set<String>()
        var repositories: [URL] = []
        for child in sortedChildren {
            let name = child.lastPathComponent
            guard !name.isEmpty, !name.hasPrefix(".") else { continue }
            guard Self.isDirectory(child, fileManager: fileManager) else { continue }
            let marker = child.appendingPathComponent(".git")
            guard fileManager.fileExists(atPath: marker.path) else { continue }
            let key = child
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
                .precomposedStringWithCanonicalMapping
                .lowercased()
            guard seen.insert(key).inserted else { continue }
            repositories.append(child)
        }
        return repositories
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return false
        }
        return isDirectory.boolValue
    }
}
