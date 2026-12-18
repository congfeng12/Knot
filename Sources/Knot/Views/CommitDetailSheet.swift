import DesignSystem
import GitKit
import SwiftUI

private enum CommitStatisticCategory: String, Identifiable {
    case added
    case deleted
    case modified

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .added: return "新增文件"
        case .deleted: return "删除文件"
        case .modified: return "修改文件"
        }
    }

    func paths(from statistics: CommitStatistics?) -> [String] {
        guard let statistics else { return [] }
        switch self {
        case .added: return statistics.addedFilePaths
        case .deleted: return statistics.deletedFilePaths
        case .modified: return statistics.modifiedFilePaths
        }
    }
}

/// Read-only commit summary opened from History's context menu. It is the
/// commit-level counterpart of `BranchDetailSheet` and shows the branch the
/// commit was made on, author, time and file counts rather than the full diff.
struct CommitDetailSheet: View {
    @ObservedObject var model: RepoViewModel
    let state: RepoViewModel.CommitDetailState
    let onClose: () -> Void

    static let contentWidth: CGFloat = 520
    static let contentHeight: CGFloat = 460
    static let compactHeight: CGFloat = 250
    static let errorHeight: CGFloat = 286

    @State private var selectedCategory: CommitStatisticCategory?
    @AppStorage("settings.ai.commitDetailAssist") private var aiEnabled = false

    private var aiAssistActive: Bool {
        aiEnabled && aiAvailability.hasUsableKey
    }
    @StateObject private var assistant = AIAssistController()
    @ObservedObject private var aiAvailability = AIAssistAvailability.shared

    private var commit: Commit { state.commit }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 12)

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            Group {
                if state.isLoading {
                    loading
                } else if let error = state.error {
                    errorMessageView(error)
                } else {
                    content
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 12)

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            footer
                .padding(.top, 10)
        }
        .padding(18)
        .frame(width: Self.contentWidth, height: Self.contentHeight, alignment: .top)
        .background(KnotTheme.Colors.nimbleBackground)
        .onChange(of: state.id) { _, _ in
            selectedCategory = nil
            assistant.reset()
        }
        .onDisappear { assistant.reset() }
    }

    private func runAIAssist() {
        let commit = state.commit
        let originBranch = state.originBranch
        let statistics = state.statistics
        let repository = model.session.repository
        assistant.run {
            let files = try await repository.diff(commit: commit.oid)
            return AIPromptBuilder.commitDetailPrompt(
                commit: commit,
                originBranch: originBranch,
                statistics: statistics,
                files: files
            )
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                .frame(width: 28, height: 28)
                .background(
                    KnotTheme.Colors.nimbleModified.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(commit.subject.isEmpty ? L10n.t("(无提交信息)") : commit.subject)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(2)
                        .truncationMode(.tail)

                    if commit.isMerge {
                        Text("Merge")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(KnotTheme.Colors.nimbleGroupPurple)
                            .padding(.horizontal, 5)
                            .frame(height: 15)
                            .background(
                                Capsule()
                                    .fill(KnotTheme.Colors.nimbleGroupPurple.opacity(0.11))
                            )
                    }
                }

                Text(commit.shortOID)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            }

            Spacer(minLength: 8)
            AIStatusBadge(isEnabled: aiAssistActive)
        }
    }

    // MARK: - Content

    private var loading: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailLoadingCard(
                title: L10n.t("正在读取提交详情…"),
                detail: L10n.t("正在读取所属分支与文件统计")
            )
            Spacer(minLength: 0)
        }
        .transition(.opacity)
    }

    private var content: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                AIAssistSection(
                    isEnabled: aiAssistActive,
                    controller: assistant,
                    isReady: true,
                    actionTitle: L10n.t("生成 AI 总结"),
                    idleHint: L10n.t("由 AI 总结这次提交的目的、主要改动与潜在风险。"),
                    onRun: runAIAssist
                )
                summaryCard
                if let notice = state.notice, !notice.isEmpty {
                    noticeCard(notice)
                }
                if !commitBody.isEmpty {
                    bodyCard
                }
            }
        }
    }

    private var commitBody: String {
        commit.body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func noticeCard(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
            Text(verbatim: message)
                .font(.system(size: 10.5))
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                model.loadCommitDetail(commit)
            } label: {
                Text(L10n.t("Retry"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleGroupOrange.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleGroupOrange.opacity(0.22), lineWidth: 0.6)
        )
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            infoRow(label: L10n.t("提交 SHA")) {
                CommitSHAField(oid: commit.oid, fontSize: 10.5)
            }

            infoRow(label: L10n.t("父提交")) {
                if commit.parents.isEmpty {
                    Text(L10n.t("初始提交"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                } else {
                    HStack(spacing: 4) {
                        ForEach(commit.parents, id: \.self) { parent in
                            Text(verbatim: String(parent.prefix(7)))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .frame(height: 18)
                                .background(
                                    KnotTheme.Colors.nimbleControlFill,
                                    in: Capsule()
                                )
                                .help(parent)
                        }
                    }
                }
            }

            infoRow(label: L10n.t("所属分支")) {
                if let branch = state.originBranch, !branch.isEmpty {
                    HStack(alignment: .top, spacing: 4) {
                        Text(verbatim: branch)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                            .lineLimit(nil)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        CopyIconButton(text: branch, help: "复制分支名")
                    }
                } else {
                    Text(L10n.t("未找到提交所属的本地分支"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            infoRow(label: L10n.t("提交时间")) {
                Text(commit.authorDate, format: .dateTime
                    .year().month(.abbreviated).day()
                    .hour().minute().second())
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .lineLimit(1)
            }

            infoRow(label: L10n.t("操作人")) {
                HStack(spacing: 6) {
                    AuthorTag(
                        author: BranchAuthor(name: commit.authorName, email: commit.authorEmail)
                    )
                    if !commit.authorEmail.isEmpty {
                        Text(verbatim: commit.authorEmail)
                            .font(.system(size: 10))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(commit.authorEmail)
                    }
                }
            }

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            HStack(spacing: 8) {
                metricButton(
                    category: .added,
                    title: L10n.t("新增文件"),
                    value: state.statistics?.addedFiles,
                    color: KnotTheme.Colors.nimblePositive
                )
                metricButton(
                    category: .deleted,
                    title: L10n.t("删除文件"),
                    value: state.statistics?.deletedFiles,
                    color: KnotTheme.Colors.nimbleNegative
                )
                metricButton(
                    category: .modified,
                    title: L10n.t("修改文件"),
                    value: state.statistics?.modifiedFiles,
                    color: KnotTheme.Colors.nimbleGroupOrange
                )
            }

            HStack(spacing: 8) {
                lineMetric(
                    title: L10n.t("新增行"),
                    value: state.statistics?.linesAvailable == false ? nil : state.statistics?.addedLines,
                    color: KnotTheme.Colors.nimblePositive,
                    isTruncated: state.statistics?.linesTruncated ?? false
                )
                lineMetric(
                    title: L10n.t("修改行"),
                    value: state.statistics?.linesAvailable == false ? nil : state.statistics?.modifiedLines,
                    color: KnotTheme.Colors.nimbleGroupOrange,
                    isTruncated: state.statistics?.linesTruncated ?? false
                )
                lineMetric(
                    title: L10n.t("删除行"),
                    value: state.statistics?.linesAvailable == false ? nil : state.statistics?.deletedLines,
                    color: KnotTheme.Colors.nimbleNegative,
                    isTruncated: state.statistics?.linesTruncated ?? false
                )
            }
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

    private var bodyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t("提交说明"))
                .font(.system(size: 9.5))
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            Text(verbatim: commitBody)
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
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
                .frame(width: 62, alignment: .leading)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metricButton(
        category: CommitStatisticCategory,
        title: String,
        value: Int?,
        color: Color
    ) -> some View {
        let isSelected = selectedCategory == category
        let popoverSelection = Binding<CommitStatisticCategory?>(
            get: { selectedCategory == category ? category : nil },
            set: { newValue in
                if let newValue {
                    selectedCategory = newValue
                } else if selectedCategory == category {
                    selectedCategory = nil
                }
            }
        )
        return Button {
            selectedCategory = isSelected ? nil : category
        } label: {
            metric(
                title: title,
                value: value,
                color: color,
                isSelected: isSelected
            )
        }
        .buttonStyle(.plain)
        .popover(
            item: popoverSelection,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .bottom
        ) { selected in
            CommitStatisticsFilePopover(
                category: selected,
                paths: selected.paths(from: state.statistics)
            )
        }
        .help(L10n.t("查看文件列表"))
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: value.map(String.init) ?? "—"))
    }

    private func lineMetric(
        title: String,
        value: Int?,
        color: Color,
        isTruncated: Bool = false
    ) -> some View {
        let display = value.map { isTruncated ? "\($0)…" : String($0) } ?? "—"
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: display)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(verbatim: title)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            color.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }

    private func metric(
        title: String,
        value: Int?,
        color: Color,
        isSelected: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: value.map { String($0) } ?? "—")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(isSelected ? color : KnotTheme.Colors.nimbleTextTertiary)
            }
            Text(verbatim: title)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            color.opacity(isSelected ? 0.16 : 0.08),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isSelected ? color.opacity(0.50) : Color.clear,
                    lineWidth: 0.8
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func errorMessageView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: message)
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(L10n.t("Retry")) {
                model.loadCommitDetail(commit)
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
        }
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
    }

    private var footer: some View {
        HStack {
            Text(L10n.t("根据 Git 提交记录计算"))
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
            Spacer()
            Button(action: onClose) {
                Text(L10n.t("Close"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
        }
    }
}


/// Popover listing the files behind a commit statistic count.
private struct CommitStatisticsFilePopover: View {
    let category: CommitStatisticCategory
    let paths: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(verbatim: L10n.t(category.titleKey))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text(verbatim: "\(paths.count)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .frame(height: 15)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                Spacer(minLength: 0)
            }
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            if paths.isEmpty {
                Text(L10n.t("无文件"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
                            let displayPath = path.components(separatedBy: " → ").last ?? path
                            HStack(spacing: 6) {
                                FileTypeIcon(path: displayPath, size: 14)
                                Text(verbatim: path)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(path)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                            .frame(height: 24)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .background(KnotTheme.Colors.nimbleBackground)
    }
}
