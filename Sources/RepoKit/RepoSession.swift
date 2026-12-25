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

fileprivate struct HistoryFilter: Equatable, Sendable {
    let currentBranchOnly: Bool
    let authorEmail: String?
    let messageQuery: String?
    let tagLimit: Int?
}

fileprivate struct HistoryAnchor: Equatable, Sendable {
    let revision: UInt64
    let filter: HistoryFilter
    let roots: [String]
    let offset: Int
    let lastCommitOID: String?
}

fileprivate struct MetadataLoad: Sendable {
    let status: StatusSnapshot
    let refs: [RefInfo]
    let remotes: [RemoteInfo]
    let stashes: [StashEntry]
    let operation: OperationState
    let tagCount: Int
    let scope: HistoryRevisionScope
}

fileprivate struct LoadedSnapshot: Sendable {
    let snapshot: RepoSnapshot
    let graphState: CommitGraphLayout.State
    let scope: HistoryRevisionScope
}

fileprivate struct SavedSessionState {
    let snapshot: RepoSnapshot
    let pageSize: Int
    let tagLimit: Int?
    let historyCurrentBranchOnly: Bool
    let historyAuthorEmail: String?
    let historyMessageQuery: String?
    let snapshotRevision: UInt64
    let historyRevision: UInt64
    let historyDataRevision: UInt64
    let statusRevision: UInt64
    let refsRevision: UInt64
    let historyAnchor: HistoryAnchor?
    let graphState: CommitGraphLayout.State?
    let observedRefsFingerprint: String
}

fileprivate enum SyncSuccessRefresh {
    case full
    case metadata
}

/// Result of a current-branch Pull attempt, including the dirty-worktree
/// handshake and the autostash-restore-conflict signal.
public struct PullOutcome: Sendable {
    public let snapshot: RepoSnapshot
    public let needsConfirmation: Bool
    public let dirtyPaths: [String]
    public let autostashConflict: Bool

    public init(
        snapshot: RepoSnapshot,
        needsConfirmation: Bool = false,
        dirtyPaths: [String] = [],
        autostashConflict: Bool = false
    ) {
        self.snapshot = snapshot
        self.needsConfirmation = needsConfirmation
        self.dirtyPaths = dirtyPaths
        self.autostashConflict = autostashConflict
    }
}

/// A per-repository session actor.
///
/// Every git invocation for a repository flows through one `RepoSession`
/// instance. Reads may overlap; *write* operations and snapshot publication are
/// serialised by `mutationGate` because actor reentrancy is otherwise not a
/// mutex. Snapshots are immutable value types, but their fields are read by
/// concurrent git calls, so a snapshot is best-effort coherent rather than a
/// transactional point-in-time view.
public actor RepoSession {
    public nonisolated let repository: GitRepository

    /// The most recent successfully loaded snapshot. `RepoSnapshot.empty` until
    /// the initial load / first refresh completes.
    private var pendingCancellationRefresh: Task<Void, Never>?

    public private(set) var snapshot: RepoSnapshot

    /// Preferred History page size. Loading more pages grows only the visible
    /// window, never this preference.
    private var pageSize: Int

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

    /// Serializes writes and snapshot publication. Actor reentrancy alone does
    /// not prevent a second stage/commit from starting while the first awaits.
    private let mutationGate = AsyncGate()

    private var snapshotRevision: UInt64 = 0
    private var historyRevision: UInt64 = 0
    private var historyDataRevision: UInt64 = 0
    private var statusRevision: UInt64 = 0
    private var refsRevision: UInt64 = 0
    private var historyAnchor: HistoryAnchor?
    private var graphState: CommitGraphLayout.State?
    private var observedRefsFingerprint: String = ""
    private var isLoadingMore = false
    private var summaryCache: [String: (summary: RepositorySummary, access: UInt64)] = [:]
    private var summaryAccessCounter: UInt64 = 0
    private struct BranchDetailsCacheEntry {
        let details: BranchDetails
        let access: UInt64
        let expiresAt: Date
    }
    private var branchDetailsCache: [String: BranchDetailsCacheEntry] = [:]
    private var branchDetailsAccess: UInt64 = 0
    private let undoStore: UndoStore
    private var undoStack: [UndoEntry] = []
    private static let maxUndoEntries = 20
    private static let maxHardResetBundleBytes = 512 * 1024 * 1024

    private var activeHistoryFilter: HistoryFilter {
        HistoryFilter(
            currentBranchOnly: historyCurrentBranchOnly,
            authorEmail: historyAuthorEmail,
            messageQuery: historyMessageQuery,
            tagLimit: tagLimit
        )
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let gitError = error as? GitError, case .cancelled = gitError { return true }
        return false
    }

    private func statusChanged(_ old: StatusSnapshot, _ new: StatusSnapshot) -> Bool {
        old.branch != new.branch
            || old.entries != new.entries
            || old.stashCount != new.stashCount
    }

    private func refsChanged(
        previous: RepoSnapshot,
        refs: [RefInfo],
        tagCount: Int,
        headline: String?
    ) -> Bool {
        previous.refs != refs
            || previous.tagCount != tagCount
            || previous.status.branch.headline != headline
    }

    private func withMutation<T>(_ operation: () async throws -> T) async throws -> T {
        try await mutationGate.acquire()
        do {
            try Task.checkCancellation()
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
        historyMessageQuery: String? = nil,
        undoStore: UndoStore? = nil
    ) async throws {
        self.repository = repository
        self.undoStore = undoStore ?? UndoStore()
        self.snapshot = .empty
        self.pageSize = HistoryPagination.normalized(commitLimit)
        self.historyCurrentBranchOnly = historyCurrentBranchOnly
        self.historyAuthorEmail = historyAuthorEmail
        let normalizedQuery = historyMessageQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialQuery = (normalizedQuery?.isEmpty == false) ? normalizedQuery : nil
        self.historyMessageQuery = initialQuery

        let filter = HistoryFilter(
            currentBranchOnly: historyCurrentBranchOnly,
            authorEmail: historyAuthorEmail,
            messageQuery: initialQuery,
            tagLimit: RepoSession.defaultTagLimit
        )
        let metadata = try await RepoSession.loadMetadata(
            repository: repository,
            tagLimit: RepoSession.defaultTagLimit,
            filter: filter
        )
        let loaded = try await RepoSession.loadFullSnapshot(
            repository: repository,
            pageSize: self.pageSize,
            filter: filter,
            metadata: metadata
        )
        self.historyRevision = 1
        self.historyDataRevision = 1
        self.statusRevision = 1
        self.refsRevision = 1
        self.snapshotRevision = 1
        self.observedRefsFingerprint = loaded.scope.fingerprint
        self.graphState = loaded.graphState
        var initial = loaded.snapshot
        initial.snapshotRevision = 1
        initial.statusRevision = 1
        initial.refsRevision = 1
        initial.historyDataRevision = 1
        self.snapshot = initial
        self.historyAnchor = HistoryAnchor(
            revision: 1,
            filter: filter,
            roots: loaded.scope.roots,
            offset: initial.commits.count,
            lastCommitOID: initial.commits.last?.oid
        )
    }

    /// Creates a session without reading Git yet, so restored project tabs can
    /// be published together before each repository loads in the background.
    /// Call `refresh()` to fill the snapshot.
    public init(
        unloadedRepository repository: GitRepository,
        commitLimit: Int = HistoryPagination.defaultPageSize,
        historyCurrentBranchOnly: Bool = false
    ) {
        self.repository = repository
        self.snapshot = .empty
        self.pageSize = HistoryPagination.normalized(commitLimit)
        self.historyCurrentBranchOnly = historyCurrentBranchOnly
        self.undoStore = UndoStore()
    }

    /// Public read-only snapshot accessor for callers adopting post-failure state.
    public func currentSnapshot() -> RepoSnapshot {
        snapshot
    }

    /// Lightweight refresh used for filesystem watch notifications: reads only
    /// `git status` so externally edited files show up in the Changes list
    /// immediately. When HEAD or the upstream branch moved, this transparently
    /// falls back to a full refresh so history and decorations stay in sync.
    public func refreshStatus() async throws -> (snapshot: RepoSnapshot, refreshedFully: Bool) {
        try await withMutation {
            try await refreshStatusLocked()
        }
    }

    /// Status-only refresh that must be called while already holding
    /// `mutationGate`.
    private func refreshStatusLocked() async throws -> (snapshot: RepoSnapshot, refreshedFully: Bool) {
        try Task.checkCancellation()
        let status = try await self.repository.status()
        try Task.checkCancellation()
        let previous = snapshot.status.branch
        let current = status.branch
        let headChanged = current.oid != previous.oid
            || current.headline != previous.headline
            || current.upstream != previous.upstream
        if headChanged {
            let refreshed = try await refreshLocked()
            return (refreshed, true)
        }
        if self.statusChanged(snapshot.status, status) {
            statusRevision &+= 1
        }
        var updated = snapshot
        updated.status = status
        updated.loadedAt = Date()
        snapshotRevision &+= 1
        updated.snapshotRevision = snapshotRevision
        updated.statusRevision = statusRevision
        updated.refsRevision = refsRevision
        updated.historyDataRevision = historyDataRevision
        snapshot = updated
        return (updated, false)
    }

    /// Reloads status, history, refs, remotes, stashes, operation state and the
    /// commit graph concurrently, then atomically publishes the new snapshot.
    @discardableResult
    public func refresh() async throws -> RepoSnapshot {
        try await withMutation {
            try await refreshLocked()
        }
    }

    /// Reloads metadata only (status/refs/stashes/operation). Any HEAD or ref
    /// change reloads History from the first page so new commits (including
    /// commits on other branches or fetched remote refs) never stay hidden
    /// behind a previously expanded multi-page window. Pure worktree/stash/op
    /// changes preserve the loaded History window. Must be called while holding
    /// `mutationGate`.
    private func refreshMetadataLocked() async throws -> RepoSnapshot {
        try Task.checkCancellation()
        let filter = activeHistoryFilter
        let metadata = try await RepoSession.loadMetadata(
            repository: repository,
            tagLimit: tagLimit,
            filter: filter
        )
        try Task.checkCancellation()
        let previous = snapshot
        let headChanged = metadata.status.branch.oid != previous.status.branch.oid
            || metadata.status.branch.headline != previous.status.branch.headline
            || metadata.status.branch.upstream != previous.status.branch.upstream
        let refsChanged = metadata.scope.fingerprint != observedRefsFingerprint
        if headChanged || refsChanged {
            await repository.invalidateGraphCache()
            let loaded = try await RepoSession.loadFullSnapshot(
                repository: repository,
                pageSize: pageSize,
                filter: filter,
                metadata: metadata
            )
            return publishFullLocked(loaded)
        }

        let statusDidChange = self.statusChanged(previous.status, metadata.status)
            || previous.operation != metadata.operation
        let refsDidChange = self.refsChanged(
            previous: previous,
            refs: metadata.refs,
            tagCount: metadata.tagCount,
            headline: metadata.status.branch.headline
        )
        if statusDidChange {
            statusRevision &+= 1
        }
        if refsDidChange {
            refsRevision &+= 1
        }
        var updated = previous
        updated.status = metadata.status
        updated.refs = metadata.refs
        updated.remotes = metadata.remotes
        updated.stashes = metadata.stashes
        updated.operation = metadata.operation
        updated.tagCount = metadata.tagCount
        updated.loadedAt = Date()
        snapshotRevision &+= 1
        updated.snapshotRevision = snapshotRevision
        updated.statusRevision = statusRevision
        updated.refsRevision = refsRevision
        updated.historyDataRevision = historyDataRevision
        snapshot = updated
        return updated
    }

    /// Public metadata refresh (used by watchers/periodic refresh paths).
    public func refreshMetadata() async throws -> RepoSnapshot {
        try await withMutation {
            try await refreshMetadataLocked()
        }
    }

    /// Full refresh reloading the first page in the active filter. Must be
    /// called while holding `mutationGate`.
    private func refreshLocked() async throws -> RepoSnapshot {
        try Task.checkCancellation()
        let filter = activeHistoryFilter
        let loaded = try await RepoSession.loadFullSnapshot(
            repository: repository,
            pageSize: pageSize,
            filter: filter,
            metadata: nil
        )
        return publishFullLocked(loaded)
    }

    private func publishFullLocked(_ loaded: LoadedSnapshot) -> RepoSnapshot {
        let previous = snapshot
        historyRevision &+= 1
        historyDataRevision &+= 1
        snapshotRevision &+= 1
        var updated = loaded.snapshot
        if self.statusChanged(previous.status, updated.status)
            || previous.operation != updated.operation {
            statusRevision &+= 1
        }
        if self.refsChanged(
            previous: previous,
            refs: updated.refs,
            tagCount: updated.tagCount,
            headline: updated.status.branch.headline
        ) {
            refsRevision &+= 1
        }
        updated.snapshotRevision = snapshotRevision
        updated.statusRevision = statusRevision
        updated.refsRevision = refsRevision
        updated.historyDataRevision = historyDataRevision
        snapshot = updated
        graphState = loaded.graphState
        observedRefsFingerprint = loaded.scope.fingerprint
        historyAnchor = HistoryAnchor(
            revision: historyRevision,
            filter: activeHistoryFilter,
            roots: loaded.scope.roots,
            offset: updated.commits.count,
            lastCommitOID: updated.commits.last?.oid
        )
        return updated
    }

    private func captureState() -> SavedSessionState {
        SavedSessionState(
            snapshot: snapshot,
            pageSize: pageSize,
            tagLimit: tagLimit,
            historyCurrentBranchOnly: historyCurrentBranchOnly,
            historyAuthorEmail: historyAuthorEmail,
            historyMessageQuery: historyMessageQuery,
            snapshotRevision: snapshotRevision,
            historyRevision: historyRevision,
            historyDataRevision: historyDataRevision,
            statusRevision: statusRevision,
            refsRevision: refsRevision,
            historyAnchor: historyAnchor,
            graphState: graphState,
            observedRefsFingerprint: observedRefsFingerprint
        )
    }

    private func restoreState(_ saved: SavedSessionState) {
        snapshot = saved.snapshot
        pageSize = saved.pageSize
        tagLimit = saved.tagLimit
        historyCurrentBranchOnly = saved.historyCurrentBranchOnly
        historyAuthorEmail = saved.historyAuthorEmail
        historyMessageQuery = saved.historyMessageQuery
        snapshotRevision = saved.snapshotRevision
        historyRevision = saved.historyRevision
        historyDataRevision = saved.historyDataRevision
        statusRevision = saved.statusRevision
        refsRevision = saved.refsRevision
        historyAnchor = saved.historyAnchor
        graphState = saved.graphState
        observedRefsFingerprint = saved.observedRefsFingerprint
    }

    /// Resets the History window to `limit` commits, discarding pages loaded
    /// with “Load more”. Used when the preference page size changes.
    @discardableResult
    public func setCommitLimit(_ limit: Int) async throws -> RepoSnapshot {
        try await withMutation {
            let saved = captureState()
            pageSize = HistoryPagination.normalized(limit)
            do {
                return try await refreshLocked()
            } catch {
                restoreState(saved)
                throw error
            }
        }
    }

    /// Switches History between "every ref" and "only what HEAD reaches".
    /// Re-reads the first page so the window always starts from the filtered
    /// list rather than a partially filtered one.
    @discardableResult
    public func setHistoryCurrentBranchOnly(_ enabled: Bool) async throws -> RepoSnapshot {
        try await withMutation {
            guard enabled != historyCurrentBranchOnly else { return snapshot }
            let saved = captureState()
            historyCurrentBranchOnly = enabled
            do {
                return try await refreshLocked()
            } catch {
                restoreState(saved)
                throw error
            }
        }
    }

    /// Filters History by the exact author email. `nil` restores all authors.
    @discardableResult
    public func setHistoryAuthorFilter(_ email: String?) async throws -> RepoSnapshot {
        let normalized = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (normalized?.isEmpty == false) ? normalized : nil
        return try await withMutation {
            guard value != historyAuthorEmail else { return snapshot }
            let saved = captureState()
            historyAuthorEmail = value
            do {
                return try await refreshLocked()
            } catch {
                restoreState(saved)
                throw error
            }
        }
    }

    /// Filters History by a literal, case-insensitive commit-message query.
    /// `nil` or blank restores all commit messages.
    @discardableResult
    public func setHistoryMessageQuery(_ query: String?) async throws -> RepoSnapshot {
        let normalized = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (normalized?.isEmpty == false) ? normalized : nil
        return try await withMutation {
            guard value != historyMessageQuery else { return snapshot }
            let saved = captureState()
            historyMessageQuery = value
            do {
                return try await refreshLocked()
            } catch {
                restoreState(saved)
                throw error
            }
        }
    }

    /// Appends one page of older commits using the pinned revision roots from
    /// the current History window. Reading happens outside the write gate;
    /// applying the page acquires `mutationGate` and validates the anchor so a
    /// stale page can never corrupt the visible window.
    @discardableResult
    public func loadMoreCommits(pageSize requestedPageSize: Int) async throws -> RepoSnapshot {
        guard !isLoadingMore, snapshot.hasMoreCommits, let anchor = historyAnchor else {
            return snapshot
        }
        let pageSize = HistoryPagination.normalized(requestedPageSize)
        let offset = snapshot.commits.count
        let filter = activeHistoryFilter
        let knownRefs = snapshot.refs
        let roots = anchor.roots
        isLoadingMore = true
        defer { isLoadingMore = false }

        let countTask: Task<Int?, Never>?
        if snapshot.totalCommits == nil {
            countTask = Task {
                do {
                    return try await self.repository.commitCount(
                        revisionRoots: roots.isEmpty ? nil : roots,
                        authorEmail: filter.authorEmail,
                        messageQuery: filter.messageQuery
                    )
                } catch {
                    return nil
                }
            }
        } else {
            countTask = nil
        }
        defer { countTask?.cancel() }
        let page: [Commit]
        do {
            page = try await self.repository.log(
                limit: pageSize + 1,
                skip: offset,
                all: !filter.currentBranchOnly,
                revisionRoots: roots.isEmpty ? nil : roots,
                authorEmail: filter.authorEmail,
                messageQuery: filter.messageQuery,
                tagLimit: filter.tagLimit,
                knownRefs: knownRefs
            )
        } catch {
            countTask?.cancel()
            throw error
        }
        try Task.checkCancellation()

        let rawCount = page.count
        let nextCommits = Array(page.prefix(pageSize))
        var fetchedTotal: Int?
        if rawCount > pageSize, let countTask {
            fetchedTotal = await Self.awaitCancellableResult(countTask)
        } else {
            countTask?.cancel()
        }
        try Task.checkCancellation()

        return try await withMutation {
            try Task.checkCancellation()
            guard historyRevision == anchor.revision,
                  activeHistoryFilter == anchor.filter,
                  historyAnchor?.roots == roots else {
                // A newer full load/filter change already published a coherent window.
                return snapshot
            }
            guard snapshot.commits.count == offset,
                  snapshot.commits.last?.oid == anchor.lastCommitOID else {
                return try await refreshLocked()
            }

            var seen = Set(snapshot.commits.map(\.oid))
            var newlySeen: [Commit] = []
            newlySeen.reserveCapacity(nextCommits.count)
            for commit in nextCommits where seen.insert(commit.oid).inserted {
                newlySeen.append(commit)
            }
            var merged = snapshot.commits + newlySeen
            let limitReached = merged.count >= HistoryPagination.maxLoadedCommits
            if limitReached {
                merged = Array(merged.prefix(HistoryPagination.maxLoadedCommits))
            }

            var rows = snapshot.graph
            var newState = graphState
            if newlySeen.isEmpty {
                // Keep the existing rows/state untouched.
            } else if var state = newState {
                let newRows = CommitGraphLayout.append(commits: newlySeen, to: &state)
                rows.append(contentsOf: newRows)
                newState = state
            } else {
                let layout = CommitGraphLayout.layoutWithState(commits: merged)
                rows = layout.rows
                newState = layout.state
            }
            if rows.count > merged.count {
                rows = Array(rows.prefix(merged.count))
            }

            let pageHasMore = rawCount > pageSize && !limitReached
            var refreshed = snapshot
            refreshed.commits = merged
            refreshed.graph = rows
            refreshed.hasMoreCommits = pageHasMore
            refreshed.historyLimitReached = limitReached
            if pageHasMore {
                if refreshed.totalCommits == nil, let fetchedTotal {
                    refreshed.totalCommits = fetchedTotal
                }
            } else if !limitReached {
                refreshed.totalCommits = merged.count
            }
            refreshed.loadedAt = Date()
            snapshotRevision &+= 1
            historyDataRevision &+= 1
            refreshed.snapshotRevision = snapshotRevision
            refreshed.statusRevision = statusRevision
            refreshed.refsRevision = refsRevision
            refreshed.historyDataRevision = historyDataRevision
            snapshot = refreshed
            graphState = newState
            historyAnchor = HistoryAnchor(
                revision: historyRevision,
                filter: activeHistoryFilter,
                roots: roots,
                offset: merged.count,
                lastCommitOID: merged.last?.oid
            )
            return refreshed
        }
    }

    /// Loads every tag and reloads the visible page so tag decorations update.
    @discardableResult
    public func loadAllTags() async throws -> RepoSnapshot {
        try await withMutation {
            let saved = captureState()
            tagLimit = nil
            do {
                return try await refreshLocked()
            } catch {
                restoreState(saved)
                throw error
            }
        }
    }

    // MARK: - Mutations

    private func refreshAfterCancellation() async {
        // The calling Task is cancelled; GitExecutor would immediately cancel
        // any new child process it starts. Coalesce concurrent cancel paths onto
        // one detached best-effort refresh so rapid tab switches do not queue
        // repeated metadata queries behind the mutation gate.
        if let existing = pendingCancellationRefresh {
            await existing.value
            return
        }
        let session = self
        let task = Task.detached(priority: .utility) {
            _ = try? await session.refreshMetadata()
        }
        pendingCancellationRefresh = task
        await task.value
        pendingCancellationRefresh = nil
    }

    private func withSyncMutation(
        _ command: @escaping () async throws -> Void,
        successRefresh: SyncSuccessRefresh
    ) async throws -> RepoSnapshot {
        do {
            return try await withMutation {
                do {
                    try await command()
                } catch {
                    if !RepoSession.isCancellation(error) {
                        _ = try? await refreshMetadataLocked()
                    }
                    throw error
                }
                switch successRefresh {
                case .full:
                    return try await refreshLocked()
                case .metadata:
                    return try await refreshMetadataLocked()
                }
            }
        } catch {
            if RepoSession.isCancellation(error) {
                await refreshAfterCancellation()
            }
            throw error
        }
    }

    public func stage(paths: [String]) async throws -> RepoSnapshot {
        try await withMutation {
            try await self.repository.stage(paths: paths)
            return try await refreshStatusLocked().snapshot
        }
    }

    // MARK: - Worktrees

    /// Lists all worktrees sharing this repository's common Git directory.
    /// Read-only and does not take the mutation gate.
    public func listWorktrees() async throws -> [GitWorktree] {
        try await self.repository.listWorktrees()
    }

    /// Creates a linked worktree. Serialized with other repository writes by
    /// the session mutation gate; failed Git operations never delete user
    /// directories or retry automatically.
    @discardableResult
    public func addWorktree(
        path: String,
        branch: String?,
        createBranch: Bool,
        startPoint: String?,
        lock: Bool = false
    ) async throws -> GitWorktree {
        try await withMutation {
            try await self.repository.addWorktree(
                path: path,
                branch: branch,
                createBranch: createBranch,
                startPoint: startPoint,
                lock: lock
            )
        }
    }

    /// Removes a clean, unlocked linked worktree (never `--force`).
    public func removeWorktree(path: String) async throws {
        try await withMutation {
            try await self.repository.removeWorktree(path: path)
        }
    }

    /// Prunes stale worktree metadata and returns the refreshed list.
    @discardableResult
    public func pruneWorktrees() async throws -> [GitWorktree] {
        try await withMutation {
            try await self.repository.pruneWorktrees()
        }
    }

    public func unstage(paths: [String]) async throws -> RepoSnapshot {
        try await withMutation {
            try await self.repository.unstage(paths: paths)
            return try await refreshStatusLocked().snapshot
        }
    }

    public func discard(paths: [String]) async throws -> RepoSnapshot {
        try await withMutation {
            let plan = try await self.repository.prepareDiscard(paths: paths)
            guard !plan.requestedPaths.isEmpty else { return snapshot }
            let entryDirectory = try await self.undoStore.beginEntry(
                repoPath: self.repository.rootURL.path,
                preserving: Set(self.undoStack.map(\.entryDirectory))
            )
            let backupPaths = plan.trackedFiles + plan.untrackedPaths
            let backups: [UndoPathBackup]
            do {
                backups = try await self.undoStore.backupPaths(
                    entryDirectory: entryDirectory,
                    repoRoot: self.repository.rootURL,
                    paths: backupPaths
                )
                try await self.repository.executeDiscard(plan: plan)
            } catch {
                await self.undoStore.removeEntry(entryDirectory)
                throw error
            }
            guard !backups.isEmpty else {
                await self.undoStore.removeEntry(entryDirectory)
                return try await refreshStatusLocked().snapshot
            }
            do {
                let finalized = try await self.undoStore.finalizeBackups(
                    backups,
                    entryDirectory: entryDirectory,
                    repoRoot: self.repository.rootURL
                )
                let head = try await currentHeadInfo()
                let entry = UndoEntry(
                    repoPath: self.repository.rootURL.path,
                    entryDirectory: entryDirectory,
                    kind: .discardFiles(
                        finalized,
                        headOID: head.oid,
                        branch: head.branch,
                        detached: head.detached
                    )
                )
                await pushUndo(entry)
            } catch {
                await self.undoStore.removeEntry(entryDirectory)
                throw error
            }
            return try await refreshStatusLocked().snapshot
        }
    }

    public func stage(hunk: DiffHunk, in file: FileDiff) async throws -> RepoSnapshot {
        try await withMutation {
            try await self.repository.stage(hunk: hunk, in: file)
            return try await refreshStatusLocked().snapshot
        }
    }

    public func unstage(hunk: DiffHunk, in file: FileDiff) async throws -> RepoSnapshot {
        try await withMutation {
            try await self.repository.unstage(hunk: hunk, in: file)
            return try await refreshStatusLocked().snapshot
        }
    }

    public func discard(hunk: DiffHunk, in file: FileDiff) async throws -> RepoSnapshot {
        try await withMutation {
            let targetPath = (file.newPath.isEmpty || file.newPath == "/dev/null")
                ? file.oldPath
                : file.newPath
            let entryDirectory = try await self.undoStore.beginEntry(
                repoPath: self.repository.rootURL.path,
                preserving: Set(self.undoStack.map(\.entryDirectory))
            )
            let backups: [UndoPathBackup]
            do {
                backups = try await self.undoStore.backupPaths(
                    entryDirectory: entryDirectory,
                    repoRoot: self.repository.rootURL,
                    paths: [targetPath]
                )
                try await self.repository.discard(hunk: hunk, in: file)
            } catch {
                await self.undoStore.removeEntry(entryDirectory)
                throw error
            }
            do {
                let finalized = try await self.undoStore.finalizeBackups(
                    backups,
                    entryDirectory: entryDirectory,
                    repoRoot: self.repository.rootURL
                )
                let head = try await currentHeadInfo()
                if let backup = finalized.first {
                    let entry = UndoEntry(
                        repoPath: self.repository.rootURL.path,
                        entryDirectory: entryDirectory,
                        kind: .discardHunk(
                            backup,
                            headOID: head.oid,
                            branch: head.branch,
                            detached: head.detached
                        )
                    )
                    await pushUndo(entry)
                } else {
                    await self.undoStore.removeEntry(entryDirectory)
                }
            } catch {
                await self.undoStore.removeEntry(entryDirectory)
                throw error
            }
            return try await refreshStatusLocked().snapshot
        }
    }

    /// Creates the commit and reports the refresh result independently.
    /// A refresh failure does **not** turn a successful commit into a failed
    /// one; callers can still push and show a warning.
    public func commitOutcome(message: String, amend: Bool = false) async throws -> CommitOutcome {
        try await withMutation {
            try await self.repository.commit(message: message, amend: amend)
            let oid = try? await repository.output(["rev-parse", "--verify", "HEAD"])
            do {
                let refreshed = try await refreshMetadataLocked()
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
        try await withSyncMutation(
            { try await self.repository.switchTo(branch: branch) },
            successRefresh: .full
        )
    }

    public func checkoutRemoteBranch(localName: String, remoteRef: String) async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.createTrackingBranch(localName: localName, remoteRef: remoteRef) },
            successRefresh: .full
        )
    }

    public func createBranch(
        name: String,
        startPoint: String? = nil,
        checkout: Bool = true
    ) async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.createBranch(name, startPoint: startPoint, checkout: checkout) },
            successRefresh: .full
        )
    }

    public func deleteBranch(name: String, force: Bool = false) async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.deleteBranch(name, force: force) },
            successRefresh: .full
        )
    }

    /// Deletes a remote-tracking branch on its remote. The UI wraps this in a
    /// typed-name confirmation; this layer keeps the destructive command in
    /// one place and reloads the refs afterwards.
    public func deleteRemoteBranch(remote: String, branch: String) async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.deleteRemoteBranch(branch, remote: remote) },
            successRefresh: .full
        )
    }

    /// Merges `branch` into the checked-out branch without opening an editor.
    /// The snapshot is refreshed even when git stops on conflicts, so the UI
    /// can show the unmerged entries; the command still throws afterwards.
    public func merge(
        branch: String,
        conflictResolver: GitConflictResolver? = nil
    ) async throws -> RepoSnapshot {
        try await withSyncMutation(
            {
                try await self.runMergeCommand(
                    branch: branch,
                    conflictResolver: conflictResolver
                )
            },
            successRefresh: .full
        )
    }

    /// Merges `branch` only when the checked-out branch still matches the
    /// branch confirmed by the user. Guards against an external checkout while
    /// a confirmation sheet is open.
    public func merge(
        branch: String,
        expectedCurrentBranch: String,
        conflictResolver: GitConflictResolver? = nil
    ) async throws -> RepoSnapshot {
        try await withSyncMutation(
            {
                let latest = try await self.repository.status()
                guard !latest.branch.isDetached,
                      latest.branch.headline == expectedCurrentBranch else {
                    throw GitError.invalidOutput(
                        command: "merge",
                        detail: "当前分支已切换，无法继续合并"
                    )
                }
                try await self.runMergeCommand(
                    branch: branch,
                    conflictResolver: conflictResolver
                )
            },
            successRefresh: .full
        )
    }

    /// Merges `source` into a specific local branch, including branches that
    /// are not checked out, using a temporary worktree for non-current targets.
    public func mergeIntoBranch(
        source: String,
        target: String,
        conflictResolver: GitConflictResolver? = nil
    ) async throws -> RepoSnapshot {
        try await withSyncMutation(
            {
                try await self.repository.mergeIntoBranch(
                    source: source,
                    target: target,
                    conflictResolver: conflictResolver
                )
            },
            successRefresh: .full
        )
    }

    private func runMergeCommand(
        branch: String,
        conflictResolver: GitConflictResolver? = nil
    ) async throws {
        let arguments = ["merge", "--no-edit", branch]
        let result = try await self.repository.run(arguments)
        if result.exitCode == 1, let conflictResolver {
            do {
                try await repository.resolveMergeConflictsAndCommit(
                    in: repository.rootURL,
                    resolver: conflictResolver
                )
                return
            } catch {
                let failure = result.diagnosticText
                let resolution = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                let message = failure.isEmpty ? resolution : failure + "\n" + resolution
                throw GitError.commandFailed(
                    arguments: arguments,
                    exitCode: result.exitCode,
                    message: message
                )
            }
        }
        guard result.exitCode == 0 else {
            // `git merge` reports conflicts on stdout, so include both streams.
            var message = result.diagnosticText
            // Some conflict messages omit the file list (or are localized);
            // read the unmerged paths from status so the UI can name them.
            if result.exitCode == 1,
               !message.localizedCaseInsensitiveContains("merge conflict in"),
               let status = try? await self.repository.status(),
               !status.conflicts.isEmpty {
                let conflictLines = status.conflicts
                    .map { "CONFLICT (content): Merge conflict in \($0.path)" }
                    .joined(separator: "\n")
                message = message.isEmpty ? conflictLines : message + "\n" + conflictLines
            }
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: message
            )
        }
    }

    /// Resolves one or more conflict paths by keeping the selected side.
    /// Successful paths are published even if another path fails.
    public func resolveConflicts(
        paths: [String],
        side: ConflictSide
    ) async throws -> RepoSnapshot {
        try await withMutation {
            do {
                let outcome = try await self.repository.resolveConflict(paths: paths, side: side)
                if !outcome.failures.isEmpty {
                    let message = outcome.failures
                        .map { "\($0.path)：\($0.message)" }
                        .joined(separator: "\n")
                    _ = try? await refreshMetadataLocked()
                    throw GitError.invalidOutput(command: "resolve", detail: message)
                }
                return try await refreshMetadataLocked()
            } catch {
                if !RepoSession.isCancellation(error) {
                    _ = try? await refreshMetadataLocked()
                }
                throw error
            }
        }
    }

    /// Continues the in-progress merge/rebase/cherry-pick/revert operation.
    public func continueOperation() async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.continueOperation() },
            successRefresh: .full
        )
    }

    /// Aborts the in-progress merge/rebase/cherry-pick/revert operation.
    public func abortOperation() async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.abortOperation() },
            successRefresh: .full
        )
    }

    /// Reads a branch's creation point and direct merge relationships without
    /// changing the repository. Uses the refs from the latest snapshot so the
    /// detail view matches the branch list the user just clicked.
    public func branchDetails(
        name: String,
        progress: (@Sendable (BranchDetailProgress) -> Void)? = nil
    ) async throws -> BranchDetails {
        let target = snapshot.refs.first {
            $0.kind == .branch && $0.shortName == name
        }
        let key = [
            name,
            observedRefsFingerprint,
            target?.oid ?? "",
            target?.upstream ?? "",
        ].joined(separator: "\u{0}")
        if let entry = branchDetailsCache[key], entry.expiresAt > Date() {
            branchDetailsAccess &+= 1
            branchDetailsCache[key] = BranchDetailsCacheEntry(
                details: entry.details,
                access: branchDetailsAccess,
                expiresAt: entry.expiresAt
            )
            return entry.details
        }
        let details = try await self.repository.branchDetails(
            forBranch: name,
            refs: snapshot.refs,
            progress: progress
        )
        branchDetailsAccess &+= 1
        branchDetailsCache[key] = BranchDetailsCacheEntry(
            details: details,
            access: branchDetailsAccess,
            expiresAt: Date().addingTimeInterval(60)
        )
        if branchDetailsCache.count > 8 {
            let oldest = branchDetailsCache.min {
                $0.value.access < $1.value.access
            }?.key
            if let oldest { branchDetailsCache.removeValue(forKey: oldest) }
        }
        return details
    }

    public func fetch(progress: (@Sendable (String) -> Void)? = nil) async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.fetch(progress: progress) },
            successRefresh: .metadata
        )
    }

    public func pull(progress: (@Sendable (String) -> Void)? = nil) async throws -> RepoSnapshot {
        try await pull(autostash: false, strategy: .merge, progress: progress)
    }

    /// Required-parameter overload to avoid ambiguity with `pull(progress:)`.
    public func pull(
        autostash: Bool,
        strategy: PullStrategy = .merge,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> RepoSnapshot {
        try await withSyncMutation(
            {
                try await self.repository.pull(
                    autostash: autostash,
                    strategy: strategy,
                    progress: progress
                )
            },
            successRefresh: .full
        )
    }

    /// Current-branch Pull with a gate-protected dirty check.
    ///
    /// When the worktree is dirty and `allowAutostash` is false this returns
    /// `.needsConfirmation` without running any Git write; the UI confirms and
    /// calls again with `allowAutostash: true`, which re-checks inside the gate.
    public func pullCurrentBranch(
        allowAutostash: Bool,
        strategy: PullStrategy = .merge,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> PullOutcome {
        do {
            return try await withMutation {
                let latest = try await refreshStatusLocked().snapshot
                let dirtyPaths = latest.status.entries
                    .filter { $0.kind != .ignored }
                    .map(\.path)
                if !dirtyPaths.isEmpty && !allowAutostash {
                    return PullOutcome(
                        snapshot: latest,
                        needsConfirmation: true,
                        dirtyPaths: dirtyPaths
                    )
                }
                do {
                    try await self.repository.pull(
                        autostash: allowAutostash,
                        strategy: strategy,
                        progress: progress
                    )
                } catch {
                    if !RepoSession.isCancellation(error) {
                        _ = try? await refreshMetadataLocked()
                    }
                    throw error
                }
                let refreshed = try await refreshLocked()
                let autostashConflict = allowAutostash
                    && !refreshed.status.conflicts.isEmpty
                    && refreshed.operation.isIdle
                return PullOutcome(
                    snapshot: refreshed,
                    needsConfirmation: false,
                    dirtyPaths: [],
                    autostashConflict: autostashConflict
                )
            }
        } catch {
            if RepoSession.isCancellation(error) {
                await refreshAfterCancellation()
            }
            throw error
        }
    }

    /// Pulls a specific sidebar branch without checking it out. The current
    /// branch is determined from a fresh status read inside the gate; other
    /// branches fast-forward from their configured upstream.
    public func pull(
        branch: String,
        strategy: PullStrategy = .merge,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> RepoSnapshot {
        try await withSyncMutation(
            {
                let latest = try await self.repository.status()
                if latest.branch.headline == branch {
                    try await self.repository.pull(
                        autostash: false,
                        strategy: strategy,
                        progress: progress
                    )
                } else {
                    try await self.repository.fastForwardToUpstream(
                        branch: branch,
                        progress: progress
                    )
                }
            },
            successRefresh: .full
        )
    }

    public func push(
        setUpstream: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil,
        credential: GitHTTPCredential? = nil
    ) async throws -> RepoSnapshot {
        try await withSyncMutation(
            {
                try await self.repository.push(
                    setUpstream: setUpstream,
                    progress: progress,
                    credential: credential
                )
            },
            successRefresh: .metadata
        )
    }

    public func push(
        branch: String,
        setUpstream: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil,
        credential: GitHTTPCredential? = nil
    ) async throws -> RepoSnapshot {
        try await withSyncMutation(
            {
                try await self.repository.push(
                    branch: branch,
                    setUpstream: setUpstream,
                    progress: progress,
                    credential: credential
                )
            },
            successRefresh: .metadata
        )
    }

    public func stash(message: String? = nil) async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.stash(message: message) },
            successRefresh: .metadata
        )
    }

    public func applyStash(index: Int, pop: Bool = false) async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.applyStash(index: index, pop: pop) },
            successRefresh: .metadata
        )
    }

    public func dropStash(index: Int) async throws -> RepoSnapshot {
        try await withSyncMutation(
            { try await self.repository.dropStash(index: index) },
            successRefresh: .metadata
        )
    }

    public func reset(to oid: String, mode: ResetMode) async throws -> RepoSnapshot {
        do {
            return try await withMutation {
                guard mode == .hard else {
                    try await self.repository.reset(to: oid, mode: mode)
                    return try await refreshLocked()
                }
                let entryDirectory = try await self.undoStore.beginEntry(
                    repoPath: self.repository.rootURL.path,
                    preserving: Set(self.undoStack.map(\.entryDirectory))
                )
                var tempRef: String?
                do {
                    let head = try await currentHeadInfo()
                    guard let originalHead = head.oid else {
                        throw GitError.invalidOutput(
                            command: "reset",
                            detail: "当前仓库尚无提交，无法创建 Hard Reset 撤销备份"
                        )
                    }
                    let conflicts = try await self.repository.status().conflicts
                    let stashResult = try await self.repository.run(["stash", "create"])
                    var backupOID: String?
                    var bundlePath: String?
                    if stashResult.exitCode == 0 {
                        let created = stashResult.stdoutString
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !created.isEmpty {
                            let ref = "refs/knot-tmp/undo-\(UUID().uuidString)"
                            tempRef = ref
                            _ = try await self.repository.runChecked(["update-ref", ref, created])
                            let bundleURL = entryDirectory.appendingPathComponent("reset.bundle")
                            _ = try await self.repository.runChecked([
                                "bundle", "create", bundleURL.path, ref, "^\(originalHead)",
                            ])
                            let attrs = try? FileManager.default.attributesOfItem(atPath: bundleURL.path)
                            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
                            guard size > 0 else {
                                throw GitError.io("Hard Reset 撤销备份为空或创建失败")
                            }
                            guard size <= Self.maxHardResetBundleBytes else {
                                throw GitError.io(
                                    "Hard Reset 撤销备份超过 512 MB 上限，已中止操作"
                                )
                            }
                            bundlePath = bundleURL.path
                            backupOID = created
                            _ = try? await self.repository.run(["update-ref", "-d", ref])
                            tempRef = nil
                        }
                    } else if !conflicts.isEmpty {
                        throw GitError.invalidOutput(
                            command: "reset",
                            detail: "存在未解决冲突，无法创建 Hard Reset 撤销备份；请先解决冲突或使用终端"
                        )
                    } else {
                        throw GitError.commandFailed(
                            arguments: ["stash", "create"],
                            exitCode: stashResult.exitCode,
                            message: stashResult.stderrString
                        )
                    }

                    let treePaths = try await treeFilePaths(oid)
                    let otherPaths = try await worktreeOtherPaths()
                    let collisionPaths = otherPaths.filter { treePaths.contains($0) }.sorted()
                    let collisions: [UndoPathBackup]
                    if collisionPaths.isEmpty {
                        collisions = []
                    } else {
                        collisions = try await self.undoStore.backupPaths(
                            entryDirectory: entryDirectory,
                            repoRoot: self.repository.rootURL,
                            paths: collisionPaths
                        )
                    }

                    try await self.repository.reset(to: oid, mode: .hard)
                    let postHead = try await currentHeadInfo()
                    let postStatus = try await statusFingerprint()
                    let entry = UndoEntry(
                        repoPath: self.repository.rootURL.path,
                        entryDirectory: entryDirectory,
                        kind: .hardReset(
                            originalHead: originalHead,
                            originalBranch: head.branch,
                            detached: head.detached,
                            postOperationHead: postHead.oid ?? oid,
                            backupOID: backupOID,
                            bundlePath: bundlePath,
                            untrackedCollisions: collisions,
                            postOperationStatus: postStatus
                        )
                    )
                    await pushUndo(entry)
                    return try await refreshLocked()
                } catch {
                    if let tempRef {
                        _ = try? await self.repository.run(["update-ref", "-d", tempRef])
                    }
                    await self.undoStore.removeEntry(entryDirectory)
                    if !RepoSession.isCancellation(error) {
                        _ = try? await refreshMetadataLocked()
                    }
                    throw error
                }
            }
        } catch {
            if RepoSession.isCancellation(error) {
                await refreshAfterCancellation()
            }
            throw error
        }
    }

    // MARK: - Undo stack

    public func undoInfo() -> UndoStatus {
        UndoStatus(canUndo: !undoStack.isEmpty, title: undoStack.last?.title)
    }

    /// Reverts the most recent discard/discard-hunk/hard-reset. Verification
    /// failures leave the entry in place so the user can decide manually.
    public func undoLastDestructiveAction() async throws -> RepoSnapshot {
        try await withMutation {
            guard let entry = undoStack.last else { return snapshot }
            guard entry.repoPath == self.repository.rootURL.path else {
                throw GitError.invalidOutput(command: "undo", detail: "撤销记录不属于当前仓库")
            }
            do {
                switch entry.kind {
                case .discardFiles(let backups, let headOID, let branch, let detached):
                    let head = try await currentHeadInfo()
                    try verifyHead(head, expectedOID: headOID, expectedBranch: branch, detached: detached)
                    try await self.undoStore.restore(
                        backups: backups,
                        entryDirectory: entry.entryDirectory,
                        repoRoot: self.repository.rootURL,
                        verifyDigests: true
                    )
                    undoStack.removeLast()
                    await self.undoStore.removeEntry(entry.entryDirectory)
                    return try await refreshStatusLocked().snapshot

                case .discardHunk(let backup, let headOID, let branch, let detached):
                    let head = try await currentHeadInfo()
                    try verifyHead(head, expectedOID: headOID, expectedBranch: branch, detached: detached)
                    try await self.undoStore.restore(
                        backups: [backup],
                        entryDirectory: entry.entryDirectory,
                        repoRoot: self.repository.rootURL,
                        verifyDigests: true
                    )
                    undoStack.removeLast()
                    await self.undoStore.removeEntry(entry.entryDirectory)
                    return try await refreshStatusLocked().snapshot

                case .hardReset(
                    let originalHead,
                    let originalBranch,
                    let detached,
                    let postOperationHead,
                    let backupOID,
                    let bundlePath,
                    let collisions,
                    let postOperationStatus
                ):
                    let head = try await currentHeadInfo()
                    guard head.oid == postOperationHead,
                          head.branch == originalBranch,
                          head.detached == detached else {
                        throw GitError.invalidOutput(
                            command: "undo",
                            detail: "当前分支或 HEAD 已改变，无法自动撤销 Hard Reset"
                        )
                    }
                    let operation = await self.repository.operationState()
                    guard operation.isIdle else {
                        throw GitError.invalidOutput(
                            command: "undo",
                            detail: "当前存在进行中的操作，无法撤销 Hard Reset"
                        )
                    }
                    let currentStatus = try await statusFingerprint()
                    guard currentStatus == postOperationStatus else {
                        throw GitError.invalidOutput(
                            command: "undo",
                            detail: "Hard Reset 后工作区已有新改动，无法自动撤销"
                        )
                    }
                    // 在修改 HEAD 之前先确认备份包可用并导入对象，避免 bundle
                    // 缺失/损坏时先 reset 再失败导致撤销记录无法重试。
                    if let backupOID, let bundlePath {
                        guard FileManager.default.fileExists(atPath: bundlePath) else {
                            throw UndoStoreError.missingBackup("reset.bundle")
                        }
                        _ = try await self.repository.runChecked(["bundle", "unbundle", bundlePath])
                        _ = try await self.repository.runChecked(
                            ["cat-file", "-e", "\(backupOID)^{commit}"]
                        )
                    }
                    try await self.repository.reset(to: originalHead, mode: .hard)
                    do {
                        if let backupOID {
                            _ = try await self.repository.runChecked([
                                "stash", "apply", "--index", backupOID,
                            ])
                        }
                        if !collisions.isEmpty {
                            try await self.undoStore.restore(
                                backups: collisions,
                                entryDirectory: entry.entryDirectory,
                                repoRoot: self.repository.rootURL,
                                verifyDigests: false
                            )
                        }
                    } catch {
                        // 恢复工作区失败时回滚到 Hard Reset 后的 HEAD，
                        // 保留 undo entry，使用户可以修复原因后重试。
                        _ = try? await self.repository.reset(to: postOperationHead, mode: .hard)
                        throw error
                    }
                    undoStack.removeLast()
                    await self.undoStore.removeEntry(entry.entryDirectory)
                    return try await refreshLocked()
                }
            } catch {
                if !RepoSession.isCancellation(error) {
                    _ = try? await refreshMetadataLocked()
                }
                throw error
            }
        }
    }

    private struct RepoHeadInfo {
        let oid: String?
        let branch: String?
        let detached: Bool
    }

    private func currentHeadInfo() async throws -> RepoHeadInfo {
        let headResult = try await self.repository.run(["rev-parse", "--verify", "HEAD"])
        let oid = headResult.exitCode == 0
            ? headResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let branchResult = try await self.repository.run(["symbolic-ref", "--short", "-q", "HEAD"])
        let branch = branchResult.exitCode == 0
            ? branchResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let normalizedBranch = (branch?.isEmpty == false) ? branch : nil
        return RepoHeadInfo(oid: oid, branch: normalizedBranch, detached: normalizedBranch == nil)
    }

    private func verifyHead(
        _ current: RepoHeadInfo,
        expectedOID: String?,
        expectedBranch: String?,
        detached: Bool
    ) throws {
        guard current.oid == expectedOID,
              current.branch == expectedBranch,
              current.detached == detached else {
            throw GitError.invalidOutput(
                command: "undo",
                detail: "当前分支或 HEAD 已改变，无法自动撤销"
            )
        }
    }

    private func pushUndo(_ entry: UndoEntry) async {
        undoStack.append(entry)
        while undoStack.count > RepoSession.maxUndoEntries {
            let removed = undoStack.removeFirst()
            await undoStore.removeEntry(removed.entryDirectory)
        }
    }

    private func statusFingerprint() async throws -> String {
        let status = try await self.repository.status()
        return status.entries
            .map { "\($0.path)\u{0}\($0.kind.rawValue)\u{0}\($0.indexStatus)\u{0}\($0.workTreeStatus)" }
            .sorted()
            .joined(separator: "\n")
    }

    private func treeFilePaths(_ oid: String) async throws -> Set<String> {
        let result = try await self.repository.runChecked([
            "ls-tree", "-r", "--name-only", "-z", oid,
        ])
        return Set(
            result.stdoutString
                .split(separator: "\0", omittingEmptySubsequences: true)
                .map(String.init)
        )
    }

    private func worktreeOtherPaths() async throws -> Set<String> {
        var result = Set<String>()
        let untracked = try await self.repository.runChecked([
            "--literal-pathspecs", "ls-files", "--others", "--exclude-standard", "-z",
        ])
        let ignoredResult = try await self.repository.run([
            "--literal-pathspecs", "ls-files", "--others", "--ignored", "--exclude-standard", "-z",
        ])
        for text in [untracked.stdoutString, ignoredResult.stdoutString] {
            for path in text.split(separator: "\0", omittingEmptySubsequences: true) {
                result.insert(String(path))
            }
        }
        return result
    }

    // MARK: - Repository summary cache

    /// Returns the repository summary cached by immutable HEAD OID. The query
    /// does not take `mutationGate`, so opening project details never waits for
    /// a long fetch/pull. A fresh HEAD resolution guarantees the key and the
    /// query result describe the same commit.
    public func repositorySummary() async throws -> RepositorySummary {
        guard let oid = await repository.resolvedHEADFast() else {
            return .empty
        }
        let repoPath = repository.rootURL.resolvingSymlinksInPath().path
        let key = "\(repoPath)|\(oid)"
        if var entry = summaryCache[key] {
            summaryAccessCounter &+= 1
            entry.access = summaryAccessCounter
            summaryCache[key] = entry
            return entry.summary
        }
        let diskCached = await Task.detached(priority: .utility) {
            RepositorySummaryDiskCache.shared.read(repoPath: repoPath, headOID: oid)
        }.value
        if let diskCached {
            summaryAccessCounter &+= 1
            summaryCache[key] = (diskCached, summaryAccessCounter)
            return diskCached
        }
        let summary = try await repository.repositorySummary(revision: oid)
        try Task.checkCancellation()
        await Task.detached(priority: .utility) {
            RepositorySummaryDiskCache.shared.write(summary, repoPath: repoPath, headOID: oid)
        }.value
        summaryAccessCounter &+= 1
        summaryCache[key] = (summary, summaryAccessCounter)
        if summaryCache.count > 3 {
            let oldest = summaryCache.min { lhs, rhs in lhs.value.access < rhs.value.access }?.key
            if let oldest { summaryCache.removeValue(forKey: oldest) }
        }
        return summary
    }

    /// Awaits a child task while propagating parent cancellation to it, so a
    /// cancelled refresh stops its git child processes instead of waiting for
    /// them to finish naturally.
    private static func awaitCancellableResult<T: Sendable>(_ task: Task<T, Never>) async -> T {
        await withTaskCancellationHandler(
            operation: { await task.value },
            onCancel: { task.cancel() }
        )
    }

    // MARK: - Loading helpers

    private static func loadMetadata(
        repository: GitRepository,
        tagLimit: Int?,
        filter: HistoryFilter,
        attempt: Int = 0
    ) async throws -> MetadataLoad {
        async let statusTask = repository.status()
        async let refsTask = repository.metadataRefs(tagLimit: tagLimit)
        async let remotes = repository.remotes()
        async let stashes = repository.stashes()
        async let operation = repository.operationState()

        let (loadedStatus, metadataRefs, loadedRemotes, loadedStashes, loadedOperation) =
            try await (statusTask, refsTask, remotes, stashes, operation)
        let loadedRefs = metadataRefs.refs

        // Cross-process snapshot consistency: status and refs are separate git
        // calls. Reject a mixed HEAD state once and re-read before publishing.
        if attempt == 0,
           let headOID = loadedStatus.branch.oid,
           !loadedStatus.branch.isDetached,
           let headline = loadedStatus.branch.headline {
            let branchRef = loadedRefs.first {
                $0.kind == .branch && $0.shortName == headline
            }
            if branchRef?.oid != headOID {
                return try await loadMetadata(
                    repository: repository,
                    tagLimit: tagLimit,
                    filter: filter,
                    attempt: 1
                )
            }
        }

        let headSymbolic: String?
        if loadedStatus.branch.isDetached {
            headSymbolic = nil
        } else if let headline = loadedStatus.branch.headline, !headline.isEmpty {
            headSymbolic = "refs/heads/\(headline)"
        } else {
            headSymbolic = nil
        }
        let upstream = Self.upstreamReference(
            status: loadedStatus,
            refs: loadedRefs
        )
        let scope = HistoryRevisionScope.make(
            refEntries: metadataRefs.historyEntries.map {
                (name: $0.name, oid: $0.oid, objectType: $0.objectType, peeled: $0.peeled)
            },
            headOID: loadedStatus.branch.oid,
            headSymbolic: headSymbolic,
            currentBranchOnly: filter.currentBranchOnly,
            additionalRoots: filter.currentBranchOnly
                ? (upstream?.oid.map { [$0] } ?? [])
                : []
        )
        return MetadataLoad(
            status: loadedStatus,
            refs: loadedRefs,
            remotes: loadedRemotes,
            stashes: loadedStashes,
            operation: loadedOperation,
            tagCount: metadataRefs.tagCount,
            scope: scope
        )
    }

    /// Resolves the current branch's upstream remote ref (full ref name when
    /// present in the loaded refs, plus its OID for History scope roots).
    private static func upstreamReference(
        status: StatusSnapshot,
        refs: [RefInfo]
    ) -> (name: String, oid: String?)? {
        guard !status.branch.isDetached,
              let upstream = status.branch.upstream,
              !upstream.isEmpty,
              !upstream.hasPrefix("-"),
              upstream.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        if let ref = refs.first(where: {
            $0.kind == .remoteBranch
                && ($0.shortName == upstream || $0.fullName == "refs/remotes/\(upstream)")
        }) {
            return (ref.fullName, ref.oid)
        }
        return (upstream, nil)
    }

    private static func loadFullSnapshot(
        repository: GitRepository,
        pageSize: Int,
        filter: HistoryFilter,
        metadata: MetadataLoad?
    ) async throws -> LoadedSnapshot {
        await repository.invalidateGraphCache()
        let loadedMetadata: MetadataLoad
        if let metadata {
            loadedMetadata = metadata
        } else {
            loadedMetadata = try await loadMetadata(
                repository: repository,
                tagLimit: filter.tagLimit,
                filter: filter
            )
        }
        try Task.checkCancellation()
        let roots = loadedMetadata.scope.roots
        let countTask = Task<Int?, Never> {
            do {
                return try await repository.commitCount(
                    revisionRoots: roots.isEmpty ? nil : roots,
                    authorEmail: filter.authorEmail,
                    messageQuery: filter.messageQuery
                )
            } catch {
                return nil
            }
        }
        let unpushedTask = Task { await repository.unpushedCommitOIDs() }
        let unpulledTask = Task {
            await repository.unpulledCommitOIDs(
                upstream: RepoSession.upstreamReference(
                    status: loadedMetadata.status,
                    refs: loadedMetadata.refs
                )?.name
            )
        }
        defer {
            countTask.cancel()
            unpushedTask.cancel()
            unpulledTask.cancel()
        }
        let loadedCommits: [Commit]
        do {
            loadedCommits = try await repository.log(
                limit: pageSize + 1,
                all: !filter.currentBranchOnly,
                revisionRoots: roots.isEmpty ? nil : roots,
                authorEmail: filter.authorEmail,
                messageQuery: filter.messageQuery,
                tagLimit: filter.tagLimit,
                knownRefs: loadedMetadata.refs
            )
        } catch {
            countTask.cancel()
            unpushedTask.cancel()
            unpulledTask.cancel()
            throw error
        }
        try Task.checkCancellation()

        let hasMoreCommits = loadedCommits.count > pageSize
        let visibleCommits = hasMoreCommits
            ? Array(loadedCommits.prefix(pageSize))
            : loadedCommits

        let totalCommits: Int?
        if hasMoreCommits {
            totalCommits = await Self.awaitCancellableResult(countTask)
        } else {
            countTask.cancel()
            totalCommits = visibleCommits.count
        }
        let unpushed = await Self.awaitCancellableResult(unpushedTask)
        let unpulled = await Self.awaitCancellableResult(unpulledTask)
        try Task.checkCancellation()

        let layout = CommitGraphLayout.layoutWithState(commits: visibleCommits)
        let snapshot = RepoSnapshot(
            status: loadedMetadata.status,
            commits: visibleCommits,
            refs: loadedMetadata.refs,
            tagCount: loadedMetadata.tagCount,
            remotes: loadedMetadata.remotes,
            stashes: loadedMetadata.stashes,
            operation: loadedMetadata.operation,
            graph: layout.rows,
            hasMoreCommits: hasMoreCommits,
            totalCommits: totalCommits,
            historyLimitReached: false,
            loadedAt: Date(),
            unpushedCommitOIDs: unpushed,
            unpulledCommitOIDs: unpulled
        )
        return LoadedSnapshot(snapshot: snapshot, graphState: layout.state, scope: loadedMetadata.scope)
    }
}
