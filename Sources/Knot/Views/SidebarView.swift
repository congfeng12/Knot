import GitKit
import SwiftUI

struct SidebarView: View {
    @ObservedObject var model: RepoViewModel

    private var localBranches: [RefInfo] {
        model.snapshot.refs.filter { $0.kind == .branch }
    }

    private var remoteBranches: [RefInfo] {
        model.snapshot.refs.filter { $0.kind == .remoteBranch }
    }

    private var tags: [RefInfo] {
        model.snapshot.refs.filter { $0.kind == .tag }
    }

    var body: some View {
        List {
            Section("仓库") {
                Label(model.repositoryName, systemImage: "shippingbox")
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 11))
                    Text(model.branch.displayName)
                        .font(.system(size: 12))
                        .lineLimit(1)
                    Spacer()
                    if model.branch.ahead > 0 || model.branch.behind > 0 {
                        Text(trackingBadge)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("本地分支") {
                ForEach(localBranches) { branch in
                    branchRow(branch)
                }
            }

            if !remoteBranches.isEmpty {
                Section("远程分支") {
                    ForEach(remoteBranches) { branch in
                        HStack(spacing: 6) {
                            Image(systemName: "cloud")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(branch.shortName)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.vertical, 1)
                    }
                }
            }

            if !tags.isEmpty {
                Section("标签") {
                    ForEach(tags) { tag in
                        HStack(spacing: 6) {
                            Image(systemName: "tag")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(tag.shortName)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.vertical, 1)
                    }
                }
            }

            if !model.snapshot.stashes.isEmpty {
                Section("Stash") {
                    ForEach(model.snapshot.stashes) { stash in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(stash.message)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Text(stash.reference)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .contextMenu {
                            Button("应用并删除（pop）") {
                                Task { await model.applyStash(index: stash.index, pop: true) }
                            }
                            Button("应用（apply）") {
                                Task { await model.applyStash(index: stash.index, pop: false) }
                            }
                            Divider()
                            Button("删除") {
                                Task { await model.dropStash(index: stash.index) }
                            }
                        }
                    }
                }
            }

            if !model.snapshot.remotes.isEmpty {
                Section("远端") {
                    ForEach(model.snapshot.remotes) { remote in
                        HStack(spacing: 6) {
                            Image(systemName: "network")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(remote.name)
                                .font(.system(size: 12))
                            Spacer()
                            Text(remote.fetchURL)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var trackingBadge: String {
        var parts: [String] = []
        if model.branch.ahead > 0 { parts.append("↑\(model.branch.ahead)") }
        if model.branch.behind > 0 { parts.append("↓\(model.branch.behind)") }
        return parts.joined(separator: " ")
    }

    private func branchRow(_ branch: RefInfo) -> some View {
        HStack(spacing: 6) {
            Image(systemName: branch.isHead ? "checkmark" : "arrow.triangle.branch")
                .font(.system(size: 10, weight: branch.isHead ? .bold : .regular))
                .foregroundStyle(branch.isHead ? Color.accentColor : .secondary)
            Text(branch.shortName)
                .font(.system(size: 12, weight: branch.isHead ? .semibold : .regular))
                .lineLimit(1)
            Spacer()
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !branch.isHead else { return }
            Task { await model.checkout(branch: branch.shortName) }
        }
        .contextMenu {
            if !branch.isHead {
                Button("切换到此分支") { Task { await model.checkout(branch: branch.shortName) } }
            }
            Button("删除分支") {
                Task { await model.deleteBranch(name: branch.shortName, force: false) }
            }
            Button("强制删除") {
                Task { await model.deleteBranch(name: branch.shortName, force: true) }
            }
        }
    }
}
