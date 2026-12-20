import DesignSystem
import AppKit
import GitKit
import SwiftUI

/// Nimble's Quick Action palette: a floating search field, scope chips,
/// grouped results and a keyboard-hint footer.
///
/// Commands, local branches and repository files share one list; typing filters
/// across all scopes, and ↑/↓/↩ are handled by the list itself.
struct CommandPaletteView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var shortcutStore: ShortcutStore
    @State private var query = ""
    @State private var scope: PaletteScope = .all
    @State private var selectedID: String?
    @StateObject private var branchCache = BranchLookupCache()
    @FocusState private var focused: Bool

    private enum PaletteScope: String, CaseIterable, Identifiable {
        case all, commands, branches, files
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return L10n.t("All")
            case .commands: return L10n.t("Commands")
            case .branches: return L10n.t("Branches")
            case .files: return L10n.t("Files")
            }
        }
    }

    struct PaletteItem: Identifiable {
        var id: String { "\(title)|\(detail ?? "")" }
        let title: String
        let detail: String?
        let shortcut: String?
        let icon: PaletteIcon
        let run: () -> Void
    }

    enum PaletteIcon {
        case command, branch, file, pull, push, fetch, folder, sparkles

        var systemName: String {
            switch self {
            case .command: return "command"
            case .branch: return "arrow.triangle.branch"
            case .file: return "doc.text"
            case .pull: return "arrow.down"
            case .push: return "arrow.up"
            case .fetch: return "chevron.down.2"
            case .folder: return "folder"
            case .sparkles: return "sparkles"
            }
        }
    }

    private func shortcutLabel(_ action: ShortcutAction) -> String? {
        shortcutStore.shortcut(for: action)?.displayString
    }

    private var commands: [PaletteItem] {
        var items: [PaletteItem] = [
            PaletteItem(title: L10n.t("Refresh repository"), detail: L10n.t("Re-read status, refs and History"), shortcut: shortcutLabel(.refreshRepository), icon: .command) {
                Task { await model.refresh() }
            },
            PaletteItem(title: L10n.t("Fetch all remotes"), detail: "git fetch --all --prune", shortcut: shortcutLabel(.fetch), icon: .fetch) {
                model.startFetch()
            },
            PaletteItem(title: L10n.t("Pull"), detail: "git pull", shortcut: shortcutLabel(.pull), icon: .pull) {
                model.startPull()
            },
            PaletteItem(title: L10n.t("Push"), detail: "git push", shortcut: shortcutLabel(.push), icon: .push) {
                model.startPush()
            },
            PaletteItem(title: L10n.t("Stage all changes"), detail: "git add -A", shortcut: shortcutLabel(.stageAll), icon: .command) {
                Task { await model.stageAll() }
            },
            PaletteItem(title: L10n.t("Unstage all changes"), detail: "git restore --staged", shortcut: shortcutLabel(.unstageAll), icon: .command) {
                Task { await model.unstageAll() }
            },
            PaletteItem(title: L10n.t("Stash all changes"), detail: "git stash push", shortcut: shortcutLabel(.stash), icon: .folder) {
                Task { await model.stashChanges() }
            },
            PaletteItem(title: L10n.t("New branch…"), detail: "git switch -c", shortcut: shortcutLabel(.newBranch), icon: .branch) {
                appModel.showNewBranchSheet = true
            },
            PaletteItem(title: L10n.t("Open repository…"), detail: L10n.t("Choose a local folder"), shortcut: shortcutLabel(.openRepository), icon: .folder) {
                appModel.chooseRepository()
            },
            PaletteItem(title: L10n.t("Clone repository…"), detail: "git clone", shortcut: nil, icon: .folder) {
                appModel.showCloneSheet = true
            },
            PaletteItem(title: L10n.t("Reveal repository in Finder"), detail: nil, shortcut: nil, icon: .folder) {
                NSWorkspace.shared.activateFileViewerSelecting([model.repositoryURL])
            },
        ]

        if !model.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.insert(PaletteItem(title: L10n.t("Commit"), detail: L10n.t("Commit the staged changes"), shortcut: shortcutLabel(.commit), icon: .command) {
                Task { await model.commit() }
            }, at: 0)
        }
        return items
    }

    private var branches: [PaletteItem] {
        branchCache.prepare(
            snapshot: model.snapshot,
            repositoryPath: model.repositoryURL.path
        )
        return branchCache.localBranches.map { ref in
            PaletteItem(
                title: ref.shortName,
                detail: ref.isHead ? L10n.t("Current branch") : L10n.t("Switch to this branch"),
                shortcut: ref.isHead ? "●" : nil,
                icon: .branch
            ) {
                Task { await model.checkout(branch: ref.shortName) }
            }
        }
    }

    private var files: [PaletteItem] {
        model.snapshot.status.entries.prefix(40).map { entry in
            PaletteItem(
                title: (entry.path as NSString).lastPathComponent,
                detail: entry.path,
                shortcut: entry.changeLabel,
                icon: .file
            ) {
                model.section = .changes
                Task { await model.select(path: entry.path, isStaged: entry.isStaged) }
            }
        }
    }

    private var items: [PaletteItem] {
        var pool: [PaletteItem]
        switch scope {
        case .all: pool = commands + branches + files
        case .commands: pool = commands
        case .branches: pool = branches
        case .files: pool = files
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return pool }
        return pool.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || ($0.detail?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    var body: some View {
        let currentItems = items
        VStack(spacing: 0) {
            searchHeader
            Rectangle().fill(KnotTheme.Colors.nimbleDivider).frame(height: 1)
            scopeBar(itemCount: currentItems.count)
            Rectangle().fill(KnotTheme.Colors.nimbleDivider).frame(height: 1)

            if currentItems.isEmpty {
                VStack(spacing: 6) {
                    Text("No matches")
                        .font(KnotTheme.Fonts.titleMedium)
                    Text("Try a command, branch name or path.")
                        .font(KnotTheme.Fonts.bodyLarge)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(currentItems) { item in
                                PaletteRow(item: item, isSelected: selectedID == item.id) {
                                    dismiss()
                                    item.run()
                                }
                                .id(item.id)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selectedID) { _, id in
                        guard let id else { return }
                        KnotMotion.withMotion(KnotMotion.quick) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }

            Rectangle().fill(KnotTheme.Colors.nimbleDivider).frame(height: 1)
            footer
        }
        .frame(width: 600)
        .knotPopoverSurface()
        .onAppear {
            focused = true
            ensureSelection()
        }
        .onChange(of: query) { _, _ in ensureSelection() }
        .onChange(of: scope) { _, _ in ensureSelection() }
        .onMoveCommand { direction in
            switch direction {
            case .up: moveSelection(-1)
            case .down: moveSelection(1)
            default: break
            }
        }
        .onExitCommand { dismiss() }
    }

    // MARK: - Header

    private var searchHeader: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
            TextField("Search commands, branches or files…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($focused)
                .onSubmit { runSelected() }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
            Text("esc")
                .font(KnotTheme.Fonts.captionMedium)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(KnotTheme.Colors.nimbleControlFill, in: RoundedRectangle(cornerRadius: KnotTheme.Radii.micro, style: .continuous))
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private func scopeBar(itemCount: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(PaletteScope.allCases) { item in
                Button {
                    KnotMotion.withMotion(KnotMotion.quick) { scope = item }
                } label: {
                    Text(verbatim: item.title)
                        .font(.system(size: 11, weight: scope == item ? .semibold : .regular))
                        .foregroundStyle(scope == item ? Color.primary : Color.secondary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                                .fill(scope == item ? KnotTheme.Colors.nimbleSelection : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("\(itemCount)")
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.trailing, 4)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Label("Move", systemImage: "arrow.up.arrow.down")
            Label("Run", systemImage: "return")
            Label("Close", systemImage: "xmark")
            Spacer()
            Text("Knot Quick Action")
                .foregroundStyle(.quaternary)
        }
        .font(KnotTheme.Fonts.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .frame(height: 30)
    }

    private func runSelected() {
        let item = items.first { $0.id == selectedID } ?? items.first
        guard let item else { return }
        dismiss()
        item.run()
    }

    private func ensureSelection() {
        if !items.contains(where: { $0.id == selectedID }) {
            selectedID = items.first?.id
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(current + delta, 0), items.count - 1)
        selectedID = items[next].id
    }

    private func dismiss() {
        model.showCommandPalette = false
    }
}

// MARK: - Row

private struct PaletteRow: View {
    let item: CommandPaletteView.PaletteItem
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: item.icon.systemName)
                    .font(KnotTheme.Fonts.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title)
                        .font(KnotTheme.Fonts.calloutLargeMedium)
                    if let detail = item.detail {
                        Text(verbatim: detail)
                            .font(KnotTheme.Fonts.small)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let shortcut = item.shortcut {
                    Text(shortcut)
                        .font(KnotTheme.Fonts.captionMono)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: item.detail == nil ? 30 : 38)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                            ? KnotTheme.Colors.nimbleSelection
                            : (hovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                    )
                    .padding(.horizontal, 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .knotHoverAnimation(hovered)
    }
}
