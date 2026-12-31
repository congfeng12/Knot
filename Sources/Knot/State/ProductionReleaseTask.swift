import Combine
import Foundation
import GitKit
import PlatformKit

/// 生产发布后台任务：承接「合并到发布分支 / 一键创建发布」的完整流程，
/// 在右下角发布停靠面板中展示并保留本次流程详情。
@MainActor
final class ProductionReleaseTask: ObservableObject, Identifiable {
    enum Mode: Equatable {
        case createRelease
        case mergeToReleaseBranch
    }

    enum Phase: Equatable {
        case running
        case succeeded
        case failed
        case cancelled

        var isActive: Bool { self == .running }
    }

    enum Step: Hashable, Identifiable {
        case merge
        case version(UUID)
        case push
        case pullRequest(UUID)
        case waitTagBuild(UUID)

        var id: String {
            switch self {
            case .merge: return "merge"
            case .version(let id): return "version-\(id.uuidString)"
            case .push: return "push"
            case .pullRequest(let id): return "pullRequest-\(id.uuidString)"
            case .waitTagBuild(let id): return "waitTagBuild-\(id.uuidString)"
            }
        }
    }

    enum StepState: Equatable, Codable {
        case pending
        case running
        case succeeded(String)
        case skipped(String)
        case failed(String)
        case cancelled(String)

        var isTerminalSuccess: Bool {
            switch self {
            case .succeeded, .skipped: return true
            default: return false
            }
        }

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }

        var isRunning: Bool { self == .running }
    }

    /// 执行到「修改版本号」节点时等待用户选择要修改的文件范围。
    struct VersionSelectionRequest: Equatable, Identifiable {
        let id = UUID()
        let nodeID: UUID
        let rules: [ReleaseVersionFileRule]
    }

    let id: UUID
    let model: RepoViewModel?
    let repositoryURL: URL
    let projectName: String
    let mode: Mode
    let sourceBranch: String
    let releaseBranch: String
    let baseBranch: String
    let startPoint: String?
    let version: String
    let configuration: ReleaseConfiguration
    let workflowNodes: [ReleaseWorkflowNode]
    let profile: ReleaseProjectProfile
    let projectIdentity: ReleaseProjectIdentity?
    let releaseProjects: [ReleaseProjectMetadata]
    let steps: [Step]
    let createdAt: Date

    @Published var phase: Phase = .running
    @Published var stepStates: [Step: StepState] = [:]
    @Published var startedAt: Date?
    @Published var finishedAt: Date?
    @Published var pullRequestURLs: [UUID: URL] = [:]
    @Published var droneBuildURLs: [UUID: URL] = [:]
    @Published var waitTagBuildMessages: [UUID: String] = [:]
    @Published var errorMessage: String?
    @Published var pendingVersionSelection: VersionSelectionRequest?
    @Published var isArchived = false
    @Published private(set) var auxiliaryMessage: String?

    private var workTask: Task<Void, Never>?
    private var versionSelectionContinuation: CheckedContinuation<Set<UUID>?, Never>?
    private var needsReleasePush = false

    var isCreateRelease: Bool { mode == .createRelease }
    var isTerminal: Bool { !phase.isActive }

    private static func plannedSteps(
        mode: Mode,
        configuration: ReleaseConfiguration
    ) -> [Step] {
        guard mode == .createRelease else { return [.merge, .push] }
        return configuration.workflowNodes.compactMap { node -> Step? in
            switch node.kind {
            case .modifyVersion:
                return .version(node.id)
            case .createPullRequest:
                return .pullRequest(node.id)
            case .waitVersionTagBuild:
                return .waitTagBuild(node.id)
            default:
                return nil
            }
        }
    }

    init(
        id: UUID = UUID(),
        model: RepoViewModel?,
        repositoryURL: URL,
        projectName: String,
        mode: Mode,
        sourceBranch: String,
        releaseBranch: String,
        baseBranch: String,
        startPoint: String?,
        version: String,
        configuration: ReleaseConfiguration,
        profile: ReleaseProjectProfile,
        projectIdentity: ReleaseProjectIdentity?,
        releaseProjects: [ReleaseProjectMetadata],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.model = model
        self.repositoryURL = repositoryURL
        self.projectName = projectName
        self.mode = mode
        self.sourceBranch = sourceBranch
        self.releaseBranch = releaseBranch
        self.baseBranch = baseBranch
        self.startPoint = startPoint
        self.version = version
        self.configuration = configuration
        self.workflowNodes = configuration.workflowNodes
        self.profile = profile
        self.projectIdentity = projectIdentity
        self.releaseProjects = releaseProjects
        self.createdAt = createdAt

        let steps = Self.plannedSteps(mode: mode, configuration: configuration)
        self.steps = steps
        self.stepStates = Dictionary(uniqueKeysWithValues: steps.map { ($0, .pending) })
    }

    convenience init(
        id: UUID = UUID(),
        model: RepoViewModel,
        mode: Mode,
        sourceBranch: String,
        releaseBranch: String,
        baseBranch: String,
        startPoint: String?,
        version: String,
        configuration: ReleaseConfiguration,
        profile: ReleaseProjectProfile,
        projectIdentity: ReleaseProjectIdentity?,
        releaseProjects: [ReleaseProjectMetadata],
        createdAt: Date = Date()
    ) {
        self.init(
            id: id,
            model: model,
            repositoryURL: model.repositoryURL,
            projectName: projectIdentity?.displayName ?? model.repositoryName,
            mode: mode,
            sourceBranch: sourceBranch,
            releaseBranch: releaseBranch,
            baseBranch: baseBranch,
            startPoint: startPoint,
            version: version,
            configuration: configuration,
            profile: profile,
            projectIdentity: projectIdentity,
            releaseProjects: releaseProjects,
            createdAt: createdAt
        )
    }

    /// 应用重启时无法继续未完成的生产发布，恢复为失败态并保留已执行节点详情。
    func markInterruptedOnRestore() {
        guard phase == .running else { return }
        for step in steps {
            if case .running = stepStates[step] ?? .pending {
                stepStates[step] = .cancelled(L10n.t("应用已退出"))
            }
        }
        phase = .failed
        if finishedAt == nil {
            finishedAt = Date()
        }
        if errorMessage == nil {
            errorMessage = L10n.t("应用已退出，生产发布任务未完成。")
        }
    }

    func start() {
        guard workTask == nil, phase == .running else { return }
        startedAt = Date()
        workTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.execute()
        }
    }

    func cancel() {
        guard phase == .running else { return }
        resolveVersionSelection(nil)
        workTask?.cancel()
        markCancelled()
    }

    /// 用户在「修改版本号」节点确认修改范围后继续执行。
    func confirmVersionSelection(ruleIDs: Set<UUID>) {
        guard pendingVersionSelection != nil else { return }
        resolveVersionSelection(ruleIDs)
    }

    /// 用户在「修改版本号」节点取消本次发布。
    func cancelVersionSelection() {
        guard pendingVersionSelection != nil else { return }
        cancel()
    }

    private func requestVersionSelection(
        nodeID: UUID,
        rules: [ReleaseVersionFileRule]
    ) async -> Set<UUID>? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.versionSelectionContinuation = continuation
                self.pendingVersionSelection = VersionSelectionRequest(
                    nodeID: nodeID,
                    rules: rules
                )
                if Task.isCancelled {
                    self.resolveVersionSelection(nil)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.resolveVersionSelection(nil)
            }
        }
    }

    private func resolveVersionSelection(_ ruleIDs: Set<UUID>?) {
        pendingVersionSelection = nil
        let continuation = versionSelectionContinuation
        versionSelectionContinuation = nil
        continuation?.resume(returning: ruleIDs)
    }

    private func markCancelled() {
        guard phase == .running else { return }
        for step in steps {
            if case .running = stepStates[step] ?? .pending {
                stepStates[step] = .cancelled(L10n.t("已取消"))
            }
        }
        phase = .cancelled
        finishedAt = Date()
        if errorMessage == nil {
            errorMessage = L10n.t("已取消")
        }
    }

    private func fail(_ step: Step, message: String) {
        stepStates[step] = .failed(message)
        errorMessage = message
        phase = .failed
        finishedAt = Date()
    }

    var progressFraction: Double {
        guard !steps.isEmpty else { return 0 }
        let finished = steps.filter { (stepStates[$0] ?? .pending).isTerminalSuccess }.count
        return Double(finished) / Double(steps.count)
    }

    var runningStep: Step? {
        steps.first { (stepStates[$0] ?? .pending).isRunning }
    }

    var runningMessage: String? {
        if let auxiliaryMessage, !auxiliaryMessage.isEmpty {
            return auxiliaryMessage
        }
        guard let step = runningStep else { return nil }
        switch step {
        case .waitTagBuild(let nodeID):
            if let message = waitTagBuildMessages[nodeID], !message.isEmpty {
                return message
            }
            return L10n.tFormat("正在等待 Drone 标签 %@ 的构建完成…", resolvedTagName(forNodeID: nodeID))
        default:
            if case .running = stepStates[step] ?? .pending {
                return stepDescription(step, state: .running)
            }
            return nil
        }
    }

    var duration: TimeInterval? {
        guard let startedAt else { return nil }
        return (finishedAt ?? Date()).timeIntervalSince(startedAt)
    }

    // MARK: - Presentation helpers

    func workflowNode(id: UUID) -> ReleaseWorkflowNode? {
        configuration.workflowNodes.first { $0.id == id }
    }

    func resolvedBranchTemplate(_ template: String) -> String {
        ReleaseAutomationSettings.applyTemplate(
            template,
            version: version,
            branch: releaseBranch,
            base: baseBranch,
            source: sourceBranch
        )
    }

    func resolvedTagName(for node: ReleaseWorkflowNode) -> String {
        let template = node.tagTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = template.isEmpty ? "{version}" : template
        return ReleaseAutomationSettings.applyTemplate(
            effective,
            version: version,
            branch: releaseBranch,
            base: baseBranch,
            source: sourceBranch
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resolvedTagName(forNodeID nodeID: UUID) -> String {
        guard let node = workflowNode(id: nodeID) else { return "" }
        return resolvedTagName(for: node)
    }

    func projectDisplayName(for node: ReleaseWorkflowNode) -> String {
        let key = node.targetProjectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty || key == projectIdentity?.key {
            return projectIdentity?.displayName ?? L10n.t("当前项目")
        }
        return releaseProjects.first { $0.key == key }?.optionTitle ?? L10n.t("未知项目")
    }

    func stepTitle(_ step: Step) -> String {
        switch step {
        case .merge: return L10n.t("合并来源分支")
        case .version: return L10n.t("修改并保存版本号")
        case .push: return L10n.t("推送发布分支")
        case .pullRequest: return L10n.t("创建合并请求")
        case .waitTagBuild: return L10n.t("等待版本标签构建完成")
        }
    }

    func stepSystemImage(_ step: Step) -> String {
        switch step {
        case .merge: return "arrow.triangle.merge"
        case .version: return "number"
        case .push: return "arrow.up.to.line"
        case .waitTagBuild: return "tag"
        case .pullRequest: return "arrow.triangle.pull"
        }
    }

    func stepDescription(_ step: Step, state: StepState) -> String {
        switch state {
        case .running:
            switch step {
            case .merge: return L10n.t("正在拉取最新分支并合并来源分支…")
            case .version:
                if pendingVersionSelection != nil {
                    return L10n.t("等待选择要修改的版本号文件：发布全部文件，或按勾选的文件修改。")
                }
                return L10n.t("正在更新版本号文件…")
            case .push: return L10n.t("正在推送发布分支…")
            case .waitTagBuild(let nodeID):
                if let message = waitTagBuildMessages[nodeID], !message.isEmpty {
                    return message
                }
                return L10n.tFormat("正在等待 Drone 标签 %@ 的构建完成…", resolvedTagName(forNodeID: nodeID))
            case .pullRequest(let nodeID):
                let project = workflowNode(id: nodeID).map { projectDisplayName(for: $0) }
                    ?? L10n.t("当前项目")
                return L10n.tFormat("正在为 %@ 创建合并请求…", project)
            }
        case .succeeded(let detail), .skipped(let detail), .failed(let detail), .cancelled(let detail):
            return detail
        case .pending:
            switch step {
            case .merge:
                return L10n.tFormat("将 %@ 合并到 %@", sourceBranch, releaseBranch)
            case .version(let nodeID):
                let node = workflowNode(id: nodeID)
                let rules = node?.versionRules ?? []
                if rules.isEmpty {
                    return L10n.t("当前版本号节点未配置文件规则，将跳过版本修改。")
                }
                return L10n.tFormat(
                    "将按节点配置的 %d 条版本文件规则替换版本号为 %@；执行到此节点时可选择发布全部文件或按勾选的文件修改。",
                    rules.count,
                    version
                )
            case .push:
                return L10n.tFormat("将推送 %@ 到远端。", releaseBranch)
            case .waitTagBuild(let nodeID):
                guard let node = workflowNode(id: nodeID) else { return "" }
                let tag = resolvedTagName(for: node)
                let configName = self.profile.droneConfiguration(id: node.integrationID)?
                    .displayName ?? L10n.t("未选择 Drone 配置")
                return L10n.tFormat(
                    "将使用 Drone 配置“%@”等待标签 %@ 的构建成功。",
                    configName,
                    tag
                )
            case .pullRequest(let nodeID):
                guard let node = workflowNode(id: nodeID) else { return "" }
                let head = resolvedBranchTemplate(node.sourceBranch)
                let target = resolvedBranchTemplate(node.targetBranch)
                return L10n.tFormat(
                    "将在项目 %@ 创建 %@ → %@ 的合并请求。",
                    projectDisplayName(for: node),
                    head.isEmpty ? node.sourceBranch : head,
                    target.isEmpty ? node.targetBranch : target
                )
            }
        }
    }

    // MARK: - Execution

    private func execute() async {
        defer {
            auxiliaryMessage = nil
            workTask = nil
            if finishedAt == nil { finishedAt = Date() }
        }
        guard let model else {
            phase = .failed
            errorMessage = L10n.t("所属项目尚未打开，无法执行生产发布任务。")
            return
        }
        do {
            try Task.checkCancellation()
            if isCreateRelease {
                try await executeCreateRelease(model: model)
            } else {
                try await executeMergeToReleaseBranch(model: model)
            }
        } catch is CancellationError {
            markCancelled()
        } catch {
            if Task.isCancelled {
                markCancelled()
            } else {
                errorMessage = model.describe(error)
                phase = .failed
                finishedAt = Date()
            }
        }
    }

    private func executeMergeToReleaseBranch(model: RepoViewModel) async throws {
        stepStates[.merge] = .running
        let prepared: ReleaseBranchOperationResult
        do {
            prepared = try await model.prepareReleaseBranch(
                source: sourceBranch,
                releaseBranch: releaseBranch,
                baseBranch: baseBranch,
                startPoint: startPoint,
                conflictResolver: ReleaseAIConflictResolver.resolver(
                    operation: L10n.t("生产发布合并")
                )
            )
        } catch {
            if Task.isCancelled || error is CancellationError {
                markCancelled()
            } else {
                fail(.merge, message: model.describe(error))
            }
            return
        }
        try Task.checkCancellation()
        let createdFrom = startPoint?
            .replacingOccurrences(of: "refs/remotes/", with: "") ?? baseBranch
        let mergeDetail: String = prepared.createdBranch
            ? L10n.tFormat("已从 %@ 创建 %@ 并合并 %@。", createdFrom, releaseBranch, sourceBranch)
            : L10n.tFormat("已将 %@ 合并到 %@。", sourceBranch, releaseBranch)
        stepStates[.merge] = .succeeded(mergeDetail)

        stepStates[.push] = .running
        do {
            _ = try await model.pushReleaseBranch(releaseBranch)
        } catch {
            if Task.isCancelled || error is CancellationError {
                markCancelled()
            } else {
                fail(.push, message: model.describe(error))
            }
            return
        }
        try Task.checkCancellation()
        stepStates[.push] = .succeeded(L10n.tFormat("已推送 %@。", releaseBranch))
        phase = .succeeded
        finishedAt = Date()
    }

    private func executeCreateRelease(model: RepoViewModel) async throws {
        guard !steps.isEmpty else {
            errorMessage = L10n.t(
                "当前项目尚未配置发布流程节点，请先在 设置 → 发布 中配置。"
            )
            phase = .failed
            finishedAt = Date()
            return
        }

        let commitMessage = ReleaseAutomationSettings.applyTemplate(
            configuration.commitMessageTemplate,
            version: version,
            branch: releaseBranch,
            base: baseBranch,
            source: sourceBranch
        )
        auxiliaryMessage = L10n.t("正在拉取最新分支并合并来源分支…")
        do {
            _ = try await model.prepareReleaseBranch(
                source: sourceBranch,
                releaseBranch: releaseBranch,
                baseBranch: baseBranch,
                startPoint: startPoint,
                conflictResolver: ReleaseAIConflictResolver.resolver(
                    operation: L10n.t("生产发布合并")
                )
            )
        } catch {
            auxiliaryMessage = nil
            if Task.isCancelled || error is CancellationError {
                markCancelled()
            } else {
                errorMessage = model.describe(error)
                phase = .failed
                finishedAt = Date()
            }
            return
        }
        auxiliaryMessage = nil
        try Task.checkCancellation()
        needsReleasePush = true

        for node in workflowNodes {
            try Task.checkCancellation()
            switch node.kind {
            case .modifyVersion:
                let step = Step.version(node.id)
                do {
                    let shouldContinue = try await performVersionStep(
                        node: node,
                        step: step,
                        commitMessage: commitMessage,
                        model: model
                    )
                    guard shouldContinue else { return }
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        markCancelled()
                    } else {
                        fail(step, message: model.describe(error))
                    }
                    return
                }

            case .createPullRequest:
                let step = Step.pullRequest(node.id)
                stepStates[step] = .running
                do {
                    try await ensureReleaseBranchPushed(model: model)
                    try Task.checkCancellation()
                    let target = try targetProjectResolution(for: node, model: model)
                    let head = resolvedBranchTemplate(node.sourceBranch)
                    let targetBranch = resolvedBranchTemplate(node.targetBranch)
                    guard !head.isEmpty else {
                        throw GitError.invalidOutput(
                            command: "pull request",
                            detail: L10n.t("合并请求的来源分支不能为空。")
                        )
                    }
                    guard !targetBranch.isEmpty else {
                        throw GitError.invalidOutput(
                            command: "pull request",
                            detail: L10n.t("合并请求的目标分支不能为空。")
                        )
                    }
                    guard head != targetBranch else {
                        throw GitError.invalidOutput(
                            command: "pull request",
                            detail: L10n.t("合并请求的来源分支与目标分支不能相同。")
                        )
                    }
                    try BranchName.validate(head)
                    try BranchName.validate(targetBranch)
                    let title = ReleaseAutomationSettings.applyTemplate(
                        configuration.pullRequestTitleTemplate,
                        version: version,
                        branch: head,
                        base: targetBranch,
                        source: sourceBranch
                    )
                    let resolvedTitle = title.isEmpty ? "Release \(head)" : title
                    let body = L10n.tFormat("合并发布分支 %@ 到 %@。", head, targetBranch)
                    let summary = try await GitHubPullRequestService.createOrReusePullRequest(
                        remoteURL: target.remoteURL,
                        headBranch: head,
                        baseBranch: targetBranch,
                        title: resolvedTitle,
                        body: body
                    )
                    try Task.checkCancellation()
                    pullRequestURLs[node.id] = summary.url
                    stepStates[step] = .succeeded(
                        L10n.tFormat(
                            "已在项目 %@ 创建或复用合并请求 #%d（%@ → %@）。",
                            target.name,
                            summary.number,
                            head,
                            targetBranch
                        )
                    )
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        markCancelled()
                    } else {
                        fail(step, message: model.describe(error))
                    }
                    return
                }

            case .waitVersionTagBuild:
                let step = Step.waitTagBuild(node.id)
                stepStates[step] = .running
                do {
                    try await ensureReleaseBranchPushed(model: model)
                    try Task.checkCancellation()
                    guard let config = self.profile.droneConfiguration(id: node.integrationID) else {
                        throw GitError.invalidOutput(
                            command: "drone",
                            detail: L10n.t("等待标签构建节点未选择 Drone 配置，请在 设置 → 发布 中配置。")
                        )
                    }
                    let tag = resolvedTagName(for: node)
                    let token = await Task.detached(priority: .utility) {
                        DroneCredentialStore.token(for: config)
                    }.value
                    guard let token, !token.isEmpty else {
                        throw DroneAutomationError.missingTokenForConfiguration(config.displayName)
                    }
                    waitTagBuildMessages[node.id] = L10n.tFormat(
                        "正在等待 Drone 配置“%@”为标签 %@ 创建构建…",
                        config.displayName,
                        tag
                    )
                    let waitTimeout = TestEnvironmentReleaseSettings.currentDroneWaitTimeout()
                    let build = try await DroneAutomationService.waitForSuccessfulTagBuild(
                        serverURL: config.serverURL,
                        repository: config.repository,
                        tag: tag,
                        token: token,
                        creationTimeout: waitTimeout,
                        buildTimeout: waitTimeout,
                        onProgress: { [weak self] message in
                            Task { @MainActor [weak self] in
                                guard let self, self.phase == .running else { return }
                                self.waitTagBuildMessages[node.id] = message
                            }
                        }
                    )
                    try Task.checkCancellation()
                    if let url = DroneAutomationService.buildPageURL(
                        serverURL: config.serverURL,
                        repository: config.repository,
                        buildNumber: build.number
                    ) {
                        droneBuildURLs[node.id] = url
                    }
                    stepStates[step] = .succeeded(
                        L10n.tFormat(
                            "Drone 标签 %@ 构建 #%d 已完成。",
                            tag,
                            build.number
                        )
                    )
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        markCancelled()
                    } else {
                        fail(step, message: model.describe(error))
                    }
                    return
                }

            default:
                continue
            }
        }

        try Task.checkCancellation()
        do {
            try await ensureReleaseBranchPushed(model: model)
        } catch {
            if Task.isCancelled || error is CancellationError {
                markCancelled()
            } else {
                errorMessage = model.describe(error)
                phase = .failed
                finishedAt = Date()
            }
            return
        }
        try Task.checkCancellation()
        phase = .succeeded
        finishedAt = Date()
    }

    private func ensureReleaseBranchPushed(model: RepoViewModel) async throws {
        guard needsReleasePush else { return }
        auxiliaryMessage = L10n.t("正在推送发布分支…")
        defer { auxiliaryMessage = nil }
        _ = try await model.pushReleaseBranch(releaseBranch)
        needsReleasePush = false
        try Task.checkCancellation()
    }

    private func performVersionStep(
        node: ReleaseWorkflowNode,
        step: Step,
        commitMessage: String,
        model: RepoViewModel
    ) async throws -> Bool {
        let rules = node.versionRules
        if rules.isEmpty {
            stepStates[step] = .skipped(
                L10n.t("未配置版本号文件规则，已跳过版本修改。")
            )
            return true
        }
        stepStates[step] = .running
        let choice = await requestVersionSelection(nodeID: node.id, rules: rules)
        try Task.checkCancellation()
        guard let selectedRuleIDs = choice else {
            markCancelled()
            return false
        }
        let selectedRules = rules.filter { selectedRuleIDs.contains($0.id) }
        guard !selectedRules.isEmpty else {
            stepStates[step] = .skipped(
                L10n.t("未选择要修改的版本号文件，已跳过版本修改。")
            )
            return true
        }
        let result = try await model.applyReleaseVersionUpdate(
            releaseBranch: releaseBranch,
            version: version,
            versionRules: selectedRules,
            commitMessage: commitMessage.isEmpty ? nil : commitMessage
        )
        try Task.checkCancellation()
        if result.updatedFiles.isEmpty {
            stepStates[step] = .succeeded(
                L10n.t("版本号无需变化，未产生新提交。")
            )
        } else {
            needsReleasePush = true
            stepStates[step] = .succeeded(
                L10n.tFormat(
                    "已更新 %d 个版本号文件：%@",
                    result.updatedFiles.count,
                    result.updatedFiles
                        .map { ReleaseVersionFileRule.compactPath($0) }
                        .joined(separator: "、")
                )
            )
        }
        return true
    }

    private func targetProjectResolution(
        for node: ReleaseWorkflowNode,
        model: RepoViewModel
    ) throws -> (name: String, remoteURL: String) {
        let key = node.targetProjectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty || key == projectIdentity?.key {
            let remote = model.snapshot.remotes.first(where: { $0.name == "origin" })
                ?? model.snapshot.remotes.first
            guard let remote else {
                throw GitError.invalidOutput(
                    command: "pull request",
                    detail: L10n.t("当前仓库没有可用的远端地址。")
                )
            }
            let url = remote.fetchURL.isEmpty ? remote.pushURL : remote.fetchURL
            guard !url.isEmpty else {
                throw GitError.invalidOutput(
                    command: "pull request",
                    detail: L10n.t("当前仓库没有可用的远端地址。")
                )
            }
            return (projectIdentity?.displayName ?? L10n.t("当前项目"), url)
        }
        guard let project = releaseProjects.first(where: { $0.key == key }) else {
            throw GitError.invalidOutput(
                command: "pull request",
                detail: L10n.t("找不到合并请求目标项目配置，请在 设置 → 发布 中重新选择项目。")
            )
        }
        let label = project.remoteLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else {
            throw GitError.invalidOutput(
                command: "pull request",
                detail: L10n.t("目标项目没有可用的远端地址。")
            )
        }
        let lowered = label.lowercased()
        let remoteURL: String
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            remoteURL = label
        } else if label.hasPrefix("/") || label.hasPrefix("~") || lowered.hasPrefix("file://") {
            remoteURL = label
        } else {
            remoteURL = "https://\(label)"
        }
        return (project.optionTitle, remoteURL)
    }
}
