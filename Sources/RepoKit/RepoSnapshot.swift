import Foundation
import GitKit

/// One row of the commit graph: a commit together with every lane/edge that
/// crosses its row.
///
/// Lanes are zero-based columns. `lane` is the column the commit's node is drawn
/// in and `laneCount` is how many columns the row needs (the widest of the top
/// ports, the bottom ports and the node).
///
/// Each row is a self-contained description of the edges around its node, so a
/// renderer never has to look at neighbouring rows:
///
/// * `topLanes` — lanes crossing the row's top edge (`lane -> palette index`).
///   A lane that was waiting for this commit ends at the node instead of
///   continuing through the row.
/// * `bottomLanes` — lanes crossing the row's bottom edge. The node's lane
///   continues into its first parent, additional parents (a merge) open new
///   lanes, and lanes that merely pass by keep their column and colour.
/// * `incomingLanes` — lanes, other than the node's own lane, whose awaited
///   commit is this one; they converge into the node from above. Empty for
///   ordinary linear history and non-empty where branches meet.
/// * `colorIndex` — palette index of the node (the colour of its own lane).
///
/// `bottomLanes` of a row equals `topLanes` of the next row, except for a
/// parentless commit: its lane has no continuation but still owns a bottom port
/// so the line visibly ends at the row edge instead of dangling mid-row.
public struct CommitGraphRow: Sendable, Identifiable {
    public let commit: Commit
    public let lane: Int
    public let laneCount: Int
    /// Palette index (0..<`KnotTheme.Colors.graphPalette.count`) of the node.
    public let colorIndex: Int
    /// Lanes crossing the top edge of the row (`lane -> palette index`).
    public let topLanes: [Int: Int]
    /// Lanes crossing the bottom edge of the row (`lane -> palette index`).
    public let bottomLanes: [Int: Int]
    /// Lanes converging into this commit's node, excluding the node's own lane.
    public let incomingLanes: [Int]

    public init(
        commit: Commit,
        lane: Int,
        laneCount: Int,
        colorIndex: Int,
        topLanes: [Int: Int],
        bottomLanes: [Int: Int],
        incomingLanes: [Int]
    ) {
        self.commit = commit
        self.lane = lane
        self.laneCount = laneCount
        self.colorIndex = colorIndex
        self.topLanes = topLanes
        self.bottomLanes = bottomLanes
        self.incomingLanes = incomingLanes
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
