import DesignSystem
import GitKit
import SwiftUI

/// Two-pane merge sheet modelled on Nimble's MergeView: pick a source on the
/// left and a target on the right. Both sides start on the checked-out branch
/// and normally list local branches only. Typing in either search field widens
/// that pane to matching remote-tracking branches as well.
struct MergeSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var sourceID = ""
    @State private var targetID = ""
    @State private var sourceQuery = ""
    @State private var targetQuery = ""
    @State private var stayOnCurrentBranch = false
    @State private var isMerging = false
    @State private var mergeError: String?
    @AppStorage("settings.ai.mergeBranchAssist") private var aiEnabled = false

    private var aiAssistActive: Bool {
        aiEnabled && aiAvailability.hasUsableKey
    }
    @StateObject private var assistant = AIAssistController()
    @ObservedObject private var aiAvailability = AIAssistAvailability.shared
    @StateObject private var cache = BranchLookupCache()

    private var model: RepoViewModel? { appModel.viewModel }

    private func ensureCache() {
        guard let model else { return }
        cache.prepare(snapshot: model.snapshot, repositoryPath: model.repositoryURL.path)
    }

    private var localBranches: [RefInfo] {
        ensureCache()
        return cache.localBranches
    }

    private var currentBranch: RefInfo? {
        localBranches.first(where: \.isHead)
    }

    private func branchOrder(_ lhs: RefInfo, _ rhs: RefInfo) -> Bool {
        if lhs.isHead != rhs.isHead { return lhs.isHead }
        return lhs.shortName.localizedStandardCompare(rhs.shortName) == .orderedAscending
    }

    /// Looks up a selected ref without sorting every remote branch in the
    /// repository. This keeps opening the sheet instant even when a repo has
    /// thousands of remote refs.
    private func branch(for id: String) -> RefInfo? {
        guard !id.isEmpty, model != nil else { return nil }
        ensureCache()
        return cache.branch(forID: id)
    }

    private var source: RefInfo? {
        branch(for: sourceID) ?? currentBranch
    }

    private var target: RefInfo? {
        branch(for: targetID) ?? currentBranch
    }

    private var sourceLocalName: String? {
        guard let source else { return nil }
        return model?.localBranchName(for: source)
    }

    private var targetLocalName: String? {
        guard let target else { return nil }
        return model?.localBranchName(for: target)
    }

    private var sameBranch: Bool {
        guard let sourceLocalName, let targetLocalName else { return false }
        return sourceLocalName == targetLocalName
    }

    private var canMerge: Bool {
        guard let model, !isMerging, !model.isBusy,
              source != nil, target != nil,
              sourceLocalName != nil, targetLocalName != nil else {
            return false
        }
        return !sameBranch
    }

    private struct BranchMatches {
        let items: [RefInfo]
        let total: Int
    }

    private var sourceMatches: BranchMatches {
        branches(for: sourceQuery, selectedID: sourceID)
    }

    private var targetMatches: BranchMatches {
        branches(for: targetQuery, selectedID: targetID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("Merge branch"))
                        .font(KnotTheme.Fonts.largeTitle)

                    Text(L10n.t("把左侧分支合并到右侧分支。搜索时支持远端分支；冲突需要手动处理。"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                AIStatusBadge(isEnabled: aiAssistActive)
            }

            HStack(alignment: .top, spacing: 12) {
                MergeBranchPane(
                    title: L10n.t("合并来源"),
                    placeholder: L10n.t("搜索来源分支"),
                    branches: sourceMatches.items,
                    totalMatches: sourceMatches.total,
                    selectedID: sourceID,
                    query: $sourceQuery,
                    onSelect: { sourceID = $0.id }
                )

                VStack {
                    Spacer(minLength: 34)
                    Image(systemName: "arrow.right")
                        .font(KnotTheme.Fonts.sheetTitleMedium)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    Spacer(minLength: 34)
                }
                .frame(width: 22)

                MergeBranchPane(
                    title: L10n.t("合并目标"),
                    placeholder: L10n.t("搜索目标分支"),
                    branches: targetMatches.items,
                    totalMatches: targetMatches.total,
                    selectedID: targetID,
                    query: $targetQuery,
                    onSelect: { targetID = $0.id }
                )
            }

            if sameBranch {
                Text(L10n.t("左右选择的是同一个分支，请更换一侧后再合并。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
            }

            if let mergeError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mergeError)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .lineLimit(8)
                        .fixedSize(horizontal: false, vertical: true)
                    IssueReportButton(
                        operation: L10n.t("合并分支"),
                        errorText: mergeError,
                        repositoryPath: model?.repositoryURL.path,
                        branchName: model?.branch.displayName,
                        gitVersion: appModel.gitVersion,
                        extraInfo: [
                            "来源分支": sourceLocalName ?? source?.shortName ?? "",
                            "目标分支": targetLocalName ?? target?.shortName ?? "",
                        ]
                    )
                }
            }

            if aiAssistActive {
                AIAssistSection(
                    isEnabled: aiAssistActive,
                    controller: assistant,
                    isReady: canMerge,
                    actionTitle: L10n.t("生成 AI 检查"),
                    idleHint: L10n.t("由 AI 分析本次合并的风险、变更摘要与测试建议，不会执行合并。"),
                    onRun: runAIAssist
                )
            }

            KnotDivider()

            HStack(spacing: 12) {
                Toggle(L10n.t("停留在当前分支"), isOn: $stayOnCurrentBranch)
                    .toggleStyle(.checkbox)
                    .font(KnotTheme.Fonts.callout)
                    .disabled(
                        model?.currentLocalBranchName == nil
                            || targetLocalName == model?.currentLocalBranchName
                    )
                    .help(L10n.t("合并完成后切回打开弹窗时所在的分支"))

                Spacer(minLength: 0)

                Button(L10n.t("Cancel")) {
                    dismiss()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
                .disabled(isMerging)

                Button(action: merge) {
                    HStack(spacing: 6) {
                        if isMerging {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(L10n.t(isMerging ? "合并中…" : "Merge"))
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!canMerge)
            }
        }
        .padding(20)
        .frame(width: 700)
        .knotSheetSurface()
        .interactiveDismissDisabled(isMerging)
        .onAppear(perform: prepareDefaults)
        .onChange(of: sourceID) { _, _ in
            mergeError = nil
            assistant.reset()
        }
        .onChange(of: targetID) { _, _ in
            mergeError = nil
            assistant.reset()
        }
        .onDisappear { assistant.reset() }
    }

    private func runAIAssist() {
        guard let model, let source, let target, canMerge else { return }
        let repository = model.session.repository
        let sourceRef = source.fullName
        let targetRef = target.fullName
        let sourceName = source.shortName
        let targetName = target.shortName
        assistant.run {
            let diff = try await repository.mergeReviewDiff(source: sourceRef, target: targetRef)
            return AIPromptBuilder.mergeBranchPrompt(
                sourceName: sourceName,
                targetName: targetName,
                diff: diff
            )
        }
    }

    /// Both panes start on HEAD, matching Nimble's MergeView. Existing choices
    /// survive a refresh as long as the refs still exist.
    private func prepareDefaults() {
        guard let currentBranch else { return }
        if branch(for: sourceID) == nil {
            sourceID = currentBranch.id
        }
        if branch(for: targetID) == nil {
            targetID = currentBranch.id
        }
    }

    /// Empty search = local branches only. A search query widens the pane to
    /// remote-tracking refs too. A previously selected remote ref remains
    /// visible after clearing the query so the selected side never looks blank.
    private func branches(for query: String, selectedID: String) -> BranchMatches {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [RefInfo]
        var total: Int
        if trimmed.isEmpty {
            result = localBranches
            total = result.count
        } else {
            ensureCache()
            let matches = cache.searchableRefs.filter {
                $0.shortName.localizedCaseInsensitiveContains(trimmed)
            }
            total = matches.count
            result = Array(matches.sorted(by: branchOrder).prefix(150))
        }

        if trimmed.isEmpty,
           let selected = branch(for: selectedID),
           selected.kind == .remoteBranch,
           !result.contains(where: { $0.id == selected.id }) {
            result.insert(selected, at: 0)
            total = max(total, result.count)
        }
        return BranchMatches(items: result, total: total)
    }

    private func merge() {
        guard let model, canMerge, let source, let target else { return }
        mergeError = nil
        isMerging = true
        Task {
            let success = await model.merge(
                source: source,
                target: target,
                stayOnCurrentBranch: stayOnCurrentBranch
            )
            isMerging = false
            if success {
                dismiss()
            } else {
                mergeError = model.errorMessage
            }
        }
    }
}

// MARK: - Pane

struct MergeBranchPane: View {
    let title: String
    let placeholder: String
    let branches: [RefInfo]
    let totalMatches: Int
    let selectedID: String
    @Binding var query: String
    let onSelect: (RefInfo) -> Void

    @State private var hoveredID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(KnotTheme.Fonts.bodyMedium)
                .foregroundStyle(.secondary)

            searchField

            ScrollView {
                LazyVStack(spacing: 0) {
                    if branches.isEmpty {
                        Text(L10n.t(
                            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "No local branches"
                                : "No matching branches"
                        ))
                        .font(KnotTheme.Fonts.bodyLarge)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                    } else {
                        ForEach(branches) { branch in
                            MergeBranchRow(
                                branch: branch,
                                isSelected: branch.id == selectedID,
                                isHovered: hoveredID == branch.id
                            )
                            .onTapGesture { onSelect(branch) }
                            .onHover { hoveredID = $0 ? branch.id : nil }
                            .knotHoverAnimation(hoveredID == branch.id)

                            if branch.id != branches.last?.id {
                                Divider()
                                    .overlay(KnotTheme.Colors.nimbleDivider)
                                    .padding(.horizontal, 9)
                            }
                        }
                    }
                }
                .padding(.vertical, 3)
            }
            .frame(height: 270)
            .background(
                KnotTheme.Colors.nimbleCardBackground.opacity(0.7),
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.6)
            )

            if totalMatches > branches.count {
                Text(verbatim: L10n.tFormat(
                    "仅显示前 %d 个匹配项（共 %d 个）",
                    branches.count,
                    totalMatches
                ))
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(KnotTheme.Fonts.footnoteMedium)
                .foregroundStyle(.tertiary)

            TextField(placeholder, text: $query)
                .textFieldStyle(.plain)
                .font(KnotTheme.Fonts.bodyLarge)
                .accessibilityLabel(Text(placeholder))

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(.tertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .frame(maxWidth: .infinity)
        .background(
            KnotTheme.Colors.nimbleCardBackground,
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
        )
    }
}

// MARK: - Row

struct MergeBranchRow: View {
    let branch: RefInfo
    let isSelected: Bool
    let isHovered: Bool

    private var isRemote: Bool { branch.kind == .remoteBranch }

    var body: some View {
        HStack(spacing: 8) {
            Text(branch.shortName)
                .font(KnotTheme.Fonts.calloutLarge)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if isRemote {
                Text(L10n.t("远端"))
                    .font(KnotTheme.Fonts.microMedium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .frame(height: 16)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isSelected
                        ? KnotTheme.Colors.nimbleSelection
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                )
                .padding(.horizontal, 5)
        )
        .contentShape(Rectangle())
    }
}
