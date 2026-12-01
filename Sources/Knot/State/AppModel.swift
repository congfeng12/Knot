import AppKit
import Foundation
import GitKit
import RepoKit
import SwiftUI

/// Application-level state: git discovery, recent repositories and the active repository view model.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var recentRepositories: [URL] = []
    @Published private(set) var viewModel: RepoViewModel?
    @Published var errorMessage: String?
    @Published var isWorking = false
    @Published var showCloneSheet = false
    @Published var showNewBranchSheet = false
    @Published private(set) var gitExecutablePath = "未找到"
    @Published private(set) var gitVersion = ""

    private var store = RecentRepositoriesStore()
    private var executor: GitExecutor?
    private var watcher: RepoWatcher?
    private var scheduledRefresh: Task<Void, Never>?

    init() {
        recentRepositories = store.load()
    }

    func bootstrap() async {
        guard executor == nil else { return }
        if let located = await GitExecutableLocator.locateWorking() {
            executor = located.executor
            gitExecutablePath = located.executor.executableURL.path
            gitVersion = located.version.raw
        } else {
            errorMessage = "未找到可用的 git。请先安装 Xcode Command Line Tools：xcode-select --install"
        }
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
        await bootstrap()
        guard let executor else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let repository = try await GitRepository.open(at: url, executor: executor)
            try await activate(repository: repository)
            trace("opened repository: \(repository.rootURL.path)")
        } catch {
            errorMessage = describe(error)
            trace("open failed: \(describe(error))")
        }
    }

    func createRepository(at url: URL) async {
        await bootstrap()
        guard let executor else { return }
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

    func clone(remote: String, destination: URL) async {
        await bootstrap()
        guard let executor else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let repository = try await GitRepository.clone(from: remote, to: destination, executor: executor)
            try await activate(repository: repository)
            recentRepositories = store.add(repository.rootURL)
            showCloneSheet = false
        } catch {
            errorMessage = describe(error)
        }
    }

    func closeRepository() {
        scheduledRefresh?.cancel()
        watcher?.stop()
        watcher = nil
        viewModel = nil
    }

    func removeRecent(_ url: URL) {
        recentRepositories = store.remove(url)
    }

    private func activate(repository: GitRepository) async throws {
        scheduledRefresh?.cancel()
        watcher?.stop()

        let session = try await RepoSession(repository: repository)
        let model = RepoViewModel(session: session)
        await model.refresh(showError: false)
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
    }

    #if DEBUG
    /// Development hook used by the UI review tooling: `KNOT_UI_STATE=history|diff`.
    private func applyDebugUIState(to model: RepoViewModel) async {
        guard let state = ProcessInfo.processInfo.environment["KNOT_UI_STATE"] else { return }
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
        scheduledRefresh?.cancel()
        scheduledRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await self?.viewModel?.refresh(showError: false)
        }
    }

    /// Debug tracing enabled with KNOT_DEBUG=1 (used by smoke tests).
    private func trace(_ message: String) {
        guard ProcessInfo.processInfo.environment["KNOT_DEBUG"] == "1" else { return }
        FileHandle.standardError.write(Data("[Knot] \(message)\n".utf8))
    }

    func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}
