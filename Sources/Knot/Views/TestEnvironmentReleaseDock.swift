import AppKit
import DesignSystem
import PlatformKit
import SwiftUI

private enum DockAggregateStatus {
    case running
    case queued
    case success
    case failure
    case cancelled

    var color: Color {
        switch self {
        case .running, .queued:
            return KnotTheme.Colors.nimbleModified
        case .success:
            return KnotTheme.Colors.nimblePositive
        case .failure:
            return KnotTheme.Colors.nimbleNegative
        case .cancelled:
            return .secondary
        }
    }

    var summaryLabel: String {
        switch self {
        case .running: return L10n.t("运行中")
        case .queued: return L10n.t("排队中")
        case .success: return L10n.t("已完成")
        case .failure: return L10n.t("失败")
        case .cancelled: return L10n.t("已取消")
        }
    }
}

private extension TestEnvironmentReleaseTask.Step {
    var displayTitle: String {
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
}

private enum DockSnapSide: String {
    case left
    case right
}

private enum DockSnapRow: String, CaseIterable {
    case top
    case upper
    case middle
    case lower
    case bottom

    var fraction: CGFloat {
        switch self {
        case .top: return 0
        case .upper: return 0.25
        case .middle: return 0.5
        case .lower: return 0.75
        case .bottom: return 1
        }
    }
}

/// 主窗口停靠的测试环境发布面板：胶囊拖动后吸附到左右两侧各 5 个
/// 固定点位，避免无级调整并防止遮挡其他操作。
struct TestEnvironmentReleaseDock: View {
    @ObservedObject var center: TestEnvironmentReleaseCenter
    let containerSize: CGSize
    @State private var now = Date()
    @State private var dockContentSize = CGSize.zero
    @State private var dragOrigin: CGPoint?
    @State private var isDraggingCapsule = false
    @Namespace private var dockSurfaceNamespace
    @AppStorage("settings.release.testEnvironmentDockSnapSide")
    private var snapSideRaw = DockSnapSide.right.rawValue
    @AppStorage("settings.release.testEnvironmentDockSnapRow")
    private var snapRowRaw = DockSnapRow.bottom.rawValue

    private static let dockMargin: CGFloat = 16

    private var dockTransitionAnchor: UnitPoint {
        UnitPoint(
            x: activeSide == .left ? 0 : 1,
            y: min(max(activeRow.fraction, 0), 1)
        )
    }

    var body: some View {
        Group {
            if center.isDockVisible, !center.tasks.isEmpty {
                if center.isDockCollapsed {
                    collapsedBar
                        .transition(
                            .scale(scale: 0.86, anchor: dockTransitionAnchor)
                                .combined(with: .opacity)
                        )
                } else {
                    expandedPanel
                        .transition(
                            .scale(scale: 0.94, anchor: dockTransitionAnchor)
                                .combined(with: .opacity)
                        )
                }
            }
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: center.isDockCollapsed)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { dockContentSize = proxy.size }
                    .onChange(of: proxy.size) { _, size in
                        dockContentSize = size
                    }
            }
        )
        .offset(x: effectiveOffset.width, y: effectiveOffset.height)
        .task(id: center.isDockVisible) {
            guard center.isDockVisible else { return }
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private var activeSide: DockSnapSide {
        DockSnapSide(rawValue: snapSideRaw) ?? .right
    }

    private var activeRow: DockSnapRow {
        DockSnapRow(rawValue: snapRowRaw) ?? .bottom
    }

    private var effectiveOffset: CGSize {
        guard containerSize.width > 0, containerSize.height > 0,
              dockContentSize.width > 0, dockContentSize.height > 0 else {
            return .zero
        }
        let targetOrigin: CGPoint
        if let dragOrigin {
            targetOrigin = dragOrigin
        } else {
            targetOrigin = snapOrigin(side: activeSide, row: activeRow, size: dockContentSize)
        }
        return offset(for: targetOrigin, size: dockContentSize)
    }

    private func defaultOrigin(for size: CGSize) -> CGPoint {
        CGPoint(
            x: containerSize.width - Self.dockMargin - size.width,
            y: containerSize.height - Self.dockMargin - size.height
        )
    }

    private func offset(for origin: CGPoint, size: CGSize) -> CGSize {
        let base = defaultOrigin(for: size)
        return CGSize(width: origin.x - base.x, height: origin.y - base.y)
    }

    private func snapOrigin(
        side: DockSnapSide,
        row: DockSnapRow,
        size: CGSize
    ) -> CGPoint {
        let margin = Self.dockMargin
        let maxX = max(margin, containerSize.width - margin - size.width)
        let maxY = max(margin, containerSize.height - margin - size.height)
        let x = side == .left ? margin : maxX
        let y = margin + (maxY - margin) * row.fraction
        return CGPoint(x: x, y: y)
    }

    private func clampedOrigin(_ origin: CGPoint, for size: CGSize) -> CGPoint {
        let margin = Self.dockMargin
        let maxX = max(margin, containerSize.width - margin - size.width)
        let maxY = max(margin, containerSize.height - margin - size.height)
        return CGPoint(
            x: min(max(origin.x, margin), maxX),
            y: min(max(origin.y, margin), maxY)
        )
    }

    private func nearestSnap(to origin: CGPoint, for size: CGSize) -> (DockSnapSide, DockSnapRow) {
        var best: (DockSnapSide, DockSnapRow) = (.right, .bottom)
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for side in [DockSnapSide.left, .right] {
            for row in DockSnapRow.allCases {
                let point = snapOrigin(side: side, row: row, size: size)
                let dx = point.x - origin.x
                let dy = point.y - origin.y
                let distance = dx * dx + dy * dy
                if distance < bestDistance {
                    bestDistance = distance
                    best = (side, row)
                }
            }
        }
        return best
    }

    private var capsuleDragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                guard containerSize.width > 0, containerSize.height > 0,
                      dockContentSize.width > 0, dockContentSize.height > 0 else {
                    return
                }
                isDraggingCapsule = true
                let base = snapOrigin(side: activeSide, row: activeRow, size: dockContentSize)
                let proposed = CGPoint(
                    x: base.x + value.translation.width,
                    y: base.y + value.translation.height
                )
                dragOrigin = clampedOrigin(proposed, for: dockContentSize)
            }
            .onEnded { value in
                guard containerSize.width > 0, containerSize.height > 0,
                      dockContentSize.width > 0, dockContentSize.height > 0 else {
                    dragOrigin = nil
                    DispatchQueue.main.async { isDraggingCapsule = false }
                    return
                }
                let base = snapOrigin(side: activeSide, row: activeRow, size: dockContentSize)
                let proposed = CGPoint(
                    x: base.x + value.translation.width,
                    y: base.y + value.translation.height
                )
                let clamped = clampedOrigin(proposed, for: dockContentSize)
                let snap = nearestSnap(to: clamped, for: dockContentSize)
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    snapSideRaw = snap.0.rawValue
                    snapRowRaw = snap.1.rawValue
                    dragOrigin = nil
                }
                DispatchQueue.main.async {
                    isDraggingCapsule = false
                }
            }
    }

    private var collapsedBar: some View {
        let status = aggregateStatus
        let color = status.color
        let task = primaryTask
        let activeCount = center.tasks.filter { $0.phase.isActive }.count
        let progress = aggregateProgress
        let progressLabel = aggregateProgressName
        let eta: String? = {
            guard status == .running || status == .queued,
                  let finish = center.overallEstimatedFinishDate(now: now) else { return nil }
            return relativeTimeText(until: finish)
        }()

        return HStack(spacing: 8) {
                statusGlyph(status: status, color: color)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(verbatim: task?.projectName ?? L10n.t("测试环境发布"))
                            .font(KnotTheme.Fonts.bodyMedium)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text(verbatim: progressLabel)
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if activeCount > 1 {
                            Text(verbatim: "+\(activeCount - 1)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(color)
                                .padding(.horizontal, 5)
                                .frame(height: 15)
                                .background(color.opacity(0.14), in: Capsule())
                        }
                    }

                    HStack(spacing: 5) {
                        if status == .running || status == .queued {
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(color.opacity(0.18))
                                    Capsule()
                                        .fill(color)
                                        .frame(width: max(4, geometry.size.width * progress))
                                }
                            }
                            .frame(width: 58, height: 4)
                            Text(verbatim: "\(Int((progress * 100).rounded()))%")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(color)
                        } else {
                            Text(verbatim: status.summaryLabel)
                                .font(KnotTheme.Fonts.footnote)
                                .foregroundStyle(color)
                        }
                        if let eta {
                            Text(verbatim: "· \(eta)")
                                .font(KnotTheme.Fonts.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(width: 200, alignment: .leading)
            .background {
                ZStack {
                    Capsule().fill(KnotTheme.Colors.nimbleCardBackground)
                    Capsule().fill(color.opacity(status == .failure ? 0.14 : 0.10))
                }
                .matchedGeometryEffect(
                    id: "test-environment-release-dock-surface",
                    in: dockSurfaceNamespace
                )
            }
            .overlay(
                Capsule()
                    .strokeBorder(color.opacity(0.55), lineWidth: 1)
            )
            .shadow(color: color.opacity(status == .failure ? 0.28 : 0.20), radius: 14, x: 0, y: 5)
            .contentShape(Capsule())
            .animation(.easeInOut(duration: 0.3), value: status)
            .animation(.easeInOut(duration: 0.35), value: progress)
            .onTapGesture {
                guard !isDraggingCapsule else { return }
                center.isDockCollapsed = false
            }
            .simultaneousGesture(capsuleDragGesture)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                center.isDockCollapsed = false
            }
            .help(L10n.t("拖动可移动位置，点击展开"))
    }

    @ViewBuilder
    private func statusGlyph(status: DockAggregateStatus, color: Color) -> some View {
        switch status {
        case .running:
            ZStack {
                Circle().fill(color.opacity(0.14))
                ProgressView()
                    .controlSize(.mini)
                    .tint(color)
            }
            .frame(width: 26, height: 26)
        case .queued:
            ZStack {
                Circle().fill(color.opacity(0.14))
                Image(systemName: "clock")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
            }
            .frame(width: 26, height: 26)
        case .success:
            ZStack {
                Circle().fill(color.opacity(0.16))
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(color)
            }
            .frame(width: 26, height: 26)
            .shadow(color: color.opacity(0.35), radius: 3)
        case .failure:
            ZStack {
                Circle().fill(color.opacity(0.16))
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(color)
            }
            .frame(width: 26, height: 26)
            .shadow(color: color.opacity(0.30), radius: 3)
        case .cancelled:
            ZStack {
                Circle().fill(color.opacity(0.14))
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(color)
            }
            .frame(width: 26, height: 26)
        }
    }

    private var primaryTask: TestEnvironmentReleaseTask? {
        if let running = center.tasks.first(where: { $0.phase == .running }) {
            return running
        }
        if let queued = center.tasks.first(where: { $0.phase == .queued }) {
            return queued
        }
        if let draft = center.tasks.first(where: { $0.phase == .draft }) {
            return draft
        }
        return center.tasks.max { lhs, rhs in
            let left = lhs.finishedAt ?? lhs.createdAt
            let right = rhs.finishedAt ?? rhs.createdAt
            return left < right
        }
    }

    private var aggregateStatus: DockAggregateStatus {
        if center.tasks.contains(where: { $0.phase == .running }) {
            return .running
        }
        if center.tasks.contains(where: { $0.phase == .queued || $0.phase == .draft }) {
            return .queued
        }
        if center.tasks.contains(where: { $0.phase == .failed }) {
            return .failure
        }
        if center.tasks.contains(where: { $0.phase == .succeeded }) {
            return .success
        }
        return .cancelled
    }

    private var aggregateProgress: Double {
        guard let task = primaryTask else { return 0 }
        switch task.phase {
        case .running:
            let total = max(task.activeSteps.count, 1)
            let runningBonus = task.runningStep == nil ? 0 : (0.5 / Double(total))
            return min(1, max(0, task.progressFraction + runningBonus))
        case .succeeded:
            return 1
        case .failed, .cancelled:
            return task.progressFraction
        case .draft, .queued:
            return 0
        }
    }

    private var aggregateProgressName: String {
        guard let task = primaryTask else { return L10n.t("测试环境发布") }
        switch task.phase {
        case .running:
            return task.runningStep?.displayTitle ?? L10n.t("正在运行")
        case .queued:
            return L10n.t("排队中")
        case .draft:
            return L10n.t("待开始")
        case .succeeded:
            return L10n.t("已完成")
        case .failed:
            return L10n.t("失败")
        case .cancelled:
            return L10n.t("已取消")
        }
    }

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "shippingbox")
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.t("测试环境发布"))
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    Text(verbatim: summaryText)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if center.runningCount > 0 {
                    ProgressView().controlSize(.mini)
                }
                Button {
                    center.isDockCollapsed = true
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(L10n.t("收起"))
                if !center.hasActiveTasks {
                    Button {
                        center.dismissDock()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("关闭"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 0.6)

            ScrollView(.vertical) {
                LazyVStack(spacing: 8) {
                    ForEach(orderedTasks) { task in
                        TestEnvironmentTaskCard(task: task, center: center, now: now)
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: 360)

            if center.hasFinishedTasks {
                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(height: 0.6)
                HStack {
                    Spacer(minLength: 0)
                    Button(L10n.t("清除已完成")) {
                        center.clearFinished()
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
        }
        .frame(width: 390)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(KnotTheme.Colors.nimbleCardBackground)
                .matchedGeometryEffect(
                    id: "test-environment-release-dock-surface",
                    in: dockSurfaceNamespace
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 8)
    }

    private var orderedTasks: [TestEnvironmentReleaseTask] {
        let active = center.tasks.filter { $0.phase.isActive }
        let finished = center.tasks
            .filter { !$0.phase.isActive }
            .sorted { lhs, rhs in
                (lhs.finishedAt ?? lhs.createdAt) > (rhs.finishedAt ?? rhs.createdAt)
            }
        return active + finished
    }

    private var summaryText: String {
        var parts: [String] = []
        if center.runningCount > 0 {
            parts.append(L10n.tFormat("%d 进行中", center.runningCount))
        }
        if center.queuedCount > 0 {
            parts.append(L10n.tFormat("%d 排队中", center.queuedCount))
        }
        let drafts = center.tasks.filter { $0.phase == .draft }.count
        if drafts > 0 {
            parts.append(L10n.tFormat("%d 待开始", drafts))
        }
        if let finish = center.overallEstimatedFinishDate(now: now) {
            parts.append(relativeTimeText(until: finish))
        }
        return parts.isEmpty ? L10n.t("没有进行中的任务") : parts.joined(separator: " · ")
    }

    private func relativeTimeText(until finish: Date) -> String {
        let seconds = finish.timeIntervalSince(now)
        if seconds <= 30 { return L10n.t("即将完成") }
        let minutes = Int(ceil(seconds / 60))
        if minutes < 60 {
            return L10n.tFormat("预计约 %d 分钟", minutes)
        }
        return L10n.tFormat("预计约 %d 小时 %d 分钟", minutes / 60, minutes % 60)
    }
}

/// 单个测试环境发布任务卡片。
private struct TestEnvironmentTaskCard: View {
    @ObservedObject var task: TestEnvironmentReleaseTask
    @ObservedObject var center: TestEnvironmentReleaseCenter
    @EnvironmentObject private var appModel: AppModel
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: task.projectName)
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                phaseBadge
            }

            Text(verbatim: branchSummary)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(branchSummary)

            switch task.phase {
            case .draft:
                draftContent
            case .queued:
                queuedContent
            case .running:
                runningContent
            case .succeeded:
                finishedContent(
                    message: L10n.tFormat("已完成，耗时 %@。", taskDurationText)
                )
            case .failed:
                failedContent
            case .cancelled:
                finishedContent(message: L10n.t("已取消。"))
            }
        }
        .padding(10)
        .background(
            KnotTheme.Colors.nimbleBackground.opacity(0.75),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.5)
        )
    }

    private var branchSummary: String {
        let test = task.testBranch.isEmpty ? L10n.t("未配置测试分支") : task.testBranch
        return "\(task.sourceBranch) → \(test)"
    }

    private var phaseBadge: some View {
        Text(verbatim: phaseTitle)
            .font(KnotTheme.Fonts.captionMedium)
            .foregroundStyle(phaseColor)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(phaseColor.opacity(0.12), in: Capsule())
    }

    private var phaseTitle: String {
        switch task.phase {
        case .draft: return L10n.t("待开始")
        case .queued: return L10n.t("排队中")
        case .running: return L10n.t("运行中")
        case .succeeded: return L10n.t("已完成")
        case .failed: return L10n.t("失败")
        case .cancelled: return L10n.t("已取消")
        }
    }

    private var phaseColor: Color {
        switch task.phase {
        case .draft: return .secondary
        case .queued: return KnotTheme.Colors.nimbleModified
        case .running: return KnotTheme.Colors.nimbleModified
        case .succeeded: return KnotTheme.Colors.nimblePositive
        case .failed: return KnotTheme.Colors.nimbleNegative
        case .cancelled: return .secondary
        }
    }

    private var dronePromoteSummary: String? {
        var seen = Set<UUID>()
        var names: [String] = []
        for node in task.workflowNodes where node.kind == .droneBuild || node.kind == .dronePromote {
            guard let config = task.droneConfiguration(for: node),
                  seen.insert(config.id).inserted else { continue }
            names.append(config.displayName)
        }
        guard !names.isEmpty else { return nil }
        let targets = task.promoteTargetOptions
        let targetText = targets.isEmpty
            ? L10n.t("未配置目标")
            : targets.joined(separator: " / ")
        return L10n.tFormat("Drone %@ · Promote %@", names.joined(separator: " / "), targetText)
    }

    private var argoCDSummary: String? {
        guard let config = task.activeArgoCDConfiguration else { return nil }
        let application = ArgoCDAutomationService.normalizedApplication(config.application)
        let target = config.target.trimmingCharacters(in: .whitespacesAndNewlines)
        let appText = application.isEmpty ? L10n.t("未配置应用") : application
        if target.isEmpty {
            return L10n.tFormat("Argo CD %@", appText)
        }
        return L10n.tFormat("Argo CD %@ · 容器 %@", appText, target)
    }

    private var draftContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let summary = dronePromoteSummary {
                Text(verbatim: summary)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let summary = argoCDSummary {
                Text(verbatim: summary)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if task.requiresPromoteTargetSelection {
                HStack(spacing: 6) {
                    Text(L10n.t("Promote 目标"))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { task.selectedPromoteTarget ?? "" },
                        set: { task.selectPromoteTarget($0) }
                    )) {
                        Text(L10n.t("请选择目标")).tag("")
                        ForEach(task.promoteTargetOptions, id: \.self) { target in
                            Text(verbatim: target).tag(target)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .help(L10n.t("选择本次测试发布完成后自动 Promote 的 Drone 目标"))
                    Spacer(minLength: 0)
                }
            }
            if let error = task.validationError {
                Text(verbatim: error)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Button(L10n.t("开始发布")) {
                    center.start(taskID: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                .disabled(task.validationError != nil)

                Button(L10n.t("后台执行")) {
                    center.startInBackground(taskID: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .disabled(task.validationError != nil)
                .help(L10n.t("开始发布并收起面板到右下角继续后台执行"))

                Spacer(minLength: 0)

                Button(L10n.t("移除")) {
                    center.remove(taskID: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
    }

    private var queuedContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            if task.model == nil && !task.hasCompletedGitSteps {
                Text(L10n.t("等待所属项目重新打开后继续…"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if let position = center.queuePosition(for: task) {
                    Text(verbatim: L10n.tFormat("排队第 %d 位", position))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                }
                if let eta = etaText {
                    Text(verbatim: eta)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                Button(L10n.t("取消")) {
                    center.cancel(taskID: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
    }

    private var runningContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let step = task.runningStep {
                Text(verbatim: stepProgressText(step))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
            }
            if let message = task.runningMessage, !message.isEmpty {
                Text(verbatim: message)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ProgressView(value: task.progressFraction)
                .progressViewStyle(.linear)
                .tint(KnotTheme.Colors.nimbleModified)
            HStack(spacing: 6) {
                if let eta = etaText {
                    Text(verbatim: eta)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                if let url = task.droneBuildURL {
                    Button(L10n.t("打开 Drone 构建")) {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                if let url = task.argocdApplicationURL {
                    Button(L10n.t("打开 Argo CD")) {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                Button(L10n.t("取消")) {
                    center.cancel(taskID: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
    }

    private var failedContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: task.errorMessage ?? L10n.t("测试环境发布失败。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if let url = task.droneBuildURL {
                    Button(L10n.t("打开 Drone 构建")) {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                if let url = task.argocdApplicationURL {
                    Button(L10n.t("打开 Argo CD")) {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                IssueReportButton(
                    operation: L10n.t("测试环境发布"),
                    errorText: task.errorMessage ?? L10n.t("测试环境发布失败。"),
                    repositoryPath: task.repositoryURL.path,
                    branchName: task.sourceBranch,
                    gitVersion: appModel.gitVersion,
                    extraInfo: [
                        "项目": task.projectName,
                        "测试分支": task.testBranch,
                    ]
                )
                Spacer(minLength: 0)
                Button(L10n.t("重试")) {
                    center.retry(taskID: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                Button(L10n.t("移除")) {
                    center.remove(taskID: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
    }

    private func finishedContent(message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: message)
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if let url = task.droneBuildURL {
                    Button(L10n.t("打开 Drone 构建")) {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                if let url = task.argocdApplicationURL {
                    Button(L10n.t("打开 Argo CD")) {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                Spacer(minLength: 0)
                Button(L10n.t("移除")) {
                    center.remove(taskID: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
    }

    private var etaText: String? {
        guard let finish = center.estimatedFinishDate(for: task, now: now) else { return nil }
        let seconds = finish.timeIntervalSince(now)
        if seconds <= 30 { return L10n.t("即将完成") }
        let minutes = Int(ceil(seconds / 60))
        if minutes < 60 {
            return L10n.tFormat("预计约 %d 分钟", minutes)
        }
        return L10n.tFormat("预计约 %d 小时 %d 分钟", minutes / 60, minutes % 60)
    }

    private var taskDurationText: String {
        guard let started = task.startedAt, let finished = task.finishedAt else { return "—" }
        let seconds = max(0, finished.timeIntervalSince(started))
        if seconds < 60 {
            return L10n.tFormat("%d 秒", Int(seconds.rounded()))
        }
        let minutes = Int((seconds / 60).rounded(.down))
        let remaining = Int(seconds.truncatingRemainder(dividingBy: 60).rounded())
        return L10n.tFormat("%d 分 %d 秒", minutes, remaining)
    }

    private func stepProgressText(_ step: TestEnvironmentReleaseTask.Step) -> String {
        let index = (task.activeSteps.firstIndex(of: step) ?? 0) + 1
        return L10n.tFormat(
            "步骤 %d / %d · %@",
            index,
            task.activeSteps.count,
            stepTitle(step)
        )
    }

    private func stepTitle(_ step: TestEnvironmentReleaseTask.Step) -> String {
        step.displayTitle
    }
}



