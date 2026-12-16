import Foundation

/// One line of a unified diff.
public struct DiffLine: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case context
        case addition
        case deletion
    }

    public let kind: Kind
    public let text: String
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    /// The source line had no trailing newline (`\ No newline at end of file`).
    /// The marker belongs after this specific line when rebuilding a patch.
    public let hasNoNewlineAtEOF: Bool

    public init(
        kind: Kind,
        text: String,
        oldLineNumber: Int? = nil,
        newLineNumber: Int? = nil,
        hasNoNewlineAtEOF: Bool = false
    ) {
        self.kind = kind
        self.text = text
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.hasNoNewlineAtEOF = hasNoNewlineAtEOF
    }
}

/// A hunk in a unified diff.
public struct DiffHunk: Sendable, Hashable, Identifiable {
    public let header: String
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    public let section: String
    public let lines: [DiffLine]

    public init(
        header: String,
        oldStart: Int,
        oldCount: Int,
        newStart: Int,
        newCount: Int,
        section: String,
        lines: [DiffLine]
    ) {
        self.header = header
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.section = section
        self.lines = lines
    }

    public var id: String { header }

    public var additions: Int { lines.filter { $0.kind == .addition }.count }
    public var removals: Int { lines.filter { $0.kind == .deletion }.count }
}

/// Diff of a single file.
public struct FileDiff: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case text
        case binary
        case untracked
    }

    public let oldPath: String
    public let newPath: String
    public let kind: Kind
    public let hunks: [DiffHunk]
    /// `true` when git emitted `new file mode` (or the file is untracked).
    /// Paths alone are ambiguous because the parser normalizes `/dev/null`.
    public let isNewFile: Bool
    /// `true` when git emitted `deleted file mode`.
    public let isDeletedFile: Bool
    /// Git file modes (`100644`, `100755`, `120000`, `160000`) when present.
    /// A normal chmod has both; a creation/deletion only has one.
    public let oldMode: String?
    public let newMode: String?
    /// Human-readable explanation for binary/skipped files or a symlink target.
    public let notice: String?
    /// True when the diff output was cut off at the display output limit.
    public let isTruncated: Bool

    public init(
        oldPath: String,
        newPath: String,
        kind: Kind,
        hunks: [DiffHunk],
        isNewFile: Bool = false,
        isDeletedFile: Bool = false,
        oldMode: String? = nil,
        newMode: String? = nil,
        notice: String? = nil,
        isTruncated: Bool = false
    ) {
        self.oldPath = oldPath
        self.newPath = newPath
        self.kind = kind
        self.hunks = hunks
        self.isNewFile = isNewFile || kind == .untracked
        self.isDeletedFile = isDeletedFile
        self.oldMode = oldMode
        self.newMode = newMode
        self.notice = notice
        self.isTruncated = isTruncated
    }

    public func markingTruncated() -> FileDiff {
        FileDiff(
            oldPath: oldPath,
            newPath: newPath,
            kind: kind,
            hunks: hunks,
            isNewFile: isNewFile,
            isDeletedFile: isDeletedFile,
            oldMode: oldMode,
            newMode: newMode,
            notice: notice,
            isTruncated: true
        )
    }

    public var id: String { "\(oldPath)→\(newPath)" }

    public var displayPath: String {
        oldPath == newPath ? newPath : "\(oldPath) → \(newPath)"
    }

    public var additions: Int { hunks.reduce(0) { $0 + $1.additions } }
    public var removals: Int { hunks.reduce(0) { $0 + $1.removals } }
    public var isEmpty: Bool { kind != .text || hunks.isEmpty }
}
