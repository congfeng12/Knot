import AppKit
import DesignSystem
import GitKit
import SwiftUI

/// Branch-only sidebar matching Nimble: local branches grouped into a
/// `/`-separated folder tree, no section chrome for a single worktree.
///
/// Single click selects (highlight), double click checks out. Remote-only
/// branches are intentionally never rendered.
struct SidebarView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel

    /// Branch tree folders the user collapsed. Nimble starts with folders collapsed.
    @State private var collapsedFolders: Set<String> = []
    @State private var didPrepareFolders = false

    private var localBranches: [RefInfo] {
        model.snapshot.refs.filter { $0.kind == .branch }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if localBranches.isEmpty {
                    emptyHint("No local branches")
                } else {
                    BranchTreeView(model: model, collapsedFolders: $collapsedFolders)
                }
            }
            .padding(.bottom, 12)
        }
        .background(Color(red: 0.929, green: 0.929, blue: 0.922))
        .overlay(alignment: .topTrailing) {
            Button {
                NotificationCenter.default.post(name: .knotToggleSidebar, object: nil)
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.85), in: Circle())
                    .overlay(Circle().stroke(Color.black.opacity(0.08), lineWidth: 0.5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Hide Sidebar")
            .padding(.top, 6)
            .padding(.trailing, 8)
        }
        .onAppear {
            guard !didPrepareFolders else { return }
            didPrepareFolders = true
            collapsedFolders = BranchTreeBuilder.folderIDs(from: localBranches)
        }
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 16)
            .padding(.top, 10)
    }
}

// MARK: - Row highlight

extension View {
    /// Full-width rounded row background used by the sidebar tree.
    func sidebarRowHighlight(
        depth: Int,
        height: CGFloat,
        isSelected: Bool = false,
        isHovered: Bool = false
    ) -> some View {
        self
            .padding(.leading, CGFloat(depth) * 14 + 8)
            .padding(.trailing, 8)
            .frame(height: height)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isSelected
                            ? Color(red: 0.851, green: 0.851, blue: 0.847)
                            : (isHovered ? Color.black.opacity(0.04) : Color.clear)
                    )
                    .padding(.horizontal, 5)
            }
            .contentShape(Rectangle())
    }
}
