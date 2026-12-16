import AppKit
import DesignSystem
import SwiftUI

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
    @State private var dragHoverTabID: UUID?
    @State private var isAddHovered = false
    @State private var languageRevision = 0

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
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(L10n.t("新建标签页"))
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isAddHovered ? KnotTheme.Colors.nimbleTextPrimary : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isAddHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isAddHovered = $0 }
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
                .font(.system(size: 11.5, weight: .semibold))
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
                    .font(.system(size: 11, weight: .medium))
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
            .background(rowBackground(isSelected: appModel.isShowingHome, isHovered: false))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t("进入软件首页"))
    }

    private func tabRow(_ tab: AppModel.RepoTab) -> some View {
        let isSelected = appModel.activeTabID == tab.id && !appModel.isShowingHome
        let isHovered = hoveredTabID == tab.id
        let isDropTarget = dragHoverTabID == tab.id

        return HStack(spacing: 7) {
            Image(systemName: "folder")
                .font(.system(size: 11, weight: .medium))
                .frame(width: 16)
            Text(tab.title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isSelected ? KnotTheme.Colors.nimbleTextPrimary : .secondary)
        .padding(.leading, 8)
        .padding(.trailing, 24)
        .frame(height: 30)
        .background(rowBackground(isSelected: isSelected, isHovered: isHovered || isDropTarget))
        .contentShape(Rectangle())
        .onTapGesture {
            appModel.selectTab(tab.id)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(tab.title))
        .overlay(alignment: .trailing) {
            if isHovered || isSelected {
                Button {
                    appModel.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("关闭标签页"))
                .padding(.trailing, 4)
            }
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleModified.opacity(0.65), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering in
            hoveredTabID = hovering ? tab.id : (hoveredTabID == tab.id ? nil : hoveredTabID)
        }
        .contextMenu {
            Button(L10n.t("在访达中显示")) {
                NSWorkspace.shared.activateFileViewerSelecting([tab.url])
            }
            Button(L10n.t("关闭标签页"), role: .destructive) {
                appModel.closeTab(tab.id)
            }
        }
        .help(L10n.t("拖动可调整项目顺序") + " · " + tab.url.path)
        .draggable(tab.id.uuidString) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 11, weight: .medium))
                Text(tab.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .dropDestination(for: String.self) { items, location in
            guard let raw = items.first,
                  let draggedID = UUID(uuidString: raw),
                  draggedID != tab.id else { return false }
            let targetIndex = appModel.tabs.firstIndex(where: { $0.id == tab.id }) ?? 0
            let insertIndex = location.y > 15 ? targetIndex + 1 : targetIndex
            appModel.moveTab(draggedID, to: insertIndex)
            dragHoverTabID = nil
            return true
        } isTargeted: { targeted in
            if targeted {
                dragHoverTabID = tab.id
            } else if dragHoverTabID == tab.id {
                dragHoverTabID = nil
            }
        }
    }

    private func rowBackground(isSelected: Bool, isHovered: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(
                isSelected
                    ? KnotTheme.Colors.nimbleListHighlight
                    : (isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
            )
    }
}
