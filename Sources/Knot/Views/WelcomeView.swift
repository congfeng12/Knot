import AppKit
import DesignSystem
import SwiftUI

/// Nimble's Startup window: a repository sidebar, a grid/list of recent
/// repositories and a footer with the three ways to add a repository.
///
/// The window is shown whenever no repository is open; opening one swaps the
/// root view to `RepoView` without a second window.
struct WelcomeView: View {
    @EnvironmentObject private var appModel: AppModel
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @State private var isList = false
    @State private var missingRecentURLPaths: Set<String> = []
    @State private var appeared = false
    @State private var isSelecting = false
    @State private var selectedURLs: Set<URL> = []

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    private let sidebarWidth: CGFloat = 220

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: sidebarWidth)
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(width: 1)
            detail
        }
        .background(KnotTheme.Colors.nimbleBackground)
        .opacity(appeared ? 1 : 0)
        .environment(\.locale, appLocale)
        .onAppear {
            KnotMotion.withMotion(KnotMotion.panel) { appeared = true }
        }
        .onChange(of: appModel.recentRepositories) { _, newValue in
            selectedURLs.formIntersection(Set(newValue))
            if newValue.isEmpty {
                isSelecting = false
            }
        }
        .task(id: appModel.recentRepositories) {
            let urls = appModel.recentRepositories
            let missing = await Task.detached(priority: .utility) { () -> Set<String> in
                Set(urls.filter { !FileManager.default.fileExists(atPath: $0.path) }.map(\.path))
            }.value
            guard !Task.isCancelled else { return }
            missingRecentURLPaths = missing
        }
    }

    /// Keeps hover state inside each recent-project row so moving the pointer
    /// across the grid does not rebuild the whole welcome screen.
    private struct WelcomeHoverContainer<Content: View>: View {
        let content: (Bool) -> Content
        @State private var isHovered = false

        init(@ViewBuilder content: @escaping (Bool) -> Content) {
            self.content = content
        }

        var body: some View {
            content(isHovered).onHover { isHovered = $0 }
                .knotHoverAnimation(isHovered)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("Repositories")
                    .font(KnotTheme.Fonts.bodyLargeSemibold)
                    .foregroundStyle(.secondary)
                Spacer()
                if !appModel.recentRepositories.isEmpty {
                    if isSelecting, !selectedURLs.isEmpty {
                        Button {
                            deleteSelected()
                        } label: {
                            Image(systemName: "trash")
                                .font(KnotTheme.Fonts.footnoteSemibold)
                                .foregroundStyle(KnotTheme.Colors.actionDestructive)
                                .frame(width: 20, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("从列表中移除所选"))
                    }
                    Button {
                        toggleSelectionMode()
                    } label: {
                        Text(L10n.t(isSelecting ? "Done" : "多选"))
                            .font(KnotTheme.Fonts.smallMedium)
                            .foregroundStyle(
                                isSelecting ? KnotTheme.Colors.nimbleModified : .secondary
                            )
                            .padding(.horizontal, 6)
                            .frame(height: 20)
                            .background(
                                Capsule().fill(
                                    isSelecting
                                        ? KnotTheme.Colors.nimbleModified.opacity(0.12)
                                        : Color.clear
                                )
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("多选项目"))
                }
                Button {
                    appModel.chooseRepository()
                } label: {
                    Image(systemName: "plus")
                        .font(KnotTheme.Fonts.footnoteSemibold)
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open repository")
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 8)

            if appModel.recentRepositories.isEmpty {
                Text("No repositories yet")
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(appModel.recentRepositories, id: \.self) { url in
                            sidebarRow(url)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
            }

            Spacer(minLength: 0)

            Button {
                appModel.chooseNewRepositoryLocation()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                        .font(KnotTheme.Fonts.body)
                    Text("New repository")
                        .font(KnotTheme.Fonts.bodyLarge)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                appModel.showSettings = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                        .font(KnotTheme.Fonts.body)
                    Text(L10n.t("设置"))
                        .font(KnotTheme.Fonts.bodyLarge)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("打开设置"))
            .padding(.bottom, 8)
        }
        .background(KnotTheme.Colors.nimbleBranchColumn)
    }

    private func isMissing(_ url: URL) -> Bool {
        missingRecentURLPaths.contains(url.path)
    }

    private func repoSubtitle(_ url: URL) -> String {
        let parent = url.deletingLastPathComponent().path
        let folder = url.lastPathComponent
        if isMissing(url) {
            return L10n.t("已移动或缺失") + " · " + parent
        }
        if let remark = appModel.projectRemark(for: url),
           !folder.isEmpty,
           remark.caseInsensitiveCompare(folder) != .orderedSame {
            return "\(folder) · \(parent)"
        }
        return parent
    }

    private func recentContextMenu(for url: URL) -> [KnotContextMenuGroup] {
        let remark = appModel.projectRemark(for: url)
        let remarkTitle = remark == nil ? L10n.t("设置备注名…") : L10n.t("修改备注名…")
        var projectItems = [
            KnotContextMenuItem(L10n.t("查看项目详情"), systemImage: "info.circle") {
                appModel.showRecentProjectDetail(at: url)
            },
            KnotContextMenuItem(remarkTitle, systemImage: "square.and.pencil") {
                appModel.beginEditingProjectRemark(for: url)
            },
        ]
        if remark != nil {
            projectItems.append(
                KnotContextMenuItem(L10n.t("清除备注名"), systemImage: "xmark.circle") {
                    appModel.clearProjectRemark(for: url)
                }
            )
        }
        return [
            KnotContextMenuGroup(projectItems),
            KnotContextMenuGroup([
                KnotContextMenuItem(L10n.t("Open in Finder"), systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            ]),
            KnotContextMenuGroup([
                KnotContextMenuItem(
                    L10n.t("Remove from list"),
                    systemImage: "trash",
                    role: .destructive
                ) {
                    appModel.removeRecent(url)
                }
            ])
        ]
    }

    private func sidebarRow(_ url: URL) -> some View {
        let isSelected = selectedURLs.contains(url)
        return WelcomeHoverContainer { isHovered in
            Button {
                handleRowClick(url)
            } label: {
                HStack(spacing: 7) {
                    if isSelecting {
                        SelectionCheckbox(isOn: isSelected, size: 15)
                    }
                    FolderGlyph(color: Color(nsColor: .secondaryLabelColor))
                        .frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: appModel.projectDisplayTitle(for: url))
                            .font(KnotTheme.Fonts.calloutLargeMedium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(repoSubtitle(url))
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(isMissing(url) ? AnyShapeStyle(KnotTheme.Colors.nimbleNegative.opacity(0.8)) : AnyShapeStyle(.tertiary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 2)
                }
                .padding(.horizontal, 8)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isSelected
                                ? KnotTheme.Colors.nimbleModified.opacity(0.12)
                                : (isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .knotContextMenu(recentContextMenu(for: url))
        }
    }

    // MARK: - Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            HStack(spacing: 8) {
                Text("Recent")
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(.secondary)
                if isSelecting {
                    Text(L10n.tFormat("已选择 %d 个", selectedURLs.count))
                        .font(KnotTheme.Fonts.smallMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                }
                Spacer()
                if !appModel.recentRepositories.isEmpty {
                    if isSelecting {
                        Button {
                            deleteSelected()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "trash")
                                    .font(KnotTheme.Fonts.footnoteSemibold)
                                Text(L10n.tFormat("移除所选 %d", selectedURLs.count))
                                    .font(KnotTheme.Fonts.bodyMedium)
                                    .lineLimit(1)
                            }
                            .foregroundStyle(
                                selectedURLs.isEmpty
                                    ? KnotTheme.Colors.nimbleTextTertiary
                                    : KnotTheme.Colors.actionDestructive
                            )
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(
                                Capsule().fill(
                                    selectedURLs.isEmpty
                                        ? KnotTheme.Colors.nimbleControlFill
                                        : KnotTheme.Colors.actionDestructive.opacity(0.10)
                                )
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(selectedURLs.isEmpty)
                        .help(L10n.t("从列表中移除所选"))
                        Button {
                            toggleSelectionMode()
                        } label: {
                            Text(L10n.t("Done"))
                                .font(KnotTheme.Fonts.bodyMedium)
                                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                .padding(.horizontal, 9)
                                .frame(height: 24)
                                .background(Capsule().fill(KnotTheme.Colors.nimbleControlFill))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            toggleSelectionMode()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle")
                                    .font(KnotTheme.Fonts.footnoteSemibold)
                                Text(L10n.t("多选"))
                                    .font(KnotTheme.Fonts.bodyMedium)
                            }
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Capsule().fill(KnotTheme.Colors.nimbleCardBackground))
                            .overlay(
                                Capsule().strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("多选项目"))
                    }
                }
                listToggle
            }
            .padding(.horizontal, 36)
            .padding(.top, 26)
            .padding(.bottom, 10)

            ScrollView {
                if isList {
                    LazyVStack(spacing: 6) {
                        ForEach(appModel.recentRepositories, id: \.self) { url in
                            listRow(url)
                        }
                        addRepositoryRow
                    }
                    .padding(.horizontal, 36)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 210, maximum: 280), spacing: 12)],
                        alignment: .leading,
                        spacing: 12
                    ) {
                        ForEach(appModel.recentRepositories, id: \.self) { url in
                            tile(url)
                        }
                        addTile
                    }
                    .padding(.horizontal, 36)
                }
            }
            .padding(.bottom, 8)

            if !appModel.gitAvailable {
                gitBanner
                    .padding(.horizontal, 36)
                    .padding(.bottom, 10)
            }

            footer
        }
        .background(KnotTheme.Colors.nimbleBackground)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Welcome to Knot")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    Text("Native, fast and open-source Git for macOS")
                        .font(KnotTheme.Fonts.calloutLarge)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 42)
    }

    private var listToggle: some View {
        KnotSegmentedControl(
            options: [
                KnotSegmentedOption(
                    value: false,
                    systemImage: "square.grid.2x2",
                    help: L10n.t("网格视图")
                ),
                KnotSegmentedOption(
                    value: true,
                    systemImage: "list.bullet",
                    help: L10n.t("列表视图")
                )
            ],
            selection: $isList,
            fontSize: 10.5,
            horizontalPadding: 0,
            iconOnlyWidth: 30
        )
    }

    private func tile(_ url: URL) -> some View {
        let isSelected = selectedURLs.contains(url)
        return WelcomeHoverContainer { isHovered in
            Button {
                handleRowClick(url)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    repoIcon(url)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: appModel.projectDisplayTitle(for: url))
                            .font(KnotTheme.Fonts.title)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(repoSubtitle(url))
                            .font(KnotTheme.Fonts.small)
                            .foregroundStyle(isMissing(url) ? AnyShapeStyle(KnotTheme.Colors.nimbleNegative.opacity(0.8)) : AnyShapeStyle(.tertiary))
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    Spacer(minLength: 0)
                    if isSelecting {
                        SelectionCheckbox(isOn: isSelected, size: 15)
                    }
                }
                .padding(14)
                .frame(height: 94)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isSelected
                        ? KnotTheme.Colors.nimbleModified.opacity(0.08)
                        : KnotTheme.Colors.nimbleCardBackground,
                    in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? KnotTheme.Colors.nimbleModified.opacity(0.45)
                                : (isHovered
                                    ? KnotTheme.Colors.nimbleTextTertiary.opacity(0.5)
                                    : KnotTheme.Colors.nimbleCardBorder),
                            lineWidth: isSelected ? 1.2 : 0.6
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous))
            }
            .buttonStyle(.plain)
            .knotHoverAnimation(isHovered)
            .knotContextMenu(recentContextMenu(for: url))
        }
    }

    private func listRow(_ url: URL) -> some View {
        let isSelected = selectedURLs.contains(url)
        return WelcomeHoverContainer { isHovered in
            Button {
                handleRowClick(url)
            } label: {
                HStack(spacing: 10) {
                    if isSelecting {
                        SelectionCheckbox(isOn: isSelected, size: 15)
                    }
                    repoIcon(url)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: appModel.projectDisplayTitle(for: url))
                            .font(KnotTheme.Fonts.calloutLargeMedium)
                        Text(repoSubtitle(url))
                            .font(KnotTheme.Fonts.small)
                            .foregroundStyle(isMissing(url) ? AnyShapeStyle(KnotTheme.Colors.nimbleNegative.opacity(0.8)) : AnyShapeStyle(.tertiary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if !isSelecting {
                        Image(systemName: "chevron.right")
                            .font(KnotTheme.Fonts.microSemibold)
                            .foregroundStyle(isHovered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary))
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 52)
                .background(
                    isSelected
                        ? KnotTheme.Colors.nimbleModified.opacity(0.08)
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : KnotTheme.Colors.nimbleCardBackground),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? KnotTheme.Colors.nimbleModified.opacity(0.45)
                                : (isHovered
                                    ? KnotTheme.Colors.nimbleTextTertiary.opacity(0.5)
                                    : KnotTheme.Colors.nimbleCardBorder)
                        )
                )
                .shadow(color: isHovered ? KnotTheme.Elevation.hoverCardShadow : .clear, radius: KnotTheme.Elevation.hoverCardRadius, y: KnotTheme.Elevation.hoverCardY)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .knotHoverAnimation(isHovered)
            .knotContextMenu(recentContextMenu(for: url))
        }
    }

    // MARK: - Multi-selection

    private func handleRowClick(_ url: URL) {
        if isSelecting {
            toggleSelection(url)
        } else {
            Task { await appModel.openRepository(at: url) }
        }
    }

    private func toggleSelection(_ url: URL) {
        if selectedURLs.contains(url) {
            selectedURLs.remove(url)
        } else {
            selectedURLs.insert(url)
        }
    }

    private func toggleSelectionMode() {
        isSelecting.toggle()
        if !isSelecting {
            selectedURLs.removeAll()
        }
    }

    private func deleteSelected() {
        guard !selectedURLs.isEmpty else { return }
        appModel.removeRecents(Array(selectedURLs))
        selectedURLs.removeAll()
        if appModel.recentRepositories.isEmpty {
            isSelecting = false
        }
    }

    private var addTile: some View {
        Button {
            appModel.chooseRepository()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(KnotTheme.Fonts.sheetTitleMedium)
                Text("Open repository")
                    .font(KnotTheme.Fonts.callout)
            }
            .foregroundStyle(.secondary)
            .frame(height: 94)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleCardBackground.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .contentShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var addRepositoryRow: some View {
        Button {
            appModel.chooseRepository()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(KnotTheme.Fonts.bodyMedium)
                Text("Open another repository")
                    .font(KnotTheme.Fonts.callout)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.7), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func repoIcon(_ url: URL) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(KnotTheme.Colors.nimbleNeutralFill)
            Text(String(url.lastPathComponent.prefix(2)).uppercased())
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
        }
        .frame(width: 38, height: 38)
    }

    private var gitBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(KnotTheme.Fonts.bodySemibold)
                .foregroundStyle(KnotTheme.Colors.actionDestructive)
            Text(L10n.t("GitNotAvailable"))
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button {
                Task { await appModel.bootstrap(force: true) }
            } label: {
                Text(L10n.t("Retry"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            KnotTheme.Colors.actionDestructive.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.actionDestructive.opacity(0.22), lineWidth: 0.7)
        )
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
            HStack(spacing: 10) {
                Button {
                    appModel.chooseRepository()
                } label: {
                    Label("Open…", systemImage: "folder")
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .large))

                Button {
                    appModel.showCloneSheet = true
                } label: {
                    Label("Clone…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .large))

                Button {
                    appModel.chooseNewRepositoryLocation()
                } label: {
                    Label("New…", systemImage: "plus.rectangle.on.folder")
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .large))

                Spacer()

                if appModel.isWorking {
                    ProgressView()
                        .controlSize(.small)
                }

                HStack(spacing: 5) {
                    Image(systemName: "terminal")
                    Text(appModel.gitExecutablePath)
                    if !appModel.gitVersion.isEmpty {
                        Text("· \(appModel.gitVersion)")
                    }
                }
                .font(KnotTheme.Fonts.small)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
            .padding(.horizontal, 36)
            .frame(height: 60)
        }
    }
}
