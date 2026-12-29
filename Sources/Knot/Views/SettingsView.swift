import AppKit
import DesignSystem
import GitKit
import PlatformKit
import RepoKit
import SwiftUI

/// Nimble-style preferences window: 144 pt navigation sidebar plus card-based
/// panes in an 820×640 window. Every pane is present so the window never falls
/// back to a "not wired up" placeholder.
struct SettingsView: View {
    let onClose: (() -> Void)?

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var shortcutStore: ShortcutStore
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var pane: SettingsPane = SettingsPane.previewInitial
    @State private var gitPlatformTab: GitPlatformTab = GitPlatformTab.previewInitial
    @State private var diagnosticsMessage = L10n.t("No issues found")
    @State private var logConfigurationError: String?
    @StateObject private var shortcutRecorder = ShortcutRecorder()
    @StateObject private var menuBarQuickCommitStore = MenuBarQuickCommitStore.shared
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @AppStorage("settings.appearanceMode") private var appearanceMode = AppearanceMode.system.rawValue
    @AppStorage("settings.commitDetailPosition") private var commitDetailPosition = CommitDetailPosition.bottom.rawValue

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    private var appearance: AppearanceMode {
        AppearanceMode(rawValue: appearanceMode) ?? .system
    }

    private var effectiveColorScheme: ColorScheme {
        appearance.colorScheme ?? systemColorScheme
    }

    var body: some View {
        HStack(spacing: 0) {
            settingsSidebar
                .frame(width: 152)
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(width: 1)
            VStack(spacing: 0) {
                paneHeader
                ScrollView {
                    paneContent
                        .padding(.horizontal, 22)
                        .padding(.top, 2)
                        .padding(.bottom, 22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
                .background(KnotTheme.Colors.nimbleBackground)
            }
        }
        .background(KnotTheme.Colors.nimbleBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.locale, appLocale)
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.colorScheme, effectiveColorScheme)
        .navigationTitle("")
        .background(SettingsWindowConfigurator(appearance: appearance))
        .onChange(of: historyPageSize) { _, newValue in
            Task { await appModel.applyHistoryPageSize(newValue) }
        }
        .onChange(of: projectColumnSortOrderRaw) { _, _ in
            appModel.refreshAllProjectLastFileChangeDates()
        }
        .onChange(of: sideBySideDefault) { _, _ in
            Task { await appModel.applyDiffPreferencesToAllTabs() }
        }
        .onChange(of: showWholeFileDefault) { _, _ in
            Task { await appModel.applyDiffPreferencesToAllTabs() }
        }
        .onAppear {
            applyLoggingSettings()
        }
        .onChange(of: localLoggingEnabled) { _, _ in
            applyLoggingSettings()
        }
        .onChange(of: localLogPath) { _, _ in
            applyLoggingSettings()
        }
        .onChange(of: localLogRetentionDays) { _, _ in
            applyLoggingSettings()
        }
        .onChange(of: pane) { _, newValue in
            if newValue != .shortcuts {
                shortcutRecorder.stop()
            }
        }
        .onDisappear {
            shortcutRecorder.stop()
        }
    }

    /// Mirrors the repository window: a slim header row with the pane title,
    /// content scrolling underneath, no stock settings toolbar.
    private var paneHeader: some View {
        HStack(spacing: 10) {
            Text(pane.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .frame(height: 54)
        .background(KnotTheme.Colors.nimbleBackground)
    }

    // MARK: - Sidebar

    private var settingsSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let onClose {
                    SettingsSidebarBackButton(
                        title: L10n.t("返回工作区"),
                        help: L10n.t("关闭设置并返回主界面"),
                        action: onClose
                    )
                }
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsPane.visibleCases) { item in
                        SettingsSidebarRow(
                            item: item,
                            isSelected: pane == item
                        ) {
                            KnotMotion.withMotion(KnotMotion.quick) { pane = item }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 40)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
        .background(KnotTheme.Colors.nimbleSidebar)
    }

    // MARK: - Panes

    @ViewBuilder
    private var paneContent: some View {
        switch pane {
        case .appearance: appearancePane
        case .behaviour: behaviourPane
        case .shortcuts: shortcutsPane
        case .author: authorPane
        case .gitPlatforms: gitPlatformsPane
        case .release: ReleaseSettingsPane()
        case .review: ReviewSettingsPane()
        case .ai: AISettingsPane()
        case .diagnostics: diagnosticsPane
        case .about: aboutPane
        }
    }

    private var appearancePane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Theme") {
                SettingsAppearanceRow(mode: $appearanceMode)
            }

            settingsSection("Language") {
                SettingsLanguageRow(language: $appLanguage)
            }

            settingsSection("Window") {
                SettingsCard(
                    "Hide commit box",
                    description: "Commit straight from the quick action menu or hide the composer for a cleaner window.",
                    isOn: $hideCommitBox
                )
                SettingsCard(
                    "Tooltips",
                    description: "Show a hint when you hover over a button or a truncated label.",
                    isOn: $tooltips
                )
                SettingsTooltipDelayRow(
                    value: $toolbarHintDelayMS,
                    enabled: tooltips
                )
                SettingsCard(
                    "Show tab bar",
                    description: "Show the project tabs to the left of the branch and tag list.",
                    isOn: $showTabBar
                )
                SettingsCard(
                    "Group worktrees by repository",
                    description: "Automatically merge a repository and its linked worktrees into one collapsible project-column group.",
                    isOn: $groupWorktreesByRepository
                )
                SettingsPickerRow(
                    title: "Project column order",
                    value: $projectColumnSortOrderRaw,
                    options: ProjectColumnSortOrder.allCases.map(\.rawValue),
                    labels: [
                        ProjectColumnSortOrder.openOrder.rawValue: L10n.t("打开顺序"),
                        ProjectColumnSortOrder.recentFileChange.rawValue: L10n.t("最近文件变动")
                    ]
                )
                SettingsCard(
                    "Show Quick Commit in menu bar",
                    description: "Keep a menu bar icon for staging and committing the active project without switching windows.",
                    isOn: Binding(
                        get: { menuBarQuickCommitStore.isInserted },
                        set: { menuBarQuickCommitStore.setInserted($0) }
                    )
                )
                SettingsCommitDetailRow(position: $commitDetailPosition)
            }

            settingsSection("Diff and History") {
                SettingsCard(
                    "Syntax highlighting",
                    description: "Colour the code in diffs by language.",
                    isOn: $syntaxHighlighting
                )
                SettingsCard(
                    "Show whole file in diffs",
                    description: "Show the file's entire contents around each change.",
                    isOn: $showWholeFileDefault
                )
                SettingsCard(
                    "Side by side diffs",
                    description: "Show the old file on the left and the new file on the right.",
                    isOn: $sideBySideDefault
                )
                SettingsPickerRow(
                    title: "Markdown preview width",
                    value: $markdownPreviewWidthRaw,
                    options: MarkdownPreviewWidth.allCases.map(\.rawValue),
                    labels: Dictionary(
                        uniqueKeysWithValues: MarkdownPreviewWidth.allCases.map {
                            ($0.rawValue, $0.title)
                        }
                    )
                )
                SettingsHistoryPageSizeRow(
                    value: $historyPageSize,
                    options: HistoryPagination.pageSizeOptions
                )
            }
        }
    }

    private var behaviourPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Startup") {
                SettingsPickerRow(
                    title: "On launch",
                    value: $startupBehavior,
                    options: StartupBehavior.allCases.map(\.rawValue),
                    labels: Dictionary(
                        uniqueKeysWithValues: StartupBehavior.allCases.map {
                            ($0.rawValue, $0.title)
                        }
                    )
                )
            }

            settingsSection("General") {
                SettingsCard(
                    "Refresh automatically",
                    description: "Watch the repository, refresh status and History on file changes, and fetch remote refs every minute.",
                    isOn: $autoRefresh
                )
                SettingsCard(
                    "Confirm before discarding",
                    description: "Ask before throwing away working tree changes.",
                    isOn: $confirmDiscard
                )
                SettingsCard(
                    "Fetch when opening a repository",
                    description: "Refresh remote refs in the background after a repository opens.",
                    isOn: $fetchOnOpen
                )
                SettingsPickerRow(
                    title: "拉取方式",
                    value: $pullStrategy,
                    options: PullStrategy.allCases.map(\.rawValue),
                    labels: Dictionary(
                        uniqueKeysWithValues: PullStrategy.allCases.map {
                            ($0.rawValue, pullStrategyTitle($0))
                        }
                    )
                )
            }

        }
    }

    private var shortcutsPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("点击右侧快捷键按钮后按下新的组合键；按 Esc 取消，按 Delete 清除。默认不设置快捷键。"))
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = shortcutRecorder.message {
                    Text(verbatim: message)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                }
            }
            .padding(.horizontal, 2)

            settingsSection("Global") {
                ForEach(ShortcutAction.globalActions) { action in
                    shortcutRow(for: action)
                }
            }
            settingsSection("Repository") {
                ForEach(ShortcutAction.repositoryActions) { action in
                    shortcutRow(for: action)
                }
            }
            VStack(spacing: 8) {
                SettingsActionRow(title: "重置快捷键", systemImage: "command") {
                    shortcutStore.reset()
                    shortcutRecorder.stop()
                }
                SettingsActionRow(title: "Reset settings", systemImage: "arrow.counterclockwise") {
                    Task { await resetAllSettings() }
                }
                SettingsActionRow(title: "清除本地数据", systemImage: "trash") {
                    Task { await clearLocalDataWithConfirmation() }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .knotSettingsCardSurface()
        }
    }

    private func shortcutRow(for action: ShortcutAction) -> some View {
        SettingsShortcutRow(
            title: LocalizedStringKey(action.title),
            shortcut: shortcutStore.shortcut(for: action),
            isRecording: shortcutRecorder.recordingAction == action,
            onToggleRecording: {
                shortcutRecorder.onRecord = { recordedAction, shortcut in
                    shortcutStore.set(shortcut, for: recordedAction)
                }
                shortcutRecorder.toggle(action)
            },
            onClear: {
                shortcutStore.set(nil, for: action)
                if shortcutRecorder.recordingAction == action {
                    shortcutRecorder.stop()
                }
            }
        )
    }

    private var authorPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Global identity") {
                SettingsFieldRow(title: "Name", placeholder: L10n.t("Your name"), text: $authorName)
                SettingsFieldRow(title: "Email", placeholder: L10n.t("you@example.com"), text: $authorEmail)
                HStack(spacing: 10) {
                    Button(L10n.t("保存到全局 Git 配置")) {
                        Task { await applyGlobalIdentity() }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .disabled(authorName.trimmingCharacters(in: .whitespaces).isEmpty
                        || authorEmail.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button(L10n.t("获取身份")) {
                        Task { await fetchGitIdentity(overwrite: true) }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    .disabled(isFetchingIdentity)

                    if isFetchingIdentity {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)

                if !identityMessage.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: identityMessage)
                            .font(KnotTheme.Fonts.body)
                            .foregroundStyle(
                                identityMessageIsError
                                    ? KnotTheme.Colors.nimbleNegative
                                    : .secondary
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)

                        if identityMessageIsError {
                            IssueReportButton(
                                operation: L10n.t("获取 Git 身份"),
                                errorText: identityMessage,
                                repositoryPath: appModel.viewModel?.session.repository.rootURL.path,
                                branchName: appModel.viewModel?.snapshot.status.branch.displayName,
                                gitVersion: appModel.gitVersion
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                }
            }

            if !identityCandidates.isEmpty {
                settingsSection("Detected identities") {
                    SettingsInfoCard(
                        title: "Local and token identities",
                        description: "Local Git configurations and each configured token account are listed separately. Choose Use to fill the global identity fields above."
                    )

                    ForEach(identityCandidates) { candidate in
                        identityCandidateRow(candidate)
                    }
                }
            }

            settingsSection("Project identities") {
                SettingsInfoCard(
                    title: "Per-repository overrides",
                    description: "Write a different name and email into a project's .git/config. Command-line Git uses the same identity."
                )

                ForEach(projectIdentities) { entry in
                    projectIdentityRow(entry)
                }

                if isAddingProjectIdentity {
                    projectIdentityEditor
                } else {
                    HStack(spacing: 10) {
                        Button(L10n.t("添加项目…")) {
                            beginAddingProjectIdentity()
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary))

                        if let repository = appModel.viewModel?.session.repository {
                            Button(L10n.t("使用当前项目")) {
                                beginAddingProjectIdentity(at: repository.rootURL)
                            }
                            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                        }

                        if !projectIdentityMessage.isEmpty {
                            Text(LocalizedStringKey(projectIdentityMessage))
                                .font(KnotTheme.Fonts.body)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
        .task { await prefillGitIdentityIfNeeded() }
    }

    private func projectIdentityRow(_ entry: ProjectGitIdentity) -> some View {        HStack(spacing: 12) {
            Image(systemName: "folder")
                .font(KnotTheme.Fonts.callout)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: (entry.path as NSString).lastPathComponent)
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .lineLimit(1)
                Text(verbatim: entry.displayPath)
                    .font(KnotTheme.Fonts.footnoteMono)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: entry.name)
                    .font(KnotTheme.Fonts.bodyLarge)
                    .lineLimit(1)
                Text(verbatim: entry.email)
                    .font(KnotTheme.Fonts.footnoteMono)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Button(L10n.t("重新应用")) {
                Task { await applyProjectIdentity(entry) }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))

            Button {
                Task { await removeProjectIdentity(entry) }
            } label: {
                Image(systemName: "trash")
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KnotCircleButtonStyle(diameter: 24))
            .help(L10n.t("移除项目身份覆盖"))
        }
        .padding(12)
    }

    @ViewBuilder
    private var projectIdentityEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.plus")
                    .font(KnotTheme.Fonts.callout)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(verbatim: draftProjectURL?.lastPathComponent ?? L10n.t("未选择项目"))
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .lineLimit(1)
                if let url = draftProjectURL {
                    Text(verbatim: (url.path as NSString).abbreviatingWithTildeInPath)
                        .font(KnotTheme.Fonts.footnoteMono)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button(L10n.t("选择项目…")) {
                    chooseProjectForIdentity()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
            .padding(.horizontal, 14)

            SettingsFieldRow(title: "Name", placeholder: L10n.t("Your name"), text: $draftProjectName)
            SettingsFieldRow(title: "Email", placeholder: L10n.t("you@example.com"), text: $draftProjectEmail)

            HStack(spacing: 10) {
                Button(L10n.t("保存项目身份")) {
                    Task { await saveDraftProjectIdentity() }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .disabled(draftProjectURL == nil
                    || draftProjectName.trimmingCharacters(in: .whitespaces).isEmpty
                    || draftProjectEmail.trimmingCharacters(in: .whitespaces).isEmpty)

                Button(L10n.t("取消")) {
                    cancelProjectIdentityEditor()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))

                if !projectIdentityMessage.isEmpty {
                    Text(LocalizedStringKey(projectIdentityMessage))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 10)
        .background(
            KnotTheme.Colors.nimbleBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
    }

    private var gitPlatformsPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                KnotSegmentedControl(
                    options: [
                        KnotSegmentedOption(
                            value: GitPlatformTab.github,
                            title: "GitHub",
                            systemImage: "chevron.left.forwardslash.chevron.right",
                            help: L10n.t("GitHub 设置")
                        ),
                        KnotSegmentedOption(
                            value: GitPlatformTab.gitea,
                            title: "Gitea",
                            systemImage: "server.rack",
                            help: L10n.t("Gitea 设置")
                        ),
                    ],
                    selection: $gitPlatformTab,
                    fontSize: 11.5,
                    horizontalPadding: 12,
                    height: 26
                )
                Spacer(minLength: 0)
            }
            switch gitPlatformTab {
            case .github:
                githubPane
            case .gitea:
                GiteaSettingsPane()
            }
        }
    }

    private var githubPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("GitHub account") {
                SettingsInfoCard(
                    title: "Personal access token",
                    description: "Create a fine-grained token with read-only repository access, then paste it here. This token is used for GitHub only; configure Gitea tokens in the Gitea tab on this page. Knot stores it in the unified encrypted credential vault (master key kept in a local app-support key file; reads never prompt for a password)."
                )
                .overlay(alignment: .topLeading) {
                    if hasStoredGitHubToken {
                        SavedCredentialBadge()
                            .offset(x: -6, y: -9)
                    }
                }

                SettingsFieldRow(
                    title: "Token",
                    placeholder: hasStoredGitHubToken ? L10n.t("已保存，输入新令牌可替换") : "ghp_…",
                    text: $githubToken,
                    secure: true
                )

                HStack(spacing: 10) {
                    Button(L10n.t("保存令牌")) {
                        Task { await saveGitHubToken() }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .disabled(githubToken.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button(L10n.t("验证连接")) {
                        Task { await verifyGitHubToken() }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    .disabled((!hasStoredGitHubToken && githubToken.trimmingCharacters(in: .whitespaces).isEmpty)
                        || isVerifyingGitHub)

                    if isVerifyingGitHub {
                        ProgressView()
                            .controlSize(.small)
                    }

                    if hasStoredGitHubToken {
                        Button(L10n.t("移除令牌")) {
                            Task { await removeGitHubToken() }
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    }

                    Spacer()
                }
                .padding(.horizontal, 14)

                if hasStoredGitHubToken, !githubLogin.isEmpty {
                    SettingsInfoRow(title: "Connected account", value: "@\(githubLogin)")
                }

                if !githubMessage.isEmpty {
                    Text(LocalizedStringKey(githubMessage))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            settingsSection("How it is used") {
                SettingsInfoCard(
                    title: "API authentication",
                    description: "The token authenticates GitHub API requests such as account verification. Gitea repositories use the separate token configured in the Gitea tab on this page. SSH remotes keep using your SSH key; HTTPS remotes keep using Git's credential helper."
                )
                SettingsInfoCard(
                    title: "Unchanged Git configuration",
                    description: "Knot never writes the token into a repository or the global Git config, and removing it only deletes the entry from the unified encrypted credential vault."
                )
            }
        }
        .task { await refreshStoredGitHubState() }
    }

    private var diagnosticsPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Local logs") {
                SettingsCard(
                    "Enable local logging",
                    description: "Write app and Git operation logs to a daily file. Knot creates the folder and file automatically.",
                    isOn: $localLoggingEnabled
                )
                SettingsLogPathRow(
                    path: $localLogPath,
                    choose: chooseLogFolder
                )
                SettingsLogRetentionRow(
                    value: $localLogRetentionDays
                )
                if let logConfigurationError {
                    Text(verbatim: logConfigurationError)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative.opacity(0.85))
                        .padding(.horizontal, 14)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(L10n.tFormat(
                        "每天生成一个 %@YYYY-MM-DD.log 文件，最多保留 %d 天。",
                        KnotLog.filePrefix,
                        localLogRetentionDays
                    ))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            settingsSection("Tools") {
                SettingsActionRow(title: "Reveal log folder", systemImage: "folder") {
                    revealLogFolder()
                }
                SettingsActionRow(title: "Run diagnostics", systemImage: "stethoscope") {
                    Task { await runDiagnostics() }
                }
            }
            SettingsStatusRow(systemImage: "checkmark.seal", title: "Last check", detail: LocalizedStringKey(diagnosticsMessage))
        }
    }

    private var aboutPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.overlay, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: KnotTheme.Radii.overlay, style: .continuous)
                            .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text("Knot")
                        .font(.system(size: 22, weight: .semibold))
                    Text("Native, fast, open-source Git for macOS")
                        .font(KnotTheme.Fonts.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .knotSettingsCardSurface()

            settingsSection("App info") {
                SettingsInfoRow(title: "Version", value: Self.appVersion)
                SettingsInfoRow(title: "Git", value: appModel.gitVersion.isEmpty ? L10n.t("system git") : appModel.gitVersion)
                SettingsInfoRow(title: "Repository", value: "github.com/congfeng12/Knot")
            }

            settingsSection("Updates") {
                SettingsCard(
                    "Automatically check for updates",
                    description: "Check GitHub Releases shortly after launch and prompt when a newer version is available.",
                    isOn: $autoCheckUpdates
                )

                updatesDashboardCard
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }
        }
    }

    private var updatesDashboardCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    KnotTheme.Colors.actionPrimary,
                                    Color(red: 0.56, green: 0.34, blue: 0.96),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 34, height: 34)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("软件更新"))
                        .font(KnotTheme.Fonts.bodyLargeSemibold)
                    Text(verbatim: L10n.tFormat("当前版本 %@", Self.appVersion))
                        .font(KnotTheme.Fonts.footnoteMono)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                updateStatusPill
            }

            HStack(spacing: 8) {
                Button {
                    Task { await appModel.checkForUpdates(manual: true) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.t("立即检查更新"))
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .disabled(appModel.isCheckingForUpdates || appModel.isUpdating)

                if appModel.isCheckingForUpdates {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.t("正在检查更新…"))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Button("Release notes") {
                    if let url = URL(string: "https://github.com/congfeng12/Knot/releases") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }

            if let status = appModel.updateStatus,
               !appModel.isCheckingForUpdates,
               appModel.availableUpdate == nil {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: updateStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(updateStatusIsError ? KnotTheme.Colors.nimbleNegative : KnotTheme.Colors.nimblePositive)
                    Text(verbatim: status)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(updateStatusIsError ? KnotTheme.Colors.nimbleNegative : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let update = appModel.availableUpdate {
                availableUpdatePanel(update)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider.opacity(0.7), lineWidth: 0.6)
        )
    }

    private var updateStatusIsError: Bool {
        guard let status = appModel.updateStatus else { return false }
        return status != L10n.t("当前已是最新版本") && appModel.availableUpdate == nil
    }

    private var updateStatusPill: some View {
        let text: String
        let color: Color
        if appModel.isCheckingForUpdates {
            text = L10n.t("检查中")
            color = KnotTheme.Colors.nimbleModified
        } else if appModel.availableUpdate != nil {
            text = L10n.t("有可用更新")
            color = KnotTheme.Colors.nimbleGroupOrange
        } else if appModel.updateStatus == L10n.t("当前已是最新版本") {
            text = L10n.t("已是最新")
            color = KnotTheme.Colors.nimblePositive
        } else if updateStatusIsError {
            text = L10n.t("检查失败")
            color = KnotTheme.Colors.nimbleNegative
        } else {
            text = L10n.t("未检查")
            color = KnotTheme.Colors.nimbleTextSecondary
        }
        return Text(verbatim: text)
            .font(KnotTheme.Fonts.footnoteSemibold)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(color.opacity(0.11), in: Capsule())
    }

    private func availableUpdatePanel(_ update: AppUpdateInfo) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(verbatim: L10n.tFormat("新版本 %@ 可用", update.version))
                    .font(KnotTheme.Fonts.calloutSemibold)
                Spacer(minLength: 0)
                Text(verbatim: "\(Self.appVersion) → \(update.version)")
                    .font(KnotTheme.Fonts.footnoteMono)
                    .foregroundStyle(.secondary)
            }
            Text(L10n.t("点击更新将自动下载安装包，并在完成后重启 Knot。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            let notes = update.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty {
                Text(verbatim: notes)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        KnotTheme.Colors.nimbleCardBackground.opacity(0.75),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
            }
            updateProgressCard(update)
            HStack(spacing: 8) {
                Button(
                    appModel.isUpdating
                        ? L10n.t("正在更新…")
                        : L10n.tFormat("更新到 %@", update.version)
                ) {
                    appModel.startUpdateInstall()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                .disabled(appModel.isUpdating)
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleModified.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleModified.opacity(0.20), lineWidth: 0.6)
        )
    }

    @ViewBuilder
    private func updateProgressCard(_ update: AppUpdateInfo) -> some View {
        switch appModel.updateInstallState {
        case .idle:
            EmptyView()
        case .downloading(let progress, let received, let total):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(L10n.t("正在下载更新…"))
                        .font(KnotTheme.Fonts.bodyLargeSemibold)
                    Spacer(minLength: 8)
                    if total > 0 {
                        Text(verbatim: "\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                DetailLoadingProgressBar(progress: total > 0 ? progress : nil)
                HStack(spacing: 8) {
                    if let bytes = UpdateDownloadProgress(
                        fraction: progress,
                        receivedBytes: received,
                        totalBytes: total
                    ).formattedByteProgress {
                        Text(verbatim: bytes)
                            .font(KnotTheme.Fonts.footnoteMono)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                    Button(L10n.t("取消下载")) {
                        appModel.cancelUpdateInstall()
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleBackground.opacity(0.7),
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
        case .extracting:
            DetailLoadingCard(title: L10n.t("正在解压更新包…"))
        case .installing:
            DetailLoadingCard(title: L10n.t("正在安装更新…"))
        case .restarting:
            DetailLoadingCard(
                title: L10n.t("更新完成，正在重启…"),
                detail: L10n.t("Knot 将自动重新启动以完成更新。")
            )
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: message)
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Button(L10n.t("重试")) {
                        appModel.startUpdateInstall()
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    Button(L10n.t("打开下载页面")) {
                        NSWorkspace.shared.open(update.htmlURL)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    Spacer(minLength: 0)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleNegative.opacity(0.06),
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
        }
    }

    // MARK: - Helpers

    private func settingsSection<Content: View>(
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

    private func revealLogFolder() {
        let folder = URL(
            fileURLWithPath: (localLogPath as NSString).expandingTildeInPath,
            isDirectory: true
        )
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    private func chooseLogFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.t("选择")
        panel.message = L10n.t("选择日志文件保存目录")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        localLogPath = url.path
    }

    /// Applies the same values the logger reads at launch. A malformed path is
    /// surfaced here instead of failing silently on the first Git command.
    private func applyLoggingSettings() {
        let days = min(max(localLogRetentionDays, 1), KnotLog.maximumRetentionDays)
        if days != localLogRetentionDays {
            localLogRetentionDays = days
        }
        let error = KnotLog.configure(
            enabled: localLoggingEnabled,
            directoryPath: localLogPath,
            retentionDays: days
        )
        logConfigurationError = error.map {
            L10n.tFormat("无法启用本地日志：%@", $0)
        }
    }

    // MARK: - Stored settings

    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true
    @AppStorage("settings.hideCommitBox") private var hideCommitBox = false
    @AppStorage("settings.showWholeFile") private var showWholeFileDefault = false
    @AppStorage("settings.sideBySide") private var sideBySideDefault = false
    @AppStorage("settings.showTabBar") private var showTabBar = true
    @AppStorage(WorktreeProjectGrouping.settingKey) private var groupWorktreesByRepository =
        WorktreeProjectGrouping.defaultEnabled
    @AppStorage(ProjectColumnSortOrder.settingKey) private var projectColumnSortOrderRaw =
        ProjectColumnSortOrder.openOrder.rawValue
    @AppStorage(MarkdownPreviewWidth.settingKey) private var markdownPreviewWidthRaw =
        MarkdownPreviewWidth.defaultWidth.rawValue
    @AppStorage("settings.startupBehavior") private var startupBehavior = StartupBehavior.restoreLast.rawValue
    @AppStorage("settings.autoCheckUpdates") private var autoCheckUpdates = true
    @AppStorage("settings.tooltips") private var tooltips = true
    @AppStorage("settings.toolbarHintDelayMS") private var toolbarHintDelayMS = ToolbarHintTiming.defaultDelayMilliseconds
    @AppStorage("settings.hideCommitAuthor") private var hideCommitAuthor = false
    @AppStorage("settings.autoRefresh") private var autoRefresh = true
    @AppStorage("settings.historyPageSize") private var historyPageSize = HistoryPagination.defaultPageSize
    @AppStorage("settings.confirmDiscard") private var confirmDiscard = true
    @AppStorage("settings.fetchOnOpen") private var fetchOnOpen = true
    @AppStorage("settings.pullStrategy") private var pullStrategy = PullStrategy.merge.rawValue
    @AppStorage("settings.localLoggingEnabled") private var localLoggingEnabled = false
    @AppStorage("settings.localLogPath") private var localLogPath = KnotLog.defaultDirectoryPath
    @AppStorage("settings.localLogRetentionDays") private var localLogRetentionDays = KnotLog.defaultRetentionDays
    @AppStorage("settings.authorName") private var authorName = ""
    @AppStorage("settings.authorEmail") private var authorEmail = ""

    private func pullStrategyTitle(_ strategy: PullStrategy) -> String {
        switch strategy {
        case .merge:
            return L10n.t("合并（Merge）")
        case .rebase:
            return L10n.t("变基（Rebase）")
        case .fastForwardOnly:
            return L10n.t("仅快进（Fast-forward only）")
        }
    }

    @State private var identityMessage = ""
    @State private var identityMessageIsError = false
    @State private var isFetchingIdentity = false
    @State private var identityCandidates: [GitIdentityCandidate] = []
    @State private var projectIdentities = ProjectGitIdentityStore.load()
    @State private var isAddingProjectIdentity = false
    @State private var draftProjectURL: URL?
    @State private var draftProjectName = ""
    @State private var draftProjectEmail = ""
    @State private var projectIdentityMessage = ""

    @State private var githubToken = ""
    @State private var hasStoredGitHubToken = false
    @State private var storedGitHubRefreshGeneration = 0
    @State private var githubLogin = GitHubCredentialStore.login ?? ""
    @State private var githubMessage = ""
    @State private var isVerifyingGitHub = false

    private func resetAllSettings() async {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("settings.") && !WorkspaceSnapshotStore.isWorkspaceKey(key) {
            defaults.removeObject(forKey: key)
        }
        menuBarQuickCommitStore.reload()
        localLoggingEnabled = false
        localLogPath = KnotLog.defaultDirectoryPath
        localLogRetentionDays = KnotLog.defaultRetentionDays
        projectIdentities = []
        ProjectGitIdentityStore.save([])
        shortcutStore.reset()
        shortcutRecorder.stop()
        await refreshStoredGitHubState()
        WorkspaceSnapshotStore.saveNow()
        diagnosticsMessage = L10n.t("已恢复默认设置。")
    }

    /// Removes app-owned local state that is not a preference: the AI key in
    /// the Keychain and the recent-project list. Repositories on disk are
    /// never touched.
    private func clearLocalDataWithConfirmation() async {
        let alert = NSAlert()
        alert.messageText = L10n.t("清除本地数据？")
        alert.informativeText = L10n.t("将删除 AI 密钥、GitHub 令牌、项目身份列表和最近项目列表，不会删除磁盘上的仓库。")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("清除"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        await Task.detached(priority: .utility) {
            AIKeyStore.shared.removeAll()
            GitHubCredentialStore.remove()
        }.value
        AIAssistAvailability.shared.refresh()
        projectIdentities = []
        ProjectGitIdentityStore.save([])
        githubToken = ""
        await refreshStoredGitHubState()
        appModel.clearPersistedSession()
        appModel.clearRecentRepositories()
        diagnosticsMessage = L10n.t("已清除本地数据。")
    }

    private func runDiagnostics() async {
        var issues: [String] = []
        if appModel.gitVersion.isEmpty {
            issues.append(L10n.t("未找到可用的 git"))
        }
        if appModel.viewModel == nil {
            issues.append(L10n.t("当前没有打开的仓库"))
        }
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
        if let support, !FileManager.default.isWritableFile(atPath: support.path) {
            issues.append(L10n.t("应用支持目录不可写"))
        }
        let stamp = Date().formatted(date: .omitted, time: .shortened)
        diagnosticsMessage = issues.isEmpty
            ? L10n.tFormat("Checked at %@ · no issues", stamp)
            : L10n.tFormat("Checked at %@ · %@", stamp, issues.joined(separator: "；"))
    }

    private func prefillGitIdentityIfNeeded() async {
        // 每次进入 Git 身份页都重新探测全部身份，便于分别展示本地与令牌身份；
        // 自动探测只补齐空白字段，不覆盖已有输入。
        await fetchGitIdentity(overwrite: false)
    }

    /// 同时探测本地 Git 身份与所有已配置令牌身份并分别展示；
    /// 两个来源都失败时显示异常，任一来源可用则填充表单
    /// （`overwrite` 为 false 时只补齐空白字段）。
    private func fetchGitIdentity(overwrite: Bool) async {
        guard !isFetchingIdentity else { return }
        isFetchingIdentity = true
        defer { isFetchingIdentity = false }

        let executor = await appModel.settingsGitExecutor()
        let repository = appModel.viewModel?.session.repository
        let remotes = appModel.viewModel?.snapshot.remotes ?? []
        let result = await GitIdentityFetchService.fetch(
            executor: executor,
            repository: repository,
            remotes: remotes
        )
        identityCandidates = result.candidates
        guard let primary = result.candidates.first else {
            let localError = result.localError ?? L10n.t("未知错误")
            let tokenError = result.tokenError ?? L10n.t("未知错误")
            identityMessage = L10n.tFormat(
                "获取 Git 身份失败：本地身份：%@；令牌身份：%@",
                localError,
                tokenError
            )
            identityMessageIsError = true
            return
        }
        if let name = primary.identity.name,
           overwrite || authorName.trimmingCharacters(in: .whitespaces).isEmpty {
            authorName = name
        }
        if let email = primary.identity.email,
           overwrite || authorEmail.trimmingCharacters(in: .whitespaces).isEmpty {
            authorEmail = email
        }
        var message = L10n.tFormat(
            "已检测到 %d 个 Git 身份。",
            result.candidates.count
        )
        if primary.identity.email == nil,
           authorEmail.trimmingCharacters(in: .whitespaces).isEmpty {
            message += " " + L10n.t("未获取到邮箱，请手动补充。")
        }
        identityMessage = message
        identityMessageIsError = false
    }

    private func identityCandidateRow(_ candidate: GitIdentityCandidate) -> some View {
        HStack(spacing: 12) {
            Image(systemName: self.identitySourceIcon(candidate.source))
                .font(KnotTheme.Fonts.callout)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: identitySourceTitle(candidate.source))
                        .font(KnotTheme.Fonts.calloutSemibold)
                    if let detail = candidate.detail, !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Text(verbatim: self.identityDisplayText(candidate.identity))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Button(L10n.t("使用")) {
                applyIdentityCandidate(candidate)
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    private func applyIdentityCandidate(_ candidate: GitIdentityCandidate) {
        if let name = candidate.identity.name {
            authorName = name
        }
        if let email = candidate.identity.email {
            authorEmail = email
        }
        identityMessage = L10n.tFormat(
            "已应用 %@ 身份。",
            identitySourceTitle(candidate.source)
        )
        identityMessageIsError = false
    }

    private func identitySourceTitle(_ source: GitIdentitySource) -> String {
        switch source {
        case .local:
            return L10n.t("本地 Git 身份")
        case .github:
            return L10n.t("GitHub 令牌")
        case .gitea:
            return L10n.t("Gitea 令牌")
        }
    }

    private func identitySourceIcon(_ source: GitIdentitySource) -> String {
        switch source {
        case .local:
            return "person.crop.circle"
        case .github:
            return "chevron.left.forwardslash.chevron.right"
        case .gitea:
            return "server.rack"
        }
    }

    private func identityDisplayText(_ identity: GitAuthorIdentity) -> String {
        switch (identity.name, identity.email) {
        case let (name?, email?):
            return "\(name) <\(email)>"
        case let (name?, nil):
            return name
        case let (nil, email?):
            return email
        case (nil, nil):
            return "—"
        }
    }

    private func applyGlobalIdentity() async {
        guard let executor = await appModel.settingsGitExecutor() else {
            identityMessage = L10n.t("GitNotAvailable")
            identityMessageIsError = true
            return
        }
        do {
            try await GitRepository.setGlobalIdentity(
                name: authorName,
                email: authorEmail,
                using: executor
            )
            identityMessage = L10n.t("已写入全局 Git 配置。")
            identityMessageIsError = false
        } catch {
            identityMessage = SecretRedactor.redact(error.localizedDescription)
            identityMessageIsError = true
        }
    }

    private func beginAddingProjectIdentity() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.t("选择")
        panel.message = L10n.t("选择要单独设置提交身份的项目")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        beginAddingProjectIdentity(at: url)
    }

    private func beginAddingProjectIdentity(at url: URL) {
        draftProjectURL = url.standardizedFileURL
        draftProjectName = authorName
        draftProjectEmail = authorEmail
        isAddingProjectIdentity = true
        projectIdentityMessage = ""
    }

    private func chooseProjectForIdentity() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.t("选择")
        panel.message = L10n.t("选择要单独设置提交身份的项目")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draftProjectURL = url.standardizedFileURL
        if draftProjectName.trimmingCharacters(in: .whitespaces).isEmpty {
            draftProjectName = authorName
        }
        if draftProjectEmail.trimmingCharacters(in: .whitespaces).isEmpty {
            draftProjectEmail = authorEmail
        }
    }

    private func cancelProjectIdentityEditor() {
        isAddingProjectIdentity = false
        draftProjectURL = nil
        draftProjectName = ""
        draftProjectEmail = ""
        projectIdentityMessage = ""
    }

    private func saveDraftProjectIdentity() async {
        guard let url = draftProjectURL else { return }
        guard let executor = await appModel.settingsGitExecutor() else {
            projectIdentityMessage = L10n.t("GitNotAvailable")
            return
        }
        do {
            let repository = try await GitRepository.open(at: url, executor: executor)
            let name = draftProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
            let email = draftProjectEmail.trimmingCharacters(in: .whitespacesAndNewlines)
            try await repository.setLocalIdentity(name: name, email: email)

            let entry = ProjectGitIdentity(
                path: repository.rootURL.path,
                name: name,
                email: email
            )
            var updated = projectIdentities.filter { $0.path != entry.path }
            updated.append(entry)
            updated.sort {
                $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending
            }
            projectIdentities = updated
            ProjectGitIdentityStore.save(updated)

            draftProjectURL = nil
            draftProjectName = ""
            draftProjectEmail = ""
            isAddingProjectIdentity = false
            projectIdentityMessage = L10n.tFormat("已为 %@ 写入项目身份。", entry.displayPath)
        } catch {
            projectIdentityMessage = SecretRedactor.redact(error.localizedDescription)
        }
    }

    private func applyProjectIdentity(_ entry: ProjectGitIdentity) async {
        guard FileManager.default.fileExists(atPath: entry.path) else {
            projectIdentityMessage = L10n.t("项目目录已不存在，请移除这条记录。")
            return
        }
        guard let executor = await appModel.settingsGitExecutor() else {
            projectIdentityMessage = L10n.t("GitNotAvailable")
            return
        }
        do {
            let repository = try await GitRepository.open(
                at: URL(fileURLWithPath: entry.path),
                executor: executor
            )
            try await repository.setLocalIdentity(name: entry.name, email: entry.email)
            projectIdentityMessage = L10n.tFormat("已重新应用 %@ 的项目身份。", entry.displayPath)
        } catch {
            projectIdentityMessage = SecretRedactor.redact(error.localizedDescription)
        }
    }

    private func removeProjectIdentity(_ entry: ProjectGitIdentity) async {
        let alert = NSAlert()
        alert.messageText = L10n.t("移除项目身份覆盖？")
        alert.informativeText = L10n.tFormat(
            "将从 %@ 的 .git/config 中删除 user.name 和 user.email，并恢复使用全局身份。",
            entry.displayPath
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("移除"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        if FileManager.default.fileExists(atPath: entry.path),
           let executor = await appModel.settingsGitExecutor() {
            do {
                let repository = try await GitRepository.open(
                    at: URL(fileURLWithPath: entry.path),
                    executor: executor
                )
                try await repository.clearLocalIdentity()
            } catch {
                projectIdentityMessage = SecretRedactor.redact(error.localizedDescription)
                return
            }
        }

        let updated = projectIdentities.filter { $0.path != entry.path }
        projectIdentities = updated
        ProjectGitIdentityStore.save(updated)
        projectIdentityMessage = L10n.tFormat("已移除 %@ 的项目身份覆盖。", entry.displayPath)
    }

    private func refreshStoredGitHubState() async {
        storedGitHubRefreshGeneration &+= 1
        let generation = storedGitHubRefreshGeneration
        let hasToken = await Task.detached(priority: .utility) {
            GitHubCredentialStore.token() != nil
        }.value
        let login = GitHubCredentialStore.login ?? ""
        guard generation == storedGitHubRefreshGeneration else { return }
        hasStoredGitHubToken = hasToken
        githubLogin = login
    }

    private func saveGitHubToken() async {
        let token = githubToken
        do {
            try await Task.detached(priority: .utility) {
                try GitHubCredentialStore.save(token: token)
            }.value
            // A replacement token has not been verified yet, so any previously
            // displayed account name no longer describes what is stored.
            GitHubCredentialStore.login = nil
            githubToken = ""
            await refreshStoredGitHubState()
            githubMessage = L10n.t("GitHub 令牌已保存，请验证连接。")
        } catch {
            githubMessage = SecretRedactor.redact(error.localizedDescription)
        }
    }

    private func verifyGitHubToken() async {
        let typed = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        // Prefer the token currently in the field: the user may be checking a
        // replacement before saving it. Fall back to the Keychain value when
        // the field is empty.
        let storedToken: String? = typed.isEmpty
            ? await Task.detached(priority: .utility) { GitHubCredentialStore.token() }.value
            : nil
        guard let token = typed.isEmpty ? storedToken : typed else {
            githubMessage = L10n.t("请先保存 GitHub 访问令牌。")
            return
        }
        isVerifyingGitHub = true
        defer { isVerifyingGitHub = false }
        do {
            let account = try await GitHubAccountService.verify(token: token)
            GitHubCredentialStore.login = account.login
            await refreshStoredGitHubState()
            githubMessage = L10n.tFormat("已连接 GitHub 账号 @%@。", account.login)
        } catch {
            githubMessage = SecretRedactor.redact(error.localizedDescription)
        }
    }

    private func removeGitHubToken() async {
        await Task.detached(priority: .utility) {
            GitHubCredentialStore.remove()
        }.value
        githubToken = ""
        await refreshStoredGitHubState()
        githubMessage = L10n.t("已移除 GitHub 令牌。")
    }

}

// MARK: - Pane list

private enum GitPlatformTab: String, CaseIterable, Hashable, Identifiable {
    static var previewInitial: GitPlatformTab {
        #if DEBUG
        if DebugFlags.string("KNOT_PREVIEW_SETTINGS_PANE") == "gitea" {
            return .gitea
        }
        #endif
        return .github
    }

    case github
    case gitea

    var id: String { rawValue }
}

private enum SettingsPane: String, CaseIterable, Identifiable {
    /// UI review hook: open a specific pane on launch.
    static var previewInitial: SettingsPane {
        #if DEBUG
        if let raw = DebugFlags.string("KNOT_PREVIEW_SETTINGS_PANE") {
            if raw == "github" || raw == "gitea" {
                return .gitPlatforms
            }
            if let pane = SettingsPane(rawValue: raw) {
                return pane
            }
        }
        #endif
        return .appearance
    }

    case appearance, behaviour, shortcuts, author, gitPlatforms, release, review, ai, diagnostics, about

    /// Ship only panes whose settings have a real consumer. Panes without a
    /// backend were removed rather than left as no-op switches.
    static let visibleCases: [SettingsPane] = [
        .appearance, .behaviour, .shortcuts, .author, .gitPlatforms, .release, .review,
        .ai, .diagnostics, .about,
    ]

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .appearance: return "Appearance"
        case .behaviour: return "Behaviour"
        case .shortcuts: return "Shortcuts"
        case .author: return "Git identity"
        case .gitPlatforms: return "Git 平台"
        case .release: return "发布"
        case .review: return "评审分析"
        case .ai: return "AI 协助"
        case .diagnostics: return "Diagnostics"
        case .about: return "About"
        }
    }

    var systemImage: String {
        switch self {
        case .appearance: return "paintpalette"
        case .behaviour: return "slider.horizontal.3"
        case .shortcuts: return "command"
        case .author: return "person.crop.circle"
        case .gitPlatforms: return "chevron.left.forwardslash.chevron.right"
        case .release: return "shippingbox"
        case .review: return "arrow.triangle.branch"
        case .ai: return "sparkles"
        case .diagnostics: return "gauge"
        case .about: return "info.circle"
        }
    }
}

// MARK: - Cards

struct SettingsCard: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    var isOn: Binding<Bool>?

    init(_ title: LocalizedStringKey, description: LocalizedStringKey, isOn: Binding<Bool>? = nil) {
        self.title = title
        self.description = description
        self.isOn = isOn
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let isOn {
                SettingsCheckbox(isOn: isOn.wrappedValue) {
                    isOn.wrappedValue.toggle()
                }
            } else {
                SettingsCheckbox(isOn: false, enabled: false) {}
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(isOn == nil ? .secondary : .primary)
                Text(description)
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
    }
}

private struct SettingsCheckbox: View {
    let isOn: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4.2, style: .continuous)
                    .fill(isOn ? KnotTheme.Colors.actionPrimary : KnotTheme.Colors.nimbleControlFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.2, style: .continuous)
                            .strokeBorder(isOn ? Color.clear : KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.6)
                    )
                if isOn {
                    CheckGlyph(color: .white)
                        .frame(width: 12, height: 12)
                }
            }
            .frame(width: 16, height: 16)
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct SettingsAppearanceRow: View {
    @Binding var mode: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Appearance mode")
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Text("Use a light or dark palette, or follow the system appearance.")
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            KnotSegmentedControl(
                options: AppearanceMode.allCases.map { option in
                    KnotSegmentedOption(
                        value: option.rawValue,
                        title: option.title,
                        help: option.title
                    )
                },
                selection: $mode
            )
        }
        .padding(14)
    }
}

private struct SettingsCommitDetailRow: View {
    @Binding var position: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Commit details")
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Text("Show commit details below the history or beside it.")
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            KnotSegmentedControl(
                options: CommitDetailPosition.allCases.map { option in
                    KnotSegmentedOption(
                        value: option.rawValue,
                        title: option.title,
                        help: option.title
                    )
                },
                selection: $position
            )
        }
        .padding(14)
    }
}

private struct SettingsLanguageRow: View {
    @Binding var language: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Interface language")
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Text("Applies to the whole app immediately.")
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            KnotSegmentedControl(
                options: [
                    KnotSegmentedOption(value: AppLanguage.english.rawValue, title: "English", help: "English"),
                    KnotSegmentedOption(value: AppLanguage.chinese.rawValue, title: "中文", help: "中文")
                ],
                selection: languageSelection,
                horizontalPadding: 12
            )
        }
        .padding(14)
    }

    private var languageSelection: Binding<String> {
        Binding(
            get: { language },
            set: { newValue in
                L10n.setLanguage(AppLanguage(rawValue: newValue) ?? .english)
                language = newValue
            }
        )
    }
}

struct SettingsInfoCard: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(KnotTheme.Fonts.calloutLargeSemibold)
            Text(description)
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }
}

struct SettingsInfoRow: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .font(KnotTheme.Fonts.callout)
            Spacer()
            Text(value)
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }
}

struct SettingsFieldRow: View {
    let title: LocalizedStringKey
    /// Plain string on purpose: `Text(verbatim:)` avoids Markdown autolinking
    /// of e-mail placeholders.
    let placeholder: String
    @Binding var text: String
    var secure = false

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(KnotTheme.Fonts.calloutSemibold)
                .frame(width: 70, alignment: .leading)

            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text(verbatim: placeholder)
                        .font(KnotTheme.Fonts.callout)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                }
                if secure {
                    SecureField("", text: $text)
                } else {
                    TextField("", text: $text)
                }
            }
            .knotFieldSurface()
            .frame(maxWidth: 320)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }
}

/// Hover delay for the toolbar hints, in milliseconds.
private struct SettingsTooltipDelayRow: View {
    @Binding var value: Int
    let enabled: Bool
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Tooltip delay")
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Text("How long the pointer rests on a control before its hint appears.")
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .font(KnotTheme.Fonts.bodyLargeMono)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .frame(width: 52)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onChange(of: text) { _, newValue in
                        // Drop anything that is not a digit so the field never
                        // holds a half-typed value when focus leaves.
                        let digits = newValue.filter(\.isNumber)
                        if digits != newValue {
                            text = digits
                            return
                        }
                        // Commit while typing as well as on submit/focus loss:
                        // closing the Settings window can skip the focus event.
                        guard !digits.isEmpty, let parsed = Int(digits) else { return }
                        let clamped = clamp(parsed)
                        if value != clamped { value = clamped }
                    }
                Text(verbatim: "ms")
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.tertiary)
            }
            .knotFieldSurface()
        }
        .padding(14)
        .opacity(enabled ? 1 : 0.45)
        .disabled(!enabled)
        .onAppear { text = String(value) }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { commit() }
        }
        .onChange(of: value) { _, newValue in
            guard !focused else { return }
            if text != String(newValue) { text = String(newValue) }
        }
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled { commit() }
        }
        .onDisappear {
            commit(fallbackToDefault: false)
        }
    }

    private func commit(fallbackToDefault: Bool = true) {
        let parsed: Int
        if !text.isEmpty, let entered = Int(text) {
            parsed = entered
        } else if fallbackToDefault {
            parsed = ToolbarHintTiming.defaultDelayMilliseconds
        } else {
            text = String(value)
            return
        }
        let clamped = clamp(parsed)
        if value != clamped { value = clamped }
        text = String(clamped)
    }

    private func clamp(_ value: Int) -> Int {
        min(max(value, 0), ToolbarHintTiming.maximumDelayMilliseconds)
    }
}

private struct SettingsHistoryPageSizeRow: View {
    @Binding var value: Int
    let options: [Int]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("History page size")
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Text("Commits loaded when History opens, and how many each Load more adds.")
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Menu {
                ForEach(options, id: \.self) { option in
                    Button {
                        value = option
                    } label: {
                        if option == value {
                            Label {
                                Text(verbatim: "\(option)")
                            } icon: {
                                Image(systemName: "checkmark")
                            }
                        } else {
                            Text(verbatim: "\(option)")
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: "\(value)")
                        .font(KnotTheme.Fonts.bodyLarge)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(KnotTheme.Fonts.microMedium)
                        .foregroundStyle(.tertiary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .knotMenuControl()
            .fixedSize()
        }
        .padding(14)
    }
}

struct SettingsPickerRow: View {
    let title: LocalizedStringKey
    @Binding var value: String
    let options: [String]
    /// Optional display labels for stored raw values (e.g. `restoreLast`).
    var labels: [String: String] = [:]

    private func display(_ option: String) -> String {
        labels[option] ?? option
    }

    var body: some View {
        HStack {
            Text(title)
                .font(KnotTheme.Fonts.calloutSemibold)
            Spacer()
            Menu {
                ForEach(options, id: \.self) { option in
                    Button {
                        value = option
                    } label: {
                        if option == value {
                            Label {
                                Text(verbatim: display(option))
                            } icon: {
                                Image(systemName: "checkmark")
                            }
                        } else {
                            Text(verbatim: display(option))
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: display(value))
                        .font(KnotTheme.Fonts.bodyLarge)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .knotMenuControl()
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }
}

/// Destination folder for daily log files. The field commits on Return or
/// focus loss so typing a path does not create half-named folders per keystroke.
private struct SettingsLogPathRow: View {
    @Binding var path: String
    let choose: () -> Void

    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Log folder")
                        .font(KnotTheme.Fonts.calloutLargeSemibold)
                    Text("The folder is created automatically. Existing files older than the retention period are removed.")
                        .font(KnotTheme.Fonts.bodyLarge)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(L10n.t("选择…")) {
                    focused = false
                    commit()
                    choose()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }

            TextField("", text: $draft)
                .knotFieldSurface()
                .font(KnotTheme.Fonts.bodyLargeMono)
                .focused($focused)
                .onSubmit { commit() }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
        }
        .padding(14)
        .onAppear { draft = path }
        .onChange(of: path) { _, newValue in
            if !focused, draft != newValue { draft = newValue }
        }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? KnotLog.defaultDirectoryPath : trimmed
        draft = value
        if path != value { path = value }
    }
}

/// Retention is intentionally capped at 30 days so a forgotten switch cannot
/// grow a support directory without bound.
private struct SettingsLogRetentionRow: View {
    @Binding var value: Int

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Keep log files")
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Text("Older daily files are deleted automatically. Maximum: 30 days.")
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Stepper(value: $value, in: 1...KnotLog.maximumRetentionDays) {
                Text(L10n.tFormat("%d 天", value))
                    .font(KnotTheme.Fonts.bodyLargeMono)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .frame(minWidth: 46, alignment: .trailing)
            }
            .controlSize(.small)
            .fixedSize()
        }
        .padding(14)
    }
}

private struct SettingsActionRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(KnotTheme.Fonts.callout)
                    .frame(width: 16)
                Text(title)
                    .font(KnotTheme.Fonts.callout)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(KnotTheme.Fonts.microSemibold)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsShortcutRow: View {
    let title: LocalizedStringKey
    let shortcut: KeyShortcut?
    let isRecording: Bool
    let onToggleRecording: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(KnotTheme.Fonts.callout)
            Spacer(minLength: 8)

            Button(action: onClear) {
                Image(systemName: "xmark.circle.fill")
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(shortcut == nil)
            .opacity(shortcut == nil ? 0 : 1)
            .help(L10n.t("清除快捷键"))
            .accessibilityLabel(Text(L10n.t("清除快捷键")))

            Button(action: onToggleRecording) {
                Group {
                    if isRecording {
                        Text(L10n.t("按下快捷键…"))
                            .font(KnotTheme.Fonts.smallMedium)
                            .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    } else if let shortcut {
                        HStack(spacing: 3) {
                            ForEach(Array(shortcut.displayTokens.enumerated()), id: \.offset) { _, key in
                                Text(key)
                                    .font(KnotTheme.Fonts.footnoteMedium)
                                    .frame(minWidth: 18, minHeight: 18)
                                    .padding(.horizontal, 3)
                                    .background(
                                        KnotTheme.Colors.nimbleControlFill,
                                        in: RoundedRectangle(cornerRadius: KnotTheme.Radii.micro, style: .continuous)
                                    )
                            }
                        }
                    } else {
                        Text(L10n.t("未设置"))
                            .font(KnotTheme.Fonts.small)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 22)
                .background(
                    RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                        .fill(isRecording ? KnotTheme.Colors.nimbleModified.opacity(0.10) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                        .strokeBorder(
                            isRecording
                                ? KnotTheme.Colors.nimbleModified.opacity(0.45)
                                : KnotTheme.Colors.nimbleCardBorder,
                            lineWidth: 0.6
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isRecording ? L10n.t("按下快捷键…") : L10n.t("点击修改快捷键"))
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
    }
}

struct SettingsStatusRow: View {
    let systemImage: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Text(detail)
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .knotSettingsCardSurface()
    }
}

/// Top-of-sidebar back control in the settings navigation column: a full-width
/// rounded row with a leading arrow, separated from the pane list below.
private struct SettingsSidebarBackButton: View {
    let title: String
    let help: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.left")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleSelection.opacity(isHovered ? 1 : 0.82))
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.5)
            )
            .foregroundStyle(isHovered
                ? KnotTheme.Colors.nimbleTextPrimary
                : KnotTheme.Colors.nimbleTextSecondary)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .knotHoverAnimation(isHovered)
        .help(help)
    }
}

/// One row in the settings navigation sidebar, styled like the repository
/// window's branch rows: soft grey fill for the current pane, no blue.
private struct SettingsSidebarRow: View {
    let item: SettingsPane
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: item.systemImage)
                    .font(KnotTheme.Fonts.callout)
                    .frame(width: 16)
                Text(item.title)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(isSelected
                        ? KnotTheme.Colors.nimbleSelection
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear))
            )
            .foregroundStyle(isSelected
                ? KnotTheme.Colors.nimbleTextPrimary
                : KnotTheme.Colors.nimbleTextSecondary)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .knotHoverAnimation(isHovered)
    }
}

/// Makes the settings window draw edge to edge like the repository window:
/// transparent titlebar, content underneath the traffic lights.
private struct SettingsWindowConfigurator: NSViewRepresentable {
    let appearance: AppearanceMode

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { configure(nsView) }
    }

    private func configure(_ view: NSView) {
        guard let window = view.window,
              window.identifier?.rawValue != "knot.main" else { return }
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.appearance = appearance.appearance
        window.isMovableByWindowBackground = true
    }
}
