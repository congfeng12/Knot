import AppKit
import DesignSystem
import PlatformKit
import SwiftUI

/// 发布停靠面板中点击卡片后打开的完整流程弹窗内容。
enum ReleaseFlowDetailSelection: Identifiable {
    case test(TestEnvironmentReleaseTask)
    case production(ProductionReleaseTask)

    var id: String {
        switch self {
        case .test(let task): return "test-\(task.id.uuidString)"
        case .production(let task): return "production-\(task.id.uuidString)"
        }
    }
}

struct ReleaseFlowDetailSheet: View {
    let selection: ReleaseFlowDetailSelection
    let center: TestEnvironmentReleaseCenter

    var body: some View {
        switch selection {
        case .test(let task):
            TestReleaseFlowDetailContent(releaseTask: task, center: center)
        case .production(let task):
            ProductionReleaseFlowDetailContent(releaseTask: task, center: center)
        }
    }
}

// MARK: - Test release detail

private struct TestReleaseFlowDetailContent: View {
    @ObservedObject var releaseTask: TestEnvironmentReleaseTask
    let center: TestEnvironmentReleaseCenter
    @Environment(\.dismiss) private var dismiss
    @State private var now = Date()

    var body: some View {
        ReleaseFlowDetailScaffold(
            typeTitle: L10n.t("测试发布"),
            typeIcon: "hammer",
            accent: ReleaseDockPalette.testAccent,
            projectName: releaseTask.projectName,
            branchSummary: "\(releaseTask.sourceBranch) → \(releaseTask.testBranch.isEmpty ? L10n.t("未配置测试分支") : releaseTask.testBranch)",
            phaseTitle: phaseTitle,
            phaseColor: phaseColor,
            subtitle: metaText,
            steps: steps,
            footer: { footerContent }
        )
        .onAppear { now = Date() }
    }

    private var phaseTitle: String {
        switch releaseTask.phase {
        case .draft: return L10n.t("待开始")
        case .queued: return L10n.t("排队中")
        case .running: return L10n.t("运行中")
        case .succeeded: return L10n.t("已完成")
        case .failed: return L10n.t("失败")
        case .cancelled: return L10n.t("已取消")
        }
    }

    private var phaseColor: Color {
        switch releaseTask.phase {
        case .draft, .cancelled: return .secondary
        case .queued, .running: return ReleaseDockPalette.testAccent
        case .succeeded: return KnotTheme.Colors.nimblePositive
        case .failed: return KnotTheme.Colors.nimbleNegative
        }
    }

    private var metaText: String {
        var parts: [String] = []
        if let eta = center.estimatedFinishDate(for: releaseTask, now: now),
           releaseTask.phase == .running || releaseTask.phase == .queued {
            parts.append(L10n.tFormat("预计完成：%@", timeText(eta)))
        }
        if let started = releaseTask.startedAt {
            parts.append(L10n.tFormat("开始：%@", timeText(started)))
        }
        if let finished = releaseTask.finishedAt {
            parts.append(L10n.tFormat("结束：%@", timeText(finished)))
        }
        return parts.joined(separator: " · ")
    }

    private var steps: [ReleaseFlowDetailStepItem] {
        Array(releaseTask.activeSteps.enumerated()).map { item in
            let (index, step) = item
            let state = releaseTask.stepStates[step] ?? .pending
            var detail = ""
            switch state {
            case .running(let message):
                detail = message.isEmpty ? (releaseTask.runningStep == step ? releaseTask.runningMessage ?? "" : "") : message
            case .succeeded(let message), .failed(let message), .cancelled(let message):
                detail = message
            case .pending:
                detail = pendingDetail(for: step.kind, nodeID: step.nodeID)
            }
            let link: ReleaseFlowDetailStepItem.Link? = {
                switch step.kind {
                case .droneBuild:
                    if let url = releaseTask.droneBuildURL {
                        return .init(title: L10n.t("打开 Drone 构建"), url: url)
                    }
                case .argocdDeploy:
                    if let url = releaseTask.argocdApplicationURL {
                        return .init(title: L10n.t("打开 Argo CD"), url: url)
                    }
                default:
                    break
                }
                return nil
            }()
            return ReleaseFlowDetailStepItem(
                id: step.id,
                index: index + 1,
                title: testStepTitle(step.kind),
                systemImage: testStepIcon(step.kind),
                state: detailState(state),
                detail: detail,
                link: link
            )
        }
    }

    private var footerContent: some View {
        HStack(spacing: 8) {
            if releaseTask.phase == .running {
                Button(L10n.t("取消任务")) {
                    center.cancel(taskID: releaseTask.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
            Spacer(minLength: 0)
            Button(L10n.t("关闭")) {
                dismiss()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
        }
    }

    private func pendingDetail(
        for kind: ReleaseWorkflowNode.Kind,
        nodeID: UUID
    ) -> String {
        switch kind {
        case .pullTestBranch:
            return L10n.tFormat("先拉取远端测试分支 %@ 到本地。", releaseTask.testBranch)
        case .mergeSourceToTest:
            return L10n.tFormat("将 %@ 合并到测试分支 %@。", releaseTask.sourceBranch, releaseTask.testBranch)
        case .pushTestBranch:
            return L10n.tFormat("将合并后的测试分支 %@ 推送到远端。", releaseTask.testBranch)
        case .droneBuild:
            guard let node = releaseTask.node(id: nodeID) else { return "" }
            let name = releaseTask.droneConfiguration(for: node)?.displayName ?? L10n.t("未选择 Drone 配置")
            return L10n.tFormat("监控 Drone 配置“%@”为测试分支 %@ 创建的构建。", name, releaseTask.testBranch)
        case .dronePromote:
            guard let node = releaseTask.node(id: nodeID) else { return "" }
            let name = releaseTask.droneConfiguration(for: node)?.displayName ?? L10n.t("未选择 Drone 配置")
            let target = releaseTask.effectivePromoteTarget(for: node) ?? L10n.t("未配置目标")
            return L10n.tFormat("使用 Drone 配置“%@”触发 Promote 到 %@。", name, target)
        case .argocdDeploy:
            guard let node = releaseTask.node(id: nodeID) else { return "" }
            let config = releaseTask.argoCDConfiguration(for: node)
            let app = ArgoCDAutomationService.normalizedApplication(config?.application ?? "")
            let target = config?.target.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if target.isEmpty {
                return L10n.tFormat("等待 Argo CD 应用 %@ 整体同步且健康。", app.isEmpty ? L10n.t("未配置应用") : app)
            }
            return L10n.tFormat("等待 Argo CD 应用 %@ 的容器“%@”启动。", app.isEmpty ? L10n.t("未配置应用") : app, target)
        case .modifyVersion, .createPullRequest, .waitVersionTagBuild:
            return ""
        }
    }

    private func detailState(_ state: TestEnvironmentReleaseTask.StepState) -> ReleaseFlowDetailStepState {
        switch state {
        case .pending: return .pending
        case .running: return .running
        case .succeeded: return .succeeded
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    private func testStepTitle(_ kind: ReleaseWorkflowNode.Kind) -> String {
        switch kind {
        case .pullTestBranch: return L10n.t("拉取最新测试分支")
        case .mergeSourceToTest: return L10n.t("合并来源分支到测试分支")
        case .pushTestBranch: return L10n.t("推送测试分支")
        case .droneBuild: return L10n.t("监控 Drone 测试分支打包")
        case .dronePromote: return L10n.t("自动触发 Promote")
        case .argocdDeploy: return L10n.t("监控 Argo CD 容器启动")
        case .modifyVersion: return L10n.t("修改并保存版本号")
        case .createPullRequest: return L10n.t("创建合并请求")
        case .waitVersionTagBuild: return L10n.t("等待版本标签构建完成")
        }
    }

    private func testStepIcon(_ kind: ReleaseWorkflowNode.Kind) -> String {
        switch kind {
        case .pullTestBranch: return "arrow.down.to.line"
        case .mergeSourceToTest: return "arrow.triangle.merge"
        case .pushTestBranch: return "arrow.up.to.line"
        case .droneBuild: return "hammer"
        case .dronePromote: return "arrow.up.right.circle"
        case .argocdDeploy: return "shippingbox"
        default: return "circle"
        }
    }

    private func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

// MARK: - Production release detail

private struct ProductionReleaseFlowDetailContent: View {
    @ObservedObject var releaseTask: ProductionReleaseTask
    let center: TestEnvironmentReleaseCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ReleaseFlowDetailScaffold(
            typeTitle: L10n.t("生产发布"),
            typeIcon: "shippingbox",
            accent: ReleaseDockPalette.productionAccent,
            projectName: releaseTask.projectName,
            branchSummary: "\(releaseTask.sourceBranch) → \(releaseTask.releaseBranch)",
            phaseTitle: phaseTitle,
            phaseColor: phaseColor,
            subtitle: metaText,
            failureMessage: releaseTask.phase == .failed ? releaseTask.errorMessage : nil,
            steps: steps,
            footer: { footerContent }
        )
    }

    private var phaseTitle: String {
        switch releaseTask.phase {
        case .running: return L10n.t("运行中")
        case .succeeded: return L10n.t("已完成")
        case .failed: return L10n.t("失败")
        case .cancelled: return L10n.t("已取消")
        }
    }

    private var phaseColor: Color {
        switch releaseTask.phase {
        case .running: return ReleaseDockPalette.productionAccent
        case .succeeded: return KnotTheme.Colors.nimblePositive
        case .failed: return KnotTheme.Colors.nimbleNegative
        case .cancelled: return .secondary
        }
    }

    private var metaText: String {
        var parts: [String] = []
        if releaseTask.isCreateRelease {
            parts.append(L10n.tFormat("版本：%@", releaseTask.version))
            parts.append(L10n.tFormat("配置：%@", configurationTitle))
        }
        parts.append(L10n.tFormat("基线：%@", releaseTask.baseBranch))
        if let duration = releaseTask.duration {
            parts.append(L10n.tFormat("耗时 %@", durationText(duration)))
        }
        return parts.joined(separator: " · ")
    }

    private var configurationTitle: String {
        let name = releaseTask.configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? L10n.t("默认配置") : name
    }

    private var steps: [ReleaseFlowDetailStepItem] {
        releaseTask.steps.enumerated().map { item in
            let (index, step) = item
            let state = releaseTask.stepStates[step] ?? .pending
            let link: ReleaseFlowDetailStepItem.Link? = {
                switch step {
                case .pullRequest(let nodeID):
                    if let url = releaseTask.pullRequestURLs[nodeID] {
                        return .init(title: L10n.t("打开合并请求"), url: url)
                    }
                case .waitTagBuild(let nodeID):
                    if let url = releaseTask.droneBuildURLs[nodeID] {
                        return .init(title: L10n.t("打开 Drone 构建"), url: url)
                    }
                default:
                    break
                }
                return nil
            }()
            return ReleaseFlowDetailStepItem(
                id: step.id,
                index: index + 1,
                title: releaseTask.stepTitle(step),
                systemImage: releaseTask.stepSystemImage(step),
                state: detailState(state),
                detail: releaseTask.stepDescription(step, state: state),
                link: link
            )
        }
    }

    private var footerContent: some View {
        HStack(spacing: 8) {
            if releaseTask.phase == .running {
                Button(L10n.t("取消任务")) {
                    center.cancelProductionTask(id: releaseTask.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
            Spacer(minLength: 0)
            Button(L10n.t("关闭")) {
                dismiss()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
        }
    }

    private func detailState(_ state: ProductionReleaseTask.StepState) -> ReleaseFlowDetailStepState {
        switch state {
        case .pending: return .pending
        case .running: return .running
        case .succeeded, .skipped: return .succeeded
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    private func durationText(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded()))
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m \(seconds % 60)s"
    }
}

// MARK: - Shared scaffold

enum ReleaseFlowDetailStepState {
    case pending
    case running
    case succeeded
    case failed
    case cancelled
}

struct ReleaseFlowDetailStepItem: Identifiable {
    struct Link {
        let title: String
        let url: URL
    }

    let id: String
    let index: Int
    let title: String
    let systemImage: String
    let state: ReleaseFlowDetailStepState
    let detail: String
    let link: Link?
}

private struct ReleaseFlowDetailScaffold<Footer: View>: View {
    let typeTitle: String
    let typeIcon: String
    let accent: Color
    let projectName: String
    let branchSummary: String
    let phaseTitle: String
    let phaseColor: Color
    let subtitle: String
    var failureMessage: String? = nil
    let steps: [ReleaseFlowDetailStepItem]
    let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                ReleaseTypeBadge(title: typeTitle, systemImage: typeIcon, color: accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: projectName)
                        .font(KnotTheme.Fonts.sheetTitle)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: branchSummary)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(verbatim: phaseTitle)
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(phaseColor)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(phaseColor.opacity(0.12), in: Capsule())
            }
            if !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failureMessage, !failureMessage.isEmpty {
                Text(verbatim: failureMessage)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            KnotDivider()
            if steps.isEmpty {
                Text(L10n.t("该发布没有流程节点。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 8) {
                        ForEach(steps) { step in
                            ReleaseFlowStepRow(item: step, accent: accent)
                        }
                    }
                    .padding(.trailing, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            KnotDivider()
            footer()
        }
        .padding(20)
        .frame(width: 660, height: 620, alignment: .topLeading)
        .knotSheetSurface()
    }
}

private struct ReleaseFlowStepRow: View {
    let item: ReleaseFlowDetailStepItem
    let accent: Color

    private var stateColor: Color {
        switch item.state {
        case .pending: return .secondary
        case .running: return accent
        case .succeeded: return KnotTheme.Colors.nimblePositive
        case .failed: return KnotTheme.Colors.nimbleNegative
        case .cancelled: return .secondary
        }
    }

    private var stateIcon: String {
        switch item.state {
        case .pending: return "circle"
        case .running: return "circle.dotted"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .cancelled: return "minus.circle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle()
                    .fill(stateColor.opacity(0.12))
                    .frame(width: 28, height: 28)
                if item.state == .running {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: stateIcon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(stateColor)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: "\(item.index)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Image(systemName: item.systemImage)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(accent)
                    Text(verbatim: item.title)
                        .font(KnotTheme.Fonts.calloutLargeSemibold)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    Spacer(minLength: 0)
                    if let link = item.link {
                        Button(link.title) {
                            NSWorkspace.shared.open(link.url)
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    }
                }
                if !item.detail.isEmpty {
                    Text(verbatim: item.detail)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(
                            item.state == .failed
                                ? KnotTheme.Colors.nimbleNegative
                                : .secondary
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.65),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    item.state == .running ? accent.opacity(0.25) : KnotTheme.Colors.nimbleDivider,
                    lineWidth: 0.6
                )
        )
    }
}

struct ReleaseTypeBadge: View {
    let title: String
    let systemImage: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 9.5, weight: .semibold))
            Text(verbatim: title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(color.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.24), lineWidth: 0.5))
    }
}

enum ReleaseDockPalette {
    static let testAccent = KnotTheme.Colors.nimbleModified
    static let productionAccent = KnotTheme.Colors.nimbleGroupOrange
}
