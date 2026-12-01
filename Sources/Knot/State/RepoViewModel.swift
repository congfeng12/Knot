import Foundation
import GitKit
import RepoKit
import SwiftUI

/// Per-repository UI state: snapshot, selection, diff loading and user actions.
@MainActor
final class RepoViewModel: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case changes
        case history

        var id: String { rawValue }
        var title: String {
            switch self {
            case .changes: return "变更"
            case .history: return "历史"
            }
        }
    }

    enum DiffLayout: String, CaseIterable {
        case unified
        case sideBySide
    }

    let session: RepoSession

    @Published private(set) var snapshot: RepoSnapshot = .empty
    @Published var section: Section = .changes
    @Published var selectedPath: String?
    @Published var selectedDiff: FileDiff?
    @Published var selectedDiffIsStaged = false
    @Published var selectedCommit: Commit?
    @Published var commitDetailDiffs: [FileDiff] = []
    @Published var commitMessage = ""
    @Published var amendLastCommit = false
    @Published var isBusy = false
    @Published var errorMessage: String?
    @Published var showCommandPalette = false
    @Published var operationMessage: String?
    @Published var diffLayout: DiffLayout = .unified
    @Published var showWholeFile = false
    /// Sidebar branch selection (single click); checkout happens on double click.
    @Published var selectedBranchName: String?

    init(session: RepoSession) {
        self.session = session
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "settings.showWholeFile") {
            showWholeFile = true
        }
        if defaults.bool(forKey: "settings.sideBySide") {
            diffLayout = .sideBySide
        }
    }

    var repositoryName: String { session.repository.displayName }
    var repositoryURL: URL { session.repository.rootURL }
    var branch: BranchInfo { snapshot.status.branch }
    var stagedEntries: [StatusEntry] { snapshot.status.staged }
    var unstagedEntries: [StatusEntry] { snapshot.status.unstaged }
    var conflicts: [StatusEntry] { snapshot.status.conflicts }
    var operation: OperationState { snapshot.operation }
    var canCommit: Bool { !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !stagedEntries.isEmpty }

    // MARK: - Refresh

    func refresh(showError: Bool = true) async {
        do {
            let refreshed = try await session.refresh()
            snapshot = refreshed
            reconcileBranchSelection()
            if let path = selectedPath {
                await loadDiff(path: path, isStaged: selectedDiffIsStaged)
            }
            if let commit = selectedCommit {
                await loadCommit(commit)
            }
        } catch {
            if showError { errorMessage = error.localizedDescription }
        }
    }

    // MARK: - Selection

    func select(path: String, isStaged: Bool) async {
        selectedPath = path
        selectedDiffIsStaged = isStaged
        selectedCommit = nil
        commitDetailDiffs = []
        await loadDiff(path: path, isStaged: isStaged)
    }

    func selectCommit(_ commit: Commit) async {
        selectedCommit = commit
        selectedDiff = nil
        selectedPath = nil
        await loadCommit(commit)
    }

    private func loadDiff(path: String, isStaged: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let entry = snapshot.status.entries.first { $0.path == path }
            let repository = session.repository
            let contextLines = showWholeFile ? 100_000 : 3
            if let entry, entry.kind == .untracked {
                selectedDiff = try await repository.diffUntracked(file: path)
            } else if isStaged {
                selectedDiff = try await repository.diffStaged(path: path, contextLines: contextLines).first
            } else {
                selectedDiff = try await repository.diffWorkingTree(path: path, contextLines: contextLines).first
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadCommit(_ commit: Commit) async {
        isBusy = true
        defer { isBusy = false }
        do {
            commitDetailDiffs = try await session.repository.diff(commit: commit.oid)
        } catch {
            commitDetailDiffs = []
        }
    }

    // MARK: - Branch selection

    func selectBranch(_ name: String) {
        selectedBranchName = name
    }

    private func reconcileBranchSelection() {
        let localNames = snapshot.refs.filter { $0.kind == .branch }.map(\.shortName)
        if let selectedBranchName, localNames.contains(selectedBranchName) { return }
        selectedBranchName = snapshot.status.branch.headline
    }

    // MARK: - Staging from checkboxes

    var allChangesStaged: Bool {
        !stagedEntries.isEmpty && unstagedEntries.isEmpty
    }

    func toggleStage(_ entry: StatusEntry) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let refreshed = entry.isStaged
                ? try await session.unstage(paths: [entry.path])
                : try await session.stage(paths: [entry.path])
            snapshot = refreshed
            reconcileBranchSelection()
            if selectedPath == entry.path {
                selectedDiffIsStaged = !entry.isStaged
                await loadDiff(path: entry.path, isStaged: !entry.isStaged)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func discardAllChanges() async {
        let paths = unstagedEntries.map(\.path)
        guard !paths.isEmpty else { return }
        await perform { try await session.discard(paths: paths) }
        selectedDiff = nil
        selectedPath = nil
    }

    func toggleAllStaged() async {
        if allChangesStaged {
            await unstageAll()
        } else {
            await stageAll()
        }
    }

    func discard(entry: StatusEntry) async {
        isBusy = true
        defer { isBusy = false }
        do {
            snapshot = try await session.discard(paths: [entry.path])
            reconcileBranchSelection()
            if selectedPath == entry.path {
                selectedDiff = nil
                selectedPath = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Diff presentation

    func toggleDiffLayout() {
        diffLayout = diffLayout == .unified ? .sideBySide : .unified
    }

    func toggleWholeFile() async {
        showWholeFile.toggle()
        if let path = selectedPath {
            await loadDiff(path: path, isStaged: selectedDiffIsStaged)
        }
    }

    // MARK: - File / hunk actions

    func stageSelected() async {
        guard let path = selectedPath else { return }
        await perform { try await session.stage(paths: [path]) }
        await select(path: path, isStaged: true)
    }

    func unstageSelected() async {
        guard let path = selectedPath else { return }
        await perform { try await session.unstage(paths: [path]) }
        await select(path: path, isStaged: false)
    }

    func discardSelected() async {
        guard let path = selectedPath else { return }
        await perform { try await session.discard(paths: [path]) }
        selectedDiff = nil
        selectedPath = nil
    }

    func stageAll() async {
        let paths = unstagedEntries.map(\.path)
        guard !paths.isEmpty else { return }
        await perform { try await session.stage(paths: paths) }
    }

    func unstageAll() async {
        let paths = stagedEntries.map(\.path)
        guard !paths.isEmpty else { return }
        await perform { try await session.unstage(paths: paths) }
    }

    func stage(hunk: DiffHunk, in file: FileDiff) async {
        guard !selectedDiffIsStaged else { return }
        await perform { try await session.stage(hunk: hunk, in: file) }
        if let path = selectedPath { await loadDiff(path: path, isStaged: false) }
    }

    func unstage(hunk: DiffHunk, in file: FileDiff) async {
        guard selectedDiffIsStaged else { return }
        await perform { try await session.unstage(hunk: hunk, in: file) }
        if let path = selectedPath { await loadDiff(path: path, isStaged: true) }
    }

    func discard(hunk: DiffHunk, in file: FileDiff) async {
        guard !selectedDiffIsStaged else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await session.repository.discard(hunk: hunk, in: file)
            snapshot = try await session.refresh()
            if let path = selectedPath {
                await loadDiff(path: path, isStaged: false)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Commit / sync / branches

    func commit() async {
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            snapshot = try await session.commit(message: message, amend: amendLastCommit)
            commitMessage = ""
            amendLastCommit = false
            selectedDiff = nil
            selectedPath = nil
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func commitAndPush() async {
        await commit()
        await push()
    }

    func fetch() async {
        await perform { try await session.fetch() }
    }

    func pull() async {
        await perform { try await session.pull() }
    }

    func push() async {
        await perform { try await session.push() }
    }

    func checkout(branch name: String) async {
        await perform { try await session.checkout(branch: name) }
        selectedDiff = nil
        selectedPath = nil
    }

    func createBranch(name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        await perform { try await session.createBranch(name: name, checkout: true) }
    }

    func deleteBranch(name: String, force: Bool) async {
        await perform { try await session.deleteBranch(name: name, force: force) }
    }

    func stashChanges() async {
        await perform { try await session.stash(message: "WIP \(Date().formatted(date: .abbreviated, time: .shortened))") }
    }

    func applyStash(index: Int, pop: Bool = true) async {
        await perform { try await session.applyStash(index: index, pop: pop) }
    }

    func dropStash(index: Int) async {
        await perform { try await session.dropStash(index: index) }
    }

    func reset(to commit: Commit, mode: ResetMode) async {
        await perform { try await session.reset(to: commit.oid, mode: mode) }
    }

    // MARK: - Helpers

    private func perform(_ operation: () async throws -> RepoSnapshot) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let refreshed = try await operation()
            snapshot = refreshed
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
