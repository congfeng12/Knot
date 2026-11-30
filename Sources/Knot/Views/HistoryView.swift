import RepoKit
import AppKit
import SwiftUI
import GitKit

struct HistoryView: View {
    @ObservedObject var model: RepoViewModel

    private var graphRows: [String: CommitGraphRow] {
        Dictionary(uniqueKeysWithValues: model.snapshot.graph.map { ($0.commit.oid, $0) })
    }

    var body: some View {
        Group {
            if model.snapshot.commits.isEmpty {
                ContentUnavailableView(
                    "还没有提交",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("提交之后历史会显示在这里。")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.snapshot.commits) { commit in
                            row(for: commit)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func row(for commit: Commit) -> some View {
        let graphRow = graphRows[commit.oid]
        let isSelected = model.selectedCommit?.oid == commit.oid
        return HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(0..<max(graphRow?.laneCount ?? 1, 1), id: \.self) { lane in
                    Circle()
                        .fill(lane == graphRow?.lane ? laneColor(graphRow?.lane ?? 0) : Color.clear)
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 26, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(commit.subject.isEmpty ? "(无提交信息)" : commit.subject)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if commit.isMerge {
                        Text("merge")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 3))
                    }
                    ForEach(commit.decorations.prefix(2), id: \.self) { decoration in
                        Text(decoration)
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                Text("\(commit.shortOID) · \(commit.authorName)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text(Self.relativeFormatter.localizedString(for: commit.authorDate, relativeTo: Date()))
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4.5)
        .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await model.selectCommit(commit) }
        }
        .contextMenu {
            Button("复制 SHA") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(commit.oid, forType: .string)
            }
            Divider()
            Menu("重置到此提交") {
                ForEach(ResetMode.allCases, id: \.self) { mode in
                    Button(mode.displayName) {
                        Task { await model.reset(to: commit, mode: mode) }
                    }
                }
            }
        }
    }

    private func laneColor(_ lane: Int) -> Color {
        let palette: [Color] = [.blue, .purple, .orange, .green, .pink, .teal, .indigo]
        return palette[abs(lane) % palette.count]
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()
}
