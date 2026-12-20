import AppKit
import DesignSystem
import GitKit
import SwiftUI

/// Read-only branch relationship sheet opened from a branch's context menu.
/// It explains where the branch came from and which branches it merged with,
/// using only Git history; nothing here changes the work tree or refs.
///
/// The view is always laid out at its full height. While Git is still working
/// the hosting sheet window is clipped to a compact height, so the window can
/// grow smoothly instead of SwiftUI resizing (and re-presenting) the sheet when
/// the content changes height.
struct BranchDetailSheet: View {
    @ObservedObject var model: RepoViewModel
    /// Called by the header/footer buttons. The sheet is presented in a plain
    /// AppKit sheet window, so there is no SwiftUI `dismiss` environment here.
    var onClose: () -> Void
    /// Reports the window height this state wants. The AppKit presenter owns
    /// the actual window and animates between the compact and full heights.
    var onPreferredHeightChange: ((CGFloat) -> Void)? = nil

    static let contentWidth: CGFloat = 540
    static let contentHeight: CGFloat = 620
    static let compactHeight: CGFloat = 264
    static let errorHeight: CGFloat = 360

    @State private var copiedBranchName: String?
    @State private var expandedStatistic: RemoteStatisticKind?
    @AppStorage("settings.ai.branchDetailAssist") private var aiEnabled = false

    private var aiAssistActive: Bool {
        aiEnabled && aiAvailability.hasUsableKey
    }
    @StateObject private var assistant = AIAssistController()
    @ObservedObject private var aiAvailability = AIAssistAvailability.shared

    private enum RemoteStatisticKind: String, Identifiable {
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

        func paths(from statistics: BranchStatistics) -> [String] {
            switch self {
            case .added: return statistics.addedFilePaths
            case .deleted: return statistics.deletedFilePaths
            case .modified: return statistics.modifiedFilePaths
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()

            Group {
                if let state = model.branchDetailState {
                    if state.isLoading {
                        loadingView(state)
                    } else if let error = state.error {
                        errorView(error)
                    } else if let details = state.details {
                        detailContent(details)
                    } else {
                        loadingView(state)
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()
            footer
        }
        .padding(20)
        .frame(width: Self.contentWidth, height: Self.contentHeight, alignment: .top)
        .background(KnotTheme.Colors.nimbleBackground)
        .onAppear { reportPreferredHeight() }
        .onChange(of: model.branchDetailState?.isLoading) { _, _ in
            reportPreferredHeight()
        }
        .onChange(of: model.branchDetailState?.id) { _, _ in
            expandedStatistic = nil
            assistant.reset()
        }
        .onDisappear { assistant.reset() }
    }

    private func reportPreferredHeight() {
        guard let state = model.branchDetailState else { return }
        let height: CGFloat
        if state.isLoading {
            height = Self.compactHeight
        } else if state.error != nil {
            height = Self.errorHeight
        } else {
            height = Self.contentHeight
        }
        onPreferredHeightChange?(height)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleModified.opacity(0.12))
                    .frame(width: 32, height: 32)
                BranchGlyph(color: KnotTheme.Colors.nimbleModified)
                    .frame(width: 16, height: 16)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(verbatim: model.branchDetailState?.branchName ?? L10n.t("分支详情"))
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if model.branchDetailState?.isCurrent == true {
                        Text(L10n.t("当前分支"))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(KnotTheme.Colors.nimbleModified)
                            .padding(.horizontal, 6)
                            .frame(height: 17)
                            .background(
                                KnotTheme.Colors.nimbleModified.opacity(0.10),
                                in: Capsule()
                            )
                    }
                }

                subtitle
            }

            Spacer(minLength: 8)
            AIStatusBadge(isEnabled: aiAssistActive)
        }
    }

    @ViewBuilder
    private var subtitle: some View {
        if let state = model.branchDetailState {
            if let details = state.details {
                let subject = details.tipSubject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                Text(verbatim: subject.isEmpty
                    ? shortOID(details.tipOID)
                    : "\(shortOID(details.tipOID)) · \(subject)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if state.isLoading {
                Text(verbatim: phaseTitle(state.phase))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.t("读取分支信息"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        } else {
            Text(L10n.t("读取分支信息"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Loading

    private func loadingView(_ state: RepoViewModel.BranchDetailState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            progressCard(state)
            Text(L10n.t("分支合并较多时，这一步可能需要几秒。"))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .transition(.opacity)
    }

    private func progressCard(_ state: RepoViewModel.BranchDetailState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(verbatim: phaseTitle(state.phase))
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 8)
                Text(verbatim: "\(Int((state.progress * 100).rounded()))%")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            DetailLoadingProgressBar(progress: state.progress)

            HStack(spacing: 6) {
                Circle()
                    .fill(KnotTheme.Colors.nimbleModified)
                    .frame(width: 5, height: 5)
                Text(L10n.t("正在读取 Git 合并记录"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.7)
        )
    }

    private func phaseTitle(_ phase: BranchDetailProgress.Phase) -> String {
        switch phase {
        case .readingTip: return L10n.t("读取分支信息")
        case .origin: return L10n.t("推断分支切出点")
        case .remoteOrigin: return L10n.t("对比远端分支")
        case .statistics: return L10n.t("统计远端分支变更")
        case .mergedIn: return L10n.t("整理被合并的分支")
        case .mergedInto: return L10n.t("整理合并去向")
        case .finished: return L10n.t("读取完成")
        }
    }

    // MARK: - Error

    private func errorView(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("无法读取分支详情"))
                .font(.system(size: 12.5, weight: .semibold))
            Text(verbatim: error)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                guard let name = model.branchDetailState?.branchName else { return }
                Task { model.loadBranchDetail(branch: name) }
            } label: {
                Text(L10n.t("Retry"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            Color.red.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    // MARK: - Details

    private func detailContent(_ details: BranchDetails) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                AIAssistSection(
                    isEnabled: aiAssistActive,
                    controller: assistant,
                    isReady: model.branchDetailState?.details != nil,
                    actionTitle: L10n.t("生成 AI 解读"),
                    idleHint: L10n.t("由 AI 解读这个分支的来源、合并关系和下一步建议。"),
                    onRun: { runAIAssist(details) }
                )
                originSection(details)
                if let statistics = details.remoteStatistics {
                    statisticsSection(details, statistics: statistics)
                }
                relationshipSection(
                    title: L10n.t("被合并过哪些分支"),
                    subtitle: L10n.t("合并进此分支的直接合并记录"),
                    icon: "arrow.down.to.line",
                    relations: details.mergedIn
                )
                relationshipSection(
                    title: L10n.t("合并到过哪些分支"),
                    subtitle: L10n.t("此分支合并进其他分支的直接合并记录"),
                    icon: "arrow.up.to.line",
                    relations: details.mergedInto
                )
            }
            .padding(.bottom, 2)
        }
        .transition(.opacity)
    }

    private var footer: some View {
        HStack {
            Text(L10n.t("根据 Git 合并记录计算"))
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

    private func runAIAssist(_ details: BranchDetails) {
        let name = model.branchDetailState?.branchName ?? details.branchName
        let isCurrent = model.branchDetailState?.isCurrent ?? false
        assistant.run {
            AIPromptBuilder.branchDetailPrompt(
                branchName: name,
                isCurrent: isCurrent,
                details: details
            )
        }
    }

    /// Origin card. When the branch has a remote counterpart, the remote
    /// lineage is the one people care about (the branch may have been created
    /// on the server), so it is shown first and the local record becomes a
    /// footnote.
    private func originSection(_ details: BranchDetails) -> some View {
        let local = details.origin
        let remote = details.remoteOrigin
        let primary = remote ?? local

        return detailCard(icon: "arrow.triangle.branch", title: L10n.t("从何分支切出")) {
            VStack(alignment: .leading, spacing: 7) {
                // Name the thing being explained first: with a remote
                // counterpart the question is where that remote branch forked
                // from, not where the local copy came from.
                if let upstream = details.upstreamName {
                    labelledName(L10n.t("远端对应分支"), name: upstream)
                } else if let localName = local.branchName {
                    labelledName(L10n.t("本地分支"), name: localName)
                }

                HStack(spacing: 8) {
                    if let branchName = primary.branchName {
                        Text(L10n.tFormat("从 %@ 切出", branchName))
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(branchName)
                        copyButton(for: branchName)
                        if primary.confidence == .inferred {
                            badge(L10n.t("推断"), color: KnotTheme.Colors.nimbleGroupOrange)
                        }
                    } else if let oid = primary.commitOID {
                        Text(L10n.tFormat("从提交 %@ 切出", shortOID(oid)))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.t("无法确定创建分支"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    ForEach(primary.authors) { author in
                        AuthorTag(author: author, compact: true)
                    }

                    Spacer(minLength: 8)
                }

                if let oid = primary.commitOID {
                    let subject = primary.commitSubject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(verbatim: subject.isEmpty
                        ? shortOID(oid)
                        : "\(shortOID(oid)) · \(subject)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                // The local reflog records when this working copy created the branch,
                // which is the most precise “cut from” time. A remote-only
                // lineage falls back to the fork commit's date.
                let branchedAt = local.createdAt ?? primary.createdAt
                if let branchedAt {
                    HStack(spacing: 6) {
                        Text(L10n.t("切出时间"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        Text(branchedAt, format: .dateTime
                            .year().month(.abbreviated).day()
                            .hour().minute())
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if local.createdAt == nil, primary.confidence != .reflog {
                        Text(L10n.t("时间取自切出提交的提交时间，仅供参考"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                }

                if remote != nil {
                    if primary.confidence == .inferred {
                        Text(L10n.t("根据远端分支合并历史推断，仅供参考"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    if let localName = local.branchName,
                       localName != primary.branchName,
                       localName != remoteLeaf(primary.branchName) {
                        Text(L10n.tFormat("本地记录为从 %@ 切出", localName))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                } else if let upstream = details.upstreamName {
                    let leaf = upstream.split(separator: "/").last.map(String.init)
                    Text(leaf == details.branchName
                         ? L10n.t("这是远端主线分支，没有更早的切出点")
                         : L10n.t("远端对应分支未找到切出点"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                } else if primary.confidence == .inferred {
                    Text(L10n.t("根据提交历史推断，仅供参考"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                } else if primary.confidence == .unknown {
                    Text(L10n.t("Git 未记录该分支的创建来源"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func labelledName(_ label: String, name: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Text(verbatim: name)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(name)
            copyButton(for: name)
        }
    }

    private func copyButton(for name: String) -> some View {
        let copied = copiedBranchName == name
        return Button {
            copyBranchName(name)
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(
                    copied
                        ? KnotTheme.Colors.nimblePositive
                        : KnotTheme.Colors.nimbleTextTertiary
                )
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t(copied ? "已复制" : "复制分支名"))
        .accessibilityLabel(Text(L10n.t("复制分支名")))
    }

    private func copyBranchName(_ name: String) {
        guard !name.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
        copiedBranchName = name
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedBranchName == name {
                copiedBranchName = nil
            }
        }
    }

    /// `origin/release/1.0` → `release/1.0`, for comparing a remote ref with
    /// the local branch name recorded in the reflog.
    private func remoteLeaf(_ name: String?) -> String? {
        guard let name, let slash = name.firstIndex(of: "/") else { return name }
        return String(name[name.index(after: slash)...])
    }

    /// Summary of the tracked remote branch since the fork point. The figures are
    /// intentionally shown as a separate card from the merge relationships:
    /// they answer “how much work is on this branch”, not “where did it go”.
    private func statisticsSection(
        _ details: BranchDetails,
        statistics: BranchStatistics
    ) -> some View {
        detailCard(icon: "chart.bar.doc.horizontal", title: L10n.t("远端分支统计")) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text(verbatim: details.upstreamName ?? details.branchName)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(L10n.t("自切出点以来"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 8) {
                    statisticsMetric(
                        title: L10n.t("提交"),
                        value: statistics.commitCount,
                        color: KnotTheme.Colors.nimbleModified
                    )
                    expandableStatisticsMetric(
                        kind: .added,
                        title: L10n.t("新增文件"),
                        value: statistics.addedFiles,
                        color: KnotTheme.Colors.nimblePositive
                    )
                    expandableStatisticsMetric(
                        kind: .deleted,
                        title: L10n.t("删除文件"),
                        value: statistics.deletedFiles,
                        color: KnotTheme.Colors.nimbleNegative
                    )
                    expandableStatisticsMetric(
                        kind: .modified,
                        title: L10n.t("修改文件"),
                        value: statistics.modifiedFiles,
                        color: KnotTheme.Colors.nimbleGroupOrange
                    )
                }

                HStack(spacing: 8) {
                    statisticsMetric(
                        title: L10n.t("新增行"),
                        value: statistics.addedLines,
                        color: KnotTheme.Colors.nimblePositive,
                        displayText: lineStatDisplay(
                            statistics.addedLines,
                            available: statistics.linesAvailable,
                            truncated: statistics.linesTruncated
                        )
                    )
                    statisticsMetric(
                        title: L10n.t("修改行"),
                        value: statistics.modifiedLines,
                        color: KnotTheme.Colors.nimbleGroupOrange,
                        displayText: lineStatDisplay(
                            statistics.modifiedLines,
                            available: statistics.linesAvailable,
                            truncated: statistics.linesTruncated
                        )
                    )
                    statisticsMetric(
                        title: L10n.t("删除行"),
                        value: statistics.deletedLines,
                        color: KnotTheme.Colors.nimbleNegative,
                        displayText: lineStatDisplay(
                            statistics.deletedLines,
                            available: statistics.linesAvailable,
                            truncated: statistics.linesTruncated
                        )
                    )
                }

                if let expanded = expandedStatistic {
                    statisticsFileList(statistics, kind: expanded)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let tip = details.remoteTipOID {
                    Text(verbatim: "\(L10n.t("远端最新提交")) \(shortOID(tip))")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func expandableStatisticsMetric(
        kind: RemoteStatisticKind,
        title: String,
        value: Int,
        color: Color
    ) -> some View {
        let isSelected = expandedStatistic == kind
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                expandedStatistic = isSelected ? nil : kind
            }
        } label: {
            statisticsMetric(
                title: title,
                value: value,
                color: color,
                isSelected: isSelected,
                showsDisclosure: true
            )
        }
        .buttonStyle(.plain)
        .help(L10n.t(isSelected ? "收起文件列表" : "展开文件列表"))
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: "\(value)"))
    }

    private func lineStatDisplay(
        _ value: Int,
        available: Bool,
        truncated: Bool
    ) -> String {
        guard available else { return "—" }
        return truncated ? "\(value)…" : "\(value)"
    }

    private func statisticsMetric(
        title: String,
        value: Int,
        color: Color,
        isSelected: Bool = false,
        showsDisclosure: Bool = false,
        displayText: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: displayText ?? "\(value)")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                if showsDisclosure {
                    Image(systemName: isSelected ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(isSelected ? color : Color(nsColor: .tertiaryLabelColor))
                }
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
                    isSelected ? color.opacity(0.55) : Color.clear,
                    lineWidth: 0.8
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func statisticsFileList(
        _ statistics: BranchStatistics,
        kind: RemoteStatisticKind
    ) -> some View {
        let paths = kind.paths(from: statistics)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: L10n.t(kind.titleKey))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                Text(verbatim: "\(paths.count)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .frame(height: 15)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                Spacer(minLength: 0)
            }
            if paths.isEmpty {
                Text(L10n.t("无文件"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 2)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(paths.indices, id: \.self) { index in
                        let path = paths[index]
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
                        .frame(height: 22)
                    }
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }

    private func relationshipSection(
        title: String,
        subtitle: String,
        icon: String,
        relations: [BranchRelation]
    ) -> some View {
        let unique = deduplicated(relations)
        return detailCard(icon: icon, title: title) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(verbatim: subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                    Text(verbatim: "\(unique.count)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                }

                if unique.isEmpty {
                    Text(L10n.t("没有发现合并记录"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(unique) { relation in
                            HStack(spacing: 7) {
                                BranchGlyph(color: Color(nsColor: .secondaryLabelColor))
                                    .frame(width: 12, height: 12)
                                Text(verbatim: relation.name)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .layoutPriority(1)
                                    .help(relation.subject ?? "")
                                CopyIconButton(text: relation.name, help: "复制分支名")
                                ForEach(relation.authors) { author in
                                    AuthorTag(author: author, compact: true)
                                }
                                Spacer(minLength: 8)
                                if let oid = relation.oid {
                                    Text(verbatim: shortOID(oid))
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .frame(height: 22)
                        }
                    }
                }
            }
        }
    }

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

    private func badge(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(color.opacity(0.11), in: Capsule())
    }

    private func deduplicated(_ relations: [BranchRelation]) -> [BranchRelation] {
        var seen: Set<String> = []
        return relations.filter { seen.insert($0.name).inserted }
    }

    private func shortOID(_ oid: String) -> String {
        String(oid.prefix(7))
    }
}