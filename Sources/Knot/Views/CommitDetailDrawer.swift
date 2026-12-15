import DesignSystem
import GitKit
import SwiftUI

/// Bottom drawer shown when a History row is selected. It mirrors Nimble's
/// commit inspector: the changed-file list on the left, the read-only diff on
/// the right, and a compact commit summary above both.
struct CommitDetailDrawer: View {
    @ObservedObject var model: RepoViewModel
    let commit: Commit
    /// The trailing inspector is narrower than the bottom drawer, so its file
    /// list sits above the diff instead of beside it.
    var isCompact = false

    @State private var selectedFileID: String?
    @State private var hoveredFileID: String?

    private var files: [FileDiff] { model.commitDetailDiffs }

    private var selectedFile: FileDiff? {
        guard let selectedFileID else { return files.first }
        return files.first { $0.id == selectedFileID } ?? files.first
    }

    private var additions: Int { files.reduce(0) { $0 + $1.additions } }
    private var removals: Int { files.reduce(0) { $0 + $1.removals } }

    var body: some View {
        VStack(spacing: 0) {
            summary

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            if isCompact {
                VStack(spacing: 0) {
                    fileList
                        .frame(height: 190)

                    Rectangle()
                        .fill(KnotTheme.Colors.nimbleDivider)
                        .frame(height: 1)

                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack(spacing: 0) {
                    fileList
                        .frame(width: 268)

                    Rectangle()
                        .fill(KnotTheme.Colors.nimbleDivider)
                        .frame(width: 1)

                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(KnotTheme.Colors.nimbleBackground)
        .onAppear(perform: chooseFirstFile)
        .onChange(of: commit.oid) { _, _ in
            selectedFileID = nil
            chooseFirstFile()
        }
        .onChange(of: files) { _, _ in chooseFirstFile() }
    }

    // MARK: - Summary

    private var summary: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(commit.subject.isEmpty ? L10n.t("(无提交信息)") : commit.subject)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(2)

                    if commit.isMerge {
                        Text("Merge")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(KnotTheme.Colors.nimbleGroupPurple)
                            .padding(.horizontal, 5)
                            .frame(height: 15)
                            .background(
                                Capsule()
                                    .fill(KnotTheme.Colors.nimbleGroupPurple.opacity(0.11))
                            )
                    }
                }

                HStack(spacing: 5) {
                    Text(commit.authorName)
                    Text("·")
                    Text(commit.shortOID)
                        .font(.system(size: 10.5, design: .monospaced))
                    Text("·")
                    Text(commit.authorDate.formatted(date: .abbreviated, time: .shortened))

                    if !files.isEmpty {
                        Text("·")
                        Text("+\(additions)")
                            .foregroundStyle(KnotTheme.Colors.nimblePositive)
                        Text("−\(removals)")
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            }

            Spacer(minLength: 8)

            Button {
                model.clearCommitSelection()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(KnotTheme.Colors.nimbleControlFill)
                    )
            }
            .buttonStyle(.plain)
            .help("关闭提交详情")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(height: 58)
        .background(KnotTheme.Colors.nimbleCardBackground)
    }

    // MARK: - Files

    private var fileList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("文件")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text("\(files.count)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 30)

            if files.isEmpty {
                Text(model.commitDetailError
                     ?? L10n.t(model.isLoadingCommit ? "正在加载提交…" : "此提交没有可显示的文本修改"))
                    .font(.system(size: 11))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .padding(.horizontal, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(files) { file in
                            CommitFileRow(
                                file: file,
                                isSelected: file.id == selectedFile?.id,
                                isHovered: hoveredFileID == file.id,
                                onHover: { hovering in
                                    hoveredFileID = hovering ? file.id : (hoveredFileID == file.id ? nil : hoveredFileID)
                                },
                                action: { selectedFileID = file.id }
                            )
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
        .background(KnotTheme.Colors.nimbleCardBackground)
    }

    // MARK: - Diff

    @ViewBuilder
    private var detail: some View {
        if let file = selectedFile {
            FileDiffView(model: model, file: file, showsHunkActions: false)
        } else if model.isLoadingCommit {
            ProgressView("正在加载提交…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                L10n.t(model.commitDetailError == nil ? "No file changes" : "Commit diff failed"),
                systemImage: "doc.text.magnifyingglass",
                description: Text(model.commitDetailError ?? L10n.t("This commit has no text changes to show."))
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func chooseFirstFile() {
        guard !files.contains(where: { $0.id == selectedFileID }) else { return }
        selectedFileID = files.first?.id
    }
}

// MARK: - File row

private struct CommitFileRow: View {
    let file: FileDiff
    let isSelected: Bool
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    private var fileName: String {
        let name = (file.newPath as NSString).lastPathComponent
        return name.isEmpty ? file.newPath : name
    }

    private var status: (label: String, color: Color) {
        if isAdded { return ("A", KnotTheme.Colors.nimblePositive) }
        if isDeleted { return ("D", KnotTheme.Colors.nimbleNegative) }
        if file.oldPath != file.newPath { return ("R", KnotTheme.Colors.nimbleGroupPurple) }
        return ("M", KnotTheme.Colors.nimbleModified)
    }

    private var isAdded: Bool {
        if file.isNewFile { return true }
        guard let first = file.hunks.first else { return false }
        return first.oldStart == 0 && first.oldCount == 0
    }

    private var isDeleted: Bool {
        if file.isDeletedFile { return true }
        guard let first = file.hunks.first else { return false }
        return first.newStart == 0 && first.newCount == 0
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(status.label)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(status.color)
                )

            Text(fileName)
                .font(.system(size: 12))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(file.displayPath)

            Spacer(minLength: 6)

            if file.additions > 0 {
                Text("+\(file.additions)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimblePositive)
            }
            if file.removals > 0 {
                Text("−\(file.removals)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isSelected
                        ? KnotTheme.Colors.nimbleListHighlight
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : .clear)
                )
                .padding(.horizontal, 6)
        )
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        .onTapGesture(perform: action)
    }
}
