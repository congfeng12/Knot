import Foundation

extension GitRepository {
    /// Returns the newest modification date among tracked and untracked
    /// non-ignored working-tree files. Used by the project column's optional
    /// recent-file-change ordering; returns nil when no regular files exist.
    public func latestWorkingTreeModificationDate() async -> Date? {
        let result: GitProcessResult
        do {
            result = try await executor.run(
                ["ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                in: rootURL,
                options: GitRunOptions(timeout: 30)
            )
        } catch {
            return nil
        }
        guard result.exitCode == 0 else { return nil }
        let paths = String(decoding: result.stdout, as: UTF8.self)
            .split(separator: "\0", omittingEmptySubsequences: true)
            .map(String.init)
        guard !paths.isEmpty else { return nil }
        let root = rootURL
        return await Task.detached(priority: .utility) {
            let manager = FileManager.default
            var latest: Date?
            for path in paths {
                let fileURL = root.appendingPathComponent(path)
                guard let values = try? fileURL.resourceValues(
                    forKeys: [.contentModificationDateKey, .isRegularFileKey]
                ), values.isRegularFile == true,
                   let modified = values.contentModificationDate else {
                    continue
                }
                if let current = latest {
                    if modified > current { latest = modified }
                } else {
                    latest = modified
                }
            }
            return latest
        }.value
    }
}
