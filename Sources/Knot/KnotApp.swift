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

struct KnotCommands: Commands {
    @ObservedObject var appModel: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开仓库…") { appModel.chooseRepository() }
                .keyboardShortcut("o")
            Button("初始化仓库…") { appModel.chooseNewRepositoryLocation() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("克隆仓库…") { appModel.showCloneSheet = true }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Divider()
            Button("关闭仓库") { appModel.closeRepository() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
        }

        CommandMenu("仓库") {
            Button("刷新") {
                Task { await appModel.viewModel?.refresh() }
            }
            .keyboardShortcut("r")
            .disabled(appModel.viewModel == nil)

            Divider()

            Button("抓取") {
                Task { await appModel.viewModel?.fetch() }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(appModel.viewModel == nil)

            Button("拉取") {
                Task { await appModel.viewModel?.pull() }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(appModel.viewModel == nil)

            Button("推送") {
                Task { await appModel.viewModel?.push() }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(appModel.viewModel == nil)

            Divider()

            Button("暂存全部变更") {
                Task { await appModel.viewModel?.stageAll() }
            }
            .disabled(appModel.viewModel == nil)

            Button("取消全部暂存") {
                Task { await appModel.viewModel?.unstageAll() }
            }
            .disabled(appModel.viewModel == nil)

            Button("Stash 所有变更") {
                Task { await appModel.viewModel?.stashChanges() }
            }
            .disabled(appModel.viewModel == nil)

            Button("新建分支…") { appModel.showNewBranchSheet = true }
                .disabled(appModel.viewModel == nil)
        }

        CommandMenu("视图") {
            Button("命令面板") {
                appModel.viewModel?.showCommandPalette.toggle()
            }
            .keyboardShortcut("k")
            .disabled(appModel.viewModel == nil)

            Button("变更") { appModel.viewModel?.section = .changes }
                .keyboardShortcut("1")
                .disabled(appModel.viewModel == nil)

            Button("历史") { appModel.viewModel?.section = .history }
                .keyboardShortcut("2")
                .disabled(appModel.viewModel == nil)
        }
    }
}
