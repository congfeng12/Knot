import AppKit
import DesignSystem
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var shortcutStore: ShortcutStore
    @Environment(\.colorScheme) private var systemColorScheme
    @AppStorage("settings.showTabBar") private var showTabBar = true
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @AppStorage("settings.appearanceMode") private var appearanceMode = AppearanceMode.system.rawValue
    @AppStorage("settings.hideCommitBox") private var hideCommitBox = false
    /// Incremented by the language notification. Reading it in `body` forces
    /// this window to rebuild even when it is not the window that changed the
    /// preference.
    @State private var languageRevision = 0
    @State private var rootContentSize = CGSize.zero

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    private var appearance: AppearanceMode {
        AppearanceMode(rawValue: appearanceMode) ?? .system
    }

    private var effectiveColorScheme: ColorScheme {
        appearance.colorScheme ?? systemColorScheme
    }

    private var showsProjectColumn: Bool {
        showTabBar && (!appModel.tabs.isEmpty || !appModel.isShowingHome)
    }

    private var reservesCommitBar: Bool {
        appModel.viewModel?.section == .changes && !hideCommitBox
    }

    var body: some View {
        let _ = languageRevision
        HStack(spacing: 0) {
            if appModel.showSettings {
                SettingsView(onClose: { appModel.showSettings = false })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                if showsProjectColumn {
                    WorkspaceTabBar()
                        .frame(width: KnotTheme.Metrics.sidebarWidth, alignment: .topLeading)
                        .layoutPriority(1)
                }

                Group {
                    if let model = appModel.viewModel {
                        RepoView(model: model)
                    } else {
                        WelcomeView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 1080, minHeight: 680)
        .animation(KnotMotion.panel, value: appModel.showSettings)
        .overlay {
            if !appModel.showSettings, let model = appModel.viewModel {
                ZStack {
                    BranchDetailOverlay(model: model)
                    TagDetailOverlay(model: model)
                    CommitDetailOverlay(model: model)
                    ProjectDetailOverlay(model: model)
                }
            }
        }
        .overlay {
            if let state = appModel.standaloneProjectDetail {
                ProjectDetailStateOverlay(
                    state: state,
                    onRetry: { appModel.retryStandaloneProjectDetail() },
                    onClose: { appModel.dismissStandaloneProjectDetail() }
                )
            }
        }
        .overlay {
            if let progress = appModel.batchOpenProgress {
                BatchOpenOverlay(progress: progress)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .center)))
                    .zIndex(20)
            }
        }
        .overlay(alignment: .topLeading) {
            if !appModel.showSettings {
                TestEnvironmentReleaseDock(
                    center: appModel.testEnvironmentReleaseCenter,
                    containerSize: rootContentSize,
                    showsProjectColumn: showsProjectColumn,
                    reservesCommitBar: reservesCommitBar
                )
                .frame(
                    width: rootContentSize.width,
                    height: rootContentSize.height,
                    alignment: .topLeading
                )
                .zIndex(25)
                ProductionVersionSelectionPresenter(
                    center: appModel.testEnvironmentReleaseCenter
                )
                .zIndex(26)
            }
        }
        .knotAnimation(KnotMotion.modalSpring, value: appModel.batchOpenProgress != nil)
        .environment(\.locale, appLocale)
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.colorScheme, effectiveColorScheme)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { rootContentSize = proxy.size }
                    .onChange(of: proxy.size) { _, size in
                        rootContentSize = size
                    }
            }
        )
        .background(
            MainWindowConfigurator(
                appearance: appearance,
                isShowingSettings: appModel.showSettings,
                onCloseSettings: { appModel.showSettings = false }
            )
        )
        .task {
            await appModel.bootstrap()
            appModel.testEnvironmentReleaseCenter.resumeAfterLaunch(
                openModels: appModel.tabs.map(\.model)
            )
            Task { await appModel.checkForUpdatesIfNeeded() }
            let pending = AppDelegate.consumePendingURLs()
            if !pending.isEmpty {
                openFolders(pending)
                return
            }
            if let path = DebugFlags.string("KNOT_OPEN_REPO"), !path.isEmpty {
                await appModel.openRepositorySelection(at: [URL(fileURLWithPath: path)])
                #if DEBUG
                if let model = appModel.viewModel {
                    await appModel.applyDebugStateForPreview(to: model)
                    if let preview = DebugFlags.string("KNOT_PREVIEW_RELEASE_SHEET"),
                       !preview.isEmpty,
                       let branch = model.currentLocalBranchName {
                        if preview == "merge" {
                            model.requestReleaseBranchMerge(sourceBranch: branch)
                        } else {
                            model.requestCreateRelease(sourceBranch: branch)
                        }
                    }
                    if DebugFlags.isOn("KNOT_PREVIEW_TEST_RELEASE"),
                       let branch = model.currentLocalBranchName {
                        _ = appModel.testEnvironmentReleaseCenter.addDraft(
                            model: model,
                            sourceBranch: branch
                        )
                    }
                }
                #endif
                return
            }
            await appModel.restoreLastRepositoryIfNeeded()
            appModel.testEnvironmentReleaseCenter.resumeAfterLaunch(
                openModels: appModel.tabs.map(\.model)
            )
            #if DEBUG
            if DebugFlags.string("KNOT_PREVIEW_SETTINGS") == "1" {
                appModel.showSettings = true
            }
            if DebugFlags.string("KNOT_PREVIEW_UPDATE_PROMPT") == "1" {
                appModel.previewUpdatePromptForDebug()
            }
            #endif
        }
        .onChange(of: appearanceMode) { _, newValue in
            NSApplication.shared.appearance = (AppearanceMode(rawValue: newValue) ?? .system).appearance
        }
        .onReceive(NotificationCenter.default.publisher(for: .knotOpenURLs)) { notification in
            guard let urls = notification.object as? [URL] else { return }
            openFolders(urls)
        }
        .onReceive(NotificationCenter.default.publisher(for: .knotLanguageDidChange)) { _ in
            languageRevision &+= 1
        }
        .onChange(of: appModel.tabs.map(\.id)) { _, _ in
            appModel.testEnvironmentReleaseCenter.attachOpenModels(
                appModel.tabs.map(\.model)
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appModel.refreshActiveRepositoryOnActivation()
        }
        .sheet(isPresented: $appModel.showWorktreeSheet) {
            WorktreeSheet()
        }
        .sheet(isPresented: $appModel.showCloneSheet) {
            CloneSheet()
        }
        .sheet(item: $appModel.projectRemarkEditor) { editor in
            ProjectRemarkSheet(editor: editor)
        }
        .sheet(item: $appModel.projectGroupEditor) { editor in
            ProjectGroupEditorSheet(editor: editor)
        }
        .sheet(isPresented: $appModel.showNewTabSheet) {
            NewTabSheet()
        }
        .sheet(isPresented: $appModel.showNewBranchSheet) {
            NewBranchSheet()
        }
        .sheet(isPresented: $appModel.showMergeSheet) {
            MergeSheet()
                .id(appModel.viewModel?.repositoryURL.path ?? "")
        }
        .alert("Error", isPresented: errorBinding, presenting: appModel.errorMessage) { message in
            if appModel.isGitMissingError {
                Button("Retry") {
                    Task { await appModel.bootstrap(force: true) }
                }
            }
            Button(L10n.t("上报问题")) {
                reportIssue(message, operation: L10n.t("应用操作"))
            }
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private func openFolders(_ urls: [URL]) {
        let fileManager = FileManager.default
        for url in urls {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            Task { await appModel.openRepository(at: url) }
            return
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { appModel.errorMessage != nil },
            set: { if !$0 { appModel.errorMessage = nil } }
        )
    }

    private func reportIssue(_ message: String, operation: String) {
        let model = appModel.viewModel
        IssueReportCenter.shared.report(
            errorText: message,
            context: IssueReportContext(
                operation: operation,
                repositoryPath: model?.repositoryURL.path,
                branchName: model?.branch.displayName,
                gitVersion: appModel.gitVersion
            )
        )
    }
}

/// Marks the single repository window so AppDelegate can find it when the app
/// is reopened, and disables AppKit's automatic window tabs (Knot has its own
/// project tab strip in the sidebar).
private struct MainWindowConfigurator: NSViewRepresentable {
    let appearance: AppearanceMode
    let isShowingSettings: Bool
    let onCloseSettings: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            context.coordinator.configure(
                window: view.window,
                appearance: appearance,
                isShowingSettings: isShowingSettings,
                onCloseSettings: onCloseSettings
            )
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            context.coordinator.configure(
                window: nsView.window,
                appearance: appearance,
                isShowingSettings: isShowingSettings,
                onCloseSettings: onCloseSettings
            )
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.restoreWindowAppearance()
    }

    @MainActor
    final class Coordinator: NSObject {
        private weak var configuredWindow: NSWindow?
        private weak var originalCloseTarget: AnyObject?
        private var originalCloseAction: Selector?
        private var isInterceptingClose = false
        private var onCloseSettings: (() -> Void)?

        func configure(
            window: NSWindow?,
            appearance: AppearanceMode,
            isShowingSettings: Bool,
            onCloseSettings: @escaping () -> Void
        ) {
            guard let window else { return }
            self.configuredWindow = window
            self.onCloseSettings = onCloseSettings
            window.identifier = NSUserInterfaceItemIdentifier("knot.main")
            window.tabbingMode = .disallowed
            window.appearance = appearance.appearance
            // The system draws a light titlebar separator even when the content
            // underneath is dark; suppress the stock one for an edge-to-edge
            // sidebar surface.
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden

            guard let closeButton = window.standardWindowButton(.closeButton) else { return }
            if isShowingSettings {
                if !isInterceptingClose {
                    originalCloseTarget = closeButton.target
                    originalCloseAction = closeButton.action
                    isInterceptingClose = true
                }
                closeButton.target = self
                closeButton.action = #selector(handleCloseButton)
                closeButton.toolTip = L10n.t("关闭设置并返回主界面")
            } else if isInterceptingClose {
                restoreCloseButton(closeButton)
            }
        }

        @objc private func handleCloseButton(_ sender: Any?) {
            onCloseSettings?()
        }

        private func restoreCloseButton(_ button: NSButton) {
            button.target = originalCloseTarget
            button.action = originalCloseAction
            isInterceptingClose = false
            button.toolTip = nil
        }

        func restoreWindowAppearance() {
            guard let window = configuredWindow else { return }
            if let closeButton = window.standardWindowButton(.closeButton),
               isInterceptingClose {
                restoreCloseButton(closeButton)
            }
            configuredWindow = nil
        }
    }
}