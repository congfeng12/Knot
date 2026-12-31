import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI
import UniformTypeIdentifiers

/// 设置 → 发布：按 Git 地址为每个项目独立配置发布分支前缀、基线分支、
/// 版本号文件规则与一键创建发布步骤，并持久化已配置项目列表。
struct ReleaseSettingsPane: View {
    @EnvironmentObject private var appModel: AppModel
    @AppStorage(TestEnvironmentReleaseSettings.concurrencyKey)
    private var testConcurrency = TestEnvironmentReleaseSettings.defaultConcurrency

    @State private var projects: [ReleaseProjectMetadata] = []
    @State private var selectedProjectKey = ""
    @State private var profile = ReleaseProjectProfile()
    @State private var loadedProfile = ReleaseProjectProfile()
    @State private var selectedConfigurationID: UUID?
    @State private var isLoadingProjects = true
    @State private var activeSheet: RuleSheet?
    @State private var editingWorkflowNode: WorkflowNodeEditRequest?
    @State private var dropTargetRuleID: UUID?
    @State private var ruleError: String?
    @State private var publishMode: PublishMode = .production
    @State private var draggingWorkflowNodeID: UUID?
    @State private var workflowDropTarget: WorkflowDropTarget?
    @State private var isAnalyzingVersionRules = false
    @State private var versionRuleAnalysisMessage: String?
    @State private var versionRuleAnalysisError: String?
    @State private var activeBranchPicker: BranchPickerTarget?
    @State private var branchSearchQuery = ""
    @State private var branchOptionsByProject: [String: [String]] = [:]
    @State private var branchLoadingProjects: Set<String> = []
    @State private var branchOptionTasks: [String: Task<Void, Never>] = [:]

    private enum PublishMode: String, CaseIterable, Hashable, Identifiable {
        case test
        case production
        case services

        var id: String { rawValue }
    }

    private enum BranchField: String {
        case source
        case target
    }

    private enum BranchPickerDestination {
        case workflowNode(nodeID: UUID, field: BranchField)
        case testBranch
    }

    private struct BranchPickerTarget: Identifiable {
        let id: String
        let destination: BranchPickerDestination
        let projectKey: String
    }

    private struct BranchPlaceholderOption: Identifiable {
        let token: String
        let detail: String
        var id: String { token }
    }

    private struct WorkflowDropTarget: Equatable {
        let nodeID: UUID
        let insertAfter: Bool
    }

    private var selectedProject: ReleaseProjectMetadata? {
        projects.first { $0.key == selectedProjectKey }
    }

    private var activeConfigurationID: UUID? {
        if let id = selectedConfigurationID,
           profile.releaseConfigurations.contains(where: { $0.id == id }) {
            return id
        }
        return profile.releaseConfigurations.first?.id
    }

    private var selectedConfigurationIndex: Int {
        guard let id = activeConfigurationID,
              let index = profile.releaseConfigurations.firstIndex(where: { $0.id == id }) else {
            return 0
        }
        return index
    }

    private var activeConfiguration: ReleaseConfiguration {
        get {
            let configurations = profile.releaseConfigurations
            let index = selectedConfigurationIndex
            return configurations.indices.contains(index)
                ? configurations[index]
                : ReleaseConfiguration()
        }
        nonmutating set {
            let index = selectedConfigurationIndex
            guard profile.releaseConfigurations.indices.contains(index) else { return }
            profile.releaseConfigurations[index] = newValue
        }
    }

    private var activeConfigurationBinding: Binding<ReleaseConfiguration> {
        Binding(
            get: { self.activeConfiguration },
            set: { self.activeConfiguration = $0 }
        )
    }

    /// 当前发布/测试模式编辑的流程节点列表。
    private var activeWorkflowNodes: [ReleaseWorkflowNode] {
        get {
            publishMode == .production
                ? activeConfiguration.workflowNodes
                : profile.testWorkflowNodes
        }
        nonmutating set {
            let limited = Array(newValue.prefix(ReleaseAutomationSettings.maximumWorkflowNodes))
            if publishMode == .production {
                activeConfiguration.workflowNodes = limited
            } else {
                profile.testWorkflowNodes = limited
            }
        }
    }

    private var activeWorkflowNodesBinding: Binding<[ReleaseWorkflowNode]> {
        Binding(
            get: { self.activeWorkflowNodes },
            set: { self.activeWorkflowNodes = $0 }
        )
    }

    private func selectReleaseConfiguration(_ id: UUID) {
        selectedConfigurationID = id
        activeBranchPicker = nil
        editingWorkflowNode = nil
        ruleError = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            projectSection
            publishModeSelector

            switch publishMode {
            case .services:
                if selectedProject != nil {
                    serviceConfigurationsSection
                } else {
                    noProjectHint
                }
            case .test:
                if selectedProject != nil {
                    testEnvironmentSection
                    workflowNodesSection
                } else {
                    noProjectHint
                }
            case .production:
                if selectedProject != nil {
                    releaseConfigurationSection
                    branchRulesSection
                    workflowNodesSection
                    templateSection
                } else {
                    noProjectHint
                }
            }
        }
        .task {
            ReleaseProjectProfileStore.restoreProjectIntegrationConfigurationsIfNeeded()
            await refreshProjects()
        }
        .onDisappear {
            for task in branchOptionTasks.values {
                task.cancel()
            }
            branchOptionTasks.removeAll()
        }
        .onChange(of: selectedProjectKey) { _, newValue in
            guard !newValue.isEmpty else { return }
            loadProfile(for: newValue)
        }
        .onChange(of: profile) { _, newValue in
            guard !selectedProjectKey.isEmpty, newValue != loadedProfile else { return }
            saveProfile(newValue, for: selectedProjectKey)
            loadedProfile = newValue
        }
        .sheet(item: $editingWorkflowNode) { request in
            workflowNodeEditorSheet(nodeID: request.nodeID)
                .id(request.id)
        }
    }

    private var noProjectHint: some View {
        Text(L10n.t(isLoadingProjects ? "正在读取项目列表…" : "没有可配置的仓库项目，请先打开一个 Git 仓库。"))
            .font(KnotTheme.Fonts.body)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    // MARK: - Project selection

    private var projectSection: some View {
        section("发布项目") {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("选择项目"))
                            .font(KnotTheme.Fonts.calloutLargeSemibold)
                        Text(L10n.t("按 Git 地址区分项目；每个项目独立保存发布规则和 Drone / Argo CD 配置，访问令牌按服务地址全局共享。"))
                            .font(KnotTheme.Fonts.bodyLarge)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Picker("", selection: $selectedProjectKey) {
                        if isLoadingProjects && projects.isEmpty {
                            Text(L10n.t("正在读取项目…")).tag("")
                        }
                        ForEach(projects) { project in
                            Text(verbatim: project.optionTitle)
                                .tag(project.key)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320, alignment: .trailing)
                }
                if let selectedProject {
                    HStack(spacing: 6) {
                        Image(systemName: "link")
                            .font(KnotTheme.Fonts.captionMedium)
                            .foregroundStyle(.tertiary)
                        Text(verbatim: selectedProject.remoteLabel)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(selectedProject.remoteLabel)
                    }
                }
            }
            .padding(14)
        }
    }

    private var publishModeSelector: some View {
        HStack {
            KnotSegmentedControl(
                options: [
                    KnotSegmentedOption(
                        value: PublishMode.test,
                        title: L10n.t("测试"),
                        systemImage: "hammer",
                        help: L10n.t("测试环境发布配置")
                    ),
                    KnotSegmentedOption(
                        value: PublishMode.production,
                        title: L10n.t("生产"),
                        systemImage: "shippingbox",
                        help: L10n.t("生产发布配置")
                    ),
                    KnotSegmentedOption(
                        value: PublishMode.services,
                        title: L10n.t("服务配置"),
                        systemImage: "server.rack",
                        help: L10n.t("Drone 与 Argo CD 服务配置")
                    ),
                ],
                selection: $publishMode,
                fontSize: 11.5,
                horizontalPadding: 12,
                height: 26
            )
            Spacer(minLength: 0)
        }
    }

    private var releaseConfigurationSection: some View {
        section("发布配置") {
            releaseConfigurationHeader
            VStack(spacing: 8) {
                ForEach(Array(profile.releaseConfigurations.enumerated()), id: \.element.id) { index, configuration in
                    ReleaseConfigurationOptionCard(
                        title: ReleaseConfigurationPresentation.title(
                            for: configuration,
                            index: index
                        ),
                        summary: configurationSummary(for: configuration),
                        isSelected: configuration.id == activeConfigurationID
                    ) {
                        selectReleaseConfiguration(configuration.id)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
            SettingsFieldRow(
                title: "配置名称",
                placeholder: L10n.t("用于区分发布配置，例如生产 / 预发"),
                text: activeConfigurationBinding.name
            )
            Text(verbatim: L10n.t("每套配置独立保存分支前缀规则、发布流程与模板；删除配置不可恢复。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var releaseConfigurationHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleModified.opacity(0.11))
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("多发布分支规则与流程"))
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text(verbatim: L10n.t("同一项目可保存多套发布配置，每套独立包含分支前缀、基线分支、版本规则、发布流程节点与模板。触发发布时仅一套配置直接使用；配置多套时需选择本次使用的配置后再触发。"))
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if profile.releaseConfigurations.count > 1 {
                    Button {
                        deleteActiveReleaseConfiguration()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                            .frame(width: 28, height: 28)
                            .background(
                                KnotTheme.Colors.nimbleNegative.opacity(0.08),
                                in: Circle()
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        KnotTheme.Colors.nimbleNegative.opacity(0.24),
                                        lineWidth: 0.6
                                    )
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("删除当前发布配置"))
                    .accessibilityLabel(Text(verbatim: L10n.t("删除当前发布配置")))
                }

                Button {
                    addReleaseConfiguration()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L10n.t("新增发布配置"))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(
                        KnotTheme.Colors.nimbleModified.opacity(0.10),
                        in: Capsule(style: .continuous)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                KnotTheme.Colors.nimbleModified.opacity(0.35),
                                lineWidth: 0.6
                            )
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(L10n.t("新增发布配置"))
            }
        }
        .padding(14)
    }

    private func configurationSummary(for configuration: ReleaseConfiguration) -> String {
        let prefixes = ReleaseAutomationSettings.normalizedPrefixes(configuration.branchPrefixes)
        let prefixText = prefixes.isEmpty
            ? L10n.t("全部分支")
            : prefixes.joined(separator: ", ")
        let baseBranch = configuration.baseBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseText = baseBranch.isEmpty
            ? L10n.t("自动（main / master）")
            : baseBranch
        let nodeText = L10n.tFormat(
            "节点 %d / %d",
            configuration.workflowNodes.count,
            ReleaseAutomationSettings.maximumWorkflowNodes
        )
        return "\(prefixText) · \(baseText) · \(nodeText)"
    }

    private func addReleaseConfiguration() {
        let configuration = ReleaseConfiguration()
        profile.releaseConfigurations.append(configuration)
        selectReleaseConfiguration(configuration.id)
    }

    private func deleteActiveReleaseConfiguration() {
        guard profile.releaseConfigurations.count > 1 else { return }
        let index = selectedConfigurationIndex
        guard profile.releaseConfigurations.indices.contains(index) else { return }
        let target = profile.releaseConfigurations[index]
        let title = ReleaseConfigurationPresentation.title(for: target, index: index)
        let alert = NSAlert()
        alert.messageText = L10n.t("删除发布配置？")
        alert.informativeText = L10n.tFormat(
            "将删除发布配置“%@”及其发布分支规则、版本规则和发布流程，且无法撤销。",
            title
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("删除配置"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        profile.releaseConfigurations.remove(at: index)
        let nextIndex = min(index, profile.releaseConfigurations.count - 1)
        selectReleaseConfiguration(profile.releaseConfigurations[nextIndex].id)
    }

    private var branchRulesSection: some View {
        section("发布分支规则") {
            SettingsInfoCard(
                title: "发布分支选择",
                description: "「合并到发布分支」默认只展示匹配前缀的本地分支，也可在弹窗中搜索远端分支；输入不存在的分支名时会从基线分支自动创建。"
            )
            SettingsFieldRow(
                title: "分支前缀",
                placeholder: "release/",
                text: activeConfigurationBinding.branchPrefixes
            )
            Text(verbatim: L10n.t("多个前缀用逗号分隔，例如 release/, hotfix/；留空表示展示全部分支。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)
            SettingsFieldRow(
                title: "基线分支",
                placeholder: L10n.t("自动（main / master）"),
                text: activeConfigurationBinding.baseBranch
            )
            Text(verbatim: L10n.t("留空时使用当前仓库的主分支（main / master）。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
        }
    }

    private var testConcurrencyBinding: Binding<Int> {
        Binding(
            get: { TestEnvironmentReleaseSettings.normalized(testConcurrency) },
            set: { newValue in
                let normalized = TestEnvironmentReleaseSettings.normalized(newValue)
                if testConcurrency != normalized {
                    testConcurrency = normalized
                }
                appModel.testEnvironmentReleaseCenter.refreshConcurrency()
            }
        )
    }

    private var serviceConfigurationsSection: some View {
        ReleaseServiceConfigurationsView(
            profile: $profile,
            droneConfigurations: $profile.droneConfigurations,
            argoCDConfigurations: $profile.argoCDConfigurations
        )
    }

    private var testEnvironmentSection: some View {
        section("测试环境发布") {
            SettingsInfoCard(
                title: "发布到测试环境",
                description: "分支右键「发布 → 发布到测试环境…」会按下方测试发布流程节点执行；可配置拉取、合并、推送测试分支，以及 Drone 构建、Promote 与 Argo CD 部署监控节点。"
            )
            branchPickerField(
                title: "测试分支",
                placeholder: "test",
                text: $profile.testBranch,
                rowID: "test-branch",
                destination: .testBranch,
                projectKey: selectedProjectKey
            )
            Text(verbatim: L10n.t("测试分支会自动保存到当前项目配置；不存在时会尝试从远端同名分支创建本地跟踪分支并拉取最新。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)

            SettingsInfoCard(
                title: "测试环境发布线程池",
                description: "不同项目可同时执行测试环境发布与监控节点；超出并发数的任务进入全局队列。同一仓库的任务按顺序执行。"
            )
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("并发线程数"))
                        .font(KnotTheme.Fonts.calloutLargeSemibold)
                    Text(verbatim: L10n.tFormat(
                        "当前设置：%d 个并发任务（范围 %d–%d）",
                        testConcurrencyBinding.wrappedValue,
                        TestEnvironmentReleaseSettings.minimumConcurrency,
                        TestEnvironmentReleaseSettings.maximumConcurrency
                    ))
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Button {
                        testConcurrencyBinding.wrappedValue -= 1
                    } label: {
                        Image(systemName: "minus")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .disabled(testConcurrencyBinding.wrappedValue <= TestEnvironmentReleaseSettings.minimumConcurrency)
                    .help(L10n.t("减少线程数"))
                    Text(verbatim: "\(testConcurrencyBinding.wrappedValue)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .frame(width: 28)
                    Button {
                        testConcurrencyBinding.wrappedValue += 1
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .disabled(testConcurrencyBinding.wrappedValue >= TestEnvironmentReleaseSettings.maximumConcurrency)
                    .help(L10n.t("增加线程数"))
                }
                .padding(.horizontal, 8)
                .frame(height: 32)
                .background(
                    KnotTheme.Colors.nimbleControlFill,
                    in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                )
            }
            .padding(14)
            Text(verbatim: L10n.t("并发数修改后立即生效；右下角停靠面板会显示所有项目的排队位置与预估完成时间。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hasVersionNode: Bool {
        activeWorkflowNodes.contains { $0.kind == .modifyVersion }
    }

    private var canAppendWorkflowNode: Bool {
        activeWorkflowNodes.count < ReleaseAutomationSettings.maximumWorkflowNodes
    }

    private var availableWorkflowKinds: [ReleaseWorkflowNode.Kind] {
        switch publishMode {
        case .production:
            return [.modifyVersion, .waitVersionTagBuild, .createPullRequest]
        case .test:
            return [
                .pullTestBranch,
                .mergeSourceToTest,
                .pushTestBranch,
                .droneBuild,
                .dronePromote,
                .argocdDeploy,
            ]
        case .services:
            return []
        }
    }

    private var normalizedProductionWorkflowNodes: [ReleaseWorkflowNode] {
        ReleaseAutomationSettings.normalizedProductionWorkflowNodes(activeWorkflowNodes)
    }

    private var workflowNodesDescription: String {
        if publishMode == .test {
            return L10n.tFormat(
                "按顺序执行发布流程节点，最多 %d 个。拖动节点卡片可调整执行顺序，点击节点卡片可编辑配置，点击下方按钮选择要添加的节点类型。",
                ReleaseAutomationSettings.maximumWorkflowNodes
            )
        }
        return L10n.tFormat(
            "按顺序执行发布流程，最多配置 %d 个节点。合并来源分支、修改并保存版本号、推送发布分支为固定步骤；合并请求与等待版本标签构建节点可拖动调整顺序，点击节点卡片可编辑配置。",
            ReleaseAutomationSettings.maximumWorkflowNodes
        )
    }

    @ViewBuilder
    private func editableWorkflowNodeRow(
        _ node: ReleaseWorkflowNode,
        displayIndex: Int,
        isDraggable: Bool,
        acceptsDrop: Bool
    ) -> some View {
        let card = WorkflowNodePillCard(
            index: displayIndex,
            kind: node.kind,
            title: workflowNodeTitle(node.kind),
            subtitle: workflowNodeSummary(node),
            systemImage: workflowNodeIcon(node.kind),
            isDraggable: isDraggable
        ) {
            ruleError = nil
            editingWorkflowNode = WorkflowNodeEditRequest(nodeID: node.id)
        }
        if isDraggable {
            card
                .overlay(alignment: workflowDropIndicatorAlignment(for: node.id)) {
                    if acceptsDrop {
                        workflowDropIndicator(for: node.id)
                    }
                }
                .onDrag {
                    workflowDropTarget = nil
                    draggingWorkflowNodeID = node.id
                    return NSItemProvider(object: node.id.uuidString as NSString)
                } preview: {
                    WorkflowNodeDragPreview(
                        kind: node.kind,
                        title: workflowNodeTitle(node.kind),
                        systemImage: workflowNodeIcon(node.kind)
                    )
                }
                .onDrop(
                    of: [UTType.plainText],
                    delegate: workflowNodeDropDelegate(for: node)
                )
        } else {
            card
        }
    }

    @ViewBuilder
    private var productionWorkflowNodesList: some View {
        let nodes = normalizedProductionWorkflowNodes
        let versionNode = nodes.first { $0.kind == .modifyVersion }
        let postPushNodes = nodes.filter { $0.kind != .modifyVersion }
        VStack(spacing: 8) {
            WorkflowFixedStepCard(
                index: 0,
                title: L10n.t("合并来源分支"),
                subtitle: L10n.t("固定步骤：将来源分支合并到发布分支"),
                systemImage: "arrow.triangle.merge"
            )
            if let versionNode {
                editableWorkflowNodeRow(
                    versionNode,
                    displayIndex: 1,
                    isDraggable: false,
                    acceptsDrop: false
                )
            }
            WorkflowFixedStepCard(
                index: versionNode == nil ? 1 : 2,
                title: L10n.t("推送发布分支"),
                subtitle: L10n.t("固定步骤：将发布分支推送到远端"),
                systemImage: "arrow.up.to.line"
            )
            ForEach(Array(postPushNodes.enumerated()), id: \.element.id) { offset, node in
                editableWorkflowNodeRow(
                    node,
                    displayIndex: (versionNode == nil ? 2 : 3) + offset,
                    isDraggable: true,
                    acceptsDrop: true
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 2)
    }

    private var workflowNodesSection: some View {
        let isTest = publishMode == .test
        return section(isTest ? "测试发布流程节点" : "发布流程节点") {
            SettingsInfoCard(
                title: isTest ? "测试环境发布流程" : "一键创建发布流程",
                description: LocalizedStringKey(workflowNodesDescription)
            )
            if isTest {
                if activeWorkflowNodes.isEmpty {
                    Text(L10n.t("当前项目尚未配置测试发布流程节点。"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 8) {
                        ForEach(Array(activeWorkflowNodes.enumerated()), id: \.element.id) { index, node in
                            editableWorkflowNodeRow(
                                node,
                                displayIndex: index,
                                isDraggable: true,
                                acceptsDrop: true
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 2)
                }
            } else {
                productionWorkflowNodesList
            }
            HStack(spacing: 8) {
                addWorkflowNodeMenu
                Spacer(minLength: 0)
                Text(verbatim: isTest
                    ? L10n.tFormat(
                        "节点 %d / %d",
                        activeWorkflowNodes.count,
                        ReleaseAutomationSettings.maximumWorkflowNodes
                    )
                    : L10n.tFormat(
                        "可配置节点 %d / %d · 固定步骤 2",
                        normalizedProductionWorkflowNodes.count,
                        ReleaseAutomationSettings.maximumWorkflowNodes
                    ))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
        }
    }

    private var addWorkflowNodeMenu: some View {
        Menu {
            ForEach(availableWorkflowKinds, id: \.self) { kind in
                Button {
                    addWorkflowNode(kind)
                } label: {
                    Label {
                        Text(verbatim: workflowNodeTitle(kind))
                    } icon: {
                        Image(systemName: workflowNodeIcon(kind))
                    }
                }
                .disabled(!canAddWorkflowNode(kind: kind))
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(L10n.t("添加节点"))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(
                canAppendWorkflowNode && !availableWorkflowKinds.isEmpty
                    ? KnotTheme.Colors.nimbleModified
                    : .secondary
            )
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                KnotTheme.Colors.nimbleModified.opacity(
                    canAppendWorkflowNode && !availableWorkflowKinds.isEmpty ? 0.10 : 0.05
                ),
                in: Capsule(style: .continuous)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        KnotTheme.Colors.nimbleModified.opacity(
                            canAppendWorkflowNode && !availableWorkflowKinds.isEmpty ? 0.35 : 0.15
                        ),
                        lineWidth: 0.6
                    )
            )
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.t("添加发布流程节点"))
    }

    private func workflowDropIndicatorAlignment(for nodeID: UUID) -> Alignment {
        guard let target = workflowDropTarget, target.nodeID == nodeID else { return .center }
        return target.insertAfter ? .bottom : .top
    }

    @ViewBuilder
    private func workflowDropIndicator(for nodeID: UUID) -> some View {
        if let target = workflowDropTarget, target.nodeID == nodeID {
            WorkflowNodeInsertionIndicator()
                .offset(y: target.insertAfter ? 4 : -4)
                .allowsHitTesting(false)
        }
    }

    private func workflowNodeDropDelegate(for node: ReleaseWorkflowNode) -> WorkflowNodeDropDelegate {
        WorkflowNodeDropDelegate(
            nodeID: node.id,
            rowHeight: 46,
            onHover: { targetID, insertAfter in
                guard let activeDragID = draggingWorkflowNodeID,
                      targetID != activeDragID else {
                    if workflowDropTarget != nil { workflowDropTarget = nil }
                    return
                }
                let target = WorkflowDropTarget(nodeID: targetID, insertAfter: insertAfter)
                if workflowDropTarget != target { workflowDropTarget = target }
            },
            onLeave: { targetID in
                if workflowDropTarget?.nodeID == targetID { workflowDropTarget = nil }
            },
            onDrop: { targetID, insertAfter, providers in
                handleWorkflowNodeDrop(
                    targetID: targetID,
                    insertAfter: insertAfter,
                    providers: providers
                )
            }
        )
    }

    private func handleWorkflowNodeDrop(
        targetID: UUID,
        insertAfter: Bool,
        providers: [NSItemProvider]
    ) -> Bool {
        workflowDropTarget = nil
        draggingWorkflowNodeID = nil
        guard let provider = providers.first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String,
                  let draggedID = UUID(uuidString: raw) else { return }
            Task { @MainActor in
                let baseNodes = publishMode == .production
                    ? normalizedProductionWorkflowNodes
                    : activeWorkflowNodes
                guard draggedID != targetID,
                      let draggedNode = baseNodes.first(where: { $0.id == draggedID }),
                      let targetNode = baseNodes.first(where: { $0.id == targetID }) else {
                    return
                }
                if publishMode == .production {
                    guard draggedNode.kind != .modifyVersion,
                          targetNode.kind != .modifyVersion else { return }
                }
                var nodes = baseNodes
                guard let targetIndex = nodes.firstIndex(where: { $0.id == targetID }) else { return }
                nodes.removeAll { $0.id == draggedID }
                let adjustedTarget = nodes.firstIndex(where: { $0.id == targetID }) ?? targetIndex
                let insertion = adjustedTarget + (insertAfter ? 1 : 0)
                nodes.insert(draggedNode, at: min(max(insertion, 0), nodes.count))
                activeWorkflowNodes = publishMode == .production
                    ? ReleaseAutomationSettings.normalizedProductionWorkflowNodes(nodes)
                    : nodes
                ruleError = nil
            }
        }
        return true
    }

    private func workflowNodeTitle(_ kind: ReleaseWorkflowNode.Kind) -> String {
        switch kind {
        case .modifyVersion:
            return L10n.t("修改并保存版本号")
        case .createPullRequest:
            return L10n.t("为指定项目创建合并请求")
        case .waitVersionTagBuild:
            return L10n.t("等待版本标签构建完成")
        case .pullTestBranch:
            return L10n.t("拉取最新测试分支")
        case .mergeSourceToTest:
            return L10n.t("合并来源分支到测试分支")
        case .pushTestBranch:
            return L10n.t("推送测试分支")
        case .droneBuild:
            return L10n.t("监控 Drone 构建")
        case .dronePromote:
            return L10n.t("触发 Drone Promote")
        case .argocdDeploy:
            return L10n.t("监控 Argo CD 部署")
        }
    }

    private func workflowNodeIcon(_ kind: ReleaseWorkflowNode.Kind) -> String {
        switch kind {
        case .modifyVersion:
            return "number"
        case .createPullRequest:
            return "arrow.triangle.pull"
        case .waitVersionTagBuild:
            return "tag"
        case .pullTestBranch:
            return "arrow.down.circle"
        case .mergeSourceToTest:
            return "arrow.triangle.merge"
        case .pushTestBranch:
            return "arrow.up.to.line"
        case .droneBuild:
            return "paperplane"
        case .dronePromote:
            return "arrow.up.forward.circle"
        case .argocdDeploy:
            return "shippingbox"
        }
    }

    private var testBranchDisplay: String {
        let branch = profile.testBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        return branch.isEmpty ? ReleaseAutomationSettings.defaultTestBranch : branch
    }

    private func droneConfigurationLabel(_ node: ReleaseWorkflowNode) -> String {
        guard let id = node.integrationID,
              let config = profile.droneConfigurations.first(where: { $0.id == id }) else {
            return L10n.t("未选择 Drone 配置")
        }
        return config.displayName
    }

    private func argoCDConfigurationLabel(_ node: ReleaseWorkflowNode) -> String {
        guard let id = node.integrationID,
              let config = profile.argoCDConfigurations.first(where: { $0.id == id }) else {
            return L10n.t("未选择 Argo CD 配置")
        }
        return config.displayName
    }

    private func workflowNodeSummary(_ node: ReleaseWorkflowNode) -> String {
        switch node.kind {
        case .modifyVersion:
            if node.versionRules.isEmpty {
                return L10n.t("未配置版本文件规则")
            }
            let titles = node.versionRules.map(\.displayTitle).filter { !$0.isEmpty }
            if titles.isEmpty {
                return L10n.tFormat("%d 个版本文件规则", node.versionRules.count)
            }
            return titles.joined(separator: "、")
        case .createPullRequest:
            let projectName: String
            if node.targetProjectKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                projectName = L10n.t("当前项目")
            } else {
                projectName = projects.first(where: { $0.key == node.targetProjectKey })?.optionTitle
                    ?? L10n.t("未知项目")
            }
            let source = node.sourceBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = node.targetBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(projectName) · \(source.isEmpty ? "—" : source) → \(target.isEmpty ? "—" : target)"
        case .waitVersionTagBuild:
            let template = node.tagTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(droneConfigurationLabel(node)) · \(template.isEmpty ? "{version}" : template)"
        case .pullTestBranch:
            return L10n.tFormat("拉取测试分支 %@", testBranchDisplay)
        case .mergeSourceToTest:
            return L10n.tFormat("来源分支 → %@", testBranchDisplay)
        case .pushTestBranch:
            return L10n.tFormat("推送测试分支 %@", testBranchDisplay)
        case .droneBuild:
            return "\(droneConfigurationLabel(node)) · \(testBranchDisplay)"
        case .dronePromote:
            let target = node.promoteTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetText = target.isEmpty ? L10n.t("按配置目标") : target
            return "\(droneConfigurationLabel(node)) · \(targetText)"
        case .argocdDeploy:
            let config = node.integrationID.flatMap { id in
                profile.argoCDConfigurations.first(where: { $0.id == id })
            }
            let application = config?.application.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if application.isEmpty {
                return L10n.tFormat("Argo CD %@", argoCDConfigurationLabel(node))
            }
            return "\(argoCDConfigurationLabel(node)) · \(application)"
        }
    }

    private func canAddWorkflowNode(kind: ReleaseWorkflowNode.Kind) -> Bool {
        guard canAppendWorkflowNode, availableWorkflowKinds.contains(kind) else { return false }
        switch kind {
        case .modifyVersion:
            return !hasVersionNode
        case .pullTestBranch, .mergeSourceToTest, .pushTestBranch:
            return !activeWorkflowNodes.contains { $0.kind == kind }
        default:
            return true
        }
    }

    private func addWorkflowNode(_ kind: ReleaseWorkflowNode.Kind) {
        ruleError = nil
        guard canAddWorkflowNode(kind: kind) else { return }
        let node: ReleaseWorkflowNode
        switch kind {
        case .modifyVersion:
            node = .modifyVersion()
            activeWorkflowNodes.append(node)
        case .createPullRequest:
            node = .createPullRequest()
            activeWorkflowNodes.append(node)
        case .waitVersionTagBuild:
            node = .waitVersionTagBuild(droneConfigID: profile.droneConfigurations.first?.id)
            activeWorkflowNodes.append(node)
        case .pullTestBranch:
            node = .pullTestBranch()
            activeWorkflowNodes.append(node)
        case .mergeSourceToTest:
            node = .mergeSourceToTest()
            activeWorkflowNodes.append(node)
        case .pushTestBranch:
            node = .pushTestBranch()
            activeWorkflowNodes.append(node)
        case .droneBuild:
            node = .droneBuild(droneConfigID: profile.droneConfigurations.first?.id)
            activeWorkflowNodes.append(node)
        case .dronePromote:
            node = .dronePromote(droneConfigID: profile.droneConfigurations.first?.id)
            activeWorkflowNodes.append(node)
        case .argocdDeploy:
            node = .argocdDeploy(argoCDConfigID: profile.argoCDConfigurations.first?.id)
            activeWorkflowNodes.append(node)
        }
        if publishMode == .production {
            activeWorkflowNodes = ReleaseAutomationSettings.normalizedProductionWorkflowNodes(
                activeWorkflowNodes
            )
        }
        editingWorkflowNode = WorkflowNodeEditRequest(nodeID: node.id)
    }

    private func deleteWorkflowNode(_ nodeID: UUID) {
        ruleError = nil
        if publishMode == .production {
            let remaining = normalizedProductionWorkflowNodes.filter { $0.id != nodeID }
            activeWorkflowNodes = ReleaseAutomationSettings.normalizedProductionWorkflowNodes(remaining)
        } else {
            activeWorkflowNodes.removeAll { $0.id == nodeID }
        }
        dismissWorkflowNodeEditor()
    }

    private func moveWorkflowNode(_ nodeID: UUID, by offset: Int) {
        let currentNodes = publishMode == .production
            ? normalizedProductionWorkflowNodes
            : activeWorkflowNodes
        guard let index = currentNodes.firstIndex(where: { $0.id == nodeID }) else { return }
        if publishMode == .production,
           currentNodes[index].kind == .modifyVersion {
            return
        }
        let destination = index + offset
        guard currentNodes.indices.contains(destination) else { return }
        if publishMode == .production,
           currentNodes[destination].kind == .modifyVersion {
            return
        }
        var nodes = currentNodes
        nodes.swapAt(index, destination)
        activeWorkflowNodes = publishMode == .production
            ? ReleaseAutomationSettings.normalizedProductionWorkflowNodes(nodes)
            : nodes
        ruleError = nil
    }

    private func dismissWorkflowNodeEditor() {
        activeSheet = nil
        activeBranchPicker = nil
        ruleError = nil
        isAnalyzingVersionRules = false
        versionRuleAnalysisMessage = nil
        versionRuleAnalysisError = nil
        editingWorkflowNode = nil
    }

    private func workflowNodeEditorSheet(nodeID: UUID) -> some View {
        let binding = workflowNodeBinding(nodeID: nodeID)
        let current = binding.wrappedValue
        let currentNodes = publishMode == .production
            ? normalizedProductionWorkflowNodes
            : activeWorkflowNodes
        let index = currentNodes.firstIndex(where: { $0.id == nodeID }) ?? 0
        let total = currentNodes.count
        let workflowPlan = publishMode == .production
            ? ReleaseAutomationSettings.productionWorkflowSteps(for: activeWorkflowNodes)
            : []
        let planIndex = workflowPlan.firstIndex { item in
            if case .node(let node) = item { return node.id == nodeID }
            return false
        }
        let headerIndex = (planIndex ?? index) + 1
        let headerTotal = workflowPlan.isEmpty ? max(total, 1) : workflowPlan.count
        let isVersionFixed = publishMode == .production && current.kind == .modifyVersion
        let hasVersionNodeInList = currentNodes.contains { $0.kind == .modifyVersion }
        let minimumMoveIndex = publishMode == .production && hasVersionNodeInList ? 1 : 0
        let canMoveUp = !isVersionFixed && index > minimumMoveIndex
        let canMoveDown = !isVersionFixed && index < total - 1
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(current.kind.accentColor.opacity(0.12))
                    Image(systemName: workflowNodeIcon(current.kind))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(current.kind.accentColor)
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: workflowNodeTitle(current.kind))
                        .font(KnotTheme.Fonts.largeTitle)
                    Text(verbatim: L10n.tFormat("节点 %d / %d", headerIndex, headerTotal))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                KnotCloseButton(
                    diameter: 24,
                    accessibilityLabel: L10n.t("Close")
                ) {
                    dismissWorkflowNodeEditor()
                }
            }
            KnotDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch current.kind {
                    case .modifyVersion:
                        modifyVersionNodeBody(node: binding)
                    case .createPullRequest:
                        pullRequestNodeBody(node: binding)
                    case .waitVersionTagBuild:
                        waitVersionTagBuildNodeBody(node: binding)
                    case .droneBuild:
                        droneBuildNodeBody(node: binding)
                    case .dronePromote:
                        dronePromoteNodeBody(node: binding)
                    case .argocdDeploy:
                        argocdDeployNodeBody(node: binding)
                    case .pullTestBranch, .mergeSourceToTest, .pushTestBranch:
                        staticTestStepBody(node: binding)
                    }
                    if let ruleError {
                        Text(verbatim: ruleError)
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            KnotDivider()
            HStack(spacing: 8) {
                Button(L10n.t("删除流程节点")) {
                    deleteWorkflowNode(nodeID)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.destructive, size: .compact))

                Button {
                    moveWorkflowNode(nodeID, by: -1)
                } label: {
                    Image(systemName: "arrow.up")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .disabled(!canMoveUp)
                .help(L10n.t("上移节点"))

                Button {
                    moveWorkflowNode(nodeID, by: 1)
                } label: {
                    Image(systemName: "arrow.down")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .disabled(!canMoveDown)
                .help(L10n.t("下移节点"))

                Spacer(minLength: 0)

                Button(L10n.t("完成")) {
                    dismissWorkflowNodeEditor()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 640, height: editorHeight(for: current.kind))
        .knotSheetSurface()
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .filePicker(let request):
                VersionFilePickerSheet(
                    projects: projects,
                    initialProjectKey: request.initialProjectKey
                ) { url in
                    applyPickedFile(
                        url,
                        to: request.ruleID,
                        openPatternAfterPick: request.openPatternAfterPick
                    )
                }
                .id(request.id)
            case .pattern(let request):
                VersionRuleSelectionSheet(
                    filePath: request.filePath,
                    fileURL: request.fileURL,
                    initialKind: request.initialKind,
                    initialFieldOrPattern: request.initialFieldOrPattern
                ) { kind, value in
                    applyVersionRule(kind: kind, fieldOrPattern: value, to: request.ruleID)
                }
                .id(request.id)
            }
        }
    }

    private func editorHeight(for kind: ReleaseWorkflowNode.Kind) -> CGFloat {
        switch kind {
        case .modifyVersion:
            return 540
        case .waitVersionTagBuild, .droneBuild, .dronePromote, .argocdDeploy:
            return 460
        case .createPullRequest:
            return 460
        case .pullTestBranch, .mergeSourceToTest, .pushTestBranch:
            return 380
        }
    }

    private var templateSection: some View {
        section("提交与合并请求模板") {
            SettingsFieldRow(
                title: "提交说明",
                placeholder: ReleaseAutomationSettings.defaultCommitMessage,
                text: activeConfigurationBinding.commitMessageTemplate
            )
            Text(verbatim: L10n.t("模板支持占位符：{branch} 当前发布分支；{base} 基线分支；{version} 本次发布版本号；{source} 原始来源分支（发起发布的分支）。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)
            SettingsFieldRow(
                title: "合并请求标题",
                placeholder: ReleaseAutomationSettings.defaultPullRequestTitle,
                text: activeConfigurationBinding.pullRequestTitleTemplate
            )
        }
    }

    private func workflowNodeBinding(nodeID: UUID) -> Binding<ReleaseWorkflowNode> {
        Binding(
            get: {
                activeWorkflowNodes.first(where: { $0.id == nodeID })
                    ?? .modifyVersion(id: nodeID)
            },
            set: { updated in
                guard let index = activeWorkflowNodes.firstIndex(where: { $0.id == nodeID }) else {
                    return
                }
                activeWorkflowNodes[index] = updated
            }
        )
    }

    @ViewBuilder
    private func modifyVersionNodeBody(node: Binding<ReleaseWorkflowNode>) -> some View {
        let rules = node.wrappedValue.versionRules
        Text(L10n.t("按顺序替换指定文件中的版本号并提交到发布分支。JSON / YAML / Plist 支持字段名；正则模式需包含一个捕获组匹配当前版本号。生产发布执行到该节点时可选择发布全部文件或按勾选的文件修改。"))
            .font(KnotTheme.Fonts.footnote)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
        if rules.isEmpty {
            Text(L10n.t("当前节点尚未配置版本号文件规则；执行时将跳过版本修改。"))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 8) {
                ForEach(node.versionRules) { $rule in
                    versionRuleRow(rule: $rule)
                }
            }
        }
        HStack(spacing: 8) {
            Button(L10n.t("添加版本文件规则")) {
                ruleError = nil
                node.wrappedValue.versionRules.append(
                    ReleaseVersionFileRule(
                        filePath: "",
                        kind: .json,
                        fieldOrPattern: "version"
                    )
                )
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))

            Button {
                chooseGitOpsFileAndAnalyzeRules(nodeID: node.wrappedValue.id)
            } label: {
                HStack(spacing: 4) {
                    if isAnalyzingVersionRules {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    Text(L10n.t("自动分析并生成规则"))
                }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            .disabled(isAnalyzingVersionRules)
            .help(L10n.t("选择 GitOps 项目下的任意一个发布文件，自动分析同项目各环境文件并生成版本号规则"))
            Spacer(minLength: 0)
        }
        if let versionRuleAnalysisMessage {
            Text(verbatim: versionRuleAnalysisMessage)
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(KnotTheme.Colors.nimblePositive)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let versionRuleAnalysisError {
            Text(verbatim: versionRuleAnalysisError)
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseGitOpsFileAndAnalyzeRules(nodeID: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.t("分析并生成")
        panel.message = L10n.t("选择 GitOps 项目下的发布文件（例如 kustomization.yaml）")
        if let path = selectedProject?.repositoryPath, !path.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: path)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        versionRuleAnalysisMessage = nil
        versionRuleAnalysisError = nil
        isAnalyzingVersionRules = true
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                GitOpsVersionRuleAnalyzer.analyze(selectedFileURL: url)
            }.value
            isAnalyzingVersionRules = false
            applyAnalyzedVersionRules(result, nodeID: nodeID)
        }
    }

    private func applyAnalyzedVersionRules(
        _ result: ReleaseVersionRuleAnalysisResult,
        nodeID: UUID
    ) {
        guard let nodeIndex = activeWorkflowNodes.firstIndex(where: { $0.id == nodeID }) else {
            versionRuleAnalysisError = L10n.t("当前版本节点已关闭，无法写入自动分析结果。")
            return
        }
        guard !result.rules.isEmpty else {
            versionRuleAnalysisMessage = nil
            versionRuleAnalysisError = L10n.t("未在所选文件及同项目其他环境文件中发现可更新的版本字段。")
            return
        }
        var existing = activeWorkflowNodes[nodeIndex].versionRules
        var added = 0
        var duplicates = 0
        for rule in result.rules {
            if existing.contains(where: {
                $0.filePath == rule.filePath
                    && $0.kind == rule.kind
                    && $0.fieldOrPattern == rule.fieldOrPattern
            }) {
                duplicates += 1
                continue
            }
            existing.append(rule)
            added += 1
        }
        activeWorkflowNodes[nodeIndex].versionRules = existing
        versionRuleAnalysisError = nil
        var message = L10n.tFormat(
            "已分析 %d 个版本文件，生成 %d 条规则，新增 %d 条。",
            result.analyzedFiles.count,
            result.rules.count,
            added
        )
        if duplicates > 0 {
            message += L10n.tFormat("跳过 %d 条重复规则。", duplicates)
        }
        if !result.skippedFiles.isEmpty {
            message += L10n.tFormat("另有 %d 个文件未发现可用版本字段。", result.skippedFiles.count)
        }
        versionRuleAnalysisMessage = message
    }

    @ViewBuilder
    private func pullRequestNodeBody(node: Binding<ReleaseWorkflowNode>) -> some View {
        let targetKey = node.wrappedValue.targetProjectKey
        let nodeID = node.wrappedValue.id
        let branchProjectKey = targetKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? selectedProjectKey
            : targetKey
        HStack(spacing: 8) {
            Text(L10n.t("合并项目"))
                .font(KnotTheme.Fonts.calloutSemibold)
                .frame(width: 70, alignment: .leading)
            Picker("", selection: node.targetProjectKey) {
                Text(L10n.t("当前项目")).tag("")
                ForEach(projects.filter { $0.key != selectedProjectKey }) { project in
                    Text(verbatim: project.optionTitle).tag(project.key)
                }
            }
            .labelsHidden()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        if !targetKey.isEmpty,
           !projects.contains(where: { $0.key == targetKey }) {
            Text(L10n.t("目标项目配置已不存在，请重新选择合并项目。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .fixedSize(horizontal: false, vertical: true)
        }
        branchPickerField(
            title: "从分支",
            placeholder: "{branch} 或 release/1.0.50",
            text: node.sourceBranch,
            rowID: "\(nodeID.uuidString)-\(BranchField.source.rawValue)",
            destination: .workflowNode(nodeID: nodeID, field: .source),
            projectKey: branchProjectKey
        )
        branchPickerField(
            title: "合并到",
            placeholder: "{base} 或 main",
            text: node.targetBranch,
            rowID: "\(nodeID.uuidString)-\(BranchField.target.rawValue)",
            destination: .workflowNode(nodeID: nodeID, field: .target),
            projectKey: branchProjectKey
        )
        Text(verbatim: L10n.t("可从右侧按钮搜索选择分支或占位符；{branch} 当前发布分支、{base} 基线分支、{version} 本次发布版本号、{source} 原始来源分支。"))
            .font(KnotTheme.Fonts.footnote)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func nodePickerRow<Content: View>(
        title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(KnotTheme.Fonts.calloutSemibold)
                .frame(width: 70, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }

    private func droneConfigurationPicker(node: Binding<ReleaseWorkflowNode>) -> some View {
        let configs = profile.droneConfigurations
        let selectedID = node.wrappedValue.integrationID
        return VStack(alignment: .leading, spacing: 4) {
            nodePickerRow(title: "Drone 配置") {
                if configs.isEmpty {
                    Text(L10n.t("请先在「服务配置」中添加 Drone 配置"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker("", selection: Binding(
                        get: { selectedID },
                        set: { newID in
                            node.wrappedValue.integrationID = newID
                            if node.wrappedValue.kind == .dronePromote {
                                let targets = newID.flatMap { id in
                                    profile.droneConfigurations.first(where: { $0.id == id })
                                }?.normalizedPromoteTargets ?? []
                                let explicit = node.wrappedValue.promoteTarget
                                if !explicit.isEmpty, !targets.contains(explicit) {
                                    node.wrappedValue.promoteTarget = ""
                                }
                            }
                        }
                    )) {
                        if !configs.contains(where: { $0.id == selectedID }) {
                            Text(L10n.t("请选择 Drone 配置")).tag(UUID?.none)
                        }
                        ForEach(configs) { config in
                            Text(verbatim: config.displayName).tag(Optional(config.id))
                        }
                    }
                    .labelsHidden()
                }
            }
            if let selectedID,
               let config = profile.droneConfigurations.first(where: { $0.id == selectedID }) {
                let repo = config.repository.trimmingCharacters(in: .whitespacesAndNewlines)
                Text(verbatim: L10n.tFormat(
                    "地址：%@ · 仓库：%@ · Promote 目标：%@",
                    config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "—" : config.serverURL,
                    repo.isEmpty ? "—" : repo,
                    config.normalizedPromoteTargets.isEmpty
                        ? "—" : config.normalizedPromoteTargets.joined(separator: " / ")
                ))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func argoCDConfigurationPicker(node: Binding<ReleaseWorkflowNode>) -> some View {
        let configs = profile.argoCDConfigurations
        let selectedID = node.wrappedValue.integrationID
        return VStack(alignment: .leading, spacing: 4) {
            nodePickerRow(title: "Argo 配置") {
                if configs.isEmpty {
                    Text(L10n.t("请先在「服务配置」中添加 Argo CD 配置"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker("", selection: Binding(
                        get: { selectedID },
                        set: { node.wrappedValue.integrationID = $0 }
                    )) {
                        if !configs.contains(where: { $0.id == selectedID }) {
                            Text(L10n.t("请选择 Argo CD 配置")).tag(UUID?.none)
                        }
                        ForEach(configs) { config in
                            Text(verbatim: config.displayName).tag(Optional(config.id))
                        }
                    }
                    .labelsHidden()
                }
            }
            if let selectedID,
               let config = profile.argoCDConfigurations.first(where: { $0.id == selectedID }) {
                let target = config.target.trimmingCharacters(in: .whitespacesAndNewlines)
                Text(verbatim: L10n.tFormat(
                    "地址：%@ · 应用：%@ · 容器：%@",
                    config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "—" : config.serverURL,
                    config.application.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "—" : config.application,
                    target.isEmpty ? L10n.t("等待应用整体健康") : target
                ))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func waitVersionTagBuildNodeBody(node: Binding<ReleaseWorkflowNode>) -> some View {
        Text(L10n.t("等待当前发布版本对应标签的 Drone 构建完成。标签名由模板生成，支持 {version}、{branch}、{base}、{source} 占位符。"))
            .font(KnotTheme.Fonts.footnote)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
        droneConfigurationPicker(node: node)
        SettingsFieldRow(
            title: "标签模板",
            placeholder: "{version} 或 v{version}",
            text: node.tagTemplate
        )
        Text(verbatim: L10n.t("例如版本号为 1.2.3 时，{version} 对应 1.2.3，v{version} 对应 v1.2.3；节点将等待对应标签的 Drone 构建成功后再继续。"))
            .font(KnotTheme.Fonts.footnote)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 14)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func droneBuildNodeBody(node: Binding<ReleaseWorkflowNode>) -> some View {
        Text(L10n.t("监控本次推送的测试分支提交在 Drone 中创建的构建；打包成功后才继续后续节点。"))
            .font(KnotTheme.Fonts.footnote)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
        droneConfigurationPicker(node: node)
    }

    @ViewBuilder
    private func dronePromoteNodeBody(node: Binding<ReleaseWorkflowNode>) -> some View {
        let config = node.wrappedValue.integrationID.flatMap { id in
            profile.droneConfigurations.first(where: { $0.id == id })
        }
        let targets = config?.normalizedPromoteTargets ?? []
        let explicit = node.wrappedValue.promoteTarget
        Text(L10n.t("使用前面 Drone 构建节点的构建编号触发 Promote。可在配置中维护多个目标，或在此处固定本次目标。"))
            .font(KnotTheme.Fonts.footnote)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
        droneConfigurationPicker(node: node)
        nodePickerRow(title: "Promote 目标") {
            Picker("", selection: node.promoteTarget) {
                Text(L10n.t("运行时选择（多目标时提示选择）")).tag("")
                if !explicit.isEmpty, !targets.contains(explicit) {
                    Text(verbatim: explicit).tag(explicit)
                }
                ForEach(targets, id: \.self) { target in
                    Text(verbatim: target).tag(target)
                }
            }
            .labelsHidden()
        }
        if config == nil {
            Text(L10n.t("请选择可用的 Drone 配置后设置 Promote 目标。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func argocdDeployNodeBody(node: Binding<ReleaseWorkflowNode>) -> some View {
        Text(L10n.t("轮询所选 Argo CD 应用，确认同步成功、健康状态正常且目标容器/工作负载已启动后再继续。"))
            .font(KnotTheme.Fonts.footnote)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
        argoCDConfigurationPicker(node: node)
    }

    @ViewBuilder
    private func staticTestStepBody(node: Binding<ReleaseWorkflowNode>) -> some View {
        let branch = testBranchDisplay
        switch node.wrappedValue.kind {
        case .pullTestBranch:
            Text(verbatim: L10n.tFormat("先拉取远端测试分支 %@ 到本地。", branch))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
        case .mergeSourceToTest:
            Text(verbatim: L10n.tFormat("将发起发布的分支合并到测试分支 %@。", branch))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
        case .pushTestBranch:
            Text(verbatim: L10n.tFormat("将合并后的测试分支 %@ 推送到远端。", branch))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
        default:
            EmptyView()
        }
    }

    private var branchPlaceholderOptions: [BranchPlaceholderOption] {
        [
            BranchPlaceholderOption(token: "{branch}", detail: L10n.t("当前发布分支")),
            BranchPlaceholderOption(token: "{base}", detail: L10n.t("基线分支")),
            BranchPlaceholderOption(token: "{version}", detail: L10n.t("本次发布版本号")),
            BranchPlaceholderOption(token: "{source}", detail: L10n.t("原始来源分支")),
        ]
    }

    private func branchPickerField(
        title: LocalizedStringKey,
        placeholder: String,
        text: Binding<String>,
        rowID: String,
        destination: BranchPickerDestination,
        projectKey: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(KnotTheme.Fonts.calloutSemibold)
                .frame(width: 70, alignment: .leading)
            TextField("", text: text, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .knotFieldSurface()
            Button {
                branchSearchQuery = ""
                activeBranchPicker = BranchPickerTarget(
                    id: rowID,
                    destination: destination,
                    projectKey: projectKey
                )
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "magnifyingglass")
                    Text(L10n.t("选择分支"))
                }
                .font(KnotTheme.Fonts.captionMedium)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(
                    KnotTheme.Colors.nimbleModified.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("搜索并选择分支"))
            .popover(item: branchPickerBinding(rowID: rowID)) { target in
                branchPickerPopover(target)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }

    private func branchPickerBinding(rowID: String) -> Binding<BranchPickerTarget?> {
        Binding(
            get: {
                activeBranchPicker?.id == rowID ? activeBranchPicker : nil
            },
            set: { newValue in
                if newValue == nil, activeBranchPicker?.id == rowID {
                    activeBranchPicker = nil
                } else {
                    activeBranchPicker = newValue
                }
            }
        )
    }

    private func branchValue(for target: BranchPickerTarget) -> String {
        switch target.destination {
        case .workflowNode(let nodeID, let field):
            guard let node = activeWorkflowNodes.first(where: { $0.id == nodeID }) else {
                return ""
            }
            switch field {
            case .source: return node.sourceBranch
            case .target: return node.targetBranch
            }
        case .testBranch:
            return profile.testBranch
        }
    }

    private func setBranchValue(_ value: String, for target: BranchPickerTarget) {
        switch target.destination {
        case .workflowNode(let nodeID, let field):
            guard let index = activeWorkflowNodes.firstIndex(where: { $0.id == nodeID }) else {
                return
            }
            switch field {
            case .source:
                activeWorkflowNodes[index].sourceBranch = value
            case .target:
                activeWorkflowNodes[index].targetBranch = value
            }
        case .testBranch:
            profile.testBranch = value
        }
    }

    private func requestBranchOptions(for projectKey: String) {
        let key = projectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if branchOptionsByProject[key] != nil || branchLoadingProjects.contains(key) {
            return
        }
        guard let project = projects.first(where: { $0.key == key }) else {
            branchOptionsByProject[key] = []
            return
        }
        guard let repositoryPath = project.repositoryPath, !repositoryPath.isEmpty else {
            branchOptionsByProject[key] = []
            return
        }
        let url = URL(fileURLWithPath: repositoryPath).standardizedFileURL
        let canonicalTarget = url.resolvingSymlinksInPath().path.lowercased()
        if let tab = appModel.tabs.first(where: { tab in
            tab.url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() == canonicalTarget
        }) {
            branchOptionsByProject[key] = Self.collectBranchNames(
                refs: tab.model.snapshot.refs,
                remotes: tab.model.snapshot.remotes
            )
            return
        }
        branchLoadingProjects.insert(key)
        let task = Task {
            let names = await Task.detached(priority: .utility) {
                guard let repository = try? await GitRepository.open(at: url),
                      let refs = try? await repository.refs(),
                      let remotes = try? await repository.remotes() else {
                    return [String]()
                }
                return Self.collectBranchNames(refs: refs, remotes: remotes)
            }.value
            guard !Task.isCancelled else { return }
            branchOptionsByProject[key] = names
            branchLoadingProjects.remove(key)
            branchOptionTasks[key] = nil
        }
        branchOptionTasks[key] = task
    }

    nonisolated private static func collectBranchNames(refs: [RefInfo], remotes: [RemoteInfo]) -> [String] {
        var names = Set<String>()
        for ref in refs where ref.kind == .branch && !ref.shortName.isEmpty {
            names.insert(ref.shortName)
        }
        let remoteNames = remotes.map(\.name)
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        for ref in refs where ref.kind == .remoteBranch {
            var value = ref.shortName
            var stripped = false
            for remote in remoteNames where value.hasPrefix(remote + "/") {
                value = String(value.dropFirst(remote.count + 1))
                stripped = true
                break
            }
            if !stripped, let slash = value.firstIndex(of: "/") {
                value = String(value[value.index(after: slash)...])
            }
            if !value.isEmpty, value != "HEAD", !value.hasSuffix("/HEAD") {
                names.insert(value)
            }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func branchPickerPopover(_ target: BranchPickerTarget) -> some View {
        let all = branchOptionsByProject[target.projectKey] ?? []
        let query = branchSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let supportsPlaceholders: Bool = {
            if case .workflowNode = target.destination { return true }
            return false
        }()
        let placeholders = supportsPlaceholders
            ? branchPlaceholderOptions.filter { option in
                query.isEmpty
                    || option.token.localizedCaseInsensitiveContains(query)
                    || option.detail.localizedCaseInsensitiveContains(query)
            }
            : []
        let filtered = query.isEmpty
            ? all
            : all.filter { $0.localizedCaseInsensitiveContains(query) }
        let current = branchValue(for: target)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.tertiary)
                TextField("", text: $branchSearchQuery, prompt: Text(L10n.t("搜索分支或占位符")))
                    .textFieldStyle(.plain)
                    .font(KnotTheme.Fonts.body)
                if !branchSearchQuery.isEmpty {
                    Button {
                        branchSearchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(KnotTheme.Fonts.small)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .knotFieldSurface()

            if !placeholders.isEmpty {
                Text(L10n.t("占位符"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(placeholders) { option in
                        branchChoiceRow(
                            title: option.token,
                            subtitle: option.detail,
                            systemImage: "curlybraces",
                            isSelected: current == option.token
                        ) {
                            setBranchValue(option.token, for: target)
                            activeBranchPicker = nil
                        }
                    }
                }
            }

            if branchLoadingProjects.contains(target.projectKey) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在读取分支…"))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if all.isEmpty {
                Text(L10n.t("未读取到分支，可直接在输入框手动填写。"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if filtered.isEmpty {
                if placeholders.isEmpty {
                    Text(L10n.t("没有匹配的分支"))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(L10n.t("分支"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filtered, id: \.self) { branch in
                            branchChoiceRow(
                                title: branch,
                                systemImage: "arrow.triangle.branch",
                                isSelected: branch == current
                            ) {
                                setBranchValue(branch, for: target)
                                activeBranchPicker = nil
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 180)
            }
        }
        .padding(12)
        .frame(width: 300)
        .onAppear {
            requestBranchOptions(for: target.projectKey)
        }
    }

    private func branchChoiceRow(
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(KnotTheme.Colors.nimblePositive)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? KnotTheme.Colors.nimbleSelection : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Project loading

    private func refreshProjects() async {
        isLoadingProjects = true
        defer { isLoadingProjects = false }

        var map: [String: ReleaseProjectMetadata] = [:]
        for metadata in ReleaseProjectProfileStore.allProjects() {
            map[metadata.key] = metadata
        }

        // 当前已打开项目（含项目列中的全部标签）直接按快照远端地址登记。
        var openIdentities: [ReleaseProjectIdentity] = []
        for tab in appModel.tabs {
            let preferred = appModel.projectDisplayTitle(for: tab.url)
            let identity = ReleaseProjectIdentity.resolve(
                remotes: tab.model.snapshot.remotes,
                repositoryURL: tab.url,
                preferredName: preferred
            )
            openIdentities.append(identity)
        }
        if let active = appModel.viewModel {
            let identity = ReleaseProjectProfileStore.identity(for: active)
            if !openIdentities.contains(where: { $0.key == identity.key }) {
                openIdentities.append(identity)
            }
        }
        for identity in openIdentities {
            _ = ReleaseProjectProfileStore.profile(for: identity)
            map[identity.key] = identity.metadata
        }

        let existingPaths = Set(map.values.compactMap { metadata -> String? in
            metadata.repositoryPath?.precomposedStringWithCanonicalMapping.lowercased()
        })
        let recentCandidates: [(URL, String)] = appModel.recentRepositories
            .prefix(10)
            .compactMap { url in
                let canonical = url.standardizedFileURL
                    .resolvingSymlinksInPath()
                    .path
                    .precomposedStringWithCanonicalMapping
                    .lowercased()
                guard !existingPaths.contains(canonical) else { return nil }
                return (url, appModel.projectDisplayTitle(for: url))
            }

        if !recentCandidates.isEmpty {
            let discovered = await Task.detached(priority: .utility) {
                var identities: [ReleaseProjectIdentity] = []
                for (url, preferred) in recentCandidates {
                    guard let repository = try? await GitRepository.open(at: url),
                          let remotes = try? await repository.remotes() else { continue }
                    identities.append(
                        ReleaseProjectIdentity.resolve(
                            remotes: remotes,
                            repositoryURL: url,
                            preferredName: preferred
                        )
                    )
                }
                return identities
            }.value
            for identity in discovered where map[identity.key] == nil {
                _ = ReleaseProjectProfileStore.profile(for: identity)
                map[identity.key] = identity.metadata
            }
        }

        let sorted = map.values.sorted { lhs, rhs in
            if lhs.displayName != rhs.displayName {
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
            return lhs.remoteLabel.localizedStandardCompare(rhs.remoteLabel) == .orderedAscending
        }
        projects = sorted

        if selectedProjectKey.isEmpty || !sorted.contains(where: { $0.key == selectedProjectKey }) {
            let preferredKey: String
            if let active = appModel.viewModel {
                let identity = ReleaseProjectProfileStore.identity(for: active)
                preferredKey = sorted.contains(where: { $0.key == identity.key })
                    ? identity.key
                    : (sorted.first?.key ?? "")
            } else {
                preferredKey = sorted.first?.key ?? ""
            }
            selectedProjectKey = preferredKey
            if !preferredKey.isEmpty {
                loadProfile(for: preferredKey)
            }
        } else {
            loadProfile(for: selectedProjectKey)
        }
    }

    private func loadProfile(for key: String) {
        guard let project = projects.first(where: { $0.key == key }) else { return }
        let identity = ReleaseProjectIdentity(
            key: project.key,
            displayName: project.displayName,
            remoteLabel: project.remoteLabel,
            repositoryPath: project.repositoryPath
        )
        let stored = ReleaseProjectProfileStore.profile(for: identity)
        profile = stored
        loadedProfile = stored
        if let id = selectedConfigurationID,
           stored.releaseConfigurations.contains(where: { $0.id == id }) {
            selectedConfigurationID = id
        } else {
            selectedConfigurationID = stored.releaseConfigurations.first?.id
        }
    }

    private func saveProfile(_ value: ReleaseProjectProfile, for key: String) {
        guard let project = projects.first(where: { $0.key == key }) else { return }
        let identity = ReleaseProjectIdentity(
            key: project.key,
            displayName: project.displayName,
            remoteLabel: project.remoteLabel,
            repositoryPath: project.repositoryPath
        )
        ReleaseProjectProfileStore.save(value, for: identity)
    }

    // MARK: - Helpers

    private func section<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(KnotTheme.Fonts.calloutSemibold)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 8) {
                content()
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .knotSettingsCardSurface()
        }
    }

    private func kindTitle(_ kind: ReleaseVersionFileRule.Kind) -> String {
        switch kind {
        case .json: return "JSON"
        case .yaml: return "YAML"
        case .plist: return "Plist"
        case .regex: return L10n.t("正则")
        }
    }

    private func kindPlaceholder(_ kind: ReleaseVersionFileRule.Kind) -> String {
        switch kind {
        case .json: return "字段名，例如 version"
        case .yaml: return "字段名，例如 version"
        case .plist: return "字段名，例如 CFBundleShortVersionString"
        case .regex: return L10n.t("正则（捕获组 1 为版本号）")
        }
    }

    private var repositoryRootURL: URL? {
        guard let path = selectedProject?.repositoryPath, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        return url
    }

    private func resolvedVersionFileURL(for rawPath: String) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        guard let root = repositoryRootURL else { return nil }
        return root.appendingPathComponent(expanded).standardizedFileURL
    }

    private func storedPath(for url: URL) -> String {
        guard let root = repositoryRootURL else {
            return url.standardizedFileURL.path
        }
        let rootPath = root.standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        let fileURL = url.standardizedFileURL
        let filePath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        if filePath.hasPrefix(rootPath + "/") {
            return String(filePath.dropFirst(rootPath.count + 1))
        }
        return fileURL.path
    }

    private func ruleLocation(ruleID: UUID) -> (nodeIndex: Int, ruleIndex: Int)? {
        for (nodeIndex, node) in activeWorkflowNodes.enumerated() {
            if let ruleIndex = node.versionRules.firstIndex(where: { $0.id == ruleID }) {
                return (nodeIndex, ruleIndex)
            }
        }
        return nil
    }

    private func updateRulePath(_ rawPath: String, for ruleID: UUID) {
        guard let location = ruleLocation(ruleID: ruleID) else { return }
        let previous = activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex]
        guard rawPath != previous.filePath else { return }
        activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex].filePath = rawPath
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let detected = ReleaseVersionFileRule.inferredKind(forPath: trimmed)
        activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex].kind = detected
        let existingField = previous.fieldOrPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultField = ReleaseVersionFileRule.defaultField(for: detected)
        if detected == .regex {
            if previous.kind != .regex && (existingField.isEmpty || existingField == "version" || existingField == "CFBundleShortVersionString") {
                activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex].fieldOrPattern = ""
            }
        } else if existingField.isEmpty
                    || existingField == "version"
                    || existingField == "CFBundleShortVersionString" {
            activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex].fieldOrPattern = defaultField
        }
    }

    private func applyPickedFile(
        _ url: URL,
        to ruleID: UUID,
        openPatternAfterPick: Bool
    ) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            ruleError = L10n.t("请选择有效的本地文件。")
            return
        }
        let path = storedPath(for: url)
        updateRulePath(path, for: ruleID)
        if let location = ruleLocation(ruleID: ruleID),
           let data = try? Data(contentsOf: url),
           data.count <= 2 * 1024 * 1024,
           let content = String(data: data, encoding: .utf8),
           let detected = ReleaseVersionFileRule.detectedConfiguration(
               filePath: path,
               content: content
           ) {
            activeWorkflowNodes[location.nodeIndex]
                .versionRules[location.ruleIndex].kind = detected.kind
            activeWorkflowNodes[location.nodeIndex]
                .versionRules[location.ruleIndex].fieldOrPattern = detected.fieldOrPattern
        }
        ruleError = nil
        activeSheet = nil
        if openPatternAfterPick {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                presentPatternSelection(for: ruleID)
            }
        }
    }

    private func beginFilePick(for rule: ReleaseVersionFileRule) {
        activeSheet = .filePicker(
            VersionFilePickerRequest(
                ruleID: rule.id,
                initialProjectKey: selectedProjectKey,
                openPatternAfterPick: false
            )
        )
    }

    private func beginSelection(for rule: ReleaseVersionFileRule) {
        guard let location = ruleLocation(ruleID: rule.id) else { return }
        if activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex].filePath
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            activeSheet = .filePicker(
                VersionFilePickerRequest(
                    ruleID: rule.id,
                    initialProjectKey: selectedProjectKey,
                    openPatternAfterPick: true
                )
            )
            return
        }
        presentPatternSelection(for: rule.id)
    }

    private func presentPatternSelection(for ruleID: UUID) {
        guard let location = ruleLocation(ruleID: ruleID) else { return }
        let updated = activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex]
        let path = updated.filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        guard let fileURL = resolvedVersionFileURL(for: path),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            ruleError = L10n.tFormat("找不到版本文件：%@", path)
            return
        }
        ruleError = nil
        activeSheet = .pattern(
            VersionRuleSelectionRequest(
                ruleID: updated.id,
                filePath: path,
                fileURL: fileURL,
                initialKind: updated.kind,
                initialFieldOrPattern: updated.fieldOrPattern
            )
        )
    }

    private func handleFileDrop(_ providers: [NSItemProvider], ruleID: UUID) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let itemURL = item as? URL {
                url = itemURL
            } else if let text = item as? String {
                url = URL(string: text)
            }
            guard let url else { return }
            Task { @MainActor in
                applyPickedFile(url, to: ruleID, openPatternAfterPick: false)
            }
        }
        return true
    }

    private func applyVersionRule(
        kind: ReleaseVersionFileRule.Kind,
        fieldOrPattern: String,
        to ruleID: UUID
    ) {
        guard let location = ruleLocation(ruleID: ruleID) else { return }
        activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex].kind = kind
        activeWorkflowNodes[location.nodeIndex].versionRules[location.ruleIndex].fieldOrPattern = fieldOrPattern
        ruleError = nil
    }

    private func versionRuleRow(
        rule: Binding<ReleaseVersionFileRule>
    ) -> some View {
        let ruleID = rule.wrappedValue.id
        let isDropTarget = dropTargetRuleID == ruleID
        let compactPath = rule.wrappedValue.compactFilePath
        return VStack(alignment: .leading, spacing: 7) {
            TextField(
                "",
                text: rule.displayName,
                prompt: Text(L10n.t("配置名称（可选），例如 主版本 / 前端版本"))
            )
            .textFieldStyle(.plain)
            .font(.system(size: 11.5, weight: .semibold))
            .knotFieldSurface()

            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                Text(verbatim: compactPath.isEmpty ? L10n.t("未选择版本文件") : compactPath)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(
                        compactPath.isEmpty
                            ? KnotTheme.Colors.nimbleTextTertiary
                            : KnotTheme.Colors.nimbleTextSecondary
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(rule.wrappedValue.filePath.isEmpty ? L10n.t("未选择版本文件") : rule.wrappedValue.filePath)
                Spacer(minLength: 4)
                Button {
                    beginFilePick(for: rule.wrappedValue)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "folder")
                        Text(L10n.t("选择文件…"))
                    }
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(
                        KnotTheme.Colors.nimbleModified.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("先选择本地项目，再选择版本文件"))

                Button {
                    beginSelection(for: rule.wrappedValue)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "text.cursor")
                        Text(L10n.t("框选"))
                    }
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(
                        KnotTheme.Colors.nimbleModified.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("打开文件并框选版本号或 YAML 变量名生成规则"))

                Button {
                    if let location = ruleLocation(ruleID: ruleID) {
                        activeWorkflowNodes[location.nodeIndex].versionRules.remove(at: location.ruleIndex)
                    }
                    ruleError = nil
                } label: {
                    Image(systemName: "trash")
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(L10n.t("删除版本文件规则"))
            }

            HStack(spacing: 8) {
                Picker("", selection: rule.kind) {
                    ForEach(ReleaseVersionFileRule.Kind.allCases, id: \.self) { kind in
                        Text(verbatim: kindTitle(kind)).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 92)

                TextField(
                    "",
                    text: rule.fieldOrPattern,
                    prompt: Text(kindPlaceholder(rule.wrappedValue.kind))
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .knotFieldSurface()
            }
        }
        .padding(11)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.7),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                .strokeBorder(
                    isDropTarget
                        ? KnotTheme.Colors.nimbleModified
                        : KnotTheme.Colors.nimbleDivider,
                    lineWidth: isDropTarget ? 1.2 : 0.6
                )
        )
        .onDrop(
            of: [UTType.fileURL.identifier],
            isTargeted: Binding(
                get: { dropTargetRuleID == ruleID },
                set: { targeted in
                    if targeted {
                        dropTargetRuleID = ruleID
                    } else if dropTargetRuleID == ruleID {
                        dropTargetRuleID = nil
                    }
                }
            )
        ) { providers in
            handleFileDrop(providers, ruleID: ruleID)
        }
    }
}

private enum RuleSheet: Identifiable {
    case filePicker(VersionFilePickerRequest)
    case pattern(VersionRuleSelectionRequest)

    var id: UUID {
        switch self {
        case .filePicker(let request): return request.id
        case .pattern(let request): return request.id
        }
    }
}

private struct WorkflowNodeEditRequest: Identifiable {
    let id = UUID()
    let nodeID: UUID
}

private extension ReleaseWorkflowNode.Kind {
    /// 不同节点类型使用不同语义色。
    var accentColor: Color {
        switch self {
        case .modifyVersion, .droneBuild, .dronePromote:
            return KnotTheme.Colors.nimbleModified
        case .createPullRequest:
            return KnotTheme.Colors.nimbleRenamed
        case .waitVersionTagBuild:
            return KnotTheme.Colors.nimbleGroupOrange
        case .pullTestBranch, .mergeSourceToTest, .pushTestBranch:
            return KnotTheme.Colors.nimbleGroupTeal
        case .argocdDeploy:
            return KnotTheme.Colors.nimblePositive
        }
    }
}

private struct WorkflowNodeDragPreview: View {
    let kind: ReleaseWorkflowNode.Kind
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(kind.accentColor)
            Text(verbatim: title)
                .font(KnotTheme.Fonts.bodyLargeMedium)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(
            .regularMaterial,
            in: Capsule(style: .continuous)
        )
    }
}

private struct WorkflowNodeInsertionIndicator: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(KnotTheme.Colors.nimbleModified)
                .frame(width: 6, height: 6)
            Rectangle()
                .fill(KnotTheme.Colors.nimbleModified)
                .frame(height: 2)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WorkflowNodeDropDelegate: DropDelegate {
    let nodeID: UUID
    let rowHeight: CGFloat
    let onHover: (UUID, Bool) -> Void
    let onLeave: (UUID) -> Void
    let onDrop: (UUID, Bool, [NSItemProvider]) -> Bool

    private func insertsAfter(_ info: DropInfo) -> Bool {
        info.location.y > rowHeight / 2
    }

    func validateDrop(info: DropInfo) -> Bool {
        !info.itemProviders(for: [.plainText]).isEmpty
    }

    func dropEntered(info: DropInfo) {
        onHover(nodeID, insertsAfter(info))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        onHover(nodeID, insertsAfter(info))
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        onLeave(nodeID)
    }

    func performDrop(info: DropInfo) -> Bool {
        let providers = info.itemProviders(for: [.plainText])
        let handled = onDrop(nodeID, insertsAfter(info), providers)
        onLeave(nodeID)
        return handled
    }
}

private struct WorkflowNodePillCard: View {
    let index: Int
    let kind: ReleaseWorkflowNode.Kind
    let title: String
    let subtitle: String
    let systemImage: String
    let isDraggable: Bool
    let action: () -> Void
    @State private var hovered = false

    private var accent: Color { kind.accentColor }

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: "\(index + 1)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
                .frame(width: 22, height: 22)
                .background(
                    accent.opacity(hovered ? 0.20 : 0.11),
                    in: Circle()
                )
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                Text(verbatim: subtitle)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Image(systemName: isDraggable ? "line.3.horizontal" : "lock.fill")
                .font(KnotTheme.Fonts.microSemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            Image(systemName: "chevron.right")
                .font(KnotTheme.Fonts.microSemibold)
                .foregroundStyle(
                    hovered ? accent : KnotTheme.Colors.nimbleTextTertiary
                )
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        // 扁平胶囊：参考首页网格/列表切换控件，使用柔和控件底色与细描边，
        // 去掉阴影和厚重色彩填充，仅用类型强调色标识图标、序号与悬浮态。
        .background(
            Capsule(style: .continuous)
                .fill(
                    hovered
                        ? accent.opacity(0.08)
                        : KnotTheme.Colors.nimbleControlFill
                )
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    accent.opacity(hovered ? 0.40 : 0.18),
                    lineWidth: 0.6
                )
        )
        .contentShape(Capsule(style: .continuous))
        .onTapGesture(perform: action)
        .onHover { hovered = $0 }
        .knotHoverAnimation(hovered)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAction { action() }
    }
}


private struct WorkflowFixedStepCard: View {
    let index: Int
    let title: String
    let subtitle: String
    let systemImage: String

    private var accent: Color { KnotTheme.Colors.nimbleGroupTeal }

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: "\(index + 1)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
                .frame(width: 22, height: 22)
                .background(accent.opacity(0.11), in: Circle())
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                Text(verbatim: subtitle)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Text(L10n.t("固定"))
                .font(KnotTheme.Fonts.microSemibold)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(
                    KnotTheme.Colors.nimbleControlFill,
                    in: Capsule(style: .continuous)
                )
            Image(systemName: "lock.fill")
                .font(KnotTheme.Fonts.microSemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(
            Capsule(style: .continuous)
                .fill(KnotTheme.Colors.nimbleControlFill)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(accent.opacity(0.14), lineWidth: 0.6)
        )
    }
}

private struct ReleaseConfigurationOptionCard: View {
    let title: String
    let summary: String
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    private var accent: Color { KnotTheme.Colors.nimbleModified }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 22, height: 22)
                    .background(
                        accent.opacity(isSelected ? 0.18 : (hovered ? 0.15 : 0.11)),
                        in: Circle()
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .font(KnotTheme.Fonts.calloutLargeSemibold)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                    Text(verbatim: summary)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(
                        isSelected
                            ? accent
                            : KnotTheme.Colors.nimbleTextTertiary.opacity(0.7)
                    )
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(hovered ? 0.14 : 0.09)
                            : (hovered
                                ? KnotTheme.Colors.nimbleControlFill
                                : KnotTheme.Colors.nimbleHoverFill)
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? accent.opacity(hovered ? 0.50 : 0.38)
                            : KnotTheme.Colors.nimbleCardBorder.opacity(0.7),
                        lineWidth: isSelected ? 0.8 : 0.5
                    )
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .knotHoverAnimation(hovered)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

private struct VersionFilePickerRequest: Identifiable {
    let id = UUID()
    let ruleID: UUID
    let initialProjectKey: String
    let openPatternAfterPick: Bool
}

private struct VersionRuleSelectionRequest: Identifiable {
    let id = UUID()
    let ruleID: UUID
    let filePath: String
    let fileURL: URL
    let initialKind: ReleaseVersionFileRule.Kind
    let initialFieldOrPattern: String
}
