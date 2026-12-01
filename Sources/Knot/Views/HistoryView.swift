import AppKit
import DesignSystem
import GitKit
import RepoKit
import SwiftUI

/// Nimble 0.0.49 style commit history.
///
/// A single full-width list (no header, no avatar, no second metadata line).
/// Every row is a fixed 30pt band:
///
/// 1. a commit-graph gutter (`Canvas`, lane lines with colour gradients and a
///    solid 4pt node),
/// 2. up to three inline branch/tag capsules (10pt semibold white text),
/// 3. the commit subject (12pt regular, single line, `layoutPriority(1)`),
/// 4. a flexible spacer,
/// 5. the right-aligned date (`Today, 9:47` / `Yesterday, 19:45` /
///    `Nov 27 at 15:15`).
///
/// Geometry was sampled from `docs/nimble-ui-spec/history-1200x700.png`:
/// row 30pt, lane pitch 16pt with 9pt gutter padding, row inset 6pt, 17pt
/// trailing reserve for the scroller, 18pt-tall capsules.
struct HistoryView: View {
    @ObservedObject var model: RepoViewModel

    /// Commit currently under the pointer (subtle hover tint).
    @State private var hoveredOID: String?

    private enum Metrics {
        /// Fixed Nimble row height.
        static let rowHeight: CGFloat = 30
        /// 8pt of air above the first row.
        static let topPadding: CGFloat = 8
        /// Commit-graph lane pitch (measured: nodes are exactly 16pt apart).
        static let laneWidth: CGFloat = 16
        /// Horizontal padding around the lane columns.
        static let gutterPadding: CGFloat = 9
        /// Row content inset from the window's content edge.
        static let rowInset: CGFloat = 6
        /// Space reserved on the right for the (overlay) scroll indicator.
        static let scrollerReserve: CGFloat = 17
        /// Selection band.
        static let highlightInset: CGFloat = 6
        static let highlightRadius: CGFloat = 6
        /// Gap between two adjacent ref capsules.
        static let capsuleSpacing: CGFloat = 4
        /// Gap between the graph gutter and the commit subject.
        static let titleLeading: CGFloat = 5
        /// Trailing gap before the date column.
        static let dateLeading: CGFloat = 8

        /// Gutter width for a row spanning `laneCount` lanes.
        static func gutterWidth(laneCount: Int) -> CGFloat {
            gutterPadding * 2 + laneWidth * CGFloat(max(laneCount, 1))
        }
    }

    private static let dateFormatter = RelativeCommitDateFormatter()

    // MARK: - Body

    var body: some View {
        if model.snapshot.graph.isEmpty {
            ContentUnavailableView(
                "还没有提交",
                systemImage: "clock.arrow.circlepath",
                description: Text("提交之后历史会显示在这里。")
            )
        } else {
            let references = ReferenceIndex(
                refs: model.snapshot.refs,
                remotes: model.snapshot.remotes
            )
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.snapshot.graph.enumerated()), id: \.element.id) { index, row in
                        commitRow(
                            row,
                            isFirstRow: index == 0,
                            isLastRow: index == model.snapshot.graph.count - 1,
                            references: references
                        )
                    }
                }
                .padding(.top, Metrics.topPadding)
            }
        }
    }

    // MARK: - Row

    private func commitRow(
        _ row: CommitGraphRow,
        isFirstRow: Bool,
        isLastRow: Bool,
        references: ReferenceIndex
    ) -> some View {
        let commit = row.commit
        let isSelected = model.selectedCommit?.oid == commit.oid
        let isHovered = hoveredOID == commit.oid
        let nodeColor = KnotTheme.Colors.nimbleGraphColor(row.colorIndex)

        return HStack(spacing: 0) {
            CommitGraphGutter(
                row: row,
                width: Metrics.gutterWidth(laneCount: row.laneCount),
                height: Metrics.rowHeight,
                isFirstRow: isFirstRow,
                isLastRow: isLastRow
            )

            refCapsules(for: commit, tint: nodeColor, references: references)

            Text(commit.subject.isEmpty ? "(无提交信息)" : commit.subject)
                .font(KnotTheme.Fonts.nimbleHistoryTitle)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
                .padding(.leading, Metrics.titleLeading)

            Spacer(minLength: Metrics.dateLeading)

            Text(Self.dateFormatter.string(for: commit.authorDate))
                .font(KnotTheme.Fonts.nimbleHistoryDate)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.leading, Metrics.rowInset)
        .padding(.trailing, Metrics.scrollerReserve)
        .frame(height: Metrics.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSelected || isHovered {
                RoundedRectangle(cornerRadius: Metrics.highlightRadius, style: .continuous)
                    .fill(
                        isSelected
                            ? KnotTheme.Colors.nimbleListHighlight
                            : KnotTheme.Colors.nimbleListHighlight.opacity(0.45)
                    )
                    .padding(.horizontal, Metrics.highlightInset)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredOID = hovering ? commit.oid : (hoveredOID == commit.oid ? nil : hoveredOID)
        }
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

    // MARK: - Ref capsules

    /// Up to three inline capsules right after the graph gutter. Their colour
    /// follows the commit's lane colour (that is what Nimble does: the capsule
    /// of a ref matches the dot of its commit); tags use Nimble's orange.
    @ViewBuilder
    private func refCapsules(for commit: Commit, tint: Color, references: ReferenceIndex) -> some View {
        let refs = references.displayRefs(for: commit)
        if !refs.isEmpty {
            HStack(spacing: Metrics.capsuleSpacing) {
                ForEach(refs, id: \.self) { ref in
                    RefCapsule(name: ref.name, tint: ref.isTag ? KnotTheme.Colors.nimbleGroupOrange : tint)
                }
            }
        }
    }

    // MARK: - Helpers

    private static func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

// MARK: - Reference lookup

/// Turns the `git log --decorate` strings on a commit into display-ready refs.
private struct ReferenceIndex {
    let tags: Set<String>
    let remotePrefixes: [String]

    init(refs: [RefInfo], remotes: [RemoteInfo]) {
        tags = Set(refs.filter { $0.kind == .tag }.map(\.shortName))
        remotePrefixes = remotes.map { $0.name + "/" }
    }

    struct DisplayRef: Hashable {
        let name: String
        let isTag: Bool
    }

    func displayRefs(for commit: Commit) -> [DisplayRef] {
        var result: [DisplayRef] = []
        for decoration in commit.decorations {
            var name = decoration
            var isTag = false

            if name.hasPrefix("tag: ") {
                name.removeFirst("tag: ".count)
                isTag = true
            }
            if name.hasPrefix("HEAD -> ") {
                name.removeFirst("HEAD -> ".count)
            }
            if name == "HEAD" || name.hasPrefix("HEAD,") { continue }
            for prefix in remotePrefixes where name.hasPrefix(prefix) {
                name.removeFirst(prefix.count)
            }
            if name.hasSuffix(")"), let range = name.range(of: " (") {
                // Decorations such as "origin/main (1 commit behind)".
                name = String(name[..<range.lowerBound])
            }
            guard !name.isEmpty else { continue }
            let ref = DisplayRef(name: name, isTag: isTag || tags.contains(name))
            if !result.contains(ref) { result.append(ref) }
            if result.count == 3 { break }
        }
        return result
    }
}

// MARK: - Ref capsule

/// Small branch/tag pill: 18pt high, ~7pt corner radius, 10pt semibold white.
///
/// The 1200×700 reference measures an 18pt band with 7pt side padding, so the
/// label is a 10pt semibold string plus `7 / 3` padding.
private struct RefCapsule: View {
    private enum Metrics {
        static let horizontalPadding: CGFloat = 7
        static let verticalPadding: CGFloat = 3
        /// The measured corner profile follows a circle of radius ~7 (a capsule
        /// would be rounder, a 4pt rounded rectangle visibly squarer).
        static let cornerRadius: CGFloat = 7
    }

    let name: String
    let tint: Color

    var body: some View {
        Text(name)
            .font(KnotTheme.Fonts.nimbleRefCapsule)
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, Metrics.horizontalPadding)
            .padding(.vertical, Metrics.verticalPadding)
            .background {
                RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .circular)
                    .fill(tint)
            }
            .fixedSize()
            .help(name)
    }
}

// MARK: - Graph gutter

/// One row of the commit graph, drawn from the ports described by
/// `CommitGraphRow`. Edges between two lanes are stroked with a vertical
/// gradient from the incoming lane colour to the outgoing lane colour, which is
/// how Nimble blends e.g. a red node into the blue merge lane.
private struct CommitGraphGutter: View {
    let row: CommitGraphRow
    let width: CGFloat
    let height: CGFloat
    /// The layout seeds the first commit's lane so its row owns a top port; the
    /// reference UI does not draw a stub above the newest node.
    let isFirstRow: Bool
    /// Nothing is drawn below the oldest row: the layout keeps stale bottom
    /// ports for lanes that converged into a parentless commit.
    let isLastRow: Bool

    private static let laneWidth: CGFloat = 16
    private static let padding: CGFloat = 9
    private static let nodeRadius: CGFloat = 4
    private static let strokeStyle = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)

    var body: some View {
        Canvas { context, size in
            draw(into: &context, size: size)
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    // MARK: Coordinates

    /// Horizontal centre of a lane column, in gutter-local coordinates.
    private static func laneX(_ lane: Int) -> CGFloat {
        padding + laneWidth / 2 + laneWidth * CGFloat(lane)
    }

    private static func color(_ index: Int) -> Color {
        KnotTheme.Colors.nimbleGraphColor(index)
    }

    // MARK: Drawing

    private func draw(into context: inout GraphicsContext, size: CGSize) {
        let height = max(size.height, 1)
        let midY = height / 2
        let nodeX = Self.laneX(row.lane)
        let nodeColor = Self.color(row.colorIndex)
        let style = Self.strokeStyle

        // Bottom ports already continued by a top port, so they are not drawn a
        // second time as a branch leaving the node.
        var continuedBottomLanes: Set<Int> = []

        // 1. Top edge. The node lane stops at the node, converging lanes bend
        //    into it, and every other lane passes through (bending if the
        //    layout compacted it to a new column).
        for (lane, colorIndex) in row.topLanes.sorted(by: { $0.key < $1.key }) {
            let laneColor = Self.color(colorIndex)
            if lane == row.lane {
                if isFirstRow { continue }
                Self.stroke(
                    Self.line(from: CGPoint(x: nodeX, y: 0), to: CGPoint(x: nodeX, y: midY)),
                    from: nodeColor, to: nodeColor, y0: 0, y1: midY,
                    style: style, context: &context
                )
            } else if row.incomingLanes.contains(lane) {
                Self.stroke(
                    Self.curve(
                        from: CGPoint(x: Self.laneX(lane), y: 0),
                        to: CGPoint(x: nodeX, y: midY)
                    ),
                   from: laneColor, to: nodeColor, y0: 0, y1: midY,
                    style: style, context: &context
                )
            } else {
                let target = Self.matchingBottomLane(
                    for: lane,
                    colorIndex: colorIndex,
                    row: row,
                    used: continuedBottomLanes
                )
                if let target {
                    continuedBottomLanes.insert(target)
                    let endX = Self.laneX(target)
                    let endColor = Self.color(row.bottomLanes[target] ?? colorIndex)
                    if target == lane {
                        Self.stroke(
                            Self.line(from: CGPoint(x: endX, y: 0), to: CGPoint(x: endX, y: height)),
                            from: laneColor, to: endColor, y0: 0, y1: height,
                            style: style, context: &context
                        )
                    } else {
                        Self.stroke(
                            Self.curve(from: CGPoint(x: Self.laneX(lane), y: 0), to: CGPoint(x: endX, y: height)),
                            from: laneColor, to: endColor, y0: 0, y1: height,
                            style: style, context: &context
                        )
                    }
                } else {
                    Self.stroke(
                        Self.line(
                            from: CGPoint(x: Self.laneX(lane), y: 0),
                            to: CGPoint(x: Self.laneX(lane), y: height)
                        ),
                        from: laneColor, to: laneColor, y0: 0, y1: height,
                        style: style, context: &context
                    )
                }
            }
        }

        // 2. Bottom edge ports that no top port continues: the node's lane
        //    heading to its first parent plus the extra lanes a merge opens.
        //    The last row has nothing below it, so its bottom ports are dropped.
        for (lane, colorIndex) in (isLastRow ? [:] : row.bottomLanes).sorted(by: { $0.key < $1.key }) {
            guard !continuedBottomLanes.contains(lane) else { continue }
            let laneColor = Self.color(colorIndex)
            if lane == row.lane {
                // A parentless commit ends its line at the node; the layout still
                // owns a bottom port so the row closes, but nothing is drawn.
                guard !row.commit.parents.isEmpty else { continue }
                Self.stroke(
                    Self.line(from: CGPoint(x: nodeX, y: midY), to: CGPoint(x: nodeX, y: height)),
                    from: nodeColor, to: nodeColor, y0: midY, y1: height,
                    style: style, context: &context
                )
            } else {
                Self.stroke(
                    Self.curve(
                        from: CGPoint(x: nodeX, y: midY),
                        to: CGPoint(x: Self.laneX(lane), y: height)
                    ),
                    from: nodeColor, to: laneColor, y0: midY, y1: height,
                    style: style, context: &context
                )
            }
        }

        // 3. Nodes last so the dot sits on top of its lines. Nimble draws every
        //    node as a solid disc, merge commits included.
        let nodeRect = CGRect(
            x: nodeX - Self.nodeRadius,
            y: midY - Self.nodeRadius,
            width: Self.nodeRadius * 2,
            height: Self.nodeRadius * 2
        )
        context.fill(Path(ellipseIn: nodeRect), with: .color(nodeColor))
    }

    /// Finds the bottom port that continues a pass-through lane entering from
    /// the top edge. Usually it is the same column; after lane compaction the
    /// lane may have shifted left and is identified by its stable colour.
    private static func matchingBottomLane(
        for lane: Int,
        colorIndex: Int,
        row: CommitGraphRow,
        used: Set<Int>
    ) -> Int? {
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

    // MARK: Paths

    private static func line(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        return path
    }

    /// Smooth cubic between two edge ports; leaves and enters vertically so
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

    /// Strokes a path with a vertical colour ramp: the edge keeps the incoming
    /// lane's colour at `y0` and fades into the target colour at `y1`.
    private static func stroke(
        _ path: Path,
        from: Color,
        to: Color,
        y0: CGFloat,
        y1: CGFloat,
        style: StrokeStyle,
        context: inout GraphicsContext
    ) {
        let shading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [from, to]),
            startPoint: CGPoint(x: 0, y: y0),
            endPoint: CGPoint(x: 0, y: max(y1, y0 + 0.5))
        )
        context.stroke(path, with: shading, style: style)
    }
}

// MARK: - Date formatting

/// Formats commit dates the way Nimble does:
///
/// * `Today, 9:47`
/// * `Yesterday, 19:45`
/// * `Nov 27 at 15:15`
/// * `Nov 27, 2024 at 15:15` for dates from another year
///
/// English month names and a 24-hour clock are forced because that is what the
/// Nimble reference window shows regardless of the system locale.
struct RelativeCommitDateFormatter {
    private let calendar: Calendar
    private let time: DateFormatter
    private let monthDay: DateFormatter
    private let monthDayYear: DateFormatter

    init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar

        let locale = Locale(identifier: "en_US")
        func formatter(_ format: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.dateFormat = format
            return formatter
        }
        time = formatter("H:mm")
        monthDay = formatter("MMM d")
        monthDayYear = formatter("MMM d, yyyy")
    }

    func string(for date: Date, relativeTo now: Date = Date()) -> String {
        let clock = time.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today, \(clock)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday, \(clock)"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = sameYear ? monthDay.string(from: date) : monthDayYear.string(from: date)
        return "\(day) at \(clock)"
    }
}
