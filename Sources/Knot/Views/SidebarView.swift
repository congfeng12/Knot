import AppKit
import Combine
import DesignSystem
import GitKit
import SwiftUI

/// Branch/tag sidebar matching Nimble: root `Branches` and `Tags` sections,
/// local branches grouped by their `/`-separated folder path, and tags shown
/// flat. Both root sections start collapsed.
///
/// Single click selects a branch, double click asks before checking out a
/// branch that is not currently checked out.
struct SidebarView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    @State private var searchText = ""
    @State private var branchesExpanded = true
    @State private var tagsExpanded = false
    /// Number of tags shown when the Tags section is opened normally. Searching
    /// and “Load more” bypass this small window.
    @State private var tagDisplayLimit = 10
    @StateObject private var branchMemo = BranchTreeMemo()
    @StateObject private var filterMemo = SidebarFilterMemo()

    /// Branch tree folders the user collapsed. Persisted per repository so
    /// switching project tabs restores the folders that were open before.
    @State private var collapsedFolders: Set<String> = []
    @State private var knownFolderIDs: Set<String> = []
    @State private var knownFolderIDsRepositoryPath: String?
    @State private var didPrepareFolders = false
    /// Repository whose folder expansion state has been initialized. Switching
    /// project tabs loads that repository's saved state instead of reusing the
    /// previous tree's state.
    @State private var preparedRepositoryPath: String?
    /// Last branch whose folder path was auto-expanded. Prevents a repository
    /// switch from opening a folder the user had explicitly collapsed.
    @State private var lastAutoExpandedBranch: String?

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Normal `Branches` content is local refs/heads only. During a search the
    /// list intentionally widens to remote-tracking refs, so a branch that has
    /// not been checked out locally is still findable.
    private var localBranches: [RefInfo] {
        model.sidebarPresentation.localBranches
    }

    private var filteredBranches: [RefInfo] {
        let source = query.isEmpty ? localBranches : model.sidebarPresentation.searchableBranches
        return filterMemo.filteredBranches(
            key: "\(model.repositoryURL.path)|\(model.snapshot.refsRevision)|\(source.count)|\(query)",
            source: source,
            query: query
        )
    }

    /// Tags arrive newest-first from Git; keep that order so the first ten are
    /// the newest ten. Searching filters the same full (loaded) collection.
    private var tags: [RefInfo] {
        model.sidebarPresentation.tags
    }

    private var filteredTags: [RefInfo] {
        filterMemo.filteredTags(
            key: "\(model.repositoryURL.path)|\(model.snapshot.refsRevision)|\(tags.count)|\(query)",
            source: tags,
            query: query
        )
    }

    /// Ten tags by default; all matching tags while searching, so a tag outside
    /// the newest-ten window is still findable. Uses a slice to avoid copying
    /// the entire tag list when “Load more” sets the limit to `Int.max`.
    private var visibleTags: ArraySlice<RefInfo> {
        guard query.isEmpty else { return filteredTags[...] }
        return tags.prefix(tagDisplayLimit)
    }

    private var treeRowsKey: String {
        "\(model.repositoryURL.path)|\(model.snapshot.refsRevision)|\(filteredBranches.count)|\(query)"
    }

    private var treeRows: [BranchTreeNode] {
        branchMemo.rows(
            key: treeRowsKey,
            branches: filteredBranches,
            collapsed: collapsedFolders,
            forceExpanded: !query.isEmpty
        )
    }

    private var orderedVisibleBranchNames: [String] {
        treeRows.compactMap { $0.branch?.shortName }
    }

    private func toggleBranchFolder(_ folderID: String) {
        KnotMotion.withMotion(KnotMotion.quick) {
            if collapsedFolders.contains(folderID) {
                collapsedFolders.remove(folderID)
            } else {
                collapsedFolders.insert(folderID)
            }
        }
    }

    private var tagSectionCount: Int {
        query.isEmpty ? model.snapshot.tagCount : filteredTags.count
    }

    private var canLoadMoreTags: Bool {
        query.isEmpty && model.snapshot.tagCount > visibleTags.count
    }

    private var currentBranchName: String? {
        localBranches.first(where: \.isHead)?.shortName
    }

    private var branchFolderIDs: Set<String> {
        branchMemo.folderIDs(
            key: "\(model.repositoryURL.path)|\(model.snapshot.refsRevision)|\(localBranches.count)",
            branches: localBranches
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            sidebarHeader

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        SidebarSectionRow(
                            title: "Branches",
                            count: filteredBranches.count,
                            icon: .branches,
                            isExpanded: branchesExpanded,
                            onCollapseFolders: collapseAllFolders,
                            onExpandFolders: expandAllFolders,
                            onPullAllBranches: { model.startPullAllBranches() },
                            canPullAllBranches: !localBranches.isEmpty && !model.isBusy,
                            isBatchModeActive: model.isBranchBatchSelectionActive,
                            onToggleBatchMode: {
                                model.setBranchBatchSelectionActive(
                                    !model.isBranchBatchSelectionActive
                                )
                            }
                        ) {
                            KnotMotion.withMotion(KnotMotion.quick) {
                                branchesExpanded.toggle()
                            }
                        }
                        .id("sidebar-branches")

                        if branchesExpanded {
                            if model.isBranchBatchSelectionActive {
                                branchBatchActionBar
                            }
                            if filteredBranches.isEmpty {
                                emptyBranchState
                            } else {
                                ForEach(treeRows) { node in
                                    if let branch = node.branch {
                                        SidebarBranchRow(
                                            model: model,
                                            branch: branch,
                                            displayName: node.name,
                                            depth: node.depth + 1,
                                            orderedBranchNames: orderedVisibleBranchNames
                                        )
                                    } else {
                                        SidebarFolderRow(
                                            node: node,
                                            depth: node.depth + 1,
                                            isCollapsed: query.isEmpty
                                                ? collapsedFolders.contains(node.id)
                                                : false,
                                            onToggle: {
                                                if query.isEmpty { toggleBranchFolder(node.id) }
                                            }
                                        )
                                    }
                                }
                            }
                        }

                        SidebarSectionRow(
                            title: "Tags",
                            count: tagSectionCount,
                            icon: .tags,
                            isExpanded: tagsExpanded
                        ) {
                            KnotMotion.withMotion(KnotMotion.quick) {
                                tagsExpanded.toggle()
                            }
                        }

                        if tagsExpanded {
                            if query.isEmpty && tags.isEmpty {
                                emptyHint("No tags")
                            } else if !query.isEmpty && filteredTags.isEmpty && !model.isLoadingAllTags {
                                emptyHint("No matching tags")
                            } else {
                                ForEach(visibleTags) { tag in
                                    SidebarTagRow(model: model, tag: tag)
                                }
                            }

                            if model.isLoadingAllTags {
                                SidebarTagLoadMoreRow(isLoading: true, action: {})
                            } else if canLoadMoreTags {
                                SidebarTagLoadMoreRow(isLoading: false) {
                                    loadMoreTags()
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                }
                .onChange(of: searchText) { _, newValue in
                    let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }

                    // Search both sections at once. Loading the full tag list
                    // makes tags outside the newest-ten window searchable; the
                    // normal sidebar view still shows only ten until it is
                    // explicitly expanded with “Load more”.
                    KnotMotion.withMotion(KnotMotion.quick) {
                        branchesExpanded = true
                        tagsExpanded = true
                    }
                    DispatchQueue.main.async {
                        proxy.scrollTo("sidebar-branches", anchor: .top)
                    }
                    if model.snapshot.tagCount > tags.count {
                        Task { await model.loadAllTags() }
                    }
                }
            }
        }
        .background(KnotTheme.Colors.nimbleBranchColumn)
        .environment(\.locale, appLocale)
        .onAppear {
            prepareFoldersIfNeeded()
        }
        .onDisappear {
            persistFolderStateIfNeeded()
        }
        .onChange(of: model.repositoryURL) { _, _ in
            persistFolderStateIfNeeded()
            preparedRepositoryPath = nil
            didPrepareFolders = false
            lastAutoExpandedBranch = nil
            collapsedFolders = []
            knownFolderIDs = []
            knownFolderIDsRepositoryPath = nil
            // Branch search belongs to the active project only; never carry a
            // query into another repository tab.
            searchText = ""
            tagDisplayLimit = 10
            prepareFoldersIfNeeded()
        }
        .onChange(of: collapsedFolders) { _, newValue in
            guard didPrepareFolders,
                  let repositoryPath = preparedRepositoryPath,
                  repositoryPath == model.repositoryURL.path else { return }
            persistFolderState(newValue, for: repositoryPath)
        }
        .onChange(of: localBranches) { _, _ in
            prepareFoldersIfNeeded()
        }
        .onChange(of: branchFolderIDs) { _, newValue in
            guard didPrepareFolders,
                  let repositoryPath = preparedRepositoryPath,
                  repositoryPath == model.repositoryURL.path else { return }
            collapsedFolders.formIntersection(newValue)
            guard knownFolderIDsRepositoryPath == repositoryPath else {
                knownFolderIDs = newValue
                knownFolderIDsRepositoryPath = repositoryPath
                return
            }
            let added = newValue.subtracting(knownFolderIDs)
            knownFolderIDs = newValue
            guard !added.isEmpty else { return }
            let currentAncestors = currentBranchName.map {
                BranchTreeBuilder.ancestorFolderIDs(forBranchNamed: $0)
            } ?? []
            collapsedFolders.formUnion(added.subtracting(currentAncestors))
            persistFolderStateIfNeeded()
        }
        .onChange(of: branchesExpanded) { _, isExpanded in
            guard isExpanded else { return }
            KnotMotion.withMotion(KnotMotion.quick) {
                expandCurrentBranchFolder()
            }
        }
        .onChange(of: currentBranchName) { _, newValue in
            guard didPrepareFolders,
                  preparedRepositoryPath == model.repositoryURL.path,
                  branchesExpanded else {
                lastAutoExpandedBranch = newValue
                return
            }
            // A project switch restores the saved folder state; only an actual
            // branch change inside the current repository auto-reveals HEAD.
            guard lastAutoExpandedBranch != newValue else { return }
            lastAutoExpandedBranch = newValue
            KnotMotion.withMotion(KnotMotion.quick) {
                expandCurrentBranchFolder()
            }
        }
        .sheet(
            item: $model.branchDeletionRequest,
            onDismiss: { model.dismissBranchDeletion() }
        ) { request in
            DeleteBranchSheet(model: model, request: request)
                .id("\(model.repositoryURL.path)#\(request.id.uuidString)")
        }
        .sheet(
            item: $model.mainBranchSyncRequest,
            onDismiss: { model.dismissMainBranchSyncRequest() }
        ) { request in
            MainBranchSyncSheet(model: model, request: request)
                .id("\(model.repositoryURL.path)#\(request.id.uuidString)")
        }
        .onReceive(model.$testEnvironmentReleaseRequest.compactMap { $0 }) { request in
            _ = appModel.testEnvironmentReleaseCenter.addDraft(
                model: model,
                sourceBranch: request.sourceBranch
            )
            model.dismissTestEnvironmentReleaseRequest()
        }
        .background(
            MergeReviewWindowPresenter(model: model)
        )
        .background(
            ReleaseBranchWindowPresenter(
                model: model,
                center: appModel.testEnvironmentReleaseCenter
            )
        )
    }

    // MARK: - Header

    private var sidebarHeader: some View {
        // The window toolbar already provides the one sidebar show/hide
        // control. Keeping another button beside the search field duplicated
        // it, so the header now contains only the combined branch/tag search.
        searchField
            .padding(.horizontal, 8)
            .padding(.top, 7)
            .padding(.bottom, 5)
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(KnotTheme.Fonts.smallMedium)
                .foregroundStyle(.tertiary)

            TextField("Search branches and tags", text: $searchText)
                .textFieldStyle(.plain)
                .font(KnotTheme.Fonts.callout)
                .accessibilityLabel(Text("Search branches and tags"))

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.tertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                .fill(KnotTheme.Colors.nimbleCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
        )
    }

    // MARK: - Folders

    /// Seeds folder expansion for the active repository. A repository that has
    /// saved folder state restores it; otherwise only the path to the
    /// checked-out branch starts expanded and every other folder starts
    /// collapsed. Re-runs when the repository changes or when the first branch
    /// refs arrive after the view appears.
    private func prepareFoldersIfNeeded() {
        let repositoryPath = model.repositoryURL.path
        if preparedRepositoryPath != repositoryPath {
            preparedRepositoryPath = repositoryPath
            didPrepareFolders = false
            collapsedFolders = []
        }
        guard !didPrepareFolders, !localBranches.isEmpty else { return }
        didPrepareFolders = true
        let allFolders = BranchTreeBuilder.folderIDs(from: localBranches)
        knownFolderIDs = allFolders
        knownFolderIDsRepositoryPath = repositoryPath
        if let saved = loadCollapsedFolders(for: repositoryPath) {
            collapsedFolders = saved.intersection(allFolders)
        } else {
            var collapsed = allFolders
            if let currentBranchName {
                collapsed.subtract(
                    BranchTreeBuilder.ancestorFolderIDs(forBranchNamed: currentBranchName)
                )
            }
            collapsedFolders = collapsed
        }
        lastAutoExpandedBranch = currentBranchName
        persistFolderState(collapsedFolders, for: repositoryPath)
    }

    /// Previous accepted behavior: once `Branches` is opened, expand the path
    /// to the checked-out branch so HEAD is visible without extra clicks.
    private func expandCurrentBranchFolder() {
        guard let currentBranchName else { return }
        collapsedFolders.subtract(
            BranchTreeBuilder.ancestorFolderIDs(forBranchNamed: currentBranchName)
        )
    }

    private func collapseAllFolders() {
        var collapsed = BranchTreeBuilder.folderIDs(from: localBranches)
        if let currentBranchName {
            collapsed.subtract(
                BranchTreeBuilder.ancestorFolderIDs(forBranchNamed: currentBranchName)
            )
        }
        KnotMotion.withMotion(KnotMotion.quick) {
            collapsedFolders = collapsed
        }
    }

    private func expandAllFolders() {
        KnotMotion.withMotion(KnotMotion.quick) {
            branchesExpanded = true
            collapsedFolders = []
        }
    }

    private func folderStateKey(for repositoryPath: String) -> String {
        "sidebar.collapsedBranchFolders." + URL(fileURLWithPath: repositoryPath).standardizedFileURL.path
    }

    private func loadCollapsedFolders(for repositoryPath: String) -> Set<String>? {
        guard let stored = UserDefaults.standard.stringArray(forKey: folderStateKey(for: repositoryPath)) else {
            return nil
        }
        return Set(stored)
    }

    private func persistFolderState(_ folders: Set<String>, for repositoryPath: String) {
        UserDefaults.standard.set(Array(folders).sorted(), forKey: folderStateKey(for: repositoryPath))
    }

    private func persistFolderStateIfNeeded() {
        guard didPrepareFolders, let repositoryPath = preparedRepositoryPath else { return }
        persistFolderState(collapsedFolders, for: repositoryPath)
    }

    private func loadMoreTags() {
        guard !model.isLoadingAllTags else { return }
        Task {
            if model.snapshot.tagCount > tags.count {
                guard await model.loadAllTags() else { return }
            }
            KnotMotion.withMotion(KnotMotion.quick) {
                tagDisplayLimit = Int.max
            }
        }
    }

    private var allBatchBranchesSelected: Bool {
        !localBranches.isEmpty
            && localBranches.allSatisfy {
                model.batchSelectedBranchNames.contains($0.shortName)
            }
    }

    private var branchBatchActionBar: some View {
        let selected = model.batchSelectedBranchNames.sorted()
        let disabled = selected.isEmpty || model.isBusy
        return HStack(spacing: 5) {
            Button {
                model.toggleSelectAllBranchBatchSelection()
            } label: {
                SelectionCheckbox(isOn: allBatchBranchesSelected, size: 15)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t(allBatchBranchesSelected ? "Clear selection" : "Select all"))
            .accessibilityLabel(Text(L10n.t(allBatchBranchesSelected ? "Clear selection" : "Select all")))

            Spacer(minLength: 2)

            Button {
                model.startPull(branches: selected)
            } label: {
                Text(L10n.t("Pull"))
                    .lineLimit(1)
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            .disabled(disabled)
            .help(L10n.tFormat("Pull %d branches", selected.count))

            Button {
                model.startPush(branches: selected)
            } label: {
                Text(L10n.t("Push"))
                    .lineLimit(1)
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            .disabled(disabled)
            .help(L10n.tFormat("Push %d branches", selected.count))

            Button {
                model.requestDeleteBranches(names: selected)
            } label: {
                Text(L10n.t("Delete"))
                    .lineLimit(1)
            }
            .buttonStyle(KnotCapsuleButtonStyle(.destructive, size: .compact))
            .disabled(disabled)
            .help(L10n.tFormat("删除 %d 个分支", selected.count))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
        )
        .padding(.horizontal, 7)
        .padding(.bottom, 4)
    }

    private func emptyHint(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(KnotTheme.Fonts.bodyLarge)
            .foregroundStyle(.tertiary)
            .padding(.leading, 30)
            .padding(.trailing, 12)
            .padding(.vertical, 8)
    }

    /// Empty search result in the Branches section (neither local nor remote
    /// branches match) offers a direct shortcut to create a new branch.
    private var emptyBranchState: some View {
        VStack(alignment: .leading, spacing: 8) {
            emptyHint(query.isEmpty ? "No local branches" : "No matching branches")
                .padding(.horizontal, 0)
                .padding(.vertical, 0)
            Button {
                appModel.showNewBranchSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(KnotTheme.Fonts.footnoteSemibold)
                    Text(L10n.t("新建分支"))
                        .font(KnotTheme.Fonts.bodyMedium)
                }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            .help(L10n.t("新建分支"))
            .padding(.leading, 30)
        }
        .padding(.trailing, 12)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Root section row

private enum SidebarRootIcon {
    case branches
    case tags
}

/// Root section disclosure row (`Branches` / `Tags`), with a count and a
/// chevron that is always visible so the collapsed state is obvious.
private struct SidebarSectionRow: View {
    let title: LocalizedStringKey
    let count: Int
    let icon: SidebarRootIcon
    let isExpanded: Bool
    let onCollapseFolders: (() -> Void)?
    let onExpandFolders: (() -> Void)?
    let onPullAllBranches: (() -> Void)?
    let canPullAllBranches: Bool
    let isBatchModeActive: Bool
    let onToggleBatchMode: (() -> Void)?
    let action: () -> Void

    @State private var hovered = false
    @State private var hoveredControl: SidebarHeaderControl?

    init(
        title: LocalizedStringKey,
        count: Int,
        icon: SidebarRootIcon,
        isExpanded: Bool,
        onCollapseFolders: (() -> Void)? = nil,
        onExpandFolders: (() -> Void)? = nil,
        onPullAllBranches: (() -> Void)? = nil,
        canPullAllBranches: Bool = true,
        isBatchModeActive: Bool = false,
        onToggleBatchMode: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.count = count
        self.icon = icon
        self.isExpanded = isExpanded
        self.onCollapseFolders = onCollapseFolders
        self.onExpandFolders = onExpandFolders
        self.onPullAllBranches = onPullAllBranches
        self.canPullAllBranches = canPullAllBranches
        self.isBatchModeActive = isBatchModeActive
        self.onToggleBatchMode = onToggleBatchMode
        self.action = action
    }

    private enum SidebarHeaderControl {
        case collapse
        case expand
        case pullAll
        case batch
    }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: action) {
                HStack(spacing: 6) {
                    iconView
                        .frame(width: 16, height: 16)

                    Text(title)
                        .font(KnotTheme.Fonts.calloutLargeSemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text("\(count)")
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(KnotTheme.Fonts.microSemibold)
                        .foregroundStyle(.tertiary)
                        .frame(width: 12, height: 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(title))

            if let onPullAllBranches {
                headerControlButton(
                    control: .pullAll,
                    systemImage: "arrow.down.to.line",
                    help: L10n.t("拉取所有本地分支"),
                    isEnabled: canPullAllBranches,
                    action: onPullAllBranches
                )
            }
            if let onToggleBatchMode {
                headerControlButton(
                    control: .batch,
                    systemImage: "checklist",
                    help: L10n.t(isBatchModeActive ? "退出批量操作" : "批量操作"),
                    isActive: isBatchModeActive,
                    action: onToggleBatchMode
                )
            }
            if let onCollapseFolders, let onExpandFolders {
                headerControlButton(
                    control: .collapse,
                    systemImage: "rectangle.compress.vertical",
                    help: L10n.t("全部关闭"),
                    action: onCollapseFolders
                )
                headerControlButton(
                    control: .expand,
                    systemImage: "rectangle.expand.vertical",
                    help: L10n.t("全部打开"),
                    action: onExpandFolders
                )
            }
        }
        .sidebarRowHighlight(depth: 0, height: 32, isHovered: hovered)
        .onHover { hovered = $0 }
        .knotHoverAnimation(hovered)
    }

    private func headerControlButton(
        control: SidebarHeaderControl,
        systemImage: String,
        help: String,
        isActive: Bool = false,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(KnotTheme.Fonts.captionMedium)
                .foregroundStyle(
                    isActive
                        ? KnotTheme.Colors.nimbleModified
                        : (hoveredControl == control ? KnotTheme.Colors.nimbleTextPrimary : .secondary)
                )
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: KnotTheme.Radii.micro, style: .continuous)
                        .fill(
                            isActive
                                ? KnotTheme.Colors.nimbleModified.opacity(0.12)
                                : (hoveredControl == control ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .onHover { isHovered in
            hoveredControl = isHovered ? control : (hoveredControl == control ? nil : hoveredControl)
        }
        .knotHoverAnimation(hoveredControl == control)
        .help(help)
        .accessibilityLabel(Text(help))
    }

    @ViewBuilder
    private var iconView: some View {
        switch icon {
        case .branches:
            BranchGlyph(color: Color(nsColor: .secondaryLabelColor))
        case .tags:
            Image(systemName: "tag")
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .frame(width: 16, height: 16)
        }
    }
}

// MARK: - Tag row

private struct SidebarTagRow: View {
    @ObservedObject var model: RepoViewModel
    let tag: RefInfo

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "tag")
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .frame(width: 16, height: 16)

            Text(tag.shortName)
                .font(KnotTheme.Fonts.calloutLarge)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)
        }
        .sidebarRowHighlight(depth: 1, height: 30, isHovered: hovered)
        .onHover { hovered = $0 }
        .knotHoverAnimation(hovered)
        .knotContextMenu(tagMenuGroups)
        .help(tag.fullName)
    }

    private var tagMenuGroups: [KnotContextMenuGroup] {
        [
            KnotContextMenuGroup([
                KnotContextMenuItem(L10n.t("标签详情"), systemImage: "info.circle") {
                    model.loadTagDetail(tag: tag.shortName)
                }
            ]),
            KnotContextMenuGroup([
                KnotContextMenuItem(L10n.t("复制标签名"), systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(tag.shortName, forType: .string)
                }
            ])
        ]
    }
}

// MARK: - Tag load more

private struct SidebarTagLoadMoreRow: View {
    let isLoading: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.down.circle")
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .frame(width: 16, height: 16)
                }

                Text(verbatim: L10n.t(isLoading ? "正在加载标签…" : "Load more"))
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)
            }
            .sidebarRowHighlight(depth: 1, height: 28, isHovered: hovered)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .onHover { hovered = $0 }
        .knotHoverAnimation(hovered)
    }
}

// MARK: - Row highlight

extension View {
    /// Full-width rounded row background used by the sidebar tree.
    func sidebarRowHighlight(
        depth: Int,
        height: CGFloat,
        isSelected: Bool = false,
        isHovered: Bool = false
    ) -> some View {
        self
            .padding(.leading, CGFloat(depth) * 14 + 8)
            .padding(.trailing, 8)
            .frame(height: height)
            .background {
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(
                        isSelected
                            ? KnotTheme.Colors.nimbleSelection
                            : (isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                    )
                    .padding(.horizontal, 5)
            }
            .contentShape(Rectangle())
    }
}
