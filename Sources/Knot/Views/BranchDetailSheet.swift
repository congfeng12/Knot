import AppKit
import DesignSystem
import GitKit
import SwiftUI

/// Read-only branch relationship sheet opened from a branch's context menu.
/// It explains where the branch came from and which branches it merged with,
/// using only Git history; nothing here changes the work tree or refs.
struct BranchDetailSheet: View {
    @ObservedObject var model: RepoViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let state = model.branchDetailState {
                content(state)
            } else {
                ProgressView()
                    .frame(width: 520, height: 120)
            }
        }
        .frame(width: 540)
        .background(KnotTheme.Colors.nimbleBackground)
    }

    private func content(_ state: RepoViewModel.BranchDetailState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(state)
            Divider()

            if state.isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.t("正在读取分支关系…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            } else if let error = state.error {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("无法读取分支详情"))
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(verbatim: error)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    Color.red.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            } else if let details = state.details {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        originSection(details)
                        relationshipSection(
                            title: L10n.t("被合并过哪些分支"),
                            subtitle: L10n.t("合并进此分支的直接合并记录"),
                            icon: "arrow.down.to.line",
                            relations: details.mergedIn
                        )
                        relationshipSection(
                            title: L10n.t("合并到过哪些分支"),
                            subtitle: L10n.t("此分支合并进其他分支的直接合并记录"),
                            icon: "arrow.up.to.line",
                            relations: details.mergedInto
                        )
                    }
                    .padding(.bottom, 2)
                }
                .frame(minHeight: 120, maxHeight: 440)
            }

            Divider()
            HStack {
                Text(L10n.t("根据 Git 合并记录计算"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text(L10n.t("Close"))
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }

    private func header(_ state: RepoViewModel.BranchDetailState) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleModified.opacity(0.12))
                    .frame(width: 32, height: 32)
                BranchGlyph(color: KnotTheme.Colors.nimbleModified)
                    .frame(width: 16, height: 16)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(verbatim: state.branchName)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if state.isCurrent {
                        Text(L10n.t("当前分支"))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(KnotTheme.Colors.nimbleModified)
                            .padding(.horizontal, 6)
                            .frame(height: 17)
                            .background(
                                KnotTheme.Colors.nimbleModified.opacity(0.10),
                                in: Capsule()
                            )
                    }
                }

                if let details = state.details {
                    let subject = details.tipSubject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(verbatim: subject.isEmpty
                        ? shortOID(details.tipOID)
                        : "\(shortOID(details.tipOID)) · \(subject)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(L10n.t("读取分支信息"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KnotCircleButtonStyle(diameter: 24))
            .help(L10n.t("Close"))
        }
    }

    /// Origin card. When the branch has a remote counterpart, the remote
    /// lineage is the one people care about (the branch may have been created
    /// on the server), so it is shown first and the local record becomes a
    /// footnote.
    private func originSection(_ details: BranchDetails) -> some View {
        let local = details.origin
        let remote = details.remoteOrigin
        let primary = remote ?? local

        return detailCard(icon: "arrow.triangle.branch", title: L10n.t("从何分支切出")) {
            VStack(alignment: .leading, spacing: 7) {
                // Name the thing being explained first: with a remote
                // counterpart the question is where that remote branch forked
                // from, not where the local copy came from.
                if remote != nil, let upstream = details.upstreamName {
                    labelledName(L10n.t("远端对应分支"), name: upstream)
                } else if let localName = local.branchName {
                    labelledName(L10n.t("本地分支"), name: localName)
                }

                HStack(spacing: 8) {
                    if let branchName = primary.branchName {
                        Text(L10n.tFormat("从 %@ 切出", branchName))
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if primary.confidence == .inferred {
                            badge(L10n.t("推断"), color: KnotTheme.Colors.nimbleGroupOrange)
                        }
                    } else if let oid = primary.commitOID {
                        Text(L10n.tFormat("从提交 %@ 切出", shortOID(oid)))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.t("无法确定创建分支"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)
                }

                if let oid = primary.commitOID {
                    let subject = primary.commitSubject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(verbatim: subject.isEmpty
                        ? shortOID(oid)
                        : "\(shortOID(oid)) · \(subject)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if remote != nil {
                    if primary.confidence == .inferred {
                        Text(L10n.t("根据远端分支合并历史推断，仅供参考"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    if let localName = local.branchName,
                       localName != primary.branchName,
                       localName != remoteLeaf(primary.branchName) {
                        Text(L10n.tFormat("本地记录为从 %@ 切出", localName))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                } else if details.upstreamName != nil {
                    Text(L10n.t("远端对应分支未找到切出点"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                } else if primary.confidence == .inferred {
                    Text(L10n.t("根据提交历史推断，仅供参考"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                } else if primary.confidence == .unknown {
                    Text(L10n.t("Git 未记录该分支的创建来源"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func labelledName(_ label: String, name: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Text(verbatim: name)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    /// `origin/release/1.0` → `release/1.0`, for comparing a remote ref with
    /// the local branch name recorded in the reflog.
    private func remoteLeaf(_ name: String?) -> String? {
        guard let name, let slash = name.firstIndex(of: "/") else { return name }
        return String(name[name.index(after: slash)...])
    }

    private func relationshipSection(
        title: String,
        subtitle: String,
        icon: String,
        relations: [BranchRelation]
    ) -> some View {
        let unique = deduplicated(relations)
        return detailCard(icon: icon, title: title) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(verbatim: subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                    Text(verbatim: "\(unique.count)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(Color.black.opacity(0.05), in: Capsule())
                }

                if unique.isEmpty {
                    Text(L10n.t("没有发现合并记录"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(unique) { relation in
                            HStack(spacing: 7) {
                                BranchGlyph(color: Color(nsColor: .secondaryLabelColor))
                                    .frame(width: 12, height: 12)
                                Text(verbatim: relation.name)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(relation.subject ?? "")
                                Spacer(minLength: 8)
                                if let oid = relation.oid {
                                    Text(verbatim: shortOID(oid))
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .frame(height: 22)
                        }
                    }
                }
            }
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
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .frame(width: 14)
                Text(verbatim: title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.white.opacity(0.72),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.7)
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(color.opacity(0.11), in: Capsule())
    }

    private func deduplicated(_ relations: [BranchRelation]) -> [BranchRelation] {
        var seen: Set<String> = []
        return relations.filter { seen.insert($0.name).inserted }
    }

    private func shortOID(_ oid: String) -> String {
        String(oid.prefix(7))
    }
}
