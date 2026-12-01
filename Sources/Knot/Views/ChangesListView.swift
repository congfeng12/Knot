import AppKit
import DesignSystem
import GitKit
import SwiftUI

// MARK: - Changes list

/// Nimble-style change list.
///
/// Sections (conflicts / staged / unstaged) with a 30pt row per file:
/// a staging checkbox, a colored status badge, the file name and a hover menu.
/// Rows are separated by a dashed 1pt line and use a rounded selection highlight.
struct ChangesListView: View {
    @ObservedObject var model: RepoViewModel

    private var isEmpty: Bool {
        model.conflicts.isEmpty && model.stagedEntries.isEmpty && model.unstagedEntries.isEmpty
    }

    private var sectionTitleColor: Color {
        Color(nsColor: .labelColor).opacity(0.72)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isEmpty {
                    emptyState
                } else {
                    if !model.conflicts.isEmpty {
                        ChangesSectionHeader(
                            title: "冲突",
                            count: model.conflicts.count,
                            tint: KnotTheme.Colors.statusConflict
                        ) {
                            EmptyView()
                        }
                        rows(model.conflicts, isStaged: false)
                    }

                    if !model.stagedEntries.isEmpty {
                        ChangesSectionHeader(
                            title: "已暂存",
                            count: model.stagedEntries.count,
                            tint: sectionTitleColor
                        ) {
                            StageAllControl(isOn: model.allChangesStaged) {
                                Task { await model.toggleAllStaged() }
                            }
                        }
                        rows(model.stagedEntries, isStaged: true)
                    }

                    if !model.unstagedEntries.isEmpty {
                        ChangesSectionHeader(
                            title: "变更",
                            count: model.unstagedEntries.count,
                            tint: sectionTitleColor
                        ) {
                            StageAllControl(isOn: model.allChangesStaged) {
                                Task { await model.toggleAllStaged() }
                            }
                        }
                        rows(model.unstagedEntries, isStaged: false)
                    }
                }
            }
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder
    private func rows(_ entries: [StatusEntry], isStaged: Bool) -> some View {
        ForEach(entries) { entry in
            ChangeRow(
                model: model,
                entry: entry,
                isStaged: isStaged,
                showsSeparator: entry.id != entries.last?.id
            )
        }
    }

    private var emptyState: some View {
        VStack(spacing: 7) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text("工作区是干净的")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(KnotTheme.Colors.secondaryText)
            Text("没有待提交的改动")
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.tertiaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 72)
    }
}

// MARK: - Section header

private struct ChangesSectionHeader<Trailing: View>: View {
    let title: String
    let count: Int
    let tint: Color
    let trailing: Trailing

    init(
        title: String,
        count: Int,
        tint: Color = KnotTheme.Colors.secondaryText,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.count = count
        self.tint = tint
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(KnotTheme.Fonts.sectionHeader)
                .foregroundStyle(tint)
            Text("\(count)")
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.tertiaryText)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

/// "全部" label + checkbox shown on the trailing edge of the staged/changes headers.
private struct StageAllControl: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("全部")
                    .font(.system(size: 11))
                    .foregroundStyle(KnotTheme.Colors.tertiaryText)
                StageCheckbox(isOn: isOn, size: 14)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOn ? "取消暂存全部" : "暂存全部")
    }
}

// MARK: - Row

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

    private var stageTitle: String {
        if entry.isConflict { return "标记为已解决" }
        return entry.isStaged ? "取消暂存" : "暂存"
    }

    private var canDiscard: Bool {
        !entry.isStaged && !entry.isConflict
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Staging checkbox: a plain Button so tapping it never selects the row.
                Button {
                    Task { await model.toggleStage(entry) }
                } label: {
                    StageCheckbox(isOn: entry.isStaged)
                }
                .buttonStyle(.plain)
                .help(stageTitle)
                .padding(.leading, 12)
                .padding(.trailing, 9)

                // Everything else selects the row (the checkbox stays outside this area).
                HStack(spacing: 9) {
                    StatusBadge(label: entry.changeLabel, kind: entry.kind)

                    Text(fileName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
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
                .padding(.trailing, 8)
            }
            .frame(height: KnotTheme.Metrics.changeRowHeight)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? KnotTheme.Colors.rowSelection : Color.clear)
                    .padding(.horizontal, 6)
            )
            .onHover { isHovered = $0 }

            if showsSeparator {
                DashedSeparator()
                    .padding(.leading, 44)
                    .padding(.trailing, 8)
            }
        }
        .confirmationDialog(
            "丢弃“\(fileName)”的更改？",
            isPresented: $isConfirmingDiscard,
            titleVisibility: .visible
        ) {
            Button("丢弃更改", role: .destructive) {
                Task { await model.discard(entry: entry) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("工作区中的改动将被永久删除，且无法撤销。")
        }
    }

    private var rowMenu: some View {
        Menu {
            Button(stageTitle) {
                Task { await model.toggleStage(entry) }
            }
            if canDiscard {
                Button("丢弃更改…", role: .destructive) {
                    isConfirmingDiscard = true
                }
            }
            Divider()
            Button("在 Finder 中显示") {
                revealInFinder()
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 12.5))
                .foregroundStyle(KnotTheme.Colors.secondaryText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多操作")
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

/// 17×17 rounded staging checkbox (accent fill + white checkmark when on).
struct StageCheckbox: View {
    let isOn: Bool
    var size: CGFloat = 17

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(isOn ? KnotTheme.Colors.accent : Color.white)
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .strokeBorder(
                    isOn ? Color.clear : Color(nsColor: .separatorColor),
                    lineWidth: 1.2
                )
            if isOn {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.59, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 18×18 colored status badge (M/A/D/R/!/U) shown in front of each file name.
struct StatusBadge: View {
    let label: String
    let kind: StatusEntry.Kind

    var body: some View {
        Text(label)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(badgeColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var badgeColor: Color {
        switch kind {
        case .untracked:
            return KnotTheme.Colors.statusAdded
        case .unmerged:
            return KnotTheme.Colors.statusConflict
        case .renamed:
            return KnotTheme.Colors.statusRenamed
        case .ignored:
            return .gray
        case .ordinary:
            switch label {
            case "A", "C":
                return KnotTheme.Colors.statusAdded
            case "D":
                return KnotTheme.Colors.statusDeleted
            case "R":
                return KnotTheme.Colors.statusRenamed
            default:
                return KnotTheme.Colors.statusModified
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
                KnotTheme.Colors.divider,
                style: StrokeStyle(lineWidth: 1, dash: [2, 3])
            )
        }
        .frame(height: 1)
    }
}

// MARK: - Commit box

/// Bottom commit composer: message editor, amend toggle and commit actions.
struct CommitBox: View {
    @ObservedObject var model: RepoViewModel

    private var summary: String {
        let staged = model.stagedEntries.count
        let unstaged = model.unstagedEntries.count
        if staged == 0 && unstaged == 0 { return "没有待提交的改动" }
        if staged == 0 { return "\(unstaged) 个未暂存变更" }
        if unstaged == 0 { return "\(staged) 个已暂存变更" }
        return "\(staged) 个已暂存 · \(unstaged) 个未暂存"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("提交信息")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.tertiaryText)
                Spacer(minLength: 8)
                Toggle("修改上次提交", isOn: $model.amendLastCommit)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10.5))
                    .foregroundStyle(KnotTheme.Colors.secondaryText)
            }

            messageEditor

            HStack(spacing: 8) {
                Text(summary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(KnotTheme.Colors.secondaryText)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button {
                    Task { await model.commitAndPush() }
                } label: {
                    Text("提交并推送")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.canCommit)
                .help("提交并推送")

                Button {
                    Task { await model.commit() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("提交")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(KnotTheme.Colors.accent)
                .controlSize(.small)
                .disabled(!model.canCommit)
                .help("提交")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(KnotTheme.Colors.listHighlight.opacity(0.55))
    }

    private var messageEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $model.commitMessage)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(minHeight: 64, maxHeight: 96)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(KnotTheme.Colors.contentBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(KnotTheme.Colors.divider, lineWidth: 1)
                )

            if model.commitMessage.isEmpty {
                Text("描述这次变更…")
                    .font(.system(size: 12))
                    .foregroundStyle(KnotTheme.Colors.tertiaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .allowsHitTesting(false)
            }
        }
    }
}
