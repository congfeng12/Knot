import Foundation

/// Persists recently opened repositories in UserDefaults.
struct RecentRepositoriesStore {
    private let key = "knot.recentRepositories"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [URL] {
        guard let paths = defaults.stringArray(forKey: key) else { return [] }
        return deduplicated(paths).map { URL(fileURLWithPath: $0) }
    }

    @discardableResult
    func add(_ url: URL) -> [URL] {
        var paths = defaults.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == normalizedPath(url) }
        paths.insert(normalizedPath(url), at: 0)
        let limited = Array(deduplicated(paths).prefix(12))
        defaults.set(limited, forKey: key)
        return limited.map { URL(fileURLWithPath: $0) }
    }

    func removeAll() {
        defaults.removeObject(forKey: key)
    }

    func remove(_ url: URL) -> [URL] {
        let path = normalizedPath(url)
        var paths = defaults.stringArray(forKey: key) ?? []
        // Older builds stored unnormalized paths. Compare both sides in the
        // resolved form so a `/var` vs `/private/var` alias is also removed.
        paths.removeAll { normalizedPath(URL(fileURLWithPath: $0)) == path }
        defaults.set(paths, forKey: key)
        return paths.map { URL(fileURLWithPath: $0) }
    }

    /// `/var` and `/private/var` (or a symlinked workspace) can name the same
    /// repository; resolve both so Recents never shows duplicates.
    private func normalizedPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func deduplicated(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for path in paths {
            let normalized = URL(fileURLWithPath: path)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }
        return result
    }
}
