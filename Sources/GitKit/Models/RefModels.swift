import Foundation

/// A ref (branch, remote branch or tag) from `git for-each-ref`.
public struct RefInfo: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case branch
        case remoteBranch
        case tag
        case other
    }

    public let fullName: String
    public let shortName: String
    public let oid: String
    public let kind: Kind
    public let upstream: String?
    public let subject: String
    public let isHead: Bool
    /// Commits on this local branch that are not on its upstream branch.
    public let ahead: Int
    /// Commits on the upstream branch that are not on this local branch.
    public let behind: Int

    public init(
        fullName: String,
        shortName: String,
        oid: String,
        kind: Kind,
        upstream: String? = nil,
        subject: String = "",
        isHead: Bool = false,
        ahead: Int = 0,
        behind: Int = 0
    ) {
        self.fullName = fullName
        self.shortName = shortName
        self.oid = oid
        self.kind = kind
        self.upstream = upstream
        self.subject = subject
        self.isHead = isHead
        self.ahead = ahead
        self.behind = behind
    }

    public var id: String { fullName }
}

/// A configured remote.
public struct RemoteInfo: Sendable, Hashable, Identifiable {
    public let name: String
    public let fetchURL: String
    public let pushURL: String

    public init(name: String, fetchURL: String, pushURL: String) {
        self.name = name
        self.fetchURL = fetchURL
        self.pushURL = pushURL
    }

    public var id: String { name }
}

/// An entry in `git stash list`.
public struct StashEntry: Sendable, Hashable, Identifiable {
    public let index: Int
    public let reference: String
    public let message: String
    public let date: Date?

    public init(index: Int, reference: String, message: String, date: Date? = nil) {
        self.index = index
        self.reference = reference
        self.message = message
        self.date = date
    }

    public var id: String { reference }
}
