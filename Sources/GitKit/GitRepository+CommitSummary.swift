import Foundation

public extension GitRepository {
    /// Runs a display/statistics git command with a bounded output buffer.
    func boundedOutput(
        _ arguments: [String],
        maxBytes: Int = 8 * 1024 * 1024
    ) async throws -> (text: String, truncated: Bool) {
        let result = try await run(
            arguments,
            options: GitRunOptions(maxOutputBytes: maxBytes, outputLimitPolicy: .truncate)
        )
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        return (result.stdoutString, result.truncated)
    }

    /// Local branches whose history contains the commit. A commit can belong to
    /// more than one branch, so the detail sheet shows every match.
    func branchesContaining(commit oid: String) async throws -> [String] {
        guard Self.isCommitOID(oid) else { return [] }
        switch await graphCache.branchesContaining(repository: self, commit: oid) {
        case .value(let branches):
            return branches
        case .unavailable:
            break
        }
        let raw = try await output([
            "branch", "--contains", oid, "--format=%(refname:short)"
        ])

        var seen = Set<String>()
        return raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The single local branch where `oid` was most likely committed.
    ///
    /// `git branch --contains` answers "which branches contain this commit",
    /// which grows to include every merged/release branch. Commit detail needs
    /// the branch the commit was authored on instead: a branch reflog that
    /// records `oid` directly wins; otherwise the closest containing branch is
    /// used as a stable fallback.
    func commitOriginBranch(commit oid: String) async throws -> String? {
        guard Self.isCommitOID(oid) else { return nil }
        switch await detailCache.cachedOrigin(oid: oid) {
        case .hit(let cached):
            return cached
        case .miss:
            break
        }
        let containing = try await branchesContaining(commit: oid)
        let result: String?
        if containing.isEmpty {
            result = nil
        } else if containing.count == 1 {
            result = containing[0]
        } else if let recorded = await reflogOriginBranch(commit: oid, containing: containing) {
            result = recorded
        } else {
            result = await closestContainingBranch(commit: oid, branches: containing)
        }
        await detailCache.storeOrigin(branch: result, oid: oid)
        return result
    }

    /// Finds a containing local branch whose reflog shows this exact commit as
    /// the branch tip it moved to. A commit recorded with `commit:` (or amend /
    /// cherry-pick / revert) is preferred over a fast-forward/pull update.
    private func reflogOriginBranch(commit oid: String, containing: [String]) async -> String? {
        guard let output = try? await boundedOutput([
            "reflog", "show", "--all",
            "--format=%H%x09%gD%x09%gs"
        ], maxBytes: 8 * 1024 * 1024) else {
            return nil
        }
        let containingSet = Set(containing)
        var best: (branch: String, rank: Int)?
        for rawLine in output.text.split(separator: "\n", omittingEmptySubsequences: false) {
            let fields = rawLine.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3,
                  String(fields[0]) == oid,
                  let branch = Self.localBranchName(fromReflogSelector: String(fields[1])),
                  containingSet.contains(branch) else { continue }
            let rank = Self.reflogRank(String(fields[2]))
            if let current = best {
                if rank < current.rank
                    || (rank == current.rank && Self.preferBranch(branch, over: current.branch)) {
                    best = (branch, rank)
                }
            } else {
                best = (branch, rank)
            }
        }
        return best?.branch
    }

    private static func localBranchName(fromReflogSelector selector: String) -> String? {
        let prefix = "refs/heads/"
        guard selector.hasPrefix(prefix),
              let marker = selector.range(of: "@{", options: .backwards) else {
            return nil
        }
        let name = String(selector[selector.index(selector.startIndex, offsetBy: prefix.count)..<marker.lowerBound])
        return name.isEmpty ? nil : name
    }

    /// When two branches only record a fast-forward/pull update at the same
    /// priority, prefer the mainline branch (for example a commit pulled into
    /// master and then fast-forwarded into a bug branch belongs to master).
    private static func preferBranch(_ lhs: String, over rhs: String) -> Bool {
        let mainline: Set<String> = ["main", "master", "trunk", "develop", "development"]
        let lhsMain = mainline.contains(lhs.lowercased())
        let rhsMain = mainline.contains(rhs.lowercased())
        if lhsMain != rhsMain { return lhsMain }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private static func reflogRank(_ message: String) -> Int {
        let lower = message.lowercased()
        if lower.hasPrefix("commit:")
            || lower.hasPrefix("commit (initial):")
            || lower.hasPrefix("commit (amend):") {
            return 0
        }
        if lower.hasPrefix("rebase")
            || lower.hasPrefix("cherry-pick:")
            || lower.hasPrefix("revert:") {
            return 1
        }
        if lower.hasPrefix("merge ") || lower.hasPrefix("merge:")
            || lower.hasPrefix("pull ") || lower.hasPrefix("pull:") {
            return 2
        }
        if lower.hasPrefix("branch: created from") { return 4 }
        return 3
    }

    private func closestContainingBranch(commit oid: String, branches: [String]) async -> String? {
        var best: (name: String, distance: Int)?
        let batchSize = 8
        var start = 0
        while start < branches.count, !Task.isCancelled {
            let end = min(start + batchSize, branches.count)
            let batch = Array(branches[start..<end])
            let results = await withTaskGroup(of: (String, Int)?.self) { group in
                for branch in batch {
                    group.addTask { [self] in
                        if Task.isCancelled { return nil }
                        guard let raw = try? await output(["rev-list", "--count", "\(oid)..\(branch)"]),
                              let distance = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                            return nil
                        }
                        return (branch, distance)
                    }
                }
                var collected: [(String, Int)] = []
                for await item in group {
                    if let item { collected.append(item) }
                }
                return collected
            }
            for (branch, distance) in results {
                if let current = best {
                    if distance < current.distance
                        || (distance == current.distance
                            && branch.localizedStandardCompare(current.name) == .orderedAscending) {
                        best = (branch, distance)
                    }
                } else {
                    best = (branch, distance)
                }
            }
            start = end
        }
        return best?.name ?? branches.first
    }

    /// File-level statistics for one commit. `--first-parent` makes merges
    /// report the changes brought in from the merged branch, while `--root`
    /// keeps the initial commit from looking empty.
    func commitStatistics(oid: String) async throws -> CommitStatistics {
        guard Self.isCommitOID(oid) else {
            throw GitError.invalidOutput(command: "show", detail: "提交 ID 无效")
        }
        if let cached = await detailCache.cachedStatistics(oid: oid) {
            return cached
        }
        let diffTask = Task<CommitDiffFetchResult, Never> { [self] in
            do {
                let output = try await boundedOutput([
                    "show",
                    "--format=",
                    "--no-color",
                    "--no-ext-diff",
                    "--unified=0",
                    "--find-renames",
                    "--first-parent",
                    "--root",
                    oid,
                ])
                return .success(output.text, output.truncated)
            } catch is CancellationError {
                return .cancelled
            } catch let error as GitError {
                if case .cancelled = error { return .cancelled }
                return .failed
            } catch {
                return .failed
            }
        }
        let raw: String
        let nameStatusTruncated: Bool
        do {
            let rawOutput = try await withTaskCancellationHandler {
                try await boundedOutput([
                    "show",
                    "--format=",
                    "--name-status",
                    "-z",
                    "--find-renames",
                    "--first-parent",
                    "--root",
                    oid,
                ])
            } onCancel: {
                diffTask.cancel()
            }
            raw = rawOutput.text
            nameStatusTruncated = rawOutput.truncated
        } catch {
            diffTask.cancel()
            throw error
        }
        let details = NameStatusDetails.parse(raw)
        let counts = details.counts
        let lineStats: LineChangeStatistics
        let diffOutcome = await withTaskCancellationHandler {
            await diffTask.value
        } onCancel: {
            diffTask.cancel()
        }
        switch diffOutcome {
        case .success(let diff, let truncated):
            lineStats = LineChangeStatisticsParser.parse(diff: diff).markingTruncated(truncated)
        case .cancelled:
            throw CancellationError()
        case .failed:
            lineStats = .unavailable
        }
        try Task.checkCancellation()
        let statistics = CommitStatistics(
            addedFiles: counts.added,
            deletedFiles: counts.deleted,
            modifiedFiles: counts.modified,
            addedFilePaths: details.added,
            deletedFilePaths: details.deleted,
            modifiedFilePaths: details.modified,
            addedLines: lineStats.addedLines,
            modifiedLines: lineStats.modifiedLines,
            deletedLines: lineStats.deletedLines,
            linesAvailable: lineStats.isAvailable,
            linesTruncated: lineStats.isTruncated || nameStatusTruncated
        )
        await detailCache.storeStatistics(statistics, oid: oid)
        return statistics
    }

    private static func isCommitOID(_ value: String) -> Bool {
        (7...64).contains(value.count) && value.allSatisfy(\.isHexDigit)
    }
}

private enum CommitDiffFetchResult: Sendable {
    case success(String, Bool)
    case cancelled
    case failed
}
