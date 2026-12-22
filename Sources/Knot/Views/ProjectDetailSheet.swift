import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// Read-only project overview opened from the repository title in the toolbar.
/// It mirrors the branch-detail inspector: same card styling, scrim overlay and
/// compact-to-content growth while the local Git summary is being computed.
struct ProjectDetailSheet: View {
    let state: RepoViewModel.ProjectDetailState
    let onRetry: () -> Void
    let onClose: () -> Void

    @EnvironmentObject private var appModel: AppModel

    static let contentWidth: CGFloat = 560
    static let contentHeight: CGFloat = 620
    static let compactHeight: CGFloat = 240
    static let errorHeight: CGFloat = 320

    static func overlayHeight(for state: RepoViewModel.ProjectDetailState) -> CGFloat {
        if state.isLoadingSummary { return compactHeight }
        if state.summaryError != nil { return errorHeight }
        return contentHeight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            KnotDivider()

            Group {
                if state.isLoadingSummary {
                    loadingView
                } else if let error = state.summaryError {
                    errorView(error)
                } else {
                    content
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            KnotDivider()
            footer
        }
        .padding(20)
        .frame(width: Self.contentWidth, height: Self.contentHeight, alignment: .top)
        .background(KnotTheme.Colors.nimbleBackground)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleModified.opacity(0.12))
                    .frame(width: 32, height: 32)
                FolderGlyph(color: KnotTheme.Colors.nimbleModified)
                    .frame(width: 16, height: 16)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: state.repositoryName)
                        .font(KnotTheme.Fonts.sheetTitle)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                    if let service = state.repositoryServiceName,
                       service.caseInsensitiveCompare(state.repositoryName) != .orderedSame {
                        Text(verbatim: service)
                            .font(KnotTheme.Fonts.footnoteMedium)
                            .foregroundStyle(KnotTheme.Colors.nimbleModified)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(
                                KnotTheme.Colors.nimbleModified.opacity(0.10),
                                in: Capsule()
                            )
                            .help(L10n.t("原服务名称"))
                    }
                }
                Text(verbatim: state.repositoryURL.path)
                    .font(KnotTheme.Fonts.smallMono)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(state.repositoryURL.path)
            }

            Spacer(minLength: 8)
        }
    }

    // MARK: - Loading

    private var loadingView: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailLoadingCard(
                title: L10n.t("正在读取项目详情…"),
                detail: L10n.t("正在统计贡献者与语言占比")
            )
            Spacer(minLength: 0)
        }
        .transition(.opacity)
    }

    private func errorView(_ message: String) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            KnotErrorCard(
                title: L10n.t("无法读取项目详情"),
                message: message,
                retryTitle: L10n.t("Retry")
            ) {
                onRetry()
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Content

    private var content: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                remoteSection
                worktreeSection
                languageSection
                contributorSection
            }
            .padding(.bottom, 2)
        }
    }

    private var remoteSection: some View {
        detailCard(icon: "network", title: L10n.t("远端仓库")) {
            VStack(alignment: .leading, spacing: 8) {
                if let remoteURL = state.remoteURL, !remoteURL.isEmpty {
                    infoRow(label: L10n.t("远端名称")) {
                        Text(verbatim: state.remoteName ?? "origin")
                            .font(KnotTheme.Fonts.smallMono)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    }
                    infoRow(label: L10n.t("远端地址")) {
                        Text(verbatim: remoteURL)
                            .font(KnotTheme.Fonts.footnoteMono)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(remoteURL)
                    }
                    infoRow(label: L10n.t("仓库类型")) {
                        visibilityView
                    }
                } else {
                    Text(L10n.t("未配置远端"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var visibilityView: some View {
        if state.isLoadingVisibility {
            HStack(spacing: 8) {
                DetailLoadingProgressBar()
                    .frame(width: 96)
                Text(L10n.t("检测中…"))
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(.secondary)
            }
        } else {
            let presentation = visibilityPresentation
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: presentation.icon)
                        .font(KnotTheme.Fonts.footnoteSemibold)
                        .foregroundStyle(presentation.color)
                    Text(verbatim: presentation.title)
                        .font(KnotTheme.Fonts.smallMedium)
                        .foregroundStyle(presentation.color)
                }
                if let noteKey = state.visibilityNoteKey, !noteKey.isEmpty {
                    Text(verbatim: L10n.t(noteKey))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var visibilityPresentation: (title: String, icon: String, color: Color) {
        switch state.visibility {
        case .publicRepo:
            return (L10n.t("公共仓库"), "globe", KnotTheme.Colors.nimblePositive)
        case .privateRepo:
            return (L10n.t("私有仓库"), "lock.fill", KnotTheme.Colors.nimbleGroupOrange)
        case .unknown, .none:
            return (L10n.t("无法判断"), "questionmark.circle", Color(nsColor: .secondaryLabelColor))
        }
    }

    @ViewBuilder
    private var worktreeSection: some View {
        if let model = appModel.activeModel(matching: state.repositoryURL) {
            detailCard(icon: WorktreeProjectGrouping.systemImage, title: L10n.t("工作树")) {
                VStack(alignment: .leading, spacing: 8) {
                    infoRow(label: L10n.t("当前工作区")) {
                        Text(model.isLinkedWorktree ? L10n.t("Linked 工作树") : L10n.t("主工作区"))
                            .font(KnotTheme.Fonts.bodyLarge)
                            .foregroundStyle(
                                model.isLinkedWorktree
                                    ? KnotTheme.Colors.nimbleModified
                                    : KnotTheme.Colors.nimblePositive
                            )
                    }
                    if let main = model.worktrees.first(where: \.isMain) {
                        infoRow(label: L10n.t("主工作区路径")) {
                            Text(verbatim: main.path)
                                .font(KnotTheme.Fonts.footnoteMono)
                                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .help(main.path)
                        }
                    }
                    infoRow(label: L10n.t("工作树数量")) {
                        Text(verbatim: model.isLoadingWorktrees && model.worktrees.isEmpty
                            ? L10n.t("读取中…")
                            : L10n.tFormat("%d 个", model.worktrees.count))
                            .font(KnotTheme.Fonts.bodyLarge)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button(L10n.t("管理工作树…")) {
                            onClose()
                            DispatchQueue.main.async {
                                appModel.presentWorktreeSheet()
                            }
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var languageSection: some View {
        let languages = state.summary?.languages ?? []
        let total = max(state.summary?.totalLanguageBytes ?? 0, 1)

        detailCard(icon: "chart.pie", title: L10n.t("语言占比")) {
            if languages.isEmpty {
                Text(L10n.t("无法识别语言文件"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    GeometryReader { proxy in
                        HStack(spacing: 0) {
                            ForEach(languages) { language in
                                Rectangle()
                                    .fill(KnotTheme.Colors.languageColor(language.name))
                                    .frame(width: max(1, proxy.size.width * CGFloat(language.bytes) / CGFloat(total)))
                            }
                        }
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())

                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(languages) { language in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(KnotTheme.Colors.languageColor(language.name))
                                    .frame(width: 7, height: 7)
                                Text(verbatim: language.name)
                                    .font(KnotTheme.Fonts.smallMedium)
                                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(verbatim: percentage(language.bytes, total: total))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                    .monospacedDigit()
                            }
                        }
                    }

                    Text(L10n.t("按已识别代码文件大小统计"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var contributorSection: some View {
        let contributors = state.summary?.contributors ?? []
        return detailCard(icon: "person.2", title: L10n.t("贡献者")) {
            VStack(alignment: .leading, spacing: 8) {
                if contributors.isEmpty {
                    Text(L10n.t("暂无提交记录"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                } else {
                    HStack(spacing: 8) {
                        Text(verbatim: L10n.tFormat("共 %d 位贡献者", contributors.count))
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(.tertiary)
                        Spacer(minLength: 8)
                    }

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(minimum: 140), spacing: 8, alignment: .leading),
                            GridItem(.flexible(minimum: 140), spacing: 8, alignment: .leading),
                        ],
                        alignment: .leading,
                        spacing: 6
                    ) {
                        ForEach(contributors) { contributor in
                            HStack(spacing: 7) {
                                ContributorAvatar(contributor: contributor)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: contributor.displayName)
                                        .font(KnotTheme.Fonts.bodyLargeMedium)
                                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(verbatim: L10n.tFormat("%d 次提交", contributor.commitCount))
                                        .font(KnotTheme.Fonts.caption)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .help(contributor.email.isEmpty ? contributor.displayName : contributor.email)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Text(L10n.t("根据 Git 历史统计"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
            Spacer()
            Button(action: onClose) {
                Text(L10n.t("Close"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Building blocks

    private func detailCard<Content: View>(
        icon: String,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(KnotTheme.Fonts.bodySemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .frame(width: 14)
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.bodyLargeSemibold)
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.7)
        )
    }

    private func infoRow<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                .frame(width: 58, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func percentage(_ bytes: Int, total: Int) -> String {
        guard total > 0 else { return "0%" }
        let value = Double(bytes) / Double(total) * 100
        if value > 0, value < 0.1 {
            return String(format: "%.2f%%", value)
        }
        return String(format: "%.1f%%", value)
    }


}

/// Initials avatar with a stable per-contributor tint, matching the author
/// capsules used in History and branch details.
private struct ContributorAvatar: View {
    let contributor: RepositoryContributor
    @Environment(\.colorScheme) private var colorScheme

    private var initials: String {
        let display = contributor.displayName
        let parts = display.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
        if parts.count >= 2 {
            return parts.prefix(2).map { String($0.prefix(1)) }.joined().uppercased()
        }
        return String(display.prefix(2)).uppercased()
    }

    var body: some View {
        let identity = contributor.email.isEmpty ? contributor.displayName : contributor.email
        let tint = AuthorBadgeStyle.color(for: identity, dark: colorScheme == .dark)
        return ZStack {
            Circle().fill(tint.opacity(0.16))
            Text(verbatim: initials)
                .font(KnotTheme.Fonts.microSemibold)
                .foregroundStyle(tint)
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }
}
