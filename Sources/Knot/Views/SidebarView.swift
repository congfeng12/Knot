import AppKit
import DesignSystem
import GitKit
import SwiftUI

/// Nimble-style repository sidebar: Worktrees / Branches / Tags / Stashes / Remotes.
///
/// Branches are the only interactive refs: single click selects (highlight only),
/// double click checks out. Remote branches are intentionally never rendered; local
/// branches are grouped into a `/`-separated folder tree (see `BranchTreeView`).
struct SidebarView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel

    /// Sections that start collapsed: Tags, Stashes and Remotes.
    @State private var collapsedSections: Set<String> = ["tags", "stashes", "remotes"]
    /// Branch tree folders the user collapsed (everything starts expanded).
    @State private var collapsedFolders: Set<String> = []

    private var localBranches: [RefInfo] {
        // `kind == .remoteBranch` is deliberately filtered out and never rendered.
        model.snapshot.refs.filter { $0.kind == .branch }
    }

    private var tags: [RefInfo] {
        model.snapshot.refs.filter { $0.kind == .tag }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                worktreesSection
                branchesSection
                if !tags.isEmpty { tagsSection }
                if !model.snapshot.stashes.isEmpty { stashesSection }
                if !model.snapshot.remotes.isEmpty { remotesSection }
            }
            .padding(.top, 2)
            .padding(.bottom, 12)
        }
        .background(KnotTheme.Colors.sidebarBackground)
    }

    // MARK: - Worktrees (read-only)

    private var worktreesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Worktrees", count: 1, sectionID: "worktrees")

            if !collapsedSections.contains("worktrees") {
                worktreeRow
            }
        }
        .padding(.bottom, 2)
    }

    private var worktreeRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(worktreeName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(model.branch.displayName)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .sidebarRowHighlight(depth: 0, height: 36)
        .help("当前工作区（只读）")
    }

    private var worktreeName: String {
        let name = model.repositoryURL.lastPathComponent
        return name.isEmpty ? model.repositoryName : name
    }

    // MARK: - Branches (folder tree)

    private var branchesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Branches", count: localBranches.count, sectionID: "branches") {
                Button {
                    appModel.showNewBranchSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("新建分支")
            }

            if !collapsedSections.contains("branches") {
                if localBranches.isEmpty {
                    emptyHint("暂无本地分支")
                } else {
                    BranchTreeView(model: model, collapsedFolders: $collapsedFolders)
                }
            }
        }
        .padding(.bottom, 2)
    }

    // MARK: - Tags

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Tags", count: tags.count, sectionID: "tags")

            if !collapsedSections.contains("tags") {
                ForEach(tags) { tag in
                    HStack(spacing: 6) {
                        Image(systemName: "tag")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Text(tag.shortName)
                            .font(.system(size: 12.5))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .sidebarRowHighlight(depth: 0, height: 26)
                    .contextMenu {
                        Button("复制标签名") {
                            copyToPasteboard(tag.shortName)
                        }
                    }
                    .help(tag.shortName)
                }
            }
        }
        .padding(.bottom, 2)
    }

    // MARK: - Stashes

    private var stashesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Stashes", count: model.snapshot.stashes.count, sectionID: "stashes")

            if !collapsedSections.contains("stashes") {
                ForEach(model.snapshot.stashes) { stash in
                    HStack(spacing: 6) {
                        Image(systemName: "archivebox")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(stash.message)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Text(stash.reference)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .sidebarRowHighlight(depth: 0, height: 32)
                    .contextMenu {
                        Button("应用并删除（pop）") {
                            Task { await model.applyStash(index: stash.index, pop: true) }
                        }
                        Button("应用（apply）") {
                            Task { await model.applyStash(index: stash.index, pop: false) }
                        }
                        Divider()
                        Button("删除") {
                            Task { await model.dropStash(index: stash.index) }
                        }
                    }
                }
            }
        }
        .padding(.bottom, 2)
    }

    // MARK: - Remotes

    private var remotesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Remotes", count: model.snapshot.remotes.count, sectionID: "remotes")

            if !collapsedSections.contains("remotes") {
                ForEach(model.snapshot.remotes) { remote in
                    HStack(spacing: 6) {
                        Image(systemName: "network")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Text(remote.name)
                            .font(.system(size: 12.5))
                            .lineLimit(1)
                            .layoutPriority(1)
                        Spacer(minLength: 6)
                        Text(remote.fetchURL)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .sidebarRowHighlight(depth: 0, height: 26)
                    .help(remote.fetchURL)
                    .contextMenu {
                        Button("复制远程名称") {
                            copyToPasteboard(remote.name)
                        }
                        Button("复制远程地址") {
                            copyToPasteboard(remote.fetchURL)
                        }
                    }
                }
            }
        }
        .padding(.bottom, 2)
    }

    // MARK: - Section header

    private func sectionHeader(_ title: String, count: Int, sectionID: String) -> some View {
        sectionHeader(title, count: count, sectionID: sectionID) { EmptyView() }
    }

    private func sectionHeader<Trailing: View>(
        _ title: String,
        count: Int,
        sectionID: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        SidebarSectionHeader(
            title: title,
            count: count,
            isCollapsed: collapsedSections.contains(sectionID),
            onToggle: { toggleSection(sectionID) },
            trailing: trailing
        )
    }

    private func toggleSection(_ sectionID: String) {
        if collapsedSections.contains(sectionID) {
            collapsedSections.remove(sectionID)
        } else {
            collapsedSections.insert(sectionID)
        }
    }

    // MARK: - Helpers

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.tertiary)
            .padding(.leading, 22)
            .padding(.vertical, 4)
    }

    private func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}

// MARK: - Section header view

/// Chevron + title + count, with a light trailing action slot.
private struct SidebarSectionHeader<Trailing: View>: View {
    let title: String
    let count: Int
    let isCollapsed: Bool
    let onToggle: () -> Void
    let trailing: Trailing

    init(
        title: String,
        count: Int,
        isCollapsed: Bool,
        onToggle: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.count = count
        self.isCollapsed = isCollapsed
        self.onToggle = onToggle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 4) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, alignment: .leading)
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(count)")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .padding(.top, 12)
        .padding(.bottom, 3)
    }
}

// MARK: - Row chrome

/// Shared row background / indentation used by every sidebar row.
///
/// Highlight is a rounded rect inset 6pt horizontally (and 2pt vertically via the
/// outer padding), matching Nimble's soft gray selection.
struct SidebarRowHighlight: ViewModifier {
    let depth: Int
    let height: CGFloat
    var isSelected: Bool = false
    var isHovered: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(.leading, 6 + CGFloat(depth) * 14)
            .padding(.trailing, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(fillColor)
            )
            .contentShape(Rectangle())
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
    }

    private var fillColor: Color {
        if isSelected {
            return KnotTheme.Colors.rowSelection
        }
        if isHovered {
            return KnotTheme.Colors.listHighlight.opacity(0.75)
        }
        return .clear
    }
}

extension View {
    /// Applies the shared sidebar row chrome (indentation, height, hover/selection highlight).
    func sidebarRowHighlight(
        depth: Int,
        height: CGFloat,
        isSelected: Bool = false,
        isHovered: Bool = false
    ) -> some View {
        modifier(SidebarRowHighlight(depth: depth, height: height, isSelected: isSelected, isHovered: isHovered))
    }
}
