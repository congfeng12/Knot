import DesignSystem
import GitKit
import SwiftUI

/// Two-step flow triggered from the branch context menu:
/// 1. update the project's primary branch to its latest upstream;
/// 2. after explicit confirmation, merge that branch into the selected branch(es).
struct MainBranchSyncSheet: View {
    @ObservedObject var model: RepoViewModel
    let request: RepoViewModel.MainBranchSyncRequest
    @Environment(\.dismiss) private var dismiss

    private enum StepState: Equatable {
        case pending
        case running
        case succeeded
        case failed(String)
    }

    @State private var updateState: StepState = .pending
    @State private var mergeStates: [String: StepState] = [:]
    @State private var mergeStarted = false
    @State private var started = false
    @State private var workTask: Task<Void, Never>?

    private var mainName: String { request.mainBranchName }
    private var targets: [String] { request.targetBranches }
    private var isBatch: Bool { request.isBatch }
    private var singleName: String { request.currentBranchName }

    private var isUpdating: Bool { updateState == .running }
    private var updateSucceeded: Bool { updateState == .succeeded }
    private var isMerging: Bool {
        targets.contains { target in
            if case .running = state(for: target) { return true }
            return false
        }
    }
    private var completedCount: Int {
        targets.filter { target in
            if case .succeeded = state(for: target) { return true }
            return false
        }.count
    }
    private var failedTargets: [String] {
        targets.filter { target in
            if case .failed = state(for: target) { return true }
            return false
        }
    }
    private var allSucceeded: Bool {
        !targets.isEmpty && completedCount == targets.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            branchFlowCard

            stepCard(
                number: 1,
                title: L10n.t("更新主分支"),
                state: updateState,
                description: updateDescription,
                errorText: updateErrorText,
                isDimmed: false
            )

            if isBatch {
                batchMergeCard
            } else {
                stepCard(
                    number: 2,
                    title: L10n.t("确认合并"),
                    state: state(for: singleName),
                    description: singleMergeDescription,
                    errorText: singleMergeErrorText,
                    isDimmed: stepTwoDimmed
                )
            }

            KnotDivider()
            footer
        }
        .padding(20)
        .frame(width: isBatch ? 540 : 500)
        .knotSheetSurface()
        .onAppear {
            guard !started else { return }
            started = true
            startUpdate()
        }
        .onDisappear {
            if isUpdating || isMerging {
                workTask?.cancel()
                workTask = nil
            }
        }
        .interactiveDismissDisabled(isUpdating || isMerging)
    }

    // MARK: - Header & branch flow

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(L10n.t(isBatch ? "更新主分支并合并到所选分支" : "更新主分支并合并"))
                    .font(KnotTheme.Fonts.largeTitle)
            }
            Text(L10n.t(isBatch
                ? "先拉取主分支到最新，再依次合并到所选分支。"
                : "先拉取主分支到最新，再将主分支合并到当前分支。"))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var branchFlowCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                branchColumn(title: L10n.t("合并来源"), name: mainName)
                Image(systemName: "arrow.right")
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(.secondary)
                branchColumn(
                    title: L10n.t("合并目标"),
                    name: isBatch ? L10n.tFormat("%d 个分支", targets.count) : singleName
                )
            }
            Text(L10n.tFormat("将 %@ 合并到 %@", mainName, targets.joined(separator: "、")))
                .font(KnotTheme.Fonts.bodyLargeMedium)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(isBatch ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.78),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
        )
    }

    private func branchColumn(title: String, name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.tertiary)
            Text(verbatim: name)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(name)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Steps

    private var updateDescription: String {
        switch updateState {
        case .pending:
            return L10n.t("等待更新主分支")
        case .running:
            return L10n.tFormat("正在拉取主分支 %@ 到最新…", mainName)
        case .succeeded:
            return L10n.tFormat("主分支 %@ 已更新到最新。", mainName)
        case .failed:
            return L10n.tFormat("更新主分支 %@ 失败", mainName)
        }
    }

    private var singleMergeDescription: String {
        switch state(for: singleName) {
        case .running:
            return L10n.tFormat("正在将 %@ 合并到 %@…", mainName, singleName)
        case .succeeded:
            return L10n.t("合并完成")
        case .failed:
            return L10n.t("合并失败")
        case .pending:
            if updateSucceeded {
                return L10n.tFormat("确认后将把 %@ 合并到 %@。", mainName, singleName)
            }
            return L10n.t("等待主分支更新完成")
        }
    }

    private var updateErrorText: String? {
        if case .failed(let message) = updateState { return message }
        return nil
    }

    private var singleMergeErrorText: String? {
        if case .failed(let message) = state(for: singleName) { return message }
        return nil
    }

    private var stepTwoDimmed: Bool {
        if case .pending = state(for: singleName) {
            return !updateSucceeded
        }
        return false
    }

    private var batchMergeCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.merge")
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(L10n.t("合并到所选分支"))
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Spacer(minLength: 8)
                if mergeStarted {
                    Text(L10n.tFormat("已完成 %d / %d 个分支", completedCount, targets.count))
                        .font(KnotTheme.Fonts.smallMedium)
                        .foregroundStyle(
                            allSucceeded
                                ? KnotTheme.Colors.nimblePositive
                                : KnotTheme.Colors.nimbleTextSecondary
                        )
                        .monospacedDigit()
                }
            }
            if updateSucceeded && !mergeStarted {
                Text(L10n.tFormat("确认后将把 %@ 依次合并到以下分支。", mainName))
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 6) {
                ForEach(targets, id: \.self) { target in
                    branchMergeStateRow(target)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
        .opacity(updateSucceeded ? 1 : 0.62)
    }

    private func branchMergeStateRow(_ target: String) -> some View {
        let current = state(for: target)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                branchIndicator(current)
                Text(verbatim: target)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(verbatim: branchStateText(current, target: target))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(branchStateColor(current))
                    .lineLimit(1)
            }
            if case .failed(let message) = current {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: message)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    IssueReportButton(
                        operation: L10n.t("更新主分支并合并"),
                        errorText: message,
                        repositoryPath: model.repositoryURL.path,
                        branchName: target,
                        extraInfo: ["主分支": mainName, "目标分支": target]
                    )
                }
                .padding(.leading, 23)
            }
        }
    }

    private func branchStateText(_ state: StepState, target: String) -> String {
        switch state {
        case .pending:
            return updateSucceeded ? L10n.t("等待确认合并") : L10n.t("等待主分支更新完成")
        case .running:
            return L10n.tFormat("正在合并到 %@…", target)
        case .succeeded:
            return L10n.t("合并完成")
        case .failed:
            return L10n.t("合并失败")
        }
    }

    private func branchStateColor(_ state: StepState) -> Color {
        switch state {
        case .pending:
            return .secondary
        case .running:
            return KnotTheme.Colors.nimbleModified
        case .succeeded:
            return KnotTheme.Colors.nimblePositive
        case .failed:
            return KnotTheme.Colors.nimbleNegative
        }
    }

    private func branchIndicator(_ state: StepState) -> some View {
        Group {
            switch state {
            case .pending:
                Circle()
                    .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 1.5)
                    .frame(width: 12, height: 12)
            case .running:
                ProgressView()
                    .controlSize(.mini)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(KnotTheme.Colors.nimblePositive)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
            }
        }
        .frame(width: 16, height: 16)
    }

    private func state(for branch: String) -> StepState {
        mergeStates[branch] ?? .pending
    }

    private func stepCard(
        number: Int,
        title: String,
        state: StepState,
        description: String,
        errorText: String?,
        isDimmed: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            stepIndicator(number: number, state: state)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(
                        isDimmed ? Color.secondary : KnotTheme.Colors.nimbleTextPrimary
                    )
                if let errorText {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: errorText)
                            .font(KnotTheme.Fonts.small)
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        IssueReportButton(
                            operation: L10n.t("更新主分支并合并"),
                            errorText: errorText,
                            repositoryPath: model.repositoryURL.path,
                            branchName: model.branch.displayName,
                            extraInfo: ["步骤": title, "主分支": mainName]
                        )
                    }
                } else {
                    Text(verbatim: description)
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
        .opacity(isDimmed ? 0.62 : 1)
    }

    private func stepIndicator(number: Int, state: StepState) -> some View {
        Group {
            switch state {
            case .running:
                ProgressView()
                    .controlSize(.small)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(KnotTheme.Colors.nimblePositive)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
            case .pending:
                Text(verbatim: "\(number)")
                    .font(KnotTheme.Fonts.smallSemibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Circle())
            }
        }
        .frame(width: 20, height: 20)
    }

    // MARK: - Footer actions

    private var footer: some View {
        HStack(spacing: 8) {
            if isUpdating || isMerging {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer(minLength: 0)

            Button(L10n.t("取消")) {
                workTask?.cancel()
                workTask = nil
                dismiss()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
            .disabled(isMerging)

            if case .failed = updateState {
                Button(L10n.t("重试更新主分支")) {
                    startUpdate()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .disabled(isUpdating || isMerging)
            }

            if updateSucceeded {
                if mergeStarted {
                    if isMerging {
                        Button {
                        } label: {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(L10n.tFormat(
                                    "合并中 (%d/%d)…",
                                    completedCount,
                                    targets.count
                                ))
                            }
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.primary))
                        .disabled(true)
                    } else if !failedTargets.isEmpty {
                        Button(L10n.t("重试失败分支")) {
                            startMerge(failedTargets)
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.primary))
                        .keyboardShortcut(.defaultAction)
                    } else if isBatch {
                        Button(L10n.t("完成")) {
                            dismiss()
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.primary))
                        .keyboardShortcut(.defaultAction)
                    }
                } else {
                    Button {
                        startMerge(targets)
                    } label: {
                        Text(L10n.t("确认合并"))
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(isMerging)
                }
            } else if isUpdating {
                Button {
                } label: {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.t("更新中…"))
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .disabled(true)
            }
        }
    }

    // MARK: - Actions

    private func startUpdate() {
        workTask?.cancel()
        mergeStates = [:]
        mergeStarted = false
        updateState = .running
        workTask = Task { @MainActor in
            do {
                _ = try await model.updateMainBranchForSync(name: mainName)
                guard !Task.isCancelled else { return }
                updateState = .succeeded
            } catch {
                guard !Task.isCancelled else { return }
                if isCancellation(error) {
                    updateState = .pending
                    return
                }
                updateState = .failed(model.describe(error))
            }
        }
    }

    private func startMerge(_ subset: [String]) {
        guard updateSucceeded, !isMerging, !subset.isEmpty else { return }
        mergeStarted = true
        for target in subset {
            mergeStates[target] = .pending
        }
        workTask = Task { @MainActor in
            for target in subset {
                if Task.isCancelled { break }
                mergeStates[target] = .running
                do {
                    _ = try await model.mergeMainBranchForSync(
                        source: mainName,
                        target: target
                    )
                    guard !Task.isCancelled else {
                        mergeStates[target] = .pending
                        break
                    }
                    mergeStates[target] = .succeeded
                } catch {
                    // Only an explicit task cancellation stops the batch. A
                    // merge failure for one branch (for example a conflict)
                    // must leave that branch marked failed and continue with
                    // the remaining branches.
                    guard !Task.isCancelled else {
                        mergeStates[target] = .pending
                        break
                    }
                    mergeStates[target] = .failed(model.describe(error))
                }
            }
            guard !Task.isCancelled else { return }
            if !isBatch, failedTargets.isEmpty, allSucceeded {
                dismiss()
            }
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let gitError = error as? GitError, case .cancelled = gitError { return true }
        return false
    }
}
