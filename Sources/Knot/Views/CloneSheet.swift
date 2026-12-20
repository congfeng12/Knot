import DesignSystem
import SwiftUI
import AppKit

struct CloneSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var remoteURL = ""
    @State private var destination = ""
    @State private var isCloning = false
    @State private var cloneTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("克隆仓库")
                .font(KnotTheme.Fonts.largeTitle)
            Text("支持 HTTPS / SSH 地址，凭据使用系统 credential helper 或 ssh-agent。")
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 5) {
                Text("仓库地址")
                    .font(KnotTheme.Fonts.smallMedium)
                    .foregroundStyle(.secondary)
                TextField("https://github.com/owner/repo.git", text: $remoteURL)
                    .knotFieldSurface()
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("保存到")
                    .font(KnotTheme.Fonts.smallMedium)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("选择目录…", text: $destination)
                        .knotFieldSurface()
                    Button("选择…") { chooseDestination() }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
            }

            if let error = appModel.cloneError, !error.isEmpty {
                Text(error)
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if isCloning || appModel.isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在克隆…")
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    cloneTask?.cancel()
                    dismiss()
                }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("克隆") { startClone() }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canClone)
            }
        }
        .padding(20)
        .frame(width: 520)
        .knotSheetSurface()
        .onAppear { appModel.cloneError = nil }
        .onDisappear { cloneTask?.cancel() }
    }

    private var canClone: Bool {
        !remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isCloning
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.t("Choose")
        panel.message = L10n.t("Choose the parent folder for the clone")
        if panel.runModal() == .OK, let url = panel.url {
            destination = url.path
        }
    }

    private func startClone() {
        let url = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = URL(fileURLWithPath: destination, isDirectory: true)
        let name = repositoryName(from: url)
        let target = parent.appendingPathComponent(name, isDirectory: true)
        isCloning = true
        cloneTask?.cancel()
        cloneTask = Task {
            let succeeded = await appModel.clone(remote: url, destination: target)
            guard !Task.isCancelled else { return }
            isCloning = false
            if succeeded { dismiss() }
        }
    }

    private func repositoryName(from url: String) -> String {
        var name = url
        if name.hasSuffix(".git") { name.removeLast(4) }
        if name.hasSuffix("/") { name.removeLast() }
        return URL(fileURLWithPath: name).lastPathComponent.isEmpty
            ? "repository"
            : (name as NSString).lastPathComponent
    }
}
