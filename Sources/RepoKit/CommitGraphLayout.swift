import Foundation
import GitKit

/// Assigns each commit a graph lane and the edges that cross its row.
///
/// The algorithm mirrors the classic "swim lane" layout used by git GUIs:
///
/// * `lanes` is a dense array of live lanes. Each lane remembers the commit oid
///   it expects to encounter next and the palette colour it was born with.
/// * A commit first looks for the leftmost lane already waiting for it; if none
///   exists it opens a new lane at the right edge.
/// * The lane then expects the commit's first parent and keeps its colour;
///   additional parents (a merge) open fresh lanes with fresh palette colours.
/// * Lanes that waited for the same commit but lost the race converge into the
///   node: they are reported as `incomingLanes` so the renderer can bend their
///   lines into the node.
/// * Lanes that no longer expect anything are dropped and the array is compacted
///   after every row, keeping lane indices dense. Compaction shifts the indices
///   of the lanes to the right of a removed lane; every surviving lane keeps its
///   colour, so the row below finds each lane where this row's `bottomLanes`
///   reported it.
///
/// Input order is the order produced by `git log` (newest → oldest), and the
/// returned rows preserve that order.
public enum CommitGraphLayout {
    /// Palette entries used for lane colours; must match
    /// `KnotTheme.Colors.graphPalette.count`.
    private static let paletteCount = 3

    /// A live lane: the commit oid it waits for plus its palette colour.
    fileprivate struct Lane: Sendable {
        var expectedOID: String?
        var colorIndex: Int
    }

    /// Incremental layout state so loading another History page does not
    /// recompute every already-visible row.
    public struct State: Sendable {
        fileprivate var lanes: [Lane]
        fileprivate var colorCursor: Int
        fileprivate var seeded: Bool

        fileprivate init(lanes: [Lane] = [], colorCursor: Int = 1, seeded: Bool = false) {
            self.lanes = lanes
            self.colorCursor = colorCursor
            self.seeded = seeded
        }
    }

    /// Lays out `commits` (newest first) into rows with lane assignments and the
    /// lane edges crossing the top and bottom edge of every row.
    public static func layout(commits: [Commit]) -> [CommitGraphRow] {
        layoutWithState(commits: commits).rows
    }

    /// Lays out a fresh sequence and returns both the rows and the resumable state.
    public static func layoutWithState(commits: [Commit]) -> (rows: [CommitGraphRow], state: State) {
        var state = State()
        let rows = append(commits: commits, to: &state)
        return (rows, state)
    }

    /// Appends rows to an existing state. The first call seeds lane 0 with the
    /// first commit to preserve the "top port" visual convention; subsequent
    /// calls continue from the compacted lanes/color cursor.
    public static func append(commits: [Commit], to state: inout State) -> [CommitGraphRow] {
        guard !commits.isEmpty else { return [] }

        var rows: [CommitGraphRow] = []
        rows.reserveCapacity(commits.count)

        if !state.seeded {
            state.lanes = [Lane(expectedOID: commits[0].oid, colorIndex: 0)]
            state.colorCursor = 1
            state.seeded = true
        }

        for commit in commits {
            var lanes = state.lanes
            var colorCursor = state.colorCursor

            // 1. Top ports: every lane that is alive when the row starts. A lane
            //    opened *on* this row has nothing above it, so it is not added.
            var topLanes: [Int: Int] = [:]
            topLanes.reserveCapacity(lanes.count)
            for (index, lane) in lanes.enumerated() {
                topLanes[index] = lane.colorIndex
            }

            // 2. Resolve the node lane: the leftmost lane waiting for this
            //    commit, otherwise a new lane at the right edge.
            let waiting = lanes.indices.filter { lanes[$0].expectedOID == commit.oid }
            let lane: Int
            if let leftmost = waiting.first {
                lane = leftmost
            } else {
                lanes.append(
                    Lane(
                        expectedOID: commit.oid,
                        colorIndex: freshColor(in: lanes, cursor: &colorCursor)
                    )
                )
                lane = lanes.count - 1
            }
            let colorIndex = lanes[lane].colorIndex
            // Lanes other than the node's own that were waiting for this commit
            // converge into the node from above.
            let incomingLanes = waiting.filter { $0 != lane }
            // These lanes just delivered their commit. Without clearing them
            // they would keep waiting for an oid that never appears again and
            // leave ghost lanes / bottom ports for the rest of the graph.
            for incoming in incomingLanes {
                lanes[incoming].expectedOID = nil
            }

            // 3. Advance the node lane to the first parent (colour unchanged)
            //    and park every other parent in its own fresh lane. A parent
            //    that already owns a lane is left alone so two lanes never wait
            //    for the same oid twice.
            lanes[lane].expectedOID = commit.parents.first
            for parent in commit.parents.dropFirst() where !parent.isEmpty {
                if lanes.contains(where: { $0.expectedOID == parent }) { continue }
                lanes.append(
                    Lane(
                        expectedOID: parent,
                        colorIndex: freshColor(in: lanes, cursor: &colorCursor)
                    )
                )
            }

            // 4. Bottom ports: drop dead lanes and compress the surviving ones
            //    to dense indices. Colours travel with their lane.
            var bottomLanes: [Int: Int] = [:]
            bottomLanes.reserveCapacity(lanes.count)
            var compacted: [Lane] = []
            compacted.reserveCapacity(lanes.count)
            for laneState in lanes {
                guard laneState.expectedOID != nil else { continue }
                compacted.append(laneState)
                bottomLanes[compacted.count - 1] = laneState.colorIndex
            }
            // Lane indices left of the node never change (only the node lane and
            // lanes to its right can die), but compute the shift explicitly to
            // keep the invariant obvious.
            var nodeLane = lane
            for index in 0..<lane where lanes[index].expectedOID == nil {
                nodeLane -= 1
            }
            // A parentless commit ends its line here, but still owns the port on
            // the bottom edge so the row stays visually closed.
            if commit.parents.isEmpty, bottomLanes[nodeLane] == nil {
                bottomLanes[nodeLane] = colorIndex
            }

            let widestLane = max(
                topLanes.keys.max() ?? 0,
                bottomLanes.keys.max() ?? 0,
                nodeLane
            )
            rows.append(
                CommitGraphRow(
                    commit: commit,
                    lane: nodeLane,
                    laneCount: max(widestLane + 1, 1),
                    colorIndex: colorIndex,
                    topLanes: topLanes,
                    bottomLanes: bottomLanes,
                    incomingLanes: incomingLanes
                )
            )

            state.lanes = compacted
            state.colorCursor = colorCursor
        }

        return rows
    }

    /// Picks the next palette index, skipping colours that other live lanes
    /// already use so parallel lines stay distinguishable.
    private static func freshColor(in lanes: [Lane], cursor: inout Int) -> Int {
        let used = Set(lanes.map(\.colorIndex))
        for _ in 0..<paletteCount {
            let candidate = cursor % paletteCount
            cursor += 1
            if !used.contains(candidate) { return candidate }
        }
        return (cursor - 1) % paletteCount
    }
}
