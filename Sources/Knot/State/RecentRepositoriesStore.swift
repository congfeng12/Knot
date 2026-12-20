import Foundation

/// Persists recently opened repositories in UserDefaults.
///
/// The list is ordered by last opened time (newest first) and capped at ten
/// entries, matching the home screen's recent-projects grid/list default.
struct RecentRepositoriesStore {
    static let maximumCount = 10

    private let key = "knot.recentRepositories"
    private let openedAtKey = "knot.recentRepositoriesOpenedAt"
    private let defaults: UserDefaults
    private var normalizedPathCache: [String: String] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    mutating func load() -> [URL] {
        let entries = sortedEntries()
        return entries.prefix(Self.maximumCount).map { URL(fileURLWithPath: $0.path) }
    }

    @discardableResult
    mutating func add(_ url: URL) -> [URL] {
        let path = normalizedPath(url)
        let targetKey = canonicalKey(path)
        var entries = sortedEntries()
        entries.removeAll { canonicalKey($0.path) == targetKey }
        // Keep the newly opened entry strictly newest even when the system
        // clock is coarse or moves backwards.
        let latest = entries.map(\.openedAt).max() ?? 0
        let openedAt = max(Date().timeIntervalSince1970, latest + 0.001)
        entries.insert(Entry(path: path, openedAt: openedAt), at: 0)
        return persist(entries)
    }

    func removeAll() {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: openedAtKey)
    }

    mutating func remove(_ url: URL) -> [URL] {
        remove([url])
    }

    /// Batch removal for multi-selection on the home screen. Compares paths in
    /// resolved form so `/var` vs `/private/var` aliases are removed too.
    mutating func remove(_ urls: [URL]) -> [URL] {
        guard !urls.isEmpty else { return load() }
        let keys = Set(urls.map { canonicalKey(normalizedPath($0)) })
        var entries = sortedEntries()
        entries.removeAll { keys.contains(canonicalKey($0.path)) }
        return persist(entries)
    }

    private struct Entry {
        let path: String
        let openedAt: TimeInterval
    }

    /// Reads stored paths, deduplicates them and returns them newest-first.
    /// Older builds stored no timestamps; their array order (already newest
    /// first because `add` inserted at index zero) is used as a fallback.
    private mutating func sortedEntries() -> [Entry] {
        let rawPaths = defaults.stringArray(forKey: key) ?? []
        let timestamps = defaults.dictionary(forKey: openedAtKey) as? [String: TimeInterval] ?? [:]
        var seen = Set<String>()
        var entries: [Entry] = []

        for (index, rawPath) in rawPaths.enumerated() {
            let url = URL(fileURLWithPath: rawPath)
            let path = normalizedPath(url)
            guard seen.insert(canonicalKey(path)).inserted else { continue }
            let fallback = -Double(index)
            entries.append(
                Entry(path: path, openedAt: timestamps[path] ?? timestamps[rawPath] ?? fallback)
            )
        }

        return entries.sorted { lhs, rhs in
            if lhs.openedAt != rhs.openedAt {
                return lhs.openedAt > rhs.openedAt
            }
            return lhs.path < rhs.path
        }
    }

    @discardableResult
    private func persist(_ entries: [Entry]) -> [URL] {
        let limited = Array(entries.prefix(Self.maximumCount))
        let paths = limited.map(\.path)
        var timestamps: [String: TimeInterval] = [:]
        for entry in limited {
            timestamps[entry.path] = entry.openedAt
        }
        defaults.set(paths, forKey: key)
        defaults.set(timestamps, forKey: openedAtKey)
        return paths.map { URL(fileURLWithPath: $0) }
    }

    /// `/var` and `/private/var` (or a symlinked workspace) can name the same
    /// repository; resolve both so Recents never shows duplicates.
    private mutating func normalizedPath(_ url: URL) -> String {
        let raw = url.path
        if let cached = normalizedPathCache[raw] { return cached }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        if normalizedPathCache.count >= 256 {
            normalizedPathCache.removeAll(keepingCapacity: true)
        }
        normalizedPathCache[raw] = resolved
        return resolved
    }

    /// Case/Unicode-insensitive key for duplicate detection on macOS volumes.
    private func canonicalKey(_ normalizedPath: String) -> String {
        normalizedPath
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }
}
