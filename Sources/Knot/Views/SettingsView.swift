import AppKit
import DesignSystem
import PlatformKit
import RepoKit
import SwiftUI

/// Nimble-style preferences window: 144 pt navigation sidebar plus card-based
/// panes in an 820×640 window. Every pane is present so the window never falls
/// back to a "not wired up" placeholder.
struct SettingsView: View {
    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var pane: SettingsPane = SettingsPane.previewInitial
    @State private var diagnosticsMessage = L10n.t("No issues found")
    @State private var logConfigurationError: String?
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
        .frame(width: 820, height: 640)
        .environment(\.locale, appLocale)
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.colorScheme, effectiveColorScheme)
        .navigationTitle("")
        .background(SettingsWindowConfigurator(appearance: appearance))
        .onChange(of: historyPageSize) { _, newValue in
            Task { await appModel.applyHistoryPageSize(newValue) }
        }
        .onChange(of: sideBySideDefault) { _, _ in
            Task { await appModel.viewModel?.applyDiffPreferences() }
        }
        .onChange(of: showWholeFileDefault) { _, _ in
            Task { await appModel.viewModel?.applyDiffPreferences() }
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
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPane.visibleCases) { item in
                    SettingsSidebarRow(
                        item: item,
                        isSelected: pane == item
                    ) {
                        withAnimation(.easeInOut(duration: 0.14)) { pane = item }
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
            }

        }
    }

    private var shortcutsPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Global") {
                SettingsShortcutRow("Quick action", keys: ["⌘", "K"])
                SettingsShortcutRow("Fetch", keys: ["⇧", "⌘", "F"])
                SettingsShortcutRow("Pull", keys: ["⇧", "⌘", "L"])
                SettingsShortcutRow("Push", keys: ["⇧", "⌘", "P"])
                SettingsShortcutRow("Refresh repository", keys: ["⌘", "R"])
            }
            settingsSection("Repository") {
                SettingsShortcutRow("Changes", keys: ["⌘", "1"])
                SettingsShortcutRow("History", keys: ["⌘", "2"])
                SettingsShortcutRow("New branch", keys: ["⌥", "⌘", "B"])
                SettingsShortcutRow("Commit", keys: ["⌘", "↩"])
                SettingsShortcutRow("Copy branch name", keys: ["⌥", "⌘", "C"])
            }
            SettingsActionRow(title: "Reset settings", systemImage: "arrow.counterclockwise") {
                resetAllSettings()
            }
            SettingsActionRow(title: "清除本地数据", systemImage: "trash") {
                clearLocalDataWithConfirmation()
            }
        }
    }

    private var authorPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Global identity") {
                SettingsFieldRow(title: "Name", placeholder: L10n.t("Your name"), text: $authorName)
                SettingsFieldRow(title: "Email", placeholder: L10n.t("you@example.com"), text: $authorEmail)
            }
            HStack(spacing: 10) {
                Button("保存到全局 Git 配置") {
                    Task { await applyGlobalIdentity() }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .disabled(authorName.trimmingCharacters(in: .whitespaces).isEmpty
                    || authorEmail.trimmingCharacters(in: .whitespaces).isEmpty)
                if !identityMessage.isEmpty {
                    Text(LocalizedStringKey(identityMessage))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            settingsSection("Repositories") {
                SettingsInfoCard(
                    title: "Per-repository overrides",
                    description: "A repository can store its own author identity in .git/config. Knot reads it automatically."
                )
            }
        }
        .task { await prefillGlobalIdentityIfNeeded() }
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
                        .font(.system(size: 11))
                        .foregroundStyle(Color.red.opacity(0.85))
                        .padding(.horizontal, 14)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(L10n.tFormat(
                        "每天生成一个 %@YYYY-MM-DD.log 文件，最多保留 %d 天。",
                        KnotLog.filePrefix,
                        localLogRetentionDays
                    ))
                    .font(.system(size: 11))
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
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text("Knot")
                        .font(.system(size: 22, weight: .semibold))
                    Text("Native, fast, open-source Git for macOS")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            settingsSection("App info") {
                SettingsInfoRow(title: "Version", value: Self.appVersion)
                SettingsInfoRow(title: "Git", value: appModel.gitVersion.isEmpty ? L10n.t("system git") : appModel.gitVersion)
                SettingsInfoRow(title: "Repository", value: "github.com/congfeng12/Knot")
            }

            settingsSection("Updates") {
                SettingsCard(
                    "Automatically check for updates",
                    description: "Check GitHub Releases shortly after launch. Knot will only notify you; it never installs a build without your action.",
                    isOn: $autoCheckUpdates
                )

                HStack(spacing: 10) {
                    Button(L10n.t("立即检查更新")) {
                        Task { await appModel.checkForUpdates(manual: true) }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    .disabled(appModel.isCheckingForUpdates)

                    if let update = appModel.availableUpdate {
                        Button(L10n.tFormat("下载 %@", update.version)) {
                            NSWorkspace.shared.open(update.htmlURL)
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    }

                    if appModel.isCheckingForUpdates {
                        ProgressView()
                            .controlSize(.small)
                    } else if let status = appModel.updateStatus {
                        Text(status)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }

                if let update = appModel.availableUpdate {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tFormat("新版本 %@ 可用", update.version))
                            .font(.system(size: 12, weight: .semibold))
                        Text(L10n.t("打开下载页面即可获取最新版本。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            HStack(spacing: 10) {
                Button("Release notes") {
                    if let url = URL(string: "https://github.com/congfeng12/Knot/releases") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                Spacer()
            }
        }
    }

    // MARK: - Helpers

    private func settingsSection<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 8) {
                content()
            }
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
    @AppStorage("settings.startupBehavior") private var startupBehavior = StartupBehavior.restoreLast.rawValue
    @AppStorage("settings.autoCheckUpdates") private var autoCheckUpdates = true
    @AppStorage("settings.tooltips") private var tooltips = true
    @AppStorage("settings.toolbarHintDelayMS") private var toolbarHintDelayMS = ToolbarHintTiming.defaultDelayMilliseconds
    @AppStorage("settings.hideCommitAuthor") private var hideCommitAuthor = false
    @AppStorage("settings.autoRefresh") private var autoRefresh = true
    @AppStorage("settings.historyPageSize") private var historyPageSize = HistoryPagination.defaultPageSize
    @AppStorage("settings.confirmDiscard") private var confirmDiscard = true
    @AppStorage("settings.fetchOnOpen") private var fetchOnOpen = true
    @AppStorage("settings.localLoggingEnabled") private var localLoggingEnabled = false
    @AppStorage("settings.localLogPath") private var localLogPath = KnotLog.defaultDirectoryPath
    @AppStorage("settings.localLogRetentionDays") private var localLogRetentionDays = KnotLog.defaultRetentionDays
    @AppStorage("settings.authorName") private var authorName = ""
    @AppStorage("settings.authorEmail") private var authorEmail = ""
    private static let aiKeychain = KeychainStore(service: "com.knot.gitclient.ai")

    @State private var identityMessage = ""

    private func resetAllSettings() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("settings.") {
            defaults.removeObject(forKey: key)
        }
        localLoggingEnabled = false
        localLogPath = KnotLog.defaultDirectoryPath
        localLogRetentionDays = KnotLog.defaultRetentionDays
        diagnosticsMessage = L10n.t("已恢复默认设置。")
    }

    /// Removes app-owned local state that is not a preference: the AI key in
    /// the Keychain and the recent-project list. Repositories on disk are
    /// never touched.
    private func clearLocalDataWithConfirmation() {
        let alert = NSAlert()
        alert.messageText = L10n.t("清除本地数据？")
        alert.informativeText = L10n.t("将删除 AI 密钥和最近项目列表，不会删除磁盘上的仓库。")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("清除"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Self.aiKeychain.remove(account: "apiKey")
        UserDefaults.standard.removeObject(forKey: "knot.recentRepositories")
        UserDefaults.standard.removeObject(forKey: "settings.lastRepositoryPath")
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

    private func prefillGlobalIdentityIfNeeded() async {
        guard authorName.trimmingCharacters(in: .whitespaces).isEmpty
            || authorEmail.trimmingCharacters(in: .whitespaces).isEmpty,
            let repository = appModel.viewModel?.session.repository,
            let identity = await repository.globalIdentity()
        else { return }
        if authorName.trimmingCharacters(in: .whitespaces).isEmpty {
            authorName = identity.name
        }
        if authorEmail.trimmingCharacters(in: .whitespaces).isEmpty {
            authorEmail = identity.email
        }
    }

    private func applyGlobalIdentity() async {
        guard let repository = appModel.viewModel?.session.repository else {
            identityMessage = L10n.t("请先打开一个仓库。")
            return
        }
        do {
            try await repository.setGlobalIdentity(name: authorName, email: authorEmail)
            identityMessage = L10n.t("已写入全局 Git 配置。")
        } catch {
            identityMessage = SecretRedactor.redact(error.localizedDescription)
        }
    }

}

// MARK: - Pane list

private enum SettingsPane: String, CaseIterable, Identifiable {
    /// UI review hook: open a specific pane on launch.
    static var previewInitial: SettingsPane {
        #if DEBUG
        if let raw = DebugFlags.string("KNOT_PREVIEW_SETTINGS_PANE"),
           let pane = SettingsPane(rawValue: raw) {
            return pane
        }
        #endif
        return .appearance
    }

    case appearance, behaviour, shortcuts, author, diagnostics, about

    /// 0.2.0 ships only panes whose settings have a real consumer. Panes
    /// without a backend were removed rather than left as no-op switches.
    static let visibleCases: [SettingsPane] = [
        .appearance, .behaviour, .shortcuts, .author, .diagnostics, .about,
    ]

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .appearance: return "Appearance"
        case .behaviour: return "Behaviour"
        case .shortcuts: return "Shortcuts"
        case .author: return "Author"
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
        case .diagnostics: return "gauge"
        case .about: return "info.circle"
        }
    }
}

// MARK: - Cards

private struct SettingsCard: View {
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
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isOn == nil ? .secondary : .primary)
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Use a light or dark palette, or follow the system appearance.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                ForEach(AppearanceMode.allCases) { mode in
                    segment(mode)
                }
            }
            .padding(2)
            .background(Capsule().fill(KnotTheme.Colors.nimbleControlFill))
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func segment(_ option: AppearanceMode) -> some View {
        let selected = mode == option.rawValue
        return Button {
            mode = option.rawValue
        } label: {
            Text(verbatim: option.title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected
                    ? KnotTheme.Colors.nimbleTextPrimary
                    : KnotTheme.Colors.nimbleTextSecondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(selected ? KnotTheme.Colors.nimbleCardBackground : Color.clear))
                .overlay(
                    Capsule().strokeBorder(
                        selected ? KnotTheme.Colors.nimbleCardBorder : Color.clear,
                        lineWidth: 0.5
                    )
                )
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsCommitDetailRow: View {
    @Binding var position: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Commit details")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Show commit details below the history or beside it.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                ForEach(CommitDetailPosition.allCases) { option in
                    segment(option)
                }
            }
            .padding(2)
            .background(Capsule().fill(KnotTheme.Colors.nimbleControlFill))
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func segment(_ option: CommitDetailPosition) -> some View {
        let selected = position == option.rawValue
        return Button {
            position = option.rawValue
        } label: {
            Text(verbatim: option.title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected
                    ? KnotTheme.Colors.nimbleTextPrimary
                    : KnotTheme.Colors.nimbleTextSecondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(selected ? KnotTheme.Colors.nimbleCardBackground : Color.clear))
                .overlay(
                    Capsule().strokeBorder(
                        selected ? KnotTheme.Colors.nimbleCardBorder : Color.clear,
                        lineWidth: 0.5
                    )
                )
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsLanguageRow: View {
    @Binding var language: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Interface language")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Applies to the whole app immediately.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                segment("English", AppLanguage.english.rawValue)
                segment("中文", AppLanguage.chinese.rawValue)
            }
            .padding(2)
            .background(Capsule().fill(KnotTheme.Colors.nimbleControlFill))
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func segment(_ title: String, _ value: String) -> some View {
        let selected = language == value
        return Button {
            L10n.setLanguage(AppLanguage(rawValue: value) ?? .english)
            language = value
        } label: {
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected
                    ? KnotTheme.Colors.nimbleTextPrimary
                    : KnotTheme.Colors.nimbleTextSecondary)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(Capsule().fill(selected ? KnotTheme.Colors.nimbleCardBackground : Color.clear))
                .overlay(
                    Capsule().strokeBorder(
                        selected ? KnotTheme.Colors.nimbleCardBorder : Color.clear,
                        lineWidth: 0.5
                    )
                )
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsInfoCard: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
            Text(description)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SettingsInfoRow: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            Text(value)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SettingsFieldRow: View {
    let title: LocalizedStringKey
    /// Plain string on purpose: `Text(verbatim:)` avoids Markdown autolinking
    /// of e-mail placeholders.
    let placeholder: String
    @Binding var text: String
    var secure = false

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 70, alignment: .leading)

            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text(verbatim: placeholder)
                        .font(.system(size: 12))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                }
                if secure {
                    SecureField("", text: $text)
                } else {
                    TextField("", text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                KnotTheme.Colors.nimbleHoverFill,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .frame(maxWidth: 320)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    .font(.system(size: 12.5, weight: .semibold))
                Text("How long the pointer rests on a control before its hint appears.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .frame(width: 52)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onChange(of: text) { _, newValue in
                        // Drop anything that is not a digit so the field never
                        // holds a half-typed value when focus leaves.
                        let digits = newValue.filter(\.isNumber)
                        if digits != newValue { text = digits }
                    }
                Text(verbatim: "ms")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(KnotTheme.Colors.nimbleHoverFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .opacity(enabled ? 1 : 0.45)
        .disabled(!enabled)
        .onAppear { text = String(value) }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { commit() }
        }
        .onChange(of: value) { _, newValue in
            if text != String(newValue) { text = String(newValue) }
        }
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled { commit() }
        }
    }

    private func commit() {
        let parsed = Int(text) ?? ToolbarHintTiming.defaultDelayMilliseconds
        let clamped = min(max(parsed, 0), ToolbarHintTiming.maximumDelayMilliseconds)
        value = clamped
        text = String(clamped)
    }
}

private struct SettingsHistoryPageSizeRow: View {
    @Binding var value: Int
    let options: [Int]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("History page size")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Commits loaded when History opens, and how many each Load more adds.")
                    .font(.system(size: 11.5))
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
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SettingsPickerRow: View {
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
                .font(.system(size: 12, weight: .semibold))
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
                        .font(.system(size: 11.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                KnotTheme.Colors.nimbleHoverFill,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("The folder is created automatically. Existing files older than the retention period are removed.")
                        .font(.system(size: 11.5))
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
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .padding(.horizontal, 9)
                .frame(height: 27)
                .background(
                    KnotTheme.Colors.nimbleHoverFill,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .focused($focused)
                .onSubmit { commit() }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Older daily files are deleted automatically. Maximum: 30 days.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Stepper(value: $value, in: 1...KnotLog.maximumRetentionDays) {
                Text(L10n.tFormat("%d 天", value))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .frame(minWidth: 46, alignment: .trailing)
            }
            .controlSize(.small)
            .fixedSize()
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    .font(.system(size: 12))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .contentShape(Rectangle())
            .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsShortcutRow: View {
    let title: LocalizedStringKey
    let keys: [String]

    init(_ title: LocalizedStringKey, keys: [String]) {
        self.title = title
        self.keys = keys
    }

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            HStack(spacing: 3) {
                ForEach(keys, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 10, weight: .medium))
                        .frame(minWidth: 18, minHeight: 18)
                        .padding(.horizontal, 3)
                        .background(KnotTheme.Colors.nimbleControlFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SettingsStatusRow: View {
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
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct IntegrationRow: View {
    let monogram: String
    let tint: Color
    let name: LocalizedStringKey
    let detail: LocalizedStringKey
    let connected: Bool
    @State private var isConnected: Bool

    init(monogram: String, tint: Color, name: LocalizedStringKey, detail: LocalizedStringKey, connected: Bool) {
        self.monogram = monogram
        self.tint = tint
        self.name = name
        self.detail = detail
        self.connected = connected
        _isConnected = State(initialValue: connected)
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(monogram)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(isConnected ? LocalizedStringKey("Connected") : LocalizedStringKey("Connect")) {
                withAnimation(.easeInOut(duration: 0.15)) { isConnected.toggle() }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleCardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    .font(.system(size: 12, weight: .regular))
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
                RoundedRectangle(cornerRadius: 6, style: .continuous)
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
        guard let window = view.window else { return }
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.appearance = appearance.appearance
        window.isMovableByWindowBackground = true
    }
}
