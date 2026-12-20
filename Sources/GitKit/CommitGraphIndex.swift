import Foundation

/// Outcome of an optional graph-accelerated query. `.unavailable` tells the
/// caller to fall back to the existing Git implementation.
enum GraphQueryOutcome<Value: Sendable>: Sendable {
    case value(Value)
    case unavailable
}

struct CommitGraphMergeRecord: Sendable {
    let oid: String
    let parents: [String]
    let authorName: String
    let authorEmail: String
    let subject: String
}

/// Immutable commit DAG built from an explicit set of ref tips. It deliberately
/// contains topology (plus merge-commit metadata) only; branch names/ref
/// mappings are never cached here.
struct CommitGraph: Sendable {
    let oids: [String]
    let parents: [[Int]]
    let generations: [Int]
    let topologicalOrder: [Int]
    let index: [String: Int]
    let mergeMetadata: [Int: MergeMetadata]

    static let maxNodes = 200_000
    static let maxCandidates = 8

    struct MergeMetadata: Sendable {
        let authorName: String
        let authorEmail: String
        let subject: String
    }

    struct BestCandidates: Sendable {
        var values: [Int] = []
        var overflow = false
    }

    func index(of oid: String) -> Int? {
        index[oid]
    }

    func isAncestor(_ ancestor: Int, _ descendant: Int) -> Bool {
        if ancestor == descendant { return true }
        guard generations[ancestor] < generations[descendant] else { return false }
        var stack = [descendant]
        var visited = Set<Int>()
        while let node = stack.popLast() {
            guard visited.insert(node).inserted else { continue }
            for parent in parents[node] {
                if parent == ancestor { return true }
                if generations[parent] >= generations[ancestor],
                   !visited.contains(parent) {
                    stack.append(parent)
                }
            }
        }
        return false
    }

    func ancestors(of node: Int) -> Set<Int> {
        var result = Set<Int>()
        var stack = [node]
        while let current = stack.popLast() {
            guard result.insert(current).inserted else { continue }
            stack.append(contentsOf: parents[current])
        }
        return result
    }

    /// For every node, the maximal common ancestors with `target`. A tip with
    /// exactly one candidate has a unique merge-base; multiple candidates or a
    /// candidate overflow are reported as unavailable so the caller can fall
    /// back to `git merge-base` for exact semantics.
    func mergeBaseCandidates(for target: Int) -> [BestCandidates] {
        let targetAncestors = ancestors(of: target)
        var best = [BestCandidates](repeating: BestCandidates(), count: oids.count)
        for node in topologicalOrder {
            if targetAncestors.contains(node) {
                best[node] = BestCandidates(values: [node])
                continue
            }
            var values: [Int] = []
            var overflow = false
            for parent in parents[node] {
                let parentBest = best[parent]
                if parentBest.overflow {
                    overflow = true
                    break
                }
                for candidate in parentBest.values where !values.contains(candidate) {
                    values.append(candidate)
                }
            }
            if values.count > Self.maxCandidates {
                overflow = true
            }
            if !overflow, values.count > 1 {
                values = values.filter { candidate in
                    !values.contains { other in
                        other != candidate && isAncestor(candidate, other)
                    }
                }
                if values.count > Self.maxCandidates {
                    overflow = true
                }
            }
            best[node] = BestCandidates(values: values, overflow: overflow)
        }
        return best
    }

    func mergeBase(target: Int, tip: Int, candidates: [BestCandidates]) -> GraphQueryOutcome<String?> {
        let best = candidates[tip]
        if best.overflow || best.values.count > 1 {
            return .unavailable
        }
        guard let value = best.values.first else {
            return .value(nil)
        }
        return .value(oids[value])
    }

    /// Counts commits reachable from `tip` excluding every commit reachable
    /// from `base`, matching `git rev-list --count base..tip`.
    func reachableCount(base: Int, tip: Int) -> Int {
        let excluded = ancestors(of: base)
        var visited = Set<Int>()
        var stack = [tip]
        var count = 0
        while let node = stack.popLast() {
            guard !excluded.contains(node), visited.insert(node).inserted else { continue }
            count += 1
            stack.append(contentsOf: parents[node])
        }
        return count
    }

    /// Replicates `git log [base..]tip --first-parent --merges` using the
    /// in-memory first-parent chain. Merge subjects/authors are retained from
    /// graph construction; a missing merge node or complex range falls back.
    func mergeRecords(tip: Int, rangeBase: Int?) -> GraphQueryOutcome<[CommitGraphMergeRecord]> {
        if let rangeBase, !isAncestor(rangeBase, tip) {
            return .unavailable
        }
        var records: [CommitGraphMergeRecord] = []
        var node: Int? = tip
        while let current = node {
            if let rangeBase, isAncestor(current, rangeBase) {
                break
            }
            if parents[current].count > 1 {
                guard let meta = mergeMetadata[current] else {
                    return .unavailable
                }
                records.append(
                    CommitGraphMergeRecord(
                        oid: oids[current],
                        parents: parents[current].map { oids[$0] },
                        authorName: meta.authorName,
                        authorEmail: meta.authorEmail,
                        subject: meta.subject
                    )
                )
            }
            node = parents[current].first
        }
        return .value(records)
    }

    static func build(repository: GitRepository, tips: [String]) async -> CommitGraph? {
        let uniqueTips = Array(Set(tips.filter { !$0.isEmpty })).sorted()
        guard !uniqueTips.isEmpty else { return nil }
        if FileManager.default.fileExists(
            atPath: repository.gitDirectoryURL.appendingPathComponent("shallow").path
        ) {
            return nil
        }
        if let replace = try? await repository.run(["replace", "-l"]),
           replace.exitCode != 0
            || !replace.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }

        var arguments = [
            "log",
            "-n\(maxNodes + 1)",
            "--no-color",
            "--format=%H%x00%P%x00%an%x00%ae%x00%s",
        ]
        var options = GitRunOptions()
        if uniqueTips.count > GitRepository.stdinRootThreshold {
            arguments.append("--stdin")
            options.standardInput = Data((uniqueTips.joined(separator: "\n") + "\n").utf8)
        } else {
            arguments.append(contentsOf: uniqueTips)
        }
        guard let result = try? await repository.run(arguments, options: options),
              result.exitCode == 0 else {
            return nil
        }
        let lines = result.stdoutString.split(separator: "\n", omittingEmptySubsequences: true)
        guard !lines.isEmpty, lines.count <= maxNodes else { return nil }

        var oids: [String] = []
        var parentOIDs: [[String]] = []
        var mergeMetadata: [Int: MergeMetadata] = [:]
        oids.reserveCapacity(lines.count)
        parentOIDs.reserveCapacity(lines.count)
        var index: [String: Int] = [:]
        index.reserveCapacity(lines.count)
        for line in lines {
            let fields = line.split(separator: "\u{0}", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count >= 5,
                  !fields[0].isEmpty,
                  index[String(fields[0])] == nil else {
                return nil
            }
            let oid = String(fields[0])
            let parents = String(fields[1])
                .split(separator: " ", omittingEmptySubsequences: true)
                .map(String.init)
            if parents.count > 1 {
                mergeMetadata[oids.count] = MergeMetadata(
                    authorName: String(fields[2]),
                    authorEmail: String(fields[3]),
                    subject: String(fields[4])
                )
            }
            index[oid] = oids.count
            oids.append(oid)
            parentOIDs.append(parents)
        }

        var parents: [[Int]] = []
        parents.reserveCapacity(oids.count)
        var children = [[Int]](repeating: [], count: oids.count)
        var indegree = [Int](repeating: 0, count: oids.count)
        for (child, list) in parentOIDs.enumerated() {
            var resolved: [Int] = []
            resolved.reserveCapacity(list.count)
            for parentOID in list {
                guard let parent = index[parentOID] else { return nil }
                resolved.append(parent)
                children[parent].append(child)
                indegree[child] += 1
            }
            parents.append(resolved)
        }

        var queue: [Int] = []
        queue.reserveCapacity(oids.count)
        for node in 0..<oids.count where indegree[node] == 0 {
            queue.append(node)
        }
        var head = 0
        var order: [Int] = []
        order.reserveCapacity(oids.count)
        var generations = [Int](repeating: 0, count: oids.count)
        while head < queue.count {
            let node = queue[head]
            head += 1
            order.append(node)
            for child in children[node] {
                generations[child] = max(generations[child], generations[node] + 1)
                indegree[child] -= 1
                if indegree[child] == 0 { queue.append(child) }
            }
        }
        guard order.count == oids.count else { return nil }

        return CommitGraph(
            oids: oids,
            parents: parents,
            generations: generations,
            topologicalOrder: order,
            index: index,
            mergeMetadata: mergeMetadata
        )
    }
}

public extension GitRepository {
    /// Explicitly drop cached commit topology after refs/HEAD changes. The
    /// next BranchDetails call rebuilds lazily when it has enough branches.
    func invalidateGraphCache() async {
        await graphCache.invalidate()
        await detailCache.invalidateOrigins()
    }
}

/// Per-repository cache for the pure topology graph and the last target's
/// merge-base DP. It is intentionally invalidated by the session on ref
/// changes; missing commits always fall back to Git.
actor CommitGraphCache {
    private var graph: CommitGraph?
    private var attempted = false
    private var cachedTarget: Int?
    private var cachedBest: [CommitGraph.BestCandidates]?
    private var mergeRecordCache: [String: [CommitGraphMergeRecord]] = [:]

    func invalidate() {
        graph = nil
        attempted = false
        cachedTarget = nil
        cachedBest = nil
        mergeRecordCache.removeAll()
    }

    /// Builds a graph only for callers that have enough branches to amortize it.
    func prepare(repository: GitRepository) async {
        guard !attempted else { return }
        attempted = true
        let tips = await Self.branchTips(repository: repository)
        if Task.isCancelled {
            attempted = false
            return
        }
        guard !tips.isEmpty else { return }
        let built = await CommitGraph.build(repository: repository, tips: tips)
        if let built {
            graph = built
        } else {
            // 构建失败或被取消时允许后续重试，避免永久退化为逐分支 git 查询。
            attempted = false
        }
    }

    func mergeBase(
        repository: GitRepository,
        lhs: String,
        rhs: String
    ) async -> GraphQueryOutcome<String?> {
        guard let graph,
              let target = graph.index(of: lhs),
              let tip = graph.index(of: rhs) else {
            return .unavailable
        }
        let candidates: [CommitGraph.BestCandidates]
        if cachedTarget == target, let cachedBest {
            candidates = cachedBest
        } else {
            let computed = graph.mergeBaseCandidates(for: target)
            cachedTarget = target
            cachedBest = computed
            candidates = computed
        }
        return graph.mergeBase(target: target, tip: tip, candidates: candidates)
    }

    func isAncestor(
        repository: GitRepository,
        ancestor: String,
        descendant: String
    ) async -> GraphQueryOutcome<Bool> {
        guard let graph,
              let a = graph.index(of: ancestor),
              let b = graph.index(of: descendant) else {
            return .unavailable
        }
        return .value(graph.isAncestor(a, b))
    }

    func revListCount(
        repository: GitRepository,
        base: String,
        tip: String
    ) async -> GraphQueryOutcome<Int> {
        guard let graph,
              let baseIndex = graph.index(of: base),
              let tipIndex = graph.index(of: tip) else {
            return .unavailable
        }
        return .value(graph.reachableCount(base: baseIndex, tip: tipIndex))
    }

    /// Branch names containing `commit` using the current local branch tips
    /// mapped onto the pure topology graph. The branch-name mapping is fetched
    /// fresh and never stored inside the topology cache.
    func branchesContaining(
        repository: GitRepository,
        commit: String
    ) async -> GraphQueryOutcome<[String]> {
        let branches = await Self.localBranchTips(repository: repository)
        guard branches.count >= 8 else { return .unavailable }
        if graph == nil, !attempted {
            await prepare(repository: repository)
        }
        guard let graph,
              let target = graph.index(of: commit) else {
            return .unavailable
        }
        var tipIndices: [(String, Int)] = []
        tipIndices.reserveCapacity(branches.count)
        for branch in branches {
            guard let tip = graph.index(of: branch.oid) else {
                // A new/moved branch tip is not in this topology snapshot.
                return .unavailable
            }
            tipIndices.append((branch.name, tip))
        }
        let result = tipIndices
            .filter { graph.isAncestor(target, $0.1) }
            .map(\.0)
            .sorted()
        return .value(result)
    }

    private static func localBranchTips(
        repository: GitRepository
    ) async -> [(name: String, oid: String)] {
        guard let refs = try? await repository.run([
            "for-each-ref",
            "--format=%(refname:short)%00%(objectname)%00%(objecttype)%00%(*objectname)",
            "refs/heads",
        ]), refs.exitCode == 0 else {
            return []
        }
        var result: [(String, String)] = []
        for raw in refs.stdoutString.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = raw.split(separator: "\u{0}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 4, !fields[0].isEmpty else { continue }
            let oid = !fields[3].isEmpty ? fields[3] : fields[1]
            guard !oid.isEmpty else { continue }
            result.append((fields[0], oid))
        }
        return result
    }

    func mergeRecords(
        repository: GitRepository,
        tip: String,
        rangeBase: String?
    ) async -> GraphQueryOutcome<[CommitGraphMergeRecord]> {
        guard let graph,
              let tipIndex = graph.index(of: tip) else {
            return .unavailable
        }
        let baseIndex: Int?
        if let rangeBase {
            guard let resolved = graph.index(of: rangeBase) else { return .unavailable }
            baseIndex = resolved
        } else {
            baseIndex = nil
        }
        let key = "\(tipIndex)|\(baseIndex.map(String.init) ?? "-")"
        if let cached = mergeRecordCache[key] {
            return .value(cached)
        }
        switch graph.mergeRecords(tip: tipIndex, rangeBase: baseIndex) {
        case .value(let records):
            if mergeRecordCache.count >= 256 {
                mergeRecordCache.removeAll(keepingCapacity: true)
            }
            mergeRecordCache[key] = records
            return .value(records)
        case .unavailable:
            return .unavailable
        }
    }

    private static func branchTips(repository: GitRepository) async -> [String] {
        var tips: [String] = []
        if let refs = try? await repository.run([
            "for-each-ref",
            "--format=%(objectname)%00%(objecttype)%00%(*objectname)",
            "refs/heads",
            "refs/remotes",
        ]), refs.exitCode == 0 {
            for raw in refs.stdoutString.split(separator: "\n", omittingEmptySubsequences: true) {
                let fields = raw.split(separator: "\u{0}", omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 2 else { continue }
                let peeled = fields.count > 2 ? fields[2] : ""
                let oid = !peeled.isEmpty ? peeled : fields[0]
                if !oid.isEmpty { tips.append(oid) }
            }
        }
        if let head = try? await repository.run(["rev-parse", "--verify", "HEAD"]),
           head.exitCode == 0 {
            let oid = head.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !oid.isEmpty { tips.append(oid) }
        }
        return tips
    }
}
