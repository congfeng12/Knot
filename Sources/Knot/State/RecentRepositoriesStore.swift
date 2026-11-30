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
        return paths.map { URL(fileURLWithPath: $0) }
    }

    @discardableResult
    func add(_ url: URL) -> [URL] {
        let standardized = url.standardizedFileURL
        var paths = defaults.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == standardized.path }
        paths.insert(standardized.path, at: 0)
        let limited = Array(paths.prefix(12))
        defaults.set(limited, forKey: key)
        return limited.map { URL(fileURLWithPath: $0) }
    }

    func remove(_ url: URL) -> [URL] {
        let standardized = url.standardizedFileURL.path
        var paths = defaults.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == standardized }
        defaults.set(paths, forKey: key)
        return paths.map { URL(fileURLWithPath: $0) }
    }
}
