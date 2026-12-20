import AppKit
import DesignSystem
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
    @State private var hoveredTabID: UUID?
    @State private var isHomeHovered = false
    @State private var draggingTabID: UUID?
    @State private var dropTarget: TabDropTarget?
    @State private var isAddHovered = false
    @State private var languageRevision = 0

    private struct TabDropTarget: Equatable {
        let tabID: UUID
        let insertAfter: Bool
    }

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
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
                    homeRow

                    ForEach(appModel.tabs) { tab in
                        tabRow(tab)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.never)

            Spacer(minLength: 0)

            Button {
                appModel.chooseRepositoryForNewTab()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(KnotTheme.Fonts.smallSemibold)
                    Text(L10n.t("新建标签页"))
                        .font(KnotTheme.Fonts.bodyLargeMedium)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isAddHovered ? KnotTheme.Colors.nimbleTextPrimary : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                        .fill(isAddHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isAddHovered = $0 }
            .knotHoverAnimation(isAddHovered)
            .padding(.horizontal, 7)
            .padding(.bottom, 8)
            .help(L10n.t("新建标签页"))
        }
        .background(KnotTheme.Colors.nimbleProjectColumn)
        .environment(\.locale, appLocale)
        .onReceive(NotificationCenter.default.publisher(for: .knotLanguageDidChange)) { _ in
            languageRevision &+= 1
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

    private func tabRow(_ tab: AppModel.RepoTab) -> some View {
        let isSelected = appModel.activeTabID == tab.id && !appModel.isShowingHome
        let isHovered = hoveredTabID == tab.id
        let showsService = tab.showsServiceName

        return tabRowContent(tab: tab, isSelected: isSelected, showsService: showsService)
            .foregroundStyle(isSelected ? KnotTheme.Colors.nimbleTextPrimary : .secondary)
            .padding(.leading, 8)
            .padding(.trailing, 24)
            .frame(height: showsService ? 42 : 30)
            .background(rowBackground(isSelected: isSelected, isHovered: isHovered))
            .contentShape(Rectangle())
            .onTapGesture {
                appModel.selectTab(tab.id)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(tab.title))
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
            .onDrag {
                draggingTabID = tab.id
                return NSItemProvider(object: tab.id.uuidString as NSString)
            } preview: {
                tabDragPreview(tab)
            }
            .onDrop(
                of: [UTType.plainText],
                delegate: tabDropDelegate(for: tab)
            )
    }

    private func tabRowContent(
        tab: AppModel.RepoTab,
        isSelected: Bool,
        showsService: Bool
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "folder")
                .font(KnotTheme.Fonts.bodyMedium)
                .frame(width: 16)
            tabTitleBlock(
                tab: tab,
                isSelected: isSelected,
                showsService: showsService
            )
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func tabTitleBlock(
        tab: AppModel.RepoTab,
        isSelected: Bool,
        showsService: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            tabTitleText(tab.title, isSelected: isSelected)
            if showsService, let service = tab.serviceName {
                tabServiceText(service)
            }
        }
    }

    private func tabTitleText(_ title: String, isSelected: Bool) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private func tabServiceText(_ service: String) -> some View {
        Text(verbatim: service)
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
        TabDropDelegate(
            tabID: tab.id,
            rowHeight: tab.showsServiceName ? 42 : 30,
            onHover: { targetID, insertAfter in
                guard targetID != draggingTabID else {
                    dropTarget = nil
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
        var parts = [L10n.t("拖动可调整项目顺序")]
        if tab.showsServiceName, let service = tab.serviceName {
            parts.append(service)
        }
        parts.append(tab.url.path)
        return parts.joined(separator: " · ")
    }

    private func tabMenuGroups(for tab: AppModel.RepoTab) -> [KnotContextMenuGroup] {
        [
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
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(KnotTheme.Fonts.bodyMedium)
            Text(tab.title)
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
        guard let provider = providers.first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String,
                  let draggedID = UUID(uuidString: raw) else { return }
            Task { @MainActor in
                dropTarget = nil
                draggingTabID = nil
                guard draggedID != targetID,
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
