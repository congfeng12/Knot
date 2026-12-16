import Foundation
import GitKit

/// Result of a commit mutation.
///
/// `git commit` and the follow-up snapshot refresh are reported separately:
/// a commit that succeeded must still be pushable when a transient refresh
/// failure prevents the UI from reloading status/history.
public struct CommitOutcome: Sendable {
    public let committed: Bool
    public let oid: String?
    public let snapshot: RepoSnapshot?
    public let refreshError: String?

    public init(committed: Bool, oid: String?, snapshot: RepoSnapshot?, refreshError: String?) {
        self.committed = committed
        self.oid = oid
        self.snapshot = snapshot
        self.refreshError = refreshError
    }
}

/// A per-repository session actor.
///
/// Every git invocation for a repository flows through one `RepoSession`
/// instance. Reads may overlap; *write* operations are serialised by
/// `mutationGate` because actor reentrancy is otherwise not a mutex. Snapshots
/// are immutable value types, but their fields are read by concurrent git
/// calls, so a snapshot is best-effort coherent rather than a transactional
/// point-in-time view. Mutating operations return the refreshed snapshot so
/// callers normally need no follow-up round trip.
public actor RepoSession {
    public nonisolated let repository: GitRepository

    /// The most recent successfully loaded snapshot. `RepoSnapshot.empty` until
    /// the initial load / first refresh completes.
    public private(set) var snapshot: RepoSnapshot

    /// Number of commits kept in the History window. Grows one page at a time.
    private var commitLimit: Int

    /// Tags are loaded lazily in the sidebar. Only the newest ten are read at
    /// startup; `loadAllTags()` switches the session to the full list.
    private static let defaultTagLimit = 10

    private var tagLimit: Int? = RepoSession.defaultTagLimit

    /// History-only filter: the commit list (and its total) is scoped to the
    /// checked-out branch instead of every ref. Filtering happens inside git,
    /// so commits from other branches never occupy the page.
    private var historyCurrentBranchOnly: Bool

    /// Optional exact author-email filter for History. The display name is
    /// kept in the view model; Git's `--author` matching is done by the stable
    /// email identity so aliases with the same name do not get mixed.
    private var historyAuthorEmail: String?

    /// Optional literal, case-insensitive commit-message filter. Applied by Git
    /// via `--grep` so paging/total counts describe the same filtered history.
    private var historyMessageQuery: String?

    /// Serializes write operations. Actor reentrancy alone does not prevent a
    /// second stage/commit from starting while the first awaits git.
    private let mutationGate = AsyncGate()

    private func withMutation<T>(_ operation: () async throws -> T) async throws -> T {
        await mutationGate.acquire()
        do {
            let result = try await operation()
            await mutationGate.release()
            return result
        } catch {
            await mutationGate.release()
            throw error
        }
    }

    /// Creates a session and loads the initial snapshot.
    ///
    /// A repository without any commits yet (unborn HEAD) is valid: the session
    /// starts with an empty snapshot instead of failing.
    public init(
        repository: GitRepository,
        commitLimit: Int = HistoryPagination.defaultPageSize,
        historyCurrentBranchOnly: Bool = false,
        historyAuthorEmail: String? = nil,
        historyMessageQuery: String? = nil
    ) async throws {
        self.repository = repository
        self.snapshot = .empty
        self.commitLimit = HistoryPagination.normalized(commitLimit)
        self.historyCurrentBranchOnly = historyCurrentBranchOnly
        self.historyAuthorEmail = historyAuthorEmail
        let normalizedQuery = historyMessageQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.historyMessageQuery = (normalizedQuery?.isEmpty == false) ? normalizedQuery : nil

        // An unborn HEAD is valid: status/refs/stashes still load, only the
        // commit list is empty. Let `loadSnapshot` handle both cases.
        self.snapshot = try await RepoSession.loadSnapshot(
            repository: repository,
            commitLimit: self.commitLimit,
            tagLimit: RepoSession.defaultTagLimit,
            currentBranchOnly: historyCurrentBranchOnly,
            authorEmail: historyAuthorEmail,
            messageQuery: historyMessageQuery
        )
    }

    /// Lightweight refresh used for filesystem watch notifications: reads only
    /// `git status` so externally edited files show up in the Changes list
    /// immediately, even in repositories with thousands of refs. When HEAD or
    /// the upstream branch moved, this transparently falls back to a full
    /// refresh so history and decorations stay in sync.
    public func refreshStatus() async throws -> (snapshot: RepoSnapshot, refreshedFully: Bool) {
        try await withMutation {
            try await refreshStatusLocked()
        }
    }

    /// Status-only refresh that must be called while already holding
    /// `mutationGate` (e.g. from a file/index mutation). Avoids reloading
    /// history, refs and the commit graph on every stage/discard.
    private func refreshStatusLocked() async throws -> (snapshot: RepoSnapshot, refreshedFully: Bool) {
        try Task.checkCancellation()
        let status = try await repository.status()
        try Task.checkCancellation()
        let previous = snapshot.status.branch
        let current = status.branch
        let headChanged = current.oid != previous.oid
            || current.headline != previous.headline
            || current.upstream != previous.upstream
        if headChanged {
            let refreshed = try await refresh()
            return (refreshed, true)
        }
        var updated = snapshot
        updated.status = status
        updated.loadedAt = Date()
        snapshot = updated
        return (updated, false)
    }

    /// Reloads status, history, refs, remotes, stashes, operation state and the
    /// commit graph concurrently, then atomically publishes the new snapshot.
    ///
    /// Any failing git call is propagated — a partial snapshot is never stored.
    @discardableResult
    public func refresh() async throws -> RepoSnapshot {
        let refreshed = try await RepoSession.loadSnapshot(
            repository: repository,
            commitLimit: commitLimit,
            tagLimit: tagLimit,
            currentBranchOnly: historyCurrentBranchOnly,
            authorEmail: historyAuthorEmail,
            messageQuery: historyMessageQuery
        )
        snapshot = refreshed
        return refreshed
    }

    /// Resets the History window to `limit` commits, discarding pages loaded
    /// with “Load more”. Used when the preference page size changes.
    @discardableResult
    public func setCommitLimit(_ limit: Int) async throws -> RepoSnapshot {
        commitLimit = HistoryPagination.normalized(limit)
        return try await refresh()
    }

    /// Switches History between "every ref" and "only what HEAD reaches".
    /// Re-reads the first page so the window always starts from the filtered
    /// list rather than a partially filtered one.
    @discardableResult
    public func setHistoryCurrentBranchOnly(_ enabled: Bool) async throws -> RepoSnapshot {
        guard enabled != historyCurrentBranchOnly else { return snapshot }
        historyCurrentBranchOnly = enabled
        // Keep the same window size, but re-read it from the filtered history.
        commitLimit = HistoryPagination.normalized(commitLimit)
        return try await refresh()
    }

    /// Filters History by the exact author email. `nil` restores all authors.
    @discardableResult
    public func setHistoryAuthorFilter(_ email: String?) async throws -> RepoSnapshot {
        let normalized = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (normalized?.isEmpty == false) ? normalized : nil
        guard value != historyAuthorEmail else { return snapshot }
        historyAuthorEmail = value
        commitLimit = HistoryPagination.normalized(commitLimit)
        return try await refresh()
    }

    /// Filters History by a literal, case-insensitive commit-message query.
    /// `nil` or blank restores all commit messages.
    @discardableResult
    public func setHistoryMessageQuery(_ query: String?) async throws -> RepoSnapshot {
        let normalized = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (normalized?.isEmpty == false) ? normalized : nil
        guard value != historyMessageQuery else { return snapshot }
        historyMessageQuery = value
        commitLimit = HistoryPagination.normalized(commitLimit)
        return try await refresh()
    }

    /// Appends one page of older commits. `git log --skip` reads only the next
    /// page (plus one probe row to know whether another page exists), so “Load
    /// more” does not re-read the commits already on screen.
    @discardableResult
    public func loadMoreCommits(pageSize: Int) async throws -> RepoSnapshot {
        guard snapshot.hasMoreCommits else { return snapshot }

        let pageSize = HistoryPagination.normalized(pageSize)
        let offset = snapshot.commits.count
        let page = try await repository.log(
            limit: pageSize + 1,
            skip: offset,
            all: !historyCurrentBranchOnly,
            revision: historyCurrentBranchOnly ? "HEAD" : nil,
            authorEmail: historyAuthorEmail,
            messageQuery: historyMessageQuery,
            tagLimit: tagLimit,
            knownRefs: snapshot.refs
        )
        let nextCommits = Array(page.prefix(pageSize))
        var merged = snapshot.commits
        var seen = Set(merged.map(\.oid))
        for commit in nextCommits where seen.insert(commit.oid).inserted {
            merged.append(commit)
        }
        let limitReached = merged.count >= HistoryPagination.maxLoadedCommits
        if limitReached {
            merged = Array(merged.prefix(HistoryPagination.maxLoadedCommits))
        }

        var refreshed = snapshot
        refreshed.commits = merged
        refreshed.graph = CommitGraphLayout.layout(commits: merged)
        refreshed.hasMoreCommits = page.count > pageSize && !limitReached
        refreshed.historyLimitReached = limitReached
        if refreshed.hasMoreCommits {
            if refreshed.totalCommits == nil {
                refreshed.totalCommits = try? await repository.commitCount(
                    revision: historyCurrentBranchOnly ? "HEAD" : nil,
                    authorEmail: historyAuthorEmail,
                    messageQuery: historyMessageQuery
                )
            }
        } else if !limitReached {
            // The whole history is on screen now; the counter is exact.
            refreshed.totalCommits = merged.count
        }
        refreshed.loadedAt = Date()
        snapshot = refreshed
        commitLimit = HistoryPagination.normalized(merged.count)
        return refreshed
    }

    /// Loads every tag and merges them into the current snapshot without
    /// rebuilding the commit graph. The session remembers the choice, so a
    /// later refresh continues to load the full tag list.
    @discardableResult
    public func loadAllTags() async throws -> RepoSnapshot {
        // Reload the visible page after switching to the full tag list: simply
        // appending refs leaves already-loaded commits without their new tag
        // decorations, so a tag on screen would appear only after reopening.
        tagLimit = nil
        return try await refresh()
    }

    // MARK: - Mutations
    //
    // Each mutation runs its git command through GitKit and then reloads the
    // snapshot, returning the post-mutation state.

    public func stage(paths: [String]) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.stage(paths: paths)
            return try await refreshStatusLocked().snapshot
        }
    }

    public func unstage(paths: [String]) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.unstage(paths: paths)
            return try await refreshStatusLocked().snapshot
        }
    }

    public func discard(paths: [String]) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.discard(paths: paths)
            return try await refreshStatusLocked().snapshot
        }
    }

    public func stage(hunk: DiffHunk, in file: FileDiff) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.stage(hunk: hunk, in: file)
            return try await refreshStatusLocked().snapshot
        }
    }

    public func unstage(hunk: DiffHunk, in file: FileDiff) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.unstage(hunk: hunk, in: file)
            return try await refreshStatusLocked().snapshot
        }
    }

    public func discard(hunk: DiffHunk, in file: FileDiff) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.discard(hunk: hunk, in: file)
            return try await refreshStatusLocked().snapshot
        }
    }

    /// Creates the commit and reports the refresh result independently.
    /// A refresh failure does **not** turn a successful commit into a failed
    /// one; callers can still push and show a warning.
    public func commitOutcome(message: String, amend: Bool = false) async throws -> CommitOutcome {
        try await withMutation {
            try await repository.commit(message: message, amend: amend)
            let oid = try? await repository.output(["rev-parse", "--verify", "HEAD"])
            do {
                let refreshed = try await refresh()
                return CommitOutcome(
                    committed: true,
                    oid: oid,
                    snapshot: refreshed,
                    refreshError: nil
                )
            } catch {
                return CommitOutcome(
                    committed: true,
                    oid: oid,
                    snapshot: nil,
                    refreshError: error.localizedDescription
                )
            }
        }
    }

    /// Compatibility wrapper for callers that require the refreshed snapshot.
    /// Prefer `commitOutcome(message:amend:)` when a refresh failure must not
    /// hide a successful commit.
    public func commit(message: String, amend: Bool = false) async throws -> RepoSnapshot {
        let outcome = try await commitOutcome(message: message, amend: amend)
        guard let snapshot = outcome.snapshot else {
            throw GitError.io(outcome.refreshError ?? "提交已创建，但刷新仓库状态失败")
        }
        return snapshot
    }

    public func checkout(branch: String) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.switchTo(branch: branch)
            return try await refresh()
        }
    }

    public func checkoutRemoteBranch(localName: String, remoteRef: String) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.createTrackingBranch(localName: localName, remoteRef: remoteRef)
            return try await refresh()
        }
    }

    public func createBranch(
        name: String,
        startPoint: String? = nil,
        checkout: Bool = true
    ) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.createBranch(name, startPoint: startPoint, checkout: checkout)
            return try await refresh()
        }
    }

    public func deleteBranch(name: String, force: Bool = false) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.deleteBranch(name, force: force)
            return try await refresh()
        }
    }

    /// Deletes a remote-tracking branch on its remote. The UI wraps this in a
    /// typed-name confirmation; this layer keeps the destructive command in
    /// one place and reloads the refs afterwards.
    public func deleteRemoteBranch(remote: String, branch: String) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.deleteRemoteBranch(branch, remote: remote)
            return try await refresh()
        }
    }

    /// Merges `branch` into the checked-out branch without opening an editor.
    /// The snapshot is refreshed even when git stops on conflicts, so the UI
    /// can show the unmerged entries; the command still throws afterwards.
    public func merge(branch: String) async throws -> RepoSnapshot {
        try await withMutation {
            let arguments = ["merge", "--no-edit", branch]
            let result = try await repository.run(arguments)

            guard result.exitCode == 0 else {
                // A conflicted merge still changes the index and work tree, so try
                // to publish that state before reporting the git failure. A refresh
                // failure must never replace the real merge error.
                _ = try? await refresh()
                throw GitError.commandFailed(
                    arguments: arguments,
                    exitCode: result.exitCode,
                    message: result.stderrString
                )
            }

            do {
                return try await refresh()
            } catch {
                throw GitError.io("合并已完成，但刷新仓库状态失败：\(error.localizedDescription)")
            }
        }
    }

    /// Reads a branch's creation point and direct merge relationships without
    /// changing the repository. Uses the refs from the latest snapshot so the
    /// detail view matches the branch list the user just clicked.
    public func branchDetails(
        name: String,
        progress: (@Sendable (BranchDetailProgress) -> Void)? = nil
    ) async throws -> BranchDetails {
        return try await repository.branchDetails(
            forBranch: name,
            refs: snapshot.refs,
            progress: progress
        )
    }

    public func fetch(progress: (@Sendable (String) -> Void)? = nil) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.fetch(progress: progress)
            return try await refresh()
        }
    }

    public func pull(progress: (@Sendable (String) -> Void)? = nil) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.pull(progress: progress)
            return try await refresh()
        }
    }

    /// Pulls a specific sidebar branch without checking it out. The checked-out
    /// branch uses the regular merge-capable pull; other branches are fast-
    /// forwarded from origin because they have no working tree to merge.
    public func pull(
        branch: String,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> RepoSnapshot {
        if snapshot.status.branch.headline == branch {
            return try await pull(progress: progress)
        }
        return try await withMutation {
            try await repository.fastForward(branch: branch, progress: progress)
            return try await refresh()
        }
    }

    public func push(
        setUpstream: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.push(setUpstream: setUpstream, progress: progress)
            return try await refresh()
        }
    }

    public func push(
        branch: String,
        setUpstream: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.push(
                branch: branch,
                setUpstream: setUpstream,
                progress: progress
            )
            return try await refresh()
        }
    }

    public func stash(message: String? = nil) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.stash(message: message)
            return try await refresh()
        }
    }

    public func applyStash(index: Int, pop: Bool = false) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.applyStash(index: index, pop: pop)
            return try await refresh()
        }
    }

    public func dropStash(index: Int) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.dropStash(index: index)
            return try await refresh()
        }
    }

    public func reset(to oid: String, mode: ResetMode) async throws -> RepoSnapshot {
        try await withMutation {
            try await repository.reset(to: oid, mode: mode)
            return try await refresh()
        }
    }

    // MARK: - Loading

    /// Loads every slice of the snapshot concurrently and assembles it.
    private static func loadSnapshot(
        repository: GitRepository,
        commitLimit: Int,
        tagLimit: Int?,
        currentBranchOnly: Bool,
        authorEmail: String?,
        messageQuery: String?
    ) async throws -> RepoSnapshot {
        async let status = repository.status()
        async let refs = repository.refs(tagLimit: tagLimit)
        async let remotes = repository.remotes()
        async let stashes = repository.stashes()
        async let operation = repository.operationState()

        // Reuse one ref read for both the sidebar and commit decorations;
        // `git log` would otherwise spawn an identical `for-each-ref`.
        let loadedRefs = try await refs
        // One extra row tells the UI whether another page exists without a
        // second `rev-list --count` process.
        let loadedCommits = try await repository.log(
            limit: commitLimit + 1,
            all: !currentBranchOnly,
            revision: currentBranchOnly ? "HEAD" : nil,
            authorEmail: authorEmail,
            messageQuery: messageQuery,
            tagLimit: tagLimit,
            knownRefs: loadedRefs
        )
        let (loadedStatus, loadedRemotes, loadedStashes, loadedOperation) =
            try await (status, remotes, stashes, operation)

        let hasMoreCommits = loadedCommits.count > commitLimit
        let visibleCommits = hasMoreCommits
            ? Array(loadedCommits.prefix(commitLimit))
            : loadedCommits

        // The footer shows "loaded / total", so the size of the full history is
        // only needed while another page exists. A freshly initialized empty
        // repository simply reports what it loaded.
        let totalCommits: Int?
        if hasMoreCommits {
            totalCommits = try? await repository.commitCount(
                revision: currentBranchOnly ? "HEAD" : nil,
                authorEmail: authorEmail,
                messageQuery: messageQuery
            )
        } else {
            totalCommits = visibleCommits.count
        }

        let loadedTagCount: Int
        if let tagLimit,
           loadedRefs.filter({ $0.kind == .tag }).count >= tagLimit {
            loadedTagCount = try await repository.tagCount()
        } else {
            loadedTagCount = loadedRefs.filter { $0.kind == .tag }.count
        }

        return RepoSnapshot(
            status: loadedStatus,
            commits: visibleCommits,
            refs: loadedRefs,
            tagCount: loadedTagCount,
            remotes: loadedRemotes,
            stashes: loadedStashes,
            operation: loadedOperation,
            graph: CommitGraphLayout.layout(commits: visibleCommits),
            hasMoreCommits: hasMoreCommits,
            totalCommits: totalCommits,
            loadedAt: Date()
        )
    }
}
