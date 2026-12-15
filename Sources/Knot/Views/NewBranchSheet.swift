import DesignSystem
import GitKit
import SwiftUI

struct NewBranchSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    /// Explicit choice from the selector. Empty means “use the selected/current
    /// branch”, which keeps the default correct if the sidebar changes while
    /// the sheet is being opened.
    @State private var baseBranch = ""
    @State private var baseSearch = ""
    @State private var isBasePickerPresented = false

    private var model: RepoViewModel? { appModel.viewModel }

    /// Local branches are small enough to sort immediately; remote branches
    /// and tags are searched lazily so a repository with thousands of refs
    /// does not stall the sheet while it is being presented.
    private var localBranches: [RefInfo] {
        guard let model else { return [] }
        return model.snapshot.refs
            .filter { $0.kind == .branch }
            .sorted {
                $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending
            }
    }

    private var currentBranchName: String? {
        localBranches.first(where: \.isHead)?.shortName
    }

    private var hasStartPoints: Bool {
        model?.snapshot.refs.contains {
            $0.kind == .branch || $0.kind == .remoteBranch || $0.kind == .tag
        } ?? false
    }

    private func startPoint(named branchName: String) -> RefInfo? {
        guard !branchName.isEmpty, let model else { return nil }
        if let local = localBranches.first(where: { $0.shortName == branchName }) {
            return local
        }
        return model.snapshot.refs.first {
            ($0.kind == .branch || $0.kind == .remoteBranch || $0.kind == .tag)
                && $0.shortName == branchName
        }
    }

    /// The primary branch selected in the sidebar, falling back to the
    /// checked-out branch and finally the first local branch.
    private var defaultBaseBranch: String? {
        if let selected = model?.selectedBranchName,
           startPoint(named: selected) != nil {
            return selected
        }
        return currentBranchName ?? localBranches.first?.shortName
    }

    private var resolvedBaseBranch: String {
        if startPoint(named: baseBranch) != nil {
            return baseBranch
        }
        return defaultBaseBranch ?? ""
    }

    private var isBaseCurrent: Bool {
        !resolvedBaseBranch.isEmpty && resolvedBaseBranch == currentBranchName
    }

    private var filteredStartPoints: (items: [RefInfo], total: Int) {
        let query = baseSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            var result = localBranches
            if let selected = startPoint(named: resolvedBaseBranch),
               !result.contains(where: { $0.id == selected.id }) {
                result.insert(selected, at: 0)
            }
            return (result, result.count)
        }
        guard let model else { return ([], 0) }
        let matches = model.snapshot.refs.filter { ref in
            guard ref.kind == .branch || ref.kind == .remoteBranch || ref.kind == .tag else {
                return false
            }
            return ref.shortName.localizedCaseInsensitiveContains(query)
        }
        return (Array(matches.prefix(100)), matches.count)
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

                if !hasStartPoints {
                    Text(L10n.t("没有本地分支，将基于 HEAD 创建。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 5)
                } else {
                    HStack(spacing: 7) {
                        BranchGlyph(color: Color(nsColor: .secondaryLabelColor))
                            .frame(width: 15, height: 15)

                        Button {
                            baseSearch = ""
                            isBasePickerPresented = true
                        } label: {
                            HStack(spacing: 6) {
                                Text(verbatim: resolvedBaseBranch.isEmpty
                                    ? L10n.t("选择分支")
                                    : resolvedBaseBranch)
                                    .font(.system(size: 12))
                                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .popover(isPresented: $isBasePickerPresented, arrowEdge: .bottom) {
                            basePickerPopover
                        }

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

    // MARK: - Base picker

    private var basePickerPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                TextField(L10n.t("Search branches and tags"), text: $baseSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
            }
            .padding(.horizontal, 8)
            .frame(height: 27)
            .background(
                KnotTheme.Colors.nimbleCardBackground,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
            )

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let result = filteredStartPoints
                    if result.items.isEmpty {
                        Text(L10n.t(
                            baseSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "No local branches"
                                : "No matching branches"
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 12)
                    } else {
                        ForEach(result.items) { ref in
                            basePickerRow(ref)
                        }
                        if result.total > result.items.count {
                            Text(verbatim: L10n.tFormat(
                                "仅显示前 %d 个匹配项（共 %d 个）",
                                result.items.count,
                                result.total
                            ))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(width: 300, height: 240)
        }
        .padding(10)
        .onChange(of: baseSearch) { _, newValue in
            let query = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, let model else { return }
            let loadedTags = model.snapshot.refs.filter { $0.kind == .tag }.count
            if model.snapshot.tagCount > loadedTags {
                Task { await model.loadAllTags() }
            }
        }
    }

    private func basePickerRow(_ ref: RefInfo) -> some View {
        let isSelected = ref.shortName == resolvedBaseBranch
        return Button {
            baseBranch = ref.shortName
            isBasePickerPresented = false
            baseSearch = ""
        } label: {
            HStack(spacing: 7) {
                BranchGlyph(color: Color(nsColor: .secondaryLabelColor))
                    .frame(width: 12, height: 12)
                Text(verbatim: ref.shortName)
                    .font(.system(size: 12))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if ref.kind == .remoteBranch {
                    pickerBadge(L10n.t("远端"))
                } else if ref.kind == .tag {
                    pickerBadge(L10n.t("Tags"))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? KnotTheme.Colors.nimbleSelection : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pickerBadge(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .frame(height: 16)
            .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
    }

    // MARK: - Actions

    private var canCreate: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if (try? BranchName.validate(name.trimmingCharacters(in: .whitespacesAndNewlines))) == nil {
            return false
        }
        return !hasStartPoints || !resolvedBaseBranch.isEmpty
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
