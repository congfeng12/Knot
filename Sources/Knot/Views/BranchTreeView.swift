import AppKit
import DesignSystem
import GitKit
import SwiftUI

// MARK: - Tree model

/// A single rendered row of the sidebar branch tree.
///
/// Folders and branches share one flattened list so the whole tree can be
/// rendered with a single `ForEach` inside a `LazyVStack`.
struct BranchTreeNode: Identifiable {
    /// Folder path (e.g. `feature` or `ai/notes`) or `branch:<fullName>` for leaves.
    let id: String
    /// Display name: the folder component, or the branch's leaf component.
    let name: String
    /// Indentation depth, 0 for top level.
    let depth: Int
    /// Non-nil for branch leaves; folders keep the refs of their descendants.
    let branch: RefInfo?
    /// Child nodes, empty for branch leaves.
    let children: [BranchTreeNode]

    var isFolder: Bool { branch == nil }
}

/// Builds the `/`-separated folder tree used by the sidebar and flattens it for rendering.
///
/// Example: `feature/offline-search` and `feature/inline-diff` become a `feature`
/// folder with two branch leaves; `ai/notes/summaries` nests two folder levels.
enum BranchTreeBuilder {
    private struct Pending {
        let components: [String]
        let ref: RefInfo
    }

    /// Builds the folder tree from local branches only (`kind == .branch`).
    static func build(from refs: [RefInfo]) -> [BranchTreeNode] {
        let pending = refs
            .filter { $0.kind == .branch }
            .map { ref in
                Pending(
                    components: ref.shortName
                        .split(separator: "/", omittingEmptySubsequences: true)
                        .map(String.init),
                    ref: ref
                )
            }
        return nodes(from: pending, parentID: nil, depth: 0)
    }

    /// Depth-first flattening that skips the children of collapsed folders.
    static func flatten(_ nodes: [BranchTreeNode], collapsed: Set<String>) -> [BranchTreeNode] {
        var flattened: [BranchTreeNode] = []
        flattened.reserveCapacity(nodes.count)
        for node in nodes {
            flattened.append(node)
            if node.isFolder, !collapsed.contains(node.id) {
                flattened.append(contentsOf: flatten(node.children, collapsed: collapsed))
            }
        }
        return flattened
    }

    private static func nodes(from pending: [Pending], parentID: String?, depth: Int) -> [BranchTreeNode] {
        var leaves: [Pending] = []
        var folderChildren: [String: [Pending]] = [:]

        for item in pending {
            if item.components.count <= 1 {
                leaves.append(item)
            } else {
                let folderName = item.components[0]
                folderChildren[folderName, default: []].append(
                    Pending(components: Array(item.components.dropFirst()), ref: item.ref)
                )
            }
        }

        var result: [BranchTreeNode] = folderChildren.keys
            .sorted(by: nameOrder)
            .map { folderName in
                let folderID = parentID.map { "\($0)/\(folderName)" } ?? folderName
                return BranchTreeNode(
                    id: folderID,
                    name: folderName,
                    depth: depth,
                    branch: nil,
                    children: nodes(from: folderChildren[folderName] ?? [], parentID: folderID, depth: depth + 1)
                )
            }

        result += leaves
            .sorted { nameOrder($0.ref.shortName, $1.ref.shortName) }
            .map { item in
                BranchTreeNode(
                    id: "branch:\(item.ref.fullName)",
                    name: item.components.first ?? item.ref.shortName,
                    depth: depth,
                    branch: item.ref,
                    children: []
                )
            }

        return result
    }

    /// Every folder identifier in the tree, used to start with all folders collapsed.
    static func folderIDs(from refs: [RefInfo]) -> Set<String> {
        func collect(_ nodes: [BranchTreeNode]) -> Set<String> {
            var result: Set<String> = []
            for node in nodes where node.branch == nil {
                result.insert(node.id)
                result.formUnion(collect(node.children))
            }
            return result
        }
        return collect(build(from: refs))
    }

    private static func nameOrder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }
}

// MARK: - Tree view

/// Renders local branches grouped into a `/`-separated folder tree.
///
/// Folders start expanded; `collapsedFolders` stores the expanded-state overrides.
struct BranchTreeView: View {
    @ObservedObject var model: RepoViewModel
    @Binding var collapsedFolders: Set<String>

    private var rows: [BranchTreeNode] {
        let tree = BranchTreeBuilder.build(from: model.snapshot.refs)
        return BranchTreeBuilder.flatten(tree, collapsed: collapsedFolders)
    }

    var body: some View {
        ForEach(rows) { node in
            if let branch = node.branch {
                SidebarBranchRow(
                    model: model,
                    branch: branch,
                    displayName: node.name,
                    depth: node.depth
                )
            } else {
                SidebarFolderRow(
                    node: node,
                    isCollapsed: collapsedFolders.contains(node.id),
                    onToggle: { toggle(node.id) }
                )
            }
        }
    }

    private func toggle(_ folderID: String) {
        if collapsedFolders.contains(folderID) {
            collapsedFolders.remove(folderID)
        } else {
            collapsedFolders.insert(folderID)
        }
    }
}

// MARK: - Folder row

/// A folder of the branch tree: toggles its children, never checks anything out.
struct SidebarFolderRow: View {
    let node: BranchTreeNode
    let isCollapsed: Bool
    let onToggle: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 10, alignment: .leading)
            Image(systemName: "folder")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(node.name)
                .font(.system(size: 12.5))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .sidebarRowHighlight(depth: node.depth, height: 32, isHovered: hovered)
        .onHover { hovered = $0 }
        .onTapGesture(perform: onToggle)
        .help(isCollapsed ? "展开 \(node.name)" : "收起 \(node.name)")
        .accessibilityLabel("文件夹 \(node.name)")
    }
}

// MARK: - Branch row

/// A local branch leaf: single click selects, double click checks out.
struct SidebarBranchRow: View {
    @ObservedObject var model: RepoViewModel
    let branch: RefInfo
    /// Leaf name inside the folder tree (the full branch name is used for actions).
    let displayName: String
    let depth: Int

    @State private var hovered = false

    private var isCurrent: Bool { branch.isHead }
    private var isSelected: Bool { model.selectedBranchName == branch.shortName }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isCurrent ? "seal" : "arrow.triangle.branch")
                .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(Color.secondary)
                .frame(width: 14)
            Text(displayName)
                .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if hovered {
                branchMenuButton
            }
        }
        .sidebarRowHighlight(depth: depth, height: 32, isSelected: isSelected, isHovered: hovered)
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) {
            Task { await model.checkout(branch: branch.shortName) }
        }
        .onTapGesture {
            model.selectBranch(branch.shortName)
        }
        .contextMenu { branchActions }
        .help(branch.shortName)
    }

    // MARK: Row trailing menu

    private var branchMenuButton: some View {
        Menu {
            branchActions
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("分支操作")
    }

    @ViewBuilder
    private var branchActions: some View {
        if !isCurrent {
            Button("切换到此分支") {
                Task { await model.checkout(branch: branch.shortName) }
            }
            Divider()
        }
        Button("复制分支名") {
            Self.copyToPasteboard(branch.shortName)
        }
        Divider()
        Button("删除分支") {
            Task { await model.deleteBranch(name: branch.shortName, force: false) }
        }
        .disabled(isCurrent)
        Button("强制删除", role: .destructive) {
            Task { await model.deleteBranch(name: branch.shortName, force: true) }
        }
        .disabled(isCurrent)
    }

    private static func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}
