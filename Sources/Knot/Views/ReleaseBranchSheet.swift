import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// 分支右键「合并到发布分支」与「一键创建发布」弹窗。
/// 默认展示符合前缀规则的本地分支，也可切换远端分支搜索；
/// 目标不存在时自动从基线分支创建，再合并、修改版本并推送。
struct ReleaseBranchSheet: View {
    @ObservedObject var model: RepoViewModel
    let request: RepoViewModel.ReleaseBranchRequest

    @State private var profile = ReleaseProjectProfile()
    @State private var projectIdentity: ReleaseProjectIdentity?
    @State private var profileLoaded = false

    /// 触发发布时选定的发布配置；未指定时回退到项目第一套配置。
    private var selectedConfiguration: ReleaseConfiguration {
        if let id = request.configurationID,
           let configuration = profile.releaseConfigurations.first(where: { $0.id == id }) {
            return configuration
        }
        return profile.releaseConfigurations.first ?? ReleaseConfiguration()
    }

    private enum BranchSource: String, CaseIterable, Hashable {
        case local
        case remote
    }

    private enum StepID: Hashable {
        case merge
        case version(UUID)
        case push
        case waitTagBuild(UUID)
        case pullRequest(UUID)

        var id: String {
            switch self {
            case .merge: return "merge"
            case .version(let id): return "version-\(id.uuidString)"
            case .push: return "push"
            case .waitTagBuild(let id): return "waitTagBuild-\(id.uuidString)"
            case .pullRequest(let id): return "pullRequest-\(id.uuidString)"
            }
        }
    }

    private enum StepState: Equatable {
        case pending
        case running
        case succeeded(String)
        case skipped(String)
        case failed(String)

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }

        var isTerminalSuccess: Bool {
            switch self {
            case .succeeded, .skipped: return true
            case .pending, .running, .failed: return false
            }
        }
    }

    @State private var branchSource: BranchSource = .local
    @State private var query = ""
    @State private var releaseBranchName = ""
    @State private var remoteStartPoint: String?
    @State private var version = ""
    @State private var baseBranchOverride = ""
    @State private var stepStates: [StepID: StepState] = [:]
    @State private var running = false
    @State private var started = false
    @State private var validationMessage: String?
    @State private var pullRequestURLs: [UUID: URL] = [:]
    @State private var droneBuildURLs: [UUID: URL] = [:]
    @State private var waitTagBuildMessages: [UUID: String] = [:]
    @State private var isReadingVersion = false
    @State private var releaseProjects: [ReleaseProjectMetadata] = []
    @State private var workTask: Task<Void, Never>?

    private var sourceBranch: String { request.sourceBranch }
    private var isCreateRelease: Bool { request.mode == .createRelease }

    private var effectiveBaseBranch: String {
        let override = baseBranchOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty { return override }
        let configured = selectedConfiguration.baseBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configured.isEmpty { return configured }
        return model.primaryMainBranchName ?? "master"
    }

    private var resolvedReleaseBranch: String {
        let typed = releaseBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isCreateRelease, !trimmedVersion.isEmpty else { return "" }
        return "release/\(trimmedVersion)"
    }

    private var versionNode: ReleaseWorkflowNode? {
        selectedConfiguration.workflowNodes.first { $0.kind == .modifyVersion }
    }

    private var versionRules: [ReleaseVersionFileRule] {
        versionNode?.versionRules ?? []
    }

    private var branchPrefixesRaw: String { selectedConfiguration.branchPrefixes }

    private var activeSteps: [StepID] {
        if !isCreateRelease {
            return [.merge, .push]
        }
        var steps: [StepID] = [.merge]
        if let versionNode {
            steps.append(.version(versionNode.id))
        }
        steps.append(.push)
        for node in postPushWorkflowNodes {
            switch node.kind {
            case .createPullRequest:
                steps.append(.pullRequest(node.id))
            case .waitVersionTagBuild:
                steps.append(.waitTagBuild(node.id))
            default:
                break
            }
        }
        return steps
    }

    private var postPushWorkflowNodes: [ReleaseWorkflowNode] {
        selectedConfiguration.workflowNodes.filter {
            $0.kind == .createPullRequest || $0.kind == .waitVersionTagBuild
        }
    }

    private var localBranches: [RefInfo] {
        localMatches(for: query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var remoteBranches: [RefInfo] {
        remoteMatches(for: query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func localName(forRemote ref: RefInfo) -> String {
        let parts = ref.shortName.split(separator: "/", maxSplits: 1)
        guard parts.count > 1 else { return ref.shortName }
        return String(parts[1])
    }

    private var releaseBranchExistsLocally: Bool {
        let name = resolvedReleaseBranch
        guard !name.isEmpty else { return false }
        return model.snapshot.refs.contains {
            $0.kind == .branch && $0.shortName == name
        }
    }

    private var targetStatusText: String {
        let name = resolvedReleaseBranch
        guard !name.isEmpty else {
            return L10n.t("请选择或输入目标发布分支。")
        }
        if releaseBranchExistsLocally {
            return L10n.tFormat("将合并到已有本地发布分支 %@。", name)
        }
        if let remoteStartPoint {
            let display = remoteStartPoint
                .replacingOccurrences(of: "refs/remotes/", with: "")
            return L10n.tFormat("本地不存在 %@，将基于远端分支 %@ 创建。", name, display)
        }
        return L10n.tFormat("本地不存在 %@，将从 %@ 创建发布分支。", name, effectiveBaseBranch)
    }

    private var canRun: Bool {
        !running
            && !resolvedReleaseBranch.isEmpty
            && !(isCreateRelease && version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && resolvedReleaseBranch != sourceBranch
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    header
                        .overlay(MergeReviewWindowDragArea())
                    sourceFlowCard
                    branchPickerSection
                    releaseOptionsSection
                    stepsSection
                    if let validationMessage {
                        Text(verbatim: validationMessage)
                            .font(KnotTheme.Fonts.body)
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 14)
            }
            KnotDivider()
            footer
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 16)
        }
        .frame(
            width: ReleaseBranchWindowSizes.content.width,
            height: ReleaseBranchWindowSizes.content.height
        )
        .background(KnotTheme.Colors.sheetSurface)
        .onAppear {
            started = true
            guard !profileLoaded else { return }
            let identity = ReleaseProjectProfileStore.identity(for: model)
            projectIdentity = identity
            profile = ReleaseProjectProfileStore.profile(for: identity)
            releaseProjects = ReleaseProjectProfileStore.allProjects()
            profileLoaded = true
        }
        .onChange(of: query) { _, newValue in
            handleQueryChange(newValue)
        }
        .onDisappear {
            workTask?.cancel()
            workTask = nil
        }
    }

    // MARK: - Search routing

    private func localMatches(for needle: String) -> [RefInfo] {
        model.snapshot.refs
            .filter { $0.kind == .branch && $0.shortName != sourceBranch }
            .filter {
                ReleaseAutomationSettings.matchesBranch(
                    $0.shortName,
                    prefixesRaw: branchPrefixesRaw
                ) && (needle.isEmpty || $0.shortName.localizedCaseInsensitiveContains(needle))
            }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
    }

    private func remoteMatches(for needle: String) -> [RefInfo] {
        model.snapshot.refs
            .filter {
                $0.kind == .remoteBranch
                    && !$0.shortName.hasSuffix("/HEAD")
                    && $0.shortName != sourceBranch
            }
            .filter {
                let localName = localName(forRemote: $0)
                let scoped = ReleaseAutomationSettings.matchesBranch(
                    localName,
                    prefixesRaw: branchPrefixesRaw
                )
                let queryMatched = needle.isEmpty
                    || $0.shortName.localizedCaseInsensitiveContains(needle)
                return scoped && queryMatched
            }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
    }

    private func handleQueryChange(_ raw: String) {
        let needle = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return }
        let local = localMatches(for: needle)
        let remote = remoteMatches(for: needle)
        if branchSource == .local {
            guard local.isEmpty else { return }
            branchSource = .remote
            if remote.isEmpty {
                suggestCreationBranch(for: needle)
            }
            return
        }
        guard remote.isEmpty else { return }
        if !local.isEmpty {
            branchSource = .local
            return
        }
        suggestCreationBranch(for: needle)
    }

    private func suggestCreationBranch(for query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let prefixes = ReleaseAutomationSettings.normalizedPrefixes(branchPrefixesRaw)
        let candidate: String
        if prefixes.contains(where: { trimmed.hasPrefix($0) }) {
            candidate = trimmed
        } else if let first = prefixes.first {
            candidate = first + trimmed
        } else {
            candidate = trimmed
        }
        guard candidate != sourceBranch else { return }
        releaseBranchName = candidate
        remoteStartPoint = nil
    }

    // MARK: - Header & flow

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: isCreateRelease ? "shippingbox" : "arrow.triangle.branch")
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(L10n.t(isCreateRelease ? "一键创建发布" : "合并到发布分支"))
                    .font(KnotTheme.Fonts.largeTitle)
            }
            Text(L10n.t(isCreateRelease
                ? "合并来源分支到发布分支，按发布流程节点修改版本号、推送并创建合并请求。"
                : "选择本地或远端发布分支；不存在时可输入名称并从基线分支创建，随后合并并推送。"))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sourceFlowCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                branchColumn(title: L10n.t("合并来源"), name: sourceBranch)
                Image(systemName: "arrow.right")
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(.secondary)
                branchColumn(
                    title: L10n.t("发布分支"),
                    name: resolvedReleaseBranch.isEmpty
                        ? L10n.t("待选择或输入")
                        : resolvedReleaseBranch
                )
            }
            Text(verbatim: targetStatusText)
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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

    // MARK: - Branch picker

    private var branchPickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.t("目标发布分支"))
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Spacer(minLength: 8)
                KnotSegmentedControl(
                    options: [
                        KnotSegmentedOption(
                            value: BranchSource.local,
                            title: L10n.t("本地分支"),
                            help: L10n.t("本地分支")
                        ),
                        KnotSegmentedOption(
                            value: BranchSource.remote,
                            title: L10n.t("远端分支"),
                            help: L10n.t("远端分支")
                        )
                    ],
                    selection: $branchSource,
                    fontSize: 11,
                    horizontalPadding: 10
                )
            }

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.tertiary)
                TextField("", text: $query, prompt: Text(L10n.t("搜索分支")))
                    .textFieldStyle(.plain)
                    .font(KnotTheme.Fonts.body)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(KnotTheme.Fonts.small)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("清除搜索"))
                }
            }
            .knotFieldSurface()

            branchList

            HStack(spacing: 8) {
                Text(L10n.t("发布分支名"))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 74, alignment: .leading)
                TextField(
                    "",
                    text: Binding(
                        get: { releaseBranchName },
                        set: {
                            releaseBranchName = $0
                            remoteStartPoint = nil
                        }
                    ),
                    prompt: Text(
                        isCreateRelease && !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "release/\(version.trimmingCharacters(in: .whitespacesAndNewlines))"
                            : L10n.t("输入或选择发布分支")
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .knotFieldSurface()
            }
        }
        .padding(11)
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

    @ViewBuilder
    private var branchList: some View {
        let items = branchSource == .local ? localBranches : remoteBranches
        if items.isEmpty {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            Text(verbatim: !needle.isEmpty && !resolvedReleaseBranch.isEmpty
                ? L10n.tFormat(
                    "未找到匹配分支，将从 %@ 创建 %@ 并合并。",
                    effectiveBaseBranch,
                    resolvedReleaseBranch
                )
                : L10n.t(branchSource == .local
                    ? "没有匹配的本地发布分支，可直接输入新分支名从基线分支创建。"
                    : "没有匹配的远端发布分支，可切换本地分支或直接输入新分支名。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(
                    !needle.isEmpty && !resolvedReleaseBranch.isEmpty
                        ? KnotTheme.Colors.nimbleModified
                        : KnotTheme.Colors.nimbleTextTertiary
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 3) {
                    ForEach(items) { ref in
                        branchRow(ref)
                    }
                }
            }
            .frame(maxHeight: 150)
        }
    }

    private func branchRow(_ ref: RefInfo) -> some View {
        let localName = ref.kind == .remoteBranch ? localName(forRemote: ref) : ref.shortName
        let isSelected: Bool = {
            if ref.kind == .remoteBranch {
                return remoteStartPoint == ref.fullName && releaseBranchName == localName
            }
            return releaseBranchName == ref.shortName && remoteStartPoint == nil
        }()
        return Button {
            releaseBranchName = localName
            remoteStartPoint = ref.kind == .remoteBranch ? ref.fullName : nil
        } label: {
            HStack(spacing: 7) {
                Image(systemName: ref.kind == .remoteBranch ? "cloud" : "arrow.triangle.branch")
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(
                        isSelected ? KnotTheme.Colors.nimbleModified : .secondary
                    )
                    .frame(width: 14)
                Text(verbatim: ref.kind == .remoteBranch ? ref.shortName : ref.shortName)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if ref.kind == .branch, ref.isHead {
                    badge(L10n.t("当前"), color: KnotTheme.Colors.nimblePositive)
                }
                Spacer(minLength: 4)
                if ref.kind == .remoteBranch, localName != ref.shortName {
                    Text(verbatim: localName)
                        .font(KnotTheme.Fonts.captionMono)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(
                        isSelected
                            ? KnotTheme.Colors.nimbleSelection
                            : KnotTheme.Colors.nimbleControlFill.opacity(0.35)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(color.opacity(0.12), in: Capsule())
            .lineLimit(1)
    }

    // MARK: - Release options

    @ViewBuilder
    private var releaseOptionsSection: some View {
        if isCreateRelease {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(L10n.t("发布版本号"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 74, alignment: .leading)
                    TextField(
                        "",
                        text: $version,
                        prompt: Text("例如 1.2.3 或 0.8.0-beta")
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .knotFieldSurface()
                    if !versionRules.isEmpty {
                        Button {
                            Task { await readVersionFromConfiguredFile() }
                        } label: {
                            if isReadingVersion {
                                ProgressView().controlSize(.mini)
                            } else {
                                HStack(spacing: 4) {
                                    Image(systemName: "doc.text.magnifyingglass")
                                    Text(L10n.t("读取版本"))
                                }
                                .font(KnotTheme.Fonts.captionMedium)
                                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                            }
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                        .disabled(isReadingVersion)
                        .help(L10n.t("从已配置的版本文件读取当前版本号"))
                    }
                }
                if !versionRules.isEmpty {
                    Text(L10n.t("可从基线分支的版本文件读取当前版本号后修改为新发布版本；读取不会自动提交或更新文件。"))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 82)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Text(L10n.t("基线分支"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 74, alignment: .leading)
                    TextField(
                        "",
                        text: $baseBranchOverride,
                        prompt: Text(effectiveBaseBranch)
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .knotFieldSurface()
                }
                Text(L10n.tFormat(
                    "发布流程节点 %d 个；可在 设置 → 发布 中配置版本号与合并请求节点。",
                    selectedConfiguration.workflowNodes.count
                ))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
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
    }

    // MARK: - Steps

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "list.number")
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(.secondary)
                Text(L10n.t("执行步骤"))
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
            }
            VStack(spacing: 6) {
                ForEach(Array(activeSteps.enumerated()), id: \.element.id) { index, step in
                    stepRow(number: index + 1, step: step, state: stepStates[step] ?? .pending)
                }
            }
        }
    }

    private func stepRow(number: Int, step: StepID, state: StepState) -> some View {
        HStack(alignment: .top, spacing: 9) {
            stepIndicator(number: number, state: state)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: stepSystemImage(step))
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(.secondary)
                    Text(verbatim: stepTitle(step))
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                }
                Text(verbatim: stepDescription(step: step, state: state))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(stepDescriptionColor(state))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if case .failed(let message) = state {
                    IssueReportButton(
                        operation: L10n.t("发布分支流程"),
                        errorText: message,
                        repositoryPath: model.repositoryURL.path,
                        branchName: model.branch.displayName,
                        extraInfo: [
                            "来源分支": sourceBranch,
                            "发布分支": resolvedReleaseBranch,
                            "步骤": stepTitle(step),
                            "版本号": version,
                        ]
                    )
                }
            }
            Spacer(minLength: 0)
            if case .pullRequest(let nodeID) = step,
               let url = pullRequestURLs[nodeID],
               !running {
                Button(L10n.t("打开合并请求")) {
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .padding(.top, 1)
            } else if case .waitTagBuild(let nodeID) = step,
                      let url = droneBuildURLs[nodeID],
                      !running {
                Button(L10n.t("打开 Drone 构建")) {
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .padding(.top, 1)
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

    private func stepIndicator(number: Int, state: StepState) -> some View {
        Group {
            switch state {
            case .running:
                ProgressView().controlSize(.small)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(KnotTheme.Colors.nimblePositive)
            case .skipped:
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
            case .pending:
                Text(verbatim: "\(number)")
                    .font(KnotTheme.Fonts.smallSemibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 19, height: 19)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Circle())
            }
        }
        .frame(width: 19, height: 19)
    }

    private func stepTitle(_ step: StepID) -> String {
        switch step {
        case .merge: return L10n.t("合并到发布分支")
        case .version: return L10n.t("修改版本号并保存")
        case .push: return L10n.t("推送发布分支")
        case .waitTagBuild: return L10n.t("等待版本标签构建完成")
        case .pullRequest: return L10n.t("创建合并请求")
        }
    }

    private func stepSystemImage(_ step: StepID) -> String {
        switch step {
        case .merge: return "arrow.triangle.merge"
        case .version: return "number"
        case .push: return "arrow.up.to.line"
        case .waitTagBuild: return "tag"
        case .pullRequest: return "arrow.triangle.pull"
        }
    }

    private func workflowNode(id: UUID) -> ReleaseWorkflowNode? {
        selectedConfiguration.workflowNodes.first { $0.id == id }
    }

    private func resolvedBranchTemplate(
        _ template: String,
        releaseBranch: String,
        baseBranch: String,
        releaseVersion: String
    ) -> String {
        ReleaseAutomationSettings.applyTemplate(
            template,
            version: releaseVersion,
            branch: releaseBranch,
            base: baseBranch,
            source: sourceBranch
        )
    }

    private func projectDisplayName(for node: ReleaseWorkflowNode) -> String {
        let key = node.targetProjectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty || key == projectIdentity?.key {
            return projectIdentity?.displayName ?? L10n.t("当前项目")
        }
        return releaseProjects.first { $0.key == key }?.optionTitle ?? L10n.t("未知项目")
    }

    private func stepDescription(step: StepID, state: StepState) -> String {
        switch state {
        case .running:
            switch step {
            case .merge: return L10n.t("正在合并来源分支并准备发布分支…")
            case .version: return L10n.t("正在更新版本号文件…")
            case .push: return L10n.t("正在推送发布分支…")
            case .waitTagBuild(let nodeID):
                if let message = waitTagBuildMessages[nodeID], !message.isEmpty {
                    return message
                }
                guard let node = workflowNode(id: nodeID) else { return "" }
                let tag = resolvedTagName(for: node)
                return L10n.tFormat("正在等待 Drone 标签 %@ 的构建完成…", tag)
            case .pullRequest(let nodeID):
                let node = workflowNode(id: nodeID)
                let project = node.map { projectDisplayName(for: $0) } ?? L10n.t("当前项目")
                return L10n.tFormat("正在为 %@ 创建合并请求…", project)
            }
        case .succeeded(let detail), .skipped(let detail):
            return detail
        case .failed(let message):
            return message
        case .pending:
            switch step {
            case .merge:
                let target = resolvedReleaseBranch.isEmpty
                    ? L10n.t("发布分支")
                    : resolvedReleaseBranch
                return L10n.tFormat("将 %@ 合并到 %@", sourceBranch, target)
            case .version(let nodeID):
                guard let node = workflowNode(id: nodeID) else { return "" }
                if node.versionRules.isEmpty {
                    return L10n.t("当前版本号节点未配置文件规则，将跳过版本修改。")
                }
                return L10n.tFormat(
                    "将按 %d 条规则替换版本号为 %@。",
                    node.versionRules.count,
                    version.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            case .push:
                return L10n.tFormat(
                    "将推送 %@ 到远端。",
                    resolvedReleaseBranch.isEmpty ? L10n.t("发布分支") : resolvedReleaseBranch
                )
            case .waitTagBuild(let nodeID):
                guard let node = workflowNode(id: nodeID) else { return "" }
                let tag = resolvedTagName(for: node)
                let configName = profile.droneConfiguration(id: node.integrationID)?.displayName
                    ?? L10n.t("未选择 Drone 配置")
                return L10n.tFormat(
                    "将使用 Drone 配置“%@”等待标签 %@ 的构建成功。",
                    configName,
                    tag
                )
            case .pullRequest(let nodeID):
                guard let node = workflowNode(id: nodeID) else { return "" }
                let releaseBranch = resolvedReleaseBranch
                let head = resolvedBranchTemplate(
                    node.sourceBranch,
                    releaseBranch: releaseBranch,
                    baseBranch: effectiveBaseBranch,
                    releaseVersion: version.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                let target = resolvedBranchTemplate(
                    node.targetBranch,
                    releaseBranch: releaseBranch,
                    baseBranch: effectiveBaseBranch,
                    releaseVersion: version.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                return L10n.tFormat(
                    "将在项目 %@ 创建 %@ → %@ 的合并请求。",
                    projectDisplayName(for: node),
                    head.isEmpty ? node.sourceBranch : head,
                    target.isEmpty ? node.targetBranch : target
                )
            }
        }
    }

    private func stepDescriptionColor(_ state: StepState) -> Color {
        switch state {
        case .failed: return KnotTheme.Colors.nimbleNegative
        case .succeeded: return KnotTheme.Colors.nimbleTextSecondary
        case .skipped: return KnotTheme.Colors.nimbleTextTertiary
        case .pending, .running: return .secondary
        }
    }

    // MARK: - Footer

    private var isFinishedSuccessfully: Bool {
        guard !activeSteps.isEmpty else { return false }
        return activeSteps.allSatisfy { (stepStates[$0] ?? .pending).isTerminalSuccess }
    }

    private var hasFailedStep: Bool {
        activeSteps.contains { (stepStates[$0] ?? .pending).isFailure }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if running {
                ProgressView().controlSize(.small)
            }
            Spacer(minLength: 0)
            Button(L10n.t("取消")) {
                closeSheet()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
            .disabled(running)
            if !running && hasFailedStep {
                Button(L10n.t("重试")) {
                    startReleaseFlow()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
            } else if started && isFinishedSuccessfully {
                Button(L10n.t("完成")) {
                    closeSheet()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
            } else {
                Button(L10n.t(isCreateRelease ? "开始创建发布" : "合并并推送")) {
                    startReleaseFlow()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!canRun)
            }
        }
    }

    // MARK: - Actions

    private func closeSheet() {
        workTask?.cancel()
        workTask = nil
        model.dismissReleaseBranchRequest()
    }

    private func targetProjectResolution(
        for node: ReleaseWorkflowNode,
        projects: [ReleaseProjectMetadata],
        currentIdentity: ReleaseProjectIdentity?
    ) throws -> (name: String, remoteURL: String) {
        let key = node.targetProjectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty || key == currentIdentity?.key {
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
            return (currentIdentity?.displayName ?? L10n.t("当前项目"), url)
        }
        guard let project = projects.first(where: { $0.key == key }) else {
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

    private func baseCommitOIDForVersionRead() -> String? {
        let base = effectiveBaseBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return nil }
        for name in [base, "origin/\(base)"] {
            if let ref = model.snapshot.refs.first(where: {
                ($0.kind == .branch || $0.kind == .remoteBranch) && $0.shortName == name
            }) {
                return ref.oid
            }
        }
        return nil
    }

    private func readVersionFromConfiguredFile() async {
        guard let rule = versionRules.first(where: {
            !$0.filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            validationMessage = L10n.t("请先在版本号节点中配置至少一个版本文件规则。")
            return
        }
        isReadingVersion = true
        defer { isReadingVersion = false }
        let rawPath = rule.filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let content: String
            let expanded = (rawPath as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: expanded)),
                      let text = String(data: data, encoding: .utf8) else {
                    throw NSError(
                        domain: "Knot",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: L10n.tFormat("无法读取版本文件：%@", rawPath)]
                    )
                }
                content = text
            } else {
                guard let oid = baseCommitOIDForVersionRead() else {
                    validationMessage = L10n.tFormat(
                        "找不到基线分支 %@，无法读取版本文件。",
                        effectiveBaseBranch
                    )
                    return
                }
                guard let text = try await model.session.repository.textFile(
                    path: rawPath,
                    source: .commit(oid)
                ) else {
                    validationMessage = L10n.tFormat(
                        "在 %@ 中找不到版本文件：%@",
                        effectiveBaseBranch,
                        rawPath
                    )
                    return
                }
                content = text
            }
            let current = try rule.readingVersion(from: content)
            version = current
            validationMessage = nil
        } catch {
            validationMessage = model.describe(error)
        }
    }

    private func resolvedTagName(for node: ReleaseWorkflowNode) -> String {
        let template = node.tagTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTemplate = template.isEmpty ? "{version}" : template
        return ReleaseAutomationSettings.applyTemplate(
            effectiveTemplate,
            version: version.trimmingCharacters(in: .whitespacesAndNewlines),
            branch: resolvedReleaseBranch,
            base: effectiveBaseBranch,
            source: sourceBranch
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func waitTagBuildValidationError(for node: ReleaseWorkflowNode) -> String? {
        let tag = resolvedTagName(for: node)
        guard !tag.isEmpty else {
            return L10n.t("等待标签构建节点生成的标签名为空，请检查标签模板。")
        }
        guard let config = profile.droneConfiguration(id: node.integrationID) else {
            return L10n.t("等待标签构建节点未选择 Drone 配置，请在 设置 → 发布 中配置。")
        }
        guard DroneAutomationService.normalizedServerURL(config.serverURL) != nil else {
            return DroneAutomationError.invalidServerURL.errorDescription
        }
        guard DroneAutomationService.parseRepository(config.repository) != nil else {
            return DroneAutomationError.invalidRepository.errorDescription
        }
        return nil
    }

    private func startReleaseFlow() {
        guard !running else { return }
        validationMessage = nil
        let branch = resolvedReleaseBranch
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try BranchName.validate(branch)
        } catch {
            validationMessage = model.describe(error)
            return
        }
        guard branch != sourceBranch else {
            validationMessage = L10n.t("来源分支与发布分支不能相同。")
            return
        }
        if isCreateRelease && trimmedVersion.isEmpty {
            validationMessage = L10n.t("请输入发布版本号。")
            return
        }
        if isCreateRelease {
            for node in selectedConfiguration.workflowNodes where node.kind == .waitVersionTagBuild {
                if let error = waitTagBuildValidationError(for: node) {
                    validationMessage = error
                    return
                }
            }
        }
        let rules = versionNode?.versionRules ?? []
        let steps = activeSteps
        stepStates.removeAll()
        for step in steps {
            stepStates[step] = .pending
        }
        pullRequestURLs.removeAll()
        droneBuildURLs.removeAll()
        waitTagBuildMessages.removeAll()
        running = true
        let base = effectiveBaseBranch
        let startPoint = remoteStartPoint
        let commitTemplate = selectedConfiguration.commitMessageTemplate
        let titleTemplate = selectedConfiguration.pullRequestTitleTemplate
        let shouldUpdateVersion = isCreateRelease && versionNode != nil
        let postPushNodes = isCreateRelease ? postPushWorkflowNodes : []
        let projectsSnapshot = ReleaseProjectProfileStore.allProjects()
        let currentIdentity = projectIdentity
        workTask = Task { @MainActor in
            defer {
                running = false
                workTask = nil
            }
            // 第 1 步：合并（一键创建发布时同时按版本号节点规则修改版本并提交）。
            stepStates[.merge] = .running
            let commitMessage = ReleaseAutomationSettings.applyTemplate(
                commitTemplate,
                version: trimmedVersion,
                branch: branch,
                base: base,
                source: sourceBranch
            )
            let prepared: ReleaseBranchOperationResult
            do {
                prepared = try await model.prepareReleaseBranch(
                    source: sourceBranch,
                    releaseBranch: branch,
                    baseBranch: base,
                    startPoint: startPoint,
                    version: shouldUpdateVersion ? trimmedVersion : nil,
                    versionRules: shouldUpdateVersion ? rules : [],
                    commitMessage: commitMessage.isEmpty ? nil : commitMessage
                )
            } catch {
                guard !Task.isCancelled else { return }
                stepStates[.merge] = .failed(model.describe(error))
                return
            }
            guard !Task.isCancelled else { return }
            let createdFrom = startPoint?
                .replacingOccurrences(of: "refs/remotes/", with: "") ?? base
            let mergeDetail: String = prepared.createdBranch
                ? L10n.tFormat("已从 %@ 创建 %@ 并合并 %@。", createdFrom, branch, sourceBranch)
                : L10n.tFormat("已将 %@ 合并到 %@。", sourceBranch, branch)
            stepStates[.merge] = .succeeded(mergeDetail)

            // 版本号节点：修改已在准备发布分支时原子提交。
            if isCreateRelease, let versionNode {
                let versionStep = StepID.version(versionNode.id)
                if versionNode.versionRules.isEmpty {
                    stepStates[versionStep] = .skipped(
                        L10n.t("未配置版本号文件规则，已跳过版本修改。")
                    )
                } else if prepared.updatedFiles.isEmpty {
                    stepStates[versionStep] = .succeeded(
                        L10n.t("版本号无需变化，未产生新提交。")
                    )
                } else {
                    stepStates[versionStep] = .succeeded(
                        L10n.tFormat(
                            "已更新 %d 个版本号文件：%@",
                            prepared.updatedFiles.count,
                            prepared.updatedFiles
                                .map { ReleaseVersionFileRule.compactPath($0) }
                                .joined(separator: "、")
                        )
                    )
                }
            }

            // 推送发布分支。
            stepStates[.push] = .running
            do {
                _ = try await model.pushReleaseBranch(branch)
            } catch {
                guard !Task.isCancelled else { return }
                stepStates[.push] = .failed(model.describe(error))
                return
            }
            guard !Task.isCancelled else { return }
            stepStates[.push] = .succeeded(L10n.tFormat("已推送 %@。", branch))

            // 按节点顺序执行合并请求与等待标签构建节点。
            for node in postPushNodes {
                switch node.kind {
                case .createPullRequest:
                    let step = StepID.pullRequest(node.id)
                    stepStates[step] = .running
                    do {
                        let target = try targetProjectResolution(
                            for: node,
                            projects: projectsSnapshot,
                            currentIdentity: currentIdentity
                        )
                        let head = resolvedBranchTemplate(
                            node.sourceBranch,
                            releaseBranch: branch,
                            baseBranch: base,
                            releaseVersion: trimmedVersion
                        )
                        let targetBranch = resolvedBranchTemplate(
                            node.targetBranch,
                            releaseBranch: branch,
                            baseBranch: base,
                            releaseVersion: trimmedVersion
                        )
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
                            titleTemplate,
                            version: trimmedVersion,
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
                        guard !Task.isCancelled else { return }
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
                        guard !Task.isCancelled else { return }
                        stepStates[step] = .failed(model.describe(error))
                        return
                    }

                case .waitVersionTagBuild:
                    let step = StepID.waitTagBuild(node.id)
                    stepStates[step] = .running
                    do {
                        guard let config = profile.droneConfiguration(id: node.integrationID) else {
                            throw GitError.invalidOutput(
                                command: "drone",
                                detail: L10n.t("等待标签构建节点未选择 Drone 配置，请在 设置 → 发布 中配置。")
                            )
                        }
                        let tag = resolvedTagName(for: node)
                        let configID = config.id
                        let token = await Task.detached(priority: .utility) {
                            DroneCredentialStore.token(for: configID)
                        }.value
                        guard let token, !token.isEmpty else {
                            throw DroneAutomationError.missingTokenForConfiguration(config.displayName)
                        }
                        waitTagBuildMessages[node.id] = L10n.tFormat(
                            "正在等待 Drone 配置“%@”为标签 %@ 创建构建…",
                            config.displayName,
                            tag
                        )
                        stepStates[step] = .running
                        let build = try await DroneAutomationService.waitForSuccessfulTagBuild(
                            serverURL: config.serverURL,
                            repository: config.repository,
                            tag: tag,
                            token: token,
                            onProgress: { message in
                                Task { @MainActor in
                                    if case .running = stepStates[step] ?? .pending {
                                        waitTagBuildMessages[node.id] = message
                                    }
                                }
                            }
                        )
                        guard !Task.isCancelled else { return }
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
                        guard !Task.isCancelled else { return }
                        stepStates[step] = .failed(model.describe(error))
                        return
                    }

                default:
                    break
                }
            }
        }
    }
}
