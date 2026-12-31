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
            return ReleaseDockPalette.testAccent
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

private enum ReleaseDockKind: String {
    case test
    case production

    var title: String {
        switch self {
        case .test: return L10n.t("测试发布")
        case .production: return L10n.t("生产发布")
        }
    }

    var shortTitle: String {
        switch self {
        case .test: return L10n.t("测试")
        case .production: return L10n.t("生产")
        }
    }

    var icon: String {
        switch self {
        case .test: return "hammer"
        case .production: return "shippingbox"
        }
    }

    var accent: Color {
        switch self {
        case .test: return ReleaseDockPalette.testAccent
        case .production: return ReleaseDockPalette.productionAccent
        }
    }
}

private enum DockSnapSide: String {
    case left
    case right
}

private enum DockArchiveFilter: String, CaseIterable, Identifiable {
    case all
    case test
    case production

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L10n.t("全部")
        case .test: return L10n.t("测试")
        case .production: return L10n.t("生产")
        }
    }
}

private enum ArchivedTaskKey: Hashable {
    case test(UUID)
    case production(UUID)
}

/// 发布任务卡片上的创建时间统一格式化为精确到秒的本地时间。
private func formattedReleaseTaskCreatedAt(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .current
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.string(from: date)
}

private struct DockScrollContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct DockCapsuleInfo {
    let kind: ReleaseDockKind
    let projectName: String
    let status: DockAggregateStatus
    let progress: Double
    let detail: String
    let activeCount: Int
    let eta: String?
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

/// 主窗口右下角统一发布停靠面板：
/// - 展开卡片固定在右下角（避开提交栏与项目列底部按钮），聚合测试与生产发布任务；
/// - 收起后测试发布与生产发布各自使用独立配色的胶囊，可拖动并吸附左右两侧任意纵向位置；
/// - 点击任意任务卡片可打开完整发布流程弹窗查看所有节点与历史详情。
struct TestEnvironmentReleaseDock: View {
    @ObservedObject var center: TestEnvironmentReleaseCenter
    let containerSize: CGSize
    var showsProjectColumn = true
    var reservesCommitBar = false

    @State private var now = Date()
    @State private var expandedSize = CGSize(width: 430, height: 360)
    @State private var scrollContentHeight: CGFloat = 0
    @State private var detailSelection: ReleaseFlowDetailSelection?
    @State private var testDragOrigin: CGPoint?
    @State private var productionDragOrigin: CGPoint?
    @State private var draggingKind: ReleaseDockKind?
    @State private var showsArchive = false
    @State private var archiveFilter: DockArchiveFilter = .all
    @State private var archivedSelection: Set<ArchivedTaskKey> = []
    @State private var showBatchDeleteConfirmation = false
    @State private var showClearArchiveConfirmation = false

    @AppStorage("settings.release.capsuleSide")
    private var testSideRaw = DockSnapSide.right.rawValue
    @AppStorage("settings.release.capsuleVerticalFraction")
    private var testFraction: Double = 1
    @AppStorage("settings.release.productionCapsuleSide")
    private var productionSideRaw = DockSnapSide.right.rawValue
    @AppStorage("settings.release.productionCapsuleVerticalFraction")
    private var productionFraction: Double = 0.86

    private static let dockMargin: CGFloat = 16
    private static let panelWidth: CGFloat = 430
    private static let capsuleSize = CGSize(width: 228, height: 56)
    private static let capsuleSpacing: CGFloat = 8
    private static let projectFooterClearance: CGFloat = 140

    var body: some View {
        ZStack(alignment: .topLeading) {
            if center.isDockVisible, center.hasAnyTasks {
                if center.isDockCollapsed {
                    if hasTestTasks {
                        testCapsuleView
                            .transition(.scale(scale: 0.86, anchor: .bottomTrailing).combined(with: .opacity))
                    }
                    if hasProductionTasks {
                        productionCapsuleView
                            .transition(.scale(scale: 0.86, anchor: .bottomTrailing).combined(with: .opacity))
                    }
                } else {
                    expandedPanel
                        .frame(width: Self.panelWidth)
                        .background(
                            GeometryReader { proxy in
                                Color.clear
                                    .onAppear { expandedSize = proxy.size }
                                    .onChange(of: proxy.size) { _, size in
                                        expandedSize = size
                                    }
                            }
                        )
                        .offset(x: expandedOrigin.x, y: expandedOrigin.y)
                        .transition(.scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: center.isDockCollapsed)
        .task(id: center.isDockVisible) {
            guard center.isDockVisible else { return }
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        .sheet(item: $detailSelection) { selection in
            ReleaseFlowDetailSheet(selection: selection, center: center)
                .id(selection.id)
        }
    }

    // MARK: - Task collections

    private var hasTestTasks: Bool { center.tasks.contains { !$0.isArchived } }
    private var hasProductionTasks: Bool { center.productionTasks.contains { !$0.isArchived } }

    private var orderedTestTasks: [TestEnvironmentReleaseTask] {
        let visible = center.tasks.filter { !$0.isArchived }
        let active = visible.filter { $0.phase.isActive }
        let finished = visible
            .filter { !$0.phase.isActive }
            .sorted { lhs, rhs in
                (lhs.finishedAt ?? lhs.createdAt) > (rhs.finishedAt ?? rhs.createdAt)
            }
        return active + finished
    }

    private var orderedProductionTasks: [ProductionReleaseTask] {
        let visible = center.productionTasks.filter { !$0.isArchived }
        let active = visible.filter { $0.phase.isActive }
        let finished = visible
            .filter { $0.isTerminal }
            .sorted { lhs, rhs in
                (lhs.finishedAt ?? lhs.createdAt) > (rhs.finishedAt ?? rhs.createdAt)
            }
        return active + finished
    }

    private var archivedTestTasks: [TestEnvironmentReleaseTask] {
        guard archiveFilter != .production else { return [] }
        return center.tasks
            .filter(\.isArchived)
            .sorted { lhs, rhs in
                (lhs.finishedAt ?? lhs.createdAt) > (rhs.finishedAt ?? rhs.createdAt)
            }
    }

    private var archivedProductionTasks: [ProductionReleaseTask] {
        guard archiveFilter != .test else { return [] }
        return center.productionTasks
            .filter(\.isArchived)
            .sorted { lhs, rhs in
                (lhs.finishedAt ?? lhs.createdAt) > (rhs.finishedAt ?? rhs.createdAt)
            }
    }

    // MARK: - Positions

    private var expandedOrigin: CGPoint {
        let width = max(Self.panelWidth, expandedSize.width)
        let height = max(expandedSize.height, 0)
        let bottomInset = reservesCommitBar ? KnotTheme.Metrics.commitBarHeight : 0
        let x = max(Self.dockMargin, containerSize.width - Self.dockMargin - width)
        let y = max(
            Self.dockMargin,
            containerSize.height - Self.dockMargin - height - bottomInset
        )
        return CGPoint(x: x, y: y)
    }

    private var testSide: DockSnapSide {
        if UserDefaults.standard.object(forKey: "settings.release.capsuleSide") == nil,
           let old = UserDefaults.standard.string(forKey: "settings.release.testEnvironmentDockSnapSide"),
           let side = DockSnapSide(rawValue: old) {
            return side
        }
        return DockSnapSide(rawValue: testSideRaw) ?? .right
    }

    private var testVerticalFraction: Double {
        if UserDefaults.standard.object(forKey: "settings.release.capsuleVerticalFraction") == nil,
           let old = UserDefaults.standard.string(forKey: "settings.release.testEnvironmentDockSnapRow") {
            switch old {
            case "top": return 0
            case "upper": return 0.25
            case "middle": return 0.5
            case "lower": return 0.75
            default: return 1
            }
        }
        return min(max(testFraction, 0), 1)
    }

    private var productionSide: DockSnapSide {
        DockSnapSide(rawValue: productionSideRaw) ?? .right
    }

    private var productionVerticalFraction: Double {
        min(max(productionFraction, 0), 1)
    }

    private func sideClearance(for side: DockSnapSide) -> CGFloat {
        switch side {
        case .right:
            return reservesCommitBar ? KnotTheme.Metrics.commitBarHeight : 0
        case .left:
            return showsProjectColumn ? Self.projectFooterClearance : 0
        }
    }

    private func capsuleOrigin(
        side: DockSnapSide,
        fraction: Double,
        size: CGSize
    ) -> CGPoint {
        let margin = Self.dockMargin
        let maxX = max(margin, containerSize.width - margin - size.width)
        let maxY = max(margin, containerSize.height - margin - size.height - sideClearance(for: side))
        let x = side == .left ? margin : maxX
        let y = margin + (maxY - margin) * CGFloat(min(max(fraction, 0), 1))
        return CGPoint(x: x, y: y)
    }

    private func clampedCapsuleOrigin(
        _ origin: CGPoint,
        side: DockSnapSide,
        size: CGSize
    ) -> CGPoint {
        let margin = Self.dockMargin
        let maxX = max(margin, containerSize.width - margin - size.width)
        let maxY = max(margin, containerSize.height - margin - size.height - sideClearance(for: side))
        return CGPoint(
            x: min(max(origin.x, margin), maxX),
            y: min(max(origin.y, margin), maxY)
        )
    }

    private func fraction(
        forY y: CGFloat,
        side: DockSnapSide,
        size: CGSize
    ) -> Double {
        let margin = Self.dockMargin
        let maxY = max(margin, containerSize.height - margin - size.height - sideClearance(for: side))
        guard maxY > margin else { return 0 }
        return Double(min(max((y - margin) / (maxY - margin), 0), 1))
    }

    private var testCapsuleOrigin: CGPoint {
        testDragOrigin ?? capsuleOrigin(
            side: testSide,
            fraction: testVerticalFraction,
            size: Self.capsuleSize
        )
    }

    private var productionCapsuleOrigin: CGPoint {
        if let productionDragOrigin { return productionDragOrigin }
        let base = capsuleOrigin(
            side: productionSide,
            fraction: productionVerticalFraction,
            size: Self.capsuleSize
        )
        guard hasTestTasks, hasProductionTasks else { return base }
        let test = testCapsuleOrigin
        let overlapsX = abs(base.x - test.x) < Self.capsuleSize.width
        let overlapsY = abs(base.y - test.y) < Self.capsuleSize.height + Self.capsuleSpacing
        guard overlapsX, overlapsY else { return base }
        let shiftedUp = test.y - Self.capsuleSize.height - Self.capsuleSpacing
        if shiftedUp >= Self.dockMargin {
            return CGPoint(x: base.x, y: shiftedUp)
        }
        let shiftedDown = test.y + Self.capsuleSize.height + Self.capsuleSpacing
        let maxY = max(
            Self.dockMargin,
            containerSize.height - Self.dockMargin - Self.capsuleSize.height - sideClearance(for: productionSide)
        )
        if shiftedDown <= maxY {
            return CGPoint(x: base.x, y: shiftedDown)
        }
        return base
    }

    private func capsuleDragGesture(kind: ReleaseDockKind) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                guard containerSize.width > 0, containerSize.height > 0 else { return }
                draggingKind = kind
                let baseOrigin = capsuleOrigin(
                    side: kind == .test ? testSide : productionSide,
                    fraction: kind == .test ? testVerticalFraction : productionVerticalFraction,
                    size: Self.capsuleSize
                )
                let proposed = CGPoint(
                    x: baseOrigin.x + value.translation.width,
                    y: baseOrigin.y + value.translation.height
                )
                let side: DockSnapSide = (proposed.x + Self.capsuleSize.width / 2)
                    < containerSize.width / 2 ? .left : .right
                let clamped = clampedCapsuleOrigin(proposed, side: side, size: Self.capsuleSize)
                if kind == .test {
                    testDragOrigin = clamped
                } else {
                    productionDragOrigin = clamped
                }
            }
            .onEnded { value in
                guard containerSize.width > 0, containerSize.height > 0 else {
                    testDragOrigin = nil
                    productionDragOrigin = nil
                    DispatchQueue.main.async { draggingKind = nil }
                    return
                }
                let baseOrigin = capsuleOrigin(
                    side: kind == .test ? testSide : productionSide,
                    fraction: kind == .test ? testVerticalFraction : productionVerticalFraction,
                    size: Self.capsuleSize
                )
                let proposed = CGPoint(
                    x: baseOrigin.x + value.translation.width,
                    y: baseOrigin.y + value.translation.height
                )
                let side: DockSnapSide = (proposed.x + Self.capsuleSize.width / 2)
                    < containerSize.width / 2 ? .left : .right
                let clamped = clampedCapsuleOrigin(proposed, side: side, size: Self.capsuleSize)
                let newFraction = fraction(forY: clamped.y, side: side, size: Self.capsuleSize)
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    if kind == .test {
                        testSideRaw = side.rawValue
                        testFraction = newFraction
                        testDragOrigin = nil
                    } else {
                        productionSideRaw = side.rawValue
                        productionFraction = newFraction
                        productionDragOrigin = nil
                    }
                }
                DispatchQueue.main.async {
                    draggingKind = nil
                }
            }
    }

    // MARK: - Capsules

    private var testCapsuleInfo: DockCapsuleInfo {
        let tasks = center.tasks.filter { !$0.isArchived }
        let primary = primaryTestTask
        let status = testAggregateStatus
        let activeCount = tasks.filter { $0.phase.isActive }.count
        let eta: String? = {
            guard status == .running || status == .queued,
                  let finish = center.overallEstimatedFinishDate(now: now) else { return nil }
            return relativeTimeText(until: finish)
        }()
        return DockCapsuleInfo(
            kind: .test,
            projectName: primary?.projectName ?? L10n.t("测试发布"),
            status: status,
            progress: testAggregateProgress,
            detail: testAggregateProgressName,
            activeCount: activeCount,
            eta: eta
        )
    }

    private var productionCapsuleInfo: DockCapsuleInfo {
        let tasks = center.productionTasks.filter { !$0.isArchived }
        let primary = primaryProductionTask
        let status = productionAggregateStatus
        let activeCount = tasks.filter { $0.phase.isActive }.count
        let detail: String = {
            guard let primary else { return L10n.t("生产发布") }
            switch primary.phase {
            case .running:
                return primary.runningStep.map { primary.stepTitle($0) } ?? L10n.t("正在运行")
            case .succeeded: return L10n.t("已完成")
            case .failed: return L10n.t("失败")
            case .cancelled: return L10n.t("已取消")
            }
        }()
        let eta: String? = {
            guard let primary, primary.phase == .running, let duration = primary.duration else { return nil }
            return L10n.tFormat("已用时 %@", shortDurationText(duration))
        }()
        return DockCapsuleInfo(
            kind: .production,
            projectName: primary?.projectName ?? L10n.t("生产发布"),
            status: status,
            progress: productionAggregateProgress,
            detail: detail,
            activeCount: activeCount,
            eta: eta
        )
    }

    private var testCapsuleView: some View {
        capsuleLabel(testCapsuleInfo)
            .onTapGesture {
                guard draggingKind != .test else { return }
                center.isDockCollapsed = false
            }
            .simultaneousGesture(capsuleDragGesture(kind: .test))
            .offset(x: testCapsuleOrigin.x, y: testCapsuleOrigin.y)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { center.isDockCollapsed = false }
            .help(L10n.t("拖动可调整胶囊位置，点击展开发布面板"))
    }

    private var productionCapsuleView: some View {
        capsuleLabel(productionCapsuleInfo)
            .onTapGesture {
                guard draggingKind != .production else { return }
                center.isDockCollapsed = false
            }
            .simultaneousGesture(capsuleDragGesture(kind: .production))
            .offset(x: productionCapsuleOrigin.x, y: productionCapsuleOrigin.y)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { center.isDockCollapsed = false }
            .help(L10n.t("拖动可调整胶囊位置，点击展开发布面板"))
    }

    private func capsuleLabel(_ info: DockCapsuleInfo) -> some View {
        let accent = info.kind.accent
        let statusColor = info.status.color
        return HStack(spacing: 8) {
            statusGlyph(status: info.status, statusColor: statusColor, accent: accent)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(verbatim: info.projectName)
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if info.activeCount > 1 {
                        Text(verbatim: "+\(info.activeCount - 1)")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 4)
                            .frame(height: 14)
                            .background(accent.opacity(0.14), in: Capsule())
                    }
                    Spacer(minLength: 2)
                    Text(verbatim: info.kind.shortTitle)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 5)
                        .frame(height: 15)
                        .background(accent.opacity(0.14), in: Capsule())
                }

                HStack(spacing: 5) {
                    if info.status == .running || info.status == .queued {
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(accent.opacity(0.18))
                                Capsule().fill(accent)
                                    .frame(width: max(4, geometry.size.width * info.progress))
                            }
                        }
                        .frame(width: 52, height: 4)
                        Text(verbatim: "\(Int((info.progress * 100).rounded()))%")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                    }
                    Text(verbatim: info.detail)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let eta = info.eta {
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
        .frame(width: Self.capsuleSize.width, height: Self.capsuleSize.height, alignment: .leading)
        .background {
            ZStack {
                Capsule().fill(KnotTheme.Colors.nimbleCardBackground)
                Capsule().fill(accent.opacity(info.status == .failure ? 0.13 : 0.09))
            }
        }
        .overlay(
            Capsule().strokeBorder(accent.opacity(0.58), lineWidth: 1)
        )
        .shadow(color: accent.opacity(0.22), radius: 14, x: 0, y: 5)
        .contentShape(Capsule())
        .animation(.easeInOut(duration: 0.3), value: info.status)
        .animation(.easeInOut(duration: 0.35), value: info.progress)
    }

    @ViewBuilder
    private func statusGlyph(
        status: DockAggregateStatus,
        statusColor: Color,
        accent: Color
    ) -> some View {
        switch status {
        case .running:
            ZStack {
                Circle().fill(accent.opacity(0.14))
                ProgressView()
                    .controlSize(.mini)
                    .tint(accent)
            }
            .frame(width: 26, height: 26)
        case .queued:
            ZStack {
                Circle().fill(accent.opacity(0.14))
                Image(systemName: "clock")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: 26, height: 26)
        case .success:
            ZStack {
                Circle().fill(statusColor.opacity(0.16))
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(statusColor)
            }
            .frame(width: 26, height: 26)
            .shadow(color: statusColor.opacity(0.35), radius: 3)
        case .failure:
            ZStack {
                Circle().fill(statusColor.opacity(0.16))
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(statusColor)
            }
            .frame(width: 26, height: 26)
            .shadow(color: statusColor.opacity(0.30), radius: 3)
        case .cancelled:
            ZStack {
                Circle().fill(accent.opacity(0.12))
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 26, height: 26)
        }
    }

    // MARK: - Test aggregate

    private var primaryTestTask: TestEnvironmentReleaseTask? {
        let tasks = center.tasks.filter { !$0.isArchived }
        if let running = tasks.first(where: { $0.phase == .running }) {
            return running
        }
        if let queued = tasks.first(where: { $0.phase == .queued }) {
            return queued
        }
        if let draft = tasks.first(where: { $0.phase == .draft }) {
            return draft
        }
        return tasks.max { lhs, rhs in
            let left = lhs.finishedAt ?? lhs.createdAt
            let right = rhs.finishedAt ?? rhs.createdAt
            return left < right
        }
    }

    private var testAggregateStatus: DockAggregateStatus {
        let tasks = center.tasks.filter { !$0.isArchived }
        if tasks.contains(where: { $0.phase == .running }) {
            return .running
        }
        if tasks.contains(where: { $0.phase == .queued || $0.phase == .draft }) {
            return .queued
        }
        if tasks.contains(where: { $0.phase == .failed }) {
            return .failure
        }
        if tasks.contains(where: { $0.phase == .succeeded }) {
            return .success
        }
        return .cancelled
    }

    private var testAggregateProgress: Double {
        guard let task = primaryTestTask else { return 0 }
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

    private var testAggregateProgressName: String {
        guard let task = primaryTestTask else { return L10n.t("测试发布") }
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

    // MARK: - Production aggregate

    private var primaryProductionTask: ProductionReleaseTask? {
        let tasks = center.productionTasks.filter { !$0.isArchived }
        if let running = tasks.first(where: { $0.phase == .running }) {
            return running
        }
        return tasks.max { lhs, rhs in
            let left = lhs.finishedAt ?? lhs.createdAt
            let right = rhs.finishedAt ?? rhs.createdAt
            return left < right
        }
    }

    private var productionAggregateStatus: DockAggregateStatus {
        let tasks = center.productionTasks.filter { !$0.isArchived }
        if tasks.contains(where: { $0.phase == .running }) {
            return .running
        }
        if tasks.contains(where: { $0.phase == .failed }) {
            return .failure
        }
        if tasks.contains(where: { $0.phase == .succeeded }) {
            return .success
        }
        return .cancelled
    }

    private var productionAggregateProgress: Double {
        guard let task = primaryProductionTask else { return 0 }
        switch task.phase {
        case .running:
            let total = max(task.steps.count, 1)
            let runningBonus = task.runningStep == nil ? 0 : (0.5 / Double(total))
            return min(1, max(0, task.progressFraction + runningBonus))
        case .succeeded:
            return 1
        case .failed, .cancelled:
            return task.progressFraction
        }
    }

    // MARK: - Expanded panel

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 0.6)

            if showsArchive {
                archiveFilterBar
                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(height: 0.6)
            }

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    taskListContent
                }
                .padding(10)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: DockScrollContentHeightKey.self,
                            value: proxy.size.height
                        )
                    }
                )
            }
            .frame(height: min(max(scrollContentHeight, 64), 390))
            .onPreferenceChange(DockScrollContentHeightKey.self) { height in
                scrollContentHeight = height
            }

            if showsArchive {
                archiveFooter
            } else if center.hasFinishedTasks {
                normalFooter
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(KnotTheme.Colors.nimbleCardBackground)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 8)
        .confirmationDialog(
            L10n.t("确认删除选中的归档任务？"),
            isPresented: $showBatchDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.t("批量删除"), role: .destructive) {
                deleteSelectedArchivedTasks()
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            Text(verbatim: L10n.tFormat(
                "将永久删除选中的 %d 条归档任务，删除后无法恢复。",
                archivedSelection.count
            ))
        }
        .confirmationDialog(
            L10n.t("确认清空全部归档任务？"),
            isPresented: $showClearArchiveConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.t("一键清空"), role: .destructive) {
                center.clearArchivedTasks()
                archivedSelection.removeAll()
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            Text(L10n.t("将永久删除全部已归档任务，删除后无法恢复。"))
        }
    }

    private var panelHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: showsArchive ? "archivebox.fill" : "tray.and.arrow.down.fill")
                .font(KnotTheme.Fonts.captionMedium)
                .foregroundStyle(showsArchive ? .secondary : KnotTheme.Colors.nimbleModified)
            VStack(alignment: .leading, spacing: 1) {
                Text(showsArchive ? L10n.t("已归档发布") : L10n.t("发布任务"))
                    .font(KnotTheme.Fonts.bodyLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text(verbatim: showsArchive
                    ? L10n.tFormat("共 %d 条归档记录", center.archivedTaskCount)
                    : summaryText)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if !showsArchive, center.runningCount > 0 || center.productionRunningCount > 0 {
                ProgressView().controlSize(.mini)
            }
            if center.archivedTaskCount > 0 || showsArchive {
                Button {
                    toggleArchiveView()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showsArchive ? "arrow.uturn.backward" : "archivebox")
                            .font(.system(size: 10, weight: .semibold))
                        Text(verbatim: showsArchive
                            ? L10n.t("返回任务")
                            : L10n.tFormat("已归档 %d", center.archivedTaskCount))
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .help(showsArchive ? L10n.t("返回发布任务列表") : L10n.t("查看已归档的发布任务"))
            }
            if center.hasVisibleTasks {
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
            }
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
    }

    private var archiveFilterBar: some View {
        HStack(spacing: 6) {
            ForEach(DockArchiveFilter.allCases) { filter in
                Button(filter.title) {
                    archiveFilter = filter
                    archivedSelection.removeAll()
                }
                .buttonStyle(KnotCapsuleButtonStyle(
                    archiveFilter == filter ? .primary : .secondary,
                    size: .compact
                ))
            }
            Spacer(minLength: 4)
            if !archivedSelection.isEmpty {
                Button(L10n.t("取消选择")) {
                    archivedSelection.removeAll()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private var taskListContent: some View {
        if showsArchive {
            archivedTaskListContent
        } else {
            normalTaskListContent
        }
    }

    @ViewBuilder
    private var normalTaskListContent: some View {
        if orderedTestTasks.isEmpty && orderedProductionTasks.isEmpty {
            emptyTaskListMessage(L10n.t("暂无发布任务"))
        } else {
            if !orderedTestTasks.isEmpty {
                sectionHeader(
                    kind: .test,
                    count: orderedTestTasks.count,
                    activeCount: center.tasks.filter {
                        !$0.isArchived && ($0.phase == .running || $0.phase == .queued)
                    }.count
                )
                ForEach(orderedTestTasks) { task in
                    TestEnvironmentTaskCard(
                        task: task,
                        center: center,
                        now: now,
                        onOpenDetail: { detailSelection = .test(task) }
                    )
                }
            }
            if !orderedProductionTasks.isEmpty {
                sectionHeader(
                    kind: .production,
                    count: orderedProductionTasks.count,
                    activeCount: center.productionTasks.filter {
                        !$0.isArchived && $0.phase.isActive
                    }.count
                )
                ForEach(orderedProductionTasks) { task in
                    ProductionReleaseTaskCard(
                        task: task,
                        center: center,
                        now: now,
                        onOpenDetail: { detailSelection = .production(task) }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var archivedTaskListContent: some View {
        let testTasks = archivedTestTasks
        let productionTasks = archivedProductionTasks
        if testTasks.isEmpty && productionTasks.isEmpty {
            emptyTaskListMessage(L10n.t("暂无归档任务"))
        } else {
            if !testTasks.isEmpty {
                sectionHeader(kind: .test, count: testTasks.count, activeCount: 0)
                ForEach(testTasks) { task in
                    TestEnvironmentTaskCard(
                        task: task,
                        center: center,
                        now: now,
                        isArchivedContext: true,
                        isSelected: archivedSelection.contains(.test(task.id)),
                        onToggleSelection: { toggleArchivedSelection(.test(task.id)) },
                        onOpenDetail: { detailSelection = .test(task) }
                    )
                }
            }
            if !productionTasks.isEmpty {
                sectionHeader(kind: .production, count: productionTasks.count, activeCount: 0)
                ForEach(productionTasks) { task in
                    ProductionReleaseTaskCard(
                        task: task,
                        center: center,
                        now: now,
                        isArchivedContext: true,
                        isSelected: archivedSelection.contains(.production(task.id)),
                        onToggleSelection: { toggleArchivedSelection(.production(task.id)) },
                        onOpenDetail: { detailSelection = .production(task) }
                    )
                }
            }
        }
    }

    private func emptyTaskListMessage(_ message: String) -> some View {
        Text(verbatim: message)
            .font(KnotTheme.Fonts.footnote)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 22)
    }

    private var normalFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 0.6)
            HStack(spacing: 8) {
                Text(L10n.t("点击任务卡片可查看完整流程"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(L10n.t("清除已完成")) {
                    center.clearFinished()
                    archivedSelection.removeAll()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .help(L10n.t("将已完成任务移入已归档"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private var archiveFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 0.6)
            HStack(spacing: 6) {
                Text(verbatim: archivedSelection.isEmpty
                    ? L10n.t("勾选归档任务后可批量删除")
                    : L10n.tFormat("已选 %d 项", archivedSelection.count))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(L10n.t("批量删除")) {
                    showBatchDeleteConfirmation = true
                }
                .buttonStyle(KnotCapsuleButtonStyle(.destructive, size: .compact))
                .disabled(archivedSelection.isEmpty)
                .help(archivedSelection.isEmpty
                    ? L10n.t("请先勾选要删除的归档任务")
                    : L10n.t("删除选中的归档任务"))
                Button(L10n.t("一键清空")) {
                    showClearArchiveConfirmation = true
                }
                .buttonStyle(KnotCapsuleButtonStyle(.destructive, size: .compact))
                .disabled(center.archivedTaskCount == 0)
                .help(L10n.t("清空全部已归档任务"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private func toggleArchiveView() {
        showsArchive.toggle()
        archiveFilter = .all
        archivedSelection.removeAll()
    }

    private func toggleArchivedSelection(_ key: ArchivedTaskKey) {
        if archivedSelection.contains(key) {
            archivedSelection.remove(key)
        } else {
            archivedSelection.insert(key)
        }
    }

    private func deleteSelectedArchivedTasks() {
        var testIDs: Set<UUID> = []
        var productionIDs: Set<UUID> = []
        for key in archivedSelection {
            switch key {
            case .test(let id): testIDs.insert(id)
            case .production(let id): productionIDs.insert(id)
            }
        }
        center.deleteArchivedTasks(testIDs: testIDs, productionIDs: productionIDs)
        archivedSelection.removeAll()
    }

    private func sectionHeader(
        kind: ReleaseDockKind,
        count: Int,
        activeCount: Int
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: kind.icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(kind.accent)
            Text(verbatim: kind.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(kind.accent)
            Text(verbatim: "\(count)")
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
            if activeCount > 0 {
                Text(verbatim: L10n.tFormat("%d 进行中", activeCount))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }

    private var summaryText: String {
        var parts: [String] = []
        if center.runningCount > 0 {
            parts.append(L10n.tFormat("测试 %d 进行中", center.runningCount))
        }
        if center.queuedCount > 0 {
            parts.append(L10n.tFormat("测试 %d 排队中", center.queuedCount))
        }
        let drafts = center.tasks.filter { !$0.isArchived && $0.phase == .draft }.count
        if drafts > 0 {
            parts.append(L10n.tFormat("测试 %d 待开始", drafts))
        }
        if center.productionRunningCount > 0 {
            parts.append(L10n.tFormat("生产 %d 进行中", center.productionRunningCount))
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

    private func shortDurationText(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded()))
        if seconds < 60 { return L10n.tFormat("%d 秒", seconds) }
        let minutes = seconds / 60
        let remaining = seconds % 60
        return L10n.tFormat("%d 分 %d 秒", minutes, remaining)
    }
}

// MARK: - Test task card

private struct TestEnvironmentTaskCard: View {
    @ObservedObject var task: TestEnvironmentReleaseTask
    @ObservedObject var center: TestEnvironmentReleaseCenter
    @EnvironmentObject private var appModel: AppModel
    let now: Date
    var isArchivedContext = false
    var isSelected: Bool? = nil
    var onToggleSelection: (() -> Void)? = nil
    let onOpenDetail: () -> Void

    private var accent: Color { ReleaseDockPalette.testAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let isSelected {
                    Button {
                        onToggleSelection?()
                    } label: {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isSelected ? accent : Color.secondary)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("选择归档任务"))
                }
                ReleaseTypeBadge(
                    title: ReleaseDockKind.test.title,
                    systemImage: ReleaseDockKind.test.icon,
                    color: accent
                )
                Text(verbatim: task.projectName)
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                phaseBadge
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }

            Text(verbatim: branchSummary)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(branchSummary)

            Text(verbatim: L10n.tFormat("创建时间：%@", formattedReleaseTaskCreatedAt(task.createdAt)))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .lineLimit(1)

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
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            accent.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(0.20), lineWidth: 0.6)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onOpenDetail)
        .help(L10n.t("点击查看完整发布流程"))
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
        case .queued: return accent
        case .running: return accent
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
                .tint(accent)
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
                if !isArchivedContext {
                    Button(L10n.t("重试")) {
                        center.retry(taskID: task.id)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                    Button(L10n.t("归档")) {
                        center.remove(taskID: task.id)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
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
                if !isArchivedContext {
                    Button(L10n.t("归档")) {
                        center.remove(taskID: task.id)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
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
            step.displayTitle
        )
    }
}

// MARK: - Production task card

private struct ProductionReleaseTaskCard: View {
    @ObservedObject var task: ProductionReleaseTask
    @ObservedObject var center: TestEnvironmentReleaseCenter
    let now: Date
    var isArchivedContext = false
    var isSelected: Bool? = nil
    var onToggleSelection: (() -> Void)? = nil
    let onOpenDetail: () -> Void

    private var accent: Color { ReleaseDockPalette.productionAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let isSelected {
                    Button {
                        onToggleSelection?()
                    } label: {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isSelected ? accent : Color.secondary)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("选择归档任务"))
                }
                ReleaseTypeBadge(
                    title: ReleaseDockKind.production.title,
                    systemImage: ReleaseDockKind.production.icon,
                    color: accent
                )
                Text(verbatim: task.projectName)
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                phaseBadge
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }

            Text(verbatim: branchSummary)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(branchSummary)

            Text(verbatim: L10n.tFormat("创建时间：%@", formattedReleaseTaskCreatedAt(task.createdAt)))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            if let meta = metaLine {
                Text(verbatim: meta)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            switch task.phase {
            case .running:
                runningContent
            case .succeeded:
                finishedContent(message: L10n.tFormat("已完成，耗时 %@。", durationText))
            case .failed:
                failedContent
            case .cancelled:
                finishedContent(message: L10n.t("已取消。"))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            accent.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(0.24), lineWidth: 0.6)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onOpenDetail)
        .help(L10n.t("点击查看完整发布流程"))
    }

    private var branchSummary: String {
        "\(task.sourceBranch) → \(task.releaseBranch)"
    }

    private var metaLine: String? {
        var parts: [String] = []
        if task.isCreateRelease {
            parts.append(L10n.tFormat("版本 %@", task.version))
            let name = task.configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { parts.append(name) }
        }
        parts.append(L10n.tFormat("基线 %@", task.baseBranch))
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var phaseTitle: String {
        switch task.phase {
        case .running: return L10n.t("运行中")
        case .succeeded: return L10n.t("已完成")
        case .failed: return L10n.t("失败")
        case .cancelled: return L10n.t("已取消")
        }
    }

    private var phaseColor: Color {
        switch task.phase {
        case .running: return accent
        case .succeeded: return KnotTheme.Colors.nimblePositive
        case .failed: return KnotTheme.Colors.nimbleNegative
        case .cancelled: return .secondary
        }
    }

    private var phaseBadge: some View {
        Text(verbatim: phaseTitle)
            .font(KnotTheme.Fonts.captionMedium)
            .foregroundStyle(phaseColor)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(phaseColor.opacity(0.12), in: Capsule())
    }

    private var runningContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let step = task.runningStep {
                Text(verbatim: L10n.tFormat(
                    "步骤 %d / %d · %@",
                    (task.steps.firstIndex(of: step) ?? 0) + 1,
                    task.steps.count,
                    task.stepTitle(step)
                ))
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
                .tint(accent)
            HStack(spacing: 6) {
                if let duration = task.duration {
                    Text(verbatim: L10n.tFormat("已用时 %@", durationText(duration)))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                Button(L10n.t("取消")) {
                    center.cancelProductionTask(id: task.id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
    }

    private var failedContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: task.errorMessage ?? L10n.t("生产发布失败。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if !isArchivedContext {
                    Button(L10n.t("归档")) {
                        center.removeProductionTask(id: task.id)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
            }
        }
    }

    private func finishedContent(message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: message)
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if !isArchivedContext {
                    Button(L10n.t("归档")) {
                        center.removeProductionTask(id: task.id)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
            }
        }
    }

    private var durationText: String {
        guard let duration = task.duration else { return "—" }
        return durationText(duration)
    }

    private func durationText(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded()))
        if seconds < 60 { return L10n.tFormat("%d 秒", seconds) }
        return L10n.tFormat("%d 分 %d 秒", seconds / 60, seconds % 60)
    }
}
