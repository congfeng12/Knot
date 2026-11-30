import AppKit
import SwiftUI

struct RepoView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 238, max: 320)
        } content: {
            ChangesPane(model: model)
                .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 460)
        } detail: {
            DiffDetailView(model: model)
        }
        .navigationTitle(model.repositoryName)
        .navigationSubtitle(subtitle)
        .toolbar { toolbarContent }
        .overlay(alignment: .top) {
            if model.showCommandPalette {
                CommandPaletteView(model: model)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .alert("出错了", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var subtitle: String {
        var parts = [model.branch.displayName]
        if model.operation != .idle {
            parts.append(model.operation.displayName)
        }
        if let tracking = model.branch.trackingDescription {
            parts.append(tracking)
        }
        return parts.joined(separator: " · ")
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            branchMenu
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                Task { await model.fetch() }
            } label: {
                Label("抓取", systemImage: "arrow.down.circle")
            }
            .help("Fetch（⇧⌘F）")

            Button {
                Task { await model.pull() }
            } label: {
                Label("拉取", systemImage: "arrow.down.to.line")
            }
            .help("Pull（⇧⌘L）")

            Button {
                Task { await model.push() }
            } label: {
                Label("推送", systemImage: "arrow.up.circle")
            }
            .help("Push（⇧⌘P）")

            Menu {
                Button("新建分支…") { appModel.showNewBranchSheet = true }
                Button("Stash 所有变更") { Task { await model.stashChanges() } }
                Divider()
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.repositoryURL])
                }
                Button("关闭仓库") { appModel.closeRepository() }
            } label: {
                Label("更多", systemImage: "ellipsis.circle")
            }

            Button {
                model.showCommandPalette.toggle()
            } label: {
                Label("命令面板", systemImage: "command")
            }
            .help("命令面板（⌘K）")
        }
    }

    private var branchMenu: some View {
        Menu {
            let branches = model.snapshot.refs.filter { $0.kind == .branch }
            if branches.isEmpty {
                Text("没有本地分支")
            } else {
                ForEach(branches) { branch in
                    Button {
                        Task { await model.checkout(branch: branch.shortName) }
                    } label: {
                        if branch.isHead {
                            Label(branch.shortName, systemImage: "checkmark")
                        } else {
                            Text(branch.shortName)
                        }
                    }
                }
            }
            Divider()
            Button("新建分支…") { appModel.showNewBranchSheet = true }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 11))
                Text(model.branch.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if model.branch.ahead > 0 || model.branch.behind > 0 {
                    Text(trackingLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var trackingLabel: String {
        var parts: [String] = []
        if model.branch.ahead > 0 { parts.append("↑\(model.branch.ahead)") }
        if model.branch.behind > 0 { parts.append("↓\(model.branch.behind)") }
        return parts.joined(separator: " ")
    }
}

// MARK: - Changes / history pane

struct ChangesPane: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.section) {
                ForEach(RepoViewModel.Section.allCases) { section in
                    Text(section.title).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            switch model.section {
            case .changes:
                ChangesListView(model: model)
                Divider()
                CommitBox(model: model)
            case .history:
                HistoryView(model: model)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }
}
