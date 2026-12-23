import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// 分支右键「发布 → 发布到测试环境」：拉取最新测试分支、合并来源分支、推送，
/// 并可继续监控 Drone 打包完成后自动触发 Promote。
struct TestEnvironmentReleaseSheet: View {
    @ObservedObject var model: RepoViewModel
    let request: RepoViewModel.TestEnvironmentReleaseRequest
    @Environment(\.dismiss) private var dismiss

    private enum StepID: String, CaseIterable, Hashable {
        case pullTest
        case mergeTest
        case pushTest
        case droneBuild
        case dronePromote

        var titleKey: String {
            switch self {
            case .pullTest: return "拉取最新测试分支"
            case .mergeTest: return "合并来源分支到测试分支"
            case .pushTest: return "推送测试分支"
            case .droneBuild: return "监控 Drone 测试分支打包"
            case .dronePromote: return "自动触发 Promote"
            }
        }

        var systemImage: String {
            switch self {
            case .pullTest: return "arrow.down.to.line"
            case .mergeTest: return "arrow.triangle.merge"
            case .pushTest: return "arrow.up.to.line"
            case .droneBuild: return "hammer"
            case .dronePromote: return "paperplane"
            }
        }
    }

    private enum StepState: Equatable {
        case pending
        case running(String)
        case succeeded(String)
        case failed(String)

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }

        var isSuccess: Bool {
            if case .succeeded = self { return true }
            return false
        }

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    @State private var profile = ReleaseProjectProfile()
    @State private var profileLoaded = false
    @State private var stepStates: [StepID: StepState] = [:]
    @State private var running = false
    @State private var validationMessage: String?
    @State private var droneBuildURL: URL?
    @State private var workTask: Task<Void, Never>?

    private var sourceBranch: String { request.sourceBranch }
    private var testBranch: String {
        profile.testBranch.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var droneEnabled: Bool { profile.droneEnabled }

    private var activeSteps: [StepID] {
        var steps: [StepID] = [.pullTest, .mergeTest, .pushTest]
        if droneEnabled {
            steps.append(.droneBuild)
            steps.append(.dronePromote)
        }
        return steps
    }

    private var completedCount: Int {
        activeSteps.filter { (stepStates[$0] ?? .pending).isSuccess }.count
    }

    private var finishedSuccessfully: Bool {
        !activeSteps.isEmpty && activeSteps.allSatisfy { (stepStates[$0] ?? .pending).isSuccess }
    }

    private var hasFailedStep: Bool {
        activeSteps.contains { (stepStates[$0] ?? .pending).isFailure }
    }

    private var canRun: Bool {
        !running && profileLoaded && !testBranch.isEmpty && testBranch != sourceBranch
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            flowCard
            stepsSection
            if let validationMessage {
                Text(verbatim: validationMessage)
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            KnotDivider()
            footer
        }
        .padding(20)
        .frame(width: 580)
        .knotSheetSurface()
        .onAppear {
            guard !profileLoaded else { return }
            let identity = ReleaseProjectProfileStore.identity(for: model)
            profile = ReleaseProjectProfileStore.profile(for: identity)
            profileLoaded = true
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
                Image(systemName: "hammer")
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(L10n.t("发布到测试环境"))
                    .font(KnotTheme.Fonts.largeTitle)
            }
            Text(L10n.t("拉取最新测试分支，将来源分支合并到测试分支并推送；如已开启 Drone 自动化，将在测试分支打包成功后自动触发 Promote。"))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var flowCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                branchColumn(title: L10n.t("合并来源"), name: sourceBranch)
                Image(systemName: "arrow.right")
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(.secondary)
                branchColumn(
                    title: L10n.t("测试分支"),
                    name: testBranch.isEmpty ? L10n.t("未配置") : testBranch
                )
            }
            if droneEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.circle")
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    Text(verbatim: L10n.tFormat(
                        "Drone 自动化：监控 %@ 的 %@ 构建，成功后 Promote 到 %@",
                        profile.droneRepository.isEmpty ? L10n.t("未配置仓库") : profile.droneRepository,
                        testBranch.isEmpty ? L10n.t("测试分支") : testBranch,
                        profile.dronePromoteTarget.isEmpty ? L10n.t("未配置目标") : profile.dronePromoteTarget
                    ))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L10n.t("当前项目未开启 Drone 自动打包监控与 Promote，可在 设置 → 发布 中配置。"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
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

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "list.number")
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(.secondary)
                Text(L10n.t("执行步骤"))
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Spacer(minLength: 0)
                if running {
                    Text(verbatim: "\(completedCount) / \(activeSteps.count)")
                        .font(KnotTheme.Fonts.smallMedium)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            VStack(spacing: 6) {
                ForEach(Array(activeSteps.enumerated()), id: \.element) { index, step in
                    stepRow(number: index + 1, step: step)
                }
            }
        }
    }

    private func stepRow(number: Int, step: StepID) -> some View {
        let state = stepStates[step] ?? .pending
        return HStack(alignment: .top, spacing: 9) {
            indicator(state)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: step.systemImage)
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(.secondary)
                    Text(L10n.t(step.titleKey))
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                }
                Text(verbatim: stepDescription(step: step, state: state))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(state.isFailure ? KnotTheme.Colors.nimbleNegative : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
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

    private func stepDescription(step: StepID, state: StepState) -> String {
        switch state {
        case .running(let detail), .succeeded(let detail), .failed(let detail):
            return detail
        case .pending:
            switch step {
            case .pullTest:
                return L10n.tFormat("将拉取最新测试分支 %@。", testBranch.isEmpty ? L10n.t("测试分支") : testBranch)
            case .mergeTest:
                return L10n.tFormat("将 %@ 合并到 %@。", sourceBranch, testBranch.isEmpty ? L10n.t("测试分支") : testBranch)
            case .pushTest:
                return L10n.tFormat("将推送 %@ 到远端。", testBranch.isEmpty ? L10n.t("测试分支") : testBranch)
            case .droneBuild:
                return L10n.tFormat(
                    "等待 Drone 仓库 %@ 的 %@ 构建打包成功。",
                    profile.droneRepository.isEmpty ? L10n.t("未配置仓库") : profile.droneRepository,
                    testBranch.isEmpty ? L10n.t("测试分支") : testBranch
                )
            case .dronePromote:
                return L10n.tFormat(
                    "打包完成后自动 Promote 到 %@。",
                    profile.dronePromoteTarget.isEmpty ? L10n.t("未配置目标") : profile.dronePromoteTarget
                )
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if running {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
            if let droneBuildURL {
                Button(L10n.t("打开 Drone 构建")) {
                    NSWorkspace.shared.open(droneBuildURL)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            }
            if running {
                Button {
                } label: {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.tFormat("处理中 %d / %d…", completedCount, activeSteps.count))
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .disabled(true)
                Button(L10n.t("取消")) {
                    workTask?.cancel()
                    workTask = nil
                    dismiss()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
            } else if finishedSuccessfully {
                Button(L10n.t("完成")) {
                    dismiss()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                Button(L10n.t("取消")) {
                    dismiss()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
            } else if hasFailedStep {
                Button(L10n.t("重试")) {
                    startReleaseFlow()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                Button(L10n.t("取消")) {
                    dismiss()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
            } else {
                Button(L10n.t("开始发布到测试环境")) {
                    startReleaseFlow()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!canRun)
                Button(L10n.t("取消")) {
                    dismiss()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: - Flow

    private func startReleaseFlow() {
        guard !running, profileLoaded else { return }
        validationMessage = nil
        let branch = testBranch
        guard !branch.isEmpty else {
            validationMessage = L10n.t("当前项目尚未配置测试分支，请先在 设置 → 发布 中设置并保存。")
            return
        }
        guard branch != sourceBranch else {
            validationMessage = L10n.t("来源分支与测试分支不能相同。")
            return
        }
        if droneEnabled {
            guard DroneAutomationService.normalizedServerURL(profile.droneServerURL) != nil else {
                validationMessage = DroneAutomationError.invalidServerURL.errorDescription
                return
            }
            guard DroneAutomationService.parseRepository(profile.droneRepository) != nil else {
                validationMessage = DroneAutomationError.invalidRepository.errorDescription
                return
            }
            guard !profile.dronePromoteTarget
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                validationMessage = DroneAutomationError.missingPromoteTarget.errorDescription
                return
            }
        }
        let steps = activeSteps
        for step in StepID.allCases {
            stepStates[step] = nil
        }
        for step in steps {
            stepStates[step] = .pending
        }
        droneBuildURL = nil
        running = true
        let profileSnapshot = profile
        let repository = profile.droneRepository
        let target = profile.dronePromoteTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let serverURL = profile.droneServerURL
        let source = sourceBranch
        workTask = Task { @MainActor in
            defer {
                running = false
                workTask = nil
            }

            stepStates[.pullTest] = .running(
                L10n.tFormat("正在拉取最新测试分支 %@…", branch)
            )
            do {
                try await model.prepareTestBranchForRelease(name: branch)
            } catch {
                guard !Task.isCancelled else { return }
                stepStates[.pullTest] = .failed(model.describe(error))
                return
            }
            guard !Task.isCancelled else { return }
            stepStates[.pullTest] = .succeeded(
                L10n.tFormat("测试分支 %@ 已更新到最新。", branch)
            )

            stepStates[.mergeTest] = .running(
                L10n.tFormat("正在将 %@ 合并到 %@…", source, branch)
            )
            do {
                _ = try await model.mergeMainBranchForSync(source: source, target: branch)
            } catch {
                guard !Task.isCancelled else { return }
                stepStates[.mergeTest] = .failed(model.describe(error))
                return
            }
            guard !Task.isCancelled else { return }
            stepStates[.mergeTest] = .succeeded(
                L10n.tFormat("已将 %@ 合并到 %@。", source, branch)
            )
            let mergedOID = model.snapshot.refs.first {
                $0.kind == .branch && $0.shortName == branch
            }?.oid

            stepStates[.pushTest] = .running(
                L10n.tFormat("正在推送测试分支 %@…", branch)
            )
            do {
                _ = try await model.pushReleaseBranch(branch)
            } catch {
                guard !Task.isCancelled else { return }
                stepStates[.pushTest] = .failed(model.describe(error))
                return
            }
            guard !Task.isCancelled else { return }
            stepStates[.pushTest] = .succeeded(
                L10n.tFormat("已推送测试分支 %@ 到远端。", branch)
            )
            let pushedOID = model.snapshot.refs.first {
                $0.kind == .branch && $0.shortName == branch
            }?.oid ?? mergedOID ?? ""

            if profileSnapshot.droneEnabled {
                await runDroneSteps(
                    serverURL: serverURL,
                    repository: repository,
                    branch: branch,
                    target: target,
                    commitOID: pushedOID
                )
            }
        }
    }

    private func runDroneSteps(
        serverURL: String,
        repository: String,
        branch: String,
        target: String,
        commitOID: String
    ) async {
        stepStates[.droneBuild] = .running(L10n.t("正在读取 Drone 访问令牌…"))
        let token = await Task.detached(priority: .utility) {
            DroneCredentialStore.token()
        }.value
        guard let token, !token.isEmpty else {
            stepStates[.droneBuild] = .failed(
                DroneAutomationError.missingToken.errorDescription ?? L10n.t("缺少 Drone 访问令牌")
            )
            return
        }
        guard !Task.isCancelled else { return }
        let build: DroneBuildInfo
        do {
            build = try await DroneAutomationService.waitForSuccessfulBuild(
                serverURL: serverURL,
                repository: repository,
                branch: branch,
                commitOID: commitOID,
                token: token,
                onProgress: { message in
                    Task { @MainActor in
                        guard self.running, stepStates[.droneBuild]?.isRunning == true else { return }
                        stepStates[.droneBuild] = .running(message)
                    }
                }
            )
        } catch {
            guard !Task.isCancelled else { return }
            stepStates[.droneBuild] = .failed(
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
            return
        }
        guard !Task.isCancelled else { return }
        if let link = build.link { droneBuildURL = link }
        stepStates[.droneBuild] = .succeeded(
            L10n.tFormat("Drone 构建 #%d 打包成功。", build.number)
        )

        stepStates[.dronePromote] = .running(
            L10n.tFormat("正在触发构建 #%d 自动 Promote 到 %@…", build.number, target)
        )
        do {
            let promoted = try await DroneAutomationService.promoteBuild(
                serverURL: serverURL,
                repository: repository,
                buildNumber: build.number,
                targetEnvironment: target,
                token: token
            )
            guard !Task.isCancelled else { return }
            if let link = promoted.link { droneBuildURL = link }
            stepStates[.dronePromote] = .succeeded(
                L10n.tFormat(
                    "已触发 Drone 构建 #%d 的自动 Promote（Deployment 类型：%@）。",
                    build.number,
                    target
                )
            )
        } catch {
            guard !Task.isCancelled else { return }
            stepStates[.dronePromote] = .failed(
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
        }
    }
}
