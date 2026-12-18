import Foundation

/// Shared reference-selection rules for branch comparisons.
public enum RefSelection {
    /// Chooses the remote branch that represents the repository's primary line.
    ///
    /// Prefers the branch targeted by `refs/remotes/<remote>/HEAD` (for
    /// example `origin/HEAD -> origin/master`) over a name-based guess: a
    /// repository can keep an old `origin/main` ref alongside an active
    /// `origin/master`, and comparing against the stale branch produces a
    /// wildly inflated diff. Falls back to the best `main`/`master` remote
    /// branch when no HEAD symbolic ref is available.
    public static func remoteMainBranch(in refs: [RefInfo]) -> RefInfo? {
        let remoteBranches = refs.filter {
            $0.kind == .remoteBranch && !$0.shortName.hasSuffix("/HEAD")
        }
        let remoteHeads = refs.filter {
            $0.kind == .remoteBranch && $0.shortName.hasSuffix("/HEAD")
        }
        for head in remoteHeads {
            let remoteName = String(head.shortName.dropLast("/HEAD".count))
            let matching = remoteBranches.filter { ref in
                ref.shortName.hasPrefix(remoteName + "/") && ref.oid == head.oid
            }
            if let best = matching.min(by: remoteBranchPreference) {
                return best
            }
        }
        return remoteBranches
            .compactMap { ref -> (RefInfo, Int, Int)? in
                let leaf = ref.shortName.split(separator: "/").last
                    .map(String.init)?.lowercased() ?? ""
                let rank = mainBranchRank(leaf)
                guard rank < Int.max else { return nil }
                let remote = ref.shortName.split(separator: "/").first
                    .map(String.init)?.lowercased() ?? ""
                return (ref, rank, remote == "origin" ? 0 : 1)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                if lhs.2 != rhs.2 { return lhs.2 < rhs.2 }
                return lhs.0.shortName.localizedStandardCompare(rhs.0.shortName) == .orderedAscending
            }
            .first?.0
    }

    public static func mainBranchRank(_ name: String) -> Int {
        switch name.lowercased() {
        case "main": return 0
        case "master": return 1
        default: return Int.max
        }
    }

    private static func remoteBranchPreference(_ lhs: RefInfo, _ rhs: RefInfo) -> Bool {
        let lhsLeaf = lhs.shortName.split(separator: "/").last
            .map(String.init)?.lowercased() ?? ""
        let rhsLeaf = rhs.shortName.split(separator: "/").last
            .map(String.init)?.lowercased() ?? ""
        let lhsRank = mainBranchRank(lhsLeaf)
        let rhsRank = mainBranchRank(rhsLeaf)
        if lhsRank != rhsRank { return lhsRank < rhsRank }
        let lhsRemote = lhs.shortName.split(separator: "/").first
            .map(String.init)?.lowercased() ?? ""
        let rhsRemote = rhs.shortName.split(separator: "/").first
            .map(String.init)?.lowercased() ?? ""
        let lhsPriority = lhsRemote == "origin" ? 0 : 1
        let rhsPriority = rhsRemote == "origin" ? 0 : 1
        if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
        return lhs.shortName.localizedStandardCompare(rhs.shortName) == .orderedAscending
    }
}
