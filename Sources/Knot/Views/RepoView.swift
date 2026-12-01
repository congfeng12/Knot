import AppKit
import DesignSystem
import SwiftUI

/// Main repository window, mirroring Nimble's structure:
/// sidebar (240) + one main area that switches between History and Changes.
struct RepoView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 280)
        } detail: {
            MainAreaView(model: model)
                .navigationTitle("")
                .toolbar { toolbarContent }
                .overlay(alignment: .top) {
                    if model.showCommandPalette {
                        CommandPaletteView(model: model)
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .knotToggleSidebar)) { _ in
                    toggleSidebar()
                }
                .alert("出错了", isPresented: errorBinding) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(model.errorMessage ?? "")
                }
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

    // MARK: - Toolbar (Nimble order: sidebar · title · mode · branch · merge · sync)

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if columnVisibility == .detailOnly {
            ToolbarItem(placement: .navigation) {
                Button(action: toggleSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13))
                }
                .help("Show Sidebar")
            }
        }

        ToolbarItemGroup(placement: .navigation) {
            VStack(alignment: .leading, spacing: 0) {
                Text(model.repositoryName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.branch.displayName, forType: .string)
                } label: {
                    Text(model.branch.displayName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Copy branch name")
            }
            .fixedSize()
            .padding(.leading, 6)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            HStack(spacing: 8) {
                ViewModeControl(model: model)

                ToolbarGroupCapsule {
                    ToolbarGlyphButton(help: "Branch", width: 36) {
                        appModel.showNewBranchSheet = true
                    } label: {
                        BranchPlusGlyph()
                    }
                    ToolbarGlyphButton(help: "Merge", width: 39) {} label: {
                        BranchArrowGlyph()
                    }
                    .disabled(true)
                }

                ToolbarGroupCapsule {
                    ToolbarIconButton(systemName: "chevron.down.2", help: "Fetch (⇧⌘F)", width: 38) {
                        Task { await model.fetch() }
                    }
                    .disabled(model.isBusy)

                    ToolbarIconButton(systemName: "arrow.down", help: "Pull (⇧⌘L)", width: 37) {
                        Task { await model.pull() }
                    }
                    .disabled(model.isBusy)

                    ToolbarIconButton(systemName: "arrow.up", help: "Push (⇧⌘P)", width: 43) {
                        Task { await model.push() }
                    }
                    .disabled(model.isBusy)
                }
            }
        }
    }
}

// MARK: - Main area

private struct MainAreaView: View {
    @ObservedObject var model: RepoViewModel
    @AppStorage("settings.hideCommitBox") private var hideCommitBox = false

    var body: some View {
        switch model.section {
        case .history:
            HistoryView(model: model)
                .background(Color.white)
        case .changes:
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ChangesListView(model: model)
                        .frame(width: 350)
                    Rectangle()
                        .fill(Color.black.opacity(0.08))
                        .frame(width: 1)
                    DiffDetailView(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(red: 0.98, green: 0.98, blue: 0.98))
                }
                .frame(maxHeight: .infinity)
                if !hideCommitBox {
                    Rectangle()
                        .fill(Color.black.opacity(0.08))
                        .frame(height: 1)
                    CommitBar(model: model)
                }
            }
        }
    }
}

// MARK: - Toolbar pieces

/// Two-segment control matching Nimble's View switcher: Changes (with count) and History.
private struct ViewModeControl: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        HStack(spacing: 0) {
            segment(isSelected: model.section == .changes) {
                model.section = .changes
            } label: {
                Text("\(model.snapshot.status.entries.count)")
                    .font(.system(size: 11, weight: .semibold))
            }
            segment(isSelected: model.section == .history) {
                model.section = .history
            } label: {
                HistoryGraphGlyph(color: model.section == .history ? .primary : .secondary)
            }
        }
        .padding(2)
        .background(Color.black.opacity(0.045), in: Capsule())
    }

    private func segment<Label: View>(
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .frame(width: 41, height: 32)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? Color.black.opacity(0.09) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
    }
}

private struct ToolbarGlyphButton<Label: View>: View {
    let help: String
    var width: CGFloat = 34
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: width, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct ToolbarIconButton: View {
    let systemName: String
    let help: String
    var width: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .regular))
                .frame(width: width, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
