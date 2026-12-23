import Foundation

/// Discovers Git repository project folders inside a selected parent directory.
/// Visible child directories are scanned recursively up to ten levels below the
/// parent; a repository itself is never descended into when scanning a parent.
public enum RepositoryDirectoryScanner {
    /// Maximum number of directory levels scanned below the selected parent.
    /// A direct child is level 1; a repository at level 10 is included.
    public static let maximumDepth = 10

    /// Returns the subdirectories of `parent` within `maximumDepth` levels that
    /// contain a `.git` marker (directory for a normal repository or file for a
    /// linked worktree/submodule), sorted by discovery order: directory names
    /// are compared level by level. Hidden directories, non-directory entries
    /// and entries inside an already discovered repository are ignored.
    ///
    /// Throws when `parent` cannot be listed (for example, missing directory
    /// or permission denied) so the caller can surface the underlying error.
    /// Unreadable nested directories are skipped so one restricted branch does
    /// not block discovery of other projects.
    public static func repositorySubdirectories(in parent: URL) throws -> [URL] {
        try repositorySubdirectories(in: parent, maximumDepth: maximumDepth)
    }

    /// Same as `repositorySubdirectories(in:)` with an explicit depth limit.
    /// `maximumDepth` is clamped to zero or greater.
    public static func repositorySubdirectories(
        in parent: URL,
        maximumDepth: Int
    ) throws -> [URL] {
        let fileManager = FileManager.default
        let depthLimit = max(0, maximumDepth)
        var visitedDirectories = Set<String>()
        var repositories: [URL] = []

        visitedDirectories.insert(Self.canonicalKey(parent))

        func visitChildren(of directory: URL, childDepth: Int, propagateListError: Bool) throws {
            let children: [URL]
            do {
                children = try fileManager.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                if propagateListError {
                    throw error
                }
                return
            }
            let sortedChildren = children.sorted { lhs, rhs in
                let order = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
                if order == .orderedSame {
                    return lhs.path < rhs.path
                }
                return order == .orderedAscending
            }
            for child in sortedChildren {
                let name = child.lastPathComponent
                guard !name.isEmpty, !name.hasPrefix(".") else { continue }
                guard Self.isDirectory(child, fileManager: fileManager) else { continue }
                let key = Self.canonicalKey(child)
                guard visitedDirectories.insert(key).inserted else { continue }
                let marker = child.appendingPathComponent(".git")
                if fileManager.fileExists(atPath: marker.path) {
                    repositories.append(child)
                    continue
                }
                if childDepth < depthLimit {
                    try? visitChildren(
                        of: child,
                        childDepth: childDepth + 1,
                        propagateListError: false
                    )
                }
            }
        }

        try visitChildren(of: parent, childDepth: 1, propagateListError: true)
        return repositories
    }

    private static func canonicalKey(_ url: URL) -> String {
        url
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return false
        }
        return isDirectory.boolValue
    }
}
