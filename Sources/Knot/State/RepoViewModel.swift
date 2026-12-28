import AppKit
import DesignSystem
import Foundation
import GitKit
import PlatformKit
import RepoKit
import SwiftUI

/// Cached summary for the commit-detail drawer so its body does not rescan
/// every hunk on each SwiftUI update.
struct CommitDiffSummary: Sendable, Equatable {
    let additions: Int
    let removals: Int
    let lineStats: LineChangeStatistics

    static let empty = CommitDiffSummary(
        additions: 0,
        removals: 0,
        lineStats: .zero
    )

    init(files: [FileDiff]) {
        var additions = 0
        var removals = 0
        for file in files {
            additions += file.additions
            removals += file.removals
        }
        self.additions = additions
        self.removals = removals
        self.lineStats = LineChangeStatisticsParser.statistics(
            from: files,
            isTruncated: files.contains { $0.isTruncated }
        )
    }

    init(additions: Int, removals: Int, lineStats: LineChangeStatistics) {
        self.additions = additions
        self.removals = removals
        self.lineStats = lineStats
    }
}

private struct CommitStepResult: Sendable {
    let committed: Bool
    let oid: String?
    let errorMessage: String?
    let refreshWarning: String?
}

private enum BulkConflictCheckOutcome: Sendable {
    case allowed
    case cancelled
    case conflict(path: String, result: ConflictMarkerScanner.Result)
}

/// Per-repository UI state: snapshot, selection, diff loading and user actions.
@MainActor
final class RepoViewModel: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case changes
        case history

        var id: String { rawValue }
        var title: String {
            switch self {
            case .changes: return "变更"
            case .history: return "历史"
            }
        }
    }

    enum DiffLayout: String, CaseIterable {
        case unified
        case sideBySide
    }

    enum SyncOperation: String, CaseIterable, Identifiable {
        case fetch
        case pull
        case push

        var id: String { rawValue }

        var title: String {
            switch self {
            case .fetch: return L10n.t("Fetch")
            case .pull: return L10n.t("Pull")
            case .push: return L10n.t("Push")
            }
        }
    }

    enum SyncPhase: Equatable {
        case running
        case success
        case failure
        case cancelled
    }

    /// Pending dirty-worktree confirmation for the toolbar Pull action.
    struct PullConfirmation: Identifiable {
        let id = UUID()
        let branchName: String
        let dirtyPaths: [String]
    }

    /// Pending confirmation when a conflict file still contains markers.
    struct ConflictMarkerPrompt: Identifiable {
        let id = UUID()
        let entry: StatusEntry
        let message: String
    }

    /// A branch-details sheet request. The sheet is shown immediately with a
    /// loading state, then filled when Git finishes computing the relationships.
    struct BranchDetailState: Identifiable {
        let id = UUID()
        let branchName: String
        let isCurrent: Bool
        var isLoading = true
        var details: BranchDetails?
        var error: String?
        /// Monotonic progress reported by `BranchDetails`, used by the sheet's
        /// progress bar while large repositories are still being walked.
        var progress: Double = 0
        var phase: BranchDetailProgress.Phase = .readingTip
    }

    /// Tag metadata opened from a tag's context menu.
    struct TagDetailState: Identifiable {
        let id = UUID()
        let tagName: String
        var isLoading = true
        var details: TagDetails?
        var error: String?
    }

    /// A commit-summary sheet opened from History's context menu. The sheet is
    /// shown immediately, then filled with the commit's origin branch and
    /// file-level statistics.
    struct CommitDetailState: Identifiable {
        let id = UUID()
        let commit: Commit
        /// The branch the commit was made on, not every branch containing it.
        var originBranch: String?
        var statistics: CommitStatistics?
        var isLoading = true
        var error: String?
        /// Non-fatal partial failure, e.g. branches loaded but statistics failed.
        var notice: String?
    }

    /// Project overview opened from the repository name in the toolbar.
    /// Contributors/languages and remote visibility load independently so a
    /// slow network probe never delays the local Git summary.
    struct ProjectDetailState: Identifiable {
        let id: UUID
        /// Folder / repository name resolved when the overview opens.
        var repositoryName: String
        /// Original service/repository name parsed from the Git remote.
        var repositoryServiceName: String?
        var repositoryURL: URL
        var remoteName: String?
        var remoteURL: String?
        var isLoadingSummary = true
        var summary: RepositorySummary?
        var summaryError: String?
        var isLoadingVisibility = true
        var visibility: RepositoryVisibility?
        var visibilityNoteKey: String?

        init(
            repositoryName: String,
            repositoryServiceName: String? = nil,
            repositoryURL: URL,
            remoteName: String? = nil,
            remoteURL: String? = nil
        ) {
            self.id = UUID()
            self.repositoryName = repositoryName
            self.repositoryServiceName = repositoryServiceName
            self.repositoryURL = repositoryURL
            self.remoteName = remoteName
            self.remoteURL = remoteURL
        }
    }

    /// A pending branch deletion. Local branches only require confirmation;
    /// remote branches additionally require typing the exact remote/branch name.
    struct BranchDeletionRequest: Identifiable {
        let id = UUID()
        /// Local branch names when deleting local branch(es), or empty for remote.
        let localBranchNames: [String]
        let remoteName: String?
        let remoteBranchName: String?

        init(
            localBranchNames: [String],
            remoteName: String? = nil,
            remoteBranchName: String? = nil
        ) {
            self.localBranchNames = localBranchNames
            self.remoteName = remoteName
            self.remoteBranchName = remoteBranchName
        }

        /// Remote branches require typing this full name; local branches only show it.
        var targetName: String {
            if let remoteName, let remoteBranchName {
                return "\(remoteName)/\(remoteBranchName)"
            }
            if localBranchNames.count == 1 { return localBranchNames[0] }
            return localBranchNames.joined(separator: "、")
        }

        var localBranchName: String { localBranchNames.first ?? "" }
        var isRemote: Bool { remoteName != nil }
        var isBatchLocal: Bool { remoteName == nil && localBranchNames.count > 1 }
    }

    /// A remote branch that can be deleted from a local branch's context menu.
    struct RemoteBranchTarget: Identifiable, Hashable, Sendable {
        let remoteName: String
        let branchName: String

        var id: String { "\(remoteName)/\(branchName)" }
        var displayName: String { id }
    }

    /// A transient "branch name copied" confirmation.
    struct CopyNotice: Identifiable, Equatable {
        let id = UUID()
        let branchName: String
    }

    struct UndoNotice: Identifiable, Equatable {
        let id = UUID()
        let title: String
    }

    struct MainBranchSyncRequest: Identifiable {
        let id = UUID()
        let mainBranchName: String
        let targetBranches: [String]

        init(mainBranchName: String, targetBranches: [String]) {
            self.mainBranchName = mainBranchName
            self.targetBranches = targetBranches
        }

        init(mainBranchName: String, currentBranchName: String) {
            self.init(mainBranchName: mainBranchName, targetBranches: [currentBranchName])
        }

        var currentBranchName: String { targetBranches.first ?? "" }
        var isBatch: Bool { targetBranches.count > 1 }
    }

    /// 分支右键的发布分支操作请求。
    struct ReleaseBranchRequest: Identifiable {
        enum Mode {
            case mergeToRelease
            case createRelease
        }

        let id = UUID()
        let sourceBranch: String
        let mode: Mode
        let configurationID: UUID?
    }

    /// 分支右键发布到测试环境的请求。
    struct TestEnvironmentReleaseRequest: Identifiable {
        let id = UUID()
        let sourceBranch: String
    }

    /// Pending merge code-review dialog. The sheet first lets the person
    /// confirm the source/target branches, then expands into the diff preview.
    struct MergeReviewRequest: Identifiable {
        let id = UUID()
        let source: RefInfo
        let target: RefInfo

        init(source: RefInfo, target: RefInfo) {
            self.source = source
            self.target = target
        }
    }

    struct HistoryAuthor: Identifiable, Hashable {
        let name: String
        let email: String

        var id: String { email }
        var initials: String {
            let letters = name.split(separator: " ").prefix(2).compactMap(\.first)
            return String(letters).uppercased()
        }
    }

    /// 批量同步结果中单个分支的状态。
    enum SyncResultTone: Equatable {
        case success
        case skipped
        case failure
    }

    struct SyncResultLine: Identifiable, Equatable {
        let id = UUID()
        let branch: String
        let detail: String?
        let tone: SyncResultTone
    }

    /// State for the floating sync popup. The panel stays visible after the
    /// operation so people can read Git's output and the final result.
    struct SyncState: Identifiable {
        let id = UUID()
        let operation: SyncOperation
        var heading: String
        var phase: SyncPhase
        /// Short status such as “Fetching…” or “Operation failed”.
        var message: String
        /// Latest Git progress line, or the full error on failure.
        var detail: String?
        var lines: [String] = []
        var fraction: Double?
        var results: [SyncResultLine] = []
    }

    let session: RepoSession

    @Published private(set) var snapshot: RepoSnapshot = .empty {
        didSet {
            if oldValue.statusRevision != snapshot.statusRevision {
                changePresentation = ChangePresentation(status: snapshot.status)
            }
            if oldValue.status.branch.headline != snapshot.status.branch.headline {
                // Branch switch invalidates checkbox selections of the old branch.
                selectedUnstagedPaths.removeAll()
                selectedStagedPaths.removeAll()
            }
            if oldValue.refsRevision != snapshot.refsRevision
                || oldValue.remotes != snapshot.remotes
                || oldValue.status.branch.headline != snapshot.status.branch.headline {
                sidebarPresentation = SidebarPresentation(snapshot: snapshot)
                historyReferences = HistoryReferencePresentation(snapshot: snapshot)
            }
            if oldValue.historyDataRevision != snapshot.historyDataRevision {
                self.refreshHistoryDerived()
            }
        }
    }
    @Published private(set) var changePresentation = ChangePresentation.empty
    @Published private(set) var sidebarPresentation = SidebarPresentation.empty
    @Published private(set) var historyReferences = HistoryReferencePresentation.empty
    @Published var section: Section = .changes
    @Published var selectedPath: String?
    @Published var selectedDiff: FileDiff?
    @Published private(set) var selectedDiffVersion: UInt64 = 0
    @Published var selectedDiffIsStaged = false
    /// Multi-file checkbox selection / push-after-commit live on the
    /// per-repository model so switching Changes<->History and tabs neither
    /// leaks state across repos nor drops the current repo's selection.
    @Published var selectedUnstagedPaths: Set<String> = []
    @Published var selectedStagedPaths: Set<String> = []
    @Published var pushAfterCommit = false
    @Published var selectedCommit: Commit?
    @Published var commitDetailDiffs: [FileDiff] = []
    @Published private(set) var commitDiffSummary: CommitDiffSummary = .empty
    /// Monotonic request tokens: a slow diff/commit read must never overwrite
    /// the selection the person made afterwards.
    private var diffRequestID = 0
    private var commitRequestID = 0
    private var diffLoadTask: Task<FileDiff?, Error>?
    private var commitLoadTask: Task<[FileDiff], Error>?
    private var selectedDiffIdentity = ""
    private var selectedDiffStamp: String?
    @Published var commitMessage = ""
    /// Last draft written by the local commit-message suggester. It lets a
    /// later staging refresh update its own draft while preserving any text the
    /// user edited manually.
    private var suggestedCommitMessage: String?
    private var suggestionRequestID = 0
    @Published var amendLastCommit = false
    @Published var isBusy = false
    private var busyCount = 0
    private var externalBusyCount = 0
    private var stageOperationsInFlight: Set<String> = []
    /// Worktree entries are read from Git on demand; never persisted.
    @Published private(set) var worktrees: [GitWorktree] = []
    @Published private(set) var isLoadingWorktrees = false
    @Published private(set) var worktreeError: String?
    @Published private(set) var worktreeListRevision: UInt64 = 0
    private var worktreeRefreshGeneration: UInt64 = 0
    private var scheduledWorktreeRefreshTask: Task<Void, Never>?

    private func beginBusy() {
        busyCount += 1
        if !isBusy { isBusy = true }
    }

    private func endBusy() {
        busyCount = max(0, busyCount - 1)
        if busyCount == 0 { isBusy = false }
    }

    /// Marks this tab busy while AppModel runs a shared worktree write
    /// operation on the same common Git directory. UI write controls observe
    /// `isBusy`; `hasLocalOperationInFlight` excludes these external tokens.
    func beginExternalBusy() {
        externalBusyCount += 1
        beginBusy()
    }

    func endExternalBusy() {
        externalBusyCount = max(0, externalBusyCount - 1)
        endBusy()
    }

    var hasLocalOperationInFlight: Bool {
        busyCount > externalBusyCount
    }
    /// 缓存键包含仓库路径、选中内容身份与版本号，避免全局 DiffPresentationStore 跨标签页冲突。
    var diffPresentationKey: String {
        "\(repositoryURL.path)|\(selectedDiffIdentity)|\(selectedDiffVersion)"
    }

    /// Read-only diff loading. Kept separate from `isBusy` so inspecting a
    /// file never disables staging, commit, fetch or branch actions.
    @Published private(set) var isLoadingDiff = false
    /// Read-only commit-detail loading; same non-blocking rule as diff.
    @Published private(set) var isLoadingCommit = false
    @Published private(set) var commitDetailError: String?
    @Published var errorMessage: String?
    @Published var showCommandPalette = false
    @Published var activeSyncOperation: SyncOperation?
    /// Floating popup used by Fetch/Pull/Push for live progress and results.
    @Published var syncPanel: SyncState?
    @Published var pullConfirmation: PullConfirmation?
    @Published var conflictMarkerPrompt: ConflictMarkerPrompt?
    private var activeSyncTask: Task<Void, Never>?
    private var syncGeneration: UInt64 = 0
    /// Small confirmation shown after a branch name is copied. Dismisses
    /// itself after two seconds, like the sync popup's success state.
    @Published var copyNotice: CopyNotice?
    @Published var undoNotice: UndoNotice?
    @Published var mainBranchSyncRequest: MainBranchSyncRequest?
    /// 分支右键的发布分支合并/一键创建发布弹窗状态。
    @Published var releaseBranchRequest: ReleaseBranchRequest?
    /// 分支右键发布到测试环境弹窗状态。
    @Published var testEnvironmentReleaseRequest: TestEnvironmentReleaseRequest?
    /// Merge code-review dialog state opened from the current branch's menu.
    @Published var mergeReviewRequest: MergeReviewRequest?
    private var undoNoticeTask: Task<Void, Never>?
    /// True while the sidebar is fetching every tag for “Load more” or a
    /// tag search that needs tags outside the newest-ten window.
    @Published var isLoadingAllTags = false
    /// Sheet state for the branch context-menu “分支详情” action.
    @Published var branchDetailState: BranchDetailState?
    /// In-flight branch-detail query. Dismissing the sheet cancels it so a
    /// slow repository does not keep walking history in the background.
    private var branchDetailTask: Task<Void, Never>?
    /// Tag details opened from the sidebar tag context menu.
    @Published var tagDetailState: TagDetailState?
    private var tagDetailTask: Task<Void, Never>?
    /// Sheet state for History's “提交详情” action.
    @Published var commitDetailState: CommitDetailState?
    private var commitSummaryTask: Task<Void, Never>?
    /// Overlay state for the repository/project details opened from the title.
    @Published var projectDetailState: ProjectDetailState?
    private var projectDetailSummaryTask: Task<Void, Never>?
    private var projectDetailVisibilityTask: Task<Void, Never>?
    /// Sheet state for the destructive branch-delete confirmation.
    @Published var branchDeletionRequest: BranchDeletionRequest?
    @Published var diffLayout: DiffLayout = .unified
    @Published var showWholeFile = false
    /// Sidebar branch selection (single click); checkout happens on double click.
    @Published var selectedBranchName: String?
    /// Command-click additions to the sidebar selection, used by batch Push.
    @Published var selectedBranchNames: Set<String> = []
    /// Shift-click range selection anchor for the normal multi-selection.
    @Published var branchSelectionAnchorName: String?
    /// Sidebar batch mode: local branch rows show checkboxes and the batch
    /// action bar operates on `batchSelectedBranchNames`.
    @Published var isBranchBatchSelectionActive = false
    @Published var batchSelectedBranchNames: Set<String> = []
    /// Shift-click range selection anchor while batch selection mode is active.
    @Published var branchBatchSelectionAnchorName: String?
    /// History-only filter: show commits reachable from the checked-out branch.
    @Published var historyCurrentBranchOnly = UserDefaults.standard.bool(
        forKey: "settings.historyCurrentBranchOnly"
    )
    /// Exact author email currently filtering History. Nil means all authors.
    @Published private(set) var historyAuthorEmail: String?
    @Published private(set) var historyAuthorName: String?
    /// Literal commit-message query currently filtering History. Nil means all.
    @Published private(set) var historyMessageQuery: String?
    @Published private(set) var knownHistoryAuthors: [HistoryAuthor] = []
    @Published private(set) var historyAuthors: [HistoryAuthor] = []
    private var historyCommitOIDs: Set<String> = []
    /// Guards against a slow History request overwriting a newer filter result.
    private var historyGeneration = 0
    /// Number of commits the initial History page and each “Load more” request
    /// should contain. Mirrors the preference of the same name.
    @Published private(set) var historyPageSize: Int
    @Published private(set) var isLoadingMoreHistory = false
    private var backgroundRefreshInFlight = false
    /// Pending two-second auto-dismiss for the sync popup's success state.
    private var syncAutoDismissTask: Task<Void, Never>?
    /// Pending two-second auto-dismiss for the copy confirmation.
    private var copyAutoDismissTask: Task<Void, Never>?

    init(
        session: RepoSession,
        snapshot: RepoSnapshot? = nil,
        historyPageSize: Int = HistoryPagination.defaultPageSize
    ) {
        self.session = session
        self.historyPageSize = HistoryPagination.normalized(historyPageSize)
        if let snapshot {
            self.snapshot = snapshot
        }
        self.knownHistoryAuthors = Self.authors(in: self.snapshot.commits)
        self.historyAuthors = self.knownHistoryAuthors
        self.historyCommitOIDs = Set(self.snapshot.commits.map(\.oid))
        self.changePresentation = ChangePresentation(status: self.snapshot.status)
        self.sidebarPresentation = SidebarPresentation(snapshot: self.snapshot)
        self.historyReferences = HistoryReferencePresentation(snapshot: self.snapshot)
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "settings.showWholeFile") {
            showWholeFile = true
        }
        if defaults.bool(forKey: "settings.sideBySide") {
            diffLayout = .sideBySide
        }
        if defaults.object(forKey: "settings.rememberLastMessage") as? Bool ?? true,
           let remembered = defaults.string(forKey: "settings.lastCommitMessage"),
           !remembered.isEmpty {
            commitMessage = remembered
        }
        #if DEBUG
        // UI review hook (KNOT_SNAPSHOT): open straight on History.
        if DebugFlags.string("KNOT_PREVIEW_HISTORY") == "1" {
            section = .history
        }
        #endif
    }

    var repositoryName: String { session.repository.displayName }
    /// Original repository/service name taken from the configured Git remote
    /// URL. Worktree folders such as `cf_2026_q4_056` use this to show which
    /// service the project belongs to.
    var repositoryServiceName: String? {
        RemoteRepositoryName.serviceName(in: snapshot.remotes)
    }
    var repositoryURL: URL { session.repository.rootURL }
    var branch: BranchInfo { snapshot.status.branch }
    var stagedEntries: [StatusEntry] { changePresentation.staged }
    var unstagedEntries: [StatusEntry] { changePresentation.unstaged }
    var conflicts: [StatusEntry] { changePresentation.conflicts }
    var operation: OperationState { snapshot.operation }
    /// Currently selected change is an unresolved merge conflict. Its diff is
    /// rendered as a side-by-side comparison of both index stages.
    var selectedDiffIsConflict: Bool {
        guard let selectedPath else { return false }
        return snapshot.status.entries.contains {
            $0.path == selectedPath && $0.kind == .unmerged
        }
    }

    /// Local branches that can be merged into the branch currently checked out.
    /// Nimble's Merge view excludes HEAD and remote-only refs.
    var mergeableBranches: [RefInfo] {
        snapshot.refs.filter { $0.kind == .branch && !$0.isHead }
    }
    var canCommit: Bool {
        !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !stagedEntries.isEmpty
            && conflicts.isEmpty
    }

    // MARK: - Worktree state

    var isLinkedWorktree: Bool { session.repository.isLinkedWorktree }
    var commonGitDirectoryURL: URL { session.repository.commonGitDirectoryURL }

    /// Branch name -> active worktree entry for quick occupancy checks.
    var worktreesByBranch: [String: GitWorktree] {
        var result: [String: GitWorktree] = [:]
        for worktree in worktrees where !worktree.isMissingOnDisk {
            if let branch = worktree.branchName, result[branch] == nil {
                result[branch] = worktree
            }
        }
        return result
    }

    /// Active worktree checked out on the branch. Stale/prunable registrations
    /// are ignored so a deleted worktree directory cannot leave a false
    /// occupancy badge or block switching to the branch.
    func worktree(forBranch name: String) -> GitWorktree? {
        worktrees.first(where: {
            $0.branchName == name && !$0.isMissingOnDisk
        })
    }

    /// Debounced, single-flight worktree list refresh used by watcher events.
    /// Bursts from common-dir ref changes coalesce into one debounce window
    /// and wait for an in-flight direct refresh instead of spawning duplicates.
    func scheduleWorktreeRefresh(showError: Bool = false) {
        scheduledWorktreeRefreshTask?.cancel()
        scheduledWorktreeRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self else { return }
            var waited = 0
            while self.isLoadingWorktrees && waited < 20 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled else { return }
                waited += 1
            }
            guard !Task.isCancelled else { return }
            self.scheduledWorktreeRefreshTask = nil
            await self.refreshWorktrees(showError: showError)
        }
    }

    func cancelScheduledWorktreeRefresh() {
        scheduledWorktreeRefreshTask?.cancel()
        scheduledWorktreeRefreshTask = nil
    }

    /// Refreshes the worktree list with request-generation protection: a
    /// slower earlier response never overwrites a newer list.
    func refreshWorktrees(showError: Bool = true) async {
        worktreeRefreshGeneration &+= 1
        let generation = worktreeRefreshGeneration
        if !isLoadingWorktrees { isLoadingWorktrees = true }
        do {
            let list = try await session.listWorktrees()
            guard generation == worktreeRefreshGeneration, !Task.isCancelled else { return }
            worktrees = list
            worktreeError = nil
            worktreeListRevision &+= 1
            isLoadingWorktrees = false
        } catch {
            guard generation == worktreeRefreshGeneration else { return }
            isLoadingWorktrees = false
            if showError {
                worktreeError = describe(error)
            }
        }
    }

    /// Commits rendered in History. The current-branch filter is applied by
    /// git (`log HEAD`), so the rows are already exactly what should be shown.
    var historyGraph: [CommitGraphRow] { snapshot.graph }

    /// True when the commit is reachable from a local branch but not from any
    /// remote-tracking branch, i.e. it still needs to be pushed.
    func isUnpushed(_ commit: Commit) -> Bool {
        snapshot.unpushedCommitOIDs.contains(commit.oid)
    }

    /// True when the commit is on the current branch's upstream branch but has
    /// not been pulled into the local branch yet.
    func isUnpulled(_ commit: Commit) -> Bool {
        snapshot.unpulledCommitOIDs.contains(commit.oid)
    }

    private var pullStrategy: PullStrategy {
        PullStrategy(
            rawValue: UserDefaults.standard.string(forKey: "settings.pullStrategy") ?? ""
        ) ?? .merge
    }

    private func refreshHistoryDerived() {
        let current = Self.authors(in: snapshot.commits)
        var seen = Set<String>()
        var merged: [HistoryAuthor] = []
        for author in knownHistoryAuthors + current {
            guard seen.insert(author.email).inserted else { continue }
            merged.append(author)
        }
        merged.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        knownHistoryAuthors = merged
        historyAuthors = merged
        historyCommitOIDs = Set(snapshot.commits.map(\.oid))
    }

    private static func authors(in commits: [Commit]) -> [HistoryAuthor] {
        var seen = Set<String>()
        var result: [HistoryAuthor] = []
        for commit in commits {
            guard seen.insert(commit.authorEmail).inserted else { continue }
            result.append(HistoryAuthor(name: commit.authorName, email: commit.authorEmail))
        }
        return result.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Applies an author filter through the session so "Load more" and the
    /// total continue to describe the same filtered history.
    func setHistoryAuthorFilter(_ author: HistoryAuthor?) async {
        let previousEmail = historyAuthorEmail
        let previousName = historyAuthorName
        historyGeneration += 1
        let generation = historyGeneration
        historyAuthorEmail = author?.email
        historyAuthorName = author?.name
        do {
            let refreshed = try await session.setHistoryAuthorFilter(author?.email)
            guard generation == historyGeneration else { return }
            snapshot = refreshed
            reconcileHistorySelection()
        } catch {
            if self.isCancellation(error) {
                if generation == historyGeneration {
                    historyAuthorEmail = previousEmail
                    historyAuthorName = previousName
                }
                return
            }
            guard generation == historyGeneration else { return }
            historyAuthorEmail = previousEmail
            historyAuthorName = previousName
            _ = try? await session.setHistoryAuthorFilter(previousEmail)
            errorMessage = describe(error)
        }
    }

    /// Applies a commit-message search through the session so paging and the
    /// total counter continue to describe the same filtered history.
    func setHistoryMessageQuery(_ query: String?) async {
        let normalized = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (normalized?.isEmpty == false) ? normalized : nil
        guard value != historyMessageQuery else { return }
        let previous = historyMessageQuery
        historyGeneration += 1
        let generation = historyGeneration
        historyMessageQuery = value
        do {
            let refreshed = try await session.setHistoryMessageQuery(value)
            guard generation == historyGeneration else { return }
            snapshot = refreshed
            reconcileHistorySelection()
        } catch {
            if self.isCancellation(error) {
                if generation == historyGeneration {
                    historyMessageQuery = previous
                }
                return
            }
            guard generation == historyGeneration else { return }
            historyMessageQuery = previous
            _ = try? await session.setHistoryMessageQuery(previous)
            errorMessage = describe(error)
        }
    }

    /// Applies a new page-size preference immediately, resizing History back
    /// to the first page. The next “Load more” then adds this many commits.
    func setHistoryPageSize(_ size: Int) async {
        let normalized = HistoryPagination.normalized(size)
        let previous = historyPageSize
        historyGeneration += 1
        let generation = historyGeneration
        historyPageSize = normalized
        isLoadingMoreHistory = false
        do {
            let refreshed = try await session.setCommitLimit(normalized)
            guard generation == historyGeneration else { return }
            snapshot = refreshed
            reconcileBranchSelection()
            reconcileHistorySelection()
            if let commit = selectedCommit {
                await loadCommit(commit)
            }
        } catch {
            if self.isCancellation(error) {
                if generation == historyGeneration {
                    historyPageSize = previous
                }
                return
            }
            guard generation == historyGeneration else { return }
            historyPageSize = previous
            errorMessage = describe(error)
        }
    }

    /// Appends one older page of commits. The scroll position is preserved
    /// because the existing rows stay in place; only the graph is re-laid out
    /// over the larger window.
    func loadMoreHistory() async {
        guard snapshot.hasMoreCommits, !isLoadingMoreHistory else { return }
        let generation = historyGeneration
        isLoadingMoreHistory = true
        defer { isLoadingMoreHistory = false }

        do {
            let refreshed = try await session.loadMoreCommits(pageSize: historyPageSize)
            guard generation == historyGeneration else { return }
            snapshot = refreshed
            reconcileBranchSelection()
            reconcileHistorySelection()
        } catch {
            guard generation == historyGeneration else { return }
            errorMessage = describe(error)
        }
    }

    /// Toggles the History filter. The whole page is re-read from git so the
    /// list is not limited to whichever commits happened to be loaded.
    func setHistoryCurrentBranchOnly(_ enabled: Bool) async {
        guard enabled != historyCurrentBranchOnly else { return }
        let previous = historyCurrentBranchOnly
        historyGeneration += 1
        let generation = historyGeneration
        historyCurrentBranchOnly = enabled
        UserDefaults.standard.set(enabled, forKey: "settings.historyCurrentBranchOnly")
        do {
            let refreshed = try await session.setHistoryCurrentBranchOnly(enabled)
            guard generation == historyGeneration else { return }
            snapshot = refreshed
            reconcileHistorySelection()
        } catch {
            if self.isCancellation(error) {
                if generation == historyGeneration {
                    historyCurrentBranchOnly = previous
                    UserDefaults.standard.set(previous, forKey: "settings.historyCurrentBranchOnly")
                }
                return
            }
            guard generation == historyGeneration else { return }
            historyCurrentBranchOnly = previous
            UserDefaults.standard.set(previous, forKey: "settings.historyCurrentBranchOnly")
            // Restore the session filter too; the next refresh must not keep
            // the filter the UI just rejected.
            _ = try? await session.setHistoryCurrentBranchOnly(previous)
            errorMessage = describe(error)
        }
    }

    private func reconcileHistorySelection() {
        guard let commit = selectedCommit else { return }
        if !historyCommitOIDs.contains(commit.oid) {
            clearCommitSelection()
        }
    }

    /// Drops the selected diff and resets its side/version bookkeeping. Also
    /// cancels an in-flight diff read so it cannot restore the stale content.
    private func clearSelectedDiffSelection() {
        diffRequestID &+= 1
        diffLoadTask?.cancel()
        diffLoadTask = nil
        isLoadingDiff = false
        selectedDiff = nil
        selectedPath = nil
        selectedDiffIsStaged = false
        selectedDiffIdentity = ""
        selectedDiffStamp = nil
    }

    /// Shared post-mutation coordinator: keeps branch/history selections valid,
    /// drops a vanished selected path, flips the visible side if its side no
    /// longer exists, and reloads the diff when the file remains.
    private func reconcileSelectionAfterMutation() async {
        reconcileBranchSelection()
        reconcileHistorySelection()
        guard let path = selectedPath else { return }
        guard let entry = snapshot.status.entries.first(where: { $0.path == path }) else {
            clearSelectedDiffSelection()
            return
        }
        if selectedDiffIsStaged && !entry.isStaged && entry.isUnstaged {
            selectedDiffIsStaged = false
        } else if !selectedDiffIsStaged && !entry.isUnstaged && entry.isStaged {
            selectedDiffIsStaged = true
        }
        await loadDiff(path: path, isStaged: selectedDiffIsStaged)
    }

    // MARK: - Refresh

    func refresh(showError: Bool = true) async {
        do {
            let refreshed = try await session.refresh()
            snapshot = refreshed
            reconcileBranchSelection()
            reconcileHistorySelection()
            if let path = selectedPath {
                await loadDiff(path: path, isStaged: selectedDiffIsStaged)
            }
            if let commit = selectedCommit {
                await loadCommit(commit)
            }
        } catch {
            guard !self.isCancellation(error) else { return }
            if showError { errorMessage = describe(error) }
        }
    }

    /// Fast filesystem-triggered refresh: only `git status` is re-read and the
    /// snapshot is published immediately. HEAD/upstream changes promote this
    /// to a full refresh automatically inside `RepoSession`.
    func refreshStatus(showError: Bool = false) async {
        let previousStamp = selectedDiffStamp
        do {
            let result = try await session.refreshStatus()
            snapshot = result.snapshot
            reconcileBranchSelection()
            reconcileHistorySelection()
            if let path = selectedPath {
                // Watcher events fire for every file in the workspace. Only
                // re-run git diff for the selected path when its status or
                // working-tree/index stamp actually changed, unless a full
                // refresh moved HEAD.
                let stamp = await self.currentSelectedDiffStamp(
                    path: path,
                    isStaged: selectedDiffIsStaged
                )
                guard !Task.isCancelled else { return }
                if result.refreshedFully || stamp != previousStamp {
                    await loadDiff(path: path, isStaged: selectedDiffIsStaged)
                }
            }
            if result.refreshedFully, let commit = selectedCommit {
                await loadCommit(commit)
            }
        } catch {
            guard !self.isCancellation(error) else { return }
            if showError { errorMessage = describe(error) }
        }
    }

    /// Watcher-driven lightweight refresh. Metadata-only updates avoid reloading
    /// the History window; a full history update (HEAD/ref change) still
    /// reloads the selected diff/commit because its base may have moved.
    func refreshMetadata(showError: Bool = false) async {
        let previousHistory = snapshot.historyDataRevision
        let previousStatus = snapshot.statusRevision
        do {
            let refreshed = try await session.refreshMetadata()
            snapshot = refreshed
            reconcileBranchSelection()
            reconcileHistorySelection()
            if refreshed.historyDataRevision != previousHistory
                || refreshed.statusRevision != previousStatus {
                if let path = selectedPath {
                    await loadDiff(path: path, isStaged: selectedDiffIsStaged)
                }
                if refreshed.historyDataRevision != previousHistory,
                   let commit = selectedCommit {
                    await loadCommit(commit)
                }
            }
        } catch {
            guard !self.isCancellation(error) else { return }
            if showError { errorMessage = describe(error) }
        }
    }

    /// Cancellation from a superseded background refresh is expected and must
    /// never surface as a user-facing error alert.
    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let gitError = error as? GitError, case .cancelled = gitError { return true }
        return false
    }

    /// Quiet timer refresh used by the repository window. It fetches remote
    /// refs when possible so every branch's ahead/behind counts can update,
    /// then publishes one snapshot. Failures are intentionally silent; the
    /// normal Fetch button remains the place for visible error reporting.
    func periodicRefresh() async {
        guard !isBusy, !backgroundRefreshInFlight else { return }
        backgroundRefreshInFlight = true
        defer { backgroundRefreshInFlight = false }

        let refreshed: RepoSnapshot
        if snapshot.remotes.isEmpty {
            guard let local = try? await session.refreshMetadata() else { return }
            refreshed = local
        } else {
            do {
                refreshed = try await session.fetch()
            } catch {
                guard !Task.isCancelled else { return }
                if let local = try? await session.refreshMetadata() {
                    refreshed = local
                } else if let statusOnly = try? await session.refreshStatus() {
                    refreshed = statusOnly.snapshot
                } else {
                    return
                }
            }
        }
        guard !Task.isCancelled else { return }

        snapshot = refreshed
        reconcileBranchSelection()
        reconcileHistorySelection()
        await refreshWorktrees(showError: false)
    }

    // MARK: - Selection

    func select(path: String, isStaged: Bool) async {
        commitRequestID &+= 1
        commitLoadTask?.cancel()
        commitLoadTask = nil
        isLoadingCommit = false
        selectedPath = path
        selectedDiffIsStaged = isStaged
        selectedCommit = nil
        self.clearCommitDetailDiff()
        commitDetailError = nil
        selectedDiff = nil
        await loadDiff(path: path, isStaged: isStaged)
    }

    func selectCommit(_ commit: Commit) async {
        diffRequestID &+= 1
        diffLoadTask?.cancel()
        diffLoadTask = nil
        isLoadingDiff = false
        selectedCommit = commit
        selectedDiff = nil
        selectedPath = nil
        selectedDiffIdentity = ""
        selectedDiffStamp = nil
        self.clearCommitDetailDiff()
        commitDetailError = nil
        await loadCommit(commit)
    }

    /// Collapse the commit drawer without changing the selected file.
    func clearCommitSelection() {
        selectedCommit = nil
        self.clearCommitDetailDiff()
        commitDetailError = nil
        commitRequestID &+= 1
        commitLoadTask?.cancel()
        commitLoadTask = nil
        isLoadingCommit = false
    }

    private func clearCommitDetailDiff() {
        commitDetailDiffs = []
        commitDiffSummary = .empty
    }

    /// Loads text content for a read-only Markdown preview at the requested
    /// snapshot (working tree, index or commit). `nil` means the file does not
    /// exist in that snapshot.
    func loadFileText(path: String, source: FileContentSource) async throws -> String? {
        try await session.repository.textFile(path: path, source: source)
    }

    /// Reads a working-tree file without an async hop so an unstaged Markdown
    /// preview renders on first frame instead of flashing a loading spinner.
    func loadWorkingTreeTextSync(path: String) throws -> String? {
        try session.repository.workingTreeTextFile(path: path)
    }

    private func loadDiff(path: String, isStaged: Bool) async {
        diffRequestID &+= 1
        let requestID = diffRequestID
        diffLoadTask?.cancel()
        isLoadingDiff = true
        defer {
            if requestID == diffRequestID { isLoadingDiff = false }
        }
        let entry = snapshot.status.entries.first { $0.path == path }
        let repository = session.repository
        let contextLines = showWholeFile ? 100_000 : 3
        let task = Task<FileDiff?, Error> {
            if let entry, entry.kind == .unmerged {
                return try await repository.conflictDiff(path: path)
            } else if let entry, entry.kind == .untracked {
                return try await repository.diffUntracked(file: path)
            } else if isStaged {
                return try await repository.diffStaged(path: path, contextLines: contextLines).first
            } else {
                return try await repository.diffWorkingTree(path: path, contextLines: contextLines).first
            }
        }
        diffLoadTask = task
        do {
            let diff = try await task.value
            guard !Task.isCancelled, requestID == diffRequestID else { return }
            diffLoadTask = nil
            let identity = "\(path)|\(isStaged)"
            let stamp = await self.currentSelectedDiffStamp(path: path, isStaged: isStaged)
            guard !Task.isCancelled, requestID == diffRequestID else { return }
            if diff == selectedDiff, identity == selectedDiffIdentity {
                selectedDiffStamp = stamp
                return
            }
            selectedDiffIdentity = identity
            selectedDiffStamp = stamp
            selectedDiffVersion &+= 1
            selectedDiff = diff
        } catch {
            if requestID == diffRequestID {
                diffLoadTask = nil
            }
            guard !self.isCancellation(error) else { return }
            guard requestID == diffRequestID else { return }
            errorMessage = describe(error)
        }
    }

    /// Cheap change stamp for the selected change. Used to avoid re-running
    /// git diff on watcher events for unrelated files.
    private func currentSelectedDiffStamp(path: String, isStaged: Bool) async -> String {
        let entry = snapshot.status.entries.first { $0.path == path }
        let statusPart: String
        if let entry {
            statusPart = "\(entry.kind.rawValue):\(entry.indexStatus):\(entry.workTreeStatus):\(entry.isConflict):\(isStaged)"
        } else {
            statusPart = "missing:\(isStaged)"
        }
        let repository = session.repository
        let indexURL = repository.gitDirectoryURL.appendingPathComponent("index")
        let workingURL = repository.rootURL.appendingPathComponent(path)
        return await Task.detached(priority: .utility) {
            "\(statusPart)|idx:\(Self.fileStamp(indexURL))|wt:\(Self.fileStamp(workingURL))"
        }.value
    }

    nonisolated private static func fileStamp(_ url: URL) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return "missing"
        }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return "\(modified)-\(size)"
    }

    private func loadCommit(_ commit: Commit) async {
        commitRequestID &+= 1
        let requestID = commitRequestID
        commitLoadTask?.cancel()
        isLoadingCommit = true
        defer {
            if requestID == commitRequestID { isLoadingCommit = false }
        }
        let repository = session.repository
        let task = Task<[FileDiff], Error> {
            try await repository.diff(commit: commit.oid)
        }
        commitLoadTask = task
        do {
            let diffs = try await task.value
            guard !Task.isCancelled, requestID == commitRequestID else { return }
            commitLoadTask = nil
            let summary = await Task.detached(priority: .userInitiated) {
                CommitDiffSummary(files: diffs)
            }.value
            guard !Task.isCancelled, requestID == commitRequestID else { return }
            commitDetailDiffs = diffs
            commitDiffSummary = summary
            commitDetailError = nil
        } catch {
            if requestID == commitRequestID {
                commitLoadTask = nil
            }
            guard !self.isCancellation(error) else { return }
            guard requestID == commitRequestID else { return }
            self.clearCommitDetailDiff()
            commitDetailError = describe(error)
        }
    }

    // MARK: - Branch selection

    func selectBranch(
        _ name: String,
        extendingRange: Bool = false,
        orderedNames: [String] = []
    ) {
        if extendingRange,
           let anchor = branchSelectionAnchorName,
           let range = Self.branchRange(from: anchor, to: name, orderedNames: orderedNames) {
            selectedBranchNames.formUnion(range)
            selectedBranchName = name
            return
        }
        selectedBranchName = name
        selectedBranchNames = [name]
        branchSelectionAnchorName = name
    }

    /// Command-click toggles a branch in the current selection. The last
    /// clicked branch remains the primary selection for single-branch actions.
    func toggleBranchSelection(_ name: String, orderedNames: [String] = []) {
        if selectedBranchNames.contains(name) {
            selectedBranchNames.remove(name)
            if selectedBranchName == name {
                selectedBranchName = selectedBranchNames.sorted().first
            }
            if branchSelectionAnchorName == name {
                branchSelectionAnchorName = selectedBranchNames.sorted().first
            }
        } else {
            selectedBranchNames.insert(name)
            selectedBranchName = name
            branchSelectionAnchorName = name
        }
    }

    func setBranchBatchSelectionActive(_ active: Bool) {
        guard isBranchBatchSelectionActive != active else { return }
        isBranchBatchSelectionActive = active
        batchSelectedBranchNames.removeAll()
        branchBatchSelectionAnchorName = nil
    }

    func toggleBranchBatchSelection(
        _ name: String,
        extendingRange: Bool = false,
        orderedNames: [String] = []
    ) {
        guard snapshot.refs.contains(where: { $0.kind == .branch && $0.shortName == name }) else {
            return
        }
        if extendingRange,
           let anchor = branchBatchSelectionAnchorName,
           let range = Self.branchRange(from: anchor, to: name, orderedNames: orderedNames) {
            batchSelectedBranchNames.formUnion(range)
            return
        }
        if batchSelectedBranchNames.contains(name) {
            batchSelectedBranchNames.remove(name)
            if branchBatchSelectionAnchorName == name {
                branchBatchSelectionAnchorName = batchSelectedBranchNames.sorted().first
            }
        } else {
            batchSelectedBranchNames.insert(name)
            branchBatchSelectionAnchorName = name
        }
    }

    private static func branchRange(
        from anchor: String,
        to target: String,
        orderedNames: [String]
    ) -> [String]? {
        guard !orderedNames.isEmpty,
              let start = orderedNames.firstIndex(of: anchor),
              let end = orderedNames.firstIndex(of: target) else {
            return nil
        }
        let bounds = start <= end ? start...end : end...start
        return Array(orderedNames[bounds])
    }

    func toggleSelectAllBranchBatchSelection() {
        let names = Set(snapshot.refs.filter { $0.kind == .branch }.map(\.shortName))
        guard !names.isEmpty else { return }
        if names.isSubset(of: batchSelectedBranchNames) {
            batchSelectedBranchNames.removeAll()
            branchBatchSelectionAnchorName = nil
        } else {
            batchSelectedBranchNames = names
            branchBatchSelectionAnchorName = names.sorted().first
        }
    }

    func reconcileBatchBranchSelection() {
        let localNames = Set(snapshot.refs.filter { $0.kind == .branch }.map(\.shortName))
        batchSelectedBranchNames.formIntersection(localNames)
        if let anchor = branchBatchSelectionAnchorName, !localNames.contains(anchor) {
            branchBatchSelectionAnchorName = nil
        }
    }

    /// A right-click acts on the whole multi-selection only when the clicked
    /// row is part of it; otherwise it behaves like a normal single-row menu.
    func branchContextSelection(for name: String) -> [String] {
        if selectedBranchNames.contains(name), selectedBranchNames.count > 1 {
            return selectedBranchNames.sorted()
        }
        return [name]
    }

    private func reconcileBranchSelection() {
        let localNames = snapshot.refs.filter { $0.kind == .branch }.map(\.shortName)
        selectedBranchNames.formIntersection(Set(localNames))
        batchSelectedBranchNames.formIntersection(Set(localNames))
        if let anchor = branchSelectionAnchorName, !localNames.contains(anchor) {
            branchSelectionAnchorName = nil
        }
        if let anchor = branchBatchSelectionAnchorName, !localNames.contains(anchor) {
            branchBatchSelectionAnchorName = nil
        }
        if selectedBranchNames.isEmpty {
            let fallback = snapshot.status.branch.headline.flatMap { localNames.contains($0) ? $0 : nil }
                ?? localNames.first
            if let fallback {
                selectedBranchNames = [fallback]
                selectedBranchName = fallback
            } else {
                selectedBranchName = nil
            }
        } else if selectedBranchName.map({ !selectedBranchNames.contains($0) }) ?? true {
            selectedBranchName = selectedBranchNames.sorted().first
        }
    }

    // MARK: - Staging from checkboxes

    /// Rebuilds a draft commit message from the currently staged files when
    /// the composer is empty or still contains the previous suggestion.
    private func refreshSuggestedCommitMessage() async {
        suggestionRequestID &+= 1
        let requestID = suggestionRequestID
        let staged = stagedEntries
        if staged.isEmpty {
            if commitMessage == suggestedCommitMessage {
                commitMessage = ""
            }
            suggestedCommitMessage = nil
            return
        }
        // If the user typed their own message, skip the expensive staged diff
        // entirely until the composer is cleared.
        let currentBefore = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentBefore.isEmpty {
            guard let previous = suggestedCommitMessage, currentBefore == previous else { return }
        }
        let diffs = (try? await session.repository.diffStaged(contextLines: 0)) ?? []
        guard requestID == suggestionRequestID, !Task.isCancelled else { return }
        let suggestion = CommitMessageSuggester.suggest(staged: staged, diffs: diffs)
        let current = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current.isEmpty || current == suggestedCommitMessage else { return }
        if suggestion.isEmpty {
            if current == suggestedCommitMessage { commitMessage = "" }
            suggestedCommitMessage = nil
        } else {
            commitMessage = suggestion
            suggestedCommitMessage = suggestion
        }
    }

    var allChangesStaged: Bool {
        !stagedEntries.isEmpty && unstagedEntries.isEmpty
    }

    /// Shared conflict-marker precheck. Both the main staging flow and the
    /// menu bar Quick Commit panel must call this before staging; scanning
    /// happens off the main actor so large files never block the UI.
    func stageConflictPrecheck(path: String) async -> StageConflictPrecheck {
        let url = repositoryURL.appendingPathComponent(path)
        let scanTask = Task.detached(priority: .userInitiated) {
            ConflictMarkerScanner.scan(url: url)
        }
        let scanResult = await withTaskCancellationHandler {
            await scanTask.value
        } onCancel: {
            scanTask.cancel()
        }
        return self.conflictPrecheckResult(for: scanResult)
    }

    private func conflictPrecheckResult(
        for scanResult: ConflictMarkerScanner.Result
    ) -> StageConflictPrecheck {
        switch scanResult {
        case .markersFound(let line, _):
            return .needsConfirmation(
                message: L10n.tFormat("文件第 %d 行仍包含冲突标记，是否仍然标记为已解决？", line)
            )
        case .unknown(let reason):
            return .needsConfirmation(message: reason)
        case .clean, .binary, .missing:
            return .allowed
        }
    }

    func toggleStage(_ entry: StatusEntry) async {
        guard !isBusy, !stageOperationsInFlight.contains(entry.path) else { return }
        stageOperationsInFlight.insert(entry.path)
        self.beginBusy()
        defer {
            stageOperationsInFlight.remove(entry.path)
            self.endBusy()
        }
        if entry.kind == .unmerged && !entry.isStaged {
            let precheck = await self.stageConflictPrecheck(path: entry.path)
            if case .needsConfirmation(let message) = precheck {
                conflictMarkerPrompt = ConflictMarkerPrompt(
                    entry: entry,
                    message: message
                )
                return
            }
        }
        await applyStageToggle(entry)
    }

    /// Menu-bar staging entry point. Unmerged files and files that still
    /// contain conflict markers are not staged here; the panel directs the
    /// user back to the main window instead of bypassing safety checks.
    func quickToggleStage(_ entry: StatusEntry) async -> QuickStageOutcome {
        guard !isBusy, !stageOperationsInFlight.contains(entry.path) else {
            return .failed(L10n.t("当前有操作正在进行，请稍后再试。"))
        }
        // Hold the busy scope across the marker scan and the stage mutation,
        // matching the main Changes flow so no other Git operation can change
        // the index or worktree while the precheck result is in flight.
        stageOperationsInFlight.insert(entry.path)
        self.beginBusy()
        defer {
            stageOperationsInFlight.remove(entry.path)
            self.endBusy()
        }
        if !entry.isStaged {
            let precheck = await self.stageConflictPrecheck(path: entry.path)
            if case .needsConfirmation(let message) = precheck {
                return .needsMainWindow(message)
            }
            if entry.kind == .unmerged {
                return .needsMainWindow(L10n.t("冲突文件请回到主窗口确认解决状态。"))
            }
        }
        do {
            let refreshed = try await session.stage(paths: [entry.path])
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            await refreshSuggestedCommitMessage()
            return .completed
        } catch {
            await adoptConflictFailure()
            return .failed(describe(error))
        }
    }

    /// Menu-bar "stage all": refuses to mass-stage when conflicts exist or any
    /// unstaged file still contains conflict markers.
    func quickStageAll() async -> QuickStageOutcome {
        guard !isBusy else {
            return .failed(L10n.t("当前有操作正在进行，请稍后再试。"))
        }
        guard conflicts.isEmpty else {
            return .needsMainWindow(L10n.t("请先回到主窗口解决冲突文件。"))
        }
        let paths = unstagedEntries.map(\.path)
        guard !paths.isEmpty else { return .completed }
        // Keep the busy scope across the whole precheck so the snapshot and
        // paths cannot be changed by another operation while scanning.
        self.beginBusy()
        defer { self.endBusy() }
        let repositoryURL = self.repositoryURL
        let scanTask = Task.detached(priority: .userInitiated) { () -> BulkConflictCheckOutcome in
            for path in paths {
                guard !Task.isCancelled else { return .cancelled }
                let result = ConflictMarkerScanner.scan(
                    url: repositoryURL.appendingPathComponent(path)
                )
                switch result {
                case .clean, .binary, .missing:
                    continue
                case .markersFound, .unknown:
                    return .conflict(path: path, result: result)
                }
            }
            return .allowed
        }
        let bulkResult = await withTaskCancellationHandler {
            await scanTask.value
        } onCancel: {
            scanTask.cancel()
        }
        switch bulkResult {
        case .cancelled:
            return .failed(L10n.t("操作已取消"))
        case .conflict(_, let result):
            if case .needsConfirmation(let message) = self.conflictPrecheckResult(for: result) {
                return .needsMainWindow(message)
            }
        case .allowed:
            break
        }
        do {
            let refreshed = try await session.stage(paths: paths)
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            await refreshSuggestedCommitMessage()
            return .completed
        } catch {
            await adoptConflictFailure()
            return .failed(describe(error))
        }
    }

    /// Menu-bar "unstage all" shares the same busy semantics without scanning.
    func quickUnstageAll() async -> QuickStageOutcome {
        guard !isBusy else {
            return .failed(L10n.t("当前有操作正在进行，请稍后再试。"))
        }
        let paths = stagedEntries.map(\.path)
        guard !paths.isEmpty else { return .completed }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let refreshed = try await session.unstage(paths: paths)
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            await refreshSuggestedCommitMessage()
            return .completed
        } catch {
            return .failed(describe(error))
        }
    }

    func confirmMarkConflictResolved() async {
        guard let prompt = conflictMarkerPrompt else { return }
        conflictMarkerPrompt = nil
        guard !isBusy, !stageOperationsInFlight.contains(prompt.entry.path) else { return }
        stageOperationsInFlight.insert(prompt.entry.path)
        self.beginBusy()
        defer {
            stageOperationsInFlight.remove(prompt.entry.path)
            self.endBusy()
        }
        await applyStageToggle(prompt.entry)
    }

    func dismissConflictMarkerPrompt() {
        conflictMarkerPrompt = nil
    }

    private func applyStageToggle(_ entry: StatusEntry) async {
        do {
            let refreshed = entry.isStaged
                ? try await session.unstage(paths: [entry.path])
                : try await session.stage(paths: [entry.path])
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            await refreshSuggestedCommitMessage()
        } catch {
            await adoptConflictFailure()
            errorMessage = describe(error)
        }
    }

    func resolveConflict(entry: StatusEntry, side: ConflictSide) async {
        await performConflictMutation(paths: [entry.path], clearSelection: false) {
            try await session.resolveConflicts(paths: [entry.path], side: side)
        }
    }

    /// 将 AI 生成的完整冲突解决内容写回工作区并暂存该文件。
    /// 返回 false 时 errorMessage 包含拒绝原因或写入失败信息。
    @discardableResult
    func applyResolvedConflict(path: String, content: String) async -> Bool {
        guard !isBusy else { return false }
        let root = repositoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let fileURL = root.appendingPathComponent(path).standardizedFileURL
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.split(separator: "/").contains(".."),
              fileURL.path.hasPrefix(root.path + "/") else {
            errorMessage = L10n.t("冲突文件路径无效。")
            return false
        }
        guard !ConflictMarkerScanner.containsMarkers(in: content) else {
            errorMessage = L10n.t("AI 建议中仍包含冲突标记，请修改后再应用。")
            return false
        }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            let refreshed = try await session.stage(paths: [path])
            snapshot = refreshed
            if selectedPath == path {
                clearSelectedDiffSelection()
            }
            await reconcileSelectionAfterMutation()
            await refreshSuggestedCommitMessage()
            errorMessage = nil
            return true
        } catch {
            errorMessage = describe(error)
            return false
        }
    }


    func continueOperation() async {
        await performConflictMutation(paths: nil, clearSelection: true) {
            try await session.continueOperation()
        }
    }

    func abortOperation() async {
        await performConflictMutation(paths: nil, clearSelection: true) {
            try await session.abortOperation()
        }
    }

    func openConflictInEditor(path: String) {
        let url = repositoryURL.appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            errorMessage = L10n.t("文件不存在或已被删除，请使用“保留当前/传入版本”。")
        }
    }

    private func performConflictMutation(
        paths: [String]?,
        clearSelection: Bool,
        _ operation: () async throws -> RepoSnapshot
    ) async {
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let refreshed = try await operation()
            snapshot = refreshed
            if clearSelection || (selectedPath.map { paths?.contains($0) ?? false } ?? false) {
                clearSelectedDiffSelection()
            }
            await reconcileSelectionAfterMutation()
            errorMessage = nil
        } catch {
            await adoptConflictFailure()
            errorMessage = describe(error)
        }
    }

    private func adoptConflictFailure() async {
        let latest = await session.currentSnapshot()
        guard latest.snapshotRevision >= snapshot.snapshotRevision else { return }
        snapshot = latest
        await reconcileSelectionAfterMutation()
    }

    func discardAllChanges() async {
        let paths = unstagedEntries.map(\.path)
        guard !paths.isEmpty else { return }
        let ok = await perform { try await session.discard(paths: paths) }
        guard ok else { return }
        clearSelectedDiffSelection()
        await refreshUndoNotice()
    }

    func toggleAllStaged() async {
        if allChangesStaged {
            await unstageAll()
        } else {
            await stageAll()
        }
    }

    func discard(entry: StatusEntry) async {
        guard !isBusy else { return }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            snapshot = try await session.discard(paths: [entry.path])
            if selectedPath == entry.path { clearSelectedDiffSelection() }
            await reconcileSelectionAfterMutation()
            await refreshUndoNotice()
        } catch {
            errorMessage = describe(error)
        }
    }

    /// Discards unstaged work-tree changes for a multi-file selection. The
    /// selected diff is cleared when its path was part of the discarded set.
    @discardableResult
    func discard(paths: [String]) async -> Bool {
        guard !paths.isEmpty else { return false }
        let selectedDiscarded = selectedPath.map { paths.contains($0) } ?? false
        let ok = await perform { try await session.discard(paths: paths) }
        guard ok else { return false }
        if selectedDiscarded {
            clearSelectedDiffSelection()
        }
        await refreshUndoNotice()
        return true
    }

    // MARK: - Diff presentation

    func toggleDiffLayout() {
        diffLayout = diffLayout == .unified ? .sideBySide : .unified
        UserDefaults.standard.set(diffLayout == .sideBySide, forKey: "settings.sideBySide")
    }

    /// Settings writes these two values through `@AppStorage`; an open
    /// repository otherwise keeps the values captured in `init` until it is
    /// reopened. Apply them to the active tab immediately.
    func applyDiffPreferences() async {
        let defaults = UserDefaults.standard
        let sideBySide = defaults.bool(forKey: "settings.sideBySide")
        diffLayout = sideBySide ? .sideBySide : .unified

        let wholeFile = defaults.bool(forKey: "settings.showWholeFile")
        guard wholeFile != showWholeFile else { return }
        showWholeFile = wholeFile
        if let path = selectedPath {
            await loadDiff(path: path, isStaged: selectedDiffIsStaged)
        }
    }

    func toggleWholeFile() async {
        showWholeFile.toggle()
        UserDefaults.standard.set(showWholeFile, forKey: "settings.showWholeFile")
        if let path = selectedPath {
            await loadDiff(path: path, isStaged: selectedDiffIsStaged)
        }
    }

    // MARK: - File / hunk actions

    func stageSelected() async {
        guard let path = selectedPath else { return }
        guard await perform({ try await session.stage(paths: [path]) }) else { return }
        await refreshSuggestedCommitMessage()
    }

    func unstageSelected() async {
        guard let path = selectedPath else { return }
        guard await perform({ try await session.unstage(paths: [path]) }) else { return }
        await refreshSuggestedCommitMessage()
    }

    func discardSelected() async {
        guard let path = selectedPath else { return }
        let ok = await perform { try await session.discard(paths: [path]) }
        guard ok else { return }
        clearSelectedDiffSelection()
        await refreshUndoNotice()
    }

    func stageAll() async {
        let paths = unstagedEntries.map(\.path)
        guard !paths.isEmpty else { return }
        await perform { try await session.stage(paths: paths) }
        await refreshSuggestedCommitMessage()
    }

    func unstageAll() async {
        let paths = stagedEntries.map(\.path)
        guard !paths.isEmpty else { return }
        await perform { try await session.unstage(paths: paths) }
        await refreshSuggestedCommitMessage()
    }

    /// Stage or unstage a multi-file selection made with the Changes list
    /// checkboxes. The selected diff is reloaded on the side it moved to so the
    /// detail pane never keeps showing the opposite index state.
    @discardableResult
    func stage(paths: [String]) async -> Bool {
        guard !paths.isEmpty else { return false }
        let ok = await perform { try await session.stage(paths: paths) }
        if ok { await refreshSuggestedCommitMessage() }
        return ok
    }

    @discardableResult
    func unstage(paths: [String]) async -> Bool {
        guard !paths.isEmpty else { return false }
        let ok = await perform { try await session.unstage(paths: paths) }
        if ok { await refreshSuggestedCommitMessage() }
        return ok
    }

    func stage(hunk: DiffHunk, in file: FileDiff) async {
        guard !selectedDiffIsStaged else { return }
        guard await perform({ try await session.stage(hunk: hunk, in: file) }) else { return }
        await refreshSuggestedCommitMessage()
    }

    func unstage(hunk: DiffHunk, in file: FileDiff) async {
        guard selectedDiffIsStaged else { return }
        guard await perform({ try await session.unstage(hunk: hunk, in: file) }) else { return }
        await refreshSuggestedCommitMessage()
    }

    func discard(hunk: DiffHunk, in file: FileDiff) async {
        guard !selectedDiffIsStaged, !isBusy else { return }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            snapshot = try await session.discard(hunk: hunk, in: file)
            await reconcileSelectionAfterMutation()
            await refreshUndoNotice()
        } catch {
            errorMessage = describe(error)
        }
    }

    // MARK: - Commit / sync / branches

    /// Shared commit step used by both the main Commit button and the menu
    /// bar Quick Commit flow. Callers own the busy scope and error channel.
    private func commitStep(message: String) async -> CommitStepResult {
        do {
            let outcome = try await session.commitOutcome(
                message: message,
                amend: amendLastCommit
            )
            if let refreshed = outcome.snapshot {
                snapshot = refreshed
                reconcileBranchSelection()
                reconcileHistorySelection()
            }
            if UserDefaults.standard.object(forKey: "settings.rememberLastMessage") as? Bool ?? true {
                UserDefaults.standard.set(message, forKey: "settings.lastCommitMessage")
            } else {
                UserDefaults.standard.removeObject(forKey: "settings.lastCommitMessage")
            }
            commitMessage = ""
            suggestedCommitMessage = nil
            amendLastCommit = false
            clearSelectedDiffSelection()
            reconcileHistorySelection()
            let warning = outcome.refreshError.map {
                L10n.tFormat(
                    "提交已创建，但界面刷新失败：%@",
                    SecretRedactor.redact($0)
                )
            }
            return CommitStepResult(
                committed: outcome.committed,
                oid: outcome.oid,
                errorMessage: outcome.committed ? nil : L10n.t("提交失败"),
                refreshWarning: warning
            )
        } catch {
            return CommitStepResult(
                committed: false,
                oid: nil,
                errorMessage: describe(error),
                refreshWarning: nil
            )
        }
    }

    @discardableResult
    func commit() async -> Bool {
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !isBusy else { return false }
        guard conflicts.isEmpty else {
            errorMessage = L10n.t("请先解决所有冲突文件再提交。")
            return false
        }
        self.beginBusy()
        defer { self.endBusy() }
        let result = await self.commitStep(message: message)
        guard result.committed else {
            errorMessage = result.errorMessage
            return false
        }
        errorMessage = result.refreshWarning
        return true
    }

    /// Menu bar Quick Commit in one busy scope covering commit and optional
    /// push. Errors are returned in the outcome instead of writing the shared
    /// `errorMessage` (which would trigger the main window alert).
    @discardableResult
    func performQuickCommit(pushAfterCommit: Bool) async -> QuickCommitOutcome {
        guard !isBusy else {
            return .commitFailure(L10n.t("当前有操作正在进行，请稍后再试。"))
        }
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            return .commitFailure(L10n.t("请输入提交说明。"))
        }
        guard conflicts.isEmpty else {
            return .commitFailure(L10n.t("请先解决所有冲突文件再提交。"))
        }
        self.beginBusy()
        defer { self.endBusy() }

        let result = await self.commitStep(message: message)
        guard result.committed else {
            return .commitFailure(result.errorMessage ?? L10n.t("提交失败"))
        }
        guard pushAfterCommit else {
            return .committed(
                oid: result.oid,
                pushAttempted: false,
                pushed: nil,
                errorMessage: nil
            )
        }
        let pushError = await self.quickPushStep()
        return .committed(
            oid: result.oid,
            pushAttempted: true,
            pushed: pushError == nil,
            errorMessage: pushError
        )
    }

    /// Retries only the push after a Quick Commit succeeded but its push
    /// failed. Never re-runs the commit step.
    @discardableResult
    func retryQuickPush() async -> QuickCommitOutcome {
        guard !isBusy else {
            return .commitFailure(L10n.t("当前有操作正在进行，请稍后再试。"))
        }
        self.beginBusy()
        defer { self.endBusy() }
        let pushError = await self.quickPushStep()
        return .committed(
            oid: nil,
            pushAttempted: true,
            pushed: pushError == nil,
            errorMessage: pushError
        )
    }

    private func quickPushStep() async -> String? {
        beginSyncPanel(.push, heading: L10n.t("Push"))
        activeSyncOperation = .push
        defer { activeSyncOperation = nil }
        let panelID = syncPanel?.id
        let generation = syncGeneration
        await Task.yield()

        let progress: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendSyncProgress(line, panelID: panelID)
            }
        }
        let credential = await pushCredential(for: currentLocalBranchName)
        do {
            let refreshed: RepoSnapshot
            do {
                refreshed = try await session.push(
                    progress: progress,
                    credential: credential
                )
            } catch {
                guard isMissingUpstream(error) else { throw error }
                refreshed = try await session.push(
                    setUpstream: true,
                    progress: progress,
                    credential: credential
                )
            }
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            if syncGeneration == generation {
                completeSyncPanel(L10n.tFormat("%@ complete", L10n.t("Push")))
            }
            return nil
        } catch {
            await adoptSnapshot()
            let message = describe(error)
            if isCancellation(error) {
                if syncGeneration == generation { cancelSyncPanel() }
            } else if syncGeneration == generation {
                failSyncPanel(message)
            }
            return message
        }
    }

    func commitAndPush() async {
        guard await commit() else { return }
        await push()
    }

    private func startSyncTask(_ body: @escaping @MainActor (RepoViewModel) async -> Void) {
        guard !isBusy, activeSyncTask == nil else { return }
        syncGeneration &+= 1
        let generation = syncGeneration
        activeSyncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await body(self)
            if self.syncGeneration == generation {
                self.activeSyncTask = nil
            }
        }
    }

    func startFetch() { startSyncTask { await $0.fetch() } }
    func startPull() { startSyncTask { await $0.pull() } }
    func startPush() { startSyncTask { await $0.push() } }
    func startPull(branch name: String) { startSyncTask { await $0.pull(branch: name) } }
    func startPull(branches names: [String]) { startSyncTask { await $0.pull(branches: names) } }
    func startPullAllBranches() {
        let names = snapshot.refs.filter { $0.kind == .branch }.map(\.shortName)
        guard !names.isEmpty else { return }
        self.startPull(branches: names)
    }
    func startPush(branches names: [String]) { startSyncTask { await $0.push(branches: names) } }

    func cancelActiveSync() {
        activeSyncTask?.cancel()
    }

    func fetch() async {
        guard !isBusy else { return }
        await performSync(.fetch) { progress in
            try await session.fetch(progress: progress)
        }
    }

    func confirmPullWithAutostash() {
        let confirmation = pullConfirmation
        pullConfirmation = nil
        startSyncTask { model in
            await model.performPull(allowAutostash: true, heading: confirmation?.branchName)
        }
    }

    func dismissPullConfirmation() {
        pullConfirmation = nil
    }

    func pull() async {
        guard !isBusy else { return }
        await performPull(allowAutostash: false, heading: nil)
    }

    func push() async {
        guard !isBusy else { return }
        let credential = await pushCredential(for: currentLocalBranchName)
        await performSync(.push) { progress in
            do {
                return try await session.push(
                    progress: progress,
                    credential: credential
                )
            } catch {
                // A branch created in Knot has no upstream yet. Pushing it
                // should still work the first time, like Nimble's Push button.
                guard isMissingUpstream(error) else { throw error }
                return try await session.push(
                    setUpstream: true,
                    progress: progress,
                    credential: credential
                )
            }
        }
    }

    func checkout(branch name: String) async {
        if let existing = worktree(forBranch: name) {
            errorMessage = L10n.tFormat(
                "分支 %@ 已在工作树（%@）中检出，请打开该工作树。",
                name,
                existing.path
            )
            return
        }
        let ok = await perform { try await session.checkout(branch: name) }
        if ok {
            clearSelectedDiffSelection()
            // switchTo 会清理失效工作树元数据，刷新列表同步侧栏占用标记。
            await refreshWorktrees(showError: false)
        }
    }

    /// Strips the remote prefix from a remote-tracking ref. The configured
    /// remote list is preferred over splitting at the first slash, so remote
    /// names containing slashes still resolve correctly.
    func localBranchName(forRemoteBranch ref: RefInfo) -> String? {
        guard ref.kind == .remoteBranch else { return nil }
        return sidebarPresentation.remoteLocalNames[ref.shortName]
    }

    func localBranchName(for ref: RefInfo) -> String? {
        if ref.kind == .branch { return ref.shortName }
        return localBranchName(forRemoteBranch: ref)
    }

    func localBranchExists(named name: String) -> Bool {
        sidebarPresentation.localBranchNames.contains(name)
    }

    /// 本地创建且远端没有对应分支（无 upstream 且无同名远端跟踪分支）。
    func isLocalOnlyBranch(named name: String) -> Bool {
        sidebarPresentation.localOnlyBranchNames.contains(name)
    }

    var currentLocalBranchName: String? {
        sidebarPresentation.checkedOutBranchName
    }

    /// The project's primary branch, preferring local main/master/trunk and
    /// falling back to a matching remote-tracking branch when a local copy has
    /// not been created yet.
    var primaryMainBranchName: String? {
        let priorities = ["main", "master", "trunk"]
        let locals = snapshot.refs.filter { $0.kind == .branch }
        for candidate in priorities {
            if let local = locals.first(where: {
                $0.shortName.caseInsensitiveCompare(candidate) == .orderedSame
            }) {
                return local.shortName
            }
        }
        for candidate in priorities {
            if let remote = snapshot.refs.first(where: {
                $0.kind == .remoteBranch
                    && !$0.shortName.hasSuffix("/HEAD")
                    && ($0.shortName.split(separator: "/").last.map(String.init) ?? "")
                        .caseInsensitiveCompare(candidate) == .orderedSame
            }) {
                return remote.shortName.split(separator: "/").last.map(String.init) ?? candidate
            }
        }
        return nil
    }

    /// 打开「合并到发布分支」弹窗。
    func requestReleaseBranchMerge(sourceBranch name: String) {
        requestReleaseBranch(sourceBranch: name, mode: .mergeToRelease)
    }

    /// 打开「一键创建发布」弹窗。
    func requestCreateRelease(sourceBranch name: String) {
        requestReleaseBranch(sourceBranch: name, mode: .createRelease)
    }

    private func requestReleaseBranch(
        sourceBranch name: String,
        mode: ReleaseBranchRequest.Mode
    ) {
        guard !isBusy else { return }
        guard operation.isIdle else {
            errorMessage = L10n.t("当前有进行中的操作，请先完成或中止后再执行。")
            return
        }
        guard localBranchExists(named: name) else {
            errorMessage = L10n.t("来源分支不存在或已被删除。")
            return
        }
        let identity = ReleaseProjectProfileStore.identity(for: self)
        let profile = ReleaseProjectProfileStore.profile(for: identity)
        let configurations = profile.releaseConfigurations
        let configuration: ReleaseConfiguration
        if configurations.count == 1 {
            configuration = configurations[0]
        } else if configurations.count > 1 {
            guard let selected = chooseReleaseConfiguration(configurations) else { return }
            configuration = selected
        } else {
            configuration = ReleaseConfiguration()
        }
        errorMessage = nil
        releaseBranchRequest = ReleaseBranchRequest(
            sourceBranch: name,
            mode: mode,
            configurationID: configuration.id
        )
    }

    /// 项目配置多套发布规则时，触发发布前由用户选择本次使用的发布配置。
    private func chooseReleaseConfiguration(
        _ configurations: [ReleaseConfiguration]
    ) -> ReleaseConfiguration? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.t("选择发布配置")
        alert.informativeText = L10n.t("当前项目配置了多套发布分支规则与发布流程，请选择本次发布使用的配置。")
        let popup = NSPopUpButton(
            frame: NSRect(x: 0, y: 0, width: 360, height: 26),
            pullsDown: false
        )
        for (index, configuration) in configurations.enumerated() {
            popup.addItem(
                withTitle: ReleaseConfigurationPresentation.title(
                    for: configuration,
                    index: index
                )
            )
        }
        popup.selectItem(at: 0)
        alert.accessoryView = popup
        alert.addButton(withTitle: L10n.t("继续发布"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let index = popup.indexOfSelectedItem
        guard configurations.indices.contains(index) else { return nil }
        return configurations[index]
    }

    func dismissReleaseBranchRequest() {
        releaseBranchRequest = nil
    }

    /// 打开「发布到测试环境」弹窗。
    func requestTestEnvironmentRelease(sourceBranch name: String) {
        guard !isBusy else { return }
        guard operation.isIdle else {
            errorMessage = L10n.t("当前有进行中的操作，请先完成或中止后再执行。")
            return
        }
        guard localBranchExists(named: name) else {
            errorMessage = L10n.t("来源分支不存在或已被删除。")
            return
        }
        errorMessage = nil
        testEnvironmentReleaseRequest = TestEnvironmentReleaseRequest(sourceBranch: name)
    }

    func dismissTestEnvironmentReleaseRequest() {
        testEnvironmentReleaseRequest = nil
    }

    /// 测试环境发布第一步：创建/拉取最新测试分支（不切换当前分支）。
    func prepareTestBranchForRelease(name: String) async throws {
        guard !isBusy else {
            throw GitError.invalidOutput(
                command: "pull",
                detail: L10n.t("当前有操作正在进行，请稍后再试。")
            )
        }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            try await session.repository.prepareTestBranch(
                name: name,
                credentialProvider: GiteaGitCredential.provider
            )
            let refreshed = try await session.refresh()
            snapshot = refreshed
            clearSelectedDiffSelection()
            await reconcileSelectionAfterMutation()
            errorMessage = nil
        } catch {
            let latest = await session.currentSnapshot()
            if latest.snapshotRevision >= snapshot.snapshotRevision {
                snapshot = latest
                await reconcileSelectionAfterMutation()
            }
            throw error
        }
    }

    /// 准备发布分支：在临时 detached worktree 中合并来源分支、按规则修改
    /// 版本号并提交，然后更新本地发布分支引用；不会触碰当前工作区。
    @discardableResult
    func prepareReleaseBranch(
        source: String,
        releaseBranch: String,
        baseBranch: String,
        startPoint: String? = nil,
        version: String? = nil,
        versionRules: [ReleaseVersionFileRule] = [],
        commitMessage: String? = nil,
        conflictResolver: GitConflictResolver? = nil
    ) async throws -> ReleaseBranchOperationResult {
        guard !isBusy else {
            throw GitError.invalidOutput(
                command: "release",
                detail: L10n.t("当前有操作正在进行，请稍后再试。")
            )
        }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let result = try await session.repository.mergeIntoReleaseBranch(
                source: source,
                releaseBranch: releaseBranch,
                baseBranch: baseBranch,
                startPoint: startPoint,
                version: version,
                versionRules: versionRules,
                commitMessage: commitMessage,
                credentialProvider: GiteaGitCredential.provider,
                conflictResolver: conflictResolver
            )
            let refreshed = try await session.refresh()
            snapshot = refreshed
            clearSelectedDiffSelection()
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            return result
        } catch {
            let latest = await session.currentSnapshot()
            if latest.snapshotRevision >= snapshot.snapshotRevision {
                snapshot = latest
                await reconcileSelectionAfterMutation()
            }
            throw error
        }
    }

    /// 生产发布执行到「修改版本号」节点时，按用户选择后的规则修改发布分支并提交。
    @discardableResult
    func applyReleaseVersionUpdate(
        releaseBranch: String,
        version: String,
        versionRules: [ReleaseVersionFileRule],
        commitMessage: String? = nil
    ) async throws -> ReleaseBranchOperationResult {
        guard !isBusy else {
            throw GitError.invalidOutput(
                command: "release",
                detail: L10n.t("当前有操作正在进行，请稍后再试。")
            )
        }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let result = try await session.repository.applyVersionRulesToReleaseBranch(
                releaseBranch: releaseBranch,
                version: version,
                versionRules: versionRules,
                commitMessage: commitMessage,
                credentialProvider: GiteaGitCredential.provider
            )
            let refreshed = try await session.refresh()
            snapshot = refreshed
            clearSelectedDiffSelection()
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            return result
        } catch {
            let latest = await session.currentSnapshot()
            if latest.snapshotRevision >= snapshot.snapshotRevision {
                snapshot = latest
                await reconcileSelectionAfterMutation()
            }
            throw error
        }
    }

    /// 解析推送远端并复用已配置的 Gitea Access Token（仅匹配 Gitea 地址时读取令牌）。
    private func pushCredential(for branch: String?) async -> GitHTTPCredential? {
        guard let branch, !branch.isEmpty else { return nil }
        let remoteURL: String?
        do {
            remoteURL = try await session.repository.pushRemoteURL(for: branch)
        } catch {
            remoteURL = nil
        }
        guard let remoteURL else { return nil }
        return await GiteaGitCredential.credential(for: remoteURL)
    }

    /// 推送准备好的发布分支（推送步骤失败时可单独重试）。
    @discardableResult
    func pushReleaseBranch(_ branch: String) async throws -> RepoSnapshot {
        guard !isBusy else {
            throw GitError.invalidOutput(
                command: "push",
                detail: L10n.t("当前有操作正在进行，请稍后再试。")
            )
        }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let credential = await pushCredential(for: branch)
            let refreshed = try await session.push(
                branch: branch,
                setUpstream: true,
                credential: credential
            )
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            return refreshed
        } catch {
            let latest = await session.currentSnapshot()
            if latest.snapshotRevision >= snapshot.snapshotRevision {
                snapshot = latest
                await reconcileSelectionAfterMutation()
            }
            throw error
        }
    }

    /// Opens the two-step main-branch sync sheet without touching Git yet.
    func requestMainBranchSyncMerge() {
        guard !isBusy else { return }
        guard let current = currentLocalBranchName else {
            errorMessage = L10n.t("当前不在本地分支上，无法执行该操作。")
            return
        }
        guard let main = primaryMainBranchName else {
            errorMessage = L10n.t("未找到主分支（main、master 或 trunk）。")
            return
        }
        guard main.caseInsensitiveCompare(current) != .orderedSame else {
            errorMessage = L10n.t("当前分支已经是主分支，无需合并。")
            return
        }
        guard operation.isIdle else {
            errorMessage = L10n.t("当前有进行中的操作，请先完成或中止后再执行。")
            return
        }
        errorMessage = nil
        mainBranchSyncRequest = MainBranchSyncRequest(
            mainBranchName: main,
            currentBranchName: current
        )
    }

    func dismissMainBranchSyncRequest() {
        mainBranchSyncRequest = nil
    }

    /// Multi-select branch action: update the primary branch and merge it
    /// into every selected local branch (excluding the primary itself).
    func requestMainBranchSyncMerge(branches names: [String]) {
        guard !isBusy else { return }
        guard operation.isIdle else {
            errorMessage = L10n.t("当前有进行中的操作，请先完成或中止后再执行。")
            return
        }
        guard let main = primaryMainBranchName else {
            errorMessage = L10n.t("未找到主分支（main、master 或 trunk）。")
            return
        }
        let localNames = Set(snapshot.refs.filter { $0.kind == .branch }.map(\.shortName))
        let targets = names.filter {
            localNames.contains($0)
                && $0.caseInsensitiveCompare(main) != .orderedSame
        }
        guard !targets.isEmpty else {
            errorMessage = L10n.t("所选分支均为主分支或不可合并分支。")
            return
        }
        errorMessage = nil
        mainBranchSyncRequest = MainBranchSyncRequest(
            mainBranchName: main,
            targetBranches: targets
        )
    }


    /// Step 1 of the sheet: fast-forward/update the primary branch without
    /// checking it out, preserving the current branch and working tree.
    @discardableResult
    func updateMainBranchForSync(name: String) async throws -> RepoSnapshot {
        guard !isBusy else {
            throw GitError.invalidOutput(
                command: "pull",
                detail: L10n.t("当前有操作正在进行，请稍后再试。")
            )
        }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let refreshed = try await session.pull(branch: name, strategy: pullStrategy)
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            return refreshed
        } catch {
            let latest = await session.currentSnapshot()
            if latest.snapshotRevision >= snapshot.snapshotRevision {
                snapshot = latest
                await reconcileSelectionAfterMutation()
            }
            throw error
        }
    }

    /// Step 2 of the sheet: merge the updated primary branch into the current
    /// branch after verifying the checked-out branch has not changed.
    @discardableResult
    func mergeMainBranchIntoCurrentForSync(
        source: String,
        expectedCurrentBranch: String,
        conflictResolver: GitConflictResolver? = nil
    ) async throws -> RepoSnapshot {
        guard !isBusy else {
            throw GitError.invalidOutput(
                command: "merge",
                detail: L10n.t("当前有操作正在进行，请稍后再试。")
            )
        }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let refreshed = try await session.merge(
                branch: source,
                expectedCurrentBranch: expectedCurrentBranch,
                conflictResolver: conflictResolver
            )
            snapshot = refreshed
            clearSelectedDiffSelection()
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            return refreshed
        } catch {
            let latest = await session.currentSnapshot()
            if latest.snapshotRevision >= snapshot.snapshotRevision {
                snapshot = latest
                await reconcileSelectionAfterMutation()
            }
            throw error
        }
    }

    /// Merges the updated main branch into one selected local branch. The
    /// current branch is merged in place; other branches use a temporary
    /// worktree so the user's checked-out branch and worktree stay untouched.
    @discardableResult
    func mergeMainBranchForSync(
        source: String,
        target: String,
        conflictResolver: GitConflictResolver? = nil
    ) async throws -> RepoSnapshot {
        guard !isBusy else {
            throw GitError.invalidOutput(
                command: "merge",
                detail: L10n.t("当前有操作正在进行，请稍后再试。")
            )
        }
        if currentLocalBranchName == target {
            return try await mergeMainBranchIntoCurrentForSync(
                source: source,
                expectedCurrentBranch: target,
                conflictResolver: conflictResolver
            )
        }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let refreshed = try await session.mergeIntoBranch(
                source: source,
                target: target,
                conflictResolver: conflictResolver
            )
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            return refreshed
        } catch {
            let latest = await session.currentSnapshot()
            if latest.snapshotRevision >= snapshot.snapshotRevision {
                snapshot = latest
                await reconcileSelectionAfterMutation()
            }
            throw error
        }
    }

    /// Switches to the matching local branch when it already exists; otherwise
    /// creates a local tracking branch from the selected remote ref.
    func checkout(remoteBranch ref: RefInfo) async {
        guard let localName = localBranchName(forRemoteBranch: ref), !localName.isEmpty else {
            errorMessage = L10n.t("无法解析远端分支对应的本地分支名。")
            return
        }
        if localBranchExists(named: localName) {
            await checkout(branch: localName)
            return
        }
        let ok = await perform {
            try await session.checkoutRemoteBranch(
                localName: localName,
                remoteRef: ref.shortName
            )
        }
        if ok {
            clearSelectedDiffSelection()
            await refreshWorktrees(showError: false)
        }
    }

    func createBranch(name: String, startPoint: String? = nil) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = startPoint?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        await perform {
            try await session.createBranch(
                name: name,
                startPoint: base?.isEmpty == false ? base : nil,
                checkout: true
            )
        }
    }

    /// Opens the confirmation sheet instead of deleting immediately. Main
    /// branches are rejected here as well as in the menu, so a stale menu state
    /// cannot bypass the protection.
    func requestDeleteBranch(name: String) {
        guard snapshot.refs.contains(where: { $0.kind == .branch && $0.shortName == name }) else {
            return
        }
        guard !isProtectedBranchName(name) else {
            errorMessage = L10n.tFormat("主分支 %@ 受保护，不能删除。", name)
            return
        }
        errorMessage = nil
        branchDeletionRequest = BranchDeletionRequest(localBranchNames: [name])
    }

    /// Opens a batch local-branch deletion confirmation. Protected branches
    /// (checked-out/main) are filtered out before presenting the dialog.
    func requestDeleteBranches(names: [String]) {
        let localSet = Set(snapshot.refs.filter { $0.kind == .branch }.map(\.shortName))
        let existing = names.filter { localSet.contains($0) }
        let deletable = existing.filter { !isProtectedBranchName($0) }
        guard !deletable.isEmpty else {
            errorMessage = L10n.t("所选分支均为受保护分支，无法删除。")
            return
        }
        guard !isBusy else { return }
        errorMessage = nil
        branchDeletionRequest = BranchDeletionRequest(localBranchNames: deletable)
    }

    /// Opens the remote-delete confirmation for a remote branch associated with
    /// this local branch. The upstream branch is preferred; an exact-name
    /// remote-tracking ref is used only when no upstream is configured.
    func requestDeleteRemoteBranch(
        forLocalBranch localName: String,
        target: RemoteBranchTarget
    ) {
        guard !BranchProtection.isProtectedRemoteBranch(target.branchName) else {
            errorMessage = L10n.tFormat("主分支 %@ 受保护，不能删除。", target.displayName)
            return
        }
        guard !isBusy else { return }
        errorMessage = nil
        branchDeletionRequest = BranchDeletionRequest(
            localBranchNames: [localName],
            remoteName: target.remoteName,
            remoteBranchName: target.branchName
        )
    }

    /// Confirms local or remote branch deletion. Local branches use Git's
    /// safe `-d` unless `forceUnmerged` is explicitly enabled in the sheet.
    /// Returns a message when branches remain; successful deletion clears
    /// `branchDeletionRequest`.
    @discardableResult
    func confirmBranchDeletion(
        _ request: BranchDeletionRequest,
        forceUnmerged: Bool = false
    ) async -> String? {
        guard branchDeletionRequest?.id == request.id else { return nil }
        if let remote = request.remoteName, let remoteBranch = request.remoteBranchName {
            let success = await perform {
                try await session.deleteRemoteBranch(remote: remote, branch: remoteBranch)
            }
            if success {
                branchDeletionRequest = nil
                return nil
            }
            return errorMessage ?? L10n.t("删除远端分支失败。")
        }
        guard !isBusy else { return L10n.t("当前有操作正在进行，请稍后再试。") }
        self.beginBusy()
        defer { self.endBusy() }

        let names: [String]
        if request.isBatchLocal {
            let existing = Set(snapshot.refs.filter { $0.kind == .branch }.map(\.shortName))
            names = request.localBranchNames.filter { existing.contains($0) }
        } else {
            names = [request.localBranchName]
        }

        var unmerged: [String] = []
        var failures: [String] = []
        var deletedCount = 0
        for name in names {
            do {
                let refreshed = try await session.deleteBranch(name: name, force: forceUnmerged)
                snapshot = refreshed
                reconcileBranchSelection()
                reconcileHistorySelection()
                deletedCount += 1
            } catch {
                if isCancellation(error) { break }
                if isUnmergedBranchFailure(error) {
                    unmerged.append(name)
                } else {
                    failures.append("\(name)：\(describe(error))")
                }
            }
        }
        if deletedCount > 0 {
            await refreshWorktrees(showError: false)
        }
        if failures.isEmpty && unmerged.isEmpty {
            branchDeletionRequest = nil
            errorMessage = nil
            return nil
        }

        var messages: [String] = []
        if !unmerged.isEmpty {
            if request.isBatchLocal {
                messages.append(L10n.tFormat(
                    "以下分支尚未完全合并，未执行删除：%@。勾选“强制删除未合并分支”后可重试。",
                    unmerged.joined(separator: "、")
                ))
            } else {
                messages.append(L10n.t("该分支尚未完全合并，未执行删除。勾选“强制删除未合并分支”后可重试。"))
            }
        }
        if !failures.isEmpty {
            messages.append(L10n.tFormat(
                "部分分支删除失败：%@",
                failures.joined(separator: "；")
            ))
        }
        return messages.joined(separator: "\n")
    }

    private func isUnmergedBranchFailure(_ error: Error) -> Bool {
        let text = describe(error).lowercased()
        return text.contains("not fully merged") || text.contains("not yet merged")
    }

    func dismissBranchDeletion() {
        branchDeletionRequest = nil
    }

    /// True for the checked-out branch as well as the repository's primary
    /// branches. Deletion is disabled for these.
    func isProtectedBranchName(_ name: String) -> Bool {
        sidebarPresentation.protectedBranchNames.contains(name)
            || BranchProtection.isProtectedLocalBranch(name)
    }

    /// Remote branches paired with a local branch, used by the context menu.
    /// Only configured remotes are returned, and duplicate names are removed.
    func remoteDeletionTargets(forLocalBranch name: String) -> [RemoteBranchTarget] {
        sidebarPresentation.remoteDeletionTargets[name] ?? []
    }

    func merge(branch name: String) async {
        await perform { try await session.merge(branch: name) }
    }

    /// Merges one ref into an explicitly selected target branch. The target may
    /// be a remote-tracking ref: it is checked out as a local tracking branch
    /// first when no local branch exists. When `stayOnCurrentBranch` is true,
    /// the original branch is restored after a successful merge.
    func merge(
        source: RefInfo,
        target: RefInfo,
        stayOnCurrentBranch: Bool
    ) async -> Bool {
        guard !isBusy else { return false }
        guard let targetLocalName = localBranchName(for: target), !targetLocalName.isEmpty else {
            errorMessage = L10n.t("无法解析目标分支名。")
            return false
        }
        guard let sourceLocalName = localBranchName(for: source), !sourceLocalName.isEmpty else {
            errorMessage = L10n.t("无法解析来源分支名。")
            return false
        }
        guard sourceLocalName != targetLocalName else {
            errorMessage = L10n.t("来源分支和目标分支相同，无法合并。")
            return false
        }

        let originalCurrent = currentLocalBranchName
        let targetExistsLocally = localBranchExists(named: targetLocalName)
        let sourceMergeRef = source.shortName

        self.beginBusy()
        defer { self.endBusy() }

        var mergeStarted = false
        do {
            var refreshed = snapshot
            if target.kind == .remoteBranch && !targetExistsLocally {
                refreshed = try await session.checkoutRemoteBranch(
                    localName: targetLocalName,
                    remoteRef: target.shortName
                )
            } else if targetLocalName != originalCurrent {
                refreshed = try await session.checkout(branch: targetLocalName)
            }

            mergeStarted = true
            refreshed = try await session.merge(branch: sourceMergeRef)

            // The merge already succeeded. A failure to return to the original
            // branch is a warning, not a merge failure: reporting it as failure
            // would invite the user to merge twice.
            var warning: String?
            if stayOnCurrentBranch,
               let originalCurrent,
               originalCurrent != targetLocalName {
                do {
                    refreshed = try await session.checkout(branch: originalCurrent)
                } catch {
                    warning = L10n.tFormat(
                        "合并已完成，但切回 %@ 失败：%@",
                        originalCurrent,
                        describe(error)
                    )
                    if let latest = try? await session.refresh() {
                        refreshed = latest
                    }
                }
            }

            snapshot = refreshed
            clearSelectedDiffSelection()
            await reconcileSelectionAfterMutation()
            errorMessage = warning
            return true
        } catch {
            // A conflicted merge refreshes the snapshot before throwing. Reload
            // once more so the sheet/Changes view can show the conflict state.
            var latest = snapshot
            if let refreshed = try? await session.refresh() {
                latest = refreshed
                snapshot = refreshed
                reconcileBranchSelection()
            }

            // Never switch away from an in-progress merge/rebase: Git refuses
            // it and the unmerged index would be left half-resolved.
            let hasUnmergedEntries = latest.status.entries.contains { $0.kind == .unmerged }
            let canRollback = !hasUnmergedEntries && latest.operation.isIdle

            let mergeFailure = describe(error)
            if mergeStarted, canRollback, stayOnCurrentBranch,
               let originalCurrent, originalCurrent != targetLocalName {
                do {
                    snapshot = try await session.checkout(branch: originalCurrent)
                    await reconcileSelectionAfterMutation()
                } catch {
                    await reconcileSelectionAfterMutation()
                    errorMessage = L10n.tFormat(
                        "%@；同时无法切回 %@：%@",
                        mergeFailure,
                        originalCurrent,
                        describe(error)
                    )
                    return false
                }
            } else {
                await reconcileSelectionAfterMutation()
            }

            errorMessage = mergeFailure
            return false
        }
    }

    /// Pull from the branch context menu. The checked-out branch merges like
    /// the toolbar action; other branches fast-forward without checkout.
    func pull(branch name: String) async {
        guard !isBusy else { return }
        if isLocalOnlyBranch(named: name) {
            beginSyncPanel(.pull, heading: "\(L10n.t("Pull")) · \(name)")
            completeSyncPanel(L10n.t("仅本地分支，未关联远端，已跳过拉取"))
            return
        }
        await performSync(
            .pull,
            heading: "\(L10n.t("Pull")) · \(name)"
        ) { progress in
            try await session.pull(
                branch: name,
                strategy: pullStrategy,
                progress: progress
            )
        }
    }

    /// Batch Pull for the current project: the checked-out branch merges with
    /// the configured pull strategy, while every other branch fast-forwards
    /// from its upstream without touching the working tree. Failures are
    /// collected per branch so one failure does not hide other results.
    func pull(branches names: [String]) async {
        let branches = Array(Set(names)).sorted()
        guard !branches.isEmpty, !isBusy else { return }

        let heading = L10n.tFormat("Pull %d branches", branches.count)
        beginSyncPanel(
            .pull,
            heading: heading,
            message: L10n.tFormat("Pulling %d branches…", branches.count)
        )
        activeSyncOperation = .pull
        self.beginBusy()
        defer {
            self.endBusy()
            activeSyncOperation = nil
        }

        var successes: [String] = []
        var skipped: [String] = []
        var failures: [(branch: String, detail: String)] = []
        var cancelled = false
        let panelID = syncPanel?.id
        for branch in branches {
            if Task.isCancelled {
                cancelled = true
                break
            }
            if isLocalOnlyBranch(named: branch) {
                skipped.append(branch)
                appendSyncProgress(
                    "\(branch) · \(L10n.t("仅本地分支，未关联远端，已跳过拉取"))",
                    panelID: panelID
                )
                continue
            }
            let progress: @Sendable (String) -> Void = { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendSyncProgress("\(branch) · \(line)", panelID: panelID)
                }
            }
            do {
                _ = try await session.pull(
                    branch: branch,
                    strategy: pullStrategy,
                    progress: progress
                )
                successes.append(branch)
            } catch {
                if isCancellation(error) {
                    cancelled = true
                    break
                }
                failures.append((branch: branch, detail: describe(error)))
            }
        }

        await adoptSnapshot()
        reconcileBranchSelection()
        let results = makeSyncResults(
            successes: successes,
            skipped: skipped,
            skippedDetail: L10n.t("仅本地分支，未关联远端，已跳过拉取"),
            failures: failures
        )
        if cancelled {
            cancelSyncPanel(message: L10n.tFormat("已取消，已完成 %d 个分支", successes.count))
        } else if failures.isEmpty {
            if successes.isEmpty && !skipped.isEmpty {
                completeSyncPanel(L10n.tFormat("没有可拉取的分支，跳过 %d 个仅本地分支", skipped.count))
            } else if !skipped.isEmpty {
                completeSyncPanel(L10n.tFormat(
                    "已拉取 %d 个分支，跳过 %d 个仅本地分支",
                    successes.count,
                    skipped.count
                ))
            } else {
                completeSyncPanel(L10n.tFormat("Pulled %d branches", successes.count))
            }
        } else {
            finishPartialSyncPanel(
                successCount: successes.count,
                skippedCount: skipped.count,
                failureCount: failures.count,
                results: results
            )
        }
    }

    /// Batch Push from the branch sidebar. Failures are collected per branch
    /// so one bad remote does not hide the result of the other pushes.
    func push(branches names: [String]) async {
        let branches = Array(Set(names)).sorted()
        guard !branches.isEmpty, !isBusy else { return }

        let heading = L10n.tFormat("Push %d branches", branches.count)
        beginSyncPanel(
            .push,
            heading: heading,
            message: L10n.tFormat("Pushing %d branches…", branches.count)
        )
        activeSyncOperation = .push
        self.beginBusy()
        defer {
            self.endBusy()
            activeSyncOperation = nil
        }

        var successes: [String] = []
        var failures: [(branch: String, detail: String)] = []
        var cancelled = false
        let panelID = syncPanel?.id
        for branch in branches {
            if Task.isCancelled {
                cancelled = true
                break
            }
            let progress: @Sendable (String) -> Void = { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendSyncProgress("\(branch) · \(line)", panelID: panelID)
                }
            }
            do {
                let credential = await pushCredential(for: branch)
                do {
                    _ = try await session.push(
                        branch: branch,
                        progress: progress,
                        credential: credential
                    )
                } catch {
                    guard isMissingUpstream(error) else { throw error }
                    _ = try await session.push(
                        branch: branch,
                        setUpstream: true,
                        progress: progress,
                        credential: credential
                    )
                }
                successes.append(branch)
            } catch {
                if isCancellation(error) {
                    cancelled = true
                    break
                }
                failures.append((branch: branch, detail: describe(error)))
            }
        }

        await adoptSnapshot()
        reconcileBranchSelection()
        let results = makeSyncResults(
            successes: successes,
            skipped: [],
            skippedDetail: "",
            failures: failures
        )
        if cancelled {
            cancelSyncPanel(
                message: L10n.tFormat("已取消，已完成 %d 个分支", successes.count)
            )
        } else if failures.isEmpty {
            completeSyncPanel(L10n.tFormat("Pushed %d branches", successes.count))
        } else {
            finishPartialSyncPanel(
                successCount: successes.count,
                skippedCount: 0,
                failureCount: failures.count,
                results: results
            )
        }
    }

    // MARK: - Merge code review

    /// Opens the merge code-review dialog for the current branch. The target
    /// defaults to the current branch; the source defaults to the first other
    /// local branch so the person can confirm or change either side.
    func requestMergeReview() {
        requestMergeReview(target: nil)
    }

    /// 从分支右键打开合并代码评审；远端分支可作为目标分支直接进入确认。
    func requestMergeReview(target selectedTarget: RefInfo?) {
        let refs = snapshot.refs
        let localBranches = refs
            .filter { $0.kind == .branch }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
        guard let current = localBranches.first(where: \.isHead) else { return }
        // Left/source defaults to the current branch; right/target defaults to
        // the remote main branch so the common "review my branch before merge"
        // flow needs no extra selection.
        let target = selectedTarget
            ?? RefSelection.remoteMainBranch(in: refs)
            ?? localBranches.first(where: { !$0.isHead && RefSelection.mainBranchRank($0.shortName) < Int.max })
            ?? localBranches.first(where: { !$0.isHead })
            ?? current
        mergeReviewRequest = MergeReviewRequest(source: current, target: target)
    }

    func dismissMergeReview() {
        mergeReviewRequest = nil
    }

    /// Clears sheet requests tied to this repository before a project tab is
    /// hidden, closed or replaced. Prevents one project's branch selection or
    /// cached branch list from leaking into the next active project.
    func dismissTransientSheets() {
        mergeReviewRequest = nil
        mainBranchSyncRequest = nil
        releaseBranchRequest = nil
        testEnvironmentReleaseRequest = nil
        branchDeletionRequest = nil
        pullConfirmation = nil
        conflictMarkerPrompt = nil
        syncAutoDismissTask?.cancel()
        syncAutoDismissTask = nil
        syncPanel = nil
        dismissUndoNotice()
        dismissCopyNotice()
        showCommandPalette = false
        dismissBranchDetail()
        dismissTagDetail()
        dismissCommitDetail()
        dismissProjectDetail()
    }

    // MARK: - Branch details

    /// Opens the detail sheet for a branch. This is read-only and uses the
    /// latest snapshot's local refs, so it never changes the checked-out branch.
    func loadBranchDetail(branch name: String) {
        let isCurrent = snapshot.refs.first {
            $0.kind == .branch && $0.shortName == name && $0.isHead
        } != nil
        let request = BranchDetailState(branchName: name, isCurrent: isCurrent)
        KnotMotion.perform(KnotMotion.overlay) { self.branchDetailState = request }
        branchDetailTask?.cancel()
        branchDetailTask = Task { [weak self] in
            guard let self else { return }
            do {
                // Read-only history queries run on the repository directly instead
                // of through the session actor: opening a repository kicks off a
                // fetch, and waiting behind a slow network operation made the
                // detail sheet sit at 0% for a minute.
                let details = try await self.session.repository.branchDetails(
                    forBranch: name,
                    refs: self.snapshot.refs
                ) { [weak self] update in
                    Task { @MainActor in
                        self?.applyBranchDetailProgress(update, requestID: request.id)
                    }
                }
                try Task.checkCancellation()
                guard var current = self.branchDetailState, current.id == request.id else { return }
                current.details = details
                current.isLoading = false
                current.error = nil
                current.progress = 1
                current.phase = .finished
                self.branchDetailState = current
            } catch is CancellationError {
                return
            } catch {
                guard var current = self.branchDetailState, current.id == request.id else { return }
                current.isLoading = false
                current.error = self.describe(error)
                self.branchDetailState = current
            }
        }
    }

    private func applyBranchDetailProgress(
        _ update: BranchDetailProgress,
        requestID: UUID
    ) {
        guard var current = branchDetailState,
              current.id == requestID,
              current.isLoading,
              update.fraction >= current.progress else { return }
        current.phase = update.phase
        current.progress = update.fraction
        branchDetailState = current
    }

    func dismissBranchDetail() {
        branchDetailTask?.cancel()
        branchDetailTask = nil
        KnotMotion.perform(KnotMotion.overlay) { self.branchDetailState = nil }
    }

    // MARK: - Tag details

    /// Opens the read-only tag detail overlay for a tag name from the sidebar.
    func loadTagDetail(tag name: String) {
        let request = TagDetailState(tagName: name)
        KnotMotion.perform(KnotMotion.overlay) { self.tagDetailState = request }
        tagDetailTask?.cancel()
        tagDetailTask = Task { [weak self] in
            guard let self else { return }
            do {
                let details = try await self.session.repository.tagDetails(named: name)
                try Task.checkCancellation()
                guard var current = self.tagDetailState, current.id == request.id else { return }
                current.details = details
                current.isLoading = false
                current.error = nil
                self.tagDetailState = current
            } catch is CancellationError {
                return
            } catch {
                guard var current = self.tagDetailState, current.id == request.id else { return }
                current.isLoading = false
                current.error = self.describe(error)
                self.tagDetailState = current
            }
        }
    }

    func dismissTagDetail() {
        tagDetailTask?.cancel()
        tagDetailTask = nil
        KnotMotion.perform(KnotMotion.overlay) { self.tagDetailState = nil }
    }

    // MARK: - Commit summary

    /// Opens the read-only commit summary used by the History context menu.
    func loadCommitDetail(_ commit: Commit) {
        let request = CommitDetailState(commit: commit)
        KnotMotion.perform(KnotMotion.overlay) { self.commitDetailState = request }
        commitSummaryTask?.cancel()
        commitSummaryTask = Task { [weak self] in
            guard let self else { return }
            let repository = self.session.repository
            struct OriginBranchLookup: Sendable {
                let name: String?
            }
            async let branchesResult = Self.captureResult {
                OriginBranchLookup(name: try await repository.commitOriginBranch(commit: commit.oid))
            }
            async let statisticsResult = Self.captureResult {
                try await repository.commitStatistics(oid: commit.oid)
            }
            let (branchLookup, statistics) = await (branchesResult, statisticsResult)
            guard !Task.isCancelled,
                  var current = self.commitDetailState,
                  current.id == request.id else { return }
            current.originBranch = branchLookup.value?.name
            current.statistics = statistics.value
            current.isLoading = false
            let branchFailed = branchLookup.error != nil
            let statisticsFailed = statistics.error != nil
            if branchLookup.value == nil && statistics.value == nil {
                current.error = L10n.t("无法读取提交详情。")
            } else if branchFailed {
                current.notice = L10n.t("无法读取提交所属分支。")
            } else if statisticsFailed {
                current.notice = L10n.t("无法读取提交统计信息。")
            }
            if let error = branchLookup.error {
                KnotLog.warning(.git, "commit detail branch failed: \(error)")
            }
            if let error = statistics.error {
                KnotLog.warning(.git, "commit detail statistics failed: \(error)")
            }
            self.commitDetailState = current
        }
    }

    func dismissCommitDetail() {
        commitSummaryTask?.cancel()
        commitSummaryTask = nil
        KnotMotion.perform(KnotMotion.overlay) { self.commitDetailState = nil }
    }

    // MARK: - Project summary

    /// Opens the repository overview overlay. Local Git statistics and the
    /// remote visibility probe run independently and fill in as they finish.
    func loadProjectDetail() {
        let remote = snapshot.remotes.first(where: { $0.name == "origin" })
            ?? snapshot.remotes.first
        let remoteURL = remote.map {
            $0.fetchURL.isEmpty ? $0.pushURL : $0.fetchURL
        }
        let request = ProjectDetailState(
            repositoryName: repositoryName,
            repositoryServiceName: repositoryServiceName,
            repositoryURL: repositoryURL,
            remoteName: remote?.name,
            remoteURL: remoteURL.map { SecretRedactor.redact($0) }
        )
        KnotMotion.perform(KnotMotion.overlay) { self.projectDetailState = request }
        projectDetailSummaryTask?.cancel()
        projectDetailVisibilityTask?.cancel()

        projectDetailSummaryTask = Task { [weak self] in
            guard let self else { return }
            do {
                let summary = try await self.session.repositorySummary()
                guard !Task.isCancelled,
                      var current = self.projectDetailState,
                      current.id == request.id else { return }
                current.isLoadingSummary = false
                current.summary = summary
                current.summaryError = nil
                self.projectDetailState = current
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      var current = self.projectDetailState,
                      current.id == request.id else { return }
                let message = self.describe(error)
                current.isLoadingSummary = false
                current.summaryError = message
                self.projectDetailState = current
                KnotLog.warning(.git, "project summary failed: \(message)")
            }
        }

        projectDetailVisibilityTask = Task { [weak self] in
            let result = await RepositoryVisibilityService.detect(remoteURL: remoteURL)
            guard !Task.isCancelled,
                  let self,
                  var current = self.projectDetailState,
                  current.id == request.id else { return }
            current.isLoadingVisibility = false
            current.visibility = result.visibility
            current.visibilityNoteKey = result.noteKey
            self.projectDetailState = current
        }
    }

    func dismissProjectDetail() {
        projectDetailSummaryTask?.cancel()
        projectDetailSummaryTask = nil
        projectDetailVisibilityTask?.cancel()
        projectDetailVisibilityTask = nil
        KnotMotion.perform(KnotMotion.overlay) { self.projectDetailState = nil }
    }

    /// Runs one Git query while preserving its error instead of collapsing it
    /// into an empty value, so partial failures can surface in the UI.
    nonisolated private static func captureResult<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async -> (value: T?, error: String?) {
        do {
            return (try await operation(), nil)
        } catch is CancellationError {
            return (nil, nil)
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return (nil, SecretRedactor.redact(text))
        }
    }

    /// Loads every tag once. The sidebar normally only receives the newest ten;
    /// this is used by its “Load more” row and by tag searches, which need to
    /// match tags outside that window.
    @discardableResult
    func loadAllTags() async -> Bool {
        guard !isLoadingAllTags else { return false }
        let loadedTags = snapshot.refs.filter { $0.kind == .tag }.count
        guard snapshot.tagCount > loadedTags else { return false }

        isLoadingAllTags = true
        defer { isLoadingAllTags = false }
        do {
            snapshot = try await session.loadAllTags()
            reconcileBranchSelection()
            return true
        } catch {
            errorMessage = describe(error)
            return false
        }
    }

    func stashChanges() async {
        await perform { try await session.stash(message: "WIP \(Date().formatted(date: .abbreviated, time: .shortened))") }
    }

    func applyStash(index: Int, pop: Bool = true) async {
        await perform { try await session.applyStash(index: index, pop: pop) }
    }

    func dropStash(index: Int) async {
        await perform { try await session.dropStash(index: index) }
    }

    func reset(to commit: Commit, mode: ResetMode) async {
        let ok = await perform { try await session.reset(to: commit.oid, mode: mode) }
        if ok, mode == .hard { await refreshUndoNotice() }
    }

    private func refreshUndoNotice() async {
        let status = await session.undoInfo()
        undoNoticeTask?.cancel()
        guard status.canUndo, let title = status.title else {
            undoNotice = nil
            return
        }
        undoNotice = UndoNotice(title: title)
        undoNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            self?.undoNotice = nil
        }
    }

    func undoLastDestructiveAction() async {
        guard !isBusy else { return }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            snapshot = try await session.undoLastDestructiveAction()
            clearSelectedDiffSelection()
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            await refreshUndoNotice()
        } catch {
            await adoptSnapshot()
            errorMessage = describe(error)
            await refreshUndoNotice()
        }
    }

    func dismissUndoNotice() {
        undoNoticeTask?.cancel()
        undoNoticeTask = nil
        undoNotice = nil
    }

    // MARK: - Helpers

    @discardableResult
    private func perform(_ operation: () async throws -> RepoSnapshot) async -> Bool {
        guard !isBusy else { return false }
        self.beginBusy()
        defer { self.endBusy() }
        do {
            let refreshed = try await operation()
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            return true
        } catch {
            errorMessage = describe(error)
            return false
        }
    }

    /// Fetch/Pull/Push run inside a floating popup. Git's stderr progress is
    /// forwarded line by line, and failures stay readable until dismissed.
    private func performSync(
        _ sync: SyncOperation,
        heading: String? = nil,
        _ operation: (@escaping @Sendable (String) -> Void) async throws -> RepoSnapshot
    ) async {
        beginSyncPanel(sync, heading: heading ?? sync.title)
        activeSyncOperation = sync
        self.beginBusy()
        defer {
            self.endBusy()
            activeSyncOperation = nil
        }
        let panelID = syncPanel?.id
        let generation = syncGeneration

        await Task.yield()

        let progress: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendSyncProgress(line, panelID: panelID)
            }
        }

        do {
            let refreshed = try await operation(progress)
            snapshot = refreshed
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            if syncGeneration == generation {
                completeSyncPanel(L10n.tFormat("%@ complete", sync.title))
            }
        } catch {
            await adoptSnapshot()
            if isCancellation(error) {
                if syncGeneration == generation { cancelSyncPanel() }
            } else {
                failSyncPanel(describe(error))
            }
        }
    }

    private func performPull(allowAutostash: Bool, heading: String?) async {
        guard !isBusy else { return }
        let title = heading ?? L10n.t("Pull")
        beginSyncPanel(.pull, heading: title)
        activeSyncOperation = .pull
        self.beginBusy()
        defer {
            self.endBusy()
            activeSyncOperation = nil
        }
        let panelID = syncPanel?.id
        let generation = syncGeneration
        await Task.yield()
        let progress: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendSyncProgress(line, panelID: panelID)
            }
        }
        do {
            if let branch = currentLocalBranchName, isLocalOnlyBranch(named: branch) {
                if syncGeneration == generation {
                    completeSyncPanel(L10n.t("仅本地分支，未关联远端，已跳过拉取"))
                }
                return
            }
            let outcome = try await session.pullCurrentBranch(
                allowAutostash: allowAutostash,
                strategy: pullStrategy,
                progress: progress
            )
            snapshot = outcome.snapshot
            await reconcileSelectionAfterMutation()
            errorMessage = nil
            if outcome.needsConfirmation {
                if syncGeneration == generation { dismissSyncPanel() }
                pullConfirmation = PullConfirmation(
                    branchName: outcome.snapshot.status.branch.displayName,
                    dirtyPaths: outcome.dirtyPaths
                )
                return
            }
            if outcome.autostashConflict {
                errorMessage = L10n.t("已拉取更新，但恢复本地改动时产生冲突；本地改动保留在 stash 中，请解决冲突后手动处理 stash")
            }
            if syncGeneration == generation {
                completeSyncPanel(L10n.tFormat("%@ complete", L10n.t("Pull")))
            }
        } catch {
            await adoptSnapshot()
            if isCancellation(error) {
                if syncGeneration == generation { cancelSyncPanel() }
            } else {
                failSyncPanel(describe(error))
            }
        }
    }

    private func adoptSnapshot() async {
        let latest = await session.currentSnapshot()
        guard latest.snapshotRevision >= snapshot.snapshotRevision else { return }
        snapshot = latest
        await reconcileSelectionAfterMutation()
    }

    // MARK: - Sync popup

    private func beginSyncPanel(
        _ sync: SyncOperation,
        heading: String? = nil,
        message: String? = nil
    ) {
        syncAutoDismissTask?.cancel()
        syncPanel = SyncState(
            operation: sync,
            heading: heading ?? sync.title,
            phase: .running,
            message: message ?? L10n.tFormat("%@…", sync.title)
        )
    }

    private func appendSyncProgress(_ rawLine: String, panelID: UUID? = nil) {
        guard var panel = syncPanel, panel.phase == .running else { return }
        if let panelID, panel.id != panelID { return }
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if panel.lines.last != line {
            panel.lines.append(String(line.prefix(600)))
            if panel.lines.count > 120 {
                panel.lines.removeFirst(panel.lines.count - 120)
            }
        }
        panel.detail = String(line.prefix(600))
        if let fraction = fraction(from: line) {
            panel.fraction = fraction
        }
        syncPanel = panel
    }

    private func completeSyncPanel(_ message: String) {
        guard var panel = syncPanel else { return }
        panel.phase = .success
        panel.message = message
        panel.detail = nil
        panel.fraction = 1
        syncPanel = panel
        scheduleSyncAutoDismiss()
    }

    private func failSyncPanel(_ message: String) {
        guard var panel = syncPanel else { return }
        panel.phase = .failure
        panel.message = L10n.t("Operation failed")
        panel.detail = message
        panel.fraction = nil
        syncPanel = panel
        // Failure stays readable/copyable until the user dismisses it (S5).
    }

    private func makeSyncResults(
        successes: [String],
        skipped: [String],
        skippedDetail: String,
        failures: [(branch: String, detail: String)]
    ) -> [SyncResultLine] {
        var rows: [SyncResultLine] = []
        rows.append(contentsOf: successes.map {
            SyncResultLine(branch: $0, detail: nil, tone: .success)
        })
        rows.append(contentsOf: skipped.map {
            SyncResultLine(branch: $0, detail: skippedDetail, tone: .skipped)
        })
        rows.append(contentsOf: failures.map {
            SyncResultLine(branch: $0.branch, detail: $0.detail, tone: .failure)
        })
        return rows
    }

    private func finishPartialSyncPanel(
        successCount: Int,
        skippedCount: Int,
        failureCount: Int,
        results: [SyncResultLine]
    ) {
        guard var panel = syncPanel else { return }
        panel.phase = .failure
        if skippedCount > 0 {
            panel.message = L10n.tFormat(
                "部分完成：成功 %d 个，跳过 %d 个，失败 %d 个",
                successCount,
                skippedCount,
                failureCount
            )
        } else {
            panel.message = L10n.tFormat(
                "部分完成：成功 %d 个，失败 %d 个",
                successCount,
                failureCount
            )
        }
        panel.detail = nil
        panel.results = results
        panel.fraction = nil
        syncPanel = panel
    }

    private func cancelSyncPanel(message: String? = nil) {
        guard var panel = syncPanel else { return }
        panel.phase = .cancelled
        panel.message = message ?? L10n.t("已取消")
        panel.detail = nil
        panel.fraction = nil
        syncPanel = panel
        scheduleSyncAutoDismiss()
    }

    func dismissSyncPanel() {
        syncAutoDismissTask?.cancel()
        syncAutoDismissTask = nil
        syncPanel = nil
    }

    /// Success/cancelled popups fade out after two seconds; failures persist.
    private func scheduleSyncAutoDismiss() {
        syncAutoDismissTask?.cancel()
        syncAutoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.dismissSyncPanel()
        }
    }

    // MARK: - Copy notice

    /// Single entry point used by the menu, sidebar and toolbar. Writing the
    /// pasteboard belongs here, not at individual call sites: the menu used to
    /// show the confirmation without actually copying anything.
    @discardableResult
    func copyBranchName() -> Bool {
        let name = branch.displayName
        guard !name.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(name, forType: .string) else { return false }
        notifyCopied(name)
        return true
    }

    func notifyCopied(_ branchName: String) {
        copyAutoDismissTask?.cancel()
        copyNotice = CopyNotice(branchName: branchName)
        copyAutoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.copyNotice = nil
        }
    }

    func dismissCopyNotice() {
        copyAutoDismissTask?.cancel()
        copyAutoDismissTask = nil
        copyNotice = nil
    }

    /// Extract the newest percentage from a Git progress line such as
    /// `Receiving objects: 42% (420/1000), 1.2 MiB | 3.4 MiB/s`.
    private func fraction(from line: String) -> Double? {
        guard let percent = line.firstIndex(of: "%"), percent > line.startIndex else { return nil }
        var digits = ""
        var index = line.index(before: percent)
        while index >= line.startIndex, line[index].isNumber {
            digits.insert(line[index], at: digits.startIndex)
            if index == line.startIndex { break }
            index = line.index(before: index)
        }
        guard !digits.isEmpty, let value = Double(digits) else { return nil }
        return min(max(value / 100, 0), 1)
    }

    private func isMissingUpstream(_ error: Error) -> Bool {
        let message = describe(error).lowercased()
        return message.contains("no upstream branch")
            || message.contains("no tracking information")
            || message.contains("set-upstream")
    }

    func describe(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return SecretRedactor.redact(text)
    }
}
