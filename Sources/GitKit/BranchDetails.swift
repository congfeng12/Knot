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

public struct BranchOrigin: Sendable, Hashable {
    public let branchName: String?
    public let commitOID: String?
    public let commitSubject: String?
    public let confidence: BranchOriginConfidence

    public init(
        branchName: String?,
        commitOID: String?,
        commitSubject: String?,
        confidence: BranchOriginConfidence
    ) {
        self.branchName = branchName
        self.commitOID = commitOID
        self.commitSubject = commitSubject
        self.confidence = confidence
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

    public init(name: String, oid: String? = nil, subject: String? = nil) {
        self.name = name
        self.oid = oid
        self.subject = subject
    }

    public var id: String { name }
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
        refs: [RefInfo]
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

        let tipSubject = await commitSubject(for: target.oid)
        let origin = await resolveOrigin(
            name: name,
            targetOID: target.oid,
            branches: branches
        )
        let remoteOrigin = await resolveRemoteOrigin(
            target: target,
            refs: refs,
            localOrigin: origin
        )
        let forkOID = origin.commitOID
        let mergedIn = await findMergedIn(
            target: target,
            branches: branches,
            forkOID: forkOID
        )
        let mergedInto = await findMergedInto(
            target: target,
            branches: branches,
            forkOID: forkOID
        )

        return BranchDetails(
            branchName: name,
            tipOID: target.oid,
            tipSubject: tipSubject,
            forkOID: forkOID,
            origin: origin,
            upstreamName: target.upstream,
            remoteOrigin: remoteOrigin,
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
    }

    func resolveOrigin(
        name: String,
        targetOID: String,
        branches: [RefInfo]
    ) async -> BranchOrigin {
        if let creation = await creationEntry(for: name) {
            let source = Self.creationSource(from: creation.message)

            if let source, !Self.isRevisionExpression(source) {
                return await origin(
                    branchName: normalizeSourceName(
                        source,
                        localBranches: branches,
                        targetName: name
                    ),
                    commitOID: creation.oid,
                    confidence: .reflog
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
                        targetName: name
                    ),
                    commitOID: creation.oid,
                    confidence: .reflog
                )
            }

            // A hash or revision expression is a recorded creation point even
            // when Git no longer has a branch name for it.
            if let source, Self.looksLikeHash(source) {
                return await origin(
                    branchName: nil,
                    commitOID: source,
                    confidence: .reflog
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

        if let creation = await creationEntry(for: name) {
            return await origin(
                branchName: nil,
                commitOID: creation.oid,
                confidence: .unknown
            )
        }

        return BranchOrigin(
            branchName: nil,
            commitOID: nil,
            commitSubject: nil,
            confidence: .unknown
        )
    }

    func creationEntry(for branch: String) async -> ReflogEntry? {
        let ref = "refs/heads/\(branch)"
        guard let raw = try? await output([
            "reflog", "show", "--format=%H%x09%gs", ref
        ]) else {
            return nil
        }
        let lines = raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // `git reflog show` is newest-first; the branch's creation entry is the
        // oldest retained record.
        guard let oldest = lines.last,
              let entry = parseReflogLine(oldest) else {
            return nil
        }
        return entry
    }

    func sourceBranchFromHEADReflog(
        creationOID: String,
        targetBranch: String
    ) async -> String? {
        guard let raw = try? await output([
            "reflog", "show", "--format=%H%x09%gs", "HEAD"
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

        var best: (name: String, base: String, score: OriginScore)?

        for candidate in branches where candidate.shortName != name {
            guard let base = await mergeBase(targetOID, candidate.oid),
                  base != targetOID else { continue }
            guard let distance = await revListCount(from: base, to: targetOID),
                  distance > 0 else { continue }

            let candidateIsAncestor = await isAncestor(candidate.oid, targetOID)
            let mainline = Self.mainlineNames.contains(candidate.shortName.lowercased())
            let score = OriginScore(
                // A source branch is usually an ancestor of the target. If it
                // has moved on, the graph relationship is still enough to rank
                // it as a candidate.
                ancestorRank: candidateIsAncestor ? 0 : 1,
                distance: distance,
                mainlineRank: mainline ? 0 : 1,
                name: candidate.shortName
            )

            if best == nil || score < best!.score {
                best = (candidate.shortName, base, score)
            }
        }

        guard let best else { return nil }
        return (best.name, best.base)
    }

    struct OriginScore: Comparable {
        let ancestorRank: Int
        let distance: Int
        let mainlineRank: Int
        let name: String

        static func < (lhs: OriginScore, rhs: OriginScore) -> Bool {
            if lhs.ancestorRank != rhs.ancestorRank { return lhs.ancestorRank < rhs.ancestorRank }
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.mainlineRank != rhs.mainlineRank { return lhs.mainlineRank < rhs.mainlineRank }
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
        let remotes = refs.filter { $0.kind == .remoteBranch }
        guard let upstream = remotes.first(where: {
            $0.shortName == upstreamName || $0.fullName == "refs/remotes/\(upstreamName)"
        }) else {
            return nil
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

        var probes: [Probe] = []
        await withTaskGroup(of: Probe?.self) { group in
            for candidate in ranked {
                let name = candidate.shortName
                let oid = candidate.oid
                let matchedLocal = Self.matchesLocal(name, localOrigin.branchName)
                let mainline = Self.isMainlineRemote(name)
                group.addTask { [weak self] in
                    guard let self,
                          let base = await self.mergeBase(upstream.oid, oid),
                          base != upstream.oid,
                          let distance = await self.revListCount(from: base, to: upstream.oid),
                          distance > 0 else { return nil }
                    return Probe(
                        name: name,
                        oid: oid,
                        base: base,
                        distance: distance,
                        matchedLocal: matchedLocal,
                        mainline: mainline
                    )
                }
            }
            for await probe in group {
                if let probe { probes.append(probe) }
            }
        }

        var best: (name: String, base: String, score: OriginScore)?
        for probe in probes {
            let score = OriginScore(
                ancestorRank: probe.matchedLocal ? 0 : (probe.base == probe.oid ? 1 : 2),
                distance: probe.distance,
                mainlineRank: probe.mainline ? 0 : 1,
                name: probe.name
            )
            if best == nil || score < best!.score {
                best = (probe.name, probe.base, score)
            }
        }

        if let best {
            return await origin(
                branchName: best.name,
                commitOID: best.base,
                confidence: .inferred
            )
        }

        // No remote candidate had a merge base; reuse the local record but name
        // the remote ref the branch actually tracks.
        if let localName = localOrigin.branchName,
           let matched = remotes.first(where: { $0.shortName.hasSuffix("/\(localName)") }) {
            return await origin(
                branchName: matched.shortName,
                commitOID: localOrigin.commitOID,
                confidence: localOrigin.confidence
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
        confidence: BranchOriginConfidence
    ) async -> BranchOrigin {
        var subject: String?
        if let commitOID {
            subject = await commitSubject(for: commitOID)
        }
        return BranchOrigin(
            branchName: branchName,
            commitOID: commitOID,
            commitSubject: subject,
            confidence: confidence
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
        targetName: String
    ) -> String {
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
        guard let tab = line.firstIndex(of: "\t") else { return nil }
        let oid = String(line[..<tab])
        guard Self.looksLikeHash(oid) else { return nil }
        let message = String(line[line.index(after: tab)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ReflogEntry(oid: oid, message: message)
    }
}

// MARK: - Merge history

private extension GitRepository {
    struct MergeRecord {
        let oid: String
        let parents: [String]
        let subject: String
    }

    func findMergedIn(
        target: RefInfo,
        branches: [RefInfo],
        forkOID: String?
    ) async -> [BranchRelation] {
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
                ), byName[name] == nil else { continue }
                byName[name] = BranchRelation(
                    name: name,
                    oid: record.oid,
                    subject: record.subject
                )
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
                byName[branch.shortName] = BranchRelation(
                    name: branch.shortName,
                    oid: record.oid,
                    subject: record.subject
                )
            }
        }

        // With a custom/empty merge message and an advanced source branch, use
        // the merge base only when exactly one local branch points at it. This
        // avoids listing every branch that happens to share the same base.
        for record in records where mergedBranchNames(from: record.subject).isEmpty {
            for parent in record.parents.dropFirst() {
                var candidates: [RefInfo] = []
                for branch in branches where branch.shortName != target.shortName {
                    if await mergeBase(target.oid, branch.oid) == parent {
                        candidates.append(branch)
                    }
                }
                guard candidates.count == 1, let candidate = candidates.first,
                      byName[candidate.shortName] == nil else { continue }
                byName[candidate.shortName] = BranchRelation(
                    name: candidate.shortName,
                    oid: record.oid,
                    subject: record.subject
                )
            }
        }

        return byName.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func findMergedInto(
        target: RefInfo,
        branches: [RefInfo],
        forkOID: String?
    ) async -> [BranchRelation] {
        var byName: [String: BranchRelation] = [:]

        for branch in branches where branch.shortName != target.shortName {
            guard let base = await mergeBase(target.oid, branch.oid) else { continue }

            // A merge base at (or before) the target's fork point is shared
            // history, not proof that this branch was merged into the other
            // branch.
            if let forkOID {
                if base == forkOID { continue }
                if await isAncestor(base, forkOID) { continue }
            }

            let range: String?
            if let forkOID {
                range = await isAncestor(forkOID, branch.oid)
                    ? "\(forkOID)..\(branch.oid)"
                    : nil
            } else {
                range = nil
            }
            let records = await mergeRecords(for: branch.oid, range: range)

            // Prefer the branch named by Git's merge message. It remains correct
            // when the target advanced after the merge.
            if let record = records.first(where: { record in
                mergedBranchNames(from: record.subject).contains { name in
                    canonicalBranchName(name, localBranches: branches) == target.shortName
                }
            }) {
                byName[branch.shortName] = BranchRelation(
                    name: branch.shortName,
                    oid: record.oid,
                    subject: record.subject
                )
                continue
            }

            // Exact parent tip catches custom merge messages when the target
            // has not moved since the merge. Do not use it when the message
            // names another branch: a lookalike branch can share the same
            // commit without ever having been merged.
            if let record = records.first(where: { record in
                mergedBranchNames(from: record.subject).isEmpty
                    && record.parents.dropFirst().contains(target.oid)
            }) {
                byName[branch.shortName] = BranchRelation(
                    name: branch.shortName,
                    oid: record.oid,
                    subject: record.subject
                )
                continue
            }

            // Fall back to the merge base only for custom/empty messages. A
            // custom message on a merge of some other branch that shares the
            // same base is not enough evidence that this target was merged.
            if let record = records.first(where: { record in
                mergedBranchNames(from: record.subject).isEmpty
                    && record.parents.dropFirst().contains(base)
            }) {
                byName[branch.shortName] = BranchRelation(
                    name: branch.shortName,
                    oid: record.oid,
                    subject: record.subject
                )
            }
        }

        return byName.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func mergeRecords(for revision: String, range: String?) async -> [MergeRecord] {
        var arguments = ["log"]
        if let range {
            arguments.append(range)
        } else {
            arguments.append(revision)
        }
        arguments += [
            "--first-parent",
            "--merges",
            "--format=%H%x09%P%x09%s"
        ]

        guard let raw = try? await output(arguments) else { return [] }
        return raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line in
                let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard fields.count == 3 else { return nil }
                let oid = String(fields[0])
                guard Self.looksLikeHash(oid) else { return nil }
                let parents = fields[1]
                    .split(separator: " ", omittingEmptySubsequences: true)
                    .map(String.init)
                guard !parents.isEmpty else { return nil }
                return MergeRecord(
                    oid: oid,
                    parents: parents,
                    subject: String(fields[2])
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

        if name.hasPrefix("origin/") || name.hasPrefix("upstream/") {
            let prefixEnd = name.firstIndex(of: "/")!
            let rest = String(name[name.index(after: prefixEnd)...])
            if localBranches.contains(where: { $0.shortName == rest }) {
                name = rest
            }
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
    func commitSubject(for oid: String) async -> String? {
        guard !oid.isEmpty,
              let subject = try? await output(["log", "-1", "--format=%s", oid]) else {
            return nil
        }
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func mergeBase(_ lhs: String, _ rhs: String) async -> String? {
        guard let result = try? await run(["merge-base", lhs, rhs]),
              result.exitCode == 0 else {
            return nil
        }
        let oid = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return oid.isEmpty ? nil : oid
    }

    func isAncestor(_ ancestor: String, _ descendant: String) async -> Bool {
        guard let result = try? await run(["merge-base", "--is-ancestor", ancestor, descendant]) else {
            return false
        }
        return result.exitCode == 0
    }

    func revListCount(from base: String, to tip: String) async -> Int? {
        guard let raw = try? await output(["rev-list", "--count", "\(base)..\(tip)"]) else {
            return nil
        }
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
