import AppKit
import GitKit
import PlatformKit
import SwiftUI

@main
struct KnotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appModel = AppModel()
    @StateObject private var shortcutStore = ShortcutStore()
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @StateObject private var menuBarQuickCommitStore = MenuBarQuickCommitStore.shared

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    var body: some Scene {
        Window("Knot", id: "main") {
            RootView()
                .environmentObject(appModel)
                .environmentObject(shortcutStore)
                .environment(\.locale, appLocale)
        }
        .defaultSize(width: 1200, height: 700)
        .commands {
            KnotCommands(appModel: appModel, shortcutStore: shortcutStore)
        }

        MenuBarExtra(
            "Knot Quick Commit",
            systemImage: "arrow.triangle.branch",
            isInserted: Binding(
                get: { menuBarQuickCommitStore.isInserted },
                set: { menuBarQuickCommitStore.setInserted($0) }
            )
        ) {
            QuickCommitMenuView()
                .environmentObject(appModel)
                .environmentObject(shortcutStore)
                .environment(\.locale, appLocale)
        }
        .menuBarExtraStyle(.window)

    }
}

/// Menu bar structure mirrors Nimble 0.0.49:
/// Knot · File · Edit · View · Changes · Repository · Window · Help.
struct KnotCommands: Commands {
    @ObservedObject var appModel: AppModel
    @ObservedObject var shortcutStore: ShortcutStore
    // Menu titles use `L10n.t`, not LocalizedStringKey. Observing the stored
    // language makes SwiftUI rebuild the command tree on a language switch.
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @AppStorage("settings.showTabBar") private var showTabBar = true

    private var model: RepoViewModel? { appModel.viewModel }
    private var hasRepo: Bool { appModel.menuSnapshot.hasRepo }
    private var repoURL: URL? { model?.repositoryURL }

    var body: some Commands {
        let _ = appLanguage
        CommandGroup(replacing: .appSettings) {
            Button(L10n.t("Settings…")) {
                appModel.showSettings = true
            }
            .keyboardShortcut(",", modifiers: [.command])
        }

        CommandGroup(replacing: .appInfo) {
            Button(L10n.t("About Knot")) {
                NSApplication.shared.orderFrontStandardAboutPanel(nil)
            }
        }

        // MARK: File

        CommandGroup(replacing: .newItem) {
            Button(L10n.t("Open…")) { appModel.chooseRepository() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .openRepository))
            Button(L10n.t("Clone repository…")) { appModel.showCloneSheet = true }
            Menu(L10n.t("Open recent")) {
                if appModel.recentRepositories.isEmpty {
                    Text(L10n.t("No recent repositories"))
                } else {
                    ForEach(appModel.recentRepositories, id: \.self) { url in
                        Button(url.lastPathComponent) {
                            Task { await appModel.openRepository(at: url) }
                        }
                    }
                }
            }
            Button(L10n.t("Switch repository…")) { model?.showCommandPalette = true }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .switchRepository))
                .disabled(!hasRepo)
            Divider()
            Button(L10n.t("Open in Finder")) { openInFinder() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .openInFinder))
                .disabled(!hasRepo)
            Button(L10n.t("Open in Visual Studio Code")) { openInEditor() }
                .disabled(!hasRepo)
            Button(L10n.t("Open in terminal")) { openInTerminal() }
                .disabled(!hasRepo)
            Divider()
            Button(L10n.t("Close")) { appModel.closeRepository() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .closeRepository))
                .disabled(!hasRepo)
        }

        // MARK: View (system keeps Show Tab Bar / Enter Full Screen)

        CommandGroup(after: .sidebar) {
            Button(L10n.t("Show Home")) { appModel.showHome() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .showHome))

            Button(L10n.t("New Tab")) { appModel.chooseRepositoryForNewTab() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .newTab))

            Button(L10n.t("Close Tab")) { appModel.closeActiveTab() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .closeTab))
                .disabled(!hasRepo)

            Button(L10n.t(showTabBar ? "Hide Tab Bar" : "Show Tab Bar")) { appModel.toggleTabBar() }

            Button(L10n.t(appModel.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar")) {
                NotificationCenter.default.post(name: .knotToggleSidebar, object: nil)
            }
            .disabled(!hasRepo)

            Divider()

            Button(L10n.t("Staging")) { model?.section = .changes }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .changes))
                .disabled(!hasRepo)
            Button(L10n.t("History")) { model?.section = .history }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .history))
                .disabled(!hasRepo)

            Divider()

            Button(L10n.t("Show whole file")) {
                Task { await model?.toggleWholeFile() }
            }
            .knotKeyboardShortcut(shortcutStore.shortcut(for: .showWholeFile))
            .disabled(!hasRepo)

            Button(L10n.t("Toggle side by side diff")) {
                model?.toggleDiffLayout()
            }
            .knotKeyboardShortcut(shortcutStore.shortcut(for: .toggleSideBySide))
            .disabled(!hasRepo)

            Button(L10n.t("Quick action")) { model?.showCommandPalette = true }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .quickAction))
                .disabled(!hasRepo)
            Button(L10n.t("Refresh repository")) {
                Task { await model?.refresh() }
            }
            .knotKeyboardShortcut(shortcutStore.shortcut(for: .refreshRepository))
            .disabled(!hasRepo)
        }

        // MARK: Changes

        CommandMenu(L10n.t("Changes")) {
            Button(L10n.t("Stage all changes")) { Task { await model?.stageAll() } }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .stageAll))
                .disabled(!hasRepo)
            Button(L10n.t("Unstage all changes")) { Task { await model?.unstageAll() } }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .unstageAll))
                .disabled(!hasRepo)
            Divider()
            Button(L10n.t("Commit")) { Task { await model?.commit() } }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .commit))
                .disabled(!appModel.menuSnapshot.canCommit)
            Button(L10n.t("Commit and push")) { Task { await model?.commitAndPush() } }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .commitAndPush))
                .disabled(!appModel.menuSnapshot.canCommit)
            Toggle(
                L10n.t("Amend last commit"),
                isOn: Binding(
                    get: { appModel.menuSnapshot.amendLastCommit },
                    set: { model?.amendLastCommit = $0 }
                )
            )
            .disabled(!appModel.menuSnapshot.canCommit)
            Divider()
            Button(L10n.t("Discard all changes")) { discardAllChanges() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .discardAll))
                .disabled(!hasRepo)
        }

        // MARK: Repository

        CommandMenu(L10n.t("Repository")) {
            Button(L10n.t("Fetch")) { model?.startFetch() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .fetch))
                .disabled(!hasRepo)
            Button(L10n.t("Pull")) { model?.startPull() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .pull))
                .disabled(!hasRepo)
            Button(L10n.t("Push")) { model?.startPush() }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .push))
                .disabled(!hasRepo)

            Divider()

            Button(L10n.t("Branch")) { appModel.showNewBranchSheet = true }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .newBranch))
                .disabled(!hasRepo)
            Button(L10n.t("工作树…")) { appModel.presentWorktreeSheet() }
                .disabled(!hasRepo)
            Button(L10n.t("Copy Branch Name")) {
                _ = model?.copyBranchName()
            }
            .knotKeyboardShortcut(shortcutStore.shortcut(for: .copyBranchName))
            .disabled(!hasRepo || appModel.menuSnapshot.branchDisplayName.isEmpty)
            Button(L10n.t("Merge…")) { appModel.showMergeSheet = true }
                .disabled(!hasRepo)
            Button(L10n.t("Filter History to this branch")) {
                model?.section = .history
                Task { await model?.setHistoryCurrentBranchOnly(true) }
            }
            .disabled(!hasRepo || appModel.menuSnapshot.historyCurrentBranchOnly)

            Divider()

            Button(L10n.t("Stash")) { Task { await model?.stashChanges() } }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .stash))
                .disabled(!hasRepo)
            Button(L10n.t("Pop stash")) { Task { await model?.applyStash(index: 0) } }
                .knotKeyboardShortcut(shortcutStore.shortcut(for: .popStash))
                .disabled(!appModel.menuSnapshot.hasStashes)

            Divider()

        }

        // MARK: Help

        CommandGroup(replacing: .help) {
            Button(L10n.t("Send feedback")) {
                if let url = URL(string: "https://github.com/congfeng12/Knot/issues") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    // MARK: - Actions

    private func openInFinder() {
        guard let url = repoURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func openInEditor() {
        guard let url = repoURL else { return }
        guard let app = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.microsoft.VSCode"
        ) else {
            presentMissingApplicationAlert("Visual Studio Code")
            return
        }
        NSWorkspace.shared.open(
            [url],
            withApplicationAt: app,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            if let error { presentOpenError(error) }
        }
    }

    private func openInTerminal() {
        guard let url = repoURL else { return }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        guard FileManager.default.fileExists(atPath: terminal.path) else {
            presentMissingApplicationAlert("Terminal")
            return
        }
        NSWorkspace.shared.open(
            [url],
            withApplicationAt: terminal,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            if let error { presentOpenError(error) }
        }
    }

    private func presentMissingApplicationAlert(_ name: String) {
        let alert = NSAlert()
        alert.messageText = L10n.tFormat("未找到 %@", name)
        alert.informativeText = L10n.t("请先安装该应用，或在系统设置中指定默认打开方式。")
        alert.alertStyle = .informational
        alert.runModal()
    }

    private func presentOpenError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.t("无法打开仓库")
        alert.informativeText = SecretRedactor.redact(error.localizedDescription)
        alert.alertStyle = .warning
        alert.runModal()
    }

    private func discardAllChanges() {
        guard let model, hasRepo else { return }
        let confirms = UserDefaults.standard.object(
            forKey: "settings.confirmDiscard"
        ) as? Bool ?? true
        if confirms {
            let alert = NSAlert()
            alert.messageText = L10n.t("放弃全部未暂存更改？")
            alert.informativeText = L10n.t("工作区中尚未暂存的改动会被丢弃，已暂存的内容会保留。")
            alert.alertStyle = .warning
            alert.addButton(withTitle: L10n.t("放弃全部更改"))
            alert.addButton(withTitle: L10n.t("取消"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { await model.discardAllChanges() }
    }
}
