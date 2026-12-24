import Foundation

/// Discovers Git repository project folders inside a selected parent directory.
/// Visible child directories are scanned recursively up to ten levels below the
/// parent; a repository itself is never descended into when scanning a parent.
public enum RepositoryDirectoryScanner {
    /// Maximum number of directory levels scanned below the selected parent.
    /// A direct child is level 1; a repository at level 10 is included.
    public static let maximumDepth = 10

    /// 判断目录是否是一个仅执行了 `git init`、尚无任何提交/引用的“未出生”仓库。
    /// 这种 `.git` 通常是误初始化产生的容器目录，扫描时应跳过它并继续检查子目录；
    /// 正常有提交、detached HEAD 或指向缺失目录的 `.git` 文件都不会被误判。
    public static func isUnbornRepository(at url: URL) -> Bool {
        let fileManager = FileManager.default
        let gitDirectory = url.appendingPathComponent(".git", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: gitDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        // A linked worktree gitdir stores its common refs elsewhere; never
        // classify it as an unborn container from the local directory alone.
        guard !fileManager.fileExists(atPath: gitDirectory.appendingPathComponent("commondir").path) else {
            return false
        }
        let headURL = gitDirectory.appendingPathComponent("HEAD")
        guard let head = try? String(contentsOf: headURL, encoding: .utf8) else {
            return false
        }
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("ref: ") else {
            return false
        }
        let targetRef = String(trimmed.dropFirst(5))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetRef.isEmpty else { return false }
        let refFile = gitDirectory.appendingPathComponent(targetRef)
        if fileManager.fileExists(atPath: refFile.path) {
            return false
        }
        return !hasAnyRefs(in: gitDirectory, fileManager: fileManager)
    }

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
                if fileManager.fileExists(atPath: marker.path),
                   !Self.isUnbornRepository(at: child) {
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

    private static func hasAnyRefs(in gitDirectory: URL, fileManager: FileManager) -> Bool {
        let refsURL = gitDirectory.appendingPathComponent("refs", isDirectory: true)
        if let enumerator = fileManager.enumerator(
            at: refsURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let file as URL in enumerator {
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: file.path, isDirectory: &isDirectory),
                   !isDirectory.boolValue {
                    return true
                }
            }
        }
        let packedRefsURL = gitDirectory.appendingPathComponent("packed-refs")
        if let packed = try? String(contentsOf: packedRefsURL, encoding: .utf8) {
            for line in packed.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("^") {
                    return true
                }
            }
        }
        let reftableURL = gitDirectory.appendingPathComponent("reftable", isDirectory: true)
        if let enumerator = fileManager.enumerator(
            at: reftableURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let file as URL in enumerator {
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: file.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue else { continue }
                if file.lastPathComponent == "tables.list" {
                    if let content = try? String(contentsOf: file, encoding: .utf8),
                       content.split(whereSeparator: \.isNewline).contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        return true
                    }
                    continue
                }
                if let values = try? file.resourceValues(forKeys: [.fileSizeKey]),
                   (values.fileSize ?? 0) > 0 {
                    return true
                }
            }
        }
        return false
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
