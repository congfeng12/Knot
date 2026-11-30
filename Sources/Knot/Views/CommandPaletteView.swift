import AppKit
import SwiftUI
import GitKit

struct CommandPaletteView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @State private var query = ""
    @FocusState private var focused: Bool

    private struct PaletteCommand: Identifiable {
        let id = UUID()
        let title: String
        let detail: String?
        let shortcut: String?
        let run: () -> Void
    }

    private var commands: [PaletteCommand] {
        var items: [PaletteCommand] = [
            PaletteCommand(title: "刷新", detail: "重新读取仓库状态", shortcut: "⌘R") {
                Task { await model.refresh() }
            },
            PaletteCommand(title: "抓取全部远端", detail: "git fetch --all --prune", shortcut: "⇧⌘F") {
                Task { await model.fetch() }
            },
            PaletteCommand(title: "拉取", detail: "git pull", shortcut: "⇧⌘L") {
                Task { await model.pull() }
            },
            PaletteCommand(title: "推送", detail: "git push", shortcut: "⇧⌘P") {
                Task { await model.push() }
            },
            PaletteCommand(title: "暂存全部变更", detail: "git add -A", shortcut: nil) {
                Task { await model.stageAll() }
            },
            PaletteCommand(title: "取消全部暂存", detail: "git restore --staged", shortcut: nil) {
                Task { await model.unstageAll() }
            },
            PaletteCommand(title: "Stash 所有变更", detail: "git stash push", shortcut: nil) {
                Task { await model.stashChanges() }
            },
            PaletteCommand(title: "新建分支…", detail: "git switch -c", shortcut: nil) {
                appModel.showNewBranchSheet = true
            },
            PaletteCommand(title: "打开仓库…", detail: "选择本地仓库目录", shortcut: "⌘O") {
                appModel.chooseRepository()
            },
            PaletteCommand(title: "克隆仓库…", detail: "git clone", shortcut: "⌥⌘O") {
                appModel.showCloneSheet = true
            },
            PaletteCommand(title: "在 Finder 中显示仓库", detail: nil, shortcut: nil) {
                NSWorkspace.shared.activateFileViewerSelecting([model.repositoryURL])
            },
        ]

        if !model.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.insert(PaletteCommand(title: "提交", detail: "提交当前暂存内容", shortcut: "⌘↩") {
                Task { await model.commit() }
            }, at: 0)
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        return items.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || ($0.detail?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索命令…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit { runFirst() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider()

            if commands.isEmpty {
                Text("没有匹配的命令")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(commands) { command in
                            Button {
                                dismiss()
                                command.run()
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(command.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                        if let detail = command.detail {
                                            Text(detail)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if let shortcut = command.shortcut {
                                        Text(shortcut)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 320)
            }
        }
        .frame(width: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.12))
        )
        .shadow(color: .black.opacity(0.22), radius: 26, y: 10)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
    }

    private func runFirst() {
        guard let first = commands.first else { return }
        dismiss()
        first.run()
    }

    private func dismiss() {
        model.showCommandPalette = false
    }
}
