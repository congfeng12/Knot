import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// 设置 → 发布：按 Git 地址为每个项目独立配置发布分支前缀、基线分支、
/// 版本号文件规则与一键创建发布步骤，并持久化已配置项目列表。
struct ReleaseSettingsPane: View {
    @EnvironmentObject private var appModel: AppModel

    @State private var projects: [ReleaseProjectMetadata] = []
    @State private var selectedProjectKey = ""
    @State private var profile = ReleaseProjectProfile()
    @State private var loadedProfile = ReleaseProjectProfile()
    @State private var isLoadingProjects = true
    @State private var selectionRequest: VersionRuleSelectionRequest?
    @State private var ruleError: String?

    private var selectedProject: ReleaseProjectMetadata? {
        projects.first { $0.key == selectedProjectKey }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            projectSection

            if selectedProject != nil {
                branchRulesSection
                versionRulesSection
                stepsSection
            } else {
                Text(L10n.t(isLoadingProjects ? "正在读取项目列表…" : "没有可配置的仓库项目，请先打开一个 Git 仓库。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .task {
            await refreshProjects()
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
        .sheet(item: $selectionRequest) { request in
            VersionRuleSelectionSheet(
                filePath: request.filePath,
                fileURL: request.fileURL,
                initialPattern: request.initialPattern
            ) { pattern in
                applyGeneratedPattern(pattern, to: request.ruleID)
            }
            .id(request.id)
        }
    }

    // MARK: - Project selection

    private var projectSection: some View {
        section("发布项目") {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("选择项目"))
                            .font(KnotTheme.Fonts.calloutLargeSemibold)
                        Text(L10n.t("按 Git 地址区分项目；每个项目独立保存发布规则，后续无需重复配置。"))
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
            .background(
                KnotTheme.Colors.nimbleCardBackground,
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
            )
        }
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
                text: $profile.branchPrefixes
            )
            Text(verbatim: L10n.t("多个前缀用逗号分隔，例如 release/, hotfix/；留空表示展示全部分支。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)
            SettingsFieldRow(
                title: "基线分支",
                placeholder: L10n.t("自动（main / master）"),
                text: $profile.baseBranch
            )
            Text(verbatim: L10n.t("留空时使用当前仓库的主分支（main / master）。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
        }
    }

    private var versionRulesSection: some View {
        section("版本号文件规则") {
            SettingsInfoCard(
                title: "一键创建发布时修改版本号",
                description: "按顺序替换指定文件中的版本号并提交到发布分支。JSON/Plist 支持字段名；正则模式需包含一个捕获组匹配当前版本号。"
            )
            if profile.versionRules.isEmpty {
                Text(L10n.t("当前项目尚未配置版本号文件规则；一键创建发布将跳过版本修改。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach($profile.versionRules) { $rule in
                        versionRuleRow(rule: $rule)
                    }
                }
            }
            if let ruleError {
                Text(verbatim: ruleError)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .padding(.horizontal, 14)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button(L10n.t("添加版本文件规则")) {
                    ruleError = nil
                    profile.versionRules.append(
                        ReleaseVersionFileRule(
                            filePath: "",
                            kind: .json,
                            fieldOrPattern: "version"
                        )
                    )
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
        }
    }

    private var stepsSection: some View {
        section("一键创建发布步骤") {
            SettingsCard(
                "更新版本号文件",
                description: "合并来源分支后按当前项目规则修改版本号并提交；规则为空时自动跳过。",
                isOn: $profile.updateVersionEnabled
            )
            SettingsCard(
                "推送发布分支",
                description: "准备完成后推送发布分支到远端；关闭后不会创建合并请求。",
                isOn: $profile.pushEnabled
            )
            SettingsCard(
                "创建合并主分支的请求",
                description: "推送后通过 GitHub API 创建或复用 release → 主分支的 Pull Request，需要先在 GitHub 设置中保存令牌。",
                isOn: $profile.createPullRequestEnabled
            )
            SettingsFieldRow(
                title: "提交说明",
                placeholder: ReleaseAutomationSettings.defaultCommitMessage,
                text: $profile.commitMessageTemplate
            )
            Text(verbatim: L10n.t("支持占位符：{version}、{branch}、{base}、{source}。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
            SettingsFieldRow(
                title: "合并请求标题",
                placeholder: ReleaseAutomationSettings.defaultPullRequestTitle,
                text: $profile.pullRequestTitleTemplate
            )
        }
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

    private func beginSelection(for rule: ReleaseVersionFileRule) {
        guard let root = repositoryRootURL else {
            ruleError = L10n.t("当前项目路径不存在，请先打开该项目后再选择版本文件。")
            return
        }
        guard let index = profile.versionRules.firstIndex(where: { $0.id == rule.id }) else {
            return
        }
        var filePath = profile.versionRules[index].filePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if filePath.isEmpty {
            guard let chosen = chooseVersionFile(from: root) else { return }
            filePath = chosen
            profile.versionRules[index].filePath = chosen
        }
        let fileURL = root.appendingPathComponent(filePath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            ruleError = L10n.tFormat("找不到版本文件：%@", filePath)
            return
        }
        ruleError = nil
        let updated = profile.versionRules[index]
        selectionRequest = VersionRuleSelectionRequest(
            ruleID: updated.id,
            filePath: filePath,
            fileURL: fileURL,
            initialPattern: updated.kind == .regex ? updated.fieldOrPattern : ""
        )
    }

    private func chooseVersionFile(from root: URL) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = root
        panel.message = L10n.t("选择要框选版本号的文件")
        panel.prompt = L10n.t("选择")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let filePath = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard filePath.hasPrefix(rootPath + "/") else {
            ruleError = L10n.t("请选择当前仓库目录内的文件。")
            return nil
        }
        return String(filePath.dropFirst(rootPath.count + 1))
    }

    private func applyGeneratedPattern(_ pattern: String, to ruleID: UUID) {
        guard let index = profile.versionRules.firstIndex(where: { $0.id == ruleID }) else {
            return
        }
        profile.versionRules[index].kind = .regex
        profile.versionRules[index].fieldOrPattern = pattern
        ruleError = nil
    }

    private func versionRuleRow(
        rule: Binding<ReleaseVersionFileRule>
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                TextField(
                    "",
                    text: rule.filePath,
                    prompt: Text(L10n.t("文件路径，例如 package.json 或 Resources/Info.plist"))
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .knotFieldSurface()

                Button {
                    beginSelection(for: rule.wrappedValue)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "text.cursor")
                        Text(L10n.t("框选"))
                    }
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(
                        KnotTheme.Colors.nimbleModified.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("打开文件并框选版本号生成正则"))

                Picker("", selection: rule.kind) {
                    ForEach(ReleaseVersionFileRule.Kind.allCases, id: \.self) { kind in
                        Text(verbatim: kindTitle(kind)).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 92)

                Button {
                    let id = rule.wrappedValue.id
                    profile.versionRules.removeAll { $0.id == id }
                } label: {
                    Image(systemName: "trash")
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(L10n.t("删除版本文件规则"))
            }
            TextField(
                "",
                text: rule.fieldOrPattern,
                prompt: Text(kindPlaceholder(rule.wrappedValue.kind))
            )
            .textFieldStyle(.plain)
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .knotFieldSurface()
        }
        .padding(11)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.7),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }
}

private struct VersionRuleSelectionRequest: Identifiable {
    let id = UUID()
    let ruleID: UUID
    let filePath: String
    let fileURL: URL
    let initialPattern: String
}
