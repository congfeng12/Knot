import Foundation
import GitKit

/// One row of the commit graph: a commit together with the lane it occupies.
///
/// Lanes are zero-based columns; `laneCount` is the number of lanes that are
/// alive on this row, so a renderer can draw `laneCount` columns and highlight
/// the one at `lane`.
public struct CommitGraphRow: Sendable, Identifiable {
    public let commit: Commit
    public let lane: Int
    public let laneCount: Int

    public init(commit: Commit, lane: Int, laneCount: Int) {
        self.commit = commit
        self.lane = lane
        self.laneCount = laneCount
    }

    public var id: String { commit.oid }
}

/// Immutable, point-in-time view of a repository consumed by the UI layer.
///
/// `RepoSession` builds a fresh snapshot on every refresh and swaps it in
/// atomically, so views never observe a half-updated repository state.
public struct RepoSnapshot: Sendable {
    public var status: StatusSnapshot
    public var commits: [Commit]
    public var refs: [RefInfo]
    public var remotes: [RemoteInfo]
    public var stashes: [StashEntry]
    public var operation: OperationState
    public var graph: [CommitGraphRow]
    public var loadedAt: Date

    public init(
        status: StatusSnapshot,
        commits: [Commit],
        refs: [RefInfo],
        remotes: [RemoteInfo],
        stashes: [StashEntry],
        operation: OperationState,
        graph: [CommitGraphRow],
        loadedAt: Date
    ) {
        self.status = status
        self.commits = commits
        self.refs = refs
        self.remotes = remotes
        self.stashes = stashes
        self.operation = operation
        self.graph = graph
        self.loadedAt = loadedAt
    }

    /// Placeholder used before the first successful refresh and by previews.
    public static let empty = RepoSnapshot(
        status: .empty,
        commits: [],
        refs: [],
        remotes: [],
        stashes: [],
        operation: .idle,
        graph: [],
        loadedAt: .distantPast
    )
}
