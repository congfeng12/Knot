import AppKit
import DesignSystem
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.colorScheme) private var systemColorScheme
    @AppStorage("settings.showTabBar") private var showTabBar = true
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @AppStorage("settings.appearanceMode") private var appearanceMode = AppearanceMode.system.rawValue
    /// Incremented by the language notification. Reading it in `body` forces
    /// this window to rebuild even when it is not the window that changed the
    /// preference.
    @State private var languageRevision = 0

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    private var appearance: AppearanceMode {
        AppearanceMode(rawValue: appearanceMode) ?? .system
    }

    private var effectiveColorScheme: ColorScheme {
        appearance.colorScheme ?? systemColorScheme
    }

    private var showsWorkspaceDivider: Bool {
        showTabBar && (!appModel.tabs.isEmpty || !appModel.isShowingHome)
    }

    var body: some View {
        let _ = languageRevision
        HStack(spacing: 0) {
            if showsWorkspaceDivider {
                WorkspaceTabBar()
                    .frame(width: 184)
                WorkspaceColumnDivider()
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
                    CommitDetailOverlay(model: model)
                    ProjectDetailOverlay(model: model)
                }
            }
        }
        .environment(\.locale, appLocale)
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.colorScheme, effectiveColorScheme)
        .background(MainWindowConfigurator(
            appearance: appearance,
            showsWorkspaceDivider: showsWorkspaceDivider
        ))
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
        .sheet(isPresented: $appModel.showCloneSheet) {
            CloneSheet()
        }
        .sheet(isPresented: $appModel.showNewTabSheet) {
            NewTabSheet()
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

/// A visible but quiet boundary between the project strip and the branch/tag
/// sidebar. Both columns use the same grey background, so a flat 0.07-alpha
/// hairline was effectively invisible.
private struct WorkspaceColumnDivider: View {
    var body: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        KnotTheme.Colors.nimbleWorkspaceDivider.opacity(0.4),
                        KnotTheme.Colors.nimbleWorkspaceDivider,
                        KnotTheme.Colors.nimbleWorkspaceDivider.opacity(0.4),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: 1)
            .shadow(color: .black.opacity(0.035), radius: 1.5, x: 0.5)
            .accessibilityHidden(true)
    }
}

/// Marks the single repository window so AppDelegate can find it when the app
/// is reopened, and disables AppKit's automatic window tabs (Knot has its own
/// project tab strip in the sidebar).
private struct MainWindowConfigurator: NSViewRepresentable {
    let appearance: AppearanceMode
    let showsWorkspaceDivider: Bool

    final class Coordinator {
        var workspaceDivider: WorkspaceDividerView?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window, coordinator: context.coordinator) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { configure(nsView.window, coordinator: context.coordinator) }
    }

    private func configure(_ window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }
        window.identifier = NSUserInterfaceItemIdentifier("knot.main")
        window.tabbingMode = .disallowed
        window.appearance = appearance.appearance
        // The system draws a light titlebar separator above the project strip
        // even when the content underneath is dark. The in-app divider below
        // already marks this boundary, so suppress the stock one.
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden

        updateWorkspaceDivider(in: window, coordinator: coordinator)
    }

    /// `NavigationSplitView` draws the project/branch boundary only below the
    /// titlebar. The toolbar above it is opaque white, leaving a one-pixel
    /// white notch at the top of the divider. This window-level hairline
    /// covers that seam and stays hidden when the tab strip is not shown.
    private func updateWorkspaceDivider(in window: NSWindow, coordinator: Coordinator) {
        guard showsWorkspaceDivider, let themeFrame = window.contentView?.superview else {
            coordinator.workspaceDivider?.removeFromSuperview()
            coordinator.workspaceDivider = nil
            return
        }

        let divider: WorkspaceDividerView
        if let existing = coordinator.workspaceDivider, existing.superview === themeFrame {
            divider = existing
        } else {
            coordinator.workspaceDivider?.removeFromSuperview()
            divider = WorkspaceDividerView()
            coordinator.workspaceDivider = divider
            themeFrame.addSubview(divider, positioned: .above, relativeTo: nil)
        }
        divider.frame = NSRect(x: 184, y: 0, width: 1, height: themeFrame.bounds.height)
        divider.autoresizingMask = [.height]
    }
}

private final class WorkspaceDividerView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = isDark
            ? NSColor.white.withAlphaComponent(0.22)
            : NSColor.black.withAlphaComponent(0.20)
        color.setFill()
        bounds.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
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
