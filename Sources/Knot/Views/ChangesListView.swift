import AppKit
import DesignSystem
import GitKit
import SwiftUI

// MARK: - Palette

/// Nimble 0.0.49 light palette for the Changes mode views.
///
/// Feature-level names aliasing the shared Nimble tokens in `DesignSystem`.
/// Values are sampled from Nimble's `Assets.car`; keep new colors there.
private enum NimblePalette {
    /// Window / content background behind the diff.
    static let background = KnotTheme.Colors.nimbleBackground
    static let listBackground = KnotTheme.Colors.contentBackground
    static let selection = KnotTheme.Colors.nimbleListHighlight
    static let accent = KnotTheme.Colors.nimbleModified
    static let buttonFill = KnotTheme.Colors.actionPrimary
    static let positive = KnotTheme.Colors.nimblePositive
    static let negative = KnotTheme.Colors.nimbleNegative
    static let untracked = KnotTheme.Colors.nimbleUntracked
    static let renamed = KnotTheme.Colors.nimbleRenamed
    static let textPrimary = KnotTheme.Colors.nimbleTextPrimary
    static let textSecondary = KnotTheme.Colors.nimbleTextSecondary
    static let textTertiary = KnotTheme.Colors.nimbleTextTertiary
    static let divider = KnotTheme.Colors.nimbleDivider
    static let checkboxFill = KnotTheme.Colors.nimbleNeutralFill
    static let disabledFill = KnotTheme.Colors.nimbleNeutralFill
}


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

    /// Checkbox selections are separate from the diff selection: the checkbox
    /// chooses files for the Stage / Unstage buttons, while clicking the row
    /// opens the diff. Keeping one set per section avoids a path that has both
    /// index and work-tree changes being acted on twice.
    @State private var selectedUnstaged: Set<String> = []
    @State private var selectedStaged: Set<String> = []
    /// Paths waiting for the multi-file discard confirmation dialog.
    @State private var pendingDiscardPaths: [String] = []

    private var hasChanges: Bool {
        !(model.conflicts.isEmpty && model.stagedEntries.isEmpty && model.unstagedEntries.isEmpty)
    }

    private var checkedUnstaged: Set<String> {
        selectedUnstaged.intersection(Set(model.unstagedEntries.map(\.path)))
    }

    private var checkedStaged: Set<String> {
        selectedStaged.intersection(Set(model.stagedEntries.map(\.path)))
    }

    private var allUnstagedSelected: Bool {
        !model.unstagedEntries.isEmpty
            && model.unstagedEntries.allSatisfy { selectedUnstaged.contains($0.path) }
    }

    private var allStagedSelected: Bool {
        !model.stagedEntries.isEmpty
            && model.stagedEntries.allSatisfy { selectedStaged.contains($0.path) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !hasChanges {
                    emptyState
                } else {
                    if !model.conflicts.isEmpty {
                        sectionHeader(
                            title: "Conflicts",
                            count: model.conflicts.count,
                            titleColor: NimblePalette.negative
                        ) {
                            EmptyView()
                        }
                        rows(model.conflicts, isStaged: false, selection: .constant([]))
                    }

                    // Nimble lists the work-tree side first.
                    sectionHeader(
                        title: "Unstaged",
                        count: model.unstagedEntries.count,
                        titleColor: NimblePalette.textPrimary
                    ) {
                        selectionControls(
                            isStaged: false,
                            entries: model.unstagedEntries,
                            selectedPaths: checkedUnstaged,
                            allSelected: allUnstagedSelected
                        )
                    }
                    rows(model.unstagedEntries, isStaged: false, selection: $selectedUnstaged)

                    if !model.stagedEntries.isEmpty {
                        sectionHeader(
                            title: "Staged",
                            count: model.stagedEntries.count,
                            titleColor: NimblePalette.textPrimary
                        ) {
                            selectionControls(
                                isStaged: true,
                                entries: model.stagedEntries,
                                selectedPaths: checkedStaged,
                                allSelected: allStagedSelected
                            )
                        }
                        rows(model.stagedEntries, isStaged: true, selection: $selectedStaged)
                    }
                }
            }
            .padding(.bottom, 8)
        }
        .background(NimblePalette.listBackground)
        .environment(\.locale, appLocale)
        .onChange(of: model.branch.displayName) { _, _ in
            selectedUnstaged.removeAll()
            selectedStaged.removeAll()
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
            Text("所选文件的未暂存更改将被丢弃，且无法撤销。")
        }
    }

    @ViewBuilder
    private func rows(
        _ entries: [StatusEntry],
        isStaged: Bool,
        selection: Binding<Set<String>>
    ) -> some View {
        ForEach(Array(entries.enumerated()), id: \.element) { index, entry in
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
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(titleColor)
            Text("\(count)")
                .font(.system(size: 11))
                .foregroundStyle(NimblePalette.textTertiary)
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
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(NimblePalette.textSecondary)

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

            if !isStaged, selectedPaths.count > 1 {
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
                selectedUnstaged.subtract(paths)
            }
        }
    }

    private func toggleAll(entries: [StatusEntry], isStaged: Bool) {
        let paths = Set(entries.map(\.path))
        if isStaged {
            selectedStaged = selectedStaged.isSuperset(of: paths)
                ? selectedStaged.subtracting(paths)
                : selectedStaged.union(paths)
        } else {
            selectedUnstaged = selectedUnstaged.isSuperset(of: paths)
                ? selectedUnstaged.subtracting(paths)
                : selectedUnstaged.union(paths)
        }
    }

    private func performBatch(isStaged: Bool) {
        let paths = isStaged ? checkedStaged.sorted() : checkedUnstaged.sorted()
        guard !paths.isEmpty else { return }
        Task { @MainActor in
            if isStaged {
                if await model.unstage(paths: paths) {
                    selectedStaged.subtract(paths)
                }
            } else if await model.stage(paths: paths) {
                selectedUnstaged.subtract(paths)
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
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(NimblePalette.textPrimary)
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
            .frame(height: 36)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? NimblePalette.selection : Color.clear)
                    .padding(.horizontal, 6)
            }
            .onHover { isHovered = $0 }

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
                .font(.system(size: 12.5))
                .foregroundStyle(NimblePalette.textSecondary)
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
                .fill(isOn ? NimblePalette.accent : NimblePalette.checkboxFill)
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
                .fill(isOn ? NimblePalette.accent : Color.clear)
            Circle()
                .strokeBorder(
                    isOn ? NimblePalette.accent : NimblePalette.textTertiary.opacity(0.55),
                    lineWidth: 1
                )
            if isOn {
                CheckGlyph(color: .white)
                    .frame(width: size * 0.72, height: size * 0.72)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.10), value: isOn)
    }
}

/// File-type icon resolved from the path extension: each family gets its own
/// glyph and tint so a glance tells Swift from Java, JSON from Markdown, etc.
struct FileTypeIcon: View {
    let path: String
    var size: CGFloat = 17

    private var extensionName: String {
        (path as NSString).pathExtension.lowercased()
    }

    private var fileName: String {
        (path as NSString).lastPathComponent.lowercased()
    }

    private var style: (symbol: String, color: Color) {
        switch extensionName {
        case "swift":
            return ("swift", Color(red: 0.93, green: 0.42, blue: 0.20))
        case "java", "kt", "kts", "groovy", "scala":
            return ("cup.and.saucer.fill", Color(red: 0.72, green: 0.42, blue: 0.20))
        case "js", "jsx", "mjs", "cjs":
            return ("curlybraces", Color(red: 0.82, green: 0.62, blue: 0.08))
        case "ts", "tsx":
            return ("curlybraces.square", Color(red: 0.16, green: 0.46, blue: 0.80))
        case "json":
            return ("curlybraces.square", Color(red: 0.16, green: 0.52, blue: 0.36))
        case "md", "markdown", "rst":
            return ("doc.text", Color(red: 0.18, green: 0.46, blue: 0.78))
        case "txt", "text", "log":
            return ("text.alignleft", Color(nsColor: .secondaryLabelColor))
        case "strings", "xml", "plist", "yaml", "yml", "toml", "ini", "cfg",
             "conf", "properties", "env":
            return ("list.bullet.indent", Color(red: 0.48, green: 0.50, blue: 0.56))
        case "html", "htm", "css", "scss", "sass", "less", "vue", "svelte":
            return ("globe", Color(red: 0.84, green: 0.34, blue: 0.20))
        case "py", "rb", "php", "go", "rs", "c", "cc", "cpp", "cxx", "h",
             "hpp", "m", "mm", "cs", "dart", "lua", "pl":
            return ("chevron.left.forwardslash.chevron.right", Color(red: 0.50, green: 0.32, blue: 0.72))
        case "sh", "bash", "zsh", "fish", "ps1":
            return ("terminal", Color(red: 0.16, green: 0.52, blue: 0.30))
        case "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif",
             "heic", "ico", "icns", "svg":
            return ("photo", Color(red: 0.10, green: 0.56, blue: 0.62))
        case "pdf":
            return ("doc.richtext", Color(red: 0.78, green: 0.22, blue: 0.22))
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar":
            return ("archivebox", Color(red: 0.64, green: 0.42, blue: 0.18))
        case "lock":
            return ("lock", Color(nsColor: .secondaryLabelColor))
        case "xcodeproj", "xcworkspace", "pbxproj", "xcconfig", "entitlements":
            return ("hammer", Color(red: 0.22, green: 0.44, blue: 0.80))
        case "gradle", "mvn":
            return ("shippingbox.fill", Color(red: 0.36, green: 0.46, blue: 0.26))
        case "mp3", "wav", "flac", "aac", "m4a":
            return ("play.rectangle", Color(red: 0.55, green: 0.30, blue: 0.66))
        default:
            if fileName == "dockerfile" || fileName == "makefile" || fileName.hasPrefix(".git") {
                return ("wrench.and.screwdriver", Color(nsColor: .secondaryLabelColor))
            }
            return ("doc", Color(nsColor: .secondaryLabelColor))
        }
    }

    var body: some View {
        Image(systemName: style.symbol)
            .font(.system(size: size * 0.72, weight: .medium))
            .foregroundStyle(style.color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Text tag shown after the file name, spelling out whether the row is a new,
/// deleted, modified (or renamed/conflicting) file.
struct ChangeStatusTag: View {
    let entry: StatusEntry
    /// Which side of the index this row belongs to, so an `AM` file shows
    /// “新增” in Staged and “修改” in Unstaged.
    let isStaged: Bool

    private var statusCode: Character {
        if entry.kind == .unmerged { return "!" }
        if entry.kind == .untracked { return "A" }
        let raw = isStaged ? entry.indexStatus : entry.workTreeStatus
        switch raw {
        case "A": return "A"
        case "D": return "D"
        case "R": return "R"
        case "C": return "C"
        default: return "M"
        }
    }

    private var status: (title: String, color: Color) {
        switch statusCode {
        case "A", "C":
            return (L10n.t("新增"), NimblePalette.positive)
        case "D":
            return (L10n.t("删除"), NimblePalette.negative)
        case "R":
            return (L10n.t("重命名"), NimblePalette.renamed)
        case "!":
            return (L10n.t("冲突"), NimblePalette.negative)
        default:
            return (L10n.t("修改"), NimblePalette.accent)
        }
    }

    var body: some View {
        FileChangeTag(title: status.title, color: status.color)
    }
}

/// Shared text tag marking a file as added/deleted/modified/renamed. Reused by
/// both the Changes list and the commit-details file list so every file row
/// speaks the same visual language.
struct FileChangeTag: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(color.opacity(0.10)))
            .overlay(Capsule().strokeBorder(color.opacity(0.16), lineWidth: 0.5))
            .accessibilityLabel(Text(title))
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
                NimblePalette.divider,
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

    @State private var pushAfterCommit = false
    @State private var isCommitHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            messageEditor

            Spacer(minLength: 0)

            HStack(spacing: 18) {
                Spacer(minLength: 8)

                Button {
                    pushAfterCommit.toggle()
                } label: {
                    HStack(spacing: 6) {
                        StageCheckbox(isOn: pushAfterCommit)
                        Text("Push changes")
                            .font(.system(size: 12))
                            .foregroundStyle(NimblePalette.textSecondary)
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
        .frame(height: 100)
        .background(NimblePalette.listBackground)
    }

    // MARK: Message

    private var messageEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $model.commitMessage)
                .font(.system(size: 12))
                .foregroundStyle(NimblePalette.textPrimary)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .background(Color.clear)

            if model.commitMessage.isEmpty {
                Text("Commit message")
                    .font(.system(size: 12))
                    .foregroundStyle(NimblePalette.textTertiary)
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
                if pushAfterCommit {
                    await model.commitAndPush()
                } else {
                    await model.commit()
                }
            }
        } label: {
            Text("Commit")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(model.canCommit ? Color.white : NimblePalette.textTertiary)
                .frame(width: 64, height: 28)
                .background(
                    Capsule()
                        .fill(
                            model.canCommit
                                ? (isCommitHovered ? NimblePalette.buttonFill.opacity(0.88) : NimblePalette.buttonFill)
                                : NimblePalette.disabledFill
                        )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(NimbleCommitPressStyle())
        .onHover { isCommitHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isCommitHovered)
        .disabled(!model.canCommit)
        .help(pushAfterCommit ? "Commit and push" : "Commit")
    }
}


/// Small press/scale effect for the primary commit capsule.
private struct NimbleCommitPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}
