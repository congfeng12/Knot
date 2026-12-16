import DesignSystem
import GitKit
import SwiftUI

/// Two-step flow triggered from the current branch's context menu:
/// 1. update the project's primary branch to its latest upstream;
/// 2. after an explicit confirmation, merge that branch into the current branch.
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
    @State private var mergeState: StepState = .pending
    @State private var started = false
    @State private var updateTask: Task<Void, Never>?

    private var mainName: String { request.mainBranchName }
    private var currentName: String { request.currentBranchName }

    private var isUpdating: Bool { updateState == .running }
    private var isMerging: Bool { mergeState == .running }
    private var updateSucceeded: Bool { updateState == .succeeded }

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

            stepCard(
                number: 2,
                title: L10n.t("确认合并"),
                state: mergeState,
                description: mergeDescription,
                errorText: mergeErrorText,
                isDimmed: stepTwoDimmed
            )

            Divider()
            footer
        }
        .padding(20)
        .frame(width: 500)
        .onAppear {
            guard !started else { return }
            started = true
            startUpdate()
        }
        .onDisappear {
            if isUpdating {
                updateTask?.cancel()
                updateTask = nil
            }
        }
        .interactiveDismissDisabled(isUpdating || isMerging)
    }

    // MARK: - Header & branch flow

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(L10n.t("更新主分支并合并"))
                    .font(.system(size: 16, weight: .semibold))
            }
            Text(L10n.t("先拉取主分支到最新，再将主分支合并到当前分支。"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var branchFlowCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                branchColumn(title: L10n.t("合并来源"), name: mainName)
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                branchColumn(title: L10n.t("合并目标"), name: currentName)
            }
            Text(L10n.tFormat("将 %@ 合并到 %@", mainName, currentName))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.78),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
        )
    }

    private func branchColumn(title: String, name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.system(size: 9.5))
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

    private var mergeDescription: String {
        switch mergeState {
        case .running:
            return L10n.tFormat("正在将 %@ 合并到 %@…", mainName, currentName)
        case .succeeded:
            return L10n.t("合并完成")
        case .failed:
            return L10n.t("合并失败")
        case .pending:
            if updateSucceeded {
                return L10n.tFormat("确认后将把 %@ 合并到 %@。", mainName, currentName)
            }
            return L10n.t("等待主分支更新完成")
        }
    }

    private var updateErrorText: String? {
        if case .failed(let message) = updateState { return message }
        return nil
    }

    private var mergeErrorText: String? {
        if case .failed(let message) = mergeState { return message }
        return nil
    }

    private var stepTwoDimmed: Bool {
        if case .pending = mergeState {
            return !updateSucceeded
        }
        return false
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
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(
                        isDimmed ? Color.secondary : KnotTheme.Colors.nimbleTextPrimary
                    )
                if let errorText {
                    Text(verbatim: errorText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else {
                    Text(verbatim: description)
                        .font(.system(size: 10.5))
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
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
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
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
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
            if isMerging {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer(minLength: 0)

            Button(L10n.t("取消")) {
                updateTask?.cancel()
                updateTask = nil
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
                Button {
                    startMerge()
                } label: {
                    HStack(spacing: 6) {
                        if isMerging {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(L10n.t(isMerging ? "合并中…" : "确认合并"))
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(isMerging)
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
        updateTask?.cancel()
        mergeState = .pending
        updateState = .running
        updateTask = Task { @MainActor in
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

    private func startMerge() {
        guard updateSucceeded, !isMerging else { return }
        mergeState = .running
        Task { @MainActor in
            do {
                _ = try await model.mergeMainBranchIntoCurrentForSync(
                    source: mainName,
                    expectedCurrentBranch: currentName
                )
                guard !Task.isCancelled else { return }
                mergeState = .succeeded
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                if isCancellation(error) {
                    mergeState = .pending
                    return
                }
                mergeState = .failed(model.describe(error))
            }
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let gitError = error as? GitError, case .cancelled = gitError { return true }
        return false
    }
}
