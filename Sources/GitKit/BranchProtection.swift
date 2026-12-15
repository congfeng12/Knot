import Foundation

/// Repository-level safety policy for destructive branch operations.
///
/// The default/main branches are protected even when they are not checked out:
/// Git's own “cannot delete the current branch” check is not enough after a
/// checkout, and a forced local deletion can otherwise discard the branch that
/// other branches and remotes depend on.
public enum BranchProtection {
    /// Common names for the repository's primary branch. Protection is exact
    /// for local branches; remote names are checked by their final path
    /// component (`origin/main`, `upstream/release/master`, ...).
    public static let protectedShortNames: Set<String> = ["main", "master", "trunk"]

    public static func isProtectedLocalBranch(
        _ name: String,
        defaultBranch: String? = nil
    ) -> Bool {
        if let defaultBranch,
           name.caseInsensitiveCompare(defaultBranch) == .orderedSame {
            return true
        }
        return protectedShortNames.contains(name.lowercased())
    }

    public static func isProtectedRemoteBranch(
        _ name: String,
        defaultBranch: String? = nil
    ) -> Bool {
        let leaf = name
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? name
        if let defaultBranch,
           leaf.caseInsensitiveCompare(defaultBranch) == .orderedSame {
            return true
        }
        return protectedShortNames.contains(leaf.lowercased())
    }
}
