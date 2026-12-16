import AppKit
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

    private var lineStats: LineChangeStatistics {
        model.commitDiffSummary.lineStats
    }

    private func lineStatDisplay(prefix: String, value: Int) -> String {
        guard lineStats.isAvailable else { return "—" }
        return "\(prefix)\(value)\(lineStats.isTruncated ? "…" : "")"
    }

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
                    if !commit.authorEmail.isEmpty {
                        Text(verbatim: "<\(commit.authorEmail)>")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(commit.authorEmail)
                    }
                    Text("·")
                    Text(commit.authorDate.formatted(date: .abbreviated, time: .standard))

                    if !files.isEmpty {
                        Text("·")
                        Text(lineStatDisplay(prefix: "+", value: lineStats.addedLines))
                            .foregroundStyle(KnotTheme.Colors.nimblePositive)
                            .help(L10n.t("新增行"))
                        Text(lineStatDisplay(prefix: "~", value: lineStats.modifiedLines))
                            .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                            .help(L10n.t("修改行"))
                        Text(lineStatDisplay(prefix: "−", value: lineStats.deletedLines))
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                            .help(L10n.t("删除行"))
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)

                HStack(spacing: 6) {
                    Text(L10n.t("提交 SHA"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                    CommitSHAField(oid: commit.oid, fontSize: 10)

                    if !commit.parents.isEmpty {
                        Spacer(minLength: 8)
                        Text(L10n.t("父提交"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                        ForEach(commit.parents, id: \.self) { parent in
                            Text(verbatim: String(parent.prefix(7)))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                .padding(.horizontal, 4)
                                .frame(height: 15)
                                .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                                .help(parent)
                        }
                    }
                }

                let body = commit.body.trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    Text(body)
                        .font(.system(size: 10.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .help(Self.tooltipText(body))
                }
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
                if model.isLoadingCommit {
                    VStack(spacing: 8) {
                        Text(L10n.t("正在加载提交…"))
                            .font(.system(size: 11))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                        DetailLoadingProgressBar()
                            .frame(width: 120)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .padding(.horizontal, 12)
                } else {
                    Text(model.commitDetailError ?? L10n.t("此提交没有可显示的文本修改"))
                        .font(.system(size: 11))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .padding(.horizontal, 12)
                }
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
            FileDiffView(
                model: model,
                file: file,
                showsHunkActions: false,
                markdownSource: .commit(commit.oid),
                presentationKey: "\(commit.oid)|\(file.id)"
            )
        } else if model.isLoadingCommit {
            DetailLoadingCard(title: L10n.t("正在读取提交详情…"))
                .frame(maxWidth: 280)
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

    /// Keeps the hover tooltip bounded so a huge merge/commit body cannot
    /// inflate layout or accessibility text.
    private static func tooltipText(_ body: String, limit: Int = 240) -> String {
        guard body.count > limit else { return body }
        return String(body.prefix(limit)) + "…"
    }
}

// MARK: - File row

private struct CommitFileRow: View {
    let file: FileDiff
    let isSelected: Bool
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    private var pathForDisplay: String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    private var fileName: String {
        let name = (pathForDisplay as NSString).lastPathComponent
        return name.isEmpty ? pathForDisplay : name
    }

    private var status: (title: String, color: Color) {
        if isAdded { return (L10n.t("新增"), KnotTheme.Colors.nimblePositive) }
        if isDeleted { return (L10n.t("删除"), KnotTheme.Colors.nimbleNegative) }
        if file.oldPath != file.newPath { return (L10n.t("重命名"), KnotTheme.Colors.nimbleGroupPurple) }
        return (L10n.t("修改"), KnotTheme.Colors.nimbleModified)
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
            FileTypeIcon(path: pathForDisplay, size: 17)

            Text(fileName)
                .font(.system(size: 12))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(file.displayPath)

            FileChangeTag(title: status.title, color: status.color)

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

// MARK: - SHA field

/// Full 40-character commit SHA with selectable text and a one-click copy button.
struct CommitSHAField: View {
    let oid: String
    var fontSize: CGFloat = 10.5
    var color: Color = KnotTheme.Colors.nimbleTextSecondary

    @State private var copied = false

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: oid)
                .font(.system(size: fontSize, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(oid)

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(oid, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(
                        copied
                            ? KnotTheme.Colors.nimblePositive
                            : KnotTheme.Colors.nimbleTextTertiary
                    )
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t(copied ? "已复制" : "复制 SHA"))
            .accessibilityLabel(Text(L10n.t("复制 SHA")))
        }
    }
}
