import AppKit
import DesignSystem
import GitKit
import PlatformKit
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
    private final class TrieNode {
        let id: String
        let name: String
        let depth: Int
        var folders: [String: TrieNode] = [:]
        var leaves: [(name: String, ref: RefInfo)] = []

        init(id: String, name: String, depth: Int) {
            self.id = id
            self.name = name
            self.depth = depth
        }
    }

    private static let maximumFolderDepth = 64

    static func build(from refs: [RefInfo]) -> [BranchTreeNode] {
        let root = TrieNode(id: "", name: "", depth: -1)
        for ref in refs where ref.kind == .branch || ref.kind == .remoteBranch {
            let components = ref.shortName
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
            guard !components.isEmpty else { continue }
            let folderCount = min(max(components.count - 1, 0), maximumFolderDepth)
            let leafName: String
            if folderCount == components.count - 1 {
                leafName = components.last ?? ref.shortName
            } else {
                // Avoid unbounded recursion for pathological names with hundreds
                // of `/` components by collapsing the tail into one leaf label.
                leafName = components.dropFirst(folderCount).joined(separator: "/")
            }
            var current = root
            for index in 0..<folderCount {
                let component = components[index]
                let folderID = current.id.isEmpty ? component : "\(current.id)/\(component)"
                if let existing = current.folders[component] {
                    current = existing
                } else {
                    let child = TrieNode(id: folderID, name: component, depth: index)
                    current.folders[component] = child
                    current = child
                }
            }
            current.leaves.append((leafName, ref))
        }
        return materialize(root)
    }

    private static func materialize(_ node: TrieNode) -> [BranchTreeNode] {
        var result: [BranchTreeNode] = []
        result.reserveCapacity(node.folders.count + node.leaves.count)
        for folderName in node.folders.keys.sorted(by: nameOrder) {
            guard let child = node.folders[folderName] else { continue }
            result.append(
                BranchTreeNode(
                    id: child.id,
                    name: child.name,
                    depth: child.depth,
                    branch: nil,
                    children: materialize(child)
                )
            )
        }
        for leaf in node.leaves.sorted(by: { nameOrder($0.ref.shortName, $1.ref.shortName) }) {
            result.append(
                BranchTreeNode(
                    id: "branch:\(leaf.ref.fullName)",
                    name: leaf.name,
                    depth: node.depth + 1,
                    branch: leaf.ref,
                    children: []
                )
            )
        }
        return result
    }

    /// Depth-first flattening that skips the children of collapsed folders.
    /// Uses an explicit stack so a pathological branch name with hundreds of
    /// `/` components cannot overflow the call stack.
    static func flatten(_ nodes: [BranchTreeNode], collapsed: Set<String>) -> [BranchTreeNode] {
        var flattened: [BranchTreeNode] = []
        flattened.reserveCapacity(nodes.count)
        var stack = Array(nodes.reversed())
        while let node = stack.popLast() {
            flattened.append(node)
            if node.isFolder, !collapsed.contains(node.id) {
                stack.append(contentsOf: node.children.reversed())
            }
        }
        return flattened
    }

    /// Ancestor folder identifiers for a branch name (`dev/test` -> `dev`).
    ///
    /// Used when opening a repository: all folders start collapsed except the
    /// path to HEAD, so the checked-out branch is visible immediately.
    static func ancestorFolderIDs(forBranchNamed name: String) -> Set<String> {
        let components = name
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard components.count > 1 else { return [] }

        var result: Set<String> = []
        var path = ""
        for component in components.dropLast() {
            path = path.isEmpty ? component : "\(path)/\(component)"
            result.insert(path)
        }
        return result
    }

    /// Every folder identifier in the tree, used to start with all folders collapsed.
    static func folderIDs(from refs: [RefInfo]) -> Set<String> {
        folderIDs(from: build(from: refs))
    }

    static func folderIDs(from nodes: [BranchTreeNode]) -> Set<String> {
        var result: Set<String> = []
        var stack = nodes
        while let node = stack.popLast() {
            guard node.branch == nil else { continue }
            result.insert(node.id)
            stack.append(contentsOf: node.children)
        }
        return result
    }

    private static func nameOrder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }
}

// MARK: - Tree view

/// Renders local branches grouped into a `/`-separated folder tree.
///
/// Folders start collapsed; `collapsedFolders` stores the collapsed-state overrides.
struct BranchTreeView: View {
    @ObservedObject var model: RepoViewModel
    @Binding var collapsedFolders: Set<String>
    /// Branches to render after the sidebar's search filter.
    let branches: [RefInfo]
    /// A search query reveals the whole matching tree rather than respecting
    /// the user's collapsed-folder overrides.
    let forceExpanded: Bool
    /// Indent for rows below the root `Branches` section.
    let depthOffset: Int
    /// Changes when refs or the sidebar search query change.
    let cacheKey: String
    @StateObject private var memo = BranchTreeMemo()

    /// Building/sorting the tree is memoized; only flattening runs on each
    /// unrelated model publish.
    private var rows: [BranchTreeNode] {
        memo.rows(
            key: cacheKey,
            branches: branches,
            collapsed: collapsedFolders,
            forceExpanded: forceExpanded
        )
    }

    private var orderedBranchNames: [String] {
        rows.compactMap { $0.branch?.shortName }
    }

    var body: some View {
        ForEach(rows) { node in
            if let branch = node.branch {
                SidebarBranchRow(
                    model: model,
                    branch: branch,
                    displayName: node.name,
                    depth: node.depth + depthOffset,
                    orderedBranchNames: orderedBranchNames
                )
            } else {
                SidebarFolderRow(
                    node: node,
                    depth: node.depth + depthOffset,
                    isCollapsed: forceExpanded ? false : collapsedFolders.contains(node.id),
                    onToggle: { if !forceExpanded { toggle(node.id) } }
                )
            }
        }
    }

    private func toggle(_ folderID: String) {
        KnotMotion.withMotion(KnotMotion.quick) {
            if collapsedFolders.contains(folderID) {
                collapsedFolders.remove(folderID)
            } else {
                collapsedFolders.insert(folderID)
            }
        }
    }
}

// MARK: - Folder row

/// A folder of the branch tree: toggles its children, never checks anything out.
struct SidebarFolderRow: View {
    let node: BranchTreeNode
    let depth: Int
    let isCollapsed: Bool
    let onToggle: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                ZStack {
                    FolderGlyph(color: Color(nsColor: .secondaryLabelColor))
                        .opacity(isCollapsed ? 1 : 0)
                        .scaleEffect(isCollapsed ? 1 : 0.82)
                    OpenFolderGlyph(color: KnotTheme.Colors.nimbleModified)
                        .opacity(isCollapsed ? 0 : 1)
                        .scaleEffect(isCollapsed ? 0.82 : 1)
                }
                .frame(width: 16, height: 16)
                .knotAnimation(KnotMotion.quick, value: isCollapsed)

                Text(node.name)
                    .font(KnotTheme.Fonts.calloutLarge)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if hovered {
                    Image(systemName: "chevron.right")
                        .font(KnotTheme.Fonts.microSemibold)
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        .transition(.opacity)
                        .knotAnimation(KnotMotion.quick, value: isCollapsed)
                }
            }
            .sidebarRowHighlight(depth: depth, height: 32, isHovered: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarFolderButtonStyle())
        .onHover { hovered = $0 }
        .knotHoverAnimation(hovered)
        .help(Text(L10n.tFormat(isCollapsed ? "展开 %@" : "收起 %@", node.name)))
        .accessibilityLabel(Text(L10n.tFormat("文件夹 %@", node.name)))
        .accessibilityValue(Text(L10n.t(isCollapsed ? "已收起" : "已展开")))
    }
}

/// Press/hover feedback matching the toolbar button groups: a subtle scale
/// and opacity change on click, with the row's hover wash handled above.
private struct SidebarFolderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.90 : 1)
            .knotPressAnimation(configuration.isPressed)
    }
}

/// Renders the same grouped actions inside the row's trailing ellipsis menu,
/// keeping its order, icons and group dividers consistent with right-click.
private struct BranchMenuContent: View {
    let groups: [KnotContextMenuGroup]

    var body: some View {
        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
            if index > 0 {
                Divider()
            }
            ForEach(group.items) { item in
                item.menuRow
            }
        }
    }
}

// MARK: - Branch row

/// A branch leaf: local branches participate in selection/checkout, while
/// remote branches are read-only search results that can be checked out as a
/// local tracking branch.
struct SidebarBranchRow: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    let branch: RefInfo
    /// Leaf name inside the folder tree (the full branch name is used for actions).
    let displayName: String
    let depth: Int
    /// 当前可见分支在树中的顺序，用于 Shift 连选区间。
    var orderedBranchNames: [String] = []

    @State private var hovered = false
    @State private var showCheckoutConfirmation = false
    @State private var remoteSelected = false

    private var isCurrent: Bool { branch.isHead }
    private var isRemote: Bool { branch.kind == .remoteBranch }
    private var isSelected: Bool { model.selectedBranchNames.contains(branch.shortName) }
    private var isBatchSelectable: Bool { !isRemote && model.isBranchBatchSelectionActive }
    private var isBatchSelected: Bool { model.batchSelectedBranchNames.contains(branch.shortName) }
    private var isRowSelected: Bool {
        if isRemote { return remoteSelected }
        if isBatchSelectable { return isBatchSelected }
        return isSelected
    }
    private var remoteLocalName: String? { model.localBranchName(forRemoteBranch: branch) }
    private var remoteLocalExists: Bool {
        guard let remoteLocalName else { return false }
        return model.localBranchExists(named: remoteLocalName)
    }
    private var contextBranchNames: [String] {
        if model.isBranchBatchSelectionActive {
            if isBatchSelected, model.batchSelectedBranchNames.count > 1 {
                return model.batchSelectedBranchNames.sorted()
            }
            return [branch.shortName]
        }
        return model.branchContextSelection(for: branch.shortName)
    }

    private var isProtectedForDeletion: Bool {
        model.isProtectedBranchName(branch.shortName)
    }

    /// Remote branches that can be removed for this local branch. Main branches
    /// are filtered out here; the model also rejects them as a second guard.
    private var remoteDeletionTargets: [RepoViewModel.RemoteBranchTarget] {
        model.remoteDeletionTargets(forLocalBranch: branch.shortName)
            .filter { !BranchProtection.isProtectedRemoteBranch($0.branchName) }
    }

    private var hasTrackingDivergence: Bool {
        branch.ahead > 0 || branch.behind > 0
    }

    /// Every row uses the same branch glyph; the checked-out branch simply
    /// turns it green and draws it a touch heavier. Selected rows are
    /// communicated by the dark row highlight alone.
    private var branchRowIcon: some View {
        BranchGlyph(
            color: isCurrent
                ? KnotTheme.Colors.nimblePositive
                : Color(nsColor: .secondaryLabelColor),
            weight: isCurrent ? 2.15 : 1.75
        )
        .frame(width: 14, height: 14)
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    /// Compact “↑2 / ↓3” badges. ↑ means local commits not pushed; ↓ means
    /// commits on the upstream branch that have not been pulled. Green and
    /// orange mirror the action each badge is asking for: push vs pull.
    private var trackingBadges: some View {
        HStack(spacing: 3) {
            if branch.ahead > 0 {
                trackingBadge(
                    "↑\(branch.ahead)",
                    color: KnotTheme.Colors.nimblePositive
                )
            }
            if branch.behind > 0 {
                trackingBadge(
                    "↓\(branch.behind)",
                    color: KnotTheme.Colors.nimbleGroupOrange
                )
            }
        }
    }

    private func trackingBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(KnotTheme.Fonts.microSemibold)
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .frame(height: 16)
            .background(color.opacity(0.10), in: Capsule())
    }

    /// 已由其他工作树占用的分支显示为可点击的工作树徽标；点击直接打开对应工作树。
    /// 使用带文字的胶囊并以工作树专用图标区分项目组图标。
    private func worktreeBadge(for worktree: GitWorktree) -> some View {
        Button {
            Task { await appModel.openWorktree(path: worktree.path) }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: WorktreeProjectGrouping.systemImage)
                    .font(.system(size: 8.5, weight: .semibold))
                Text(L10n.t("工作树"))
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(KnotTheme.Colors.nimbleModified)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(
                KnotTheme.Colors.nimbleModified.opacity(0.10),
                in: Capsule()
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help([
            L10n.tFormat("已在工作树 %@ 中检出", worktree.path),
            L10n.t("打开所在工作树")
        ].joined(separator: "\n"))
    }

    private var checkoutAlertTitle: String {
        if isRemote {
            return L10n.t(remoteLocalExists ? "切换到本地分支？" : "检出远端分支？")
        }
        return L10n.t("切换到该分支？")
    }

    private var checkoutAlertMessage: String {
        if isRemote {
            guard let remoteLocalName else {
                return L10n.tFormat("将基于远端分支“%@”创建并切换到本地分支。", branch.shortName)
            }
            if remoteLocalExists {
                return L10n.tFormat("将切换到已存在的本地分支“%@”。", remoteLocalName)
            }
            return L10n.tFormat(
                "将基于远端分支“%@”创建并切换到本地分支“%@”。",
                branch.shortName,
                remoteLocalName
            )
        }
        return L10n.tFormat("“%@”尚未在当前工作区检出，是否在本地切换到该分支？", branch.shortName)
    }

    private var checkoutActionTitle: String {
        if isRemote {
            return L10n.t(remoteLocalExists ? "切换" : "创建并切换")
        }
        return L10n.t("切换")
    }

    private var remoteBadge: some View {
        Text(L10n.t("远端"))
            .font(KnotTheme.Fonts.microMedium)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .frame(height: 16)
            .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
    }

    /// 仅本地存在、远端没有对应分支时显示「本地」徽标。
    private var localOnlyBadge: some View {
        Text(L10n.t("本地"))
            .font(KnotTheme.Fonts.microMedium)
            .foregroundStyle(KnotTheme.Colors.nimbleModified)
            .padding(.horizontal, 4)
            .frame(height: 16)
            .background(KnotTheme.Colors.nimbleModified.opacity(0.10), in: Capsule())
    }

    private var isLocalOnly: Bool {
        !isRemote && model.isLocalOnlyBranch(named: branch.shortName)
    }

    @ViewBuilder
    private var localOnlyBadgeIfNeeded: some View {
        if isLocalOnly {
            localOnlyBadge
        }
    }

    private var occupiedWorktree: GitWorktree? {
        guard !isRemote, !isCurrent else { return nil }
        return model.worktree(forBranch: branch.shortName)
    }

    private var rowHelp: String {
        var lines = [isRemote ? L10n.tFormat("远端分支 %@", branch.shortName) : branch.shortName]
        if branch.ahead > 0 {
            lines.append(L10n.tFormat("本地领先远端 %d 个提交", branch.ahead))
        }
        if branch.behind > 0 {
            lines.append(L10n.tFormat("远端领先本地 %d 个提交", branch.behind))
        }
        if isLocalOnly {
            lines.append(L10n.t("仅本地分支，远端尚无同名分支"))
        }
        if let occupiedWorktree {
            lines.append(L10n.tFormat("已在工作树中检出：%@", occupiedWorktree.path))
        }
        return lines.joined(separator: "\n")
    }

    private var pushActionTitle: String {
        contextBranchNames.count > 1
            ? L10n.tFormat("Push %d branches", contextBranchNames.count)
            : L10n.t("Push")
    }

    var body: some View {
        HStack(spacing: 4) {
            if isBatchSelectable {
                SelectionCheckbox(isOn: isBatchSelected, size: 15)
            }
            branchRowIcon
            Text(displayName)
                .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if isRemote {
                remoteBadge
            } else if let occupiedWorktree {
                localOnlyBadgeIfNeeded
                worktreeBadge(for: occupiedWorktree)
            } else if hasTrackingDivergence {
                localOnlyBadgeIfNeeded
                trackingBadges
            } else if isLocalOnly {
                localOnlyBadge
            }
            if hovered {
                branchMenuButton
            }
        }
        .sidebarRowHighlight(depth: depth, height: 32, isSelected: isRowSelected, isHovered: hovered)
        .onHover { hovered = $0 }
        .knotHoverAnimation(hovered)
        .onTapGesture(count: 2) {
            guard !model.isBranchBatchSelectionActive,
                  !isCurrent,
                  !NSEvent.modifierFlags.contains(.command) else { return }
            if let occupiedWorktree = model.worktree(forBranch: branch.shortName) {
                Task { await appModel.openWorktree(path: occupiedWorktree.path) }
                return
            }
            showCheckoutConfirmation = true
        }
        .alert(Text(checkoutAlertTitle), isPresented: $showCheckoutConfirmation) {
            Button(checkoutActionTitle) {
                Task {
                    if isRemote {
                        await model.checkout(remoteBranch: branch)
                    } else {
                        await model.checkout(branch: branch.shortName)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(checkoutAlertMessage)
        }
        .onTapGesture {
            if isRemote {
                remoteSelected.toggle()
                return
            }
            let modifiers = NSEvent.modifierFlags
            let shifts = modifiers.contains(.shift)
            if model.isBranchBatchSelectionActive {
                model.toggleBranchBatchSelection(
                    branch.shortName,
                    extendingRange: shifts,
                    orderedNames: orderedBranchNames
                )
                return
            }
            if shifts {
                model.selectBranch(
                    branch.shortName,
                    extendingRange: true,
                    orderedNames: orderedBranchNames
                )
            } else if modifiers.contains(.command) {
                model.toggleBranchSelection(branch.shortName)
            } else {
                model.selectBranch(branch.shortName)
            }
        }
        .knotContextMenu(branchMenuGroups)
        .help(rowHelp)
    }

    // MARK: Row trailing menu

    private var branchMenuButton: some View {
        Menu {
            BranchMenuContent(groups: branchMenuGroups)
        } label: {
            Image(systemName: "ellipsis")
                .font(KnotTheme.Fonts.bodySemibold)
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("分支操作")
    }

    private var branchMenuGroups: [KnotContextMenuGroup] {
        if isRemote {
            let checkoutTitle = remoteLocalExists ? L10n.t("切换到本地分支") : L10n.t("检出为本地分支")
            return [
                KnotContextMenuGroup([
                    KnotContextMenuItem(checkoutTitle, systemImage: "arrow.triangle.branch") {
                        showCheckoutConfirmation = true
                    }
                ]),
                KnotContextMenuGroup([
                    KnotContextMenuItem(
                        L10n.t("合并代码评审"),
                        systemImage: "arrow.triangle.merge",
                        isEnabled: model.currentLocalBranchName != nil
                    ) {
                        model.requestMergeReview(target: branch)
                    }
                ]),
                KnotContextMenuGroup([
                    KnotContextMenuItem(L10n.t("复制远端分支名"), systemImage: "doc.on.doc") {
                        Self.copyToPasteboard(branch.shortName)
                        model.notifyCopied(branch.shortName)
                    }
                ]),
            ]
        }
        return localBranchMenuGroups
    }

    private var localBranchMenuGroups: [KnotContextMenuGroup] {
        var viewItems = [
            KnotContextMenuItem(L10n.t("分支详情"), systemImage: "info.circle") {
                Task { model.loadBranchDetail(branch: branch.shortName) }
            }
        ]
        if !isCurrent {
            if let occupiedWorktree = model.worktree(forBranch: branch.shortName) {
                viewItems.append(
                    KnotContextMenuItem(
                        L10n.t("打开所在工作树"),
                        systemImage: WorktreeProjectGrouping.systemImage
                    ) {
                        Task { await appModel.openWorktree(path: occupiedWorktree.path) }
                    }
                )
            } else {
                viewItems.append(
                    KnotContextMenuItem(L10n.t("切换到此分支"), systemImage: "arrow.left.arrow.right") {
                        Task { await model.checkout(branch: branch.shortName) }
                    }
                )
                viewItems.append(
                    KnotContextMenuItem(
                        L10n.t("在新的工作树中检出…"),
                        systemImage: WorktreeProjectGrouping.systemImage
                    ) {
                        appModel.presentWorktreeCreateSheet(presetBranch: branch.shortName)
                    }
                )
            }
        }

        var syncItems: [KnotContextMenuItem] = []
        if isCurrent {
            syncItems.append(
                KnotContextMenuItem(L10n.t("合并代码评审"), systemImage: "arrow.triangle.merge") {
                    model.requestMergeReview()
                }
            )
        }
        if contextBranchNames.count == 1 {
            let canRunRelease = !(model.isBusy || !model.operation.isIdle)
            syncItems.append(
                KnotContextMenuItem(
                    L10n.t("发布"),
                    systemImage: "shippingbox",
                    isEnabled: canRunRelease,
                    submenu: [
                        KnotContextMenuItem(
                            L10n.t("发布到测试环境…"),
                            systemImage: "hammer",
                            isEnabled: canRunRelease
                        ) {
                            appModel.startTestEnvironmentRelease(
                                from: model,
                                sourceBranch: branch.shortName
                            )
                        },
                        KnotContextMenuItem(
                            L10n.t("合并到发布分支…"),
                            systemImage: "arrow.triangle.branch",
                            isEnabled: canRunRelease
                        ) {
                            model.requestReleaseBranchMerge(sourceBranch: branch.shortName)
                        },
                        KnotContextMenuItem(
                            L10n.t("一键创建发布…"),
                            systemImage: "shippingbox",
                            isEnabled: canRunRelease
                        ) {
                            model.requestCreateRelease(sourceBranch: branch.shortName)
                        },
                    ]
                )
            )
        }
        if contextBranchNames.count > 1 {
            syncItems.append(
                KnotContextMenuItem(
                    L10n.tFormat("更新主分支并合并到 %d 个分支", contextBranchNames.count),
                    systemImage: "arrow.triangle.branch",
                    isEnabled: !(model.isBusy || !model.operation.isIdle)
                ) {
                    model.requestMainBranchSyncMerge(branches: contextBranchNames)
                }
            )
        } else if isCurrent,
                  let mainName = model.primaryMainBranchName,
                  mainName.caseInsensitiveCompare(branch.shortName) != .orderedSame,
                  model.operation.isIdle {
            syncItems.append(
                KnotContextMenuItem(
                    L10n.t("更新主分支并合并到当前分支"),
                    systemImage: "arrow.triangle.branch",
                    isEnabled: !model.isBusy
                ) {
                    model.requestMainBranchSyncMerge()
                }
            )
        }
        if contextBranchNames.count > 1 {
            syncItems.append(
                KnotContextMenuItem(
                    L10n.tFormat("Pull %d branches", contextBranchNames.count),
                    systemImage: "arrow.down.to.line"
                ) {
                    model.startPull(branches: contextBranchNames)
                }
            )
        } else {
            syncItems.append(
                KnotContextMenuItem(L10n.t("Pull"), systemImage: "arrow.down.to.line") {
                    model.startPull(branch: branch.shortName)
                }
            )
        }
        syncItems.append(
            KnotContextMenuItem(pushActionTitle, systemImage: "arrow.up.to.line") {
                model.startPush(branches: contextBranchNames)
            }
        )

        var deleteItems: [KnotContextMenuItem] = []
        if contextBranchNames.count == 1 {
            for target in remoteDeletionTargets {
                deleteItems.append(
                    KnotContextMenuItem(
                        L10n.tFormat("删除远端分支 %@", target.displayName),
                        systemImage: "trash",
                        role: .destructive
                    ) {
                        model.requestDeleteRemoteBranch(
                            forLocalBranch: branch.shortName,
                            target: target
                        )
                    }
                )
            }
        }
        if contextBranchNames.count > 1 {
            deleteItems.append(
                KnotContextMenuItem(
                    L10n.tFormat("删除 %d 个分支", contextBranchNames.count),
                    systemImage: "trash",
                    role: .destructive,
                    isEnabled: !(model.isBusy || contextBranchNames.allSatisfy { model.isProtectedBranchName($0) })
                ) {
                    model.requestDeleteBranches(names: contextBranchNames)
                }
            )
        } else {
            deleteItems.append(
                KnotContextMenuItem(
                    L10n.t("删除分支"),
                    systemImage: "trash",
                    role: .destructive,
                    isEnabled: !isProtectedForDeletion
                ) {
                    model.requestDeleteBranch(name: branch.shortName)
                }
            )
        }

        return [
            KnotContextMenuGroup(viewItems),
            KnotContextMenuGroup(syncItems),
            KnotContextMenuGroup([
                KnotContextMenuItem(L10n.t("复制分支名"), systemImage: "doc.on.doc") {
                    Self.copyToPasteboard(branch.shortName)
                    model.notifyCopied(branch.shortName)
                }
            ]),
            KnotContextMenuGroup(deleteItems),
        ]
    }

    private static func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}
