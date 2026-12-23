import Combine
import Foundation
import GitKit
import PlatformKit

/// 单个测试环境发布任务：可在草稿、排队、运行和结束态之间流转，
/// 由 ReleaseCenter 统一调度并驱动 git/Drone 步骤。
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

    enum Step: String, CaseIterable, Hashable {
        case pullTest
        case mergeTest
        case pushTest
        case droneBuild
        case dronePromote
    }

    enum StepState: Equatable {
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

    let id = UUID()
    let model: RepoViewModel
    let repositoryURL: URL
    let repositoryKey: String
    let projectName: String
    let sourceBranch: String
    let testBranch: String
    let profile: ReleaseProjectProfile
    let createdAt = Date()
    let activeSteps: [Step]

    @Published var phase: Phase = .draft
    @Published var stepStates: [Step: StepState] = [:]
    @Published var droneBuildURL: URL?
    @Published var droneBuildNumber: Int?
    @Published var queuedAt: Date?
    @Published var startedAt: Date?
    @Published var finishedAt: Date?
    @Published var estimatedDuration: TimeInterval
    @Published var errorMessage: String?

    var workTask: Task<Void, Never>?

    init(
        model: RepoViewModel,
        repositoryURL: URL,
        repositoryKey: String,
        projectName: String,
        sourceBranch: String,
        testBranch: String,
        profile: ReleaseProjectProfile,
        estimatedDuration: TimeInterval
    ) {
        self.model = model
        self.repositoryURL = repositoryURL
        self.repositoryKey = repositoryKey
        self.projectName = projectName
        self.sourceBranch = sourceBranch
        self.testBranch = testBranch
        self.profile = profile
        self.estimatedDuration = estimatedDuration
        var steps: [Step] = [.pullTest, .mergeTest, .pushTest]
        if profile.droneEnabled {
            steps.append(.droneBuild)
            steps.append(.dronePromote)
        }
        self.activeSteps = steps
        self.stepStates = Dictionary(uniqueKeysWithValues: steps.map { ($0, .pending) })
    }

    var validationError: String? {
        guard !testBranch.isEmpty else {
            return L10n.t("当前项目尚未配置测试分支，请先在 设置 → 发布 中设置并保存。")
        }
        guard testBranch != sourceBranch else {
            return L10n.t("来源分支与测试分支不能相同。")
        }
        guard profile.droneEnabled else { return nil }
        guard DroneAutomationService.normalizedServerURL(profile.droneServerURL) != nil else {
            return DroneAutomationError.invalidServerURL.errorDescription
        }
        guard DroneAutomationService.parseRepository(profile.droneRepository) != nil else {
            return DroneAutomationError.invalidRepository.errorDescription
        }
        guard !profile.dronePromoteTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return DroneAutomationError.missingPromoteTarget.errorDescription
        }
        return nil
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
        errorMessage = nil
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
    @Published var isDockVisible = false
    @Published var isDockCollapsed = false

    private var activeRepositoryKeys: Set<String> = []
    private var durationEstimates: [String: TimeInterval] = [:]
    private var scheduleRetryTask: Task<Void, Never>?
    private var taskObservations: [UUID: AnyCancellable] = [:]

    init() {
        durationEstimates = Self.loadDurationEstimates()
    }

    var runningCount: Int {
        tasks.filter { $0.phase == .running }.count
    }

    var queuedCount: Int {
        tasks.filter { $0.phase == .queued }.count
    }

    var hasActiveTasks: Bool {
        tasks.contains { $0.phase.isActive }
    }

    var hasFinishedTasks: Bool {
        tasks.contains { $0.phase.isTerminal }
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
            estimatedDuration: estimateDuration(forRepositoryKey: key, profile: profile)
        )
        tasks.append(task)
        taskObservations[task.id] = task.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        isDockVisible = true
        isDockCollapsed = false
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
        tasks.removeAll { $0.id == taskID }
        taskObservations.removeValue(forKey: taskID)
        if tasks.isEmpty {
            isDockVisible = false
            isDockCollapsed = false
        }
    }

    func clearFinished() {
        let finishedIDs = tasks.filter { $0.phase.isTerminal }.map(\.id)
        for id in finishedIDs {
            taskObservations.removeValue(forKey: id)
        }
        tasks.removeAll { $0.phase.isTerminal }
        if tasks.isEmpty {
            isDockVisible = false
            isDockCollapsed = false
        }
    }

    func dismissDock() {
        if hasActiveTasks {
            isDockCollapsed = true
            return
        }
        let finishedIDs = tasks.filter { $0.phase.isTerminal }.map(\.id)
        for id in finishedIDs {
            taskObservations.removeValue(forKey: id)
        }
        tasks.removeAll { $0.phase.isTerminal }
        isDockVisible = false
        isDockCollapsed = false
    }

    func refreshConcurrency() {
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
        task.estimatedDuration = estimateDuration(forRepositoryKey: task.repositoryKey, profile: task.profile)
        task.phase = .queued
        schedule()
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
            if task.model.isBusy {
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
            schedule()
        }

        let profile = task.profile
        do {
            try Task.checkCancellation()
            let pullMessage = L10n.tFormat("正在拉取最新测试分支 %@…", task.testBranch)
            task.beginStep(.pullTest, message: pullMessage)
            try await task.model.prepareTestBranchForRelease(name: task.testBranch)
            try Task.checkCancellation()
            task.completeStep(
                .pullTest,
                message: L10n.tFormat("测试分支 %@ 已更新到最新。", task.testBranch)
            )

            let mergeMessage = L10n.tFormat("正在将 %@ 合并到 %@…", task.sourceBranch, task.testBranch)
            task.beginStep(.mergeTest, message: mergeMessage)
            _ = try await task.model.mergeMainBranchForSync(
                source: task.sourceBranch,
                target: task.testBranch
            )
            try Task.checkCancellation()
            task.completeStep(
                .mergeTest,
                message: L10n.tFormat("已将 %@ 合并到 %@。", task.sourceBranch, task.testBranch)
            )
            let mergedOID = task.model.snapshot.refs.first {
                $0.kind == .branch && $0.shortName == task.testBranch
            }?.oid

            let pushMessage = L10n.tFormat("正在推送测试分支 %@…", task.testBranch)
            task.beginStep(.pushTest, message: pushMessage)
            _ = try await task.model.pushReleaseBranch(task.testBranch)
            try Task.checkCancellation()
            task.completeStep(
                .pushTest,
                message: L10n.tFormat("已推送测试分支 %@ 到远端。", task.testBranch)
            )
            let pushedOID = task.model.snapshot.refs.first {
                $0.kind == .branch && $0.shortName == task.testBranch
            }?.oid ?? mergedOID ?? ""

            if profile.droneEnabled {
                task.beginStep(.droneBuild, message: L10n.t("正在读取 Drone 访问令牌…"))
                let token = await Task.detached(priority: .utility) {
                    DroneCredentialStore.token()
                }.value
                guard let token, !token.isEmpty else {
                    throw DroneAutomationError.missingToken
                }
                try Task.checkCancellation()
                let taskID = task.id
                let build = try await DroneAutomationService.waitForSuccessfulBuild(
                    serverURL: profile.droneServerURL,
                    repository: profile.droneRepository,
                    branch: task.testBranch,
                    commitOID: pushedOID,
                    token: token,
                    onProgress: { [weak self] message in
                        Task { @MainActor in
                            self?.task(id: taskID)?.updateRunningStep(.droneBuild, message: message)
                        }
                    }
                )
                try Task.checkCancellation()
                task.droneBuildNumber = build.number
                task.droneBuildURL = DroneAutomationService.buildPageURL(
                    serverURL: profile.droneServerURL,
                    repository: profile.droneRepository,
                    buildNumber: build.number
                )
                task.completeStep(
                    .droneBuild,
                    message: L10n.tFormat("Drone 构建 #%d 打包成功。", build.number)
                )

                let target = profile.dronePromoteTarget.trimmingCharacters(in: .whitespacesAndNewlines)
                task.beginStep(
                    .dronePromote,
                    message: L10n.tFormat(
                        "正在触发构建 #%d 自动 Promote 到 %@…",
                        build.number,
                        target
                    )
                )
                _ = try await DroneAutomationService.promoteBuild(
                    serverURL: profile.droneServerURL,
                    repository: profile.droneRepository,
                    buildNumber: build.number,
                    targetEnvironment: target,
                    token: token
                )
                try Task.checkCancellation()
                task.completeStep(
                    .dronePromote,
                    message: L10n.tFormat(
                        "已触发 Drone 构建 #%d 的自动 Promote（Deployment 类型：%@）。",
                        build.number,
                        target
                    )
                )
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
                let message = task.model.describe(error)
                task.failRunningStep(message: message)
                task.errorMessage = message
                task.phase = .failed
            }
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

    private func estimateDuration(
        forRepositoryKey key: String,
        profile: ReleaseProjectProfile
    ) -> TimeInterval {
        if let measured = durationEstimates[key], measured > 5 {
            return measured
        }
        return profile.droneEnabled ? 180 : 20
    }

    private func recordDuration(for task: TestEnvironmentReleaseTask) {
        guard let started = task.startedAt,
              let finished = task.finishedAt else { return }
        let duration = finished.timeIntervalSince(started)
        guard duration > 1 else { return }
        if let old = durationEstimates[task.repositoryKey] {
            durationEstimates[task.repositoryKey] = old * 0.6 + duration * 0.4
        } else {
            durationEstimates[task.repositoryKey] = duration
        }
        saveDurationEstimates()
    }

    private static func repositoryKey(for url: URL) -> String {
        url.standardizedFileURL
            .resolvingSymlinksInPath()
            .path
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }

    private static func loadDurationEstimates() -> [String: TimeInterval] {
        guard let data = UserDefaults.standard.data(forKey: TestEnvironmentReleaseSettings.durationEstimatesKey),
              let values = try? JSONDecoder().decode([String: Double].self, from: data) else {
            return [:]
        }
        return values.filter { $0.value > 0 }
    }

    private func saveDurationEstimates() {
        guard let data = try? JSONEncoder().encode(durationEstimates) else { return }
        UserDefaults.standard.set(data, forKey: TestEnvironmentReleaseSettings.durationEstimatesKey)
    }
}
