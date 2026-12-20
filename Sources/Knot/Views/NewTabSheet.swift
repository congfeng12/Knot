import AppKit
import DesignSystem
import SwiftUI

/// New-tab chooser.
///
/// The first choice is always a project Knot already knows about: an open tab
/// or a recent repository. Opening a folder picker is the explicit last step,
/// not the default, so a new tab rarely starts with a modal file browser.
struct NewTabSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @State private var hoveredPath: String?
    @State private var normalizedPaths: [URL: String] = [:]

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    private var openTabs: [AppModel.RepoTab] {
        appModel.tabs
    }

    private var recentProjects: [URL] {
        let openPaths = Set(openTabs.map { normalizedPath($0.url) })
        return appModel.recentRepositories.filter {
            !openPaths.contains(normalizedPath($0))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !openTabs.isEmpty {
                        section(title: "已打开的项目") {
                            ForEach(openTabs) { tab in
                                projectRow(
                                    url: tab.url,
                                    subtitle: tab.url.path,
                                    isOpen: true
                                ) {
                                    appModel.showNewTabSheet = false
                                    appModel.selectTab(tab.id)
                                }
                            }
                        }
                    }

                    if !recentProjects.isEmpty {
                        section(title: "最近打开") {
                            ForEach(recentProjects, id: \.self) { url in
                                projectRow(
                                    url: url,
                                    subtitle: url.deletingLastPathComponent().path,
                                    isOpen: false
                                ) {
                                    open(url)
                                }
                            }
                        }
                    }

                    if openTabs.isEmpty && recentProjects.isEmpty {
                        emptyState
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .scrollIndicators(.never)
            .task(id: pathResolutionKey) {
                let urls = openTabs.map(\.url) + appModel.recentRepositories
                let resolved = await Task.detached(priority: .utility) {
                    var map: [URL: String] = [:]
                    map.reserveCapacity(urls.count)
                    for url in urls {
                        map[url] = url.resolvingSymlinksInPath().standardizedFileURL.path
                    }
                    return map
                }.value
                guard !Task.isCancelled else { return }
                normalizedPaths = resolved
            }

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            footer
        }
        .frame(width: 480, height: 430)
        .background(KnotTheme.Colors.nimbleBackground)
        .environment(\.locale, appLocale)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("新建标签页"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text(L10n.t("选择一个已打开或最近使用过的项目，也可以打开新的项目。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button {
                appModel.showNewTabSheet = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(KnotCircleButtonStyle(diameter: 22))
            .accessibilityLabel(Text(L10n.t("Close")))
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private func section<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t(title))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
            VStack(spacing: 4) {
                content()
            }
        }
    }

    private func projectRow(
        url: URL,
        subtitle: String,
        isOpen: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let path = normalizedPath(url)
        let isHovered = hoveredPath == path

        return Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isHovered ? KnotTheme.Colors.actionPrimary : .secondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(url.lastPathComponent)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                            .lineLimit(1)
                        if isOpen {
                            Text(L10n.t("已打开"))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(KnotTheme.Colors.nimblePositive)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(KnotTheme.Colors.nimblePositive.opacity(0.10))
                                )
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                if isHovered {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? KnotTheme.Colors.nimbleHoverFill : KnotTheme.Colors.nimbleCardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isHovered ? KnotTheme.Colors.nimbleTextTertiary.opacity(0.5) : KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredPath = hovering ? path : (hoveredPath == path ? nil : hoveredPath)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
            Text(L10n.t("还没有最近打开的项目"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.t("打开一个新项目后，它会出现在这里。"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button {
                appModel.chooseRepositoryFromNewTab()
            } label: {
                Label {
                    Text(L10n.t("打开新项目…"))
                } icon: {
                    Image(systemName: "folder.badge.plus")
                }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))

            Spacer(minLength: 0)

            Button {
                appModel.showNewTabSheet = false
            } label: {
                Text(L10n.t("取消"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func open(_ url: URL) {
        appModel.showNewTabSheet = false
        Task { await appModel.openRepository(at: url) }
    }

    private var pathResolutionKey: String {
        (openTabs.map(\.url.path) + appModel.recentRepositories.map(\.path)).joined(separator: "\n")
    }

    private func normalizedPath(_ url: URL) -> String {
        // 不在 body/hover 中同步解析 symlink；缓存由 .task 在后台填充。
        normalizedPaths[url] ?? url.standardizedFileURL.path
    }
}