import DesignSystem
import GitKit
import SwiftUI

/// Read-only commit summary opened from History's context menu. It is the
/// commit-level counterpart of `BranchDetailSheet` and intentionally shows the
/// containing branches, author, time and file counts rather than the full diff.
struct CommitDetailSheet: View {
    @ObservedObject var model: RepoViewModel
    let state: RepoViewModel.CommitDetailState
    let onClose: () -> Void

    static let contentWidth: CGFloat = 520
    static let contentHeight: CGFloat = 460
    static let compactHeight: CGFloat = 250
    static let errorHeight: CGFloat = 286

    private var commit: Commit { state.commit }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 12)

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            Group {
                if state.isLoading {
                    loading
                } else if let error = state.error {
                    errorMessageView(error)
                } else {
                    content
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 12)

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            footer
                .padding(.top, 10)
        }
        .padding(18)
        .frame(width: Self.contentWidth, height: Self.contentHeight, alignment: .top)
        .background(KnotTheme.Colors.nimbleBackground)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                .frame(width: 28, height: 28)
                .background(
                    KnotTheme.Colors.nimbleModified.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(commit.subject.isEmpty ? L10n.t("(无提交信息)") : commit.subject)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(2)
                        .truncationMode(.tail)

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

                Text(commit.shortOID)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            }

            Spacer(minLength: 8)

            Button(action: onClose) {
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
            .help(L10n.t("关闭提交详情"))
        }
    }

    // MARK: - Content

    private var loading: some View {
        VStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(L10n.t("正在读取提交详情…"))
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 150)
    }

    private var content: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                summaryCard
                if let notice = state.notice, !notice.isEmpty {
                    noticeCard(notice)
                }
                if !commitBody.isEmpty {
                    bodyCard
                }
            }
        }
    }

    private var commitBody: String {
        commit.body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func noticeCard(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
            Text(verbatim: message)
                .font(.system(size: 10.5))
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                model.loadCommitDetail(commit)
            } label: {
                Text(L10n.t("Retry"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleGroupOrange.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleGroupOrange.opacity(0.22), lineWidth: 0.6)
        )
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            infoRow(label: L10n.t("提交 SHA")) {
                CommitSHAField(oid: commit.oid, fontSize: 10.5)
            }

            infoRow(label: L10n.t("父提交")) {
                if commit.parents.isEmpty {
                    Text(L10n.t("初始提交"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                } else {
                    HStack(spacing: 4) {
                        ForEach(commit.parents, id: \.self) { parent in
                            Text(verbatim: String(parent.prefix(7)))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .frame(height: 18)
                                .background(
                                    KnotTheme.Colors.nimbleControlFill,
                                    in: Capsule()
                                )
                                .help(parent)
                        }
                    }
                }
            }

            infoRow(label: L10n.t("所属分支")) {
                if state.branches.isEmpty {
                    Text(L10n.t("未找到包含此提交的本地分支"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                        .lineLimit(1)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(state.branches, id: \.self) { branch in
                                Text(verbatim: branch)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 6)
                                    .frame(height: 18)
                                    .background(
                                        KnotTheme.Colors.nimbleControlFill,
                                        in: Capsule()
                                    )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            infoRow(label: L10n.t("提交时间")) {
                Text(commit.authorDate, format: .dateTime
                    .year().month(.abbreviated).day()
                    .hour().minute().second())
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .lineLimit(1)
            }

            infoRow(label: L10n.t("操作人")) {
                HStack(spacing: 6) {
                    AuthorTag(
                        author: BranchAuthor(name: commit.authorName, email: commit.authorEmail)
                    )
                    if !commit.authorEmail.isEmpty {
                        Text(verbatim: commit.authorEmail)
                            .font(.system(size: 10))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(commit.authorEmail)
                    }
                }
            }

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            HStack(spacing: 8) {
                metric(
                    title: L10n.t("新增文件"),
                    value: state.statistics?.addedFiles,
                    color: KnotTheme.Colors.nimblePositive
                )
                metric(
                    title: L10n.t("删除文件"),
                    value: state.statistics?.deletedFiles,
                    color: KnotTheme.Colors.nimbleNegative
                )
                metric(
                    title: L10n.t("修改文件"),
                    value: state.statistics?.modifiedFiles,
                    color: KnotTheme.Colors.nimbleGroupOrange
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.7)
        )
    }

    private var bodyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t("提交说明"))
                .font(.system(size: 9.5))
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            Text(verbatim: commitBody)
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.7)
        )
    }

    private func infoRow<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label)
                .font(.system(size: 9.5))
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                .frame(width: 62, alignment: .leading)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metric(title: String, value: Int?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: value.map { String($0) } ?? "—")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(verbatim: title)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            color.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }

    private func errorMessageView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: message)
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(L10n.t("Retry")) {
                model.loadCommitDetail(commit)
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
        }
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
    }

    private var footer: some View {
        HStack {
            Text(L10n.t("根据 Git 提交记录计算"))
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
            Spacer()
            Button(action: onClose) {
                Text(L10n.t("Close"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
        }
    }
}
