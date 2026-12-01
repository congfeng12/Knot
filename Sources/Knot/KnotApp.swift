import AppKit
import SwiftUI

@main
struct KnotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appModel = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appModel)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            KnotCommands(appModel: appModel)
        }

        Settings {
            SettingsView()
                .environmentObject(appModel)
        }
    }
}

/// Menu bar structure mirrors Nimble: File, Edit, View, Repository, Changes, Window, Help.
struct KnotCommands: Commands {
    @ObservedObject var appModel: AppModel

    private var model: RepoViewModel? { appModel.viewModel }
    private var hasRepo: Bool { model != nil }

    var body: some Commands {
        // File
        CommandGroup(replacing: .newItem) {
            Button("新建仓库…") { appModel.chooseNewRepositoryLocation() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("克隆仓库…") { appModel.showCloneSheet = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("打开仓库…") { appModel.chooseRepository() }
                .keyboardShortcut("o")
            Menu("打开最近") {
                if appModel.recentRepositories.isEmpty {
                    Text("没有最近仓库")
                } else {
                    ForEach(appModel.recentRepositories, id: \.self) { url in
                        Button(url.lastPathComponent) {
                            Task { await appModel.openRepository(at: url) }
                        }
                    }
                }
            }
            Divider()
            Button("关闭仓库") { appModel.closeRepository() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(!hasRepo)
        }

        // View additions (system keeps "Enter Full Screen" etc.)
        CommandGroup(after: .sidebar) {
            Button("变更") { model?.section = .changes }
                .keyboardShortcut("1")
                .disabled(!hasRepo)
            Button("历史") { model?.section = .history }
                .keyboardShortcut("2")
                .disabled(!hasRepo)
            Divider()
            Button("命令面板") { model?.showCommandPalette.toggle() }
                .keyboardShortcut("k")
                .disabled(!hasRepo)
            Button("显示完整文件") {
                Task { await model?.toggleWholeFile() }
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(!hasRepo)
            Button("并排 Diff") { model?.toggleDiffLayout() }
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(!hasRepo)
            Divider()
            Button("进入全屏幕") { NSApp.keyWindow?.toggleFullScreen(nil) }
                .keyboardShortcut("f", modifiers: [.control, .command])
        }

        // Repository
        CommandMenu("仓库") {
            Button("抓取") { Task { await model?.fetch() } }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Button("拉取") { Task { await model?.pull() } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Button("推送") { Task { await model?.push() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!hasRepo)

            Divider()

            Button("新建分支…") { appModel.showNewBranchSheet = true }
                .disabled(!hasRepo)
            Button("Stash 所有变更") { Task { await model?.stashChanges() } }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!hasRepo)

            Divider()

            Button("在 Finder 中显示") {
                guard let url = model?.repositoryURL else { return }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!hasRepo)
        }

        // Changes
        CommandMenu("变更") {
            Button("暂存全部") { Task { await model?.stageAll() } }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Button("取消全部暂存") { Task { await model?.unstageAll() } }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!hasRepo)
            Button("丢弃全部更改…") { Task { await model?.discardAllChanges() } }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!hasRepo)

            Divider()

            Button("提交") { Task { await model?.commit() } }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!(model?.canCommit ?? false))
            Button("提交并推送") { Task { await model?.commitAndPush() } }
                .keyboardShortcut(.return, modifiers: [.command, .option])
                .disabled(!(model?.canCommit ?? false))
            Button(model?.amendLastCommit == true ? "取消修改上次提交" : "修改上次提交") {
                model?.amendLastCommit.toggle()
            }
            .disabled(!hasRepo)
        }

        // Help
        CommandGroup(replacing: .help) {
            Button("Knot 帮助") {
                if let url = URL(string: "https://github.com/congfeng12/Knot") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("报告问题") {
                if let url = URL(string: "https://github.com/congfeng12/Knot/issues") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}
