import Foundation

/// A repository-level Git author override remembered by Settings.
///
/// The actual identity is written to `.git/config`, so command-line Git and
/// every other client see the same value; this record only powers the list in
/// Settings and survives restarts.
struct ProjectGitIdentity: Codable, Identifiable, Hashable {
    var path: String
    var name: String
    var email: String

    var id: String { path }

    var displayPath: String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

enum ProjectGitIdentityStore {
    private static let key = "settings.projectIdentities"

    static func load() -> [ProjectGitIdentity] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let entries = try? JSONDecoder().decode([ProjectGitIdentity].self, from: data)
        else { return [] }

        var seen: Set<String> = []
        return entries.filter { entry in
            guard !entry.path.isEmpty, !entry.name.isEmpty, !entry.email.isEmpty else { return false }
            return seen.insert(entry.path).inserted
        }
    }

    static func save(_ entries: [ProjectGitIdentity]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}