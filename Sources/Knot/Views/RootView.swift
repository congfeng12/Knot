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
        .task {
            await appModel.bootstrap()
            openFolders(AppDelegate.consumePendingURLs())
            if let path = ProcessInfo.processInfo.environment["KNOT_OPEN_REPO"], !path.isEmpty {
                await appModel.openRepository(at: URL(fileURLWithPath: path))
            }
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
        .alert("出错了", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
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
