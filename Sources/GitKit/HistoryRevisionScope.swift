import Foundation

/// The immutable revision set and a fingerprint describing the History scope.
///
/// History deliberately does not use `git log --all`: `--all` includes
/// `refs/stash` and any custom refs (for example undo/helper refs), which would
/// leak WIP commits into History and inflate commit counts. The explicit roots
/// below cover branches, remote-tracking branches, tags and HEAD; pinning the
/// resolved OIDs lets later History pages stay consistent even if refs move.
public struct HistoryRevisionScope: Sendable, Equatable {
    public let roots: [String]
    public let fingerprint: String

    public init(roots: [String], fingerprint: String) {
        self.roots = roots
        self.fingerprint = fingerprint
    }

    /// Builds a scope from a single lightweight ref scan plus the current
    /// HEAD information (preferring status so no extra rev-parse/symbolic-ref
    /// process is needed).
    public static func make(
        refEntries: [(name: String, oid: String, objectType: String, peeled: String)],
        headOID: String?,
        headSymbolic: String?,
        currentBranchOnly: Bool = false,
        additionalRoots: [String] = []
    ) -> HistoryRevisionScope {
        let symbolic = headSymbolic ?? ""
        if currentBranchOnly {
            var roots: [String] = []
            var lines: [String] = []
            if let headOID, !headOID.isEmpty {
                roots.append(headOID)
                lines.append("HEAD\u{0}\(headOID)\u{0}\(symbolic)")
            } else {
                lines.append("HEAD\u{0}\u{0}\(symbolic)")
            }
            // An upstream tip is included so unpulled remote-only commits are
            // visible in "current branch only" History and can be tagged.
            for root in additionalRoots where !root.isEmpty {
                roots.append(root)
                lines.append("UPSTREAM\u{0}\(root)")
            }
            return HistoryRevisionScope(
                roots: Array(Set(roots)).sorted(),
                fingerprint: lines.sorted().joined(separator: "\n")
            )
        }
        var lines: [String] = []
        var roots: [String] = []
        for entry in refEntries {
            let commitOID = (entry.objectType == "tag" && !entry.peeled.isEmpty)
                ? entry.peeled
                : entry.oid
            guard !commitOID.isEmpty else { continue }
            lines.append("\(entry.name)\u{0}\(entry.oid)\u{0}\(entry.objectType)\u{0}\(entry.peeled)")
            roots.append(commitOID)
        }
        if let headOID, !headOID.isEmpty {
            roots.append(headOID)
            lines.append("HEAD\u{0}\(headOID)\u{0}\(symbolic)")
        } else {
            lines.append("HEAD\u{0}\u{0}\(symbolic)")
        }
        let uniqueRoots = Array(Set(roots)).sorted()
        let fingerprint = lines.sorted().joined(separator: "\n")
        return HistoryRevisionScope(roots: uniqueRoots, fingerprint: fingerprint)
    }
}

/// One lightweight ref row used by `metadataRefs` to build History scope
/// without a second full `for-each-ref` process.
public struct HistoryRefEntry: Sendable {
    public let name: String
    public let oid: String
    public let objectType: String
    public let peeled: String

    public init(name: String, oid: String, objectType: String, peeled: String) {
        self.name = name
        self.oid = oid
        self.objectType = objectType
        self.peeled = peeled
    }
}

public extension GitRepository {
    /// Resolves the current History revision roots and a fingerprint of all
    /// refs that affect History (and the current HEAD).
    func historyRevisionScope(currentBranchOnly: Bool) async throws -> HistoryRevisionScope {
        async let headRun = run(["rev-parse", "--verify", "HEAD"])
        async let symbolicRun = run(["symbolic-ref", "-q", "HEAD"])
        let headResult = try await headRun
        let symbolicResult = try await symbolicRun
        let headOID: String? = headResult.exitCode == 0
            ? headResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let headSymbolic = symbolicResult.exitCode == 0
            ? symbolicResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        if currentBranchOnly {
            guard let headOID, !headOID.isEmpty else {
                return HistoryRevisionScope(
                    roots: [],
                    fingerprint: "HEAD\u{0}\u{0}\(headSymbolic)"
                )
            }
            return HistoryRevisionScope(
                roots: [headOID],
                fingerprint: "HEAD\u{0}\(headOID)\u{0}\(headSymbolic)"
            )
        }

        let refResult = try await runChecked([
            "for-each-ref",
            "--format=%(refname)%00%(objectname)%00%(objecttype)%00%(*objectname)",
            "refs/heads",
            "refs/remotes",
            "refs/tags",
        ])
        var lines: [String] = []
        var roots: [String] = []
        for raw in refResult.stdoutString.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = raw.split(separator: "\u{0}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3 else { continue }
            let name = fields[0]
            let objectOID = fields[1]
            let objectType = fields[2]
            let peeled = fields.count > 3 ? fields[3] : ""
            let commitOID = (objectType == "tag" && !peeled.isEmpty) ? peeled : objectOID
            guard !commitOID.isEmpty else { continue }
            lines.append("\(name)\u{0}\(objectOID)\u{0}\(objectType)\u{0}\(peeled)")
            roots.append(commitOID)
        }
        if let headOID, !headOID.isEmpty {
            roots.append(headOID)
            lines.append("HEAD\u{0}\(headOID)\u{0}\(headSymbolic)")
        } else {
            lines.append("HEAD\u{0}\u{0}\(headSymbolic)")
        }
        let uniqueRoots = Array(Set(roots)).sorted()
        let fingerprint = lines.sorted().joined(separator: "\n")
        return HistoryRevisionScope(roots: uniqueRoots, fingerprint: fingerprint)
    }
}

/// Shared commit-decoration application used by both `log` and metadata refresh.
public enum CommitDecorations {
    public static func apply(commits: [Commit], refs: [RefInfo]) -> [Commit] {
        var decorationsByOID: [String: [String]] = [:]
        for ref in refs {
            let label: String
            if ref.kind == .branch && ref.isHead {
                label = "HEAD -> \(ref.shortName)"
            } else {
                label = ref.shortName
            }
            decorationsByOID[ref.oid, default: []].append(label)
        }
        return commits.map { commit in
            var decorations = decorationsByOID[commit.oid] ?? []
            decorations.sort { lhs, rhs in
                let leftIsHead = lhs.hasPrefix("HEAD -> ")
                let rightIsHead = rhs.hasPrefix("HEAD -> ")
                if leftIsHead != rightIsHead { return leftIsHead }
                return lhs < rhs
            }
            return Commit(
                oid: commit.oid,
                shortOID: commit.shortOID,
                parents: commit.parents,
                authorName: commit.authorName,
                authorEmail: commit.authorEmail,
                authorDate: commit.authorDate,
                subject: commit.subject,
                body: commit.body,
                decorations: decorations
            )
        }
    }
}
