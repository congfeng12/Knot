import AppKit
import DesignSystem
import GitKit
import RepoKit
import SwiftUI

/// Nimble-style commit history.
///
/// Every row is a fixed 46pt band composed of a lane graph gutter (drawn with
/// `Canvas` from the `CommitGraphRow` ports), a round author avatar and a
/// two-line summary: subject with up to two ref capsules, then
/// `short sha · author · relative date`.
struct HistoryView: View {
    @ObservedObject var model: RepoViewModel

    private enum Metrics {
        static let rowHeight = KnotTheme.Metrics.historyRowHeight
        static let laneWidth = KnotTheme.Metrics.graphLaneWidth
        /// Horizontal breathing room around the lane columns (9pt each side).
        static let gutterPadding: CGFloat = 9
        static let nodeRadius: CGFloat = 4.5
        static let lineWidth: CGFloat = 1.6
        static let avatarSize: CGFloat = 20
        static let selectionInset: CGFloat = 6
        static let contentPadding: CGFloat = 10
        static let rowSpacing: CGFloat = 10
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    // MARK: - Layout

    /// The widest row of the whole list. Keeping the gutter constant avoids the
    /// text column jumping horizontally while scrolling; every row still only
    /// draws `max(laneCount, 1)` lane columns.
    private var laneCount: Int {
        max(model.snapshot.graph.map(\.laneCount).max() ?? 1, 1)
    }

    private var gutterWidth: CGFloat {
        CGFloat(laneCount) * Metrics.laneWidth + Metrics.gutterPadding * 2
    }

    var body: some View {
        if model.snapshot.graph.isEmpty {
            ContentUnavailableView(
                "还没有提交",
                systemImage: "clock.arrow.circlepath",
                description: Text("提交之后历史会显示在这里。")
            )
        } else {
            VStack(spacing: 0) {
                filterBar
                Rectangle()
                    .fill(KnotTheme.Colors.divider)
                    .frame(height: 1)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.snapshot.graph) { row in
                            commitRow(row, references: ReferenceIndex(refs: model.snapshot.refs))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    /// Very light "all commits" strip above the list.
    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "list.bullet")
                .font(.system(size: 10, weight: .medium))
            Text("全部提交")
                .font(.system(size: 11, weight: .medium))
            Text("\(model.snapshot.commits.count)")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(KnotTheme.Colors.tertiaryText)
                .padding(.horizontal, 5)
                .padding(.vertical, 0.5)
                .background(Color.primary.opacity(0.05), in: Capsule())
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.secondary)
        .padding(.horizontal, 16)
        .frame(height: 28)
    }

    // MARK: - Row

    private func commitRow(_ row: CommitGraphRow, references: ReferenceIndex) -> some View {
        let commit = row.commit
        let isSelected = model.selectedCommit?.oid == commit.oid

        return HStack(alignment: .center, spacing: Metrics.rowSpacing) {
            CommitGraphGutter(
                row: row,
                width: gutterWidth,
                height: Metrics.rowHeight
            )

            avatar(for: commit.authorName)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(commit.subject.isEmpty ? "(无提交信息)" : commit.subject)
                        .font(KnotTheme.Fonts.listTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    refCapsules(for: commit, references: references)
                }

                subtitle(for: commit)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.contentPadding)
        .frame(height: Metrics.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? KnotTheme.Colors.rowSelection : Color.clear)
        }
        .padding(.horizontal, Metrics.selectionInset - Metrics.contentPadding)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await model.selectCommit(commit) }
        }
        .contextMenu {
            Button("复制 SHA") {
                Self.copyToPasteboard(commit.oid)
            }
            Button("复制短 SHA") {
                Self.copyToPasteboard(commit.shortOID)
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

    // MARK: - Row content

    private func avatar(for name: String) -> some View {
        ZStack {
            Circle()
                .fill(Self.avatarColor(for: name))
            Text(Self.initials(for: name))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
        .accessibilityHidden(true)
    }

    private func subtitle(for commit: Commit) -> some View {
        HStack(spacing: 4) {
            Text(commit.shortOID)
                .font(.system(size: 10, weight: .regular, design: .monospaced))
            Text("·")
            Text(commit.authorName)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("·")
            Text(Self.relativeFormatter.localizedString(for: commit.authorDate, relativeTo: Date()))
                .lineLimit(1)
        }
        .font(KnotTheme.Fonts.listSubtitle)
        .foregroundStyle(KnotTheme.Colors.tertiaryText)
    }

    /// Up to two ref capsules after the subject; the checked-out branch is the
    /// only one drawn in the accent colour.
    @ViewBuilder
    private func refCapsules(for commit: Commit, references: ReferenceIndex) -> some View {
        let decorations = commit.decorations.prefix(2)
        if !decorations.isEmpty {
            HStack(spacing: 4) {
                ForEach(Array(decorations), id: \.self) { decoration in
                    let ref = ReferenceIndex.decoration(decoration)
                    RefCapsule(
                        name: ref.name,
                        isHead: ref.isHead,
                        isTag: references.tags.contains(ref.name)
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Helpers

    private static func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    /// Two-letter monogram: initials of the first two words, or the first two
    /// characters of a single-word (e.g. CJK) name.
    private static func initials(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "?" }
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        if words.count >= 2 {
            return words.prefix(2)
                .compactMap(\.first)
                .map { String($0).uppercased() }
                .joined()
        }
        return String(trimmed.prefix(2)).uppercased()
    }

    /// Stable low-saturation avatar tint derived from the author name.
    private static func avatarColor(for name: String) -> Color {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 // FNV-1a offset basis
        for scalar in name.unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash = hash &* 0x0000_0100_0000_01B3 // FNV-1a prime
        }
        let hue = Double(hash % 360) / 360
        return Color(hue: hue, saturation: 0.42, brightness: 0.66)
    }
}

// MARK: - Ref capsules

/// Names of the repository refs, used to tell tags from branches because
/// `Commit.decorations` only carries display strings.
private struct ReferenceIndex {
    let tags: Set<String>
    let branches: Set<String>

    init(refs: [RefInfo]) {
        tags = Set(refs.filter { $0.kind == .tag }.map(\.shortName))
        branches = Set(refs.filter { $0.kind == .branch || $0.kind == .remoteBranch }.map(\.shortName))
    }

    /// Splits `HEAD -> main` into the display name plus a flag.
    static func decoration(_ decoration: String) -> (name: String, isHead: Bool) {
        let headPrefix = "HEAD -> "
        if decoration.hasPrefix(headPrefix) {
            return (String(decoration.dropFirst(headPrefix.count)), true)
        }
        return (decoration, false)
    }
}

/// Small branch/tag pill shown after the commit subject.
private struct RefCapsule: View {
    let name: String
    let isHead: Bool
    let isTag: Bool

    var body: some View {
        HStack(spacing: 2.5) {
            Image(systemName: isTag ? "tag" : "arrow.triangle.branch")
                .font(.system(size: 7.5, weight: .semibold))
            Text(name)
                .font(.system(size: 9, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(isHead ? KnotTheme.Colors.accent : Color.secondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background {
            Capsule(style: .continuous)
                .fill(isHead ? KnotTheme.Colors.accent.opacity(0.12) : Color.primary.opacity(0.06))
        }
        .fixedSize()
        .help(isTag ? "标签 \(name)" : "分支 \(name)")
    }
}

// MARK: - Graph gutter

/// Draws one row of the commit graph: the lines crossing its top and bottom edge
/// plus the commit node, at a fixed 46pt row height.
private struct CommitGraphGutter: View {
    let row: CommitGraphRow
    let width: CGFloat
    let height: CGFloat

    private static let nodeRadius: CGFloat = 4.5

    var body: some View {
        Canvas { context, size in
            Self.draw(row: row, into: &context, size: size)
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    /// Horizontal centre of a lane column: 9pt padding + half a lane.
    private static func laneX(_ lane: Int) -> CGFloat {
        16 + CGFloat(lane) * KnotTheme.Metrics.graphLaneWidth
    }

    private static func draw(
        row: CommitGraphRow,
        into context: inout GraphicsContext,
        size: CGSize
    ) {
        let height = max(size.height, 1)
        let midY = height / 2
        let nodeX = laneX(row.lane)
        let style = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)

        var strokes: [Path] = []
        var colors: [Int] = []

        // Bottom ports already continued by a top port, so they are not drawn
        // a second time as a branch coming out of the node.
        var continuedBottomLanes: Set<Int> = []

        // 1. Top edge. The node lane stops at the node, converging lanes bend
        //    into it, and the rest pass straight through the row.
        for (lane, colorIndex) in row.topLanes.sorted(by: { $0.key < $1.key }) {
            if lane == row.lane {
                strokes.append(line(
                    from: CGPoint(x: nodeX, y: 0),
                    to: CGPoint(x: nodeX, y: midY)
                ))
                colors.append(colorIndex)
            } else if row.incomingLanes.contains(lane) {
                strokes.append(
                    curve(
                        from: CGPoint(x: laneX(lane), y: 0),
                        to: CGPoint(x: nodeX, y: midY)
                    )
                )
                colors.append(colorIndex)
            } else {
                let target = matchingBottomLane(
                    for: lane,
                    colorIndex: colorIndex,
                    row: row,
                    used: continuedBottomLanes
                )
                if let target {
                    continuedBottomLanes.insert(target)
                    let endX = laneX(target)
                    if target == lane {
                        strokes.append(line(from: CGPoint(x: endX, y: 0), to: CGPoint(x: endX, y: height)))
                    } else {
                        // Lane compaction shifted this lane on this row: bend the
                        // pass-through line to its new column.
                        strokes.append(curve(from: CGPoint(x: laneX(lane), y: 0), to: CGPoint(x: endX, y: height)))
                    }
                } else {
                    // No continuation below (defensive): keep a straight segment.
                    strokes.append(line(from: CGPoint(x: laneX(lane), y: 0), to: CGPoint(x: laneX(lane), y: height)))
                }
                colors.append(colorIndex)
            }
        }

        // 2. Bottom edge ports that no top port continues: the node's own lane
        //    heading into its first parent, and the extra lanes a merge opens.
        for (lane, colorIndex) in row.bottomLanes.sorted(by: { $0.key < $1.key }) {
            guard !continuedBottomLanes.contains(lane) else { continue }
            if lane == row.lane {
                strokes.append(line(
                    from: CGPoint(x: nodeX, y: midY),
                    to: CGPoint(x: nodeX, y: height)
                ))
            } else {
                strokes.append(
                    curve(
                        from: CGPoint(x: nodeX, y: midY),
                        to: CGPoint(x: laneX(lane), y: height)
                    )
                )
            }
            colors.append(colorIndex)
        }

        // 3. Lines first, node on top.
        for (path, colorIndex) in zip(strokes, colors) {
            context.stroke(path, with: .color(KnotTheme.Colors.graphColor(colorIndex)), style: style)
        }

        let nodeRect = CGRect(
            x: nodeX - nodeRadius,
            y: midY - nodeRadius,
            width: nodeRadius * 2,
            height: nodeRadius * 2
        )
        let nodeColor = KnotTheme.Colors.graphColor(row.colorIndex)
        if row.commit.isMerge {
            // Merge commits are hollow rings so they stand out from plain nodes.
            context.fill(Path(ellipseIn: nodeRect), with: .color(KnotTheme.Colors.contentBackground))
            context.stroke(Path(ellipseIn: nodeRect), with: .color(nodeColor), style: StrokeStyle(lineWidth: 2.5))
        } else {
            context.fill(Path(ellipseIn: nodeRect), with: .color(nodeColor))
        }
    }

    /// Finds the bottom port that continues a pass-through lane entering from
    /// the top edge. Usually it is the same column; after lane compaction the
    /// lane may have shifted left, in which case the stable lane colour
    /// identifies it.
    private static func matchingBottomLane(
        for lane: Int,
        colorIndex: Int,
        row: CommitGraphRow,
        used: Set<Int>
    ) -> Int? {
        // Same column is always preferred when it carries the same colour.
        if lane != row.lane,
           let sameColumn = row.bottomLanes[lane],
           sameColumn == colorIndex,
           !used.contains(lane) {
            return lane
        }
        let candidates = row.bottomLanes
            .filter { $0.value == colorIndex && $0.key != row.lane && !used.contains($0.key) }
            .map(\.key)
        return candidates.min { abs($0 - lane) < abs($1 - lane) }
    }

    // MARK: - Path helpers

    private static func line(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        return path
    }

    /// Smooth cubic between two edge ports; it leaves and enters vertically so
    /// bends look like flowing lanes instead of diagonals.
    private static func curve(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        let middleY = (start.y + end.y) / 2
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x, y: middleY),
            control2: CGPoint(x: end.x, y: middleY)
        )
        return path
    }
}
