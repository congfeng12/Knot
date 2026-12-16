import Foundation

/// A commit loaded from `git log`.
public struct Commit: Sendable, Hashable, Identifiable {
    public let oid: String
    public let shortOID: String
    public let parents: [String]
    public let authorName: String
    public let authorEmail: String
    public let authorDate: Date
    public let subject: String
    public let body: String
    /// Refs pointing at this commit (e.g. `HEAD -> main`, `origin/main`, `v1.0`).
    public let decorations: [String]

    public init(
        oid: String,
        shortOID: String,
        parents: [String],
        authorName: String,
        authorEmail: String,
        authorDate: Date,
        subject: String,
        body: String,
        decorations: [String] = []
    ) {
        self.oid = oid
        self.shortOID = shortOID
        self.parents = parents
        self.authorName = authorName
        self.authorEmail = authorEmail
        self.authorDate = authorDate
        self.subject = subject
        self.body = body
        self.decorations = decorations
    }

    public var id: String { oid }
    public var isMerge: Bool { parents.count > 1 }

    public var shortParents: [String] {
        parents.map { String($0.prefix(7)) }
    }
}

/// File-level change counts for a single commit.
public struct CommitStatistics: Sendable, Hashable {
    public let addedFiles: Int
    public let deletedFiles: Int
    public let modifiedFiles: Int
    /// Files represented by each count, with renames shown as `old → new`.
    public let addedFilePaths: [String]
    public let deletedFilePaths: [String]
    public let modifiedFilePaths: [String]
    public let addedLines: Int
    public let modifiedLines: Int
    public let deletedLines: Int
    public let linesAvailable: Bool
    public let linesTruncated: Bool

    public init(
        addedFiles: Int,
        deletedFiles: Int,
        modifiedFiles: Int,
        addedFilePaths: [String] = [],
        deletedFilePaths: [String] = [],
        modifiedFilePaths: [String] = [],
        addedLines: Int = 0,
        modifiedLines: Int = 0,
        deletedLines: Int = 0,
        linesAvailable: Bool = true,
        linesTruncated: Bool = false
    ) {
        self.addedFiles = addedFiles
        self.deletedFiles = deletedFiles
        self.modifiedFiles = modifiedFiles
        self.addedFilePaths = addedFilePaths
        self.deletedFilePaths = deletedFilePaths
        self.modifiedFilePaths = modifiedFilePaths
        self.addedLines = max(0, addedLines)
        self.modifiedLines = max(0, modifiedLines)
        self.deletedLines = max(0, deletedLines)
        self.linesAvailable = linesAvailable
        self.linesTruncated = linesTruncated
    }

    public var totalFiles: Int {
        addedFiles + deletedFiles + modifiedFiles
    }
}
