import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// Read-only project overview opened from the repository title in the toolbar.
/// It mirrors the branch-detail inspector: same card styling, scrim overlay and
/// compact-to-content growth while the local Git summary is being computed.
struct ProjectDetailSheet: View {
    @ObservedObject var model: RepoViewModel
    let state: RepoViewModel.ProjectDetailState
    let onClose: () -> Void

    static let contentWidth: CGFloat = 560
    static let contentHeight: CGFloat = 620
    static let compactHeight: CGFloat = 240
    static let errorHeight: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()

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

            Divider()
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
                Text(verbatim: model.repositoryName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                Text(verbatim: model.repositoryURL.path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.repositoryURL.path)
            }

            Spacer(minLength: 8)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KnotCircleButtonStyle(diameter: 24))
            .help(L10n.t("Close"))
        }
    }

    // MARK: - Loading

    private var loadingView: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(L10n.t("正在读取项目详情…"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("无法读取项目详情"))
                .font(.system(size: 12.5, weight: .semibold))
            Text(verbatim: message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.loadProjectDetail()
            } label: {
                Text(L10n.t("Retry"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
    }

    // MARK: - Content

    private var content: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                remoteSection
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
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    }
                    infoRow(label: L10n.t("远端地址")) {
                        Text(verbatim: SecretRedactor.redact(remoteURL))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(SecretRedactor.redact(remoteURL))
                    }
                    infoRow(label: L10n.t("仓库类型")) {
                        visibilityView
                    }
                } else {
                    Text(L10n.t("未配置远端"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var visibilityView: some View {
        if state.isLoadingVisibility {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(L10n.t("检测中…"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        } else {
            let presentation = visibilityPresentation
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: presentation.icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(presentation.color)
                    Text(verbatim: presentation.title)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(presentation.color)
                }
                if let noteKey = state.visibilityNoteKey, !noteKey.isEmpty {
                    Text(verbatim: L10n.t(noteKey))
                        .font(.system(size: 9.5))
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

    /// Mirrors GitHub's language bar: languages below 1% are grouped into
    /// "Other" instead of flooding the list with tiny entries.
    private struct DisplayLanguage: Identifiable {
        let name: String
        let bytes: Int
        let isOther: Bool
        var id: String { isOther ? "__other__" : name }
    }

    private func displayLanguages(
        _ languages: [RepositoryLanguage],
        total: Int
    ) -> [DisplayLanguage] {
        guard total > 0 else { return [] }
        let threshold = Double(total) * 0.01
        var major: [DisplayLanguage] = []
        var otherBytes = 0
        for language in languages {
            if Double(language.bytes) < threshold {
                otherBytes += language.bytes
            } else {
                major.append(DisplayLanguage(name: language.name, bytes: language.bytes, isOther: false))
            }
        }
        if otherBytes > 0 {
            major.append(DisplayLanguage(name: L10n.t("Other"), bytes: otherBytes, isOther: true))
        }
        return major
    }

    @ViewBuilder
    private var languageSection: some View {
        let languages = state.summary?.languages ?? []
        let total = max(state.summary?.totalLanguageBytes ?? 0, 1)
        let display = displayLanguages(languages, total: total)

        detailCard(icon: "chart.pie", title: L10n.t("语言占比")) {
            if display.isEmpty {
                Text(L10n.t("无法识别语言文件"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    GeometryReader { proxy in
                        HStack(spacing: 0) {
                            ForEach(display) { language in
                                Rectangle()
                                    .fill(languageColor(language.name))
                                    .frame(width: max(1, proxy.size.width * CGFloat(language.bytes) / CGFloat(total)))
                            }
                        }
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())

                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(display) { language in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(languageColor(language.name))
                                    .frame(width: 7, height: 7)
                                Text(verbatim: language.name)
                                    .font(.system(size: 10.5, weight: .medium))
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

                    Text(L10n.t("按 GitHub 风格统计代码文件大小（排除文档、配置与数据文件）"))
                        .font(.system(size: 9.5))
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
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                } else {
                    HStack(spacing: 8) {
                        Text(verbatim: L10n.tFormat("共 %d 位贡献者", contributors.count))
                            .font(.system(size: 10))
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
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(verbatim: L10n.tFormat("%d 次提交", contributor.commitCount))
                                        .font(.system(size: 9.5))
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
                .font(.system(size: 10))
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
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .frame(width: 14)
                Text(verbatim: title)
                    .font(.system(size: 11.5, weight: .semibold))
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
                .font(.system(size: 9.5))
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

    private func languageColor(_ name: String) -> Color {
        switch name.lowercased() {
        case "swift": return Color(red: 0.94, green: 0.32, blue: 0.22)
        case "objective-c": return Color(red: 0.26, green: 0.56, blue: 1.00)
        case "c": return Color(red: 0.34, green: 0.34, blue: 0.34)
        case "c++": return Color(red: 0.95, green: 0.29, blue: 0.49)
        case "java": return Color(red: 0.69, green: 0.45, blue: 0.10)
        case "kotlin": return Color(red: 0.66, green: 0.48, blue: 1.00)
        case "javascript": return Color(red: 0.95, green: 0.88, blue: 0.35)
        case "typescript": return Color(red: 0.19, green: 0.47, blue: 0.78)
        case "python": return Color(red: 0.21, green: 0.45, blue: 0.65)
        case "go": return Color(red: 0.00, green: 0.68, blue: 0.85)
        case "rust": return Color(red: 0.87, green: 0.65, blue: 0.52)
        case "ruby": return Color(red: 0.44, green: 0.08, blue: 0.09)
        case "php": return Color(red: 0.31, green: 0.36, blue: 0.58)
        case "c#": return Color(red: 0.09, green: 0.52, blue: 0.00)
        case "shell": return Color(red: 0.54, green: 0.88, blue: 0.32)
        case "html": return Color(red: 0.89, green: 0.30, blue: 0.15)
        case "css": return Color(red: 0.34, green: 0.24, blue: 0.49)
        case "vue": return Color(red: 0.25, green: 0.72, blue: 0.51)
        case "svelte": return Color(red: 1.00, green: 0.24, blue: 0.00)
        case "sql": return Color(red: 0.89, green: 0.55, blue: 0.00)
        case "markdown": return Color(red: 0.03, green: 0.25, blue: 0.63)
        case "json": return Color(red: 0.64, green: 0.56, blue: 0.28)
        case "yaml": return Color(red: 0.80, green: 0.09, blue: 0.12)
        case "xml", "property list": return Color(red: 0.00, green: 0.38, blue: 0.67)
        case "other", "其他": return Color(red: 0.55, green: 0.58, blue: 0.63)
        case "dockerfile": return Color(red: 0.22, green: 0.30, blue: 0.33)
        case "makefile": return Color(red: 0.26, green: 0.47, blue: 0.10)
        case "scala": return Color(red: 0.76, green: 0.18, blue: 0.25)
        case "groovy": return Color(red: 0.26, green: 0.60, blue: 0.72)
        case "dart": return Color(red: 0.00, green: 0.71, blue: 0.67)
        case "lua": return Color(red: 0.00, green: 0.00, blue: 0.50)
        case "perl": return Color(red: 0.01, green: 0.60, blue: 0.76)
        case "protocol buffer": return Color(red: 0.43, green: 0.30, blue: 0.07)
        default: return KnotTheme.Colors.nimbleGraphColor(AuthorBadgeStyle.index(for: name))
        }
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
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }
}
