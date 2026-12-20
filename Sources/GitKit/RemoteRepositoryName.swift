import Foundation

/// Derives a human-readable service/repository name from a Git remote URL.
///
/// Worktrees or branch directories such as `cf_2026_q4_056` are often named
/// after a task instead of the repository; showing the remote repository name
/// alongside the folder name makes it clear which service the worktree belongs
/// to.
public enum RemoteRepositoryName {
    /// Resolves the repository name from the most representative remote
    /// (`origin` when present, otherwise the first configured remote).
    public static func serviceName(in remotes: [RemoteInfo]) -> String? {
        guard !remotes.isEmpty else { return nil }
        let ordered = remotes.sorted { lhs, rhs in
            if lhs.name == "origin" { return true }
            if rhs.name == "origin" { return false }
            return lhs.name < rhs.name
        }
        for remote in ordered {
            if let name = serviceName(fromRemoteURL: remote.fetchURL) {
                return name
            }
            if let name = serviceName(fromRemoteURL: remote.pushURL) {
                return name
            }
        }
        return nil
    }

    /// Parses HTTPS, SSH (`git@host:owner/repo.git`) and local-path remotes.
    public static func serviceName(fromRemoteURL raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if let queryOrFragment = value.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            value = String(value[..<queryOrFragment])
        }
        while value.hasSuffix("/") { value.removeLast() }
        if value.lowercased().hasSuffix(".git") {
            value.removeLast(4)
        }
        guard !value.isEmpty else { return nil }

        let candidate: String
        if let schemeRange = value.range(of: "://") {
            let remainder = value[schemeRange.upperBound...]
            let path = remainder.split(separator: "/").dropFirst()
            candidate = path.last.map(String.init) ?? ""
        } else if let colon = value.lastIndex(of: ":"), !value.contains("/") || value[..<colon].contains("@") {
            candidate = value[value.index(after: colon)...]
                .split(separator: "/")
                .last
                .map(String.init) ?? ""
        } else {
            candidate = value.split(separator: "/").last.map(String.init) ?? ""
        }

        let decoded = candidate.removingPercentEncoding ?? candidate
        let leaf = decoded.split(separator: "/").last.map(String.init) ?? decoded
        let name = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        return name
    }
}
