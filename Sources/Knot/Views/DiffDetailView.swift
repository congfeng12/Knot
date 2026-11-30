import SwiftUI
import GitKit

struct DiffDetailView: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        Group {
            if let commit = model.selectedCommit {
                CommitDetailView(commit: commit, diffs: model.commitDetailDiffs)
            } else if let file = model.selectedDiff {
                FileDiffView(model: model, file: file)
            } else {
                ContentUnavailableView(
                    "选择一个变更",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("在中间栏选择文件以查看差异；⌘K 打开命令面板。")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

// MARK: - File diff

struct FileDiffView: View {
    @ObservedObject var model: RepoViewModel
    let file: FileDiff
    @State private var hunkToDiscard: DiffHunk?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if file.kind == .binary {
                ContentUnavailableView(
                    "二进制文件",
                    systemImage: "doc.zipper",
                    description: Text("无法显示文本差异。")
                )
                .frame(maxHeight: .infinity)
            } else if file.hunks.isEmpty {
                ContentUnavailableView(
                    "没有差异",
                    systemImage: "equal.circle",
                    description: Text("文件内容与版本库一致。")
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(file.hunks) { hunk in
                            hunkHeader(hunk)
                            ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                                DiffLineRow(line: line)
                            }
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
        }
        .confirmationDialog(
            "丢弃这个 hunk？",
            isPresented: Binding(
                get: { hunkToDiscard != nil },
                set: { if !$0 { hunkToDiscard = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("丢弃", role: .destructive) {
                if let hunk = hunkToDiscard {
                    hunkToDiscard = nil
                    Task { await model.discard(hunk: hunk, in: file) }
                }
            }
            Button("取消", role: .cancel) { hunkToDiscard = nil }
        } message: {
            Text("该 hunk 的工作区改动将被删除，且无法通过 Knot 撤销。")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .foregroundStyle(.secondary)
            Text(file.displayPath)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
            if file.additions > 0 {
                Text("+\(file.additions)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.green)
            }
            if file.removals > 0 {
                Text("-\(file.removals)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.red)
            }
            Spacer()
            if file.kind == .untracked {
                Text("未跟踪")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else if model.selectedDiffIsStaged {
                Text("已暂存")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial)
    }

    private func hunkHeader(_ hunk: DiffHunk) -> some View {
        HStack(spacing: 8) {
            Text(hunk.header)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if file.kind != .untracked {
                if model.selectedDiffIsStaged {
                    Button("取消暂存 hunk") {
                        Task { await model.unstage(hunk: hunk, in: file) }
                    }
                    .controlSize(.mini)
                } else {
                    Button("暂存 hunk") {
                        Task { await model.stage(hunk: hunk, in: file) }
                    }
                    .controlSize(.mini)
                    Button("丢弃 hunk") {
                        hunkToDiscard = hunk
                    }
                    .controlSize(.mini)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.045))
    }
}

struct DiffLineRow: View {
    let line: DiffLine

    var body: some View {
        HStack(spacing: 0) {
            lineNumber(line.oldLineNumber)
            lineNumber(line.newLineNumber)
            Text(prefix + line.text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
    }

    private func lineNumber(_ number: Int?) -> some View {
        Text(number.map(String.init) ?? "")
            .font(.system(size: 9.5, design: .monospaced))
            .foregroundStyle(.tertiary)
            .frame(width: 34, alignment: .trailing)
            .padding(.trailing, 6)
    }

    private var prefix: String {
        switch line.kind {
        case .context: return "  "
        case .addition: return "+ "
        case .deletion: return "- "
        }
    }

    private var textColor: Color {
        switch line.kind {
        case .context: return .primary
        case .addition: return .green
        case .deletion: return .red
        }
    }

    private var background: Color {
        switch line.kind {
        case .context: return .clear
        case .addition: return Color.green.opacity(0.10)
        case .deletion: return Color.red.opacity(0.10)
        }
    }
}

// MARK: - Commit detail

struct CommitDetailView: View {
    let commit: Commit
    let diffs: [FileDiff]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(commit.subject)
                        .font(.system(size: 15, weight: .semibold))
                    if !commit.body.isEmpty {
                        Text(commit.body)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                HStack(spacing: 14) {
                    labeled("提交", commit.shortOID)
                    labeled("作者", commit.authorName)
                    labeled("时间", Self.dateFormatter.string(from: commit.authorDate))
                    if commit.isMerge {
                        labeled("类型", "Merge")
                    }
                }
                .font(.system(size: 10.5))

                Divider()

                Text("变更文件（\(diffs.count)）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(diffs) { diff in
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(diff.displayPath)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if diff.additions > 0 {
                                Text("+\(diff.additions)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.green)
                            }
                            if diff.removals > 0 {
                                Text("-\(diff.removals)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.red)
                            }
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 8)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func labeled(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 11))
                .lineLimit(1)
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
