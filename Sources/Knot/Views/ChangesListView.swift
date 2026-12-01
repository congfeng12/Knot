import AppKit
import GitKit
import SwiftUI

// MARK: - Palette

/// Nimble 0.0.49 light palette for the Changes mode views.
///
/// Kept file-local so these views stay self-contained while the shared palette
/// lands in `DesignSystem`; values are sampled from Nimble's `Assets.car`.
private enum NimblePalette {
    /// Window / content background behind the diff.
    static let background = Color(hex: 0xFAFAFA)
    /// Change list column background.
    static let listBackground = Color.white
    /// Selected change row.
    static let selection = Color(hex: 0xECECEC)
    /// Accent: modified badge, checked boxes, enabled commit button.
    static let accent = Color(hex: 0x005CFF)
    /// Added / positive.
    static let positive = Color(hex: 0x009E66)
    /// Deleted / negative.
    static let negative = Color(hex: 0xD84848)
    /// Untracked.
    static let untracked = Color(hex: 0x9658F0)
    /// Renamed.
    static let renamed = Color(hex: 0x9848ED)
    static let textPrimary = Color(hex: 0x272A2F)
    static let textSecondary = Color(hex: 0x494D53)
    static let textTertiary = Color(hex: 0x878B91)
    /// 1pt rules and card borders.
    static let divider = Color.black.opacity(0.08)
    /// Unchecked checkbox fill — Nimble draws a filled grey square, no stroke.
    static let checkboxFill = Color(hex: 0xE6E6E6)
    /// Disabled commit button fill.
    static let disabledFill = Color(hex: 0xE6E6E6)
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - Changes list

/// Nimble-style change list: `Unstaged` above `Staged` (a red `Conflicts`
/// section first when present), 40pt section headers and 36pt file rows.
///
/// Every row carries a 16pt staging checkbox, a 16pt status badge, the file
/// name and a hover menu; rows are separated by a dashed 1pt rule and the
/// selected row gets an #ECECEC rounded highlight.
struct ChangesListView: View {
    @ObservedObject var model: RepoViewModel

    private var hasChanges: Bool {
        !(model.conflicts.isEmpty && model.stagedEntries.isEmpty && model.unstagedEntries.isEmpty)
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
                        rows(model.conflicts, isStaged: false)
                    }

                    // Nimble lists the work-tree side first.
                    sectionHeader(
                        title: "Unstaged",
                        count: model.unstagedEntries.count,
                        titleColor: NimblePalette.textPrimary
                    ) {
                        allControl(isOn: model.unstagedEntries.isEmpty) {
                            Task { await model.stageAll() }
                        }
                    }
                    rows(model.unstagedEntries, isStaged: false)

                    if !model.stagedEntries.isEmpty {
                        sectionHeader(
                            title: "Staged",
                            count: model.stagedEntries.count,
                            titleColor: NimblePalette.textPrimary
                        ) {
                            allControl(isOn: !model.stagedEntries.isEmpty) {
                                Task { await model.unstageAll() }
                            }
                        }
                        rows(model.stagedEntries, isStaged: true)
                    }
                }
            }
            .padding(.bottom, 8)
        }
        .background(NimblePalette.listBackground)
    }

    @ViewBuilder
    private func rows(_ entries: [StatusEntry], isStaged: Bool) -> some View {
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            ChangeRow(
                model: model,
                entry: entry,
                isStaged: isStaged,
                showsSeparator: !isStaged && index < entries.count - 1
            )
        }
    }

    // MARK: Section header

    private func sectionHeader<Trailing: View>(
        title: String,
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

    private func allControl(isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text("All")
                    .font(.system(size: 11))
                    .foregroundStyle(NimblePalette.textTertiary)
                StageCheckbox(isOn: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "No changes",
            systemImage: "checkmark.circle",
            description: Text("Your working tree is clean.")
        )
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

    private var stageTitle: String {
        if entry.isConflict { return "Mark as resolved" }
        return entry.isStaged ? "Unstage" : "Stage"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Staging checkbox: its own button so it never selects the row.
                Button {
                    Task { await model.toggleStage(entry) }
                } label: {
                    StageCheckbox(isOn: entry.isStaged)
                }
                .buttonStyle(.plain)
                .help(stageTitle)
                .padding(.leading, 16)
                .padding(.trailing, 8)

                // Everything else selects the row.
                HStack(spacing: 0) {
                    StatusBadge(label: entry.changeLabel, kind: entry.kind)

                    Text(fileName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(NimblePalette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 10)
                        .help(entry.displayPath)

                    Spacer(minLength: 4)

                    rowMenu
                        .opacity(isHovered ? 1 : 0)
                        .allowsHitTesting(isHovered)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    Task { await model.select(path: entry.path, isStaged: isStaged) }
                }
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
            "Discard changes to “\(fileName)”?",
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
                    isConfirmingDiscard = true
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
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                .fill(isOn ? NimblePalette.accent : NimblePalette.checkboxFill)
            if isOn {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.56, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 16×16 colored status badge (M/A/D/R/!/U) shown in front of each file name.
struct StatusBadge: View {
    let label: String
    let kind: StatusEntry.Kind
    var size: CGFloat = 16

    var body: some View {
        Text(label)
            .font(.system(size: size * 0.59, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(badgeColor, in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
    }

    private var badgeColor: Color {
        switch kind {
        case .untracked:
            return NimblePalette.untracked
        case .unmerged:
            return NimblePalette.negative
        case .renamed:
            return NimblePalette.renamed
        case .ignored:
            return .gray
        case .ordinary:
            switch label {
            case "A", "C":
                return NimblePalette.positive
            case "D":
                return NimblePalette.negative
            case "R":
                return NimblePalette.renamed
            case "U":
                return NimblePalette.untracked
            default:
                return NimblePalette.accent
            }
        }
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
                .frame(width: 78, height: 38)
                .background(
                    Capsule(style: .continuous)
                        .fill(model.canCommit ? NimblePalette.accent : NimblePalette.disabledFill)
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!model.canCommit)
        .help(pushAfterCommit ? "Commit and push" : "Commit")
    }
}
