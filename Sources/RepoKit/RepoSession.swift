import Foundation
import GitKit

/// A per-repository session actor.
///
/// Every git invocation for a repository flows through one `RepoSession`
/// instance, which serialises access (git itself locks the index, but a single
/// session also gives deterministic snapshots) and hands the UI immutable
/// `RepoSnapshot` values. Mutating operations return the refreshed snapshot so
/// callers never need a follow-up round trip.
public actor RepoSession {
    public nonisolated let repository: GitRepository

    /// The most recent successfully loaded snapshot. `RepoSnapshot.empty` until
    /// the initial load / first refresh completes.
    public private(set) var snapshot: RepoSnapshot

    /// Number of commits loaded per refresh.
    private static let defaultCommitLimit = 400

    /// Creates a session and loads the initial snapshot.
    ///
    /// A repository without any commits yet (unborn HEAD) is valid: the session
    /// starts with an empty snapshot instead of failing.
    public init(repository: GitRepository) async throws {
        self.repository = repository
        self.snapshot = .empty

        let head = try await repository.run(["rev-parse", "--verify", "--quiet", "HEAD"])
        guard head.exitCode == 0 else { return }

        self.snapshot = try await RepoSession.loadSnapshot(
            repository: repository,
            commitLimit: RepoSession.defaultCommitLimit
        )
    }

    /// Reloads status, history, refs, remotes, stashes, operation state and the
    /// commit graph concurrently, then atomically publishes the new snapshot.
    ///
    /// Any failing git call is propagated — a partial snapshot is never stored.
    @discardableResult
    public func refresh(commitLimit: Int = 400) async throws -> RepoSnapshot {
        let refreshed = try await RepoSession.loadSnapshot(
            repository: repository,
            commitLimit: commitLimit
        )
        snapshot = refreshed
        return refreshed
    }

    // MARK: - Mutations
    //
    // Each mutation runs its git command through GitKit and then reloads the
    // snapshot, returning the post-mutation state.

    public func stage(paths: [String]) async throws -> RepoSnapshot {
        try await repository.stage(paths: paths)
        return try await refresh()
    }

    public func unstage(paths: [String]) async throws -> RepoSnapshot {
        try await repository.unstage(paths: paths)
        return try await refresh()
    }

    public func discard(paths: [String]) async throws -> RepoSnapshot {
        try await repository.discard(paths: paths)
        return try await refresh()
    }

    public func stage(hunk: DiffHunk, in file: FileDiff) async throws -> RepoSnapshot {
        try await repository.stage(hunk: hunk, in: file)
        return try await refresh()
    }

    public func unstage(hunk: DiffHunk, in file: FileDiff) async throws -> RepoSnapshot {
        try await repository.unstage(hunk: hunk, in: file)
        return try await refresh()
    }

    public func commit(message: String, amend: Bool = false) async throws -> RepoSnapshot {
        try await repository.commit(message: message, amend: amend)
        return try await refresh()
    }

    public func checkout(branch: String) async throws -> RepoSnapshot {
        try await repository.switchTo(branch: branch)
        return try await refresh()
    }

    public func createBranch(name: String, checkout: Bool = true) async throws -> RepoSnapshot {
        try await repository.createBranch(name, startPoint: nil, checkout: checkout)
        return try await refresh()
    }

    public func deleteBranch(name: String, force: Bool = false) async throws -> RepoSnapshot {
        try await repository.deleteBranch(name, force: force)
        return try await refresh()
    }

    public func fetch() async throws -> RepoSnapshot {
        try await repository.fetch()
        return try await refresh()
    }

    public func pull() async throws -> RepoSnapshot {
        try await repository.pull()
        return try await refresh()
    }

    public func push(setUpstream: Bool = false) async throws -> RepoSnapshot {
        try await repository.push(setUpstream: setUpstream)
        return try await refresh()
    }

    public func stash(message: String? = nil) async throws -> RepoSnapshot {
        try await repository.stash(message: message)
        return try await refresh()
    }

    public func applyStash(index: Int, pop: Bool = false) async throws -> RepoSnapshot {
        try await repository.applyStash(index: index, pop: pop)
        return try await refresh()
    }

    public func dropStash(index: Int) async throws -> RepoSnapshot {
        try await repository.dropStash(index: index)
        return try await refresh()
    }

    public func reset(to oid: String, mode: ResetMode) async throws -> RepoSnapshot {
        try await repository.reset(to: oid, mode: mode)
        return try await refresh()
    }

    // MARK: - Loading

    /// Loads every slice of the snapshot concurrently and assembles it.
    private static func loadSnapshot(
        repository: GitRepository,
        commitLimit: Int
    ) async throws -> RepoSnapshot {
        async let status = repository.status()
        async let commits = repository.log(limit: commitLimit, all: true)
        async let refs = repository.refs()
        async let remotes = repository.remotes()
        async let stashes = repository.stashes()
        async let operation = repository.operationState()

        let (
            loadedStatus,
            loadedCommits,
            loadedRefs,
            loadedRemotes,
            loadedStashes,
            loadedOperation
        ) = try await (status, commits, refs, remotes, stashes, operation)

        return RepoSnapshot(
            status: loadedStatus,
            commits: loadedCommits,
            refs: loadedRefs,
            remotes: loadedRemotes,
            stashes: loadedStashes,
            operation: loadedOperation,
            graph: CommitGraphLayout.layout(commits: loadedCommits),
            loadedAt: Date()
        )
    }
}
