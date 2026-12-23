import DesignSystem
import SwiftUI

struct GroupMainBranchSyncTarget: Identifiable {
    let id: UUID
    let title: String
    let url: URL
    let model: RepoViewModel
}

struct GroupMainBranchSyncRequest: Identifiable {
    let id = UUID()
    let groupName: String
    let targets: [GroupMainBranchSyncTarget]
}

/// 项目组右键批量操作：依次更新组内每个项目的主分支并合并到各自当前分支。
struct GroupMainBranchSyncSheet: View {
    let request: GroupMainBranchSyncRequest
    @Environment(\.dismiss) private var dismiss

    private enum StepState: Equatable {
        case pending
        case updating(main: String)
        case merging(main: String, current: String)
        case succeeded(String)
        case failed(String)

        var isRunning: Bool {
            switch self {
            case .updating, .merging: return true
            case .pending, .succeeded, .failed: return false
            }
        }

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }

        var isSuccess: Bool {
            if case .succeeded = self { return true }
            return false
        }
    }

    @State private var states: [UUID: StepState] = [:]
    @State private var running = false
    @State private var started = false
    @State private var workTask: Task<Void, Never>?

    private var targets: [GroupMainBranchSyncTarget] { request.targets }

    private var completedCount: Int {
        targets.filter { (states[$0.id] ?? .pending).isSuccess }.count
    }

    private var failedTargets: [GroupMainBranchSyncTarget] {
        targets.filter { (states[$0.id] ?? .pending).isFailure }
    }

    private var allFinished: Bool {
        !targets.isEmpty && targets.allSatisfy { (states[$0.id] ?? .pending).isSuccess }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            summaryCard
            targetList
            KnotDivider()
            footer
        }
        .padding(20)
        .frame(width: 580)
        .knotSheetSurface()
        .onAppear {
            guard !started else { return }
            started = true
            start(targets)
        }
        .onDisappear {
            workTask?.cancel()
            workTask = nil
        }
        .interactiveDismissDisabled(running)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(L10n.t("批量更新主分支并合并当前分支"))
                    .font(KnotTheme.Fonts.largeTitle)
            }
            Text(L10n.tFormat(
                "将依次更新项目组“%@”内每个项目的主分支，并合并到各自当前分支；单个项目失败不会中断其他项目。",
                request.groupName
            ))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var summaryCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: request.groupName)
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(L10n.tFormat("%d 个项目 · 已完成 %d / %d", targets.count, completedCount, targets.count))
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            if running {
                ProgressView()
                    .controlSize(.small)
            } else if allFinished {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(KnotTheme.Colors.nimblePositive)
            }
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

    private var targetList: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(spacing: 6) {
                ForEach(targets) { target in
                    targetRow(target)
                }
            }
        }
        .frame(maxHeight: 310)
    }

    private func targetRow(_ target: GroupMainBranchSyncTarget) -> some View {
        let state = states[target.id] ?? .pending
        return HStack(alignment: .top, spacing: 9) {
            indicator(state)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: target.title)
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(verbatim: stateLabel(state))
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(stateColor(state))
                        .lineLimit(1)
                }
                Text(verbatim: stateDescription(state, target: target))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(state.isFailure ? KnotTheme.Colors.nimbleNegative : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if case .failed(let message) = state {
                    IssueReportButton(
                        operation: L10n.t("项目组批量更新主分支并合并"),
                        errorText: message,
                        repositoryPath: target.url.path,
                        branchName: target.model.branch.displayName,
                        extraInfo: ["项目": target.title]
                    )
                }
                Text(verbatim: target.url.path)
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(target.url.path)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }

    private func indicator(_ state: StepState) -> some View {
        Group {
            switch state {
            case .pending:
                Circle()
                    .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 1.5)
                    .frame(width: 12, height: 12)
            case .updating, .merging:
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

    private func stateLabel(_ state: StepState) -> String {
        switch state {
        case .pending: return L10n.t("等待")
        case .updating: return L10n.t("更新主分支")
        case .merging: return L10n.t("合并当前分支")
        case .succeeded: return L10n.t("完成")
        case .failed: return L10n.t("失败")
        }
    }

    private func stateColor(_ state: StepState) -> Color {
        switch state {
        case .pending: return .secondary
        case .updating, .merging: return KnotTheme.Colors.nimbleModified
        case .succeeded: return KnotTheme.Colors.nimblePositive
        case .failed: return KnotTheme.Colors.nimbleNegative
        }
    }

    private func stateDescription(
        _ state: StepState,
        target: GroupMainBranchSyncTarget
    ) -> String {
        switch state {
        case .pending:
            let current = target.model.currentLocalBranchName ?? "—"
            let main = target.model.primaryMainBranchName ?? "—"
            return L10n.tFormat("将更新主分支 %@ 并合并到当前分支 %@。", main, current)
        case .updating(let main):
            return L10n.tFormat("正在更新主分支 %@…", main)
        case .merging(let main, let current):
            return L10n.tFormat("正在将 %@ 合并到 %@…", main, current)
        case .succeeded(let detail), .failed(let detail):
            return detail
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if running {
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

            if !running && !failedTargets.isEmpty {
                Button(L10n.t("重试失败项目")) {
                    start(failedTargets)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            }
            if !running {
                Button(L10n.t("完成")) {
                    dismiss()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
            } else {
                Button {
                } label: {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.tFormat("处理中 %d / %d…", completedCount, targets.count))
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .disabled(true)
            }
        }
    }

    // MARK: - Actions

    private func start(_ subset: [GroupMainBranchSyncTarget]) {
        guard !subset.isEmpty, !running else { return }
        for target in subset {
            states[target.id] = .pending
        }
        running = true
        workTask?.cancel()
        workTask = Task { @MainActor in
            defer {
                running = false
                workTask = nil
            }
            for target in subset {
                if Task.isCancelled { break }
                await run(target)
            }
        }
    }

    private func run(_ target: GroupMainBranchSyncTarget) async {
        let model = target.model
        guard !model.isBusy, model.operation.isIdle else {
            states[target.id] = .failed(L10n.t("当前项目有操作正在进行，已跳过。"))
            return
        }
        guard let current = model.currentLocalBranchName, !current.isEmpty else {
            states[target.id] = .failed(L10n.t("当前不在本地分支上，无法合并。"))
            return
        }
        guard let main = model.primaryMainBranchName, !main.isEmpty else {
            states[target.id] = .failed(L10n.t("未找到主分支（main、master 或 trunk）。"))
            return
        }
        states[target.id] = .updating(main: main)
        do {
            _ = try await model.updateMainBranchForSync(name: main)
        } catch {
            guard !Task.isCancelled else { return }
            states[target.id] = .failed(model.describe(error))
            return
        }
        if Task.isCancelled { return }
        if main.caseInsensitiveCompare(current) == .orderedSame {
            states[target.id] = .succeeded(
                L10n.tFormat("已更新主分支 %@（当前已是主分支）。", main)
            )
            return
        }
        states[target.id] = .merging(main: main, current: current)
        do {
            _ = try await model.mergeMainBranchIntoCurrentForSync(
                source: main,
                expectedCurrentBranch: current
            )
        } catch {
            guard !Task.isCancelled else { return }
            states[target.id] = .failed(model.describe(error))
            return
        }
        guard !Task.isCancelled else { return }
        states[target.id] = .succeeded(
            L10n.tFormat("已更新 %@ 并合并到 %@。", main, current)
        )
    }
}
