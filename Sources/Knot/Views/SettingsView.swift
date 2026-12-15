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
    @State private var pane: SettingsPane = SettingsPane.previewInitial
    @State private var diagnosticsMessage = "No issues found"
    @State private var licenseMessage: String?
    @State private var updateMessage = ""
    @State private var feedbackSent = false
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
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
        .navigationTitle("")
        .background(SettingsWindowConfigurator())
        .onChange(of: historyPageSize) { _, newValue in
            Task { await appModel.applyHistoryPageSize(newValue) }
        }
        .onAppear(perform: loadAIKey)
        .onChange(of: aiAPIKey) { _, _ in scheduleAIKeySave() }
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
        case .quickCommit: quickCommitPane
        case .author: authorPane
        case .ai: aiPane
        case .icloud: icloudPane
        case .integrations: integrationsPane
        case .diagnostics: diagnosticsPane
        case .license: licensePane
        case .feedback: feedbackPane
        case .about: aboutPane
        }
    }

    private var appearancePane: some View {
        VStack(alignment: .leading, spacing: 18) {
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
            SettingsActionRow(title: "Reset to defaults", systemImage: "arrow.counterclockwise") {
                resetAllSettings()
            }
        }
    }

    private var quickCommitPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Quick commit") {
                SettingsCard(
                    "Enable quick commit",
                    description: "Open a floating composer from the menu bar or a keyboard shortcut.",
                    isOn: $quickCommitEnabled
                )
                SettingsCard(
                    "Commit and push",
                    description: "Push after committing without opening the main window.",
                    isOn: $quickCommitPush
                )
                SettingsCard(
                    "Open at login",
                    description: "Keep Knot ready in the menu bar after you sign in.",
                    isOn: $openAtLogin
                )
            }

            settingsSection("Window") {
                SettingsPickerRow(title: "Size", value: $quickCommitSize, options: ["Compact", "Comfortable", "Large"])
                SettingsPickerRow(title: "Position", value: $quickCommitPosition, options: ["Top centre", "Top right", "Near cursor"])
                SettingsPickerRow(title: "Theme", value: $quickCommitTheme, options: ["System", "Light", "Dark"])
                SettingsCard(
                    "Remember last message",
                    description: "Reuse the previous commit message when reopening the composer.",
                    isOn: $rememberLastMessage
                )
            }

            settingsSection("Presets") {
                HStack(spacing: 8) {
                    presetChip("WIP")
                    presetChip("UI")
                    presetChip("Bug")
                    Spacer()
                }
                .padding(14)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
    }

    private var aiPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Provider") {
                SettingsPickerRow(title: "Provider", value: $aiProvider, options: ["OpenAI", "Anthropic", "Google", "OpenRouter", "Ollama"])
                SettingsFieldRow(title: "Model", placeholder: L10n.t("gpt-4o-mini"), text: $aiModel)
                SettingsFieldRow(title: "API key", placeholder: L10n.t("sk-…"), text: $aiAPIKey, secure: true)
                if !aiKeyStatus.isEmpty {
                    Text(LocalizedStringKey(aiKeyStatus))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            settingsSection("Features") {
                SettingsCard(
                    "Generate commit messages",
                    description: "Draft a subject and body from the staged diff.",
                    isOn: $aiCommitMessages
                )
                SettingsCard(
                    "Explain diffs",
                    description: "Summarise what changed and why it might matter.",
                    isOn: $aiExplainDiffs
                )
            }
            SettingsInfoCard(
                title: "Privacy",
                description: "Diffs are sent only when you invoke an AI action. Keys stay in the macOS Keychain."
            )
        }
    }

    private var icloudPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("iCloud") {
                SettingsCard(
                    "Sync settings",
                    description: "Keep appearance and behaviour preferences across Macs.",
                    isOn: $icloudSettings
                )
                SettingsCard(
                    "Sync sidebar pins",
                    description: "Keep pinned branches and repositories in sync.",
                    isOn: $icloudPins
                )
            }
            SettingsStatusRow(
                systemImage: "checkmark.icloud",
                title: "iCloud",
                detail: "Synced just now"
            )
        }
    }

    private var integrationsPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Accounts") {
                IntegrationRow(monogram: "GH", tint: Color(red: 0.14, green: 0.16, blue: 0.19), name: "GitHub", detail: "Pull requests and issues", connected: false)
                IntegrationRow(monogram: "B", tint: Color(red: 0.0, green: 0.35, blue: 0.72), name: "Bitbucket", detail: "Pull requests and pipelines", connected: false)
                IntegrationRow(monogram: "L", tint: Color(red: 0.35, green: 0.30, blue: 0.85), name: "Linear", detail: "Issues and branch links", connected: false)
            }
            SettingsInfoCard(
                title: "Access tokens",
                description: "Tokens are stored in the macOS Keychain. Knot never sends them to its own servers."
            )
        }
    }

    private var diagnosticsPane: some View {
        VStack(alignment: .leading, spacing: 18) {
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

    private var licensePane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("License") {
                SettingsInfoCard(
                    title: "Community edition",
                    description: "All core Git features are available. A license unlocks AI and iCloud sync."
                )
                SettingsFieldRow(title: "License key", placeholder: L10n.t("XXXX-XXXX-XXXX"), text: $licenseKey)
            }
            HStack(spacing: 10) {
                Button("Activate") {
                    licenseMessage = "License activated on this Mac."
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .disabled(licenseKey.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Manage devices") {
                    licenseMessage = "1 of 3 devices in use."
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                Spacer()
            }
            if let licenseMessage {
                Text(LocalizedStringKey(licenseMessage))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var feedbackPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Send feedback") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Message")
                        .font(.system(size: 12, weight: .semibold))
                    TextEditor(text: $feedbackText)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .frame(height: 120)
                        .padding(8)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.08))
                        )
                    Text("Include diagnostics")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack(spacing: 10) {
                if feedbackSent {
                    Label("Feedback copied to the clipboard", systemImage: "checkmark.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Send") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(feedbackText, forType: .string)
                    feedbackText = ""
                    feedbackSent = true
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .disabled(feedbackText.isEmpty)
            }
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
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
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
            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            settingsSection("App info") {
                SettingsInfoRow(title: "Version", value: Self.appVersion)
                SettingsInfoRow(title: "Git", value: appModel.gitVersion.isEmpty ? L10n.t("system git") : appModel.gitVersion)
                SettingsInfoRow(title: "Repository", value: "github.com/congfeng12/Knot")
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

    private func stepPane(_ delta: Int) {
        guard let index = SettingsPane.allCases.firstIndex(of: pane) else { return }
        let next = min(max(index + delta, 0), SettingsPane.allCases.count - 1)
        withAnimation(.easeInOut(duration: 0.14)) {
            pane = SettingsPane.allCases[next]
        }
    }

    private func revealLogFolder() {
        let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Knot")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    private func presetChip(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.05), in: Capsule())
    }

    // MARK: - Stored settings

    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true
    @AppStorage("settings.hideCommitBox") private var hideCommitBox = false
    @AppStorage("settings.showWholeFile") private var showWholeFileDefault = false
    @AppStorage("settings.sideBySide") private var sideBySideDefault = false
    @AppStorage("settings.showAppIcons") private var showAppIcons = true
    @AppStorage("settings.highDensity") private var highDensity = false
    @AppStorage("settings.tooltips") private var tooltips = true
    @AppStorage("settings.toolbarHintDelayMS") private var toolbarHintDelayMS = ToolbarHintTiming.defaultDelayMilliseconds
    @AppStorage("settings.confetti") private var confetti = true
    @AppStorage("settings.showBranchIcon") private var showBranchIcon = true
    @AppStorage("settings.showFoldersInChanges") private var showFoldersInChanges = true
    @AppStorage("settings.hideFilePaths") private var hideFilePaths = false
    @AppStorage("settings.wrapLongLines") private var wrapLongLines = false
    @AppStorage("settings.hideCommitAuthor") private var hideCommitAuthor = false
    @AppStorage("settings.showCheckpoints") private var showCheckpoints = true
    @AppStorage("settings.autoRefresh") private var autoRefresh = true
    @AppStorage("settings.historyPageSize") private var historyPageSize = HistoryPagination.defaultPageSize
    @AppStorage("settings.singleClickCheckout") private var singleClickCheckout = false
    @AppStorage("settings.confirmDiscard") private var confirmDiscard = true
    @AppStorage("settings.fetchOnOpen") private var fetchOnOpen = true
    @AppStorage("settings.notifyOnPush") private var notifyOnPush = false
    @AppStorage("settings.notificationSound") private var notificationSound = true
    @AppStorage("settings.quickCommitEnabled") private var quickCommitEnabled = false
    @AppStorage("settings.quickCommitSize") private var quickCommitSize = "Comfortable"
    @AppStorage("settings.quickCommitPosition") private var quickCommitPosition = "Top centre"
    @AppStorage("settings.quickCommitTheme") private var quickCommitTheme = "System"
    @AppStorage("settings.quickCommitPush") private var quickCommitPush = false
    @AppStorage("settings.openAtLogin") private var openAtLogin = false
    @AppStorage("settings.rememberLastMessage") private var rememberLastMessage = true
    @AppStorage("settings.authorName") private var authorName = ""
    @AppStorage("settings.authorEmail") private var authorEmail = ""
    @AppStorage("settings.useGlobalIdentity") private var useGlobalIdentity = true
    /// The AI key is a secret, so it lives in the Keychain instead of
    /// UserDefaults. `aiAPIKey` is only the editable copy for this window.
    @State private var aiAPIKey = ""
    @State private var aiKeyLoaded = false
    @State private var aiKeyStatus = ""
    @State private var aiKeySaveTask: Task<Void, Never>?

    private static let aiKeychain = KeychainStore(service: "com.knot.gitclient.ai")

    @State private var identityMessage = ""

    private func resetAllSettings() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("settings.") {
            defaults.removeObject(forKey: key)
        }
        diagnosticsMessage = L10n.t("已恢复默认设置。")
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

    private func loadAIKey() {
        guard !aiKeyLoaded else { return }
        do {
            aiAPIKey = try Self.aiKeychain.read(for: "apiKey") ?? ""
            aiKeyStatus = ""
        } catch {
            aiKeyStatus = error.localizedDescription
        }
        aiKeyLoaded = true
    }

    private func scheduleAIKeySave() {
        guard aiKeyLoaded else { return }
        aiKeySaveTask?.cancel()
        let value = aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        aiKeySaveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            do {
                if value.isEmpty {
                    Self.aiKeychain.remove(account: "apiKey")
                } else {
                    try Self.aiKeychain.set(value, for: "apiKey")
                }
                aiKeyStatus = ""
            } catch {
                aiKeyStatus = error.localizedDescription
            }
        }
    }
    @AppStorage("settings.aiProvider") private var aiProvider = "OpenAI"
    @AppStorage("settings.aiModel") private var aiModel = "gpt-4o-mini"
    @AppStorage("settings.aiCommitMessages") private var aiCommitMessages = true
    @AppStorage("settings.aiExplainDiffs") private var aiExplainDiffs = false
    @AppStorage("settings.icloudSettings") private var icloudSettings = true
    @AppStorage("settings.icloudPins") private var icloudPins = true
    @AppStorage("settings.crashReports") private var crashReports = false
    @AppStorage("settings.analytics") private var analytics = false
    @AppStorage("settings.licenseKey") private var licenseKey = ""
    @AppStorage("settings.feedbackText") private var feedbackText = ""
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

    case appearance, behaviour, shortcuts, quickCommit, author, ai, icloud, integrations, diagnostics, license, feedback, about

    /// 0.2.0 ships only panes whose settings have a real consumer. Quick
    /// Commit, AI, iCloud, integrations, licensing and feedback are hidden
    /// until their backends exist instead of presenting no-op switches.
    static let visibleCases: [SettingsPane] = [
        .appearance, .behaviour, .shortcuts, .author, .diagnostics, .about,
    ]

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .appearance: return "Appearance"
        case .behaviour: return "Behaviour"
        case .shortcuts: return "Shortcuts"
        case .quickCommit: return "Quick Commit"
        case .author: return "Author"
        case .ai: return "Knot AI"
        case .icloud: return "iCloud"
        case .integrations: return "Integrations"
        case .diagnostics: return "Diagnostics"
        case .license: return "License key"
        case .feedback: return "Feedback"
        case .about: return "About"
        }
    }

    var systemImage: String {
        switch self {
        case .appearance: return "paintpalette"
        case .behaviour: return "slider.horizontal.3"
        case .shortcuts: return "command"
        case .quickCommit: return "sparkles"
        case .author: return "person.crop.circle"
        case .ai: return "wand.and.stars"
        case .icloud: return "cloud"
        case .integrations: return "puzzlepiece.extension"
        case .diagnostics: return "gauge"
        case .license: return "key"
        case .feedback: return "bubble.left"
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
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    .fill(isOn ? Color(red: 0, green: 0.36, blue: 1) : Color(red: 0.90, green: 0.90, blue: 0.91))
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
                segment("English", AppLanguage.systemDefault.rawValue)
                segment("中文", AppLanguage.chinese.rawValue)
            }
            .padding(2)
            .background(Capsule().fill(Color.black.opacity(0.055)))
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func segment(_ title: String, _ value: String) -> some View {
        let selected = language == value
        return Button {
            language = value
        } label: {
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected
                    ? KnotTheme.Colors.nimbleTextPrimary
                    : KnotTheme.Colors.nimbleTextSecondary)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(Capsule().fill(selected ? Color.white : Color.clear))
                .overlay(
                    Capsule().strokeBorder(
                        selected ? Color.black.opacity(0.07) : Color.clear,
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
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                Color.black.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .frame(maxWidth: 320)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
            .background(Color.black.opacity(0.045), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SettingsPickerRow: View {
    let title: LocalizedStringKey
    @Binding var value: String
    let options: [String]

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
                            Label(LocalizedStringKey(option), systemImage: "checkmark")
                        } else {
                            Text(LocalizedStringKey(option))
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(LocalizedStringKey(value))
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
                Color.black.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                        .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                        : (isHovered ? Color.black.opacity(0.04) : Color.clear))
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
        window.isMovableByWindowBackground = true
    }
}
