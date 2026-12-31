import Combine
import Foundation
import GitKit
import PlatformKit

/// 单个测试环境发布任务：由项目配置的测试发布流程节点驱动，可在草稿、排队、运行和结束态之间流转。
@MainActor
final class TestEnvironmentReleaseTask: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case draft
        case queued
        case running
        case succeeded
        case failed
        case cancelled

        var isActive: Bool {
            switch self {
            case .draft, .queued, .running: return true
            case .succeeded, .failed, .cancelled: return false
            }
        }

        var isTerminal: Bool { !isActive }
    }

    /// 测试发布流程中的一个可执行节点步骤。
    struct Step: Hashable, Identifiable, Sendable {
        let nodeID: UUID
        let kind: ReleaseWorkflowNode.Kind
        var id: String { nodeID.uuidString }
    }

    enum StepState: Equatable, Codable {
        case pending
        case running(String)
        case succeeded(String)
        case failed(String)
        case cancelled(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }

        var isTerminalSuccess: Bool {
            switch self {
            case .succeeded: return true
            default: return false
            }
        }
    }

    let id: UUID
    var model: RepoViewModel?
    let repositoryURL: URL
    let repositoryKey: String
    let projectName: String
    let sourceBranch: String
    let testBranch: String
    let profile: ReleaseProjectProfile
    let workflowNodes: [ReleaseWorkflowNode]
    let createdAt: Date
    let activeSteps: [Step]
    let promoteTargetOptions: [String]

    @Published var phase: Phase = .draft
    @Published var stepStates: [Step: StepState] = [:]
    @Published var droneBuildURL: URL?
    @Published var droneBuildNumber: Int?
    @Published var queuedAt: Date?
    @Published var startedAt: Date?
    @Published var finishedAt: Date?
    @Published var estimatedDuration: TimeInterval
    @Published var errorMessage: String?
    @Published var pushedCommitOID: String?
    @Published var isArchived = false
    /// 流程包含 Promote 节点且配置了多个目标时，本次测试发布选中的目标。
    @Published var selectedPromoteTarget: String?

    /// Drone 构建编号按节点与配置记录，供对应的 Promote 节点查找。
    var nodeBuildNumbers: [UUID: Int] = [:]

    var workTask: Task<Void, Never>?

    init(
        id: UUID = UUID(),
        model: RepoViewModel?,
        repositoryURL: URL,
        repositoryKey: String,
        projectName: String,
        sourceBranch: String,
        testBranch: String,
        profile: ReleaseProjectProfile,
        estimatedDuration: TimeInterval,
        createdAt: Date = Date(),
        selectedPromoteTarget: String? = nil
    ) {
        self.id = id
        self.model = model
        self.repositoryURL = repositoryURL
        self.repositoryKey = repositoryKey
        self.projectName = projectName
        self.sourceBranch = sourceBranch
        self.testBranch = testBranch
        self.profile = profile
        self.workflowNodes = profile.testWorkflowNodes
        self.createdAt = createdAt
        self.estimatedDuration = estimatedDuration
        let steps = profile.testWorkflowNodes
            .filter { $0.kind.isTestWorkflowKind }
            .map { Step(nodeID: $0.id, kind: $0.kind) }
        self.activeSteps = steps
        self.stepStates = Dictionary(uniqueKeysWithValues: steps.map { ($0, .pending) })
        let targets = Self.promoteTargetOptions(
            workflowNodes: profile.testWorkflowNodes,
            profile: profile
        )
        self.promoteTargetOptions = targets
        if let selectedPromoteTarget, targets.contains(selectedPromoteTarget) {
            self.selectedPromoteTarget = selectedPromoteTarget
        } else if targets.count == 1 {
            self.selectedPromoteTarget = targets[0]
        } else {
            self.selectedPromoteTarget = nil
        }
    }

    private static func promoteTargetOptions(
        workflowNodes: [ReleaseWorkflowNode],
        profile: ReleaseProjectProfile
    ) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for node in workflowNodes where node.kind == .dronePromote {
            let explicit = node.promoteTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            if !explicit.isEmpty { continue }
            guard let config = profile.droneConfiguration(id: node.integrationID) else { continue }
            for target in config.normalizedPromoteTargets where seen.insert(target).inserted {
                result.append(target)
            }
        }
        return result
    }

    func node(id: UUID) -> ReleaseWorkflowNode? {
        workflowNodes.first { $0.id == id }
    }

    func droneConfiguration(for node: ReleaseWorkflowNode) -> ReleaseDroneConfiguration? {
        self.profile.droneConfiguration(id: node.integrationID)
    }

    func argoCDConfiguration(for node: ReleaseWorkflowNode) -> ReleaseArgoCDConfiguration? {
        self.profile.argoCDConfiguration(id: node.integrationID)
    }

    var activeDroneConfiguration: ReleaseDroneConfiguration? {
        for node in workflowNodes where node.kind == .droneBuild || node.kind == .dronePromote {
            if let config = droneConfiguration(for: node) { return config }
        }
        return nil
    }

    var activeArgoCDConfiguration: ReleaseArgoCDConfiguration? {
        for node in workflowNodes where node.kind == .argocdDeploy {
            if let config = argoCDConfiguration(for: node) { return config }
        }
        return nil
    }

    /// 配置多个目标时需用户在测试发布窗口选择本次目标。
    var requiresPromoteTargetSelection: Bool {
        promoteTargetOptions.count > 1
    }

    /// 本次发布对指定 Promote 节点实际使用的目标。
    func effectivePromoteTarget(for node: ReleaseWorkflowNode) -> String? {
        let explicit = node.promoteTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty { return explicit }
        guard let config = droneConfiguration(for: node) else { return nil }
        let targets = config.normalizedPromoteTargets
        guard !targets.isEmpty else { return nil }
        if let selected = selectedPromoteTarget?.trimmingCharacters(in: .whitespacesAndNewlines),
           targets.contains(selected) {
            return selected
        }
        return targets.count == 1 ? targets[0] : nil
    }

    /// 兼容旧调用：返回第一个 Promote 节点的有效目标。
    var effectivePromoteTarget: String? {
        guard let node = workflowNodes.first(where: { $0.kind == .dronePromote }) else {
            return nil
        }
        return effectivePromoteTarget(for: node)
    }

    func selectPromoteTarget(_ target: String) {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, promoteTargetOptions.contains(trimmed) else {
            selectedPromoteTarget = nil
            return
        }
        selectedPromoteTarget = trimmed
    }

    var validationError: String? {
        guard !testBranch.isEmpty else {
            return L10n.t("当前项目尚未配置测试分支，请先在 设置 → 发布 中设置并保存。")
        }
        guard testBranch != sourceBranch else {
            return L10n.t("来源分支与测试分支不能相同。")
        }
        guard !activeSteps.isEmpty else {
            return L10n.t("当前项目尚未配置测试发布流程节点，请先在 设置 → 发布 中配置。")
        }
        if model == nil && !hasCompletedGitSteps {
            return L10n.t("所属项目尚未打开，请先打开对应项目后再继续。")
        }
        for step in activeSteps {
            guard let node = node(id: step.nodeID) else { continue }
            switch node.kind {
            case .droneBuild, .dronePromote:
                guard let config = droneConfiguration(for: node) else {
                    return L10n.t("Drone 流程节点未选择或引用的 Drone 配置不存在，请在 设置 → 发布 中重新配置。")
                }
                guard DroneAutomationService.normalizedServerURL(config.serverURL) != nil else {
                    return DroneAutomationError.invalidServerURL.errorDescription
                }
                guard DroneAutomationService.parseRepository(config.repository) != nil else {
                    return DroneAutomationError.invalidRepository.errorDescription
                }
                if node.kind == .droneBuild {
                    continue
                }
                guard let promoteTarget = effectivePromoteTarget(for: node), !promoteTarget.isEmpty else {
                    if promoteTargetOptions.count > 1 {
                        return DroneAutomationError.promoteTargetSelectionRequired.errorDescription
                    }
                    return DroneAutomationError.missingPromoteTarget.errorDescription
                }
                let hasBuildNode = activeSteps.contains { step in
                    guard step.kind == .droneBuild, let source = self.node(id: step.nodeID) else { return false }
                    return droneConfiguration(for: source)?.id == config.id
                }
                guard hasBuildNode else {
                    return L10n.t("Drone Promote 节点前需要先配置引用相同 Drone 配置的构建监控节点。")
                }
            case .argocdDeploy:
                guard let config = argoCDConfiguration(for: node) else {
                    return L10n.t("Argo CD 流程节点未选择或引用的 Argo CD 配置不存在，请在 设置 → 发布 中重新配置。")
                }
                guard ArgoCDAutomationService.normalizedServerURL(config.serverURL) != nil else {
                    return ArgoCDAutomationError.invalidServerURL.errorDescription
                }
                guard !ArgoCDAutomationService.normalizedApplication(config.application).isEmpty else {
                    return ArgoCDAutomationError.missingApplication.errorDescription
                }
            default:
                break
            }
        }
        return nil
    }

    /// 当前流程中第一个 Argo CD 节点的应用页面入口。
    var argocdApplicationURL: URL? {
        guard let node = workflowNodes.first(where: { $0.kind == .argocdDeploy }),
              let config = argoCDConfiguration(for: node) else { return nil }
        return ArgoCDAutomationService.applicationPageURL(
            serverURL: config.serverURL,
            application: config.application
        )
    }

    var hasCompletedGitSteps: Bool {
        let gitSteps = activeSteps.filter { $0.kind.isTestGitStep }
        guard !gitSteps.isEmpty else { return false }
        return gitSteps.allSatisfy { (stepStates[$0] ?? .pending).isTerminalSuccess }
    }

    func attachModel(_ model: RepoViewModel) {
        self.model = model
        objectWillChange.send()
    }

    var progressFraction: Double {
        guard !activeSteps.isEmpty else { return 0 }
        let finished = activeSteps.filter { (stepStates[$0] ?? .pending).isTerminalSuccess }.count
        return Double(finished) / Double(activeSteps.count)
    }

    var runningStep: Step? {
        activeSteps.first { (stepStates[$0] ?? .pending).isRunning }
    }

    var runningMessage: String? {
        guard let step = runningStep else { return nil }
        if case .running(let message) = stepStates[step] ?? .pending {
            return message
        }
        return nil
    }

    var currentStepIndex: Int? {
        guard let step = activeSteps.first(where: {
            switch stepStates[$0] ?? .pending {
            case .pending, .running: return true
            case .succeeded, .failed, .cancelled: return false
            }
        }) else { return nil }
        return activeSteps.firstIndex(of: step).map { $0 + 1 }
    }

    func resetForQueue() {
        for step in activeSteps {
            stepStates[step] = .pending
        }
        droneBuildURL = nil
        droneBuildNumber = nil
        nodeBuildNumbers.removeAll()
        errorMessage = nil
        pushedCommitOID = nil
        startedAt = nil
        finishedAt = nil
        queuedAt = Date()
    }

    func beginStep(_ step: Step, message: String) {
        stepStates[step] = .running(message)
    }

    func updateRunningStep(_ step: Step, message: String) {
        guard case .running = stepStates[step] ?? .pending else { return }
        stepStates[step] = .running(message)
    }

    func completeStep(_ step: Step, message: String) {
        stepStates[step] = .succeeded(message)
    }

    func markCancelled() {
        let message = L10n.t("已取消")
        for step in activeSteps {
            if case .running = stepStates[step] ?? .pending {
                stepStates[step] = .cancelled(message)
            }
        }
    }

    func failRunningStep(message: String) {
        if let step = runningStep {
            stepStates[step] = .failed(message)
        }
    }
}

/// 跨项目测试环境发布中心：维护全局队列、线程池并发数和预估完成时间。
@MainActor
final class TestEnvironmentReleaseCenter: ObservableObject {
    @Published private(set) var tasks: [TestEnvironmentReleaseTask] = []
    @Published private(set) var productionTasks: [ProductionReleaseTask] = []
    @Published var isDockVisible = false
    @Published var isDockCollapsed = false {
        didSet {
            guard !isRestoringPersistedState, oldValue != isDockCollapsed else { return }
            schedulePersist()
        }
    }

    private var activeRepositoryKeys: Set<String> = []
    private var durationEstimates: [String: TimeInterval] = [:]
    private var scheduleRetryTask: Task<Void, Never>?
    private var taskObservations: [UUID: AnyCancellable] = [:]
    private var productionTaskObservations: [UUID: AnyCancellable] = [:]
    private var estimateRefreshTasks: [UUID: Task<Void, Never>] = [:]
    private var persistTask: Task<Void, Never>?
    private var isRestoringPersistedState = false
    private let defaults: UserDefaults

    private static let gitStepsOverhead: TimeInterval = 15

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        durationEstimates = Self.loadDurationEstimates(from: defaults)
        restorePersistedState()
    }

    var runningCount: Int {
        tasks.filter { $0.phase == .running }.count
    }

    var queuedCount: Int {
        tasks.filter { $0.phase == .queued }.count
    }

    var hasActiveTasks: Bool {
        tasks.contains { $0.phase.isActive }
            || productionTasks.contains { $0.phase.isActive }
    }

    var hasFinishedTasks: Bool {
        tasks.contains { $0.phase.isTerminal && !$0.isArchived }
            || productionTasks.contains { $0.isTerminal && !$0.isArchived }
    }

    var archivedTaskCount: Int {
        tasks.filter(\.isArchived).count + productionTasks.filter(\.isArchived).count
    }

    var hasVisibleTasks: Bool {
        tasks.contains { !$0.isArchived }
            || productionTasks.contains { !$0.isArchived }
    }

    var hasAnyTasks: Bool {
        !tasks.isEmpty || !productionTasks.isEmpty
    }

    var productionRunningCount: Int {
        productionTasks.filter { $0.phase == .running }.count
    }

    /// 注册并启动一个生产发布任务；返回任务后由停靠面板展示与查看流程详情。
    @discardableResult
    func startProductionRelease(
        model: RepoViewModel,
        mode: ProductionReleaseTask.Mode,
        sourceBranch: String,
        releaseBranch: String,
        baseBranch: String,
        startPoint: String?,
        version: String,
        configuration: ReleaseConfiguration,
        profile: ReleaseProjectProfile,
        projectIdentity: ReleaseProjectIdentity?,
        releaseProjects: [ReleaseProjectMetadata]
    ) -> ProductionReleaseTask {
        let task = ProductionReleaseTask(
            model: model,
            mode: mode,
            sourceBranch: sourceBranch,
            releaseBranch: releaseBranch,
            baseBranch: baseBranch,
            startPoint: startPoint,
            version: version,
            configuration: configuration,
            profile: profile,
            projectIdentity: projectIdentity,
            releaseProjects: releaseProjects
        )
        productionTasks.append(task)
        productionTaskObservations[task.id] = task.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.schedulePersist()
        }
        isDockVisible = true
        isDockCollapsed = false
        task.start()
        return task
    }

    func cancelProductionTask(id: UUID) {
        productionTasks.first { $0.id == id }?.cancel()
    }

    func removeProductionTask(id: UUID) {
        guard let task = productionTasks.first(where: { $0.id == id }),
              task.isTerminal else { return }
        guard !task.isArchived else { return }
        task.isArchived = true
        if !hasVisibleTasks {
            isDockCollapsed = false
        }
        schedulePersist()
    }

    @discardableResult
    func addDraft(model: RepoViewModel, sourceBranch: String) -> TestEnvironmentReleaseTask {
        let identity = ReleaseProjectProfileStore.identity(for: model)
        let profile = ReleaseProjectProfileStore.profile(for: identity)
        let key = Self.repositoryKey(for: model.repositoryURL)
        let testBranch = profile.testBranch.trimmingCharacters(in: .whitespacesAndNewlines)

        if let existing = tasks.first(where: { task in
            task.repositoryKey == key
                && task.sourceBranch == sourceBranch
                && task.testBranch == testBranch
                && task.phase.isActive
        }) {
            isDockVisible = true
            isDockCollapsed = false
            return existing
        }

        let task = TestEnvironmentReleaseTask(
            model: model,
            repositoryURL: model.repositoryURL,
            repositoryKey: key,
            projectName: identity.displayName,
            sourceBranch: sourceBranch,
            testBranch: testBranch,
            profile: profile,
            estimatedDuration: estimateDuration(
                forKey: Self.estimateKey(repositoryKey: key, testBranch: testBranch),
                profile: profile
            )
        )
        tasks.append(task)
        observe(task)
        isDockVisible = true
        isDockCollapsed = false
        schedulePersist()
        refreshHistoryEstimate(for: task)
        return task
    }

    func start(taskID: UUID) {
        guard let task = task(id: taskID), task.phase == .draft else { return }
        guard task.validationError == nil else {
            task.errorMessage = task.validationError
            return
        }
        enqueue(task)
    }

    /// 手动点击「后台执行」后开始任务并收起停靠面板，不自动触发。
    func startInBackground(taskID: UUID) {
        guard let task = task(id: taskID), task.phase == .draft else { return }
        guard task.validationError == nil else {
            task.errorMessage = task.validationError
            isDockCollapsed = false
            return
        }
        isDockCollapsed = true
        enqueue(task)
    }

    func retry(taskID: UUID) {
        guard let task = task(id: taskID),
              task.phase == .failed || task.phase == .cancelled else { return }
        guard task.validationError == nil else {
            task.errorMessage = task.validationError
            return
        }
        enqueue(task)
    }

    func cancel(taskID: UUID) {
        guard let task = task(id: taskID) else { return }
        switch task.phase {
        case .draft, .queued:
            task.markCancelled()
            task.finishedAt = Date()
            task.phase = .cancelled
        case .running:
            task.phase = .cancelled
            task.finishedAt = Date()
            task.markCancelled()
            task.workTask?.cancel()
            schedule()
        case .succeeded, .failed, .cancelled:
            break
        }
    }

    func remove(taskID: UUID) {
        guard let task = task(id: taskID) else { return }
        guard task.phase != .running else { return }
        if task.phase.isTerminal {
            guard !task.isArchived else { return }
            task.isArchived = true
            if !hasVisibleTasks {
                isDockCollapsed = false
            }
            schedulePersist()
            return
        }
        tasks.removeAll { $0.id == taskID }
        forget(taskID)
        if !hasAnyTasks {
            isDockVisible = false
            isDockCollapsed = false
        }
        schedulePersist()
    }

    /// 清除已完成任务时保留历史记录，将其移入「已归档」。
    func clearFinished() {
        archiveFinishedTasks()
    }

    /// 删除选中的已归档任务（测试与生产）。
    func deleteArchivedTasks(testIDs: Set<UUID>, productionIDs: Set<UUID>) {
        let testIDsToDelete = tasks
            .filter { $0.isArchived && testIDs.contains($0.id) }
            .map(\.id)
        let productionIDsToDelete = productionTasks
            .filter { $0.isArchived && productionIDs.contains($0.id) }
            .map(\.id)
        guard !testIDsToDelete.isEmpty || !productionIDsToDelete.isEmpty else { return }
        for id in testIDsToDelete {
            forget(id)
        }
        tasks.removeAll { testIDsToDelete.contains($0.id) }
        for id in productionIDsToDelete {
            productionTaskObservations.removeValue(forKey: id)
        }
        productionTasks.removeAll { productionIDsToDelete.contains($0.id) }
        if !hasAnyTasks {
            isDockVisible = false
            isDockCollapsed = false
        }
        schedulePersist()
    }

    /// 一键清空全部已归档任务。
    func clearArchivedTasks() {
        deleteArchivedTasks(
            testIDs: Set(tasks.filter(\.isArchived).map(\.id)),
            productionIDs: Set(productionTasks.filter(\.isArchived).map(\.id))
        )
    }

    func dismissDock() {
        if hasActiveTasks {
            isDockCollapsed = true
            return
        }
        archiveFinishedTasks()
        isDockVisible = false
        isDockCollapsed = false
        schedulePersist()
    }

    private func archiveFinishedTasks() {
        var changed = false
        for task in tasks where task.phase.isTerminal && !task.isArchived {
            task.isArchived = true
            changed = true
        }
        for task in productionTasks where task.isTerminal && !task.isArchived {
            task.isArchived = true
            changed = true
        }
        guard changed else { return }
        if !hasVisibleTasks {
            isDockCollapsed = false
        }
        schedulePersist()
    }

    func refreshConcurrency() {
        schedule()
    }

    /// 将已打开的项目模型关联到恢复出的任务，并调度可继续执行的任务。
    func attachOpenModels(_ models: [RepoViewModel]) {
        var changed = false
        for task in tasks where task.phase.isActive
            && task.model == nil
            && !task.hasCompletedGitSteps {
            if let model = models.first(where: {
                Self.repositoryKey(for: $0.repositoryURL) == task.repositoryKey
            }) {
                task.attachModel(model)
                changed = true
            }
        }
        if changed {
            schedulePersist()
            schedule()
        }
    }

    /// 启动恢复：关联项目模型、刷新历史耗时并继续未完成任务。
    func resumeAfterLaunch(openModels: [RepoViewModel]) {
        attachOpenModels(openModels)
        for task in tasks where task.activeDroneConfiguration != nil && task.phase.isActive {
            refreshHistoryEstimate(for: task)
        }
        schedule()
    }

    func queuePosition(for task: TestEnvironmentReleaseTask) -> Int? {
        guard task.phase == .queued else { return nil }
        let queued = tasks.filter { $0.phase == .queued }
        guard let index = queued.firstIndex(where: { $0.id == task.id }) else { return nil }
        return index + 1
    }

    func estimatedFinishDate(
        for task: TestEnvironmentReleaseTask,
        now: Date = Date()
    ) -> Date? {
        estimatedFinishDates(now: now)[task.id]
    }

    func overallEstimatedFinishDate(now: Date = Date()) -> Date? {
        estimatedFinishDates(now: now)
            .filter { id, _ in
                tasks.first(where: { $0.id == id })?.phase.isActive == true
            }
            .values
            .max()
    }

    // MARK: - Scheduling

    private func task(id: UUID) -> TestEnvironmentReleaseTask? {
        tasks.first { $0.id == id }
    }

    private func enqueue(_ task: TestEnvironmentReleaseTask) {
        task.resetForQueue()
        task.estimatedDuration = estimateDuration(
            forKey: Self.estimateKey(repositoryKey: task.repositoryKey, testBranch: task.testBranch),
            profile: task.profile
        )
        task.phase = .queued
        schedulePersist()
        schedule()
        refreshHistoryEstimate(for: task)
    }

    private func schedule() {
        scheduleRetryTask?.cancel()
        scheduleRetryTask = nil

        let limit = TestEnvironmentReleaseSettings.currentConcurrency()
        var running = tasks.filter { $0.phase == .running }.count
        var deferredByBusyRepo = false

        for task in tasks where task.phase == .queued {
            if running >= limit { break }
            if activeRepositoryKeys.contains(task.repositoryKey) { continue }
            if !task.hasCompletedGitSteps && task.model == nil { continue }
            if task.model?.isBusy == true {
                deferredByBusyRepo = true
                continue
            }
            activeRepositoryKeys.insert(task.repositoryKey)
            running += 1
            task.phase = .running
            task.startedAt = Date()
            task.finishedAt = nil
            task.errorMessage = nil
            let work = Task { @MainActor [weak self, weak task] in
                guard let self, let task else { return }
                await self.execute(task)
            }
            task.workTask = work
        }

        if deferredByBusyRepo && tasks.contains(where: { $0.phase == .queued }) {
            scheduleRetryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self?.schedule()
            }
        }
    }

    private func execute(_ task: TestEnvironmentReleaseTask) async {
        var succeeded = false
        defer {
            task.workTask = nil
            if task.finishedAt == nil {
                task.finishedAt = Date()
            }
            activeRepositoryKeys.remove(task.repositoryKey)
            if succeeded {
                task.phase = .succeeded
                recordDuration(for: task)
            }
            schedulePersist()
            schedule()
        }

        do {
            try Task.checkCancellation()
            for step in task.activeSteps {
                if task.stepStates[step]?.isTerminalSuccess == true { continue }
                guard let node = task.node(id: step.nodeID) else {
                    throw GitError.invalidOutput(
                        command: "test release",
                        detail: L10n.t("测试发布流程节点不存在，请重新配置后重试。")
                    )
                }
                try Task.checkCancellation()
                try await execute(step: step, node: node, task: task)
            }
            try Task.checkCancellation()
            task.finishedAt = Date()
            succeeded = true
        } catch is CancellationError {
            task.markCancelled()
            task.phase = .cancelled
        } catch {
            if Task.isCancelled {
                task.markCancelled()
                task.phase = .cancelled
            } else {
                let message = task.model?.describe(error)
                    ?? (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                task.failRunningStep(message: message)
                task.errorMessage = message
                task.phase = .failed
            }
        }
    }

    private func execute(
        step: TestEnvironmentReleaseTask.Step,
        node: ReleaseWorkflowNode,
        task: TestEnvironmentReleaseTask
    ) async throws {
        switch node.kind {
        case .pullTestBranch:
            guard let model = task.model else {
                throw GitError.invalidOutput(
                    command: "test release",
                    detail: L10n.t("所属项目尚未打开，请先打开对应项目后再继续。")
                )
            }
            task.beginStep(
                step,
                message: L10n.tFormat("正在拉取最新测试分支 %@…", task.testBranch)
            )
            try await model.prepareTestBranchForRelease(name: task.testBranch)
            try Task.checkCancellation()
            task.completeStep(
                step,
                message: L10n.tFormat("测试分支 %@ 已更新到最新。", task.testBranch)
            )

        case .mergeSourceToTest:
            guard let model = task.model else {
                throw GitError.invalidOutput(
                    command: "test release",
                    detail: L10n.t("所属项目尚未打开，请先打开对应项目后再继续。")
                )
            }
            task.beginStep(
                step,
                message: L10n.tFormat("正在拉取最新测试分支 %@…", task.testBranch)
            )
            try await model.prepareTestBranchForRelease(name: task.testBranch)
            try Task.checkCancellation()
            task.updateRunningStep(
                step,
                message: L10n.tFormat(
                    "正在将 %@ 合并到 %@…",
                    task.sourceBranch,
                    task.testBranch
                )
            )
            _ = try await model.mergeMainBranchForSync(
                source: task.sourceBranch,
                target: task.testBranch,
                conflictResolver: ReleaseAIConflictResolver.resolver(
                    operation: L10n.t("测试发布合并")
                )
            )
            try Task.checkCancellation()
            task.completeStep(
                step,
                message: L10n.tFormat("已将 %@ 合并到 %@。", task.sourceBranch, task.testBranch)
            )

        case .pushTestBranch:
            guard let model = task.model else {
                throw GitError.invalidOutput(
                    command: "test release",
                    detail: L10n.t("所属项目尚未打开，请先打开对应项目后再继续。")
                )
            }
            let mergedOID = model.snapshot.refs.first {
                $0.kind == .branch && $0.shortName == task.testBranch
            }?.oid
            task.beginStep(
                step,
                message: L10n.tFormat("正在推送测试分支 %@…", task.testBranch)
            )
            _ = try await model.pushReleaseBranch(task.testBranch)
            try Task.checkCancellation()
            let pushedOID = model.snapshot.refs.first {
                $0.kind == .branch && $0.shortName == task.testBranch
            }?.oid ?? mergedOID ?? ""
            if !pushedOID.isEmpty {
                task.pushedCommitOID = pushedOID
            }
            task.completeStep(
                step,
                message: L10n.tFormat("已推送测试分支 %@ 到远端。", task.testBranch)
            )

        case .droneBuild:
            guard let config = task.droneConfiguration(for: node) else {
                throw GitError.invalidOutput(
                    command: "drone",
                    detail: L10n.t("Drone 流程节点引用的配置不存在，请在 设置 → 发布 中重新配置。")
                )
            }
            task.beginStep(step, message: L10n.t("正在读取 Drone 访问令牌…"))
            let token = await Task.detached(priority: .utility) {
                DroneCredentialStore.token(for: config)
            }.value
            guard let token, !token.isEmpty else {
                throw DroneAutomationError.missingTokenForConfiguration(config.displayName)
            }
            try Task.checkCancellation()
            let pushedOID = task.pushedCommitOID
                ?? task.model?.snapshot.refs.first {
                    $0.kind == .branch && $0.shortName == task.testBranch
                }?.oid
                ?? ""
            guard !pushedOID.isEmpty else {
                throw GitError.invalidOutput(
                    command: "drone",
                    detail: L10n.t("缺少已推送提交信息，无法继续监控 Drone 构建，请重新发布。")
                )
            }
            task.beginStep(
                step,
                message: L10n.tFormat(
                    "正在等待 Drone 配置“%@”为分支 %@ 创建构建…",
                    config.displayName,
                    task.testBranch
                )
            )
            let taskID = task.id
            let waitTimeout = TestEnvironmentReleaseSettings.currentDroneWaitTimeout()
            let build = try await DroneAutomationService.waitForSuccessfulBuild(
                serverURL: config.serverURL,
                repository: config.repository,
                branch: task.testBranch,
                commitOID: pushedOID,
                token: token,
                creationTimeout: waitTimeout,
                buildTimeout: waitTimeout,
                onProgress: { [weak self] message in
                    Task { @MainActor in
                        self?.task(id: taskID)?
                            .updateRunningStep(step, message: message)
                    }
                }
            )
            try Task.checkCancellation()
            task.nodeBuildNumbers[node.id] = build.number
            task.droneBuildNumber = build.number
            task.droneBuildURL = DroneAutomationService.buildPageURL(
                serverURL: config.serverURL,
                repository: config.repository,
                buildNumber: build.number
            )
            task.completeStep(
                step,
                message: L10n.tFormat(
                    "Drone 配置“%@”构建 #%d 打包成功。",
                    config.displayName,
                    build.number
                )
            )

        case .dronePromote:
            guard let config = task.droneConfiguration(for: node) else {
                throw GitError.invalidOutput(
                    command: "drone",
                    detail: L10n.t("Drone 流程节点引用的配置不存在，请在 设置 → 发布 中重新配置。")
                )
            }
            guard let target = task.effectivePromoteTarget(for: node), !target.isEmpty else {
                throw DroneAutomationError.promoteTargetSelectionRequired
            }
            let buildStep = task.activeSteps.first { candidate in
                guard candidate.kind == .droneBuild,
                      let buildNode = task.node(id: candidate.nodeID) else { return false }
                return task.droneConfiguration(for: buildNode)?.id == config.id
            }
            guard let buildStep,
                  let buildNumber = task.nodeBuildNumbers[buildStep.nodeID]
                    ?? (task.activeSteps.filter { $0.kind == .droneBuild }.count == 1 ? task.droneBuildNumber : nil) else {
                throw GitError.invalidOutput(
                    command: "drone",
                    detail: L10n.t("未找到对应 Drone 构建节点或构建编号，请先执行 Drone 构建监控节点。")
                )
            }
            task.beginStep(step, message: L10n.t("正在读取 Drone 访问令牌…"))
            let token = await Task.detached(priority: .utility) {
                DroneCredentialStore.token(for: config)
            }.value
            guard let token, !token.isEmpty else {
                throw DroneAutomationError.missingTokenForConfiguration(config.displayName)
            }
            try Task.checkCancellation()
            task.beginStep(
                step,
                message: L10n.tFormat(
                    "正在触发 Drone 配置“%@”构建 #%d 自动 Promote 到 %@…",
                    config.displayName,
                    buildNumber,
                    target
                )
            )
            _ = try await DroneAutomationService.promoteBuild(
                serverURL: config.serverURL,
                repository: config.repository,
                buildNumber: buildNumber,
                targetEnvironment: target,
                token: token
            )
            try Task.checkCancellation()
            task.completeStep(
                step,
                message: L10n.tFormat(
                    "已触发 Drone 配置“%@”构建 #%d 的自动 Promote（Deployment 类型：%@）。",
                    config.displayName,
                    buildNumber,
                    target
                )
            )

        case .argocdDeploy:
            guard let config = task.argoCDConfiguration(for: node) else {
                throw GitError.invalidOutput(
                    command: "argocd",
                    detail: L10n.t("Argo CD 流程节点引用的配置不存在，请在 设置 → 发布 中重新配置。")
                )
            }
            task.beginStep(step, message: L10n.t("正在读取 Argo CD 访问令牌…"))
            let token = await Task.detached(priority: .utility) {
                ArgoCDCredentialStore.token(for: config)
            }.value
            guard let token, !token.isEmpty else {
                throw ArgoCDAutomationError.missingTokenForConfiguration(config.displayName)
            }
            try Task.checkCancellation()
            let application = ArgoCDAutomationService.normalizedApplication(config.application)
            let target = config.target.trimmingCharacters(in: .whitespacesAndNewlines)
            task.beginStep(
                step,
                message: target.isEmpty
                    ? L10n.tFormat("正在等待 Argo CD 应用 %@ 部署完成…", application)
                    : L10n.tFormat("正在等待 Argo CD 应用 %@ 的容器“%@”启动…", application, target)
            )
            let taskID = task.id
            _ = try await ArgoCDAutomationService.waitForDeployment(
                serverURL: config.serverURL,
                application: application,
                targetName: target,
                minimumPodCreatedAt: task.startedAt,
                token: token,
                onProgress: { [weak self] message in
                    Task { @MainActor in
                        self?.task(id: taskID)?
                            .updateRunningStep(step, message: message)
                    }
                }
            )
            try Task.checkCancellation()
            let message = target.isEmpty
                ? L10n.tFormat("Argo CD 应用 %@ 已同步且运行正常。", application)
                : L10n.tFormat("Argo CD 应用 %@ 已同步，容器“%@”已启动。", application, target)
            task.completeStep(step, message: message)

        default:
            break
        }
    }

    // MARK: - ETA

    private func estimatedFinishDates(now: Date) -> [UUID: Date] {
        var result: [UUID: Date] = [:]
        let limit = max(1, TestEnvironmentReleaseSettings.currentConcurrency())
        var slotTimes: [Date] = []
        var repoBusyUntil: [String: Date] = [:]

        for task in tasks where task.phase == .running {
            let start = task.startedAt ?? now
            var finish = start.addingTimeInterval(max(task.estimatedDuration, 20))
            if finish < now {
                finish = now.addingTimeInterval(15)
            }
            result[task.id] = finish
            slotTimes.append(finish)
            repoBusyUntil[task.repositoryKey] = max(
                repoBusyUntil[task.repositoryKey] ?? .distantPast,
                finish
            )
        }
        while slotTimes.count < limit {
            slotTimes.append(now)
        }
        slotTimes.sort()

        for task in tasks where task.phase == .queued {
            let repoFree = max(repoBusyUntil[task.repositoryKey] ?? now, now)
            let bestIndex = slotTimes.indices.min { lhs, rhs in
                max(slotTimes[lhs], repoFree) < max(slotTimes[rhs], repoFree)
            } ?? 0
            let start = max(slotTimes[bestIndex], repoFree)
            let finish = start.addingTimeInterval(max(task.estimatedDuration, 10))
            result[task.id] = finish
            slotTimes[bestIndex] = finish
            repoBusyUntil[task.repositoryKey] = finish
        }
        return result
    }

    private func refreshHistoryEstimate(for task: TestEnvironmentReleaseTask) {
        guard let config = task.activeDroneConfiguration else { return }
        let serverURL = config.serverURL
        let repository = config.repository
        let branch = task.testBranch
        guard DroneAutomationService.normalizedServerURL(serverURL) != nil,
              DroneAutomationService.parseRepository(repository) != nil,
              !branch.isEmpty else {
            return
        }
        estimateRefreshTasks[task.id]?.cancel()
        let taskID = task.id
        let work = Task { @MainActor [weak self, weak task] in
            let token = await Task.detached(priority: .utility) {
                DroneCredentialStore.token(for: config)
            }.value
            guard let token, !token.isEmpty, !Task.isCancelled else { return }
            let average = try? await DroneAutomationService.averageSuccessfulBuildDuration(
                serverURL: serverURL,
                repository: repository,
                branch: branch,
                token: token
            )
            guard let self, let task, let average, !Task.isCancelled else { return }
            guard self.tasks.contains(where: { $0.id == taskID }), task.phase.isActive else {
                return
            }
            let estimate = max(average + Self.gitStepsOverhead, 20)
            task.estimatedDuration = estimate
            let key = Self.estimateKey(
                repositoryKey: task.repositoryKey,
                testBranch: task.testBranch
            )
            self.durationEstimates[key] = estimate
            self.saveDurationEstimates()
            self.estimateRefreshTasks[taskID] = nil
        }
        estimateRefreshTasks[task.id] = work
    }

    private func estimateDuration(
        forKey key: String,
        profile: ReleaseProjectProfile
    ) -> TimeInterval {
        if let measured = durationEstimates[key], measured > 5 {
            return measured
        }
        let usesMonitoring = profile.testWorkflowNodes.contains {
            $0.kind == .droneBuild || $0.kind == .dronePromote || $0.kind == .argocdDeploy
        }
        return usesMonitoring ? 180 : 20
    }

    private func recordDuration(for task: TestEnvironmentReleaseTask) {
        guard let started = task.startedAt,
              let finished = task.finishedAt else { return }
        let duration = finished.timeIntervalSince(started)
        guard duration > 1 else { return }
        let key = Self.estimateKey(repositoryKey: task.repositoryKey, testBranch: task.testBranch)
        if let old = durationEstimates[key] {
            durationEstimates[key] = old * 0.6 + duration * 0.4
        } else {
            durationEstimates[key] = duration
        }
        saveDurationEstimates()
    }

    private static func estimateKey(repositoryKey: String, testBranch: String) -> String {
        "\(repositoryKey)|\(testBranch)"
    }

    private static func repositoryKey(for url: URL) -> String {
        url.standardizedFileURL
            .resolvingSymlinksInPath()
            .path
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }

    private static func loadDurationEstimates(from defaults: UserDefaults) -> [String: TimeInterval] {
        guard let data = defaults.data(forKey: TestEnvironmentReleaseSettings.durationEstimatesKey),
              let values = try? JSONDecoder().decode([String: Double].self, from: data) else {
            return [:]
        }
        return values.filter { $0.value > 0 }
    }

    private func saveDurationEstimates() {
        guard let data = try? JSONEncoder().encode(durationEstimates) else { return }
        defaults.set(data, forKey: TestEnvironmentReleaseSettings.durationEstimatesKey)
    }

    // MARK: - Persistence

    private func observe(_ task: TestEnvironmentReleaseTask) {
        taskObservations[task.id] = task.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.schedulePersist()
        }
    }

    private func forget(_ taskID: UUID) {
        taskObservations.removeValue(forKey: taskID)
        estimateRefreshTasks[taskID]?.cancel()
        estimateRefreshTasks.removeValue(forKey: taskID)
    }

    private func schedulePersist() {
        guard !isRestoringPersistedState else { return }
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            self?.persistTasksNow()
        }
    }

    private func persistTasksNow() {
        guard !tasks.isEmpty || !productionTasks.isEmpty else {
            defaults.removeObject(forKey: TestEnvironmentReleaseSettings.persistedTasksKey)
            return
        }
        let snapshot = PersistedState(
            tasks: tasks.map { task in
                PersistedTask(
                    id: task.id,
                    repositoryPath: task.repositoryURL.path,
                    repositoryKey: task.repositoryKey,
                    projectName: task.projectName,
                    sourceBranch: task.sourceBranch,
                    testBranch: task.testBranch,
                    profile: task.profile,
                    selectedPromoteTarget: task.selectedPromoteTarget,
                    phase: Self.phaseKey(task.phase),
                    stepStates: Dictionary(
                        uniqueKeysWithValues: task.activeSteps.map {
                            ($0.id, task.stepStates[$0] ?? .pending)
                        }
                    ),
                    nodeBuildNumbers: Dictionary(
                        uniqueKeysWithValues: task.nodeBuildNumbers.map {
                            ($0.key.uuidString, $0.value)
                        }
                    ),
                    droneBuildURL: task.droneBuildURL,
                    droneBuildNumber: task.droneBuildNumber,
                    queuedAt: task.queuedAt,
                    startedAt: task.startedAt,
                    finishedAt: task.finishedAt,
                    estimatedDuration: task.estimatedDuration,
                    errorMessage: task.errorMessage,
                    pushedCommitOID: task.pushedCommitOID,
                    createdAt: task.createdAt,
                    isArchived: task.isArchived
                )
            },
            productionTasks: productionTasks.map { task in
                PersistedProductionTask(
                    id: task.id,
                    repositoryPath: task.repositoryURL.path,
                    projectName: task.projectName,
                    mode: task.mode == .createRelease ? "createRelease" : "mergeToReleaseBranch",
                    sourceBranch: task.sourceBranch,
                    releaseBranch: task.releaseBranch,
                    baseBranch: task.baseBranch,
                    startPoint: task.startPoint,
                    version: task.version,
                    configuration: task.configuration,
                    profile: task.profile,
                    projectIdentity: task.projectIdentity,
                    releaseProjects: task.releaseProjects,
                    phase: Self.productionPhaseKey(task.phase),
                    stepStates: Dictionary(
                        uniqueKeysWithValues: task.steps.map {
                            ($0.id, task.stepStates[$0] ?? .pending)
                        }
                    ),
                    startedAt: task.startedAt,
                    finishedAt: task.finishedAt,
                    pullRequestLinks: task.pullRequestURLs
                        .sorted { $0.key.uuidString < $1.key.uuidString }
                        .map { PersistedProductionLink(nodeID: $0.key, url: $0.value) },
                    droneBuildLinks: task.droneBuildURLs
                        .sorted { $0.key.uuidString < $1.key.uuidString }
                        .map { PersistedProductionLink(nodeID: $0.key, url: $0.value) },
                    waitTagMessages: task.waitTagBuildMessages
                        .sorted { $0.key.uuidString < $1.key.uuidString }
                        .map { PersistedProductionMessage(nodeID: $0.key, message: $0.value) },
                    errorMessage: task.errorMessage,
                    createdAt: task.createdAt,
                    isArchived: task.isArchived
                )
            },
            isDockCollapsed: isDockCollapsed
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: TestEnvironmentReleaseSettings.persistedTasksKey)
    }

    private func restorePersistedState() {
        guard let data = defaults.data(
            forKey: TestEnvironmentReleaseSettings.persistedTasksKey
        ),
        let saved = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return
        }
        let savedProductionTasks = saved.productionTasks ?? []
        guard !saved.tasks.isEmpty || !savedProductionTasks.isEmpty else {
            return
        }
        isRestoringPersistedState = true
        defer { isRestoringPersistedState = false }
        for item in saved.tasks {
            let url = URL(fileURLWithPath: item.repositoryPath)
            let task = TestEnvironmentReleaseTask(
                id: item.id,
                model: nil,
                repositoryURL: url,
                repositoryKey: item.repositoryKey,
                projectName: item.projectName,
                sourceBranch: item.sourceBranch,
                testBranch: item.testBranch,
                profile: item.profile,
                estimatedDuration: item.estimatedDuration,
                createdAt: item.createdAt,
                selectedPromoteTarget: item.selectedPromoteTarget
            )
            var restoredSteps: [TestEnvironmentReleaseTask.Step: TestEnvironmentReleaseTask.StepState] =
                Dictionary(uniqueKeysWithValues: task.activeSteps.map { ($0, .pending) })
            for step in task.activeSteps {
                if let stored = item.stepStates[step.id] {
                    restoredSteps[step] = stored
                } else if let legacyKey = Self.legacyStepKey(for: step.kind),
                          let stored = item.stepStates[legacyKey] {
                    restoredSteps[step] = stored
                }
            }
            task.stepStates = restoredSteps
            if let storedBuilds = item.nodeBuildNumbers {
                var restoredBuilds: [UUID: Int] = [:]
                for (rawID, number) in storedBuilds {
                    if let id = UUID(uuidString: rawID) {
                        restoredBuilds[id] = number
                    }
                }
                task.nodeBuildNumbers = restoredBuilds
            }
            task.phase = Self.restoredTestPhase(item.phase)
            task.droneBuildURL = item.droneBuildURL
            task.droneBuildNumber = item.droneBuildNumber
            task.queuedAt = item.queuedAt
            task.startedAt = item.startedAt
            task.finishedAt = item.finishedAt
            task.errorMessage = item.errorMessage
            task.pushedCommitOID = item.pushedCommitOID
            task.isArchived = item.isArchived ?? false
            tasks.append(task)
            observe(task)
        }
        for item in savedProductionTasks {
            let mode: ProductionReleaseTask.Mode = item.mode == "mergeToReleaseBranch"
                ? .mergeToReleaseBranch
                : .createRelease
            let task = ProductionReleaseTask(
                id: item.id,
                model: nil,
                repositoryURL: URL(fileURLWithPath: item.repositoryPath),
                projectName: item.projectName,
                mode: mode,
                sourceBranch: item.sourceBranch,
                releaseBranch: item.releaseBranch,
                baseBranch: item.baseBranch,
                startPoint: item.startPoint,
                version: item.version,
                configuration: item.configuration,
                profile: item.profile,
                projectIdentity: item.projectIdentity,
                releaseProjects: item.releaseProjects,
                createdAt: item.createdAt
            )
            task.stepStates = Dictionary(uniqueKeysWithValues: task.steps.map { step in
                (step, item.stepStates[step.id] ?? .pending)
            })
            task.startedAt = item.startedAt
            task.finishedAt = item.finishedAt
            task.errorMessage = item.errorMessage
            task.pullRequestURLs = Dictionary(
                uniqueKeysWithValues: item.pullRequestLinks.map { ($0.nodeID, $0.url) }
            )
            task.droneBuildURLs = Dictionary(
                uniqueKeysWithValues: item.droneBuildLinks.map { ($0.nodeID, $0.url) }
            )
            task.waitTagBuildMessages = Dictionary(
                uniqueKeysWithValues: item.waitTagMessages.map { ($0.nodeID, $0.message) }
            )
            if let phase = Self.restoredProductionPhase(item.phase) {
                task.phase = phase
            } else {
                task.phase = .running
                task.markInterruptedOnRestore()
            }
            task.isArchived = item.isArchived ?? false
            productionTasks.append(task)
            productionTaskObservations[task.id] = task.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
                self?.schedulePersist()
            }
        }
        if hasAnyTasks {
            isDockVisible = true
            isDockCollapsed = hasVisibleTasks ? saved.isDockCollapsed : false
        }
    }

    private static func legacyStepKey(for kind: ReleaseWorkflowNode.Kind) -> String? {
        switch kind {
        case .pullTestBranch: return "pullTest"
        case .mergeSourceToTest: return "mergeTest"
        case .pushTestBranch: return "pushTest"
        case .droneBuild: return "droneBuild"
        case .dronePromote: return "dronePromote"
        case .argocdDeploy: return "argocdDeploy"
        default: return nil
        }
    }

    private static func phaseKey(_ phase: TestEnvironmentReleaseTask.Phase) -> String {
        switch phase {
        case .draft: return "draft"
        case .queued: return "queued"
        case .running: return "running"
        case .succeeded: return "succeeded"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        }
    }

    private static func restoredTestPhase(_ raw: String) -> TestEnvironmentReleaseTask.Phase {
        switch raw {
        case "draft": return .draft
        case "succeeded": return .succeeded
        case "failed": return .failed
        case "cancelled": return .cancelled
        default: return .queued
        }
    }

    private static func productionPhaseKey(_ phase: ProductionReleaseTask.Phase) -> String {
        switch phase {
        case .running: return "running"
        case .succeeded: return "succeeded"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        }
    }

    private static func restoredProductionPhase(_ raw: String) -> ProductionReleaseTask.Phase? {
        switch raw {
        case "succeeded": return .succeeded
        case "failed": return .failed
        case "cancelled": return .cancelled
        default: return nil
        }
    }
}

private struct PersistedState: Codable {
    let tasks: [PersistedTask]
    let productionTasks: [PersistedProductionTask]?
    let isDockCollapsed: Bool
}

private struct PersistedTask: Codable {
    let id: UUID
    let repositoryPath: String
    let repositoryKey: String
    let projectName: String
    let sourceBranch: String
    let testBranch: String
    let profile: ReleaseProjectProfile
    let selectedPromoteTarget: String?
    let phase: String
    let stepStates: [String: TestEnvironmentReleaseTask.StepState]
    let nodeBuildNumbers: [String: Int]?
    let droneBuildURL: URL?
    let droneBuildNumber: Int?
    let queuedAt: Date?
    let startedAt: Date?
    let finishedAt: Date?
    let estimatedDuration: TimeInterval
    let errorMessage: String?
    let pushedCommitOID: String?
    let createdAt: Date
    let isArchived: Bool?
}

private struct PersistedProductionLink: Codable {
    let nodeID: UUID
    let url: URL
}

private struct PersistedProductionMessage: Codable {
    let nodeID: UUID
    let message: String
}

private struct PersistedProductionTask: Codable {
    let id: UUID
    let repositoryPath: String
    let projectName: String
    let mode: String
    let sourceBranch: String
    let releaseBranch: String
    let baseBranch: String
    let startPoint: String?
    let version: String
    let configuration: ReleaseConfiguration
    let profile: ReleaseProjectProfile
    let projectIdentity: ReleaseProjectIdentity?
    let releaseProjects: [ReleaseProjectMetadata]
    let phase: String
    let stepStates: [String: ProductionReleaseTask.StepState]
    let startedAt: Date?
    let finishedAt: Date?
    let pullRequestLinks: [PersistedProductionLink]
    let droneBuildLinks: [PersistedProductionLink]
    let waitTagMessages: [PersistedProductionMessage]
    let errorMessage: String?
    let createdAt: Date
    let isArchived: Bool?
}
