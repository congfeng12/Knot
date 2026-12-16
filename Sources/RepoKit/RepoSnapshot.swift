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
/// `bottomLanes` normally feeds the next row's `topLanes`. Exceptions are a
/// parentless commit (its lane still owns a bottom port so the line ends at the
/// row edge) and lanes dropped by compaction/ghost-lane cleanup, so renderers
/// must consume the ports as supplied rather than reconstruct them.
public struct CommitGraphRow: Sendable, Identifiable {
    /// Commit rendered on this row.
    public let commit: Commit
    /// Zero-based horizontal lane of this commit's node.
    public let lane: Int
    /// Number of lanes needed by this row; renderers size the graph column from it.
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

/// Immutable view of a repository consumed by the UI layer.
///
/// `RepoSession` builds a fresh value on every refresh and publishes it in one
/// assignment, so views never observe a partially written value. The contents
/// are a best-effort coherent read: status, refs, history and stashes come from
/// separate concurrent git calls and may reflect slightly different instants.
public struct RepoSnapshot: Sendable {
    public var status: StatusSnapshot
    public var commits: [Commit]
    public var refs: [RefInfo]
    /// Total number of tags in the repository. `refs` may contain only the
    /// newest few tags, so this is the authoritative count for “load more”.
    public var tagCount: Int
    public var remotes: [RemoteInfo]
    public var stashes: [StashEntry]
    public var operation: OperationState
    public var graph: [CommitGraphRow]
    /// True when git has at least one commit older than the loaded page.
    public var hasMoreCommits: Bool
    /// Commits reachable from every ref (`rev-list --count --all`), i.e. the
    /// size of the history "Load more" pages through. Nil until known.
    public var totalCommits: Int?
    /// True when History stopped at `HistoryPagination.maxLoadedCommits`
    /// instead of reaching the end of the repository. The UI keeps the
    /// loaded/total counter but stops offering "Load more".
    public var historyLimitReached: Bool
    public var loadedAt: Date
    /// True when refs changed while a multi-page History window was preserved.
    /// The UI can show a "history has updates" hint; a manual refresh reloads
    /// the first page in the current filter.
    public var historyStale: Bool
    /// Monotonic publication counter for discarding stale async results.
    public var snapshotRevision: UInt64
    /// Changes only when status entries, branch tracking or operation state change.
    public var statusRevision: UInt64
    /// Changes when refs, displayed tags, tag count or HEAD symbolic state change.
    public var refsRevision: UInt64
    /// Changes on a full History reload, filter change or loaded page append.
    public var historyDataRevision: UInt64
    /// Commits reachable from local branches but not from remote-tracking refs.
    public var unpushedCommitOIDs: Set<String>
    /// Commits reachable from the current branch's upstream but not local HEAD.
    public var unpulledCommitOIDs: Set<String>

    public init(
        status: StatusSnapshot,
        commits: [Commit],
        refs: [RefInfo],
        tagCount: Int = 0,
        remotes: [RemoteInfo],
        stashes: [StashEntry],
        operation: OperationState,
        graph: [CommitGraphRow],
        hasMoreCommits: Bool = false,
        totalCommits: Int? = nil,
        historyLimitReached: Bool = false,
        loadedAt: Date,
        historyStale: Bool = false,
        snapshotRevision: UInt64 = 0,
        statusRevision: UInt64 = 0,
        refsRevision: UInt64 = 0,
        historyDataRevision: UInt64 = 0,
        unpushedCommitOIDs: Set<String> = [],
        unpulledCommitOIDs: Set<String> = []
    ) {
        self.status = status
        self.commits = commits
        self.refs = refs
        self.tagCount = tagCount
        self.remotes = remotes
        self.stashes = stashes
        self.operation = operation
        self.graph = graph
        self.hasMoreCommits = hasMoreCommits
        self.totalCommits = totalCommits
        self.historyLimitReached = historyLimitReached
        self.loadedAt = loadedAt
        self.historyStale = historyStale
        self.snapshotRevision = snapshotRevision
        self.statusRevision = statusRevision
        self.refsRevision = refsRevision
        self.historyDataRevision = historyDataRevision
        self.unpushedCommitOIDs = unpushedCommitOIDs
        self.unpulledCommitOIDs = unpulledCommitOIDs
    }

    /// Placeholder used before the first successful refresh and by previews.
    public static let empty = RepoSnapshot(
        status: .empty,
        commits: [],
        refs: [],
        tagCount: 0,
        remotes: [],
        stashes: [],
        operation: .idle,
        graph: [],
        loadedAt: .distantPast
    )
}
