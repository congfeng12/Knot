import AppKit
import DesignSystem
import Combine
import Foundation
import GitKit
import PlatformKit
import RepoKit
import SwiftUI

/// What the main window shows after launch.
enum StartupBehavior: String, CaseIterable, Identifiable {
    case restoreLast = "restoreLast"
    case home = "home"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .restoreLast: return L10n.t("打开上次关闭的项目")
        case .home: return L10n.t("进入软件首页")
        }
    }
}

/// Progress of an in-app update download/install.
enum UpdateInstallState: Equatable {
    case idle
    case downloading(progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case extracting
    case installing
    case restarting
    case failed(String)
}

/// Application-level state: git discovery, recent repositories and the active repository view model.
@MainActor
final class AppModel: ObservableObject {
    struct RepoTab: Identifiable {
        let id: UUID
        let url: URL
        let model: RepoViewModel
        /// Repository/service name derived from the Git remote at open time.
        let serviceName: String?

        var title: String { url.lastPathComponent }
    }

    /// Progress for opening repositories from a repository-picker selection.
    /// The modal card animates between updates and clears once every new
    /// repository has been opened (or skipped when already open).
    struct BatchOpenProgress: Identifiable, Equatable {
        let id = UUID()
        let sourceName: String
        var total: Int
        var completed: Int
        var currentName: String?
        var failures: Int

        var fraction: Double {
            guard total > 0 else { return 0 }
            return Double(completed) / Double(total)
        }
    }

    /// Clone flow shown as an animated progress card over the clone sheet.
    struct CloneProgress: Identifiable, Equatable {
        enum Phase: Equatable {
            case running
            case success
            case failure
        }

        let id: UUID
        let remote: String
        let destination: URL
        let displayName: String
        var phase: Phase = .running
        var metrics = GitCloneProgress()
        var errorMessage: String?
        /// Activation failures happen after the clone has already written to
        /// disk; retrying the clone would fail on the non-empty destination.
        var canRetry = true

        var fraction: Double {
            phase == .success ? 1 : metrics.fraction
        }
    }

    /// Identifies the project whose custom name is being edited.
    struct ProjectRemarkEditor: Identifiable {
        let id = UUID()
        let url: URL
        let initialName: String
    }

    /// New-group or rename-group editor request. When `assignProjectURL` is
    /// present the project is assigned to the created group on save.
    struct ProjectGroupEditor: Identifiable {
        let id = UUID()
        let groupID: UUID?
        let initialName: String
        let assignProjectURL: URL?
    }

    /// 菜单只需少量派生状态；避免把 RepoViewModel 的每次发布（例如 commitMessage
    /// 逐字输入）全量转发给 AppModel，从而重建根视图与整个菜单树。
    struct MenuSnapshot: Equatable {
        var hasRepo = false
        var canCommit = false
        var amendLastCommit = false
        var branchDisplayName = ""
        var historyCurrentBranchOnly = false
        var hasStashes = false
    }

    @Published private(set) var recentRepositories: [URL] = []
    /// User-defined project names keyed by canonical repository path.
    @Published private(set) var projectRemarks: [String: String] = [:]
    /// Non-nil while the custom project name sheet is open.
    @Published var projectRemarkEditor: ProjectRemarkEditor?
    /// Project column grouping state, keyed by canonical project location.
    @Published private(set) var projectGroups: [ProjectGroup] = []
    @Published private(set) var projectGroupAssignments: [String: UUID] = [:]
    @Published private(set) var collapsedProjectGroupIDs: Set<UUID> = []
    @Published var projectGroupEditor: ProjectGroupEditor?
    /// Collapsed automatic worktree groups, keyed by canonical common Git dir.
    @Published private(set) var collapsedWorktreeGroupKeys: Set<String> = []
    /// Latest observed file-change timestamp per open project, keyed by
    /// canonical repository path. Used when sorting the project column by
    /// recent file activity.
    @Published private(set) var projectLastFileChangeDates: [String: Date] = [:]
    /// Clone failures shown inside the clone sheet instead of only in the
    /// repository window's global alert.
    @Published var cloneError: String?
    /// Animated progress card content for the active clone operation.
    @Published private(set) var cloneProgress: CloneProgress?
    /// Project details for a recent repository that is not the active model,
    /// so Home can show the overview without opening a tab.
    @Published private(set) var standaloneProjectDetail: RepoViewModel.ProjectDetailState?
    @Published private(set) var tabs: [RepoTab] = []
    @Published private(set) var activeTabID: UUID?
    /// Monotonic token only used to stop a slow startup restore when the user
    /// explicitly opens/clones/creates another repository. Explicit opens do
    /// not preempt each other (they all complete into their own tabs).
    private var restoreEpoch = 0
    private var restoreLoadTask: Task<Void, Never>?
    private var batchOpenGeneration = 0
    /// Tabs that already had their one-shot fetch-on-open opportunity.
    private var fetchOnOpenTriggeredTabs: Set<UUID> = []
    private var locationKeyCache: [String: String] = [:]
    private var normalizedPathCache: [String: String] = [:]
    private var workingOperationCount = 0
    private var inFlightOpens: [String: Task<Void, Never>] = [:]
    /// Home is a first-class state, not "no repositories are open": every tab
    /// stays alive while the welcome screen is shown.
    @Published private(set) var isShowingHome = true
    @Published private(set) var viewModel: RepoViewModel? {
        didSet { observeViewModel() }
    }
    /// 全局测试环境发布中心：跨项目排队、线程池并发调度与 Drone 打包监控。
    let testEnvironmentReleaseCenter = TestEnvironmentReleaseCenter()

    /// 分支右键「发布到测试环境…」的唯一入口：校验后立即创建测试发布草稿。
    func startTestEnvironmentRelease(from model: RepoViewModel, sourceBranch name: String) {
        guard model.validateTestEnvironmentRelease(sourceBranch: name) else { return }
        _ = testEnvironmentReleaseCenter.addDraft(model: model, sourceBranch: name)
    }
    private var viewModelObservation: AnyCancellable?
    private var menuRefreshScheduled = false
    @Published private(set) var menuSnapshot = MenuSnapshot()
    @Published var errorMessage: String?
    @Published var isWorking = false
    @Published var showCloneSheet = false
    @Published var showNewBranchSheet = false
    @Published var showMergeSheet = false
    /// 设置页直接嵌入主应用窗口显示，不再打开独立设置窗口。
    @Published var showSettings = false
    /// Worktree management sheet and its create sub-flow.
    @Published var showWorktreeSheet = false
    @Published var showWorktreeCreateSheet = false
    @Published var worktreeCreatePresetBranch: String?
    @Published private(set) var worktreeCreateFromList = false
    @Published private(set) var worktreeActionError: String?
    @Published private(set) var isWorktreeOperationRunning = false
    /// Tabs whose working directory disappeared externally. They are marked
    /// for a closable/manual-refresh state and stop automatic monitoring.
    @Published private(set) var missingWorkspacePaths: Set<String> = []
    /// Ensures closing and reopening the main window never replays launch
    /// workspace restoration.
    private var hasRestoredLaunchWorkspace = false
    /// Modal progress card shown while a selected parent folder's child
    /// repositories are being opened into project tabs.
    @Published private(set) var batchOpenProgress: BatchOpenProgress?
    /// The new-tab chooser lists already open and recent projects before
    /// offering a folder picker. It is a sheet so both the tab strip and the
    /// ⌘T menu command share the same flow.
    @Published var showNewTabSheet = false
    /// Mirrors `NavigationSplitView`'s sidebar state so the View menu can say
    /// “Hide Sidebar” while the sidebar is visible.
    @Published var isSidebarVisible = true
    /// Hover hint currently shown under a toolbar control, if any.
    @Published var toolbarHint: ToolbarHint?
    @Published private(set) var gitAvailable = true
    @Published private(set) var gitExecutablePath = L10n.t("未找到")
    /// The startup fetch is tracked so closing/switching repositories cannot
    /// leave a background refresh running against the old repository.
    private var fetchOnOpenTask: Task<Void, Never>?
    @Published private(set) var gitVersion = ""
    @Published private(set) var availableUpdate: AppUpdateInfo?
    @Published private(set) var isCheckingForUpdates = false
    @Published private(set) var updateStatus: String?
    /// Download/extract/install progress for the update flow.
    @Published private(set) var updateInstallState: UpdateInstallState = .idle
    private var updateInstallTask: Task<Void, Never>?
    private var updateInstallGeneration = 0
    private var didCheckForUpdates = false

    /// Persisted project tab state so reopening the app with the tab bar
    /// enabled restores every open tab and selects the one that was active.
    private static let openTabPathsKey = "settings.openTabPaths"
    private static let activeTabPathKey = "settings.activeTabPath"
    private static let tabsShowingHomeKey = "settings.openTabsShowingHome"
    private static let batchOpenMinimumDisplayDuration: TimeInterval = 0.45
    static let cloneSuccessDisplayDuration: TimeInterval = 0.65

    private var store = RecentRepositoriesStore()
    private var remarkStore = ProjectRemarkStore()
    private var groupStore = ProjectGroupStore()
    private var standaloneProjectDetailTask: Task<Void, Never>?

    /// Preview/debug launches (any `KNOT_*` environment flag) are isolated
    /// from the real project column, recent list and workspace backup.
    private var isEphemeralWorkspace: Bool { WorkspaceEnvironment.isEphemeral }
    private var executor: GitExecutor?
    private var bootstrapTask: Task<Bool, Never>?
    private var watcher: RepoWatcher?
    private var scheduledRefresh: Task<Void, Never>?
    private var refreshExecutionTask: Task<Void, Never>?
    private var refreshExecutionGeneration = 0
    private var pendingRefreshGit = false
    private var pendingRefreshWorktree = false
    private var periodicRefresh: Task<Void, Never>?
    private var projectLastFileChangeTasks: [String: Task<Void, Never>] = [:]
    /// While restoring saved tabs, intermediate opens must not overwrite the
    /// persisted tab list or start monitoring/fetch work for every tab.
    private var isRestoringTabs = false
    #if DEBUG
    private var previewWindow: NSWindow?
    #endif

    init() {
        GitCredentialRegistry.shared.setProvider(GiteaGitCredential.provider)
        if !isEphemeralWorkspace {
            WorkspaceSnapshotStore.restoreIfNeeded()
        }
        recentRepositories = store.load()
        projectRemarks = remarkStore.load()
        let groupState = groupStore.load()
        projectGroups = groupState.groups
        projectGroupAssignments = groupState.assignments
        collapsedProjectGroupIDs = groupState.collapsedGroupIDs
        collapsedWorktreeGroupKeys = Set(
            UserDefaults.standard.stringArray(forKey: WorktreeProjectGrouping.collapsedDefaultsKey) ?? []
        )
        ReleaseProjectProfileStore.restoreProjectIntegrationConfigurationsIfNeeded()
    }

    static var gitMissingMessage: String { L10n.t("GitNotAvailable") }

    /// True when the currently displayed error is the "git is missing" report.
    var isGitMissingError: Bool { errorMessage == Self.gitMissingMessage }

    /// Discovers git once per launch. Concurrent callers share a single probe,
    /// and a transient failure (slow xcrun shim, machine still starting up) is
    /// retried before anything is reported to the user.
    @discardableResult
    func bootstrap(force: Bool = false) async -> Bool {
        if executor != nil, !force { return true }
        if let inFlight = bootstrapTask {
            let ok = await inFlight.value
            if executor != nil || !force { return ok }
        }
        let task = Task { @MainActor in await self.performBootstrap() }
        bootstrapTask = task
        let ok = await task.value
        bootstrapTask = nil
        return ok
    }

    @discardableResult
    private func performBootstrap() async -> Bool {
        for attempt in 0..<3 {
            if let located = await GitExecutableLocator.locateWorking() {
                executor = located.executor
                gitExecutablePath = located.executor.executableURL.path
                gitVersion = located.version.raw
                gitAvailable = true
                KnotLog.info(.app, "git located at \(located.executor.executableURL.path), version \(located.version.raw)")
                // A previous failure must not leave a stale alert behind.
                if isGitMissingError { errorMessage = nil }
                return true
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: UInt64(300_000_000) * UInt64(attempt + 1))
            }
        }
        // A re-probe must never invalidate a git that already worked.
        if executor != nil { return true }
        // Staying quiet here is deliberate: a slow first launch used to raise a
        // modal alert on startup even though git was installed. The banner on
        // the welcome screen reports the state instead, and any action that
        // needs git asks again (and then shows the alert if it really is gone).
        gitAvailable = false
        KnotLog.warning(.app, "git executable not found after three attempts")
        return false
    }

    /// Returns the executor, re-probing once before reporting git as missing.
    private func resolvedExecutor() async -> GitExecutor? {
        if await bootstrap() { return executor }
        if await bootstrap(force: true) { return executor }
        errorMessage = Self.gitMissingMessage
        return nil
    }

    /// Settings needs Git for global config even when the home screen is
    /// showing. Expose the same executor without leaking the bootstrap task.
    func settingsGitExecutor() async -> GitExecutor? {
        await resolvedExecutor()
    }

    // MARK: - Updates

    var isUpdating: Bool {
        switch updateInstallState {
        case .downloading, .extracting, .installing, .restarting:
            return true
        case .idle, .failed:
            return false
        }
    }

    /// Checks GitHub Releases. Automatic checks stay silent when offline; a
    /// manual check always reports a status so the button never appears dead.
    func checkForUpdates(manual: Bool = false) async {
        guard !isCheckingForUpdates, !isUpdating else { return }
        isCheckingForUpdates = true
        defer { isCheckingForUpdates = false }

        do {
            let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            // 更新检查走公开 Releases API / Atom 回退，不读取本机 GitHub 令牌；
            // 启动时读取旧版登录钥匙串会在签名变化后反复弹出系统密码授权框。
            let release = try await UpdateChecker.latestRelease(
                currentVersion: current
            )
            if let release, UpdateChecker.isNewer(release.version, than: current) {
                availableUpdate = release
                updateStatus = L10n.tFormat("发现新版本 %@", release.version)
            } else {
                availableUpdate = nil
                updateInstallState = .idle
                if manual { updateStatus = L10n.t("当前已是最新版本") }
            }
        } catch {
            availableUpdate = nil
            if manual {
                updateStatus = L10n.tFormat("检查更新失败：%@", describe(error))
            }
        }
    }

    /// Downloads the release zip with progress, validates/extracts the app
    /// bundle, swaps it in after this process exits, and relaunches Knot.
    func startUpdateInstall() {
        guard !isUpdating else { return }
        guard let update = availableUpdate else { return }
        guard let downloadURL = update.preferredDownloadURL else {
            updateInstallState = .failed(UpdateInstallError.missingDownloadURL.localizedDescription)
            return
        }
        guard let checksumURL = update.checksumURL else {
            updateInstallState = .failed(UpdateInstallError.checksumUnavailable.localizedDescription)
            return
        }
        updateInstallState = .downloading(
            progress: 0,
            receivedBytes: 0,
            totalBytes: Int64(update.downloadSize ?? 0)
        )
        updateInstallTask?.cancel()
        updateInstallGeneration += 1
        let generation = updateInstallGeneration
        updateInstallTask = Task { [weak self] in
            guard let self else { return }
            do {
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("knot-update-\(UUID().uuidString)", isDirectory: true)
                var keepRootForInstaller = false
                defer {
                    if !keepRootForInstaller {
                        try? FileManager.default.removeItem(at: root)
                    }
                }
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let zipURL = root.appendingPathComponent("update.zip")
                let progressHandler: @Sendable (UpdateDownloadProgress) -> Void = { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.updateInstallGeneration == generation else { return }
                        self.applyUpdateDownloadProgress(progress)
                    }
                }
                let expectedChecksum = try await AppUpdateInstaller.fetchExpectedChecksum(
                    from: checksumURL,
                    archiveName: downloadURL.lastPathComponent
                )
                try Task.checkCancellation()
                guard self.updateInstallGeneration == generation else { return }
                try await AppUpdateInstaller.download(
                    from: downloadURL,
                    to: zipURL,
                    expectedSize: update.downloadSize.map(Int64.init),
                    onProgress: progressHandler
                )
                try Task.checkCancellation()
                guard self.updateInstallGeneration == generation else { return }
                try await AppUpdateInstaller.verifyChecksumInBackground(
                    of: zipURL,
                    expectedHex: expectedChecksum
                )
                try Task.checkCancellation()
                guard self.updateInstallGeneration == generation else { return }
                self.updateInstallState = .extracting
                let appURL = try await AppUpdateInstaller.extractApp(
                    from: zipURL,
                    expectedVersion: update.version
                )
                try Task.checkCancellation()
                guard self.updateInstallGeneration == generation else { return }
                self.updateInstallState = .installing
                try AppUpdateInstaller.scheduleInstallAndRelaunch(sourceApp: appURL)
                keepRootForInstaller = true
                guard self.updateInstallGeneration == generation else { return }
                self.updateInstallState = .restarting
                // Persist the project column before the bundle is replaced so
                // the relaunched app restores every open tab.
                self.persistWorkspaceForRelaunch()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    NSApplication.shared.terminate(nil)
                }
            } catch is CancellationError {
                guard self.updateInstallGeneration == generation else { return }
                self.updateInstallState = .idle
            } catch {
                guard self.updateInstallGeneration == generation else { return }
                if let urlError = error as? URLError, urlError.code == .cancelled {
                    self.updateInstallState = .idle
                } else {
                    self.updateInstallState = .failed(self.describe(error))
                }
            }
            guard self.updateInstallGeneration == generation else { return }
            self.updateInstallTask = nil
        }
    }

    private func applyUpdateDownloadProgress(_ progress: UpdateDownloadProgress) {
        guard case .downloading = updateInstallState else { return }
        updateInstallState = .downloading(
            progress: progress.fraction,
            receivedBytes: progress.receivedBytes,
            totalBytes: progress.totalBytes
        )
    }

    func cancelUpdateInstall() {
        guard isUpdating else { return }
        updateInstallGeneration += 1
        updateInstallTask?.cancel()
        updateInstallTask = nil
        updateInstallState = .idle
    }

    #if DEBUG
    /// UI review hook: show an available update in Settings → About without network access.
    func previewUpdatePromptForDebug() {
        guard let url = URL(string: "https://github.com/congfeng12/Knot/releases") else { return }
        let release = AppUpdateInfo(
            version: "0.9.0-beta",
            name: "Knot 0.9.0-beta",
            htmlURL: url,
            notes: "本次更新改进合并代码评审体验，并修复若干问题。",
            assets: []
        )
        availableUpdate = release
        updateStatus = L10n.tFormat("发现新版本 %@", release.version)
        showSettings = true
    }
    #endif

    func checkForUpdatesIfNeeded() async {
        guard !didCheckForUpdates else { return }
        didCheckForUpdates = true
        guard UserDefaults.standard.object(forKey: "settings.autoCheckUpdates") as? Bool ?? true else { return }
        // Leave startup network I/O to the repository/fetch path initially.
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        guard !Task.isCancelled else { return }
        await checkForUpdates(manual: false)
    }

    // MARK: - Repository lifecycle

    func chooseRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.t("Open")
        panel.message = L10n.t("Choose a Git repository folder or a parent folder")
        if panel.runModal() == .OK {
            let urls = panel.urls
            guard !urls.isEmpty else { return }
            Task { await openRepositorySelection(at: urls) }
        }
    }

    /// Opens the folders selected in the repository picker. Each selection can
    /// be a repository (or a subdirectory inside one) or a plain parent folder
    /// whose visible child repositories are scanned up to ten levels below it
    /// and loaded. A folder whose `.git` is an unborn empty repository (for
    /// example a mistakenly initialized container directory) is treated as a
    /// parent and scanned for nested projects instead. Repositories are
    /// deduplicated against already-open tabs and within the selection itself
    /// before batch opening.
    func openRepositorySelection(at urls: [URL]) async {
        guard !urls.isEmpty else { return }
        hasRestoredLaunchWorkspace = true
        guard let executor = await resolvedExecutor() else { return }

        var discovered: [URL] = []
        var preopenedRepositories: [String: GitRepository] = [:]
        var seen = Set<String>()
        var failures: [String] = []

        func appendDiscovered(_ url: URL) {
            let key = self.locationKey(url)
            guard seen.insert(key).inserted else { return }
            discovered.append(url)
        }

        func scanChildren(of folder: URL) async throws -> [URL] {
            try await Task.detached(priority: .userInitiated) {
                try RepositoryDirectoryScanner.repositorySubdirectories(in: folder)
            }.value
        }

        for url in urls {
            let selectedIsUnborn = RepositoryDirectoryScanner.isUnbornRepository(at: url)
            if selectedIsUnborn {
                do {
                    let children = try await scanChildren(of: url)
                    if !children.isEmpty {
                        for child in children {
                            appendDiscovered(child)
                        }
                        continue
                    }
                } catch {
                    failures.append("\(url.lastPathComponent)：\(describe(error))")
                    continue
                }
            }
            do {
                let repository = try await GitRepository.open(at: url, executor: executor)
                if !selectedIsUnborn,
                   RepositoryDirectoryScanner.isUnbornRepository(at: repository.rootURL) {
                    do {
                        let children = try await scanChildren(of: url)
                        if !children.isEmpty {
                            for child in children {
                                appendDiscovered(child)
                            }
                            continue
                        }
                    } catch {
                        failures.append("\(url.lastPathComponent)：\(describe(error))")
                        continue
                    }
                }
                preopenedRepositories[self.locationKey(repository.rootURL)] = repository
                appendDiscovered(repository.rootURL)
                continue
            } catch let error as GitError {
                guard case .notARepository = error else {
                    failures.append("\(url.lastPathComponent)：\(describe(error))")
                    continue
                }
            } catch {
                failures.append("\(url.lastPathComponent)：\(describe(error))")
                continue
            }

            do {
                let children = try await scanChildren(of: url)
                if children.isEmpty {
                    failures.append(L10n.tFormat(
                        "%@ 不是 Git 仓库，也没有找到包含 Git 仓库的子目录。",
                        url.path
                    ))
                } else {
                    for child in children {
                        appendDiscovered(child)
                    }
                }
            } catch {
                failures.append("\(url.lastPathComponent)：\(describe(error))")
            }
        }

        var existingTabIDs: [String: UUID] = [:]
        for tab in tabs {
            let key = self.locationKey(tab.url)
            if existingTabIDs[key] == nil {
                existingTabIDs[key] = tab.id
            }
        }
        let pending = discovered.filter { existingTabIDs[self.locationKey($0)] == nil }
        if pending.isEmpty {
            if let match = discovered.first(where: { existingTabIDs[self.locationKey($0)] != nil }),
               let tabID = existingTabIDs[self.locationKey(match)] {
                selectTab(tabID)
            }
            if !failures.isEmpty {
                errorMessage = self.selectionFailureMessage(failures)
            }
            return
        }

        let sourceName: String
        if urls.count == 1 {
            sourceName = urls[0].lastPathComponent
        } else {
            sourceName = L10n.tFormat("已选择 %d 个项目", urls.count)
        }
        await openChildRepositories(
            at: pending,
            sourceName: sourceName,
            initialFailures: failures,
            preopenedRepositories: preopenedRepositories
        )
    }

    /// Opens each discovered repository in one batch, skipping ones that are
    /// already open. Progress is driven through `batchOpenProgress` so the
    /// modal overlay can animate in, update for every project, and fade out.
    private func openChildRepositories(
        at children: [URL],
        sourceName: String,
        initialFailures: [String] = [],
        preopenedRepositories: [String: GitRepository] = [:]
    ) async {
        var existingKeys = Set(tabs.map { self.locationKey($0.url) })
        var pending: [URL] = []
        for child in children {
            guard existingKeys.insert(self.locationKey(child)).inserted else { continue }
            pending.append(child)
        }

        guard !pending.isEmpty else {
            if let first = children.first(where: { child in
                tabs.contains { self.sameLocation($0.url, child) }
            }), let tab = tabs.first(where: { self.sameLocation($0.url, first) }) {
                selectTab(tab.id)
            }
            if !initialFailures.isEmpty {
                errorMessage = self.selectionFailureMessage(initialFailures)
            }
            return
        }

        batchOpenGeneration &+= 1
        let batchGeneration = batchOpenGeneration
        let startedAt = Date()
        KnotMotion.perform(KnotMotion.modalSpring) {
            batchOpenProgress = BatchOpenProgress(
                sourceName: sourceName,
                total: pending.count,
                completed: 0,
                currentName: pending.first?.lastPathComponent,
                failures: initialFailures.count
            )
        }

        var openedTabIDs: [UUID] = []
        var failures = initialFailures
        for (index, child) in pending.enumerated() {
            guard batchGeneration == batchOpenGeneration, !Task.isCancelled else { return }
            batchOpenProgress?.currentName = child.lastPathComponent
            let beforeIDs = Set(tabs.map(\.id))
            let failure = await openRepositoryDetailed(
                at: child,
                selectAfterOpen: false,
                reportsError: false,
                preopenedRepository: preopenedRepositories[self.locationKey(child)]
            )
            guard batchGeneration == batchOpenGeneration, !Task.isCancelled else { return }
            if let added = tabs.first(where: { !beforeIDs.contains($0.id) }) {
                openedTabIDs.append(added.id)
            } else if let failure {
                failures.append("\(child.lastPathComponent)：\(failure)")
            }
            KnotMotion.perform(KnotMotion.panel) {
                batchOpenProgress?.completed = index + 1
                batchOpenProgress?.currentName = index + 1 < pending.count
                    ? pending[index + 1].lastPathComponent
                    : nil
                batchOpenProgress?.failures = failures.count
            }
        }

        // Keep the animated card visible long enough to read even when
        // repositories open very quickly.
        let elapsed = Date().timeIntervalSince(startedAt)
        if elapsed < Self.batchOpenMinimumDisplayDuration {
            let remaining = Self.batchOpenMinimumDisplayDuration - elapsed
            try? await Task.sleep(
                nanoseconds: UInt64(remaining * 1_000_000_000)
            )
        }
        guard batchGeneration == batchOpenGeneration, !Task.isCancelled else { return }
        KnotMotion.perform(KnotMotion.panel) {
            batchOpenProgress = nil
        }

        if let firstID = openedTabIDs.first {
            selectTab(firstID)
        }
        if !failures.isEmpty {
            if openedTabIDs.isEmpty {
                errorMessage = self.selectionFailureMessage(failures)
            } else {
                errorMessage = L10n.tFormat(
                    "已加载 %d 个项目，%d 个打开失败：\n%@",
                    openedTabIDs.count,
                    failures.count,
                    failures.joined(separator: "\n")
                )
            }
        }
    }

    private func selectionFailureMessage(_ failures: [String]) -> String {
        if failures.count == 1 {
            return failures[0]
        }
        return L10n.tFormat(
            "未能打开所选项目：\n%@",
            failures.joined(separator: "\n")
        )
    }

    func openRepository(at url: URL, selectAfterOpen: Bool = true) async {
        hasRestoredLaunchWorkspace = true
        let key = self.locationKey(url)
        if let existing = inFlightOpens[key] {
            await existing.value
            if selectAfterOpen,
               let tab = tabs.first(where: { self.sameLocation($0.url, url) }) {
                selectTab(tab.id)
            }
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.openRepositoryDetailed(
                at: url,
                selectAfterOpen: selectAfterOpen,
                reportsError: true
            )
        }
        inFlightOpens[key] = task
        await task.value
        inFlightOpens.removeValue(forKey: key)
    }

    /// Opens one repository. Returns a failure description instead of relying
    /// on the shared `errorMessage` channel so batch imports cannot lose or
    /// overwrite per-selector failures when another open request runs
    /// concurrently.
    private func openRepositoryDetailed(
        at url: URL,
        selectAfterOpen: Bool,
        reportsError: Bool,
        preopenedRepository: GitRepository? = nil
    ) async -> String? {
        // Clicking a tab or an already-open recent repository must never create
        // a second session for the same directory.
        if let existing = tabs.first(where: { self.sameLocation($0.url, url) }) {
            if selectAfterOpen { selectTab(existing.id) }
            return nil
        }
        guard let executor = await resolvedExecutor() else {
            return reportsError ? errorMessage : L10n.t("GitNotAvailable")
        }
        // Any explicit user open cancels a slow startup restore without
        // dropping concurrent explicit opens into other repositories.
        restoreEpoch &+= 1
        self.restoreLoadTask?.cancel()
        self.restoreLoadTask = nil
        self.beginWorking()
        defer { self.endWorking() }
        do {
            let repository: GitRepository
            if let preopenedRepository {
                repository = preopenedRepository
            } else {
                repository = try await GitRepository.open(at: url, executor: executor)
            }
            // A concurrent open may have won while this one was resolving.
            if let existing = tabs.first(where: { self.sameLocation($0.url, repository.rootURL) }) {
                if selectAfterOpen { selectTab(existing.id) }
                return nil
            }
            try await activate(
                repository: repository,
                selectAfterOpen: selectAfterOpen
            )
            trace("opened repository: \(repository.rootURL.path)")
            KnotLog.info(.app, "repository opened: \(repository.rootURL.path)")
            #if DEBUG
            // UI review hook (KNOT_SNAPSHOT): open a branch detail sheet.
            if let name = DebugFlags.string("KNOT_PREVIEW_BRANCH_DETAIL"),
               !name.isEmpty {
                viewModel?.loadBranchDetail(branch: name)
                if DebugFlags.string("KNOT_PREVIEW_DETAIL_WINDOW") == "1",
                   let model = viewModel {
                    let hosting = NSHostingController(
                        rootView: BranchDetailSheet(model: model, onClose: {})
                    )
                    let window = NSWindow(contentViewController: hosting)
                    window.title = "Branch detail preview"
                    window.setContentSize(NSSize(width: 540, height: 640))
                    window.makeKeyAndOrderFront(nil)
                    previewWindow = window
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        guard let view = window.contentView,
                              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                        view.cacheDisplay(in: view.bounds, to: rep)
                        if let data = rep.representation(using: .png, properties: [:]) {
                            try? data.write(to: URL(fileURLWithPath: "/tmp/knot-preview-detail.png"))
                        }
                    }
                }
            }
            #endif
            return nil
        } catch {
            let message = self.describe(error)
            if reportsError {
                errorMessage = message
            }
            trace("open failed: \(message)")
            KnotLog.error(.app, "repository open failed at \(url.path): \(message)")
            return message
        }
    }

    func createRepository(at url: URL) async {
        guard let executor = await resolvedExecutor() else { return }
        restoreEpoch &+= 1
        self.restoreLoadTask?.cancel()
        self.restoreLoadTask = nil
        self.beginWorking()
        defer { self.endWorking() }
        do {
            let repository = try await GitRepository.initialize(at: url, executor: executor)
            try await activate(repository: repository)
        } catch {
            errorMessage = describe(error)
        }
    }

    func chooseNewRepositoryLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.t("Create")
        panel.message = L10n.t("Choose a folder to initialize as a Git repository")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await createRepository(at: url) }
        }
    }

    @discardableResult
    func clone(remote: String, destination: URL) async -> Bool {
        cloneError = nil
        let progressID = UUID()
        let displayName = destination.lastPathComponent.isEmpty
            ? destination.path
            : destination.lastPathComponent
        KnotMotion.perform(KnotMotion.modalSpring) {
            cloneProgress = CloneProgress(
                id: progressID,
                remote: remote,
                destination: destination,
                displayName: displayName
            )
        }
        guard let executor = await resolvedExecutor() else {
            guard !Task.isCancelled else {
                clearCloneProgress()
                return false
            }
            let message = L10n.t("未找到可用的 git")
            cloneError = message
            updateCloneProgress(id: progressID) {
                $0.phase = .failure
                $0.errorMessage = message
                $0.canRetry = true
            }
            return false
        }
        guard !Task.isCancelled else {
            clearCloneProgress()
            return false
        }
        restoreEpoch &+= 1
        self.restoreLoadTask?.cancel()
        self.restoreLoadTask = nil
        self.beginWorking()
        defer { self.endWorking() }

        let progress: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor [weak self] in
                self?.consumeCloneProgress(line, id: progressID)
            }
        }

        let repository: GitRepository
        do {
            repository = try await GitRepository.clone(
                from: remote,
                to: destination,
                executor: executor,
                progress: progress
            )
        } catch {
            if self.isCancellation(error) {
                errorMessage = nil
                clearCloneProgress()
            } else {
                let message = describe(error)
                cloneError = message
                updateCloneProgress(id: progressID) {
                    $0.phase = .failure
                    $0.errorMessage = message
                    $0.canRetry = true
                }
            }
            return false
        }

        // The clone already exists on disk. If activation fails (permissions,
        // missing work tree, a stale repository lock), say so explicitly
        // instead of reporting it as a failed clone.
        do {
            try await activate(repository: repository)
        } catch {
            let message = L10n.tFormat(
                "已克隆到 %@，但打开失败：%@",
                destination.path,
                describe(error)
            )
            cloneError = message
            updateCloneProgress(id: progressID) {
                $0.phase = .failure
                $0.errorMessage = message
                // Retrying the clone would fail because the destination now
                // contains the cloned repository.
                $0.canRetry = false
            }
            return false
        }
        updateCloneProgress(id: progressID) {
            $0.metrics.complete()
            $0.phase = .success
            $0.errorMessage = nil
        }
        return true
    }

    /// Clears the clone progress card (cancel button, failure Back, sheet
    /// dismissal). Late progress callbacks are ignored once the id is gone.
    func clearCloneProgress() {
        guard cloneProgress != nil else { return }
        KnotMotion.perform(KnotMotion.panel) {
            cloneProgress = nil
        }
    }

    private func consumeCloneProgress(_ line: String, id: UUID) {
        guard var progress = cloneProgress,
              progress.id == id,
              progress.phase == .running,
              progress.metrics.consume(line) else { return }
        cloneProgress = progress
    }

    private func updateCloneProgress(id: UUID, _ update: (inout CloneProgress) -> Void) {
        guard var progress = cloneProgress, progress.id == id else { return }
        update(&progress)
        KnotMotion.perform(KnotMotion.panel) {
            cloneProgress = progress
        }
    }

    /// Applies the History page-size preference to the open repository.
    /// Settings are also read when a repository is opened, so changing this
    /// with no window open still takes effect next time.
    func applyHistoryPageSize(_ size: Int) async {
        for tab in tabs {
            await tab.model.setHistoryPageSize(size)
        }
    }

    /// Applies Show whole file / side-by-side diff preferences to every open
    /// repository tab, not just the currently active one.
    func applyDiffPreferencesToAllTabs() async {
        for tab in tabs {
            await tab.model.applyDiffPreferences()
        }
    }

    /// Menus observe `AppModel`, not the nested `RepoViewModel`. Only publish a
    /// small derived snapshot when menu-relevant fields actually change, rather
    /// than forwarding every RepoViewModel update (including commit typing).
    private func observeViewModel() {
        viewModelObservation?.cancel()
        refreshMenuSnapshot()
        viewModelObservation = viewModel?.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            // objectWillChange fires before the stored property changes.
            if !self.menuRefreshScheduled {
                self.menuRefreshScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.menuRefreshScheduled = false
                    self.refreshMenuSnapshot()
                }
            }
        }
    }

    private func refreshMenuSnapshot() {
        let model = viewModel
        let next = MenuSnapshot(
            hasRepo: model != nil,
            canCommit: model?.canCommit ?? false,
            amendLastCommit: model?.amendLastCommit ?? false,
            branchDisplayName: model?.branch.displayName ?? "",
            historyCurrentBranchOnly: model?.historyCurrentBranchOnly ?? false,
            hasStashes: model?.snapshot.stashes.isEmpty == false
        )
        if next != menuSnapshot {
            menuSnapshot = next
        }
    }

    func closeRepository() {
        guard let id = activeTabID else {
            showHome()
            return
        }
        closeTab(id)
    }

    /// Returns to the welcome screen without discarding any open project tabs.
    func showHome() {
        viewModel?.dismissTransientSheets()
        dismissRepositorySheets()
        stopActiveMonitoring()
        viewModel = nil
        isShowingHome = true
        persistTabState()
    }

    /// Shows the in-app chooser first. Opening a folder picker immediately
    /// hides the projects that are already available in other tabs.
    func chooseRepositoryForNewTab() {
        showNewTabSheet = true
    }

    /// Called from the new-tab chooser after the user explicitly asks for a
    /// project that is not in the recent/open lists.
    func chooseRepositoryFromNewTab() {
        showNewTabSheet = false
        // Let the sheet finish dismissing before NSOpenPanel becomes modal.
        DispatchQueue.main.async { [weak self] in
            self?.chooseRepository()
        }
    }

    func closeActiveTab() {
        guard let activeTabID else { return }
        closeTab(activeTabID)
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let closedURL = tabs[index].url
        let wasActive = activeTabID == id
        let wasShowingHome = isShowingHome
        tabs[index].model.dismissTransientSheets()
        tabs.remove(at: index)
        fetchOnOpenTriggeredTabs.remove(id)
        missingWorkspacePaths.remove(locationKey(closedURL))
        let closedKey = locationKey(closedURL)
        projectLastFileChangeTasks[closedKey]?.cancel()
        projectLastFileChangeTasks.removeValue(forKey: closedKey)
        projectLastFileChangeDates.removeValue(forKey: closedKey)
        KnotLog.info(.app, "repository tab closed: \(closedURL.path)")
        if wasActive {
            stopActiveMonitoring()
            dismissRepositorySheets()
            if tabs.isEmpty {
                activeTabID = nil
                viewModel = nil
                isShowingHome = true
                if !isEphemeralWorkspace {
                    UserDefaults.standard.removeObject(forKey: "settings.lastRepositoryPath")
                }
            } else if wasShowingHome {
                // Closing the remembered active tab while Home is visible must
                // keep the user on Home instead of jumping into a repository.
                activeTabID = tabs[min(index, tabs.count - 1)].id
                viewModel = nil
                isShowingHome = true
            } else {
                let next = tabs[min(index, tabs.count - 1)]
                selectTab(next.id)
            }
        }
        persistTabState()
    }

    /// App-level repository sheets follow `viewModel`, so a tab switch or
    /// returning Home must dismiss them instead of silently retargeting.
    private func dismissRepositorySheets() {
        showNewBranchSheet = false
        showMergeSheet = false
        showWorktreeSheet = false
        showWorktreeCreateSheet = false
        worktreeCreatePresetBranch = nil
        worktreeCreateFromList = false
        dismissStandaloneProjectDetail()
    }

    func selectTab(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        // Re-selecting the already active tab must not rebuild the watcher,
        // restart periodic refresh, or trigger another fetchOnOpen request.
        if activeTabID == id, viewModel === tab.model, !isShowingHome, watcher != nil {
            recentRepositories = addRecent(tab.url)
            recordLastRepository(tab.url)
            saveWorkspaceSnapshot()
            return
        }
        if let current = viewModel, current !== tab.model {
            current.dismissTransientSheets()
        }
        if activeTabID != id || viewModel !== tab.model || isShowingHome {
            dismissRepositorySheets()
            stopActiveMonitoring()
        }
        activeTabID = id
        viewModel = tab.model
        isShowingHome = false
        recentRepositories = addRecent(tab.url)
        recordLastRepository(tab.url)
        startMonitoring(for: tab)
        // Only the active tab owns a watcher, so activating a tab performs a
        // local, non-network refresh to pick up refs changed while inactive.
        scheduleRefresh(gitChanged: true, worktreeChanged: true, forceLocal: true)
        persistTabState()
    }

    // MARK: - Worktree coordination

    /// Opens the worktree management sheet for the active repository.
    func presentWorktreeSheet() {
        worktreeActionError = nil
        worktreeCreatePresetBranch = nil
        worktreeCreateFromList = false
        showWorktreeCreateSheet = false
        showWorktreeSheet = true
    }

    /// Opens the create-worktree form, optionally preselecting a branch from
    /// the branch context menu.
    func presentWorktreeCreateSheet(presetBranch: String? = nil) {
        worktreeActionError = nil
        worktreeCreatePresetBranch = presetBranch
        worktreeCreateFromList = false
        showWorktreeCreateSheet = true
        showWorktreeSheet = true
    }

    /// Opens the create form from the worktree list; cancel returns to list.
    func presentWorktreeCreateSheetFromList() {
        worktreeActionError = nil
        worktreeCreatePresetBranch = nil
        worktreeCreateFromList = true
        showWorktreeCreateSheet = true
        showWorktreeSheet = true
    }

    func dismissWorktreeCreateSheet() {
        showWorktreeCreateSheet = false
        worktreeCreatePresetBranch = nil
        worktreeCreateFromList = false
        worktreeActionError = nil
    }

    func dismissWorktreeSheet() {
        showWorktreeSheet = false
        showWorktreeCreateSheet = false
        worktreeCreatePresetBranch = nil
        worktreeCreateFromList = false
        worktreeActionError = nil
    }

    /// True when the path belongs to an open project tab (symlink-aware).
    func isTabOpen(forPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        return tabs.contains { self.sameLocation($0.url, url) }
    }

    /// Symlink-aware location comparison shared by worktree UI.
    func sameRepositoryLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        self.sameLocation(lhs, rhs)
    }

    /// Returns the active repository model only when it matches `url`.
    func activeModel(matching url: URL) -> RepoViewModel? {
        guard let model = viewModel,
              self.sameLocation(model.repositoryURL, url) else { return nil }
        return model
    }

    func clearWorktreeActionError() {
        worktreeActionError = nil
    }

    func refreshWorktreesForActiveTab() async {
        await viewModel?.refreshWorktrees(showError: true)
    }

    /// True while any open tab sharing the common Git directory is running a
    /// Git operation. Checked before write operations and again before removal.
    private func hasBusyWorkspace(inCommonDirectory common: URL) -> Bool {
        for tab in tabs where self.sameLocation(tab.model.commonGitDirectoryURL, common) {
            if tab.model.isBusy || tab.model.activeSyncOperation != nil {
                return true
            }
        }
        return false
    }

    private func matchingModels(inCommonDirectory common: URL) -> [RepoViewModel] {
        var seen = Set<ObjectIdentifier>()
        var result: [RepoViewModel] = []
        for tab in tabs where self.sameLocation(tab.model.commonGitDirectoryURL, common) {
            let identifier = ObjectIdentifier(tab.model)
            if seen.insert(identifier).inserted {
                result.append(tab.model)
            }
        }
        return result
    }

    private func beginExternalWorktreeBusy(inCommonDirectory common: URL) -> [RepoViewModel] {
        let models = self.matchingModels(inCommonDirectory: common)
        for model in models {
            model.beginExternalBusy()
        }
        return models
    }

    private func isPath(_ path: String, inside target: String) -> Bool {
        let normalizedPath = self.normalizedPath(URL(fileURLWithPath: path))
        let normalizedTarget = self.normalizedPath(URL(fileURLWithPath: target))
        return normalizedPath == normalizedTarget || normalizedPath.hasPrefix(normalizedTarget + "/")
    }

    /// Creates a linked worktree from the active repository's session. The
    /// returned entry is nil on failure and `worktreeActionError` explains it.
    @discardableResult
    func createWorktree(
        path: String,
        branch: String,
        createBranch: Bool,
        startPoint: String?,
        openAfterCreate: Bool
    ) async -> GitWorktree? {
        guard !isWorktreeOperationRunning else {
            worktreeActionError = L10n.t("当前有工作树操作正在进行，请稍候。")
            return nil
        }
        guard let model = viewModel else {
            worktreeActionError = L10n.t("当前没有打开的项目。")
            return nil
        }
        if hasBusyWorkspace(inCommonDirectory: model.commonGitDirectoryURL) {
            worktreeActionError = L10n.t("有项目正在执行 Git 操作，请等待完成后再创建工作树。")
            return nil
        }
        isWorktreeOperationRunning = true
        let busyModels = self.beginExternalWorktreeBusy(inCommonDirectory: model.commonGitDirectoryURL)
        worktreeActionError = nil
        defer {
            for busyModel in busyModels {
                busyModel.endExternalBusy()
            }
            isWorktreeOperationRunning = false
        }
        do {
            let created = try await model.session.addWorktree(
                path: path,
                branch: branch,
                createBranch: createBranch,
                startPoint: startPoint
            )
            await model.refreshWorktrees(showError: false)
            if openAfterCreate {
                hasRestoredLaunchWorkspace = true
                let newURL = URL(fileURLWithPath: created.path)
                let failure = await openRepositoryDetailed(
                    at: newURL,
                    selectAfterOpen: true,
                    reportsError: false
                )
                if let failure {
                    showWorktreeSheet = true
                    showWorktreeCreateSheet = false
                    worktreeActionError = L10n.tFormat(
                        "工作树已创建，但无法打开项目标签：%@",
                        failure
                    )
                } else {
                    showWorktreeSheet = false
                    showWorktreeCreateSheet = false
                }
            }
            return created
        } catch {
            worktreeActionError = describe(error)
            return nil
        }
    }

    /// Opens an existing worktree path as a project tab (reusing an already
    /// open tab). Closes the worktree sheet when called from its list.
    func openWorktree(path: String) async {
        let url = URL(fileURLWithPath: path)
        showWorktreeSheet = false
        showWorktreeCreateSheet = false
        worktreeActionError = nil
        if let existing = tabs.first(where: { self.sameLocation($0.url, url) }) {
            selectTab(existing.id)
            return
        }
        await openRepository(at: url)
    }

    /// Safely removes a clean, unlocked linked worktree. The target tab (if
    /// open) is closed only after Git succeeds; failures keep all state.
    @discardableResult
    func removeWorktree(path: String) async -> Bool {
        guard !isWorktreeOperationRunning else {
            worktreeActionError = L10n.t("当前有工作树操作正在进行，请稍候。")
            return false
        }
        guard let model = viewModel else {
            worktreeActionError = L10n.t("当前没有打开的项目。")
            return false
        }
        let targetURL = URL(fileURLWithPath: path)
        guard let target = model.worktrees.first(where: { self.sameLocation(URL(fileURLWithPath: $0.path), targetURL) }) else {
            worktreeActionError = L10n.t("工作树列表已过期，请刷新后重试。")
            return false
        }
        guard !target.isMain else {
            worktreeActionError = L10n.t("主工作区不能移除。")
            return false
        }
        guard !target.isLocked else {
            worktreeActionError = L10n.t("工作树已锁定，无法移除。")
            return false
        }
        let common = model.commonGitDirectoryURL
        if hasBusyWorkspace(inCommonDirectory: common) {
            worktreeActionError = L10n.t("有项目正在执行 Git 操作，请等待完成后再移除工作树。")
            return false
        }
        isWorktreeOperationRunning = true
        let busyModels = self.beginExternalWorktreeBusy(inCommonDirectory: common)
        worktreeActionError = nil
        defer {
            for busyModel in busyModels {
                busyModel.endExternalBusy()
            }
            isWorktreeOperationRunning = false
        }
        do {
            let anchor = try await self.anchorRepository(
                forRemoving: target.path,
                commonDirectory: common,
                activeModel: model
            )
            try await anchor.removeWorktree(path: target.path)
            if let tab = tabs.first(where: { self.sameLocation($0.url, targetURL) }) {
                closeTab(tab.id)
            }
            for remainingModel in self.matchingModels(inCommonDirectory: common) {
                await remainingModel.refreshWorktrees(showError: false)
            }
            return true
        } catch {
            worktreeActionError = describe(error)
            return false
        }
    }

    private func anchorRepository(
        forRemoving targetPath: String,
        commonDirectory: URL,
        activeModel: RepoViewModel
    ) async throws -> GitRepository {
        for tab in tabs where self.sameLocation(tab.model.commonGitDirectoryURL, commonDirectory) {
            if self.isPath(tab.url.path, inside: targetPath) { continue }
            return tab.model.session.repository
        }
        if let main = activeModel.worktrees.first(where: { $0.isMain }),
           !self.isPath(main.path, inside: targetPath),
           FileManager.default.fileExists(atPath: main.path) {
            return try await GitRepository.open(
                at: URL(fileURLWithPath: main.path),
                executor: activeModel.session.repository.executor
            )
        }
        for worktree in activeModel.worktrees where !worktree.isPrunable {
            if self.isPath(worktree.path, inside: targetPath) { continue }
            if FileManager.default.fileExists(atPath: worktree.path) {
                return try await GitRepository.open(
                    at: URL(fileURLWithPath: worktree.path),
                    executor: activeModel.session.repository.executor
                )
            }
        }
        throw GitError.invalidOutput(
            command: "worktree remove",
            detail: L10n.t("没有可用的锚点工作区来移除该工作树，请打开主工作区或从终端处理。")
        )
    }

    @discardableResult
    func pruneWorktrees() async -> Bool {
        guard !isWorktreeOperationRunning else {
            worktreeActionError = L10n.t("当前有工作树操作正在进行，请稍候。")
            return false
        }
        guard let model = viewModel else {
            worktreeActionError = L10n.t("当前没有打开的项目。")
            return false
        }
        if hasBusyWorkspace(inCommonDirectory: model.commonGitDirectoryURL) {
            worktreeActionError = L10n.t("有项目正在执行 Git 操作，请等待完成后再清理失效记录。")
            return false
        }
        isWorktreeOperationRunning = true
        let busyModels = self.beginExternalWorktreeBusy(inCommonDirectory: model.commonGitDirectoryURL)
        worktreeActionError = nil
        defer {
            for busyModel in busyModels {
                busyModel.endExternalBusy()
            }
            isWorktreeOperationRunning = false
        }
        do {
            _ = try await model.session.pruneWorktrees()
            for remainingModel in self.matchingModels(inCommonDirectory: model.commonGitDirectoryURL) {
                await remainingModel.refreshWorktrees(showError: false)
            }
            return true
        } catch {
            worktreeActionError = describe(error)
            return false
        }
    }

    /// Saves the ordered tab list, the active tab and whether the home screen
    /// was showing. Called after every tab mutation so quitting without a
    /// separate termination callback still restores the session.
    private func persistTabState() {
        guard !isEphemeralWorkspace, !isRestoringTabs else { return }
        let defaults = UserDefaults.standard
        var seen = Set<String>()
        var paths: [String] = []
        for tab in tabs {
            let path = self.normalizedPath(tab.url)
            guard seen.insert(self.locationKey(tab.url)).inserted else { continue }
            paths.append(path)
        }
        defaults.set(paths, forKey: Self.openTabPathsKey)
        if !isShowingHome,
           let activeTabID,
           let tab = tabs.first(where: { $0.id == activeTabID }) {
            defaults.set(self.normalizedPath(tab.url), forKey: Self.activeTabPathKey)
            defaults.set(false, forKey: Self.tabsShowingHomeKey)
        } else {
            defaults.removeObject(forKey: Self.activeTabPathKey)
            defaults.set(isShowingHome, forKey: Self.tabsShowingHomeKey)
        }
        saveWorkspaceSnapshot()
    }

    /// Flush workspace metadata right before an update relaunch replaces the
    /// app bundle, so the project column keeps its open/recent records.
    func persistWorkspaceForRelaunch() {
        persistTabState()
        WorkspaceSnapshotStore.saveNow()
    }

    nonisolated private static func normalizedPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func normalizedPath(_ url: URL) -> String {
        let raw = url.standardizedFileURL.path
        if let cached = normalizedPathCache[raw] { return cached }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if normalizedPathCache.count > 4096 { normalizedPathCache.removeAll(keepingCapacity: true) }
        normalizedPathCache[raw] = path
        return path
    }

    /// Removes persisted tab/session state so the next launch starts clean.
    /// Used by the Settings “clear local data” action.
    func clearPersistedSession() {
        guard !isEphemeralWorkspace else { return }
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.openTabPathsKey)
        defaults.removeObject(forKey: Self.activeTabPathKey)
        defaults.removeObject(forKey: Self.tabsShowingHomeKey)
        defaults.removeObject(forKey: "settings.lastRepositoryPath")
        saveWorkspaceSnapshot()
    }

    func toggleTabBar() {
        let defaults = UserDefaults.standard
        let current = defaults.object(forKey: "settings.showTabBar") as? Bool ?? true
        defaults.set(!current, forKey: "settings.showTabBar")
    }

    /// Restores the last project when the user requested that launch behaviour.
    /// The caller decides whether a Finder-open request should take precedence.
    ///
    /// With the project tab bar enabled, every previously open tab is restored
    /// and the tab that was active before quitting is selected. The single
    /// `lastRepositoryPath` fallback stays for older data and for users who
    /// disabled the tab bar.
    func restoreLastRepositoryIfNeeded() async {
        guard !isEphemeralWorkspace, !hasRestoredLaunchWorkspace else { return }
        hasRestoredLaunchWorkspace = true
        let defaults = UserDefaults.standard
        let behaviour = defaults.string(forKey: "settings.startupBehavior")
            ?? StartupBehavior.restoreLast.rawValue
        let wantsHome = behaviour == StartupBehavior.home.rawValue

        let showTabBar = defaults.object(forKey: "settings.showTabBar") as? Bool ?? true
        if showTabBar, let storedPaths = defaults.stringArray(forKey: Self.openTabPathsKey) {
            let activePath = defaults.string(forKey: Self.activeTabPathKey)
            let wasShowingHome = defaults.bool(forKey: Self.tabsShowingHomeKey)
            var seen = Set<String>()
            let existingPaths = storedPaths.filter { path in
                guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return false }
                return seen.insert(self.locationKey(URL(fileURLWithPath: path))).inserted
            }
            // No tabs to restore (or the stored volumes are temporarily
            // missing): stay on Home without erasing the saved paths.
            guard !existingPaths.isEmpty else { return }
            guard let executor = await resolvedExecutor() else { return }

            let baseline = restoreEpoch
            isRestoringTabs = true
            defer { isRestoringTabs = false }
            self.restoreLoadTask?.cancel()
            self.restoreLoadTask = nil

            // 仓库句柄与远端信息并行读取；所有恢复项目一次性追加到项目列，
            // 避免项目较多时逐个出现、逐个等待完整快照。
            let restored = await self.openRestoredRepositories(
                paths: existingPaths,
                executor: executor
            )
            guard !Task.isCancelled, baseline == restoreEpoch, !restored.isEmpty else {
                return
            }

            let storedPageSize = UserDefaults.standard.object(
                forKey: "settings.historyPageSize"
            ) as? Int ?? HistoryPagination.defaultPageSize
            let currentBranchOnly = UserDefaults.standard.bool(
                forKey: "settings.historyCurrentBranchOnly"
            )
            var restoredTabs: [RepoTab] = []
            restoredTabs.reserveCapacity(restored.count)
            for handle in restored {
                if tabs.contains(where: { self.sameLocation($0.url, handle.repository.rootURL) }) {
                    continue
                }
                if restoredTabs.contains(where: {
                    self.sameLocation($0.url, handle.repository.rootURL)
                }) {
                    continue
                }
                let session = RepoSession(
                    unloadedRepository: handle.repository,
                    commitLimit: storedPageSize,
                    historyCurrentBranchOnly: currentBranchOnly
                )
                var initialSnapshot = RepoSnapshot.empty
                initialSnapshot.remotes = handle.remotes
                let model = RepoViewModel(
                    session: session,
                    snapshot: initialSnapshot,
                    historyPageSize: storedPageSize
                )
                restoredTabs.append(
                    RepoTab(
                        id: UUID(),
                        url: handle.repository.rootURL,
                        model: model,
                        serviceName: RemoteRepositoryName.serviceName(in: handle.remotes)
                    )
                )
            }
            guard !restoredTabs.isEmpty else { return }
            tabs.append(contentsOf: restoredTabs)
            isRestoringTabs = false

            let activeTab = activePath.flatMap { path in
                let normalized = self.normalizedPath(URL(fileURLWithPath: path))
                return tabs.first { self.normalizedPath($0.url) == normalized }
            } ?? restoredTabs.first

            if wantsHome || wasShowingHome {
                activeTabID = activeTab?.id
                showHome()
                self.startRestoredTabBackgroundLoads(restoredTabs, baseline: baseline)
            } else if let activeTab {
                // 活动项目先完整加载再进入，其余项目已在项目列可见并在后台加载。
                await activeTab.model.refresh(showError: false)
                guard !Task.isCancelled, baseline == restoreEpoch else { return }
                guard tabs.contains(where: { $0.id == activeTab.id }) else { return }
                if activeTabID == nil, !isShowingHome {
                    selectTab(activeTab.id)
                }
                let activeID = activeTabID
                let rest = restoredTabs.filter { $0.id != activeID }
                self.startRestoredTabBackgroundLoads(rest, baseline: baseline)
            }
            return
        }

        guard !wantsHome,
              let path = defaults.string(forKey: "settings.lastRepositoryPath"),
              !path.isEmpty,
              FileManager.default.fileExists(atPath: path)
        else { return }
        await openRepository(at: URL(fileURLWithPath: path))
    }

    func removeRecent(_ url: URL) {
        recentRepositories = removeRecentEntries([url])
        saveWorkspaceSnapshot()
    }

    /// Removes multiple recent projects at once (home multi-selection).
    func removeRecents(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        recentRepositories = removeRecentEntries(urls)
        saveWorkspaceSnapshot()
    }

    /// Clears the recent-project list without touching repositories on disk.
    func clearRecentRepositories() {
        if !isEphemeralWorkspace {
            store.removeAll()
        }
        recentRepositories = []
        saveWorkspaceSnapshot()
    }

    // MARK: - Project remarks

    /// Custom name shown first in the project column and Home.
    func projectRemark(for url: URL) -> String? {
        projectRemarks[locationKey(url)]
    }

    func projectDisplayTitle(for url: URL) -> String {
        if let remark = projectRemark(for: url), !remark.isEmpty {
            return remark
        }
        return url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
    }

    func projectDisplayNames(
        for url: URL,
        folderName: String,
        serviceName: String?
    ) -> ProjectDisplayNames {
        ProjectDisplayNameResolver.resolve(
            folderName: folderName,
            serviceName: serviceName,
            remark: projectRemark(for: url)
        )
    }

    func beginEditingProjectRemark(for url: URL) {
        projectRemarkEditor = ProjectRemarkEditor(
            url: url,
            initialName: projectRemark(for: url) ?? ""
        )
    }

    func clearProjectRemark(for url: URL) {
        setProjectRemark("", for: url)
    }

    func setProjectRemark(_ name: String, for url: URL) {
        let key = locationKey(url)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = projectRemarks
        if trimmed.isEmpty {
            updated.removeValue(forKey: key)
        } else {
            updated[key] = trimmed
        }
        guard updated != projectRemarks else { return }
        projectRemarks = updated
        guard !isEphemeralWorkspace else { return }
        remarkStore.save(updated)
        saveWorkspaceSnapshot()
    }

    private static func worktreeBranchName(in snapshot: RepoSnapshot) -> String? {
        if let head = snapshot.refs.first(where: \.isHead)?.shortName,
           !head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return head
        }
        let branch = snapshot.status.branch
        guard !branch.isDetached,
              let headline = branch.headline?.trimmingCharacters(in: .whitespacesAndNewlines),
              !headline.isEmpty else { return nil }
        return headline
    }

    private func resolveWorktreeBranchName(for tab: RepoTab) async -> String? {
        if let name = Self.worktreeBranchName(in: tab.model.snapshot) { return name }
        guard let output = try? await tab.model.session.repository.output(
            ["symbolic-ref", "--short", "HEAD"]
        ) else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 返回与指定项目共享同一仓库的已打开工作树标签。
    func linkedWorktreeTabs(inRepositoryContaining url: URL) -> [RepoTab] {
        guard let anchor = tabs.first(where: { self.sameLocation($0.url, url) }) else {
            return []
        }
        let key = WorktreeProjectGrouping.normalizedKey(
            anchor.model.commonGitDirectoryURL.path
        )
        return tabs.filter { tab in
            tab.model.isLinkedWorktree
                && WorktreeProjectGrouping.normalizedKey(
                    tab.model.commonGitDirectoryURL.path
                ) == key
        }
    }

    /// 将指定工作树项目的备注名批量设置为各自当前分支名。
    func setWorktreeBranchRemarks(for tabs: [RepoTab]) async {
        var assignments: [(URL, String)] = []
        for tab in tabs where tab.model.isLinkedWorktree {
            guard let branch = await resolveWorktreeBranchName(for: tab) else { continue }
            assignments.append((tab.url, branch))
        }
        guard !assignments.isEmpty else { return }
        var updated = projectRemarks
        for (url, branch) in assignments {
            updated[locationKey(url)] = branch
        }
        guard updated != projectRemarks else { return }
        projectRemarks = updated
        guard !isEphemeralWorkspace else { return }
        remarkStore.save(updated)
        saveWorkspaceSnapshot()
    }

    // MARK: - Project groups

    /// Project group assigned to `url`, if any. Assignments survive closing
    /// the tab so reopening the project restores its group membership.
    func projectGroup(for url: URL) -> ProjectGroup? {
        guard let groupID = projectGroupAssignments[self.locationKey(url)] else { return nil }
        return projectGroups.first(where: { $0.id == groupID })
    }

    func projectGroupID(for url: URL) -> UUID? {
        self.projectGroup(for: url)?.id
    }

    func isProjectGroupCollapsed(_ id: UUID) -> Bool {
        collapsedProjectGroupIDs.contains(id)
    }

    func beginCreatingProjectGroup(assignProjectURL: URL? = nil) {
        projectGroupEditor = ProjectGroupEditor(
            groupID: nil,
            initialName: "",
            assignProjectURL: assignProjectURL
        )
    }

    func beginRenamingProjectGroup(_ group: ProjectGroup) {
        projectGroupEditor = ProjectGroupEditor(
            groupID: group.id,
            initialName: group.name,
            assignProjectURL: nil
        )
    }

    func dismissProjectGroupEditor() {
        projectGroupEditor = nil
    }

    func saveProjectGroup(name: String, editor: ProjectGroupEditor) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updatedGroups = projectGroups
        let targetID: UUID
        if let existingID = editor.groupID {
            guard let index = updatedGroups.firstIndex(where: { $0.id == existingID }) else {
                projectGroupEditor = nil
                return
            }
            updatedGroups[index].name = trimmed
            targetID = existingID
        } else {
            let group = ProjectGroup(name: trimmed)
            updatedGroups.append(group)
            targetID = group.id
        }
        var updatedAssignments = projectGroupAssignments
        if let url = editor.assignProjectURL {
            updatedAssignments[self.locationKey(url)] = targetID
        }
        projectGroups = updatedGroups
        projectGroupAssignments = updatedAssignments
        projectGroupEditor = nil
        self.persistProjectGroups()
    }

    /// Assigns or removes a project's group. Passing nil removes the project
    /// from its current group; unknown group identifiers are ignored.
    func assignProject(_ url: URL, toGroup groupID: UUID?) {
        let key = self.locationKey(url)
        var updated = projectGroupAssignments
        if let groupID {
            guard projectGroups.contains(where: { $0.id == groupID }) else { return }
            updated[key] = groupID
        } else {
            updated.removeValue(forKey: key)
        }
        guard updated != projectGroupAssignments else { return }
        if let groupID, collapsedProjectGroupIDs.contains(groupID) {
            collapsedProjectGroupIDs.remove(groupID)
        }
        projectGroupAssignments = updated
        self.persistProjectGroups()
    }

    func removeProjectFromGroup(_ url: URL) {
        self.assignProject(url, toGroup: nil)
    }

    func deleteProjectGroup(_ id: UUID) {
        guard projectGroups.contains(where: { $0.id == id }) else { return }
        projectGroups.removeAll { $0.id == id }
        projectGroupAssignments = projectGroupAssignments.filter { $0.value != id }
        collapsedProjectGroupIDs.remove(id)
        if projectGroupEditor?.groupID == id {
            projectGroupEditor = nil
        }
        self.persistProjectGroups()
    }

    func toggleProjectGroupCollapsed(_ id: UUID) {
        guard projectGroups.contains(where: { $0.id == id }) else { return }
        if collapsedProjectGroupIDs.contains(id) {
            collapsedProjectGroupIDs.remove(id)
        } else {
            collapsedProjectGroupIDs.insert(id)
        }
        self.persistProjectGroups()
    }

    private func persistProjectGroups() {
        guard !isEphemeralWorkspace else { return }
        groupStore.save(ProjectGroupState(
            groups: projectGroups,
            assignments: projectGroupAssignments,
            collapsedGroupIDs: collapsedProjectGroupIDs
        ))
        saveWorkspaceSnapshot()
    }

    // MARK: - Automatic worktree groups

    func isWorktreeGroupCollapsed(_ key: String) -> Bool {
        collapsedWorktreeGroupKeys.contains(key)
    }

    func toggleWorktreeGroupCollapsed(_ key: String) {
        guard !key.isEmpty else { return }
        if collapsedWorktreeGroupKeys.contains(key) {
            collapsedWorktreeGroupKeys.remove(key)
        } else {
            collapsedWorktreeGroupKeys.insert(key)
        }
        self.persistWorktreeGroupCollapsed()
    }

    private func persistWorktreeGroupCollapsed() {
        guard !isEphemeralWorkspace else { return }
        UserDefaults.standard.set(
            collapsedWorktreeGroupKeys.sorted(),
            forKey: WorktreeProjectGrouping.collapsedDefaultsKey
        )
        saveWorkspaceSnapshot()
    }

    // MARK: - Project column ordering

    private var projectColumnSortOrder: ProjectColumnSortOrder {
        ProjectColumnSortOrder(
            rawValue: UserDefaults.standard.string(forKey: ProjectColumnSortOrder.settingKey) ?? ""
        ) ?? .openOrder
    }

    func lastFileChangeDate(for url: URL) -> Date? {
        projectLastFileChangeDates[locationKey(url)]
    }

    /// Re-scans open projects for recent file activity. Called when the
    /// project-column sort setting switches to recent-file-change ordering and
    /// when the app returns to the foreground.
    func refreshAllProjectLastFileChangeDates() {
        guard projectColumnSortOrder == .recentFileChange else { return }
        for tab in tabs {
            self.scheduleProjectLastFileChangeRefresh(for: tab)
        }
    }

    /// Records an observed working-tree/metadata change for a project while
    /// recent-file-change ordering is active.
    func recordProjectFileChange(at url: URL, date: Date = Date()) {
        guard projectColumnSortOrder == .recentFileChange else { return }
        let key = locationKey(url)
        if let existing = projectLastFileChangeDates[key], existing >= date { return }
        projectLastFileChangeDates[key] = date
    }

    private func scheduleProjectLastFileChangeRefresh(for tab: RepoTab) {
        let key = locationKey(tab.url)
        projectLastFileChangeTasks[key]?.cancel()
        let repository = tab.model.session.repository
        let commitDate = tab.model.snapshot.commits.first?.authorDate
        projectLastFileChangeTasks[key] = Task { [weak self] in
            let fileDate = await repository.latestWorkingTreeModificationDate()
            guard !Task.isCancelled, let self else { return }
            self.projectLastFileChangeTasks[key] = nil
            guard let latest = [fileDate, commitDate].compactMap({ $0 }).max() else { return }
            if let existing = self.projectLastFileChangeDates[key], existing >= latest { return }
            self.projectLastFileChangeDates[key] = latest
        }
    }

    // MARK: - Project details for project column and Home

    /// Opens project details for a project in the project column: switches to
    /// that tab when it is open, otherwise falls back to the standalone loader.
    func showProjectDetail(forTabAt url: URL) {
        dismissStandaloneProjectDetail()
        guard let tab = tabs.first(where: { sameLocation($0.url, url) }) else {
            showRecentProjectDetail(at: url)
            return
        }
        selectTab(tab.id)
        tab.model.loadProjectDetail()
    }

    /// Loads project details for a Home recent entry without opening a tab, so
    /// the overlay stays on the Home screen even for closed repositories.
    func showRecentProjectDetail(at url: URL) {
        viewModel?.dismissProjectDetail()
        standaloneProjectDetailTask?.cancel()
        standaloneProjectDetailTask = nil
        let request = RepoViewModel.ProjectDetailState(
            repositoryName: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
            repositoryServiceName: nil,
            repositoryURL: url
        )
        KnotMotion.perform(KnotMotion.overlay) {
            standaloneProjectDetail = request
        }
        loadStandaloneProjectDetail(at: url, requestID: request.id)
    }

    func retryStandaloneProjectDetail() {
        guard let current = standaloneProjectDetail else { return }
        standaloneProjectDetailTask?.cancel()
        let request = RepoViewModel.ProjectDetailState(
            repositoryName: current.repositoryName,
            repositoryServiceName: current.repositoryServiceName,
            repositoryURL: current.repositoryURL
        )
        KnotMotion.perform(KnotMotion.overlay) {
            standaloneProjectDetail = request
        }
        loadStandaloneProjectDetail(at: current.repositoryURL, requestID: request.id)
    }

    func dismissStandaloneProjectDetail() {
        standaloneProjectDetailTask?.cancel()
        standaloneProjectDetailTask = nil
        guard standaloneProjectDetail != nil else { return }
        KnotMotion.perform(KnotMotion.overlay) {
            standaloneProjectDetail = nil
        }
    }

    private func loadStandaloneProjectDetail(at url: URL, requestID: UUID) {
        standaloneProjectDetailTask = Task { [weak self] in
            guard let self else { return }
            guard await self.bootstrap(), let executor = self.executor else {
                self.failStandaloneProjectDetail(
                    requestID: requestID,
                    message: L10n.t("未找到可用的 git")
                )
                return
            }
            do {
                let repository = try await GitRepository.open(at: url, executor: executor)
                let remotes = try await repository.remotes()
                guard !Task.isCancelled else { return }
                let remote = remotes.first(where: { $0.name == "origin" }) ?? remotes.first
                let remoteURL = remote.map {
                    $0.fetchURL.isEmpty ? $0.pushURL : $0.fetchURL
                }
                let redactedRemoteURL = remoteURL.map { SecretRedactor.redact($0) }
                let serviceName = RemoteRepositoryName.serviceName(in: remotes)
                guard var current = self.standaloneProjectDetail,
                      current.id == requestID else { return }
                current.repositoryName = repository.displayName
                current.repositoryServiceName = serviceName
                current.repositoryURL = repository.rootURL
                current.remoteName = remote?.name
                current.remoteURL = redactedRemoteURL
                self.standaloneProjectDetail = current

                async let visibilityResult = RepositoryVisibilityService.detect(
                    remoteURL: remoteURL
                )
                do {
                    let summary = try await repository.repositorySummary()
                    guard !Task.isCancelled,
                          var updated = self.standaloneProjectDetail,
                          updated.id == requestID else { return }
                    updated.isLoadingSummary = false
                    updated.summary = summary
                    updated.summaryError = nil
                    self.standaloneProjectDetail = updated
                } catch {
                    guard !Task.isCancelled, !self.isCancellation(error) else { return }
                    guard var updated = self.standaloneProjectDetail,
                          updated.id == requestID else { return }
                    updated.isLoadingSummary = false
                    updated.summaryError = self.describe(error)
                    self.standaloneProjectDetail = updated
                }
                let visibility = await visibilityResult
                guard !Task.isCancelled,
                      var updated = self.standaloneProjectDetail,
                      updated.id == requestID else { return }
                updated.isLoadingVisibility = false
                updated.visibility = visibility.visibility
                updated.visibilityNoteKey = visibility.noteKey
                self.standaloneProjectDetail = updated
            } catch {
                guard !Task.isCancelled, !self.isCancellation(error) else { return }
                self.failStandaloneProjectDetail(
                    requestID: requestID,
                    message: self.describe(error)
                )
            }
        }
    }

    private func failStandaloneProjectDetail(requestID: UUID, message: String) {
        guard var current = standaloneProjectDetail, current.id == requestID else { return }
        current.isLoadingSummary = false
        current.summaryError = message
        current.isLoadingVisibility = false
        standaloneProjectDetail = current
    }

    // MARK: - Workspace persistence helpers

    private func addRecent(_ url: URL) -> [URL] {
        guard isEphemeralWorkspace else { return store.add(url) }
        var urls = recentRepositories.filter { !self.sameLocation($0, url) }
        urls.insert(url, at: 0)
        return Array(urls.prefix(RecentRepositoriesStore.maximumCount))
    }

    private func removeRecentEntries(_ urls: [URL]) -> [URL] {
        guard isEphemeralWorkspace else { return store.remove(urls) }
        return recentRepositories.filter { candidate in
            !urls.contains { self.sameLocation($0, candidate) }
        }
    }

    private func recordLastRepository(_ url: URL) {
        guard !isEphemeralWorkspace else { return }
        UserDefaults.standard.set(url.path, forKey: "settings.lastRepositoryPath")
    }

    private func saveWorkspaceSnapshot() {
        guard !isEphemeralWorkspace else { return }
        WorkspaceSnapshotStore.save()
    }

    /// Reorders the in-app project list and persists the new tab order so the
    /// next launch restores projects in the same sequence.
    func moveTab(_ id: UUID, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }),
              index >= 0, index <= tabs.count else { return }
        var target = index
        let tab = tabs.remove(at: from)
        if from < target { target -= 1 }
        target = min(max(target, 0), tabs.count)
        guard target != from else {
            tabs.insert(tab, at: from)
            return
        }
        tabs.insert(tab, at: target)
        KnotLog.info(.app, "repository tab moved: \(tab.url.path) index=\(target)")
        persistTabState()
    }

    private struct RestoredRepositoryHandle: Sendable {
        let index: Int
        let repository: GitRepository?
        let remotes: [RemoteInfo]
        let errorMessage: String?
    }

    /// 并行打开所有待恢复仓库并读取远端列表；任一仓库失败只跳过该仓库。
    /// 并发限制为 6，避免项目很多时一次拉起过多 Git 进程。
    private func openRestoredRepositories(
        paths: [String],
        executor: GitExecutor
    ) async -> [(repository: GitRepository, remotes: [RemoteInfo])] {
        let maxConcurrency = 6
        let handles = await withTaskGroup(of: RestoredRepositoryHandle.self) { group in
            var collected: [RestoredRepositoryHandle] = []
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < paths.count else { return }
                let index = nextIndex
                let path = paths[index]
                nextIndex += 1
                group.addTask {
                    await Self.openRestoredRepositoryHandle(
                        index: index,
                        path: path,
                        executor: executor
                    )
                }
            }
            for _ in 0..<min(maxConcurrency, paths.count) {
                enqueueNext()
            }
            while let handle = await group.next() {
                collected.append(handle)
                enqueueNext()
            }
            return collected
        }
        var restored: [(repository: GitRepository, remotes: [RemoteInfo])] = []
        for handle in handles.sorted(by: { $0.index < $1.index }) {
            if let repository = handle.repository {
                restored.append((repository, handle.remotes))
            } else if let message = handle.errorMessage, handle.index < paths.count {
                KnotLog.warning(
                    .app,
                    "restore repository failed at \(paths[handle.index]): \(message)"
                )
            }
        }
        return restored
    }

    nonisolated private static func openRestoredRepositoryHandle(
        index: Int,
        path: String,
        executor: GitExecutor
    ) async -> RestoredRepositoryHandle {
        let url = URL(fileURLWithPath: path)
        do {
            let repository = try await GitRepository.open(at: url, executor: executor)
            let remotes = (try? await repository.remotes()) ?? []
            return RestoredRepositoryHandle(
                index: index,
                repository: repository,
                remotes: remotes,
                errorMessage: nil
            )
        } catch {
            let raw = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            return RestoredRepositoryHandle(
                index: index,
                repository: nil,
                remotes: [],
                errorMessage: SecretRedactor.redact(raw)
            )
        }
    }

    /// 恢复出的非活动项目在后台限流加载完整快照，避免一次性拉起过多 Git 进程。
    private func startRestoredTabBackgroundLoads(_ tabs: [RepoTab], baseline: Int) {
        guard !tabs.isEmpty else { return }
        let concurrency = 3
        restoreLoadTask = Task { @MainActor [weak self] in
            for start in stride(from: 0, to: tabs.count, by: concurrency) {
                guard let self, !Task.isCancelled, baseline == self.restoreEpoch else { return }
                let chunk = Array(tabs[start..<min(start + concurrency, tabs.count)])
                await withTaskGroup(of: Void.self) { group in
                    for tab in chunk {
                        let model = tab.model
                        group.addTask {
                            await model.refresh(showError: false)
                        }
                    }
                    await group.waitForAll()
                }
            }
            guard let self, baseline == self.restoreEpoch else { return }
            self.restoreLoadTask = nil
        }
    }

    private func activate(
        repository: GitRepository,
        selectAfterOpen: Bool = true
    ) async throws {
        guard !repository.isBare else {
            throw GitError.invalidOutput(
                command: "open",
                detail: L10n.t("暂不支持裸仓库（bare repository），请打开带工作区的仓库。")
            )
        }
        if let existing = tabs.first(where: { self.sameLocation($0.url, repository.rootURL) }) {
            if selectAfterOpen { selectTab(existing.id) }
            return
        }

        // Build the complete tab before touching the currently active session.
        // If opening fails, the old repository keeps its watcher and refresh
        // timers instead of becoming a dead but visible window.
        let storedPageSize = UserDefaults.standard.object(
            forKey: "settings.historyPageSize"
        ) as? Int ?? HistoryPagination.defaultPageSize
        let currentBranchOnly = UserDefaults.standard.bool(forKey: "settings.historyCurrentBranchOnly")
        let session = try await RepoSession(
            repository: repository,
            commitLimit: storedPageSize,
            historyCurrentBranchOnly: currentBranchOnly
        )
        let initialSnapshot = await session.snapshot
        if Task.isCancelled { throw CancellationError() }
        let model = RepoViewModel(
            session: session,
            snapshot: initialSnapshot,
            historyPageSize: storedPageSize
        )
        // A concurrent open may have added the same repository while the
        // session/snapshot were being constructed; keep a single tab.
        if let existing = tabs.first(where: { self.sameLocation($0.url, repository.rootURL) }) {
            if selectAfterOpen { selectTab(existing.id) }
            return
        }
        let tab = RepoTab(id: UUID(), url: repository.rootURL, model: model, serviceName: model.repositoryServiceName)
        tabs.append(tab)
        if repository.isLinkedWorktree,
           projectRemark(for: repository.rootURL) == nil,
           let branch = Self.worktreeBranchName(in: initialSnapshot) {
            setProjectRemark(branch, for: repository.rootURL)
        }
        if self.projectColumnSortOrder == .recentFileChange {
            self.scheduleProjectLastFileChangeRefresh(for: tab)
        }
        if selectAfterOpen {
            selectTab(tab.id)
            #if DEBUG
            await applyDebugUIState(to: model)
            #endif
        }
    }

    private func startMonitoring(for tab: RepoTab) {
        let repository = tab.model.session.repository
        let rootPath = self.normalizedPath(repository.rootURL)
        let gitRoot = self.normalizedPath(repository.gitDirectoryURL)
        let commonRoot = self.normalizedPath(repository.commonGitDirectoryURL)
        guard FileManager.default.fileExists(atPath: repository.rootURL.path) else {
            self.markWorkspaceMissing(repository.rootURL)
            return
        }
        self.missingWorkspacePaths.remove(self.locationKey(repository.rootURL))
        let watchPaths = RepoWatchClassifier.effectiveWatchPaths(
            root: rootPath,
            gitDirectory: gitRoot,
            commonGitDirectory: commonRoot
        ).map { URL(fileURLWithPath: $0) }
        let knownWatchPrefixes = watchPaths.map(\.path)
        let watchedTabID = tab.id
        let watchedURL = tab.url
        let watcher = RepoWatcher(
            watchPaths: watchPaths,
            pathsHandler: { [weak self] paths in
                let normalized = paths.map {
                    Self.canonicalWatchPath($0, knownPrefixes: knownWatchPrefixes)
                }
                let classification = RepoWatchClassifier.classify(
                    paths: normalized,
                    worktreeRoot: rootPath,
                    gitDirectory: gitRoot,
                    commonGitDirectory: commonRoot
                )
                guard classification.gitChanged
                    || classification.worktreeChanged
                    || classification.worktreeListChanged else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeTabID == watchedTabID else { return }
                    if self.markWorkspaceMissingIfNeeded() { return }
                    // Only working-tree edits/checkouts count as file changes;
                    // Git metadata refreshes (fetch/index) must not bump a
                    // project above recently edited ones.
                    if classification.worktreeChanged {
                        self.recordProjectFileChange(at: watchedURL)
                    }
                    self.scheduleRefresh(
                        gitChanged: classification.gitChanged,
                        worktreeChanged: classification.worktreeChanged
                    )
                    if classification.worktreeListChanged, let model = self.viewModel {
                        model.scheduleWorktreeRefresh(showError: false)
                    }
                }
            }
        )
        self.watcher = watcher
        watcher.start()
        startPeriodicRefresh()
        tab.model.scheduleWorktreeRefresh(showError: false)

        let firstOpenOpportunity = fetchOnOpenTriggeredTabs.insert(tab.id).inserted
        if firstOpenOpportunity,
           UserDefaults.standard.object(forKey: "settings.fetchOnOpen") as? Bool ?? true {
            fetchOnOpenTask?.cancel()
            let model = tab.model
            fetchOnOpenTask = Task { [weak model] in
                guard let model else { return }
                await model.periodicRefresh()
            }
        }
    }

    private nonisolated static func canonicalWatchPath(
        _ rawPath: String,
        knownPrefixes: [String]
    ) -> String {
        let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        for prefix in knownPrefixes
        where standardized == prefix || standardized.hasPrefix(prefix + "/") {
            return standardized
        }
        return URL(fileURLWithPath: standardized)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
    }

    private func markWorkspaceMissingIfNeeded() -> Bool {
        guard let model = viewModel else { return false }
        let root = model.repositoryURL
        guard !FileManager.default.fileExists(atPath: root.path) else { return false }
        self.markWorkspaceMissing(root)
        return true
    }

    private func markWorkspaceMissing(_ root: URL) {
        let key = self.locationKey(root)
        if self.missingWorkspacePaths.insert(key).inserted {
            KnotLog.warning(.app, "workspace directory missing: \(root.path)")
        }
        stopActiveMonitoring()
    }

    /// True when the tab's working directory disappeared externally. Such a
    /// tab stops automatic refresh and waits for manual refresh or close.
    func isWorkspaceMissing(_ url: URL) -> Bool {
        self.missingWorkspacePaths.contains(self.locationKey(url))
    }

    func retryMissingWorkspace() async {
        guard let model = viewModel else { return }
        if FileManager.default.fileExists(atPath: model.repositoryURL.path) {
            self.missingWorkspacePaths.remove(self.locationKey(model.repositoryURL))
            await model.refresh()
            if let tab = tabs.first(where: { $0.model === model }) {
                startMonitoring(for: tab)
            }
        } else if let tab = tabs.first(where: { $0.model === model }) {
            startMonitoring(for: tab)
        }
    }

    private func stopActiveMonitoring() {
        viewModel?.cancelScheduledWorktreeRefresh()
        viewModel?.dismissProjectDetail()
        scheduledRefresh?.cancel()
        refreshExecutionGeneration &+= 1
        refreshExecutionTask?.cancel()
        periodicRefresh?.cancel()
        fetchOnOpenTask?.cancel()
        scheduledRefresh = nil
        refreshExecutionTask = nil
        pendingRefreshGit = false
        pendingRefreshWorktree = false
        periodicRefresh = nil
        fetchOnOpenTask = nil
        watcher?.stop()
        watcher = nil
    }

    /// Cached canonical location key. Resolving symlinks performs filesystem
    /// calls; batch open/dedup loops must not repeat them on the main thread
    /// for every previously opened tab.
    private func locationKey(_ url: URL) -> String {
        let raw = url.standardizedFileURL.path
        if let cached = locationKeyCache[raw] { return cached }
        let key = url.standardizedFileURL
            .resolvingSymlinksInPath()
            .path
            .precomposedStringWithCanonicalMapping
            .lowercased()
        if locationKeyCache.count > 4096 { locationKeyCache.removeAll(keepingCapacity: true) }
        locationKeyCache[raw] = key
        return key
    }

    private func sameLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        locationKey(lhs) == locationKey(rhs)
    }

    /// Quiet remote polling. The timer itself is cheap; the network fetch is
    /// skipped when “Refresh automatically” is off or while an explicit Git
    /// operation is running. A failed fetch still performs a local snapshot
    /// refresh so the sidebar remains usable offline.
    private func startPeriodicRefresh() {
        periodicRefresh?.cancel()
        periodicRefresh = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }

                let autoRefresh = UserDefaults.standard.object(
                    forKey: "settings.autoRefresh"
                ) as? Bool ?? true
                guard autoRefresh else { continue }
                if self?.markWorkspaceMissingIfNeeded() == true { return }
                await self?.viewModel?.periodicRefresh()
            }
        }
    }

    #if DEBUG
    /// Applies debug UI state after the batch repository picker finishes
    /// selecting a tab (which otherwise skips the single-open debug hook).
    func applyDebugStateForPreview(to model: RepoViewModel) async {
        await applyDebugUIState(to: model)
    }

    /// Development hook used by the UI review tooling: `KNOT_UI_STATE=history|diff`.
    private func applyDebugUIState(to model: RepoViewModel) async {
        guard let state = DebugFlags.string("KNOT_UI_STATE") else { return }
        switch state {
        case "history":
            model.section = .history
        case "commit":
            model.section = .history
            if let commit = model.snapshot.commits.first {
                await model.selectCommit(commit)
            }
        case "commit-detail":
            model.section = .history
            if let commit = model.snapshot.commits.first {
                model.loadCommitDetail(commit)
            }
        case "project":
            model.loadProjectDetail()
        case "branch-detail":
            if let branch = model.snapshot.refs.first(where: { $0.kind == .branch && $0.isHead }) {
                model.loadBranchDetail(branch: branch.shortName)
            }
        case "main-sync":
            model.requestMainBranchSyncMerge()
        case "merge-review":
            model.requestMergeReview()
        case "diff":
            model.section = .changes
            if let entry = model.unstagedEntries.first ?? model.stagedEntries.first {
                await model.select(path: entry.path, isStaged: entry.isStaged)
            }
        default:
            break
        }
    }
    #endif

    /// Refreshes the active project's local metadata when Knot becomes active
    /// again. FSEvents can coalesce or delay background changes (for example a
    /// commit made in Terminal while Knot was hidden); this ensures returning
    /// to the app immediately shows the latest HEAD and refs without fetching.
    func refreshActiveRepositoryOnActivation() {
        guard !isShowingHome, viewModel != nil else { return }
        scheduleRefresh(gitChanged: true, worktreeChanged: true, forceLocal: true)
        // 外部增删工作树目录或 Git 元数据后，回到前台时同步侧栏的占用标记。
        viewModel?.scheduleWorktreeRefresh(showError: false)
        // 外部编辑文件后回到前台，刷新最近文件变动排序所需的时间戳。
        refreshAllProjectLastFileChangeDates()
    }

    private func scheduleRefresh(gitChanged: Bool, worktreeChanged: Bool, forceLocal: Bool = false) {
        let autoRefresh = UserDefaults.standard.object(
            forKey: "settings.autoRefresh"
        ) as? Bool ?? true
        guard autoRefresh || forceLocal else { return }

        pendingRefreshGit = pendingRefreshGit || gitChanged
        pendingRefreshWorktree = pendingRefreshWorktree || worktreeChanged
        scheduledRefresh?.cancel()
        scheduledRefresh = Task { @MainActor [weak self] in
            // The watcher already coalesces bursts; only a tiny yield is
            // needed before reading status so editing a file shows up almost
            // instantly in the Changes list.
            try? await Task.sleep(nanoseconds: 30_000_000)
            guard !Task.isCancelled else { return }
            self?.startPendingRefreshIfNeeded()
        }
    }

    /// Runs at most one refresh at a time. A new watcher event only updates
    /// pending flags/debounce; it never cancels Git work that is already in
    /// flight (cancelling `git diff` would otherwise surface as an error).
    private func startPendingRefreshIfNeeded() {
        guard refreshExecutionTask == nil, let model = viewModel else { return }
        if markWorkspaceMissingIfNeeded() { return }
        guard !model.isBusy else {
            scheduledRefresh?.cancel()
            scheduledRefresh = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                self?.startPendingRefreshIfNeeded()
            }
            return
        }
        guard pendingRefreshGit || pendingRefreshWorktree else { return }
        let gitChanged = pendingRefreshGit
        let worktreeChanged = pendingRefreshWorktree
        pendingRefreshGit = false
        pendingRefreshWorktree = false

        refreshExecutionGeneration &+= 1
        let generation = refreshExecutionGeneration
        refreshExecutionTask = Task { @MainActor [weak self] in
            if gitChanged {
                await model.refreshMetadata(showError: false)
            } else if worktreeChanged {
                await model.refreshStatus(showError: false)
            }
            guard let self, !Task.isCancelled, generation == self.refreshExecutionGeneration else { return }
            self.refreshExecutionTask = nil
            if self.pendingRefreshGit || self.pendingRefreshWorktree {
                self.startPendingRefreshIfNeeded()
            }
        }
    }

    private func beginWorking() {
        workingOperationCount += 1
        if !isWorking { isWorking = true }
    }

    private func endWorking() {
        workingOperationCount = max(0, workingOperationCount - 1)
        if workingOperationCount == 0 { isWorking = false }
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let gitError = error as? GitError, case .cancelled = gitError { return true }
        return false
    }

    /// Debug tracing enabled with KNOT_DEBUG=1 (used by smoke tests).
    private func trace(_ message: String) {
        guard DebugFlags.string("KNOT_DEBUG") == "1" else { return }
        KnotLog.debug(.app, message)
    }

    func describe(_ error: Error) -> String {
        let text: String
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            text = description
        } else {
            text = error.localizedDescription
        }
        return SecretRedactor.redact(text)
    }
}
