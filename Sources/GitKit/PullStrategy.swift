import Foundation

/// How Pull reconciles local commits with the upstream branch.
public enum PullStrategy: String, CaseIterable, Sendable, Identifiable {
    /// Merge the upstream branch, creating a merge commit when histories diverge.
    case merge
    /// Rebase local commits onto the upstream branch for linear history.
    case rebase
    /// Only allow fast-forward; fail when histories have diverged.
    case fastForwardOnly

    public var id: String { rawValue }
}
