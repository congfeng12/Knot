import DesignSystem
import GitKit
import SwiftUI

struct NewBranchSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    /// Explicit choice from the menu. Empty means “use the selected/current
    /// branch”, which keeps the default correct if the sidebar changes while
    /// the sheet is being opened.
    @State private var baseBranch = ""

    private var model: RepoViewModel? { appModel.viewModel }

    private var localBranches: [RefInfo] {
        guard let model else { return [] }
        return model.snapshot.refs
            .filter { $0.kind == .branch }
            .sorted {
                $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending
            }
    }

    /// Branches, remote branches and tags can all be a start point.
    private var startPoints: [RefInfo] {
        guard let model else { return [] }
        return model.snapshot.refs
            .filter { $0.kind == .branch || $0.kind == .remoteBranch || $0.kind == .tag }
            .sorted {
                $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending
            }
    }

    private var currentBranchName: String? {
        localBranches.first(where: \.isHead)?.shortName
    }

    /// The primary branch selected in the sidebar, falling back to the
    /// checked-out branch and finally the first local branch.
    private var defaultBaseBranch: String? {
        if let selected = model?.selectedBranchName,
           startPoints.contains(where: { $0.shortName == selected }) {
            return selected
        }
        return currentBranchName ?? startPoints.first?.shortName
    }

    private var resolvedBaseBranch: String {
        if startPoints.contains(where: { $0.shortName == baseBranch }) {
            return baseBranch
        }
        return defaultBaseBranch ?? ""
    }

    private var baseSelection: Binding<String> {
        Binding(
            get: { resolvedBaseBranch },
            set: { baseBranch = $0 }
        )
    }

    private var isBaseCurrent: Bool {
        !resolvedBaseBranch.isEmpty && resolvedBaseBranch == currentBranchName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("新建分支"))
                .font(.system(size: 16, weight: .semibold))

            Text(L10n.t("基于所选分支创建并切换到新分支。"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("分支名称"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("feature/my-change", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { create() }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("创建来源"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                if startPoints.isEmpty {
                    Text(L10n.t("没有本地分支，将基于 HEAD 创建。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 5)
                } else {
                    HStack(spacing: 7) {
                        BranchGlyph(color: Color(nsColor: .secondaryLabelColor))
                            .frame(width: 15, height: 15)

                        Picker("", selection: baseSelection) {
                            ForEach(startPoints) { branch in
                                Text(branch.shortName)
                                    .tag(branch.shortName)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if isBaseCurrent {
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
                    .padding(.horizontal, 8)
                    .frame(height: 30)
                    .background(
                        KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
                    )
                }
            }

            HStack {
                Spacer()
                Button(L10n.t("取消")) { dismiss() }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("创建")) { create() }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            if baseBranch.isEmpty {
                baseBranch = defaultBaseBranch ?? ""
            }
        }
    }

    private var canCreate: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if (try? BranchName.validate(name.trimmingCharacters(in: .whitespacesAndNewlines))) == nil {
            return false
        }
        return startPoints.isEmpty || !resolvedBaseBranch.isEmpty
    }

    private func create() {
        let branchName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard branchName.isEmpty == false, let model, canCreate else { return }
        let base = resolvedBaseBranch.isEmpty ? nil : resolvedBaseBranch
        Task {
            await model.createBranch(name: branchName, startPoint: base)
            if model.errorMessage == nil { dismiss() }
        }
    }
}
