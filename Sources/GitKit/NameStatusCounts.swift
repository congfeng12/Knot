import Foundation

/// Shared parser for `git --name-status -z` output.
///
/// Renames are counted as one modified file, copies as one added file, and
/// type/mode changes as modifications. Both branch statistics and the commit
/// detail sheet use the same rules so their numbers cannot drift apart.
struct NameStatusCounts: Sendable, Equatable {
    var added: Int = 0
    var deleted: Int = 0
    var modified: Int = 0

    static func parse(_ raw: String) -> NameStatusCounts {
        let fields = raw.split(separator: "\0", omittingEmptySubsequences: true)
        var counts = NameStatusCounts()
        var index = 0

        while index < fields.count {
            let status = String(fields[index])
            index += 1
            switch status.first {
            case "A":
                counts.added += 1
                index += 1
            case "D":
                counts.deleted += 1
                index += 1
            case "R":
                counts.modified += 1
                index += 2
            case "C":
                counts.added += 1
                index += 2
            case "M", "T", "U":
                counts.modified += 1
                index += 1
            default:
                counts.modified += 1
                index += 1
            }
        }
        return counts
    }
}
