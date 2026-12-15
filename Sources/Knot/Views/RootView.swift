import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        Group {
            if let model = appModel.viewModel {
                RepoView(model: model)
            } else {
                WelcomeView()
            }
        }
        .frame(minWidth: 1080, minHeight: 680)
        .preferredColorScheme(.light)
        .task {
            await appModel.bootstrap()
            openFolders(AppDelegate.consumePendingURLs())
            if let path = DebugFlags.string("KNOT_OPEN_REPO"), !path.isEmpty {
                await appModel.openRepository(at: URL(fileURLWithPath: path))
            }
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
