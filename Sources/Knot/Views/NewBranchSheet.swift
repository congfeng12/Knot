import DesignSystem
import GitKit
import SwiftUI

struct NewBranchSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    /// Explicit choice from the selector stored as the ref's full name so a
    /// tag and a local/remote branch sharing a short name never collide.
    /// Empty means “use the selected/current branch”.
    @State private var baseBranchID = ""
    @State private var isCreating = false
    @State private var baseSearch = ""
    @State private var isBasePickerPresented = false
    @StateObject private var cache = BranchLookupCache()

    private var model: RepoViewModel? { appModel.viewModel }

    /// Local branches are small enough to sort immediately; remote branches
    /// and tags are searched lazily so a repository with thousands of refs
    /// does not stall the sheet while it is being presented.
    private func ensureCache() {
        guard let model else { return }
        cache.prepare(
            snapshot: model.snapshot,
            repositoryPath: model.repositoryURL.path,
            includeTags: true
        )
    }

    private var localBranches: [RefInfo] {
        ensureCache()
        return cache.localBranches
    }

    private var currentBranchName: String? {
        localBranches.first(where: \.isHead)?.shortName
    }

    private var hasStartPoints: Bool {
        ensureCache()
        return !cache.startPointRefs.isEmpty
    }

    /// The primary branch selected in the sidebar, falling back to the
    /// checked-out branch and finally the first local branch.
    private var defaultBaseRef: RefInfo? {
        if let selected = model?.selectedBranchName,
           let ref = localBranches.first(where: { $0.shortName == selected }) {
            return ref
        }
        return localBranches.first(where: \.isHead) ?? localBranches.first
    }

    private var resolvedBaseRef: RefInfo? {
        if !baseBranchID.isEmpty {
            ensureCache()
            if let ref = cache.branch(forID: baseBranchID) {
                return ref
            }
        }
        return defaultBaseRef
    }

    private var resolvedBaseBranch: String {
        resolvedBaseRef?.shortName ?? ""
    }

    private var isBaseCurrent: Bool {
        resolvedBaseRef?.isHead == true
    }

    private var filteredStartPoints: (items: [RefInfo], total: Int) {
        let query = baseSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            var result = localBranches
            if let selected = resolvedBaseRef,
               !result.contains(where: { $0.id == selected.id }) {
                result.insert(selected, at: 0)
            }
            return (result, result.count)
        }
        guard model != nil else { return ([], 0) }
        ensureCache()
        let matches = cache.startPointRefs.filter {
            $0.shortName.localizedCaseInsensitiveContains(query)
        }
        return (Array(matches.prefix(100)), matches.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("新建分支"))
                .font(KnotTheme.Fonts.largeTitle)

            Text(L10n.t("基于所选分支创建并切换到新分支。"))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("分支名称"))
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(.secondary)
                TextField("feature/my-change", text: $name)
                    .knotFieldSurface()
                    .onSubmit { create() }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("创建来源"))
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(.secondary)

                if !hasStartPoints {
                    Text(L10n.t("没有本地分支，将基于 HEAD 创建。"))
                        .font(KnotTheme.Fonts.body)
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
                                    .font(KnotTheme.Fonts.callout)
                                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(KnotTheme.Fonts.microSemibold)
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
                                .font(KnotTheme.Fonts.captionMedium)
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
                        in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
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
        .knotSheetSurface()
        .onAppear {
            if baseBranchID.isEmpty {
                baseBranchID = defaultBaseRef?.id ?? ""
            }
        }
    }

    // MARK: - Base picker

    private var basePickerPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(KnotTheme.Fonts.smallMedium)
                    .foregroundStyle(.tertiary)
                TextField(L10n.t("Search branches and tags"), text: $baseSearch)
                    .textFieldStyle(.plain)
                    .font(KnotTheme.Fonts.bodyLarge)
            }
            .padding(.horizontal, 8)
            .frame(height: 27)
            .background(
                KnotTheme.Colors.nimbleCardBackground,
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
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
                        .font(KnotTheme.Fonts.bodyLarge)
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
                            .font(KnotTheme.Fonts.caption)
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
        let isSelected = ref.id == resolvedBaseRef?.id
        return Button {
            baseBranchID = ref.id
            isBasePickerPresented = false
            baseSearch = ""
        } label: {
            HStack(spacing: 7) {
                BranchGlyph(color: Color(nsColor: .secondaryLabelColor))
                    .frame(width: 12, height: 12)
                Text(verbatim: ref.shortName)
                    .font(KnotTheme.Fonts.callout)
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
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(isSelected ? KnotTheme.Colors.nimbleSelection : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pickerBadge(_ text: String) -> some View {
        Text(verbatim: text)
            .font(KnotTheme.Fonts.microMedium)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .frame(height: 16)
            .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
    }

    // MARK: - Actions

    private var canCreate: Bool {
        guard !isCreating else { return false }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if (try? BranchName.validate(name.trimmingCharacters(in: .whitespacesAndNewlines))) == nil {
            return false
        }
        return !hasStartPoints || resolvedBaseRef != nil
    }

    private func create() {
        let branchName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isCreating, branchName.isEmpty == false, let model, canCreate else { return }
        let base = resolvedBaseRef?.fullName
        isCreating = true
        Task { @MainActor in
            await model.createBranch(name: branchName, startPoint: base)
            isCreating = false
            if model.errorMessage == nil { dismiss() }
        }
    }
}
