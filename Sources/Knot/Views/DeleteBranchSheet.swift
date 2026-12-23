import DesignSystem
import SwiftUI

/// Confirmation for branch deletion. Local branches only need an explicit
/// destructive confirmation; deleting a remote branch also requires typing
/// the exact `remote/branch` name because it affects all collaborators.
struct DeleteBranchSheet: View {
    @ObservedObject var model: RepoViewModel
    let request: RepoViewModel.BranchDeletionRequest

    @Environment(\.dismiss) private var dismiss
    @State private var typedName = ""
    @State private var isDeleting = false
    @State private var errorText = ""
    @State private var forceUnmerged = false
    @FocusState private var isNameFocused: Bool

    private var isRemote: Bool { request.remoteName != nil }
    private var isBatchLocal: Bool { request.isBatchLocal }

    private var title: String {
        if isRemote { return L10n.t("删除远端分支？") }
        if isBatchLocal {
            return L10n.tFormat("删除 %d 个本地分支？", request.localBranchNames.count)
        }
        return L10n.t("删除分支？")
    }

    private var explanation: String {
        if let remote = request.remoteName, let branch = request.remoteBranchName {
            return L10n.tFormat(
                "将从远端“%@”删除分支“%@”。此操作会影响所有协作者，且无法撤销。",
                remote,
                branch
            )
        }
        if isBatchLocal {
            return L10n.tFormat(
                "将删除以下 %d 个本地分支。此操作无法撤销。",
                request.localBranchNames.count
            )
        }
        return L10n.tFormat("将删除本地分支“%@”。此操作无法撤销。", request.targetName)
    }

    private var deleteButtonTitle: String {
        if isRemote { return L10n.t("删除远端分支") }
        if isBatchLocal {
            return L10n.tFormat("删除 %d 个分支", request.localBranchNames.count)
        }
        return L10n.t("删除分支")
    }

    private var canDelete: Bool {
        guard isRemote else { return true }
        return typedName.trimmingCharacters(in: .whitespacesAndNewlines) == request.targetName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(KnotTheme.Fonts.largeTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)

                Text(title)
                    .font(KnotTheme.Fonts.largeTitle)
            }

            Text(explanation)
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !isRemote {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(isOn: $forceUnmerged) {
                        Text(L10n.t("强制删除未合并分支"))
                            .font(KnotTheme.Fonts.bodyMedium)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(isDeleting)

                    Text(L10n.t("尚未合并到当前分支或 upstream 的本地分支将使用强制删除，未合并的提交可能丢失。"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    KnotTheme.Colors.nimbleCardBackground.opacity(0.58),
                    in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                        .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
                )
            }

            if isBatchLocal {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(request.localBranchNames, id: \.self) { name in
                            HStack(spacing: 7) {
                                Image(systemName: "arrow.triangle.branch")
                                    .font(KnotTheme.Fonts.footnoteMedium)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14)
                                Text(verbatim: name)
                                    .font(KnotTheme.Fonts.bodyLargeSemiboldMono)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: 180)
                .background(
                    KnotTheme.Colors.nimbleCardBackground.opacity(0.78),
                    in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                        .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
                )
            } else {
                Text(request.targetName)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        KnotTheme.Colors.nimbleCardBackground.opacity(0.78),
                        in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                            .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
                    )
            }

            if isRemote {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("请输入完整分支名以确认："))
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(.secondary)

                    TextField(request.targetName, text: $typedName)
                        .knotFieldSurface()
                        .focused($isNameFocused)
                        .onSubmit { deleteIfConfirmed() }
                }
            }

            if !errorText.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(errorText)
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 6)
                    IssueReportButton(
                        operation: L10n.t("删除分支"),
                        errorText: errorText,
                        repositoryPath: model.repositoryURL.path,
                        branchName: model.branch.displayName,
                        extraInfo: [
                            "目标分支": request.targetName,
                            "是否远端分支": isRemote ? "是" : "否",
                        ]
                    )
                }
            }

            HStack(spacing: 8) {
                if isDeleting {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button(L10n.t("取消")) { dismiss() }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                    .disabled(isDeleting)

                Button(deleteButtonTitle, role: .destructive) {
                    deleteIfConfirmed()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.destructive))
                .keyboardShortcut(.defaultAction)
                .disabled(!canDelete || isDeleting)
            }
        }
        .padding(20)
        .frame(width: 440)
        .knotSheetSurface()
        .onAppear {
            errorText = ""
            forceUnmerged = false
            if isRemote {
                isNameFocused = true
            }
        }
    }

    private func deleteIfConfirmed() {
        guard canDelete, !isDeleting else { return }
        isDeleting = true
        errorText = ""
        Task {
            let message = await model.confirmBranchDeletion(
                request,
                forceUnmerged: !isRemote && forceUnmerged
            )
            isDeleting = false
            if model.branchDeletionRequest == nil {
                dismiss()
            } else {
                errorText = message ?? model.errorMessage ?? L10n.t("删除分支失败。")
            }
        }
    }
}
