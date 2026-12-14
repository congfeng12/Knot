import AppKit
import SwiftUI

@main
struct KnotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appModel = AppModel()
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.english.rawValue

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
            Button("Check for Updates…") {}
                .disabled(true)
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
            Button("Close All") { appModel.closeRepository() }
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

            Button("Zoom in") {}
                .keyboardShortcut("+")
                .disabled(true)
            Button("Zoom out") {}
                .keyboardShortcut("-")
                .disabled(true)
            Button("Actual size") {}
                .keyboardShortcut("0")
                .disabled(true)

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
                .disabled(!hasRepo)
            Button("Merge") {}
                .disabled(true)
            Button("Merge main into branch") {}
                .disabled(true)
            Button("Rebase branch onto main") {}
                .disabled(true)
            Button("Filter History to this branch") {}
                .disabled(true)
            Button("Fast-forward branch") {}
                .disabled(true)

            Divider()

            Button("Stash") { Task { await model?.stashChanges() } }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!hasRepo)
            Button("Pop stash") { Task { await model?.applyStash(index: 0) } }
                .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                .disabled(!(model?.snapshot.stashes.isEmpty == false))

            Divider()

            Button("New tag…") {}
                .disabled(true)
            Button("Push tags") {}
                .disabled(true)
            Button("Edit remote…") {}
                .disabled(true)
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
        guard let url = repoURL,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    private func openInTerminal() {
        guard let url = repoURL else { return }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        guard FileManager.default.fileExists(atPath: terminal.path) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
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
