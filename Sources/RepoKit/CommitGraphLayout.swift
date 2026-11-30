import Foundation
import GitKit

/// Assigns each commit a graph lane so the history list can draw a commit graph.
///
/// The algorithm mirrors the classic "swim lane" layout used by git GUIs:
///
/// * `lanes` is a dense array where each element is the commit oid that lane
///   expects to encounter next (`nil` when the lane is free).
/// * A commit first looks for a lane already waiting for it; if none exists it
///   opens a new lane at the right edge.
/// * The lane then expects the commit's first parent; additional parents (a
///   merge) are parked in the first free lane, or appended as new lanes.
/// * Lanes that no longer expect anything are dropped and the array is
///   compacted, keeping lane indices dense for every row.
///
/// Input order is the order produced by `git log` (newest → oldest), and the
/// returned rows preserve that order.
public enum CommitGraphLayout {
    /// Lays out `commits` (newest first) into rows with lane assignments.
    public static func layout(commits: [Commit]) -> [CommitGraphRow] {
        // Each entry is the oid the lane is waiting for; nil means the lane died
        // on the previous row and will be removed by compaction.
        var lanes: [String?] = []
        var rows: [CommitGraphRow] = []
        rows.reserveCapacity(commits.count)

        for commit in commits {
            // 1. Find the lane already waiting for this commit, or open a new one.
            let lane: Int
            if let existing = lanes.firstIndex(where: { $0 == commit.oid }) {
                lane = existing
                // Other lanes that were also waiting for this commit converge
                // here; close them so they do not linger as ghost lanes.
                for duplicate in lanes.indices where duplicate != existing && lanes[duplicate] == commit.oid {
                    lanes[duplicate] = nil
                }
            } else {
                lanes.append(commit.oid)
                lane = lanes.count - 1
            }

            // 2. Advance the lane to the first parent; park additional parents.
            lanes[lane] = commit.parents.first
            for parent in commit.parents.dropFirst() where !parent.isEmpty {
                if lanes.contains(where: { $0 == parent }) { continue }
                if let free = lanes.firstIndex(where: { $0 == nil }) {
                    lanes[free] = parent
                } else {
                    lanes.append(parent)
                }
            }

            // 3. Drop dead lanes and compact so every row uses dense indices.
            lanes.removeAll(where: { $0 == nil })

            rows.append(
                CommitGraphRow(
                    commit: commit,
                    lane: lane,
                    laneCount: max(lanes.count, lane + 1)
                )
            )
        }

        return rows
    }
}
