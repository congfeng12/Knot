import AppKit
import GitKit
import SwiftUI

@main
struct KnotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appModel = AppModel()
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appModel)
                .environment(\.locale, appLocale)
        }
        .defaultSize(width: 1200, height: 700)
        .commands {
            KnotCommands(appModel: appModel)
        }

        Settings {
            SettingsView()
                .environmentObject(appModel)
                .environment(\.locale, appLocale)
        }
    }
}

/// Menu bar structure mirrors Nimble 0.0.49:
/// Knot · File · Edit · View · Changes · Repository · Window · Help.
struct KnotCommands: Commands {
    @ObservedObject var appModel: AppModel

    private var model: RepoViewModel? { appModel.viewModel }
    private var hasRepo: Bool { model != nil }
    private var repoURL: URL? { model?.repositoryURL }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Knot") {
                NSApplication.shared.orderFrontStandardAboutPanel(nil)
            }
        }

        // MARK: File

        CommandGroup(replacing: .newItem) {
            Button("Open…") { appModel.chooseRepository() }
                .keyboardShortcut("o")
            Menu("Open recent") {
                if appModel.recentRepositories.isEmpty {
                    Text("No recent repositories")
                } else {
                    ForEach(appModel.recentRepositories, id: \.self) { url in
                        Button(url.lastPathComponent) {
                            Task { await appModel.openRepository(at: url) }
                        }
                    }
                }
            }
            Button("Switch repository…") { model?.showCommandPalette = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Divider()
            Button("Open in Finder") { openInFinder() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Button("Open in Visual Studio Code") { openInEditor() }
                .disabled(!hasRepo)
            Button("Open in terminal") { openInTerminal() }
                .disabled(!hasRepo)
            Divider()
            Button("Close") { appModel.closeRepository() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(!hasRepo)
                .disabled(!hasRepo)
        }

        // MARK: View (system keeps Show Tab Bar / Enter Full Screen)

        CommandGroup(after: .sidebar) {
            Button("Show Sidebar") {
                NotificationCenter.default.post(name: .knotToggleSidebar, object: nil)
            }
            .disabled(!hasRepo)

            Divider()

            Button("Staging") { model?.section = .changes }
                .keyboardShortcut("1")
                .disabled(!hasRepo)
            Button("History") { model?.section = .history }
                .keyboardShortcut("2")
                .disabled(!hasRepo)

            Divider()

            Button("Show whole file") {
                Task { await model?.toggleWholeFile() }
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(!hasRepo)

            Button("Toggle side by side diff") {
                model?.toggleDiffLayout()
            }
            .keyboardShortcut("d", modifiers: [.command, .option])
            .disabled(!hasRepo)

            Button("Quick action") { model?.showCommandPalette = true }
                .keyboardShortcut("k")
                .disabled(!hasRepo)
            Button("Refresh repository") {
                Task { await model?.refresh() }
            }
            .keyboardShortcut("r")
            .disabled(!hasRepo)
        }

        // MARK: Changes

        CommandMenu("Changes") {
            Button("Stage all changes") { Task { await model?.stageAll() } }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Button("Unstage all changes") { Task { await model?.unstageAll() } }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Divider()
            Button("Commit") { Task { await model?.commit() } }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!(model?.canCommit ?? false))
            Button("Commit and push") { Task { await model?.commitAndPush() } }
                .keyboardShortcut(.return, modifiers: [.command, .option])
                .disabled(!(model?.canCommit ?? false))
            Divider()
            Button("Discard all changes") { discardAllChanges() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!hasRepo)
        }

        // MARK: Repository

        CommandMenu("Repository") {
            Button("Fetch") { Task { await model?.fetch() } }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Button("Pull") { Task { await model?.pull() } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Button("Push") { Task { await model?.push() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!hasRepo)

            Divider()

            Button("Branch") { appModel.showNewBranchSheet = true }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(!hasRepo)
            Button("Copy Branch Name") {
                guard let model, !model.branch.displayName.isEmpty else { return }
                model.notifyCopied(model.branch.displayName)
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(!hasRepo || model?.branch.displayName.isEmpty != false)
            Button("Merge…") { appModel.showMergeSheet = true }
                .disabled(!hasRepo)
            Button("Filter History to this branch") {
                model?.section = .history
                Task { await model?.setHistoryCurrentBranchOnly(true) }
            }
            .disabled(!hasRepo || model?.historyCurrentBranchOnly == true)

            Divider()

            Button("Stash") { Task { await model?.stashChanges() } }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!hasRepo)
            Button("Pop stash") { Task { await model?.applyStash(index: 0) } }
                .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                .disabled(!(model?.snapshot.stashes.isEmpty == false))

            Divider()

        }

        // MARK: Help

        CommandGroup(replacing: .help) {
            Button("Send feedback") {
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
        let alert = NSAlert()
        alert.messageText = "Discard all changes?"
        alert.informativeText = "All uncommitted work in the working tree will be lost."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Discard All Changes")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await model.discardAllChanges() }
    }
}
