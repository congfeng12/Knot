import Foundation

/// Branch/HEAD information parsed from `git status --porcelain=v2 --branch`.
public struct BranchInfo: Sendable, Hashable {
    public let headline: String?
    public let oid: String?
    public let upstream: String?
    public let ahead: Int
    public let behind: Int

    public init(headline: String?, oid: String?, upstream: String?, ahead: Int, behind: Int) {
        self.headline = headline
        self.oid = oid
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
    }

    public static let empty = BranchInfo(headline: nil, oid: nil, upstream: nil, ahead: 0, behind: 0)

    public var isDetached: Bool { headline == nil || headline == "(detached)" }
    public var displayName: String { headline ?? "detached HEAD" }
    public var trackingDescription: String? {
        guard let upstream else { return nil }
        var parts: [String] = [upstream]
        if ahead > 0 { parts.append("↑\(ahead)") }
        if behind > 0 { parts.append("↓\(behind)") }
        return parts.joined(separator: " ")
    }
}

/// A single changed path from `git status --porcelain=v2 -z`.
public struct StatusEntry: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case ordinary
        case renamed
        case unmerged
        case untracked
        case ignored
    }

    public let path: String
    public let originalPath: String?
    public let kind: Kind
    /// Index (staged) status character, `"."` when unmodified.
    public let indexStatus: Character
    /// Work tree (unstaged) status character, `"."` when unmodified.
    public let workTreeStatus: Character

    public init(
        path: String,
        originalPath: String? = nil,
        kind: Kind,
        indexStatus: Character,
        workTreeStatus: Character
    ) {
        self.path = path
        self.originalPath = originalPath
        self.kind = kind
        self.indexStatus = indexStatus
        self.workTreeStatus = workTreeStatus
    }

    public var id: String { path }

    public var isStaged: Bool {
        switch kind {
        case .untracked, .ignored, .unmerged:
            return false
        case .ordinary, .renamed:
            return indexStatus != "." && indexStatus != " "
        }
    }

    public var isUnstaged: Bool {
        switch kind {
        case .ignored:
            return false
        case .untracked, .unmerged:
            return true
        case .ordinary, .renamed:
            return workTreeStatus != "." && workTreeStatus != " "
        }
    }

    public var isConflict: Bool { kind == .unmerged }

    /// Short badge shown in the changes list, e.g. `M`, `A`, `D`, `R`, `?`.
    public var changeLabel: String {
        if kind == .untracked { return "U" }
        if kind == .unmerged { return "!" }
        let status = isStaged ? indexStatus : workTreeStatus
        switch status {
        case "M": return "M"
        case "A": return "A"
        case "D": return "D"
        case "R": return "R"
        case "C": return "C"
        case "T": return "T"
        default: return "M"
        }
    }

    public var displayPath: String {
        if let originalPath, !originalPath.isEmpty, originalPath != path {
            return "\(originalPath) → \(path)"
        }
        return path
    }
}

/// Parsed status snapshot, including branch tracking info and stash count.
public struct StatusSnapshot: Sendable {
    public let branch: BranchInfo
    public let entries: [StatusEntry]
    public let stashCount: Int

    public init(branch: BranchInfo, entries: [StatusEntry], stashCount: Int = 0) {
        self.branch = branch
        self.entries = entries
        self.stashCount = stashCount
    }

    public static let empty = StatusSnapshot(branch: .empty, entries: [], stashCount: 0)

    public var staged: [StatusEntry] {
        entries.filter(\.isStaged).sorted { $0.path < $1.path }
    }

    public var unstaged: [StatusEntry] {
        entries.filter(\.isUnstaged).sorted { $0.path < $1.path }
    }

    public var conflicts: [StatusEntry] {
        entries.filter(\.isConflict).sorted { $0.path < $1.path }
    }

    public var hasConflicts: Bool { !conflicts.isEmpty }
    public var isClean: Bool { entries.isEmpty }

    public var summary: String {
        if entries.isEmpty { return "工作区干净" }
        return "\(entries.count) 个变更"
    }
}

/// State of an in-progress multi-step git operation.
public enum OperationState: String, Sendable, Hashable {
    case idle
    case merging
    case rebasing
    case cherryPicking
    case reverting
    case bisecting
    case applying

    public var isIdle: Bool { self == .idle }

    public var displayName: String {
        switch self {
        case .idle: return "空闲"
        case .merging: return "合并中"
        case .rebasing: return "变基中"
        case .cherryPicking: return "拣选中"
        case .reverting: return "回滚中"
        case .bisecting: return "二分查找中"
        case .applying: return "应用补丁中"
        }
    }
}
