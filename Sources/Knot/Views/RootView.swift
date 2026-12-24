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

    var body: some View {
        let _ = languageRevision
        HStack(spacing: 0) {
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
        .frame(minWidth: 1080, minHeight: 680)
        .overlay {
            if let model = appModel.viewModel {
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
        .overlay(alignment: .bottomTrailing) {
            TestEnvironmentReleaseDock(
                center: appModel.testEnvironmentReleaseCenter,
                containerSize: rootContentSize
            )
            .padding(16)
            .zIndex(25)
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
            UpdatePromptWindowPresenter(
                appModel: appModel,
                locale: appLocale,
                colorScheme: effectiveColorScheme
            )
        )
        .background(MainWindowConfigurator(appearance: appearance))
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
                SettingsPreviewWindow.show(appModel: appModel, shortcutStore: shortcutStore)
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

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { configure(nsView.window) }
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.identifier = NSUserInterfaceItemIdentifier("knot.main")
        window.tabbingMode = .disallowed
        window.appearance = appearance.appearance
        // The system draws a light titlebar separator even when the content
        // underneath is dark; suppress the stock one for an edge-to-edge
        // sidebar surface.
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
    }
}

#if DEBUG
/// Renders the Settings pane in a plain window so UI review tooling can
/// snapshot it without driving the Settings scene.
private enum SettingsPreviewWindow {
    private static var window: NSWindow?

    static func show(appModel: AppModel, shortcutStore: ShortcutStore) {
        let hosting = NSHostingController(
            rootView: SettingsView()
                .environmentObject(appModel)
                .environmentObject(shortcutStore)
        )
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.title = "Settings preview"
        window.setContentSize(NSSize(width: 820, height: 640))
        window.makeKeyAndOrderFront(nil)
        Self.window = window
    }
}
#endif
