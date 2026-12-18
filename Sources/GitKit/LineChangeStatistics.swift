import Foundation

/// Line-level change totals. A replacement block (deleted lines followed by
/// added lines in the same hunk) is paired into `modifiedLines`; surplus lines
/// are reported as pure additions or deletions.
public struct LineChangeStatistics: Sendable, Hashable, Equatable {
    public let addedLines: Int
    public let modifiedLines: Int
    public let deletedLines: Int
    /// False when the diff could not be read/parsed (for example output limit
    /// or command failure). UI should show “—” rather than 0.
    public let isAvailable: Bool
    /// True when only a truncated prefix of the diff was counted.
    public let isTruncated: Bool

    public init(
        addedLines: Int = 0,
        modifiedLines: Int = 0,
        deletedLines: Int = 0,
        isAvailable: Bool = true,
        isTruncated: Bool = false
    ) {
        self.addedLines = max(0, addedLines)
        self.modifiedLines = max(0, modifiedLines)
        self.deletedLines = max(0, deletedLines)
        self.isAvailable = isAvailable
        self.isTruncated = isTruncated
    }

    public static let zero = LineChangeStatistics()
    public static let unavailable = LineChangeStatistics(isAvailable: false)

    public var totalChangedLines: Int {
        addedLines + modifiedLines + deletedLines
    }
}

extension LineChangeStatistics {
    /// Marks a parsed result as truncated when git output was capped.
    func markingTruncated(_ truncated: Bool) -> LineChangeStatistics {
        guard truncated, isAvailable, !isTruncated else { return self }
        return LineChangeStatistics(
            addedLines: addedLines,
            modifiedLines: modifiedLines,
            deletedLines: deletedLines,
            isAvailable: isAvailable,
            isTruncated: true
        )
    }
}

/// Lightweight parser for unified diffs generated with `--unified=0`.
public enum LineChangeStatisticsParser {
    public static func parse(diff: String) -> LineChangeStatistics {
        var addedTotal = 0
        var modifiedTotal = 0
        var deletedTotal = 0
        var hunkAdded = 0
        var hunkDeleted = 0
        var inHunk = false

        func flushHunk() {
            guard inHunk else { return }
            let paired = min(hunkAdded, hunkDeleted)
            modifiedTotal += paired
            addedTotal += max(0, hunkAdded - paired)
            deletedTotal += max(0, hunkDeleted - paired)
            hunkAdded = 0
            hunkDeleted = 0
        }

        for rawLine in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("diff --git ")
                || line.hasPrefix("diff --cc ")
                || line.hasPrefix("diff --combined ")
                || line.hasPrefix("Binary files ") {
                flushHunk()
                inHunk = false
                continue
            }
            if line.hasPrefix("@@") {
                flushHunk()
                inHunk = true
                continue
            }
            guard inHunk else { continue }
            if line.hasPrefix("\\") { continue }
            if line.hasPrefix("+") {
                hunkAdded += 1
            } else if line.hasPrefix("-") {
                hunkDeleted += 1
            }
        }
        flushHunk()
        return LineChangeStatistics(
            addedLines: addedTotal,
            modifiedLines: modifiedTotal,
            deletedLines: deletedTotal
        )
    }

    /// Computes line statistics from already-parsed changed files (used by the
    /// commit detail drawer, which already owns the diff).
    public static func statistics(
        from files: [FileDiff],
        isTruncated: Bool = false
    ) -> LineChangeStatistics {
        var added = 0
        var modified = 0
        var deleted = 0
        for file in files {
            for hunk in file.hunks {
                let hunkAdded = hunk.lines.filter { $0.kind == .addition }.count
                let hunkDeleted = hunk.lines.filter { $0.kind == .deletion }.count
                let paired = min(hunkAdded, hunkDeleted)
                modified += paired
                added += max(0, hunkAdded - paired)
                deleted += max(0, hunkDeleted - paired)
            }
        }
        return LineChangeStatistics(
            addedLines: added,
            modifiedLines: modified,
            deletedLines: deleted,
            isTruncated: isTruncated || files.contains { $0.isTruncated }
        )
    }
}
