import GitKit
import SwiftUI

struct ChangesListView: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !model.conflicts.isEmpty {
                    sectionHeader("冲突", count: model.conflicts.count, tint: .red)
                    ForEach(model.conflicts) { entry in
                        ChangeRow(model: model, entry: entry, isStaged: false)
                    }
                }

                if !model.stagedEntries.isEmpty {
                    sectionHeader("已暂存", count: model.stagedEntries.count, tint: .secondary) {
                        Button("全部取消") {
                            Task { await model.unstageAll() }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    }
                    ForEach(model.stagedEntries) { entry in
                        ChangeRow(model: model, entry: entry, isStaged: true)
                    }
                }

                if !model.unstagedEntries.isEmpty {
                    sectionHeader("变更", count: model.unstagedEntries.count, tint: .secondary) {
                        Button("全部暂存") {
                            Task { await model.stageAll() }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    }
                    ForEach(model.unstagedEntries) { entry in
                        ChangeRow(model: model, entry: entry, isStaged: false)
                    }
                }

                if model.snapshot.status.isClean {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("工作区是干净的")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                }
            }
            .padding(.bottom, 8)
        }
    }

    private func sectionHeader(_ title: String, count: Int, tint: Color) -> some View {
        sectionHeader(title, count: count, tint: tint) { EmptyView() }
    }

    private func sectionHeader<Trailing: View>(
        _ title: String,
        count: Int,
        tint: Color,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
                .textCase(.uppercase)
            Text("\(count)")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 5)
    }
}

struct ChangeRow: View {
    @ObservedObject var model: RepoViewModel
    let entry: StatusEntry
    let isStaged: Bool
    @State private var hovered = false

    private var isSelected: Bool {
        model.selectedPath == entry.path && model.selectedDiffIsStaged == isStaged
    }

    var body: some View {
        HStack(spacing: 8) {
            StatusBadge(label: entry.changeLabel, kind: entry.kind)

            VStack(alignment: .leading, spacing: 1) {
                Text(fileName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let parentPath {
                    Text(parentPath)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            if hovered {
                rowActions
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : .clear)
                .padding(.horizontal, 6)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture {
            Task { await model.select(path: entry.path, isStaged: isStaged) }
        }
    }

    private var fileName: String {
        if let original = entry.originalPath, original != entry.path {
            return "\(original) → \(entry.path)"
        }
        return entry.path
    }

    private var parentPath: String? {
        let directory = (entry.path as NSString).deletingLastPathComponent
        return directory.isEmpty ? nil : directory
    }

    private var rowActions: some View {
        HStack(spacing: 6) {
            if entry.isConflict {
                Button {
                    Task { await model.stageSelected() }
                } label: {
                    Image(systemName: "checkmark.circle")
                }
                .help("标记为已解决")
            } else if isStaged {
                Button {
                    Task { await model.unstageSelected() }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .help("取消暂存")
            } else {
                Button {
                    Task { await model.stageSelected() }
                } label: {
                    Image(systemName: "plus.circle")
                }
                .help("暂存")
            }

            Button {
                Task { await model.discardSelected() }
            } label: {
                Image(systemName: "arrow.uturn.backward.circle")
            }
            .help("丢弃更改")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
}

struct StatusBadge: View {
    let label: String
    let kind: StatusEntry.Kind

    var body: some View {
        Text(label)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 16, height: 16)
            .background(color, in: RoundedRectangle(cornerRadius: 4))
    }

    private var color: Color {
        switch kind {
        case .untracked: return .green
        case .unmerged: return .red
        case .renamed: return .blue
        case .ignored: return .gray
        case .ordinary:
            switch label {
            case "A": return .green
            case "D": return .red
            default: return .orange
            }
        }
    }
}

struct CommitBox: View {
    @ObservedObject var model: RepoViewModel
    @State private var isHoveringCommit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("提交信息")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("修改上次提交", isOn: $model.amendLastCommit)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10.5))
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.commitMessage)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .frame(minHeight: 66, maxHeight: 96)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.primary.opacity(0.12))
                    )

                if model.commitMessage.isEmpty {
                    Text("描述这次变更…")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: 8) {
                Text(statusText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)

                Spacer()

                Button("暂存全部") {
                    Task { await model.stageAll() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.unstagedEntries.isEmpty)

                Button {
                    Task { await model.commit() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("提交")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!model.canCommit)
                .keyboardShortcut(.return, modifiers: [.command])
                .help("提交（⌘↩）")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }

    private var statusText: String {
        let staged = model.stagedEntries.count
        let unstaged = model.unstagedEntries.count
        if staged == 0 && unstaged == 0 { return "没有待提交的改动" }
        if staged == 0 { return "\(unstaged) 个未暂存变更" }
        if unstaged == 0 { return "\(staged) 个已暂存变更" }
        return "\(staged) 个已暂存 · \(unstaged) 个未暂存"
    }
}
