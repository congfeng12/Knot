import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appModel: AppModel
    @AppStorage("settings.showTabBar") private var showTabBar = true
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    var body: some View {
        HStack(spacing: 0) {
            if showTabBar && (!appModel.tabs.isEmpty || !appModel.isShowingHome) {
                WorkspaceTabBar()
                    .frame(width: 184)
                Rectangle()
                    .fill(Color.black.opacity(0.07))
                    .frame(width: 1)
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
            if let model = appModel.viewModel,
               let state = model.branchDetailState {
                BranchDetailOverlay(model: model, state: state)
            }
        }
        .environment(\.locale, appLocale)
        .preferredColorScheme(.light)
        .background(MainWindowConfigurator())
        .task {
            await appModel.bootstrap()
            Task { await appModel.checkForUpdatesIfNeeded() }
            let pending = AppDelegate.consumePendingURLs()
            if !pending.isEmpty {
                openFolders(pending)
                return
            }
            if let path = DebugFlags.string("KNOT_OPEN_REPO"), !path.isEmpty {
                await appModel.openRepository(at: URL(fileURLWithPath: path))
                return
            }
            await appModel.restoreLastRepositoryIfNeeded()
            #if DEBUG
            if DebugFlags.string("KNOT_PREVIEW_SETTINGS") == "1" {
                SettingsPreviewWindow.show(appModel: appModel)
            }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .knotOpenURLs)) { notification in
            guard let urls = notification.object as? [URL] else { return }
            openFolders(urls)
        }
        .sheet(isPresented: $appModel.showCloneSheet) {
            CloneSheet()
        }
        .sheet(isPresented: $appModel.showNewBranchSheet) {
            NewBranchSheet()
        }
        .sheet(isPresented: $appModel.showMergeSheet) {
            MergeSheet()
        }
        .alert("Error", isPresented: errorBinding) {
            if appModel.isGitMissingError {
                Button("Retry") {
                    Task { await appModel.bootstrap(force: true) }
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(appModel.errorMessage ?? "")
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
}

/// Marks the single repository window so AppDelegate can find it when the app
/// is reopened, and disables AppKit's automatic window tabs (Knot has its own
/// project tab strip in the sidebar).
private struct MainWindowConfigurator: NSViewRepresentable {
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
    }
}

#if DEBUG
/// Renders the Settings pane in a plain window so UI review tooling can
/// snapshot it without driving the Settings scene.
private enum SettingsPreviewWindow {
    private static var window: NSWindow?

    static func show(appModel: AppModel) {
        let hosting = NSHostingController(rootView: SettingsView().environmentObject(appModel))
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
