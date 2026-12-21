import Foundation

/// A worktree entry reported by `git worktree list --porcelain`.
///
/// The list is always read from Git on demand; Knot does not keep its own
/// persistent worktree registry because external `git worktree add/remove`
/// operations are the source of truth.
public struct GitWorktree: Identifiable, Sendable, Equatable, Hashable {
    public let path: String
    public let headOID: String?
    /// Short branch name without the `refs/heads/` prefix. `nil` for detached
    /// HEAD or bare repositories.
    public let branchName: String?
    public let isDetached: Bool
    public let isBare: Bool
    public let isLocked: Bool
    public let lockReason: String?
    public let isPrunable: Bool
    public let pruneReason: String?
    /// The first record of `git worktree list` is always the main worktree.
    public let isMain: Bool

    public init(
        path: String,
        headOID: String?,
        branchName: String?,
        isDetached: Bool,
        isBare: Bool,
        isLocked: Bool,
        lockReason: String?,
        isPrunable: Bool,
        pruneReason: String?,
        isMain: Bool
    ) {
        self.path = path
        self.headOID = headOID
        self.branchName = branchName
        self.isDetached = isDetached
        self.isBare = isBare
        self.isLocked = isLocked
        self.lockReason = lockReason
        self.isPrunable = isPrunable
        self.pruneReason = pruneReason
        self.isMain = isMain
    }

    public var id: String { self.path }

    public var displayName: String {
        URL(fileURLWithPath: self.path).lastPathComponent
    }

    /// Whether this entry can be removed by Knot's safe (non-force) removal.
    public var isRemovable: Bool {
        !self.isMain && !self.isBare && !self.isLocked
    }

    /// Whether the worktree directory no longer exists or Git marked the
    /// registration as prunable. Such stale records still make Git refuse to
    /// check out the branch until pruned, but must not be treated as an active
    /// branch occupant in the UI.
    public var isMissingOnDisk: Bool {
        self.isPrunable || !FileManager.default.fileExists(atPath: self.path)
    }
}
