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

    public init(kind: Kind, text: String, oldLineNumber: Int? = nil, newLineNumber: Int? = nil) {
        self.kind = kind
        self.text = text
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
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

    public init(oldPath: String, newPath: String, kind: Kind, hunks: [DiffHunk]) {
        self.oldPath = oldPath
        self.newPath = newPath
        self.kind = kind
        self.hunks = hunks
    }

    public var id: String { "\(oldPath)→\(newPath)" }

    public var displayPath: String {
        oldPath == newPath ? newPath : "\(oldPath) → \(newPath)"
    }

    public var additions: Int { hunks.reduce(0) { $0 + $1.additions } }
    public var removals: Int { hunks.reduce(0) { $0 + $1.removals } }
    public var isEmpty: Bool { kind != .text || hunks.isEmpty }
}
