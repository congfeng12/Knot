import AppKit
import DesignSystem
import GitKit
import SwiftUI

/// Read-only tag inspector opened from a tag's context menu. Shows tagger and
/// tag time for annotated tags, a clearly labelled commit-author fallback for
/// lightweight tags, and the local branch inferred from the tagged commit.
struct TagDetailSheet: View {
    @ObservedObject var model: RepoViewModel
    let onClose: () -> Void

    static let contentWidth: CGFloat = 540
    static let contentHeight: CGFloat = 580
    static let compactHeight: CGFloat = 240
    static let errorHeight: CGFloat = 320

    @State private var copiedBranchName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            KnotDivider()

            Group {
                if let state = model.tagDetailState {
                    if state.isLoading {
                        loadingView
                    } else if let error = state.error {
                        errorView(error, tagName: state.tagName)
                    } else if let details = state.details {
                        detailContent(details)
                    } else {
                        loadingView
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            KnotDivider()
            footer
        }
        .padding(20)
        .frame(width: Self.contentWidth, height: Self.contentHeight, alignment: .top)
        .background(KnotTheme.Colors.nimbleBackground)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleModified.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: "tag.fill")
                    .font(KnotTheme.Fonts.titleMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(verbatim: model.tagDetailState?.tagName ?? L10n.t("标签详情"))
                        .font(KnotTheme.Fonts.sheetTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let details = model.tagDetailState?.details {
                        Text(L10n.t(details.isAnnotated ? "附注标签" : "轻量标签"))
                            .font(KnotTheme.Fonts.captionMedium)
                            .foregroundStyle(
                                details.isAnnotated
                                    ? KnotTheme.Colors.nimbleModified
                                    : KnotTheme.Colors.nimbleTextSecondary
                            )
                            .padding(.horizontal, 6)
                            .frame(height: 17)
                            .background(
                                (details.isAnnotated
                                    ? KnotTheme.Colors.nimbleModified.opacity(0.10)
                                    : KnotTheme.Colors.nimbleControlFill),
                                in: Capsule()
                            )
                    }
                }

                subtitle
            }

            Spacer(minLength: 8)
        }
    }

    @ViewBuilder
    private var subtitle: some View {
        if let details = model.tagDetailState?.details {
            let subject = details.targetSubject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Text(verbatim: subject.isEmpty
                ? shortOID(details.targetOID)
                : "\(shortOID(details.targetOID)) · \(subject)")
                .font(KnotTheme.Fonts.smallMono)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        } else if model.tagDetailState?.error != nil {
            Text(L10n.t("无法读取标签详情"))
                .font(KnotTheme.Fonts.small)
                .foregroundStyle(.secondary)
        } else {
            Text(L10n.t("正在读取标签详情…"))
                .font(KnotTheme.Fonts.small)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Loading / Error

    private var loadingView: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailLoadingCard(
                title: L10n.t("正在读取标签详情…"),
                detail: L10n.t("正在读取标签与指向提交")
            )
            Spacer(minLength: 0)
        }
        .transition(.opacity)
    }

    private func errorView(_ error: String, tagName: String) -> some View {
        KnotErrorCard(
            title: L10n.t("无法读取标签详情"),
            message: error,
            retryTitle: L10n.t("Retry")
        ) {
            model.loadTagDetail(tag: tagName)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Details

    private func detailContent(_ details: TagDetails) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                tagInfoSection(details)
                if let message = details.message, !message.isEmpty {
                    messageSection(message)
                }
                targetSection(details)
            }
            .padding(.bottom, 2)
        }
        .transition(.opacity)
    }

    private func tagInfoSection(_ details: TagDetails) -> some View {
        detailCard(icon: "tag", title: L10n.t("标签信息")) {
            VStack(alignment: .leading, spacing: 9) {
                infoRow(label: L10n.t("标签类型")) {
                    Text(L10n.t(details.isAnnotated ? "附注标签" : "轻量标签"))
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                }

                infoRow(label: L10n.t("打标签人")) {
                    if let tagger = details.tagger {
                        AuthorTag(author: tagger)
                    } else if let targetAuthor = details.targetAuthor {
                        HStack(spacing: 6) {
                            AuthorTag(author: targetAuthor)
                            Text(L10n.t("取自提交作者"))
                                .font(KnotTheme.Fonts.caption)
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        Text(L10n.t("未记录"))
                            .font(KnotTheme.Fonts.body)
                            .foregroundStyle(.secondary)
                    }
                }

                infoRow(label: L10n.t("打标签时间")) {
                    if let date = details.taggedAt ?? details.targetDate {
                        HStack(spacing: 6) {
                            Text(date, format: .dateTime
                                .year().month(.abbreviated).day()
                                .hour().minute())
                                .font(KnotTheme.Fonts.smallMono)
                                .foregroundStyle(.secondary)
                            if details.taggedAt == nil {
                                Text(L10n.t("取自提交时间"))
                                    .font(KnotTheme.Fonts.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        Text(L10n.t("未记录"))
                            .font(KnotTheme.Fonts.body)
                            .foregroundStyle(.secondary)
                    }
                }

                infoRow(label: L10n.t("打标签分支")) {
                    if let branchName = details.branchName {
                        HStack(spacing: 6) {
                            BranchGlyph(color: Color(nsColor: .secondaryLabelColor))
                                .frame(width: 12, height: 12)
                            Text(verbatim: branchName)
                                .font(KnotTheme.Fonts.bodyLarge)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(branchName)
                            copyBranchButton(for: branchName)
                            Spacer(minLength: 0)
                        }
                    } else {
                        Text(L10n.t("无法确定"))
                            .font(KnotTheme.Fonts.body)
                            .foregroundStyle(.secondary)
                    }
                }

                if details.branchName != nil {
                    Text(L10n.t("根据标签指向提交推断"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 66)
                }

                if !details.isAnnotated || details.tagger == nil || details.taggedAt == nil {
                    Text(L10n.t("轻量标签没有独立的打标签记录，人员与时间取自标签指向提交。"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func messageSection(_ message: String) -> some View {
        detailCard(icon: "text.quote", title: L10n.t("标签说明")) {
            Text(verbatim: message)
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func targetSection(_ details: TagDetails) -> some View {
        detailCard(icon: "target", title: L10n.t("标签指向")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(verbatim: shortOID(details.targetOID))
                        .font(KnotTheme.Fonts.smallMono)
                        .foregroundStyle(.secondary)
                    if let subject = details.targetSubject,
                       !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(verbatim: subject)
                            .font(KnotTheme.Fonts.bodyLargeMedium)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    if let author = details.targetAuthor {
                        AuthorTag(author: author, compact: true)
                    }
                    if let date = details.targetDate {
                        Text(date, format: .dateTime
                            .year().month(.abbreviated).day()
                            .hour().minute())
                            .font(KnotTheme.Fonts.footnoteMono)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(L10n.t("根据 Git 标签记录读取"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
            Spacer()
            Button(action: onClose) {
                Text(L10n.t("Close"))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Building blocks

    private func infoRow<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label)
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .frame(width: 58, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detailCard<Content: View>(
        icon: String,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(KnotTheme.Fonts.bodySemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .frame(width: 14)
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.bodyLargeSemibold)
            }
            content()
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

    private func copyBranchButton(for name: String) -> some View {
        let copied = copiedBranchName == name
        return Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(name, forType: .string)
            copiedBranchName = name
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if copiedBranchName == name { copiedBranchName = nil }
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(KnotTheme.Fonts.captionMedium)
                .foregroundStyle(
                    copied ? KnotTheme.Colors.nimblePositive : KnotTheme.Colors.nimbleTextTertiary
                )
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t("复制分支名"))
        .accessibilityLabel(Text(L10n.t("复制分支名")))
    }

    private func shortOID(_ oid: String) -> String {
        String(oid.prefix(7))
    }
}
