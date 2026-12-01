import AppKit
import DesignSystem
import SwiftUI

struct RepoView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 196, ideal: 228, max: 300)
        } content: {
            ChangesPane(model: model)
                .navigationSplitViewColumnWidth(min: 300, ideal: 332, max: 460)
        } detail: {
            DiffDetailView(model: model)
        }
        .navigationTitle("")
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

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    private func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.18)) {
            columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
        }
    }

    // MARK: - Toolbar (Nimble layout: sidebar · branch actions · title · diff modes · sync)

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: toggleSidebar) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13, weight: .regular))
            }
            .help("显示/隐藏侧边栏")
        }

        ToolbarItemGroup(placement: .navigation) {
            ToolbarCapsule {
                Button {
                    appModel.showNewBranchSheet = true
                } label: {
                    newBranchGlyph
                }
                .help("新建分支")
                .disabled(model.branch.isDetached)

                branchMenu
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(model.repositoryName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(model.branch.displayName)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .fixedSize()
            .padding(.leading, 10)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            ToolbarCapsule {
                Button {
                    Task { await model.toggleWholeFile() }
                } label: {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(model.showWholeFile ? Color.accentColor : .primary)
                .help(model.showWholeFile ? "显示部分上下文" : "显示完整文件")

                Button {
                    model.toggleDiffLayout()
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(model.diffLayout == .sideBySide ? Color.accentColor : .primary)
                .help(model.diffLayout == .sideBySide ? "统一 Diff" : "并排 Diff")
            }

            ToolbarCapsule {
                Button {
                    Task { await model.fetch() }
                } label: {
                    Image(systemName: "chevron.down.2")
                        .font(.system(size: 12, weight: .medium))
                }
                .help("抓取全部远端（⇧⌘F）")
                .disabled(model.isBusy)

                Button {
                    Task { await model.pull() }
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 12, weight: .medium))
                }
                .help("拉取（⇧⌘L）")
                .disabled(model.isBusy)

                Button {
                    Task { await model.push() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .medium))
                }
                .help("推送（⇧⌘P）")
                .disabled(model.isBusy)
            }
        }
    }

    private var newBranchGlyph: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 12))
            Image(systemName: "plus")
                .font(.system(size: 6, weight: .bold))
                .foregroundStyle(.primary)
                .padding(1.6)
                .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                .offset(x: 4, y: 3)
        }
        .frame(width: 18, height: 16)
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
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 13))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换分支")
    }
}

/// Rounded group used by the trailing toolbar buttons, matching Nimble's capsules.
struct ToolbarCapsule<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 2) {
            content
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .buttonStyle(.borderless)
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
        .background(KnotTheme.Colors.contentBackground)
    }
}
