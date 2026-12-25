import AppKit
import DesignSystem
import GitKit
import SwiftUI

// MARK: - Palette

/// Nimble 0.0.49 light palette for the Changes mode views.
///
/// Feature-level names aliasing the shared Nimble tokens in `DesignSystem`.
/// Values are sampled from Nimble's `Assets.car`; keep new colors there.
// MARK: - Changes list

/// Nimble-style change list: `Unstaged` above `Staged` (a red `Conflicts`
/// section first when present), 40pt section headers and 36pt file rows.
///
/// Every row carries a 17pt selection checkbox, a 17pt status badge, the file
/// name and a hover menu; rows are separated by a dashed 1pt rule and the
/// selected row gets an #ECECEC rounded highlight.
struct ChangesListView: View {
    @ObservedObject var model: RepoViewModel
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    /// Paths waiting for the multi-file discard confirmation dialog. The
    /// checkbox selections themselves live on the per-repository model so
    /// switching tabs/views neither leaks nor drops them.
    @State private var pendingDiscardPaths: [String] = []
    @State private var isConfirmingAbort = false
    @State private var showAIConflictAssist = false

    private var hasChanges: Bool {
        !(model.conflicts.isEmpty && model.stagedEntries.isEmpty && model.unstagedEntries.isEmpty)
    }

    private var checkedUnstaged: Set<String> {
        model.selectedUnstagedPaths
    }

    private var checkedStaged: Set<String> {
        model.selectedStagedPaths
    }

    private var allUnstagedSelected: Bool {
        !model.unstagedEntries.isEmpty
            && model.unstagedEntries.allSatisfy { model.selectedUnstagedPaths.contains($0.path) }
    }

    private var allStagedSelected: Bool {
        !model.stagedEntries.isEmpty
            && model.stagedEntries.allSatisfy { model.selectedStagedPaths.contains($0.path) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !model.operation.isIdle {
                    operationBanner
                }
                if !hasChanges {
                    if model.operation.isIdle {
                        emptyState
                    } else {
                        Spacer(minLength: 80)
                    }
                } else {
                    if !model.conflicts.isEmpty {
                        sectionHeader(
                            title: "Conflicts",
                            count: model.conflicts.count,
                            titleColor: KnotTheme.Colors.nimbleNegative
                        ) {
                            Button {
                                showAIConflictAssist = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(L10n.t("AI 协助"))
                                }
                            }
                            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                            .help(L10n.t("使用 AI 协助解决合并冲突"))
                            .disabled(model.isBusy)
                        }
                        rows(model.conflicts, isStaged: false, selection: .constant([]))
                    }

                    // Nimble lists the work-tree side first.
                    sectionHeader(
                        title: "Unstaged",
                        count: model.unstagedEntries.count,
                        titleColor: KnotTheme.Colors.nimbleTextPrimary
                    ) {
                        selectionControls(
                            isStaged: false,
                            entries: model.unstagedEntries,
                            selectedPaths: checkedUnstaged,
                            allSelected: allUnstagedSelected
                        )
                    }
                    rows(model.unstagedEntries, isStaged: false, selection: $model.selectedUnstagedPaths)

                    if !model.stagedEntries.isEmpty {
                        sectionHeader(
                            title: "Staged",
                            count: model.stagedEntries.count,
                            titleColor: KnotTheme.Colors.nimbleTextPrimary
                        ) {
                            selectionControls(
                                isStaged: true,
                                entries: model.stagedEntries,
                                selectedPaths: checkedStaged,
                                allSelected: allStagedSelected
                            )
                        }
                        rows(model.stagedEntries, isStaged: true, selection: $model.selectedStagedPaths)
                    }
                }
            }
            .padding(.bottom, 8)
        }
        .background(KnotTheme.Colors.nimbleBackground)
        .environment(\.locale, appLocale)
        .sheet(isPresented: $showAIConflictAssist) {
            MergeConflictAssistSheet(model: model)
                .id(model.repositoryURL.path)
        }
        .onAppear {
            pendingDiscardPaths = []
            isConfirmingAbort = false
        }
        .onChange(of: model.branch.displayName) { _, _ in
            model.selectedUnstagedPaths.removeAll()
            model.selectedStagedPaths.removeAll()
        }
        .onChange(of: model.repositoryURL) { _, _ in
            pendingDiscardPaths = []
            isConfirmingAbort = false
        }
        .onChange(of: model.snapshot.statusRevision) { _, _ in
            model.selectedUnstagedPaths.formIntersection(Set(model.unstagedEntries.map(\.path)))
            model.selectedStagedPaths.formIntersection(Set(model.stagedEntries.map(\.path)))
        }
        .confirmationDialog(
            Text(L10n.tFormat("放弃对 %d 个文件的更改？", pendingDiscardPaths.count)),
            isPresented: Binding(
                get: { !pendingDiscardPaths.isEmpty },
                set: { if !$0 { pendingDiscardPaths = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button("Discard changes", role: .destructive) {
                let paths = pendingDiscardPaths
                pendingDiscardPaths = []
                performDiscardSelection(paths)
            }
            Button("Cancel", role: .cancel) {
                pendingDiscardPaths = []
            }
        } message: {
            Text("所选文件的未暂存更改将被丢弃，可在短时间内撤销。")
        }
        .confirmationDialog(
            Text(L10n.t("文件仍包含冲突标记")),
            isPresented: Binding(
                get: { model.conflictMarkerPrompt != nil },
                set: { if !$0 { model.dismissConflictMarkerPrompt() } }
            ),
            titleVisibility: .visible
        ) {
            Button(L10n.t("仍然标记为已解决"), role: .destructive) {
                Task { await model.confirmMarkConflictResolved() }
            }
            Button(L10n.t("取消"), role: .cancel) {
                model.dismissConflictMarkerPrompt()
            }
        } message: {
            Text(model.conflictMarkerPrompt?.message ?? "")
        }
        .confirmationDialog(
            Text(L10n.t("中止当前操作？")),
            isPresented: $isConfirmingAbort,
            titleVisibility: .visible
        ) {
            Button(L10n.t("中止"), role: .destructive) {
                Task { await model.abortOperation() }
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            Text(L10n.t("当前合并/变基进度将被丢弃。"))
        }
    }

    private var operationBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(KnotTheme.Fonts.callout)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
            VStack(alignment: .leading, spacing: 1) {
                Text(operationTitle)
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                if !model.conflicts.isEmpty {
                    Text(L10n.tFormat("剩余 %d 个冲突文件", model.conflicts.count))
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                } else {
                    Text(L10n.t("所有冲突已解决，可以继续"))
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                }
            }
            Spacer(minLength: 4)
            Button(L10n.t("继续")) {
                Task { await model.continueOperation() }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
            .disabled(!model.conflicts.isEmpty || model.isBusy)
            Button(L10n.t("中止"), role: .destructive) {
                isConfirmingAbort = true
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            .disabled(model.isBusy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            KnotTheme.Colors.nimbleNegative.opacity(0.08),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }

    private var operationTitle: String {
        switch model.operation {
        case .merging: return L10n.t("正在合并")
        case .rebasing: return L10n.t("正在变基")
        case .cherryPicking: return L10n.t("正在拣选提交")
        case .reverting: return L10n.t("正在还原提交")
        case .applying: return L10n.t("正在应用补丁")
        case .bisecting: return L10n.t("正在二分查找")
        case .idle: return ""
        }
    }

    @ViewBuilder
    private func rows(
        _ entries: [StatusEntry],
        isStaged: Bool,
        selection: Binding<Set<String>>
    ) -> some View {
        ForEach(entries.indices, id: \.self) { index in
            let entry = entries[index]
            ChangeRow(
                model: model,
                entry: entry,
                isStaged: isStaged,
                isChecked: Binding(
                    get: { selection.wrappedValue.contains(entry.path) },
                    set: { checked in
                        var paths = selection.wrappedValue
                        if checked {
                            paths.insert(entry.path)
                        } else {
                            paths.remove(entry.path)
                        }
                        selection.wrappedValue = paths
                    }
                ),
                showsSeparator: !isStaged && index < entries.count - 1
            )
        }
    }

    // MARK: Section header

    private func sectionHeader<Trailing: View>(
        title: LocalizedStringKey,
        count: Int,
        titleColor: Color,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 7) {
            Text(title)
                .font(KnotTheme.Fonts.calloutSemibold)
                .foregroundStyle(titleColor)
            Text("\(count)")
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    private func selectionControls(
        isStaged: Bool,
        entries: [StatusEntry],
        selectedPaths: Set<String>,
        allSelected: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Text("All")
                .font(KnotTheme.Fonts.bodyMedium)
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)

            Button {
                toggleAll(entries: entries, isStaged: isStaged)
            } label: {
                SelectionCheckbox(isOn: allSelected)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(entries.isEmpty || model.isBusy)
            .help(Text(L10n.t(allSelected ? "Clear selection" : "Select all")))
            .accessibilityLabel(Text("All"))
            .accessibilityValue(Text(L10n.t(allSelected ? "Selected" : "Not selected")))

            Button {
                performBatch(isStaged: isStaged)
            } label: {
                Text(L10n.t(isStaged ? "Unstage" : "Stage"))
                    .lineLimit(1)
            }
            .buttonStyle(
                KnotCapsuleButtonStyle(
                    isStaged ? .secondary : .primary,
                    size: .compact
                )
            )
            .disabled(selectedPaths.isEmpty || model.isBusy)

            if !isStaged, !selectedPaths.isEmpty {
                Button {
                    requestDiscardSelection(selectedPaths.sorted())
                } label: {
                    Text(L10n.t("放弃更改"))
                        .lineLimit(1)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.destructive, size: .compact))
                .disabled(model.isBusy)
                .help(Text(L10n.t("放弃所选文件的未暂存更改")))
            }
        }
    }

    private func requestDiscardSelection(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let confirms = UserDefaults.standard.object(
            forKey: "settings.confirmDiscard"
        ) as? Bool ?? true
        if confirms {
            pendingDiscardPaths = paths
        } else {
            performDiscardSelection(paths)
        }
    }

    private func performDiscardSelection(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        Task { @MainActor in
            if await model.discard(paths: paths) {
                model.selectedUnstagedPaths.subtract(paths)
            }
        }
    }

    private func toggleAll(entries: [StatusEntry], isStaged: Bool) {
        let paths = Set(entries.map(\.path))
        if isStaged {
            model.selectedStagedPaths = model.selectedStagedPaths.isSuperset(of: paths)
                ? model.selectedStagedPaths.subtracting(paths)
                : model.selectedStagedPaths.union(paths)
        } else {
            model.selectedUnstagedPaths = model.selectedUnstagedPaths.isSuperset(of: paths)
                ? model.selectedUnstagedPaths.subtracting(paths)
                : model.selectedUnstagedPaths.union(paths)
        }
    }

    private func performBatch(isStaged: Bool) {
        let paths = isStaged ? checkedStaged.sorted() : checkedUnstaged.sorted()
        guard !paths.isEmpty else { return }
        Task { @MainActor in
            if isStaged {
                if await model.unstage(paths: paths) {
                    model.selectedStagedPaths.subtract(paths)
                }
            } else if await model.stage(paths: paths) {
                model.selectedUnstagedPaths.subtract(paths)
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label {
                Text("No changes")
            } icon: {
                ZStack {
                    Circle()
                        .fill(KnotTheme.Colors.nimbleHoverFill)
                    CheckGlyph(color: .secondary)
                        .frame(width: 18, height: 18)
                }
                .frame(width: 38, height: 38)
            }
        } description: {
            Text("Your working tree is clean.")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

// MARK: - Change row

/// One 36pt file row: staging checkbox, status badge, name and a hover menu.
struct ChangeRow: View {
    @ObservedObject var model: RepoViewModel
    let entry: StatusEntry
    let isStaged: Bool
    /// Two-way binding to the containing section's selection set. Keeping this
    /// as a Binding (instead of a captured Bool) lets SwiftUI re-evaluate the
    /// checkbox in place when another row or the All control changes selection.
    @Binding var isChecked: Bool
    var showsSeparator = true

    @State private var isHovered = false
    @State private var isConfirmingDiscard = false

    private var isSelected: Bool {
        model.selectedPath == entry.path && model.selectedDiffIsStaged == isStaged
    }

    private var fileName: String {
        let name = (entry.path as NSString).lastPathComponent
        if entry.kind == .renamed,
           let original = entry.originalPath,
           !original.isEmpty,
           original != entry.path {
            return "\((original as NSString).lastPathComponent) → \(name)"
        }
        return name
    }

    private var canDiscard: Bool {
        !entry.isStaged && !entry.isConflict
    }

    private var stageTitle: LocalizedStringKey {
        if entry.isConflict { return "Mark as resolved" }
        return entry.isStaged ? "Unstage" : "Stage"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Selection checkbox: choosing files here arms the section's
                // Stage/Unstage button. Conflicts keep the direct resolve action
                // because they are not part of either index-side selection.
                Button {
                    if entry.isConflict {
                        Task { await model.toggleStage(entry) }
                    } else {
                        isChecked.toggle()
                    }
                } label: {
                    if entry.isConflict {
                        StageCheckbox(isOn: entry.isStaged)
                    } else {
                        SelectionCheckbox(isOn: isChecked)
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(model.isBusy)
                .help(Text(L10n.t(entry.isConflict ? "Mark as resolved" : "Select file")))
                .accessibilityLabel(Text(L10n.t(entry.isConflict ? "Mark as resolved" : "Select file")))
                .accessibilityValue(Text(L10n.t(
                    entry.isConflict
                        ? (entry.isStaged ? "Resolved" : "Unresolved")
                        : (isChecked ? "Selected" : "Not selected")
                )))
                .padding(.leading, 16)
                .padding(.trailing, 8)

                // Everything else selects the row.
                HStack(spacing: 0) {
                    FileTypeIcon(path: entry.path)

                    Text(fileName)
                        .font(KnotTheme.Fonts.calloutLargeMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 8)
                        .help(entry.displayPath)

                    ChangeStatusTag(entry: entry, isStaged: isStaged)
                        .padding(.leading, 6)

                    Spacer(minLength: 4)

                    rowMenu
                        .opacity(isHovered ? 1 : 0)
                        .allowsHitTesting(isHovered)
                        .disabled(model.isBusy)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    Task { await model.select(path: entry.path, isStaged: isStaged) }
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text(entry.path))
                .accessibilityValue(Text(L10n.t(isSelected ? "Selected" : "Not selected")))
                .padding(.trailing, 12)
            }
            .frame(height: KnotTheme.Metrics.changeRowHeight)
            .background {
                RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                    .fill(isSelected ? KnotTheme.Colors.nimbleSelection : Color.clear)
                    .padding(.horizontal, 6)
            }
            .onHover { isHovered = $0 }
            .knotHoverAnimation(isHovered)

            if showsSeparator {
                DashedSeparator()
                    .padding(.leading, 44)
                    .padding(.trailing, 8)
            }
        }
        .confirmationDialog(
            Text(L10n.tFormat("放弃对“%@”的更改？", fileName)),
            isPresented: $isConfirmingDiscard,
            titleVisibility: .visible
        ) {
            Button("Discard changes", role: .destructive) {
                Task { await model.discard(entry: entry) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The working tree changes will be deleted and cannot be undone.")
        }
    }

    private var rowMenu: some View {
        Menu {
            if entry.kind == .unmerged {
                Button(L10n.t("保留当前版本")) {
                    Task { await model.resolveConflict(entry: entry, side: .current) }
                }
                Button(L10n.t("保留传入版本")) {
                    Task { await model.resolveConflict(entry: entry, side: .incoming) }
                }
                Button(L10n.t("在编辑器中打开")) {
                    model.openConflictInEditor(path: entry.path)
                }
                Divider()
            }
            Button(stageTitle) {
                Task { await model.toggleStage(entry) }
            }
            if canDiscard {
                Button("Discard changes…", role: .destructive) {
                    let confirms = UserDefaults.standard.object(
                        forKey: "settings.confirmDiscard"
                    ) as? Bool ?? true
                    if confirms {
                        isConfirmingDiscard = true
                    } else {
                        Task { await model.discard(entry: entry) }
                    }
                }
            }
            Divider()
            Button("Reveal in Finder") {
                revealInFinder()
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(KnotTheme.Fonts.calloutLarge)
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
    }

    private func revealInFinder() {
        let url = model.repositoryURL.appendingPathComponent(entry.path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}

// MARK: - Reusable bits

/// 16×16 rounded staging checkbox; Nimble fills it light grey when off and
/// accent blue with a white checkmark when on (no stroke).
struct StageCheckbox: View {
    let isOn: Bool
    var size: CGFloat = 17

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(isOn ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleNeutralFill)
            if isOn {
                CheckGlyph(color: .white)
                    .frame(width: size * 0.86, height: size * 0.86)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Circular selection checkbox used by the file rows and the `All` control.
/// An empty grey ring reads as selectable; a filled blue ring with a check
/// reads as selected. This is deliberately distinct from the square staging
/// badge state used by the commit bar.
struct SelectionCheckbox: View {
    let isOn: Bool
    var size: CGFloat = 17

    var body: some View {
        ZStack {
            Circle()
                .fill(isOn ? KnotTheme.Colors.nimbleModified : Color.clear)
            Circle()
                .strokeBorder(
                    isOn ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextTertiary.opacity(0.55),
                    lineWidth: 1
                )
            if isOn {
                CheckGlyph(color: .white)
                    .frame(width: size * 0.72, height: size * 0.72)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .knotAnimation(KnotMotion.quick, value: isOn)
    }
}

/// 1pt dashed separator, `[2, 3]`, used between change rows.
struct DashedSeparator: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0.5))
                path.addLine(to: CGPoint(x: max(proxy.size.width, 0), y: 0.5))
            }
            .stroke(
                KnotTheme.Colors.nimbleDivider,
                style: StrokeStyle(lineWidth: 1, dash: [2, 3])
            )
        }
        .frame(height: 1)
    }
}

// MARK: - Commit bar

/// Nimble's full-width commit bar: a borderless message editor above the
/// `Push changes` toggle and the `Commit` capsule button.
struct CommitBar: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            messageEditor

            Spacer(minLength: 0)

            HStack(spacing: 18) {
                Spacer(minLength: 8)

                Button {
                    model.pushAfterCommit.toggle()
                } label: {
                    HStack(spacing: 6) {
                        StageCheckbox(isOn: model.pushAfterCommit)
                        Text("Push changes")
                            .font(KnotTheme.Fonts.callout)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                commitButton
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 16)
        .frame(height: KnotTheme.Metrics.commitBarHeight)
        .background(KnotTheme.Colors.nimbleBackground)
    }

    // MARK: Message

    private var messageEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $model.commitMessage)
                .font(KnotTheme.Fonts.callout)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .background(Color.clear)

            if model.commitMessage.isEmpty {
                Text("Commit message")
                    .font(KnotTheme.Fonts.callout)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                    .padding(.leading, 5)
                    .padding(.top, 5)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Commit

    private var commitButton: some View {
        Button {
            Task {
                if model.pushAfterCommit {
                    await model.commitAndPush()
                } else {
                    await model.commit()
                }
            }
        } label: {
            Text("Commit")
        }
        .buttonStyle(KnotCapsuleButtonStyle(.primary, fixedWidth: 64))
        .disabled(!model.canCommit)
        .help(L10n.t(model.pushAfterCommit ? "Commit and push" : "Commit"))
    }
}
