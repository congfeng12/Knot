import AppKit
import Combine
import Foundation
import GitKit
import PlatformKit
import RepoKit
import SwiftUI

/// Application-level state: git discovery, recent repositories and the active repository view model.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var recentRepositories: [URL] = []
    @Published private(set) var viewModel: RepoViewModel? {
        didSet { observeViewModel() }
    }
    private var viewModelObservation: AnyCancellable?
    @Published var errorMessage: String?
    @Published var isWorking = false
    @Published var showCloneSheet = false
    @Published var showNewBranchSheet = false
    @Published var showMergeSheet = false
    /// Hover hint currently shown under a toolbar control, if any.
    @Published var toolbarHint: ToolbarHint?
    @Published private(set) var gitAvailable = true
    @Published private(set) var gitExecutablePath = "未找到"
    /// The startup fetch is tracked so closing/switching repositories cannot
    /// leave a background refresh running against the old repository.
    private var fetchOnOpenTask: Task<Void, Never>?
    @Published private(set) var gitVersion = ""

    private var store = RecentRepositoriesStore()
    private var executor: GitExecutor?
    private var bootstrapTask: Task<Bool, Never>?
    private var watcher: RepoWatcher?
    private var scheduledRefresh: Task<Void, Never>?
    private var periodicRefresh: Task<Void, Never>?
    #if DEBUG
    private var previewWindow: NSWindow?
    #endif

    init() {
        recentRepositories = store.load()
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
        return false
    }

    /// Returns the executor, re-probing once before reporting git as missing.
    private func resolvedExecutor() async -> GitExecutor? {
        if await bootstrap() { return executor }
        if await bootstrap(force: true) { return executor }
        errorMessage = Self.gitMissingMessage
        return nil
    }

    // MARK: - Repository lifecycle

    func chooseRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "打开"
        panel.message = "选择一个 Git 仓库目录"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await openRepository(at: url) }
        }
    }

    func openRepository(at url: URL) async {
        guard let executor = await resolvedExecutor() else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let repository = try await GitRepository.open(at: url, executor: executor)
            try await activate(repository: repository)
            trace("opened repository: \(repository.rootURL.path)")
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
        } catch {
            errorMessage = describe(error)
            trace("open failed: \(describe(error))")
        }
    }

    func createRepository(at url: URL) async {
        guard let executor = await resolvedExecutor() else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let repository = try await GitRepository.initialize(at: url, executor: executor)
            try await activate(repository: repository)
            recentRepositories = store.add(repository.rootURL)
        } catch {
            errorMessage = describe(error)
        }
    }

    func chooseNewRepositoryLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "创建"
        panel.message = "选择要初始化为 Git 仓库的目录"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await createRepository(at: url) }
        }
    }

    @discardableResult
    func clone(remote: String, destination: URL) async -> Bool {
        guard let executor = await resolvedExecutor() else { return false }
        isWorking = true
        defer { isWorking = false }
        let repository: GitRepository
        do {
            repository = try await GitRepository.clone(
                from: remote,
                to: destination,
                executor: executor
            )
        } catch {
            if error is CancellationError
                || (error as? GitError).map({ if case .cancelled = $0 { return true }; return false }) == true {
                errorMessage = nil
            } else {
                errorMessage = describe(error)
            }
            return false
        }

        // The clone already exists on disk. If activation fails (permissions,
        // missing work tree, a stale repository lock), say so explicitly
        // instead of reporting it as a failed clone.
        do {
            try await activate(repository: repository)
        } catch {
            errorMessage = L10n.tFormat(
                "已克隆到 %@，但打开失败：%@",
                destination.path,
                describe(error)
            )
            return false
        }
        recentRepositories = store.add(repository.rootURL)
        showCloneSheet = false
        return true
    }

    /// Applies the History page-size preference to the open repository.
    /// Settings are also read when a repository is opened, so changing this
    /// with no window open still takes effect next time.
    func applyHistoryPageSize(_ size: Int) async {
        await viewModel?.setHistoryPageSize(size)
    }

    /// Menus observe `AppModel`, not the nested `RepoViewModel`. Forward the
    /// latter's changes so Commit/Push/Pop stash enablement updates live.
    private func observeViewModel() {
        viewModelObservation?.cancel()
        viewModelObservation = viewModel?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func closeRepository() {
        scheduledRefresh?.cancel()
        periodicRefresh?.cancel()
        fetchOnOpenTask?.cancel()
        periodicRefresh = nil
        fetchOnOpenTask = nil
        watcher?.stop()
        watcher = nil
        viewModel = nil
        errorMessage = nil
    }

    func removeRecent(_ url: URL) {
        recentRepositories = store.remove(url)
    }

    private func activate(repository: GitRepository) async throws {
        guard !repository.isBare else {
            throw GitError.invalidOutput(
                command: "open",
                detail: "暂不支持裸仓库（bare repository），请打开带工作区的仓库。"
            )
        }
        scheduledRefresh?.cancel()
        periodicRefresh?.cancel()
        watcher?.stop()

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
        let model = RepoViewModel(
            session: session,
            snapshot: initialSnapshot,
            historyPageSize: storedPageSize
        )
        viewModel = model
        recentRepositories = store.add(repository.rootURL)
        #if DEBUG
        await applyDebugUIState(to: model)
        #endif

        let watcher = RepoWatcher(watchPaths: [repository.rootURL, repository.gitDirectoryURL]) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleRefresh()
            }
        }
        self.watcher = watcher
        watcher.start()
        startPeriodicRefresh()

        if UserDefaults.standard.object(forKey: "settings.fetchOnOpen") as? Bool ?? true {
            fetchOnOpenTask?.cancel()
            fetchOnOpenTask = Task { [weak model] in
                guard let model else { return }
                await model.periodicRefresh()
            }
        }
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
                await self?.viewModel?.periodicRefresh()
            }
        }
    }

    #if DEBUG
    /// Development hook used by the UI review tooling: `KNOT_UI_STATE=history|diff`.
    private func applyDebugUIState(to model: RepoViewModel) async {
        guard let state = DebugFlags.string("KNOT_UI_STATE") else { return }
        switch state {
        case "history":
            model.section = .history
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

    private func scheduleRefresh() {
        let autoRefresh = UserDefaults.standard.object(
            forKey: "settings.autoRefresh"
        ) as? Bool ?? true
        guard autoRefresh else { return }

        scheduledRefresh?.cancel()
        scheduledRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await self?.viewModel?.refresh(showError: false)
        }
    }

    /// Debug tracing enabled with KNOT_DEBUG=1 (used by smoke tests).
    private func trace(_ message: String) {
        guard DebugFlags.string("KNOT_DEBUG") == "1" else { return }
        KnotLog.app.debug("\(message, privacy: .public)")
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
