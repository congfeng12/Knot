import Foundation

/// How Knot learned where a branch started.
public enum BranchOriginConfidence: String, Sendable, Hashable {
    /// Git's branch reflog explicitly recorded the source.
    case reflog
    /// Git had no usable reflog entry; the source was inferred from the graph.
    case inferred
    /// No source branch/commit could be determined.
    case unknown
}

/// Coarse progress for the branch-relationship computation. Large repositories
/// can take a few seconds, so the sheet shows which step is running instead of
/// an opaque spinner.
public struct BranchDetailProgress: Sendable, Equatable {
    public enum Phase: Int, Sendable {
        case readingTip
        case origin
        case remoteOrigin
        case statistics
        case mergedIn
        case mergedInto
        case finished
    }

    public let phase: Phase
    /// Monotonic 0...1 estimate across the whole computation.
    public let fraction: Double

    public init(phase: Phase, fraction: Double) {
        self.phase = phase
        self.fraction = min(max(fraction, 0), 1)
    }
}

/// A commit author used by the branch-details relationship rows.
public struct BranchAuthor: Sendable, Hashable, Identifiable {
    public let name: String
    public let email: String

    public init(name: String, email: String = "") {
        self.name = name
        self.email = email
    }

    public var id: String { email.isEmpty ? name : email }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? email : trimmed
    }
}

public struct BranchOrigin: Sendable, Hashable {
    public let branchName: String?
    public let commitOID: String?
    public let commitSubject: String?
    public let confidence: BranchOriginConfidence
    /// When the branch was actually created (reflog timestamp), or the fork
    /// commit's author date when Git no longer has a creation reflog entry.
    public let createdAt: Date?
    /// Reflog actor when Git recorded the creation, otherwise the fork
    /// commit's author when the origin points at a commit.
    public let authors: [BranchAuthor]

    public init(
        branchName: String?,
        commitOID: String?,
        commitSubject: String?,
        confidence: BranchOriginConfidence,
        createdAt: Date? = nil,
        authors: [BranchAuthor] = []
    ) {
        self.branchName = branchName
        self.commitOID = commitOID
        self.commitSubject = commitSubject
        self.confidence = confidence
        self.createdAt = createdAt
        self.authors = authors
    }
}

/// Change summary for the tracked remote branch, calculated from its fork
/// point to the remote tip. Counts are unique paths in the final tree diff;
/// a rename is reported as a modification rather than as an add plus delete.
public struct BranchStatistics: Sendable, Hashable {
    public let commitCount: Int
    public let addedFiles: Int
    public let deletedFiles: Int
    public let modifiedFiles: Int
    /// Files behind each count, relative to the remote fork point. Renames are
    /// listed as `old → new` under modified files to match `modifiedFiles`.
    public let addedFilePaths: [String]
    public let deletedFilePaths: [String]
    public let modifiedFilePaths: [String]
    public let addedLines: Int
    public let modifiedLines: Int
    public let deletedLines: Int
    public let linesAvailable: Bool
    public let linesTruncated: Bool

    public init(
        commitCount: Int,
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
        self.commitCount = max(0, commitCount)
        self.addedFiles = max(0, addedFiles)
        self.deletedFiles = max(0, deletedFiles)
        self.modifiedFiles = max(0, modifiedFiles)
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

/// One branch/merge relationship shown in the branch details sheet.
///
/// `oid` and `subject` point at the merge commit when one exists. They are
/// optional because a relationship can also come from a merge-message fallback
/// for a branch that has since been deleted.
public struct BranchRelation: Sendable, Hashable, Identifiable {
    public let name: String
    public let oid: String?
    public let subject: String?
    /// Authors of the merge commits that connect this branch. A branch merged
    /// more than once keeps every operator, not just the newest one.
    public let authors: [BranchAuthor]

    public init(
        name: String,
        oid: String? = nil,
        subject: String? = nil,
        authors: [BranchAuthor] = []
    ) {
        self.name = name
        self.oid = oid
        self.subject = subject
        self.authors = authors
    }

    public var id: String { name }

    /// Adds a merge author without changing the newest merge metadata.
    func adding(author: BranchAuthor) -> BranchRelation {
        guard !authors.contains(where: { $0.id == author.id }) else { return self }
        return BranchRelation(
            name: name,
            oid: oid,
            subject: subject,
            authors: authors + [author]
        )
    }
}

public struct BranchDetails: Sendable {
    public let branchName: String
    public let tipOID: String
    public let tipSubject: String?
    /// The commit at which the branch was created, when known.
    public let forkOID: String?
    public let origin: BranchOrigin
    /// Remote branch this local branch tracks (`origin/name`), when configured.
    public let upstreamName: String?
    /// Where that remote branch was cut from, computed against remote refs.
    public let remoteOrigin: BranchOrigin?
    /// The remote tip these statistics describe, so the UI can show which ref
    /// was measured even before the next fetch moves it.
    public let remoteTipOID: String?
    /// Commits and file changes on the tracked remote branch since its fork.
    public let remoteStatistics: BranchStatistics?
    /// Branches that were merged into this branch (direct first-parent merges
    /// made after the branch was created).
    public let mergedIn: [BranchRelation]
    /// Branches into which this branch was merged (direct merges containing a
    /// commit unique to this branch).
    public let mergedInto: [BranchRelation]

    public init(
        branchName: String,
        tipOID: String,
        tipSubject: String?,
        forkOID: String?,
        origin: BranchOrigin,
        upstreamName: String? = nil,
        remoteOrigin: BranchOrigin? = nil,
        remoteTipOID: String? = nil,
        remoteStatistics: BranchStatistics? = nil,
        mergedIn: [BranchRelation],
        mergedInto: [BranchRelation]
    ) {
        self.branchName = branchName
        self.tipOID = tipOID
        self.tipSubject = tipSubject
        self.forkOID = forkOID
        self.origin = origin
        self.upstreamName = upstreamName
        self.remoteOrigin = remoteOrigin
        self.remoteTipOID = remoteTipOID
        self.remoteStatistics = remoteStatistics
        self.mergedIn = mergedIn
        self.mergedInto = mergedInto
    }
}

extension GitRepository {
    /// Computes a branch's likely origin and the direct merge relationships in
    /// both directions.
    ///
    /// Git does not store a branch's source. The branch reflog is the primary
    /// source of truth; when it is unavailable, the nearest merge base is used
    /// and marked as inferred so the UI can distinguish a guess from a record.
    /// Merges inherited from the branch's base are deliberately excluded: a
    /// commit range starting at the branch's creation point keeps a branch cut
    /// from `main` from claiming every historical merge on `main`.
    public func branchDetails(
        forBranch name: String,
        refs: [RefInfo],
        progress: (@Sendable (BranchDetailProgress) -> Void)? = nil
    ) async throws -> BranchDetails {
        let branches = refs
            .filter { $0.kind == .branch }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
        guard let target = branches.first(where: { $0.shortName == name }) else {
            throw GitError.invalidOutput(
                command: "branch-details",
                detail: "找不到本地分支 \(name)"
            )
        }

        try Task.checkCancellation()
        // Building the graph costs one git log; amortize it only when there are
        // enough branch candidates for the batch queries to pay off.
        if branches.count >= 8 {
            await self.graphCache.prepare(repository: self)
        }
        progress?(BranchDetailProgress(phase: .readingTip, fraction: 0.04))
        let tipSubject = await commitSubject(for: target.oid)
        try Task.checkCancellation()

        progress?(BranchDetailProgress(phase: .origin, fraction: 0.12))
        let branchReflog = await reflogEntries(for: name)
        try Task.checkCancellation()
        let origin = await resolveOrigin(
            name: name,
            targetOID: target.oid,
            branches: branches,
            upstreamName: target.upstream,
            reflog: branchReflog
        )
        try Task.checkCancellation()
        let forkOID = origin.commitOID

        progress?(BranchDetailProgress(phase: .remoteOrigin, fraction: 0.38))
        let remoteOrigin = await resolveRemoteOrigin(
            target: target,
            refs: refs,
            localOrigin: origin
        )
        try Task.checkCancellation()

        progress?(BranchDetailProgress(phase: .statistics, fraction: 0.50))
        let remote = await remoteBranchStatistics(
            target: target,
            refs: refs,
            forkOID: remoteOrigin?.commitOID ?? forkOID
        )
        try Task.checkCancellation()

        // Every merge check below needs `merge-base target branch`. Compute it
        // once per branch instead of once per merge record; a long-lived branch
        // with hundreds of merges used to run the same command hundreds of
        // times and turned a two-second answer into half a minute.
        progress?(BranchDetailProgress(phase: .mergedIn, fraction: 0.62))
        let mergeBases = await branchMergeBases(target: target, branches: branches)
        try Task.checkCancellation()

        let mergedIn = await findMergedIn(
            target: target,
            branches: branches,
            forkOID: forkOID,
            mergeBases: mergeBases,
            reflog: branchReflog
        )
        try Task.checkCancellation()

        progress?(BranchDetailProgress(phase: .mergedInto, fraction: 0.84))
        let mergedInto = await findMergedInto(
            target: target,
            branches: branches,
            forkOID: forkOID,
            mergeBases: mergeBases
        )
        try Task.checkCancellation()

        progress?(BranchDetailProgress(phase: .finished, fraction: 1))

        return BranchDetails(
            branchName: name,
            tipOID: target.oid,
            tipSubject: tipSubject,
            forkOID: forkOID,
            origin: origin,
            upstreamName: target.upstream,
            remoteOrigin: remoteOrigin,
            remoteTipOID: remote?.tipOID,
            remoteStatistics: remote?.statistics,
            mergedIn: mergedIn,
            mergedInto: mergedInto
        )
    }
}

// MARK: - Origin

private extension GitRepository {
    struct ReflogEntry {
        let oid: String
        let message: String
        let date: Date?
        /// Actor recorded by Git for this reflog entry. For a creation entry
        /// this is the person who actually cut the branch.
        let actor: BranchAuthor?
    }

    func resolveOrigin(
        name: String,
        targetOID: String,
        branches: [RefInfo],
        upstreamName: String? = nil,
        reflog: [ReflogEntry]? = nil
    ) async -> BranchOrigin {
        let entries: [ReflogEntry]
        if let reflog {
            entries = reflog
        } else {
            entries = await reflogEntries(for: name)
        }
        if let creation = entries.last {
            let source = Self.creationSource(from: creation.message)

            if let source, !Self.isRevisionExpression(source) {
                return await origin(
                    branchName: normalizeSourceName(
                        source,
                        localBranches: branches,
                        targetName: name,
                        upstreamName: upstreamName
                    ),
                    commitOID: creation.oid,
                    confidence: .reflog,
                    createdAt: creation.date,
                    authors: creation.actor.map { [$0] } ?? []
                )
            }

            if source?.uppercased() == "HEAD",
               let resolved = await sourceBranchFromHEADReflog(
                   creationOID: creation.oid,
                   targetBranch: name
               ) {
                return await origin(
                    branchName: normalizeSourceName(
                        resolved,
                        localBranches: branches,
                        targetName: name,
                        upstreamName: upstreamName
                    ),
                    commitOID: creation.oid,
                    confidence: .reflog,
                    createdAt: creation.date,
                    authors: creation.actor.map { [$0] } ?? []
                )
            }

            // A hash or revision expression is a recorded creation point even
            // when Git no longer has a branch name for it.
            if let source, Self.looksLikeHash(source) {
                return await origin(
                    branchName: nil,
                    commitOID: source,
                    confidence: .reflog,
                    createdAt: creation.date,
                    authors: creation.actor.map { [$0] } ?? []
                )
            }
        }

        if let inferred = await inferOrigin(
            name: name,
            targetOID: targetOID,
            branches: branches
        ) {
            return await origin(
                branchName: inferred.name,
                commitOID: inferred.base,
                confidence: .inferred
            )
        }

        if let creation = entries.last {
            return await origin(
                branchName: nil,
                commitOID: creation.oid,
                confidence: .unknown,
                authors: creation.actor.map { [$0] } ?? []
            )
        }

        return BranchOrigin(
            branchName: nil,
            commitOID: nil,
            commitSubject: nil,
            confidence: .unknown
        )
    }

    func reflogEntries(for branch: String) async -> [ReflogEntry] {
        let ref = "refs/heads/\(branch)"
        guard let raw = try? await output([
            "reflog", "show", "--date=iso-strict",
            "--format=%H%x09%gd%x09%gn%x09%ge%x09%gs", ref
        ]) else {
            return []
        }
        // `git reflog show` is newest-first.
        return raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .compactMap(parseReflogLine)
    }

    func creationEntry(for branch: String) async -> ReflogEntry? {
        await reflogEntries(for: branch).last
    }

    func sourceBranchFromHEADReflog(
        creationOID: String,
        targetBranch: String
    ) async -> String? {
        guard let raw = try? await output([
            "reflog", "show", "--date=iso-strict", "--format=%H%x09%gd%x09%gs", "HEAD"
        ]) else {
            return nil
        }
        let entries = raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { parseReflogLine(String($0)) }

        // Oldest first; the checkout that created the branch is the first
        // matching HEAD entry with `to <targetBranch>`.
        for entry in entries.reversed()
        where entry.oid == creationOID {
            let message = entry.message
            guard message.hasPrefix("checkout: moving from ") else { continue }
            let movement = String(message.dropFirst("checkout: moving from ".count))
            guard let separator = movement.range(of: " to ", options: .backwards) else { continue }
            let source = String(movement[..<separator.lowerBound])
            let destination = String(movement[separator.upperBound...])
            guard destination == targetBranch, source != "HEAD" else { continue }
            return source
        }
        return nil
    }

    func inferOrigin(
        name: String,
        targetOID: String,
        branches: [RefInfo]
    ) async -> (name: String, base: String)? {
        // Mainline branches usually have no parent branch. Without a reflog,
        // guessing one from a child branch would be backwards.
        guard !Self.mainlineNames.contains(name.lowercased()) else { return nil }

        struct Probe: Sendable {
            let name: String
            let oid: String
            let base: String?
        }

        // Probing every branch used to take three serial git calls per branch.
        // Only the merge base is per-branch: the distance is per *base* (many
        // branches share the same mainline fork point) and "is ancestor" comes
        // free from the merge base.
        let probes = await concurrentMap(
            branches.filter { $0.shortName != name },
            limit: 6
        ) { candidate in
            Probe(
                name: candidate.shortName,
                oid: candidate.oid,
                base: await self.mergeBase(targetOID, candidate.oid)
            )
        }

        let bases = Array(Set(probes.compactMap(\.base))).filter { $0 != targetOID }
        let measured = await concurrentMap(bases, limit: 6) { base in
            (base, await self.revListCount(from: base, to: targetOID))
        }
        var distanceByBase: [String: Int] = [:]
        for (base, distance) in measured {
            if let distance { distanceByBase[base] = distance }
        }

        var best: (name: String, base: String, score: OriginScore)?

        for probe in probes {
            guard let base = probe.base, base != targetOID else { continue }
            guard let distance = distanceByBase[base], distance > 0 else { continue }

            // `merge-base(target, candidate) == candidate` means the candidate
            // tip is an ancestor of the target, which is what the previous
            // separate `merge-base --is-ancestor` call checked.
            let candidateIsAncestor = base == probe.oid
            let mainline = Self.mainlineNames.contains(probe.name.lowercased())
            let score = OriginScore(
                localMatchRank: 0,
                distance: distance,
                mainlineRank: mainline ? 0 : 1,
                ancestorRank: candidateIsAncestor ? 0 : 1,
                name: probe.name
            )

            if best.map({ score < $0.score }) ?? true {
                best = (probe.name, base, score)
            }
        }

        guard let best else { return nil }
        return (best.name, best.base)
    }

    struct OriginScore: Comparable {
        /// 0 when the local reflog explicitly names this candidate, 1 otherwise.
        let localMatchRank: Int
        /// Number of commits between the fork commit and the target tip. The
        /// nearest fork point wins: an old branch that happens to be an
        /// ancestor of the whole repository can be thousands of commits away
        /// and must not beat the actual recent parent branch.
        let distance: Int
        let mainlineRank: Int
        /// 0 when the candidate tip is still the fork commit itself, 1 when
        /// the candidate has advanced since the branch was cut.
        let ancestorRank: Int
        let name: String

        static func < (lhs: OriginScore, rhs: OriginScore) -> Bool {
            if lhs.localMatchRank != rhs.localMatchRank {
                return lhs.localMatchRank < rhs.localMatchRank
            }
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.mainlineRank != rhs.mainlineRank { return lhs.mainlineRank < rhs.mainlineRank }
            if lhs.ancestorRank != rhs.ancestorRank { return lhs.ancestorRank < rhs.ancestorRank }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Where the branch's remote counterpart came from.
    ///
    /// A local branch pushed to a server usually has no usable reflog for the
    /// remote side, so the fork point is inferred against the other remote
    /// branches: the closest remote ancestor wins, with the branch recorded by
    /// the local reflog and the mainline names preferred when several qualify.
    func resolveRemoteOrigin(
        target: RefInfo,
        refs: [RefInfo],
        localOrigin: BranchOrigin
    ) async -> BranchOrigin? {
        guard let upstreamName = target.upstream, !upstreamName.isEmpty else { return nil }
        let remotes = refs.filter {
            $0.kind == .remoteBranch && !$0.shortName.hasSuffix("/HEAD")
        }
        guard let upstream = remotes.first(where: {
            $0.shortName == upstreamName || $0.fullName == "refs/remotes/\(upstreamName)"
        }) else {
            return nil
        }

        // If the tracked remote branch is currently at the same commit as a
        // remote mainline branch (for example a bug branch that was merged or
        // fast-forwarded into master), that branch is the clearest origin. Do
        // this before probing merge bases: it avoids choosing an unrelated old
        // branch whose merge base merely happens to be closer than mainline's.
        let sameTip = remotes.filter {
            $0.fullName != upstream.fullName && $0.oid == upstream.oid
        }
        if !sameTip.isEmpty {
            let bestSame = sameTip.sorted { lhs, rhs in
                let lhsLocal = Self.matchesLocal(lhs.shortName, localOrigin.branchName)
                let rhsLocal = Self.matchesLocal(rhs.shortName, localOrigin.branchName)
                if lhsLocal != rhsLocal { return lhsLocal }
                let lhsMainline = Self.isMainlineRemote(lhs.shortName)
                let rhsMainline = Self.isMainlineRemote(rhs.shortName)
                if lhsMainline != rhsMainline { return lhsMainline }
                return lhs.shortName.localizedStandardCompare(rhs.shortName) == .orderedAscending
            }.first
            if let bestSame {
                // The remote branch may have been fast-forwarded to the
                // mainline tip. Keep the branch's actual creation commit as
                // the fork point so "since fork" statistics remain meaningful.
                var forkOID = upstream.oid
                if let localFork = localOrigin.commitOID, localFork != upstream.oid {
                    let localForkIsAncestor = await isAncestor(localFork, upstream.oid)
                    if localForkIsAncestor {
                        forkOID = localFork
                    }
                }
                return await origin(
                    branchName: bestSame.shortName,
                    commitOID: forkOID,
                    confidence: .inferred,
                    authors: localOrigin.authors
                )
            }
        }

        let upstreamLeaf = Self.leafName(of: upstream.shortName)

        // Probing every remote branch costs several Git calls each, which makes
        // the sheet crawl on large repositories. Rank candidates by cheap
        // signals, cap the list, then probe the remaining ones concurrently.
        // The ancestor test comes free with the merge base (base == candidate).
        let ranked = remotes
            .filter { $0.fullName != upstream.fullName }
            .filter { Self.leafName(of: $0.shortName) != upstreamLeaf }
            .sorted { lhs, rhs in
                let lhsLocal = Self.matchesLocal(lhs.shortName, localOrigin.branchName)
                let rhsLocal = Self.matchesLocal(rhs.shortName, localOrigin.branchName)
                if lhsLocal != rhsLocal { return lhsLocal }
                let lhsMainline = Self.isMainlineRemote(lhs.shortName)
                let rhsMainline = Self.isMainlineRemote(rhs.shortName)
                if lhsMainline != rhsMainline { return lhsMainline }
                return lhs.shortName < rhs.shortName
            }
            .prefix(24)

        struct Probe {
            let name: String
            let oid: String
            let base: String
            let distance: Int
            let matchedLocal: Bool
            let mainline: Bool
        }

        struct BaseProbe: Sendable {
            let name: String
            let oid: String
            let base: String?
            let matchedLocal: Bool
            let mainline: Bool
        }

        // Merge bases are per candidate, but distances are per base: remote
        // branches cut from the same mainline share one `rev-list --count`.
        let baseProbes = await concurrentMap(Array(ranked), limit: 8) { candidate in
            BaseProbe(
                name: candidate.shortName,
                oid: candidate.oid,
                base: await self.mergeBase(upstream.oid, candidate.oid),
                matchedLocal: Self.matchesLocal(candidate.shortName, localOrigin.branchName),
                mainline: Self.isMainlineRemote(candidate.shortName)
            )
        }

        let bases = Array(Set(baseProbes.compactMap(\.base))).filter { $0 != upstream.oid }
        let measured = await concurrentMap(bases, limit: 8) { base in
            (base, await self.revListCount(from: base, to: upstream.oid))
        }
        var distanceByBase: [String: Int] = [:]
        for (base, distance) in measured {
            if let distance { distanceByBase[base] = distance }
        }

        var probes: [Probe] = []
        for probe in baseProbes {
            guard let base = probe.base, base != upstream.oid,
                  let distance = distanceByBase[base], distance > 0 else { continue }
            probes.append(Probe(
                name: probe.name,
                oid: probe.oid,
                base: base,
                distance: distance,
                matchedLocal: probe.matchedLocal,
                mainline: probe.mainline
            ))
        }

        var best: (name: String, base: String, score: OriginScore)?
        for probe in probes {
            let score = OriginScore(
                localMatchRank: probe.matchedLocal ? 0 : 1,
                distance: probe.distance,
                mainlineRank: probe.mainline ? 0 : 1,
                ancestorRank: probe.base == probe.oid ? 0 : 1,
                name: probe.name
            )
            if best.map({ score < $0.score }) ?? true {
                best = (probe.name, probe.base, score)
            }
        }

        if let best {
            return await origin(
                branchName: best.name,
                commitOID: best.base,
                confidence: .inferred,
                authors: localOrigin.authors
            )
        }

        // No remote candidate had a merge base; reuse the local record but name
        // the remote ref the branch actually tracks.
        if let localName = localOrigin.branchName,
           let matched = remotes.first(where: { $0.shortName.hasSuffix("/\(localName)") }) {
            return await origin(
                branchName: matched.shortName,
                commitOID: localOrigin.commitOID,
                confidence: localOrigin.confidence,
                authors: localOrigin.authors
            )
        }
        return nil
    }

    static func leafName(of shortName: String) -> String {
        guard let slash = shortName.firstIndex(of: "/") else { return shortName }
        return String(shortName[shortName.index(after: slash)...])
    }

    static func matchesLocal(_ remoteName: String, _ localName: String?) -> Bool {
        guard let localName else { return false }
        return remoteName == localName || remoteName.hasSuffix("/\(localName)")
    }

    static func isMainlineRemote(_ shortName: String) -> Bool {
        mainlineNames.contains(leafName(of: shortName).lowercased())
    }

    func origin(
        branchName: String?,
        commitOID: String?,
        confidence: BranchOriginConfidence,
        createdAt: Date? = nil,
        authors: [BranchAuthor]? = nil
    ) async -> BranchOrigin {
        var subject: String?
        var date = createdAt
        var resolvedAuthors = authors ?? []
        if let commitOID {
            subject = await commitSubject(for: commitOID)
            if date == nil {
                date = await commitDate(for: commitOID)
            }
            if resolvedAuthors.isEmpty, let author = await commitAuthor(for: commitOID) {
                resolvedAuthors = [author]
            }
        }
        return BranchOrigin(
            branchName: branchName,
            commitOID: commitOID,
            commitSubject: subject,
            confidence: confidence,
            createdAt: date,
            authors: resolvedAuthors
        )
    }

    static let mainlineNames: Set<String> = [
        "main", "master", "trunk", "develop", "development"
    ]

    static func isRevisionExpression(_ value: String) -> Bool {
        if value.uppercased() == "HEAD" { return true }
        if looksLikeHash(value) { return true }
        return value.contains("~") || value.contains("^") || value.contains("@{")
    }

    static func looksLikeHash(_ value: String) -> Bool {
        guard (7...64).contains(value.count) else { return false }
        return value.allSatisfy { $0.isHexDigit }
    }

    func normalizeSourceName(
        _ source: String,
        localBranches: [RefInfo],
        targetName: String,
        upstreamName: String? = nil
    ) -> String? {
        let normalizedRemote: (String) -> String = { value in
            value.hasPrefix("refs/remotes/")
                ? String(value.dropFirst("refs/remotes/".count))
                : value
        }
        // Checking out an existing remote branch makes Git record
        // `Created from origin/<same-name>`. That is the remote counterpart
        // itself, not a separate parent branch, so it must not be reported as
        // the branch's local origin.
        if let upstreamName,
           !upstreamName.isEmpty,
           normalizedRemote(source) == normalizedRemote(upstreamName) {
            return nil
        }
        if source.hasPrefix("refs/heads/") {
            return String(source.dropFirst("refs/heads/".count))
        }
        if source.hasPrefix("refs/remotes/") {
            return String(source.dropFirst("refs/remotes/".count))
        }
        // A branch created from a remote-tracking ref is often shown as
        // `origin/name`. Prefer the corresponding local branch when one exists.
        if let slash = source.firstIndex(of: "/") {
            let prefix = String(source[..<slash])
            let rest = String(source[source.index(after: slash)...])
            if ["origin", "upstream"].contains(prefix),
               rest != targetName,
               localBranches.contains(where: { $0.shortName == rest }) {
                return rest
            }
        }
        return source
    }

    static func creationSource(from message: String) -> String? {
        guard message.hasPrefix("branch: Created from ") else { return nil }
        let source = String(message.dropFirst("branch: Created from ".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return source.isEmpty ? nil : source
    }

    func parseReflogLine(_ line: String) -> ReflogEntry? {
        let fields = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
        guard fields.count >= 2 else { return nil }
        let oid = String(fields[0])
        guard Self.looksLikeHash(oid) else { return nil }

        let selector = String(fields[1])
        var date: Date?
        if let open = selector.lastIndex(of: "{"),
           let close = selector.lastIndex(of: "}"),
           open < close {
            let rawDate = String(selector[selector.index(after: open)..<close])
            date = try? Date(rawDate, strategy: .iso8601)
        }

        // Creation entries use: OID, selector, actor name, actor e-mail, subject.
        if fields.count == 5 {
            let name = String(fields[2]).trimmingCharacters(in: .whitespacesAndNewlines)
            let email = String(fields[3]).trimmingCharacters(in: .whitespacesAndNewlines)
            let actor = name.isEmpty && email.isEmpty
                ? nil
                : BranchAuthor(name: name, email: email)
            let message = String(fields[4])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return ReflogEntry(oid: oid, message: message, date: date, actor: actor)
        }

        // Other call sites use: OID, selector, subject.
        let messageIndex = fields.count == 3 ? 2 : 1
        let message = String(fields[messageIndex])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ReflogEntry(oid: oid, message: message, date: date, actor: nil)
    }
}

// MARK: - Merge history

private extension GitRepository {
    struct MergeRecord {
        let oid: String
        let parents: [String]
        let subject: String
        let author: BranchAuthor
    }

    func mergeRelation(name: String, record: MergeRecord) -> BranchRelation {
        BranchRelation(
            name: name,
            oid: record.oid,
            subject: record.subject,
            authors: [record.author]
        )
    }

    /// Keeps the newest merge record's subject/OID but accumulates every
    /// operator that merged the same branch into the destination.
    func relationWithAuthors(name: String, records: [MergeRecord]) -> BranchRelation? {
        guard let first = records.first else { return nil }
        return records.dropFirst().reduce(mergeRelation(name: name, record: first)) {
            $0.adding(author: $1.author)
        }
    }

    func findMergedIn(
        target: RefInfo,
        branches: [RefInfo],
        forkOID: String?,
        mergeBases: [String: String],
        reflog: [ReflogEntry] = []
    ) async -> [BranchRelation] {
        // Reflogs record the merges actually performed on this branch. Graph
        // scanning of first-parent history over-reports when a branch was
        // fast-forwarded to the mainline: it sees every merge that happened on
        // mainline before the fast-forward as if it had been merged here.
        if !reflog.isEmpty {
            return await directMergedIn(from: reflog, target: target, branches: branches)
        }

        var range: String?
        if let forkOID {
            if await isAncestor(forkOID, target.oid) {
                range = "\(forkOID)..\(target.oid)"
            }
        }

        let records = await mergeRecords(for: target.oid, range: range)
        guard !records.isEmpty else { return [] }

        var byName: [String: BranchRelation] = [:]
        var recordForParent: [String: MergeRecord] = [:]
        for record in records {
            for parent in record.parents.dropFirst() where recordForParent[parent] == nil {
                recordForParent[parent] = record
            }
        }

        // Git's merge message names the branch that was merged. This is the
        // most precise mapping when a branch has advanced since the merge, and
        // it also catches branches that have since been deleted.
        for record in records {
            for rawName in mergedBranchNames(from: record.subject) {
                guard let name = normalizeRelationName(
                    rawName,
                    localBranches: branches,
                    target: target.shortName
                ) else { continue }
                if let existing = byName[name] {
                    byName[name] = existing.adding(author: record.author)
                } else {
                    byName[name] = mergeRelation(name: name, record: record)
                }
            }
        }

        // Exact tips cover custom merge messages for branches that have not
        // moved since the merge. When Git's message already names a branch, do
        // not also attach an unrelated lookalike branch that happens to share
        // the same tip.
        for record in records where mergedBranchNames(from: record.subject).isEmpty {
            for branch in branches where branch.shortName != target.shortName {
                guard recordForParent[branch.oid]?.oid == record.oid,
                      byName[branch.shortName] == nil else { continue }
                byName[branch.shortName] = mergeRelation(name: branch.shortName, record: record)
            }
        }

        // With a custom/empty merge message and an advanced source branch, use
        // the merge base only when exactly one local branch points at it. This
        // avoids listing every branch that happens to share the same base.
        //
        // The merge base used to be recomputed inside this triple loop: every
        // custom merge message × every parent × every branch spawned the same
        // `git merge-base target <branch>` again. On a long-lived release
        // branch that was hundreds of identical commands; the map makes it
        // zero.
        var branchesByBase: [String: [RefInfo]] = [:]
        for branch in branches where branch.shortName != target.shortName {
            guard let base = mergeBases[branch.shortName] else { continue }
            branchesByBase[base, default: []].append(branch)
        }
        for record in records where mergedBranchNames(from: record.subject).isEmpty {
            for parent in record.parents.dropFirst() {
                let candidates = branchesByBase[parent] ?? []
                guard candidates.count == 1, let candidate = candidates.first,
                      byName[candidate.shortName] == nil else { continue }
                byName[candidate.shortName] = mergeRelation(name: candidate.shortName, record: record)
            }
        }

        return byName.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Only merges explicitly recorded in the branch's own reflog count as
    /// "merged into this branch" (`merge <branch>: ...` / `pull ...`).
    func directMergedIn(
        from entries: [ReflogEntry],
        target: RefInfo,
        branches: [RefInfo]
    ) async -> [BranchRelation] {
        var byName: [String: BranchRelation] = [:]
        // Entries are newest-first, so the first occurrence of a branch keeps
        // its newest merge/update metadata; later entries only add authors.
        for entry in entries {
            guard let raw = reflogMergeSource(from: entry.message, upstreamName: target.upstream),
                  let name = normalizeRelationName(
                      raw,
                      localBranches: branches,
                      target: target.shortName
                  ) else { continue }
            let author: BranchAuthor?
            if let actor = entry.actor {
                author = actor
            } else {
                author = await commitAuthor(for: entry.oid)
            }
            if let existing = byName[name] {
                if let author {
                    byName[name] = existing.adding(author: author)
                }
            } else {
                let subject = await commitSubject(for: entry.oid)
                byName[name] = BranchRelation(
                    name: name,
                    oid: entry.oid,
                    subject: subject,
                    authors: author.map { [$0] } ?? []
                )
            }
        }
        return byName.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Extracts the merged source branch from Git's reflog message, e.g.
    /// `merge master: Fast-forward`, `merge origin/master: Merge made...`,
    /// `pull --progress origin master: Merge made...`, `pull: Fast-forward`.
    func reflogMergeSource(from message: String, upstreamName: String?) -> String? {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("merge ") {
            var rest = String(trimmed.dropFirst("merge ".count))
            if let colon = rest.firstIndex(of: ":") {
                rest = String(rest[..<colon])
            }
            if let quoted = Self.firstQuotedName(in: rest) {
                return quoted
            }
            let token = rest.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
            return token?.isEmpty == false ? token : nil
        }
        if lower.hasPrefix("pull") {
            var rest = String(trimmed.dropFirst("pull".count))
            if let colon = rest.firstIndex(of: ":") {
                rest = String(rest[..<colon])
            }
            let tokens = rest.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map(String.init)
                .filter { !$0.hasPrefix("-") }
            if tokens.count >= 2 {
                return tokens.last
            }
            if let upstreamName, !upstreamName.isEmpty {
                if let slash = upstreamName.firstIndex(of: "/") {
                    return String(upstreamName[upstreamName.index(after: slash)...])
                }
                return upstreamName
            }
        }
        return nil
    }

    static func firstQuotedName(in text: String) -> String? {
        for quote in ["'", "\""] {
            if let open = text.firstIndex(of: Character(quote)),
               let close = text[text.index(after: open)...].firstIndex(of: Character(quote)) {
                let name = String(text[text.index(after: open)..<close])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { return name }
            }
        }
        return nil
    }

    func findMergedInto(
        target: RefInfo,
        branches: [RefInfo],
        forkOID: String?,
        mergeBases: [String: String]
    ) async -> [BranchRelation] {
        let others = branches.filter { $0.shortName != target.shortName }

        // Each destination branch needs a merge-base check plus a merge-log
        // read; on a repository with dozens of branches those calls are
        // independent, so probe them in small parallel batches.
        let found = await concurrentMap(others, limit: 6) { branch -> [String: BranchRelation] in
            guard let base = mergeBases[branch.shortName] else { return [:] }

            // A merge base at (or before) the target's fork point is shared
            // history, not proof that this branch was merged into the other
            // branch.
            if let forkOID {
                if base == forkOID { return [:] }
                if await self.isAncestor(base, forkOID) { return [:] }
            }

            let range: String?
            if let forkOID {
                range = await self.isAncestor(forkOID, branch.oid)
                    ? "\(forkOID)..\(branch.oid)"
                    : nil
            } else {
                range = nil
            }
            let records = await self.mergeRecords(for: branch.oid, range: range)

            // Prefer the branch named by Git's merge message. It remains correct
            // when the target advanced after the merge.
            let messageMatches = records.filter { record in
                self.resolvedBranchNames(from: record.subject, localBranches: branches)
                    .contains(target.shortName)
            }
            if let relation = self.relationWithAuthors(
                name: branch.shortName,
                records: messageMatches
            ) {
                return [branch.shortName: relation]
            }

            // Exact parent tip catches custom merge messages when the target
            // has not moved since the merge. Do not use it when the message
            // names another local branch: a lookalike branch can share the
            // same commit without ever having been merged.
            let tipMatches = records.filter { record in
                let resolved = self.resolvedBranchNames(
                    from: record.subject,
                    localBranches: branches
                )
                return (resolved.isEmpty || resolved.contains(target.shortName))
                    && record.parents.dropFirst().contains(target.oid)
            }
            if let relation = self.relationWithAuthors(
                name: branch.shortName,
                records: tipMatches
            ) {
                return [branch.shortName: relation]
            }

            // Fall back to the merge base only for custom/empty messages. A
            // custom message on a merge of some other branch that shares the
            // same base is not enough evidence that this target was merged.
            let baseMatches = records.filter { record in
                let resolved = self.resolvedBranchNames(
                    from: record.subject,
                    localBranches: branches
                )
                return (resolved.isEmpty || resolved.contains(target.shortName))
                    && record.parents.dropFirst().contains(base)
            }
            if let relation = self.relationWithAuthors(
                name: branch.shortName,
                records: baseMatches
            ) {
                return [branch.shortName: relation]
            }

            return [:]
        }

        var byName: [String: BranchRelation] = [:]
        for partial in found {
            byName.merge(partial) { current, _ in current }
        }
        return byName.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func mergeRecords(for revision: String, range: String?) async -> [MergeRecord] {
        var rangeBase: String?
        var canUseGraph = true
        if let range {
            let parts = range.components(separatedBy: "..")
            if parts.count == 2, !parts[0].isEmpty {
                rangeBase = parts[0]
            } else {
                canUseGraph = false
            }
        }
        if canUseGraph {
            switch await graphCache.mergeRecords(
                repository: self,
                tip: revision,
                rangeBase: rangeBase
            ) {
            case .value(let records):
                return records.map { record in
                    MergeRecord(
                        oid: record.oid,
                        parents: record.parents,
                        subject: record.subject,
                        author: BranchAuthor(
                            name: record.authorName,
                            email: record.authorEmail
                        )
                    )
                }
            case .unavailable:
                break
            }
        }
        var arguments = ["log"]
        if let range {
            arguments.append(range)
        } else {
            arguments.append(revision)
        }
        arguments += [
            "--first-parent",
            "--merges",
            "--format=%H%x09%P%x09%an%x09%ae%x09%s"
        ]

        guard let raw = try? await output(arguments) else { return [] }
        return raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line in
                let fields = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
                guard fields.count == 5 else { return nil }
                let oid = String(fields[0])
                guard Self.looksLikeHash(oid) else { return nil }
                let parents = fields[1]
                    .split(separator: " ", omittingEmptySubsequences: true)
                    .map(String.init)
                guard !parents.isEmpty else { return nil }
                let author = BranchAuthor(
                    name: String(fields[2]),
                    email: String(fields[3])
                )
                return MergeRecord(
                    oid: oid,
                    parents: parents,
                    subject: String(fields[4]),
                    author: author
                )
            }
    }

    /// Extracts branch names from Git's default merge subjects. Only names that
    /// Git actually merged are returned; the destination branch in an
    /// "into <branch>" suffix is intentionally skipped.
    func mergedBranchNames(from subject: String) -> [String] {
        if subject.hasPrefix("Merge branches ") {
            return quotedNames(in: subject)
        }
        if subject.hasPrefix("Merge branch ")
            || subject.hasPrefix("Merge remote-tracking branch ") {
            return Array(quotedNames(in: subject).prefix(1))
        }
        if subject.hasPrefix("Merge pull request ") {
            guard let fromRange = subject.range(of: " from "),
                  let intoRange = subject.range(of: " into ", range: fromRange.upperBound..<subject.endIndex) else {
                return []
            }
            let name = String(subject[fromRange.upperBound..<intoRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? [] : [name]
        }
        return []
    }

    func quotedNames(in text: String) -> [String] {
        var names: [String] = []
        var index = text.startIndex
        while let open = text[index...].firstIndex(of: "'") {
            let afterOpen = text.index(after: open)
            guard let close = text[afterOpen...].firstIndex(of: "'") else { break }
            let name = String(text[afterOpen..<close])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names.append(name) }
            index = text.index(after: close)
        }
        return names
    }

    func resolvedBranchNames(
        from subject: String,
        localBranches: [RefInfo]
    ) -> [String] {
        mergedBranchNames(from: subject).compactMap {
            canonicalBranchName($0, localBranches: localBranches)
        }
    }

    func canonicalBranchName(
        _ raw: String,
        localBranches: [RefInfo]
    ) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if name.hasPrefix("refs/heads/") {
            name = String(name.dropFirst("refs/heads/".count))
        } else if name.hasPrefix("refs/remotes/") {
            name = String(name.dropFirst("refs/remotes/".count))
        }

        if localBranches.contains(where: { $0.shortName == name }) {
            return name
        }
        // GitHub PR subjects use "from <owner>/<branch>"; custom remote names
        // and fork owners are also prefixes. Match the longest local branch
        // name that is a path suffix instead of only origin/upstream.
        let suffixMatches = localBranches.filter {
            name.hasSuffix("/\($0.shortName)")
        }
        if let best = suffixMatches.max(by: { $0.shortName.count < $1.shortName.count }) {
            return best.shortName
        }
        return name
    }

    func normalizeRelationName(
        _ raw: String,
        localBranches: [RefInfo],
        target: String
    ) -> String? {
        guard let name = canonicalBranchName(raw, localBranches: localBranches),
              name != target else { return nil }
        return name
    }
}

// MARK: - Small git helpers

private extension GitRepository {
    /// Runs `transform` over the elements in small batches. Probing a large
    /// repository one branch at a time is slow; launching every branch at once
    /// thrashes the CPU, so batches of six keep both latency and load sane.
    func concurrentMap<Element: Sendable, Result: Sendable>(
        _ elements: [Element],
        limit: Int = 6,
        _ transform: @Sendable @escaping (Element) async -> Result
    ) async -> [Result] {
        guard !elements.isEmpty else { return [] }
        let batchSize = max(1, limit)
        var results: [Result] = []
        results.reserveCapacity(elements.count)
        var start = 0
        while start < elements.count {
            if Task.isCancelled { break }
            let end = min(start + batchSize, elements.count)
            let batch = Array(elements[start..<end])
            let partial = await withTaskGroup(of: Result.self) { group -> [Result] in
                for element in batch {
                    group.addTask { await transform(element) }
                }
                var values: [Result] = []
                for await value in group { values.append(value) }
                return values
            }
            results.append(contentsOf: partial)
            if Task.isCancelled { break }
            start = end
        }
        return results
    }

    /// One `merge-base` per local branch, shared by both merge directions.
    func branchMergeBases(target: RefInfo, branches: [RefInfo]) async -> [String: String] {
        let pairs = await concurrentMap(branches, limit: 6) { branch in
            (branch.shortName, await self.mergeBase(target.oid, branch.oid))
        }
        var result: [String: String] = [:]
        for (name, base) in pairs {
            if let base { result[name] = base }
        }
        return result
    }

    var cacheRepoPath: String {
        rootURL.resolvingSymlinksInPath().path
    }

    func commitSubject(for oid: String) async -> String? {
        guard !oid.isEmpty, !Task.isCancelled else { return nil }
        if let cached = await BranchDetailsCache.shared.commitSubject(oid: oid) {
            return cached
        }
        guard let subject = try? await output(["log", "-1", "--format=%s", oid]) else {
            return nil
        }
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? nil : trimmed
        if !Task.isCancelled {
            await BranchDetailsCache.shared.storeCommitSubject(oid: oid, value: value)
        }
        return value
    }

    func commitAuthor(for oid: String) async -> BranchAuthor? {
        guard !oid.isEmpty, !Task.isCancelled else { return nil }
        if let cached = await BranchDetailsCache.shared.commitAuthor(oid: oid) {
            return cached
        }
        guard let raw = try? await output(["log", "-1", "--format=%an%x09%ae", oid]) else {
            return nil
        }
        let fields = raw.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard let name = fields.first.map(String.init) else { return nil }
        let email = fields.count > 1 ? String(fields[1]) : ""
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty || !trimmedEmail.isEmpty else { return nil }
        let author = BranchAuthor(name: trimmedName, email: trimmedEmail)
        if !Task.isCancelled {
            await BranchDetailsCache.shared.storeCommitAuthor(oid: oid, value: author)
        }
        return author
    }

    func commitDate(for oid: String) async -> Date? {
        guard !oid.isEmpty,
              let raw = try? await output(["log", "-1", "--format=%at", oid]),
              let timestamp = TimeInterval(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return Date(timeIntervalSince1970: timestamp)
    }

    /// Statistics for the branch's configured upstream. A branch without an
    /// upstream, or one whose fork point is not an ancestor of the remote tip,
    /// has no meaningful "since fork" range and returns nil.
    func remoteBranchStatistics(
        target: RefInfo,
        refs: [RefInfo],
        forkOID: String?
    ) async -> (tipOID: String, statistics: BranchStatistics)? {
        guard let upstreamName = target.upstream, !upstreamName.isEmpty,
              let upstream = refs.first(where: {
                  $0.kind == .remoteBranch
                      && ($0.shortName == upstreamName
                          || $0.fullName == "refs/remotes/\(upstreamName)")
              }),
              let forkOID,
              await isAncestor(forkOID, upstream.oid)
        else {
            return nil
        }

        let commitCount: Int
        if forkOID == upstream.oid {
            commitCount = 0
        } else {
            guard let measured = await revListCount(from: forkOID, to: upstream.oid) else {
                return nil
            }
            commitCount = measured
        }
        guard let changed = await nameStatusDetails(from: forkOID, to: upstream.oid) else {
            return nil
        }
        let counts = changed.counts
        let lineStats = await lineChangeStatistics(from: forkOID, to: upstream.oid)
        return (
            upstream.oid,
            BranchStatistics(
                commitCount: commitCount,
                addedFiles: counts.added,
                deletedFiles: counts.deleted,
                modifiedFiles: counts.modified,
                addedFilePaths: changed.added,
                deletedFilePaths: changed.deleted,
                modifiedFilePaths: changed.modified,
                addedLines: lineStats.addedLines,
                modifiedLines: lineStats.modifiedLines,
                deletedLines: lineStats.deletedLines,
                linesAvailable: lineStats.isAvailable,
                linesTruncated: lineStats.isTruncated
            )
        )
    }

    func lineChangeStatistics(from base: String, to tip: String) async -> LineChangeStatistics {
        guard !Task.isCancelled else { return .unavailable }
        let repo = cacheRepoPath
        if let cached = await BranchDetailsCache.shared.lineChangeStatistics(repo: repo, base: base, tip: tip) {
            return cached
        }
        guard let output = try? await boundedOutput([
            "diff",
            "--no-color",
            "--no-ext-diff",
            "--unified=0",
            "--find-renames",
            "\(base)..\(tip)",
        ]) else {
            return .unavailable
        }
        let value = LineChangeStatisticsParser.parse(diff: output.text)
            .markingTruncated(output.truncated)
        if !Task.isCancelled {
            await BranchDetailsCache.shared.storeLineChangeStatistics(
                repo: repo, base: base, tip: tip, value: value
            )
        }
        return value
    }

    func nameStatusDetails(
        from base: String,
        to tip: String
    ) async -> NameStatusDetails? {
        guard !Task.isCancelled else { return nil }
        let repo = cacheRepoPath
        if let cached = await BranchDetailsCache.shared.nameStatusDetails(repo: repo, base: base, tip: tip) {
            return cached
        }
        guard let raw = try? await output([
            "diff", "--name-status", "-z", "--find-renames", "\(base)..\(tip)"
        ]) else {
            return nil
        }
        let value = NameStatusDetails.parse(raw)
        if !Task.isCancelled {
            await BranchDetailsCache.shared.storeNameStatusDetails(
                repo: repo, base: base, tip: tip, value: value
            )
        }
        return value
    }

    func mergeBase(_ lhs: String, _ rhs: String) async -> String? {
        guard !Task.isCancelled else { return nil }
        let repo = cacheRepoPath
        if let cached = await BranchDetailsCache.shared.mergeBase(repo: repo, a: lhs, b: rhs) {
            return cached
        }
        switch await graphCache.mergeBase(repository: self, lhs: lhs, rhs: rhs) {
        case .value(let base):
            if let base, !Task.isCancelled {
                await BranchDetailsCache.shared.storeMergeBase(
                    repo: repo, a: lhs, b: rhs, value: base
                )
            }
            return base
        case .unavailable:
            break
        }
        guard let result = try? await run(["merge-base", lhs, rhs]),
              result.exitCode == 0 else {
            return nil
        }
        let oid = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !oid.isEmpty else { return nil }
        if !Task.isCancelled {
            await BranchDetailsCache.shared.storeMergeBase(repo: repo, a: lhs, b: rhs, value: oid)
        }
        return oid
    }

    func isAncestor(_ ancestor: String, _ descendant: String) async -> Bool {
        guard !Task.isCancelled else { return false }
        let repo = cacheRepoPath
        if let cached = await BranchDetailsCache.shared.isAncestor(
            repo: repo, ancestor: ancestor, descendant: descendant
        ) {
            return cached
        }
        switch await graphCache.isAncestor(
            repository: self, ancestor: ancestor, descendant: descendant
        ) {
        case .value(let isAncestor):
            if !Task.isCancelled {
                await BranchDetailsCache.shared.storeIsAncestor(
                    repo: repo, ancestor: ancestor, descendant: descendant, value: isAncestor
                )
            }
            return isAncestor
        case .unavailable:
            break
        }
        guard let result = try? await run(["merge-base", "--is-ancestor", ancestor, descendant]) else {
            return false
        }
        // Git defines 0 = ancestor, 1 = not ancestor; any other exit code is a
        // real error (bad object/repo) and must not poison the shared cache.
        guard result.exitCode == 0 || result.exitCode == 1 else {
            return false
        }
        let value = result.exitCode == 0
        if !Task.isCancelled {
            await BranchDetailsCache.shared.storeIsAncestor(
                repo: repo, ancestor: ancestor, descendant: descendant, value: value
            )
        }
        return value
    }

    func revListCount(from base: String, to tip: String) async -> Int? {
        guard !Task.isCancelled else { return nil }
        let repo = cacheRepoPath
        if let cached = await BranchDetailsCache.shared.revListCount(repo: repo, from: base, to: tip) {
            return cached
        }
        switch await graphCache.revListCount(repository: self, base: base, tip: tip) {
        case .value(let count):
            if !Task.isCancelled {
                await BranchDetailsCache.shared.storeRevListCount(
                    repo: repo, from: base, to: tip, value: count
                )
            }
            return count
        case .unavailable:
            break
        }
        guard let raw = try? await output(["rev-list", "--count", "\(base)..\(tip)"]),
              let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        if !Task.isCancelled {
            await BranchDetailsCache.shared.storeRevListCount(
                repo: repo, from: base, to: tip, value: value
            )
        }
        return value
    }
}
