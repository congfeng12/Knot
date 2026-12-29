import AppKit
import DesignSystem
import PlatformKit
import SwiftUI
import UniformTypeIdentifiers

/// Vertical project strip shown to the left of the branch/tag sidebar.
///
/// Knot uses one main window with an in-app tab list rather than AppKit window
/// tabs: every project keeps its own `RepoViewModel` (and therefore its own
/// selection, scroll position and pending sheet state), while the active tab
/// owns the file watcher and periodic refresh.
struct WorkspaceTabBar: View {
    @EnvironmentObject private var appModel: AppModel
    // `L10n.t` is a plain String lookup, so observe the stored language to
    // rebuild the tab titles when it changes. (No `.id` reset: that would
    // discard toolbar identity and accessibility labels.)
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @AppStorage(WorktreeProjectGrouping.settingKey) private var groupWorktreesByRepository =
        WorktreeProjectGrouping.defaultEnabled
    @AppStorage(ProjectColumnSortOrder.settingKey) private var projectColumnSortOrderRaw =
        ProjectColumnSortOrder.openOrder.rawValue
    @State private var hoveredTabID: UUID?
    @State private var hoveredGroupID: UUID?
    @State private var hoveredWorktreeGroupKey: String?
    @State private var isHomeHovered = false
    @State private var pendingGroupDeletion: ProjectGroup?
    @State private var groupSyncRequest: GroupMainBranchSyncRequest?
    @State private var draggingTabID: UUID?
    @State private var dropTarget: TabDropTarget?
    @State private var languageRevision = 0

    private struct TabDropTarget: Equatable {
        let tabID: UUID
        let insertAfter: Bool
    }

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    private enum ProjectColumnRow: Identifiable {
        case home
        case groupHeader(UUID, ProjectGroup)
        case groupedTab(UUID, AppModel.RepoTab)
        case ungroupedHeader
        case worktreeGroupHeader(String, [AppModel.RepoTab])
        case worktreeGroupedTab(String, AppModel.RepoTab)
        case ungroupedTab(AppModel.RepoTab)

        var id: String {
            switch self {
            case .home:
                return "home"
            case .groupHeader(let groupID, _):
                return "group-\(groupID.uuidString)"
            case .groupedTab(let groupID, let tab):
                return "group-\(groupID.uuidString)-tab-\(tab.id.uuidString)"
            case .ungroupedHeader:
                return "ungrouped-header"
            case .worktreeGroupHeader(let key, _):
                return "worktree-group-\(key)"
            case .worktreeGroupedTab(let key, let tab):
                return "worktree-group-\(key)-tab-\(tab.id.uuidString)"
            case .ungroupedTab(let tab):
                return "ungrouped-tab-\(tab.id.uuidString)"
            }
        }
    }

    private var projectSortOrder: ProjectColumnSortOrder {
        ProjectColumnSortOrder(rawValue: projectColumnSortOrderRaw) ?? .openOrder
    }

    private var allowsTabReordering: Bool {
        projectSortOrder == .openOrder
    }

    /// Project tabs in display order. Open order is the persisted manual tab
    /// order; recent-file-change order sorts descending by the latest file
    /// modification timestamp observed for each repository.
    private var displayedTabs: [AppModel.RepoTab] {
        guard projectSortOrder == .recentFileChange else { return appModel.tabs }
        let entries = appModel.tabs.map { tab in
            ProjectColumnSortOrder.Entry(
                id: tab.id,
                lastFileChange: appModel.lastFileChangeDate(for: tab.url)
                    ?? tab.model.snapshot.commits.first?.authorDate
            )
        }
        let orderedIDs = ProjectColumnSortOrder.ordered(entries, order: projectSortOrder)
        let tabsByID = Dictionary(uniqueKeysWithValues: appModel.tabs.map { ($0.id, $0) })
        return orderedIDs.compactMap { tabsByID[$0] }
    }

    private var projectColumnRows: [ProjectColumnRow] {
        var rows: [ProjectColumnRow] = [.home]
        for group in appModel.projectGroups {
            rows.append(.groupHeader(group.id, group))
            if !appModel.isProjectGroupCollapsed(group.id) {
                for tab in displayedTabs where appModel.projectGroupID(for: tab.url) == group.id {
                    rows.append(.groupedTab(group.id, tab))
                }
            }
        }
        let ungrouped = displayedTabs.filter { appModel.projectGroupID(for: $0.url) == nil }
        if !appModel.projectGroups.isEmpty, !ungrouped.isEmpty {
            rows.append(.ungroupedHeader)
        }
        let tabsByID = Dictionary(uniqueKeysWithValues: ungrouped.map { ($0.id, $0) })
        let descriptors = ungrouped.map { tab in
            WorktreeProjectGrouping.Tab(
                id: tab.id,
                commonGitDirectoryPath: tab.model.commonGitDirectoryURL.path,
                isLinkedWorktree: tab.model.isLinkedWorktree
            )
        }
        let entries = WorktreeProjectGrouping.ungroupedEntries(
            descriptors,
            enabled: groupWorktreesByRepository
        )
        for entry in entries {
            switch entry {
            case .tab(let id):
                if let tab = tabsByID[id] {
                    rows.append(.ungroupedTab(tab))
                }
            case .group(let key, let memberIDs):
                let tabs = memberIDs.compactMap { tabsByID[$0] }
                guard !tabs.isEmpty else { continue }
                rows.append(.worktreeGroupHeader(key, tabs))
                if !appModel.isWorktreeGroupCollapsed(key) {
                    for tab in tabs {
                        rows.append(.worktreeGroupedTab(key, tab))
                    }
                }
            }
        }
        return rows
    }

    private func worktreeGroupTitle(key: String, tabs: [AppModel.RepoTab]) -> String {
        if let main = tabs.first(where: { !$0.model.isLinkedWorktree }) {
            return appModel.projectDisplayNames(
                for: main.url,
                folderName: main.title,
                serviceName: main.serviceName
            ).primary
        }
        let derived = WorktreeProjectGrouping.repositoryName(fromCommonGitDirectoryPath: key)
        return derived.isEmpty ? L10n.t("工作树") : derived
    }

    @ViewBuilder
    private func projectColumnRow(_ row: ProjectColumnRow) -> some View {
        switch row {
        case .home:
            homeRow
        case .groupHeader(_, let group):
            groupHeaderRow(group)
        case .groupedTab(_, let tab):
            tabRow(tab, isGrouped: true)
        case .ungroupedHeader:
            ungroupedSectionHeader
        case .worktreeGroupHeader(let key, let tabs):
            worktreeGroupHeaderRow(key: key, tabs: tabs)
        case .worktreeGroupedTab(let key, let tab):
            tabRow(
                tab,
                isGrouped: true,
                groupTitle: worktreeGroupTitle(key: key, tabs: appModel.tabs)
            )
        case .ungroupedTab(let tab):
            tabRow(tab, isGrouped: false)
        }
    }

    var body: some View {
        let _ = languageRevision
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(projectColumnRows) { row in
                        projectColumnRow(row)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.never)

            Spacer(minLength: 0)

            VStack(spacing: 2) {
                ProjectColumnFooterButton(
                    title: L10n.t("新建标签页"),
                    systemImage: "plus",
                    help: L10n.t("新建标签页")
                ) {
                    appModel.chooseRepositoryForNewTab()
                }
                ProjectColumnFooterButton(
                    title: L10n.t("克隆仓库"),
                    systemImage: "square.and.arrow.down",
                    help: L10n.t("Clone repository…")
                ) {
                    appModel.showCloneSheet = true
                }
                ProjectColumnFooterButton(
                    title: L10n.t("新建项目组"),
                    systemImage: ProjectGroup.systemImage,
                    help: L10n.t("新建项目组")
                ) {
                    appModel.beginCreatingProjectGroup()
                }
                ProjectColumnFooterButton(
                    title: L10n.t("设置"),
                    systemImage: "gearshape",
                    help: L10n.t("打开设置")
                ) {
                    appModel.showSettings = true
                }
            }
            .padding(.horizontal, 7)
            .padding(.bottom, 8)
        }
        .background(KnotTheme.Colors.nimbleProjectColumn)
        .environment(\.locale, appLocale)
        .confirmationDialog(
            L10n.t("删除项目组？"),
            isPresented: Binding(
                get: { pendingGroupDeletion != nil },
                set: { if !$0 { pendingGroupDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let group = pendingGroupDeletion {
                Button(L10n.t("删除项目组"), role: .destructive) {
                    pendingGroupDeletion = nil
                    appModel.deleteProjectGroup(group.id)
                }
                Button(L10n.t("取消"), role: .cancel) {
                    pendingGroupDeletion = nil
                }
            }
        } message: {
            if let group = pendingGroupDeletion {
                Text(L10n.tFormat(
                    "将删除项目组“%@”。组内项目会恢复为未分组，不会删除项目或磁盘文件。",
                    group.name
                ))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .knotLanguageDidChange)) { _ in
            languageRevision &+= 1
        }
        .sheet(item: $groupSyncRequest) { request in
            GroupMainBranchSyncSheet(request: request)
                .id(request.id)
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Text(L10n.t("项目"))
                .font(KnotTheme.Fonts.bodyLargeSemibold)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var homeRow: some View {
        Button {
            appModel.showHome()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "house")
                    .font(KnotTheme.Fonts.bodyMedium)
                    .frame(width: 16)
                Text(L10n.t("首页"))
                    .font(.system(size: 11.5, weight: appModel.isShowingHome ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(appModel.isShowingHome
                ? KnotTheme.Colors.nimbleTextPrimary
                : .secondary)
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(rowBackground(isSelected: appModel.isShowingHome, isHovered: isHomeHovered))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHomeHovered = $0 }
        .knotHoverAnimation(isHomeHovered)
        .help(L10n.t("进入软件首页"))
    }

    private func memberTabs(for group: ProjectGroup) -> [AppModel.RepoTab] {
        appModel.tabs.filter { appModel.projectGroupID(for: $0.url) == group.id }
    }

    private var ungroupedSectionHeader: some View {
        HStack(spacing: 4) {
            Text(L10n.t("未分组"))
                .font(KnotTheme.Fonts.microMedium)
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 1)
        .frame(height: 20)
    }

    private func groupHeaderRow(_ group: ProjectGroup) -> some View {
        let collapsed = appModel.isProjectGroupCollapsed(group.id)
        let memberCount = memberTabs(for: group).count
        let isHovered = hoveredGroupID == group.id
        return Button {
            KnotMotion.withMotion(KnotMotion.quick) {
                appModel.toggleProjectGroupCollapsed(group.id)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                Image(systemName: ProjectGroup.systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(verbatim: group.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(verbatim: "\(memberCount)")
                    .font(KnotTheme.Fonts.microMedium)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 16)
                    .frame(height: 15)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(rowBackground(isSelected: false, isHovered: isHovered))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredGroupID = hovering ? group.id : (hoveredGroupID == group.id ? nil : hoveredGroupID)
        }
        .knotHoverAnimation(isHovered)
        .knotContextMenu(groupMenuGroups(for: group))
        .help(L10n.tFormat("%@ · %d 个项目 · 点击展开或收起，右键管理", group.name, memberCount))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: group.name))
        .accessibilityValue(Text(verbatim: "\(memberCount)"))
    }

    private func groupMenuGroups(for group: ProjectGroup) -> [KnotContextMenuGroup] {
        let memberTargets = memberTabs(for: group)
        var groups: [KnotContextMenuGroup] = [
            KnotContextMenuGroup([
                KnotContextMenuItem(L10n.t("重命名项目组…"), systemImage: "square.and.pencil") {
                    appModel.beginRenamingProjectGroup(group)
                }
            ])
        ]
        if !memberTargets.isEmpty {
            groups.append(
                KnotContextMenuGroup([
                    KnotContextMenuItem(
                        L10n.t("更新主分支并合并当前分支"),
                        systemImage: "arrow.triangle.branch"
                    ) {
                        groupSyncRequest = GroupMainBranchSyncRequest(
                            groupName: group.name,
                            targets: memberTargets.map { tab in
                                GroupMainBranchSyncTarget(
                                    id: tab.id,
                                    title: appModel.projectDisplayTitle(for: tab.url),
                                    url: tab.url,
                                    model: tab.model
                                )
                            }
                        )
                    }
                ])
            )
        }
        groups.append(
            KnotContextMenuGroup([
                KnotContextMenuItem(
                    L10n.t("删除项目组"),
                    systemImage: "trash",
                    role: .destructive
                ) {
                    pendingGroupDeletion = group
                }
            ])
        )
        return groups
    }

    private func worktreeGroupHeaderRow(key: String, tabs: [AppModel.RepoTab]) -> some View {
        let collapsed = appModel.isWorktreeGroupCollapsed(key)
        let title = self.worktreeGroupTitle(key: key, tabs: tabs)
        let memberCount = tabs.count
        let isHovered = hoveredWorktreeGroupKey == key
        return Button {
            KnotMotion.withMotion(KnotMotion.quick) {
                appModel.toggleWorktreeGroupCollapsed(key)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                Image(systemName: WorktreeProjectGrouping.systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(verbatim: title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(verbatim: "\(memberCount)")
                    .font(KnotTheme.Fonts.microMedium)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 16)
                    .frame(height: 15)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(rowBackground(isSelected: false, isHovered: isHovered))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredWorktreeGroupKey = hovering
                ? key
                : (hoveredWorktreeGroupKey == key ? nil : hoveredWorktreeGroupKey)
        }
        .knotHoverAnimation(isHovered)
        .knotContextMenu([
            KnotContextMenuGroup([
                KnotContextMenuItem(
                    L10n.t("将工作树备注设为分支名"),
                    systemImage: "square.and.pencil"
                ) {
                    Task { await appModel.setWorktreeBranchRemarks(for: tabs) }
                }
            ])
        ])
        .help(L10n.tFormat("工作树分组 %@ · %d 个项目 · 点击展开或收起", title, memberCount))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: "\(memberCount)"))
    }

    @ViewBuilder
    private func tabRow(
        _ tab: AppModel.RepoTab,
        isGrouped: Bool = false,
        groupTitle: String? = nil
    ) -> some View {
        let isSelected = appModel.activeTabID == tab.id && !appModel.isShowingHome
        let isHovered = hoveredTabID == tab.id
        let names = self.displayNames(for: tab, groupTitle: groupTitle)

        let base = tabRowContent(isSelected: isSelected, names: names, tab: tab)
            .foregroundStyle(isSelected ? KnotTheme.Colors.nimbleTextPrimary : .secondary)
            .padding(.leading, isGrouped ? 20 : 8)
            .padding(.trailing, 24)
            .frame(height: names.secondary == nil ? 30 : 42)
            .background(rowBackground(isSelected: isSelected, isHovered: isHovered))
            .contentShape(Rectangle())
            .onTapGesture {
                appModel.selectTab(tab.id)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(verbatim: accessibilityTitle(names)))
            .overlay(alignment: .trailing) {
                tabCloseOverlay(tab: tab, visible: isHovered || isSelected)
            }
            .overlay(alignment: tabDropIndicatorAlignment(for: tab)) {
                tabDropIndicator(tab: tab)
            }
            .onHover { hovering in
                hoveredTabID = hovering ? tab.id : (hoveredTabID == tab.id ? nil : hoveredTabID)
            }
            .knotHoverAnimation(isHovered)
            .knotContextMenu(tabMenuGroups(for: tab))
            .help(tabHelpText(tab))

        if allowsTabReordering {
            base
                .onDrag {
                    dropTarget = nil
                    draggingTabID = tab.id
                    return NSItemProvider(object: tab.id.uuidString as NSString)
                } preview: {
                    tabDragPreview(tab)
                }
                .onDrop(
                    of: [UTType.plainText],
                    delegate: tabDropDelegate(for: tab)
                )
        } else {
            base
        }
    }

    /// Computes the visible title pair and hides a redundant secondary remote
    /// name when the row already sits inside an automatic worktree group with
    /// that same repository name as its header.
    private func displayNames(
        for tab: AppModel.RepoTab,
        groupTitle: String?
    ) -> ProjectDisplayNames {
        let baseNames = appModel.projectDisplayNames(
            for: tab.url,
            folderName: tab.title,
            serviceName: tab.serviceName
        )
        if let groupTitle,
           let secondary = baseNames.secondary,
           secondary.caseInsensitiveCompare(groupTitle) == .orderedSame {
            return ProjectDisplayNames(primary: baseNames.primary, secondary: nil)
        }
        return baseNames
    }

    private func accessibilityTitle(_ names: ProjectDisplayNames) -> String {
        guard let secondary = names.secondary else { return names.primary }
        return "\(names.primary) — \(secondary)"
    }

    private func tabRowContent(
        isSelected: Bool,
        names: ProjectDisplayNames,
        tab: AppModel.RepoTab
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: tabIconName(for: tab))
                .font(KnotTheme.Fonts.bodyMedium)
                .frame(width: 16)
            tabTitleBlock(isSelected: isSelected, names: names)
            if appModel.isWorkspaceMissing(tab.url) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .help(L10n.t("工作区目录已被移除，请手动刷新或关闭标签"))
            }
            Spacer(minLength: 4)
            ProjectBranchSyncBadges(model: tab.model)
        }
    }

    private func tabIconName(for tab: AppModel.RepoTab) -> String {
        if appModel.isWorkspaceMissing(tab.url) { return "folder.badge.questionmark" }
        return tab.model.isLinkedWorktree ? WorktreeProjectGrouping.systemImage : "folder"
    }

    private func tabTitleBlock(
        isSelected: Bool,
        names: ProjectDisplayNames
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            tabTitleText(names.primary, isSelected: isSelected)
            if let secondary = names.secondary {
                tabSecondaryText(secondary)
            }
        }
    }

    private func tabTitleText(_ title: String, isSelected: Bool) -> some View {
        Text(verbatim: title)
            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
            .lineLimit(1)
            .truncationMode(.middle)
    }

    /// Secondary line (remote repository name or actual folder when a remark
    /// replaces it) is intentionally lighter than the folder/primary title.
    private func tabSecondaryText(_ title: String) -> some View {
        Text(verbatim: title)
            .font(KnotTheme.Fonts.caption)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    @ViewBuilder
    private func tabCloseOverlay(tab: AppModel.RepoTab, visible: Bool) -> some View {
        if visible {
            KnotCloseButton(
                diameter: 18,
                accessibilityLabel: L10n.t("关闭标签页")
            ) {
                appModel.closeTab(tab.id)
            }
            .help(L10n.t("关闭标签页"))
            .padding(.trailing, 4)
        }
    }

    private func tabDropIndicatorAlignment(for tab: AppModel.RepoTab) -> Alignment {
        guard let dropTarget, dropTarget.tabID == tab.id else { return .center }
        return dropTarget.insertAfter ? .bottom : .top
    }

    @ViewBuilder
    private func tabDropIndicator(tab: AppModel.RepoTab) -> some View {
        if let dropTarget, dropTarget.tabID == tab.id {
            TabInsertionIndicator()
                .offset(y: dropTarget.insertAfter ? 4 : -4)
                .allowsHitTesting(false)
        }
    }

    private func tabDropDelegate(for tab: AppModel.RepoTab) -> TabDropDelegate {
        let names = appModel.projectDisplayNames(
            for: tab.url,
            folderName: tab.title,
            serviceName: tab.serviceName
        )
        return TabDropDelegate(
            tabID: tab.id,
            rowHeight: names.secondary == nil ? 30 : 42,
            onHover: { targetID, insertAfter in
                // 拖放结束后 SwiftUI 仍可能补发 dropUpdated/dropEntered；
                // 没有活动拖拽时只清理，避免残留插入位置线。
                guard let activeDragID = draggingTabID, targetID != activeDragID else {
                    if dropTarget != nil { dropTarget = nil }
                    return
                }
                let target = TabDropTarget(tabID: targetID, insertAfter: insertAfter)
                if dropTarget != target { dropTarget = target }
            },
            onLeave: { targetID in
                if dropTarget?.tabID == targetID { dropTarget = nil }
            },
            onDrop: { targetID, insertAfter, providers in
                handleTabDrop(
                    targetID: targetID,
                    insertAfter: insertAfter,
                    providers: providers
                )
            }
        )
    }

    private func tabHelpText(_ tab: AppModel.RepoTab) -> String {
        let names = appModel.projectDisplayNames(
            for: tab.url,
            folderName: tab.title,
            serviceName: tab.serviceName
        )
        var parts = allowsTabReordering
            ? [L10n.t("拖动可调整项目顺序"), names.primary]
            : [names.primary]
        if let secondary = names.secondary {
            parts.append(secondary)
        }
        parts.append(tab.url.path)
        if let group = appModel.projectGroup(for: tab.url) {
            parts.append(L10n.tFormat("项目组：%@", group.name))
        }
        if tab.model.isLinkedWorktree {
            parts.append(L10n.t("工作树"))
        }
        if appModel.isWorkspaceMissing(tab.url) {
            parts.append(L10n.t("工作区目录已被移除"))
        }
        return parts.joined(separator: " · ")
    }

    private func tabMenuGroups(for tab: AppModel.RepoTab) -> [KnotContextMenuGroup] {
        let remark = appModel.projectRemark(for: tab.url)
        let remarkTitle = remark == nil ? L10n.t("设置备注名…") : L10n.t("修改备注名…")
        var projectItems = [
            KnotContextMenuItem(L10n.t("查看项目详情"), systemImage: "info.circle") {
                appModel.showProjectDetail(forTabAt: tab.url)
            },
            KnotContextMenuItem(remarkTitle, systemImage: "square.and.pencil") {
                appModel.beginEditingProjectRemark(for: tab.url)
            },
        ]
        if remark != nil {
            projectItems.append(
                KnotContextMenuItem(L10n.t("清除备注名"), systemImage: "xmark.circle") {
                    appModel.clearProjectRemark(for: tab.url)
                }
            )
        }
        let worktreeTabs = appModel.linkedWorktreeTabs(inRepositoryContaining: tab.url)
        if !worktreeTabs.isEmpty {
            projectItems.append(
                KnotContextMenuItem(
                    L10n.t("将工作树备注设为分支名"),
                    systemImage: WorktreeProjectGrouping.systemImage
                ) {
                    Task { await appModel.setWorktreeBranchRemarks(for: worktreeTabs) }
                }
            )
        }
        var groupItems: [KnotContextMenuItem] = []
        let currentGroup = appModel.projectGroup(for: tab.url)
        if let currentGroup {
            groupItems.append(
                KnotContextMenuItem(
                    L10n.tFormat("移出项目组“%@”", currentGroup.name),
                    systemImage: "folder.badge.minus"
                ) {
                    appModel.removeProjectFromGroup(tab.url)
                }
            )
        }
        let availableGroups = appModel.projectGroups.filter { $0.id != currentGroup?.id }
        if !availableGroups.isEmpty {
            let submenu = availableGroups.map { group in
                KnotContextMenuItem(
                    group.name,
                    systemImage: ProjectGroup.systemImage
                ) {
                    appModel.assignProject(tab.url, toGroup: group.id)
                }
            }
            groupItems.append(
                KnotContextMenuItem(
                    L10n.t("添加到项目组"),
                    systemImage: ProjectGroup.systemImage,
                    submenu: submenu
                )
            )
        }
        groupItems.append(
            KnotContextMenuItem(L10n.t("新建项目组…"), systemImage: ProjectGroup.systemImage) {
                appModel.beginCreatingProjectGroup(assignProjectURL: tab.url)
            }
        )
        return [
            KnotContextMenuGroup(projectItems),
            KnotContextMenuGroup(groupItems),
            KnotContextMenuGroup([
                KnotContextMenuItem(L10n.t("在访达中显示"), systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([tab.url])
                }
            ]),
            KnotContextMenuGroup([
                KnotContextMenuItem(
                    L10n.t("关闭标签页"),
                    systemImage: "xmark.circle",
                    role: .destructive
                ) {
                    appModel.closeTab(tab.id)
                }
            ])
        ]
    }

    private func tabDragPreview(_ tab: AppModel.RepoTab) -> some View {
        let names = appModel.projectDisplayNames(
            for: tab.url,
            folderName: tab.title,
            serviceName: tab.serviceName
        )
        return HStack(spacing: 6) {
            Image(systemName: tab.model.isLinkedWorktree ? WorktreeProjectGrouping.systemImage : "folder")
                .font(KnotTheme.Fonts.bodyMedium)
            Text(verbatim: names.primary)
                .font(KnotTheme.Fonts.bodyLargeMedium)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous))
    }

    private func handleTabDrop(
        targetID: UUID,
        insertAfter: Bool,
        providers: [NSItemProvider]
    ) -> Bool {
        // 放置时立即结束拖拽态并清除位置线，不等待异步数据加载；
        // 防止项目组内重排后补发的 dropUpdated 重新写入 dropTarget。
        dropTarget = nil
        draggingTabID = nil
        guard let provider = providers.first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String,
                  let draggedID = UUID(uuidString: raw) else { return }
            Task { @MainActor in
                guard draggedID != targetID,
                      let draggedTab = appModel.tabs.first(where: { $0.id == draggedID }),
                      let targetTab = appModel.tabs.first(where: { $0.id == targetID }),
                      appModel.projectGroupID(for: draggedTab.url) == appModel.projectGroupID(for: targetTab.url),
                      let targetIndex = appModel.tabs.firstIndex(where: { $0.id == targetID }) else {
                    return
                }
                let insertIndex = targetIndex + (insertAfter ? 1 : 0)
                appModel.moveTab(draggedID, to: insertIndex)
            }
        }
        return true
    }

    private func rowBackground(isSelected: Bool, isHovered: Bool) -> some View {
        RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
            .fill(
                isSelected
                    ? KnotTheme.Colors.nimbleSelection
                    : (isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
            )
    }
}

/// Footer action row in the project column (new tab / clone repository) with
/// the same hover fill and label treatment.
private struct ProjectColumnFooterButton: View {
    let title: String
    let systemImage: String
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(KnotTheme.Fonts.smallSemibold)
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.bodyLargeMedium)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovered ? KnotTheme.Colors.nimbleTextPrimary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .knotHoverAnimation(isHovered)
        .help(help)
    }
}

/// Branch tracking badges for a project row: shows whether the current
/// branch still has local commits to push or remote commits to pull.
private struct ProjectBranchSyncBadges: View {
    @ObservedObject var model: RepoViewModel

    private struct State {
        let unpushed: Bool
        let unpulled: Bool
        let ahead: Int
        let behind: Int
        let hasUpstream: Bool

        var isEmpty: Bool { !unpushed && !unpulled }
    }

    private var state: State {
        let snapshot = model.snapshot
        let branch = snapshot.status.branch
        guard !branch.isDetached, branch.oid != nil else {
            return State(unpushed: false, unpulled: false, ahead: 0, behind: 0, hasUpstream: false)
        }
        let upstream = (branch.upstream ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasUpstream = !upstream.isEmpty
        // 没有远端仓库的纯本地项目不显示未推送提醒；配置了远端但当前分支
        // 尚未建立 upstream 时，明确标记为未推送。
        let unpushed = hasUpstream ? branch.ahead > 0 : !snapshot.remotes.isEmpty
        let unpulled = hasUpstream && branch.behind > 0
        return State(
            unpushed: unpushed,
            unpulled: unpulled,
            ahead: max(branch.ahead, 0),
            behind: max(branch.behind, 0),
            hasUpstream: hasUpstream
        )
    }

    var body: some View {
        let state = state
        if !state.isEmpty {
            HStack(spacing: 3) {
                if state.unpushed {
                    badge(
                        title: L10n.t("未推送"),
                        systemImage: "arrow.up",
                        tint: KnotTheme.Colors.nimbleGroupOrange,
                        help: state.hasUpstream
                            ? L10n.tFormat("当前分支有 %d 个提交尚未推送到远端", state.ahead)
                            : L10n.t("当前分支尚未推送到远端")
                    )
                }
                if state.unpulled {
                    badge(
                        title: L10n.t("未拉取"),
                        systemImage: "arrow.down",
                        tint: KnotTheme.Colors.nimbleModified,
                        help: L10n.tFormat("远端分支有 %d 个提交尚未拉取到本地", state.behind)
                    )
                }
            }
            .fixedSize()
        }
    }

    private func badge(
        title: String,
        systemImage: String,
        tint: Color,
        help: String
    ) -> some View {
        HStack(spacing: 2) {
            Image(systemName: systemImage)
                .font(.system(size: 7, weight: .bold))
            Text(verbatim: title)
                .font(.system(size: 9, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 4)
        .frame(height: 16)
        .background(Capsule().fill(tint.opacity(0.14)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 0.5))
        .help(help)
        .accessibilityLabel(Text(verbatim: title))
    }
}

/// Thin accent line with a leading dot shown in the gap before/after the
/// hovered project row, so the drop position is unambiguous.
private struct TabInsertionIndicator: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(KnotTheme.Colors.nimbleModified)
                .frame(width: 6, height: 6)
            Rectangle()
                .fill(KnotTheme.Colors.nimbleModified)
                .frame(height: 2)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TabDropDelegate: DropDelegate {
    let tabID: UUID
    let rowHeight: CGFloat
    let onHover: (UUID, Bool) -> Void
    let onLeave: (UUID) -> Void
    let onDrop: (UUID, Bool, [NSItemProvider]) -> Bool

    private func insertsAfter(_ info: DropInfo) -> Bool {
        info.location.y > rowHeight / 2
    }

    func validateDrop(info: DropInfo) -> Bool {
        !info.itemProviders(for: [.plainText]).isEmpty
    }

    func dropEntered(info: DropInfo) {
        onHover(tabID, insertsAfter(info))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        onHover(tabID, insertsAfter(info))
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        onLeave(tabID)
    }

    func performDrop(info: DropInfo) -> Bool {
        let providers = info.itemProviders(for: [.plainText])
        let handled = onDrop(tabID, insertsAfter(info), providers)
        onLeave(tabID)
        return handled
    }
}
