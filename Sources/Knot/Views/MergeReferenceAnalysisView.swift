import DesignSystem
import GitKit
import SwiftUI

/// AI-assisted merge-review body: a file-level reference topology above a
/// multi-column declaration reference tree. Both graphs are statically derived
/// from the source snapshot; the columns represent reference depth and each
/// card prominently shows how many descendant files sit below it.
struct MergeReferenceAnalysisView: View {
    let analysis: MergeReferenceAnalysis
    let highlightedFilePath: String?

    @State private var isTopologyExpanded = true
    @State private var selectedTreeID: String?
    @State private var selectedTopologyFile: String?
    @State private var treeLayout: ReferenceTreeLayout
    @State private var topologyLayout: FileTopologyLayout
    @State private var treeViewport = ReferenceCanvasViewport()

    init(analysis: MergeReferenceAnalysis, highlightedFilePath: String?) {
        self.analysis = analysis
        self.highlightedFilePath = highlightedFilePath
        _treeLayout = State(initialValue: ReferenceTreeLayout(tree: analysis.tree))
        _topologyLayout = State(initialValue: FileTopologyLayout(topology: analysis.fileTopology))
    }

    private var selectedTreeFilePath: String? {
        if let selectedTopologyFile { return selectedTopologyFile }
        return highlightedFilePath
    }

    private var activeTreeID: String? {
        if let selectedTreeID, analysis.tree.node(for: selectedTreeID) != nil {
            return selectedTreeID
        }
        return analysis.tree.rootIDs.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if !analysis.fileTopology.isEmpty {
                topologySection
                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(height: 1)
            }
            treeSection
        }
        .background(KnotTheme.Colors.nimbleBackground)
        .onChange(of: highlightedFilePath) { _, _ in
            selectedTopologyFile = nil
        }
        .onChange(of: analysis) { _, updated in
            treeLayout = ReferenceTreeLayout(tree: updated.tree)
            topologyLayout = FileTopologyLayout(topology: updated.fileTopology)
        }
    }

    // MARK: - File topology

    private var topologySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            topologyHeader
            if isTopologyExpanded {
                topologyCanvas(layout: topologyLayout)
            }
        }
    }

    private var topologyHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
            Text(L10n.t("修改文件引用拓扑"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            Text(verbatim: L10n.tFormat("%d 个文件", analysis.fileTopology.nodes.count))
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 5)
                .frame(height: 15)
                .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
            Text(L10n.t("箭头：被引用修改 → 引用它的修改"))
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            if analysis.fileTopology.omittedFileCount > 0 {
                Text(verbatim: L10n.tFormat("另 %d 个文件未绘制", analysis.fileTopology.omittedFileCount))
                    .font(.system(size: 9.5))
                    .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isTopologyExpanded.toggle()
                }
            } label: {
                Image(systemName: isTopologyExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t(isTopologyExpanded ? "收起文件引用拓扑" : "展开文件引用拓扑"))
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))
    }

    private func topologyCanvas(layout: FileTopologyLayout) -> some View {
        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawTopologyEdges(context: &context, size: size, layout: layout)
                }
                .frame(width: layout.containerSize.width, height: layout.containerSize.height)

                ForEach(layout.columnHeaders, id: \.id) { header in
                    Text(verbatim: header.title)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .frame(width: layout.nodeSize.width, alignment: .leading)
                        .offset(x: header.frame.minX, y: 4)
                }

                ForEach(layout.placements) { placement in
                    MergeFileTopologyCard(
                        node: placement.node,
                        isSelected: selectedTopologyFile == placement.node.filePath,
                        isHighlighted: highlightedFilePath == placement.node.filePath
                    )
                    .frame(width: layout.nodeSize.width, height: layout.nodeSize.height)
                    .offset(x: placement.frame.minX, y: placement.frame.minY)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedTopologyFile = selectedTopologyFile == placement.node.filePath
                            ? nil
                            : placement.node.filePath
                    }
                }
            }
            .frame(width: layout.containerSize.width, height: layout.containerSize.height, alignment: .topLeading)
        }
        .frame(height: min(max(layout.containerSize.height + 4, 96), 202))
        .background(KnotTheme.Colors.nimbleBackground)
    }

    private func drawTopologyEdges(
        context: inout GraphicsContext,
        size: CGSize,
        layout: FileTopologyLayout
    ) {
        let edgeColor = Color(nsColor: .secondaryLabelColor).opacity(0.42)
        for edge in analysis.fileTopology.edges {
            guard let fromFrame = layout.frames[edge.fromFile],
                  let toFrame = layout.frames[edge.toFile] else { continue }
            let start = CGPoint(x: fromFrame.maxX, y: fromFrame.midY)
            let end = CGPoint(x: toFrame.minX, y: toFrame.midY)
            let bend = max(abs(end.x - start.x) * 0.46, 18)
            var path = Path()
            path.move(to: start)
            path.addCurve(
                to: end,
                control1: CGPoint(x: start.x + bend, y: start.y),
                control2: CGPoint(x: end.x - bend, y: end.y)
            )
            context.stroke(path, with: .color(edgeColor), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            drawArrowHead(context: &context, tip: end, color: edgeColor)
            if analysis.fileTopology.edges.count <= 24, edge.referenceCount > 1 {
                let labelPoint = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 5)
                context.draw(
                    Text(verbatim: "×\(edge.referenceCount)")
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary),
                    at: labelPoint,
                    anchor: .center
                )
            }
        }
    }

    // MARK: - Method reference tree

    private var treeSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            treeHeader
            if analysis.tree.isEmpty {
                emptyTreeState
            } else {
                treeCanvas(layout: treeLayout)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var treeHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
            Text(L10n.t("修改方法引用树"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            Text(verbatim: L10n.tFormat("%d 个修改方法", analysis.tree.modifiedRootCount))
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
            Text(verbatim: L10n.tFormat("最多 %d 层引用", analysis.tree.maxDepth))
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
            if analysis.tree.isTruncated {
                Text(L10n.t("分析内容较大，已截断"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
            }
            Spacer(minLength: 8)
            if let selected = activeTreeID, let node = analysis.tree.node(for: selected) {
                Text(verbatim: selectedDescription(node))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(selectedDescription(node))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))
    }

    private func selectedDescription(_ node: MergeReferenceTreeNode) -> String {
        let name = symbolTitle(node.symbol)
        return L10n.tFormat(
            "已选：%@ · 直接引用 %d · 下级文件 %d",
            name,
            node.directChildCount,
            node.descendantFileCount
        )
    }

    private var emptyTreeState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text(L10n.t("没有检测到可分析的修改方法"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.t("当前变更可能仅包含非代码文件或尚未识别的声明。"))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func treeCanvas(layout: ReferenceTreeLayout) -> some View {
        let activeID = activeTreeID
        let visiblePlacements = visibleTreePlacements(layout.placements)
        return GeometryReader { outer in
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        drawTreeEdges(context: &context, size: size, layout: layout)
                    }
                    .frame(width: layout.containerSize.width, height: layout.containerSize.height)

                    ForEach(layout.columnHeaders, id: \.id) { header in
                        Text(verbatim: header.title)
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .frame(width: layout.nodeSize.width, alignment: .leading)
                            .offset(x: header.frame.minX, y: 4)
                    }

                    ForEach(visiblePlacements) { placement in
                        let node = placement.node
                        let isSelected = activeID == node.id
                        let isFileHighlighted = selectedTreeFilePath == node.symbol.filePath
                        MergeReferenceTreeCard(
                            node: node,
                            isSelected: isSelected,
                            isFileHighlighted: isFileHighlighted
                        )
                        .frame(width: layout.nodeSize.width, height: layout.nodeSize.height)
                        .offset(x: placement.frame.minX, y: placement.frame.minY)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedTreeID = node.id
                        }
                    }
                }
                .frame(width: layout.containerSize.width, height: layout.containerSize.height, alignment: .topLeading)
                .background(
                    GeometryReader { inner in
                        let frame = inner.frame(in: .named("referenceTreeScroll"))
                        Color.clear.preference(
                            key: ReferenceCanvasViewportKey.self,
                            value: ReferenceCanvasViewport(
                                contentMinX: frame.minX,
                                contentMinY: frame.minY,
                                width: outer.size.width,
                                height: outer.size.height
                            )
                        )
                    }
                )
            }
            .coordinateSpace(name: "referenceTreeScroll")
            .onPreferenceChange(ReferenceCanvasViewportKey.self) { viewport in
                if viewport != treeViewport {
                    treeViewport = viewport
                }
            }
        }
        .background(KnotTheme.Colors.nimbleBackground)
    }

    /// Only materialize cards intersecting the scroll viewport (plus a margin)
    /// so a 1500-node tree does not build every card view at once.
    private func visibleTreePlacements(
        _ placements: [ReferenceTreeLayout.Placement]
    ) -> [ReferenceTreeLayout.Placement] {
        let width = treeViewport.width > 1 ? treeViewport.width : 1400
        let height = treeViewport.height > 1 ? treeViewport.height : 900
        let marginX: CGFloat = 280
        let marginY: CGFloat = 220
        let visible = CGRect(
            x: -treeViewport.contentMinX - marginX,
            y: -treeViewport.contentMinY - marginY,
            width: width + marginX * 2,
            height: height + marginY * 2
        )
        return placements.filter { visible.intersects($0.frame) }
    }

    private func drawTreeEdges(
        context: inout GraphicsContext,
        size: CGSize,
        layout: ReferenceTreeLayout
    ) {
        let edgeColor = Color(nsColor: .secondaryLabelColor).opacity(0.38)
        for edge in layout.edges {
            guard let parentFrame = layout.frames[edge.parentID],
                  let childFrame = layout.frames[edge.childID] else { continue }
            let start = CGPoint(x: parentFrame.maxX, y: parentFrame.midY)
            let end = CGPoint(x: childFrame.minX, y: childFrame.midY)
            let bend = max(abs(end.x - start.x) * 0.46, 16)
            var path = Path()
            path.move(to: start)
            path.addCurve(
                to: end,
                control1: CGPoint(x: start.x + bend, y: start.y),
                control2: CGPoint(x: end.x - bend, y: end.y)
            )
            context.stroke(path, with: .color(edgeColor), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
            drawArrowHead(context: &context, tip: end, color: edgeColor)
        }
    }

    private func drawArrowHead(
        context: inout GraphicsContext,
        tip: CGPoint,
        color: Color
    ) {
        var arrow = Path()
        arrow.move(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x - 6, y: tip.y - 3.5))
        arrow.addLine(to: CGPoint(x: tip.x - 6, y: tip.y + 3.5))
        arrow.closeSubpath()
        context.fill(arrow, with: .color(color))
    }
}

// MARK: - Cards

private func symbolTitle(_ symbol: MergeReferenceSymbol) -> String {
    switch symbol.kind {
    case .file:
        return L10n.t("文件级修改")
    case .topLevel:
        return L10n.t("文件顶层引用")
    case .method, .type:
        return symbol.name
    }
}

private func symbolSubtitle(_ symbol: MergeReferenceSymbol) -> String {
    switch symbol.kind {
    case .file, .topLevel:
        return symbol.filePath
    case .method, .type:
        if let line = symbol.lineLabel {
            return "\(symbol.fileName):\(line)"
        }
        return symbol.fileName
    }
}

private func symbolIcon(_ kind: MergeReferenceSymbol.Kind) -> String {
    switch kind {
    case .method: return "function"
    case .type: return "cube"
    case .file: return "doc.text"
    case .topLevel: return "square.stack"
    }
}

private struct MergeReferenceTreeCard: View {
    let node: MergeReferenceTreeNode
    let isSelected: Bool
    let isFileHighlighted: Bool

    @State private var isHovered = false

    private var accent: Color {
        node.symbol.isModified ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextSecondary
    }

    private var borderColor: Color {
        if isSelected { return KnotTheme.Colors.nimbleModified }
        if isFileHighlighted { return KnotTheme.Colors.nimbleModified.opacity(0.55) }
        return KnotTheme.Colors.nimbleCardBorder
    }

    private var needsHelp: String {
        var lines = [node.symbol.filePath]
        if let line = node.symbol.lineLabel {
            lines.append(L10n.tFormat("第 %@ 行", line))
        }
        lines.append(L10n.tFormat(
            "直接引用 %d · 下级方法 %d · 下级文件 %d",
            node.directChildCount,
            node.descendantNodeCount,
            node.descendantFileCount
        ))
        return lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbolIcon(node.symbol.kind))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 13, height: 13)
                Text(verbatim: symbolTitle(node.symbol))
                    .font(.system(size: 11, weight: node.symbol.isModified ? .semibold : .medium, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                if node.depth > 0 {
                    Text(verbatim: "L\(node.depth)")
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.tertiary)
                Text(verbatim: symbolSubtitle(node.symbol))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 5) {
                if node.symbol.isModified {
                    badge(L10n.t("修改"), color: KnotTheme.Colors.nimbleModified)
                } else if node.symbol.isInModifiedFile {
                    badge(L10n.t("修改文件"), color: KnotTheme.Colors.nimbleTextSecondary)
                }
                badge(
                    L10n.tFormat("下级文件 %d", node.descendantFileCount),
                    color: KnotTheme.Colors.nimbleModified,
                    emphasized: true
                )
                Spacer(minLength: 0)
                Text(verbatim: L10n.tFormat("直接 %d", node.directChildCount))
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isSelected
                        ? KnotTheme.Colors.nimbleModified.opacity(0.08)
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : KnotTheme.Colors.nimbleCardBackground)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 1.4 : 0.7)
        )
        .shadow(color: .black.opacity(isSelected ? 0.08 : 0), radius: 4, y: 1)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
        .help(needsHelp)
    }

    private func badge(_ text: String, color: Color, emphasized: Bool = false) -> some View {
        Text(verbatim: text)
            .font(.system(size: 8.5, weight: emphasized ? .semibold : .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(color.opacity(emphasized ? 0.14 : 0.09), in: Capsule())
    }
}

private struct MergeFileTopologyCard: View {
    let node: MergeFileReferenceNode
    let isSelected: Bool
    let isHighlighted: Bool

    @State private var isHovered = false

    private var borderColor: Color {
        if isSelected { return KnotTheme.Colors.nimbleModified }
        if isHighlighted { return KnotTheme.Colors.nimbleModified.opacity(0.55) }
        return KnotTheme.Colors.nimbleCardBorder
    }

    var body: some View {
        HStack(spacing: 7) {
            FileTypeIcon(path: node.filePath, size: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: node.fileName)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    Text(verbatim: L10n.tFormat("修改 %d", node.modifiedSymbolCount))
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(verbatim: L10n.tFormat("下级文件 %d", node.descendantFileCount))
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                        .padding(.horizontal, 5)
                        .frame(height: 15)
                        .background(KnotTheme.Colors.nimbleModified.opacity(0.13), in: Capsule())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isSelected
                        ? KnotTheme.Colors.nimbleModified.opacity(0.08)
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : KnotTheme.Colors.nimbleCardBackground)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 1.4 : 0.7)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
        .help(
            [
                node.filePath,
                L10n.tFormat(
                    "修改方法 %d · 下级文件 %d",
                    node.modifiedSymbolCount,
                    node.descendantFileCount
                ),
            ].joined(separator: "\n")
        )
    }
}

// MARK: - Canvas viewport

private struct ReferenceCanvasViewport: Equatable {
    var contentMinX: CGFloat = 0
    var contentMinY: CGFloat = 0
    var width: CGFloat = 0
    var height: CGFloat = 0
}

private struct ReferenceCanvasViewportKey: PreferenceKey {
    static var defaultValue = ReferenceCanvasViewport()

    static func reduce(value: inout ReferenceCanvasViewport, nextValue: () -> ReferenceCanvasViewport) {
        value = nextValue()
    }
}

// MARK: - Graph layouts

private struct FileTopologyLayout {
    struct Placement: Identifiable {
        let node: MergeFileReferenceNode
        let frame: CGRect
        var id: String { node.id }
    }

    struct ColumnHeader: Identifiable {
        let id: String
        let title: String
        let frame: CGRect
    }

    let nodeSize = CGSize(width: 228, height: 54)
    let placements: [Placement]
    let columnHeaders: [ColumnHeader]
    let frames: [String: CGRect]
    let containerSize: CGSize

    init(topology: MergeFileReferenceTopology) {
        let margin: CGFloat = 14
        let columnGap: CGFloat = 54
        let rowGap: CGFloat = 12
        let headerHeight: CGFloat = 26
        let layers = Array(Set(topology.nodes.map(\.layer))).sorted()

        var grouped: [Int: [MergeFileReferenceNode]] = [:]
        for node in topology.nodes {
            grouped[node.layer, default: []].append(node)
        }
        var rowCount = 1
        for layer in layers {
            guard var nodes = grouped[layer] else { continue }
            nodes.sort { $0.filePath.localizedStandardCompare($1.filePath) == .orderedAscending }
            grouped[layer] = nodes
            rowCount = max(rowCount, nodes.count)
        }

        var builtPlacements: [Placement] = []
        var builtFrames: [String: CGRect] = [:]
        var builtHeaders: [ColumnHeader] = []
        for (columnIndex, layer) in layers.enumerated() {
            let x = margin + CGFloat(columnIndex) * (nodeSize.width + columnGap)
            let headerFrame = CGRect(x: x, y: 4, width: nodeSize.width, height: 18)
            builtHeaders.append(
                ColumnHeader(
                    id: "topology-layer-\(layer)",
                    title: columnIndex == 0
                        ? L10n.t("修改起点")
                        : L10n.tFormat("第 %d 层引用", columnIndex),
                    frame: headerFrame
                )
            )
            let nodes = grouped[layer] ?? []
            for (row, node) in nodes.enumerated() {
                let y = headerHeight + margin + CGFloat(row) * (nodeSize.height + rowGap)
                let frame = CGRect(x: x, y: y, width: nodeSize.width, height: nodeSize.height)
                builtPlacements.append(Placement(node: node, frame: frame))
                builtFrames[node.id] = frame
            }
        }
        let columns = max(layers.count, 1)
        let width = margin * 2
            + CGFloat(columns) * nodeSize.width
            + CGFloat(max(columns - 1, 0)) * columnGap
        let height = headerHeight
            + margin * 2
            + CGFloat(rowCount) * nodeSize.height
            + CGFloat(max(rowCount - 1, 0)) * rowGap
        placements = builtPlacements
        columnHeaders = builtHeaders
        frames = builtFrames
        containerSize = CGSize(width: max(width, 320), height: max(height, 84))
    }
}

private struct ReferenceTreeLayout {
    struct Placement: Identifiable {
        let node: MergeReferenceTreeNode
        let frame: CGRect
        var id: String { node.id }
    }

    struct ColumnHeader: Identifiable {
        let id: String
        let title: String
        let frame: CGRect
    }

    struct Edge: Identifiable {
        let parentID: String
        let childID: String
        var id: String { "\(parentID)->\(childID)" }
    }

    let nodeSize = CGSize(width: 260, height: 76)
    let placements: [Placement]
    let columnHeaders: [ColumnHeader]
    let frames: [String: CGRect]
    let edges: [Edge]
    let containerSize: CGSize

    init(tree: MergeReferenceTree) {
        let margin: CGFloat = 14
        let columnGap: CGFloat = 56
        let rowGap: CGFloat = 14
        let headerHeight: CGFloat = 28
        let byID = Dictionary(
            tree.nodes.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let depths = Array(Set(tree.nodes.map(\.depth))).sorted()
        let depthColumns = Dictionary(uniqueKeysWithValues: depths.enumerated().map { ($0.element, $0.offset) })

        var rowByID: [String: Int] = [:]
        var nextRow = 0
        var visited = Set<String>()

        func assignRow(_ id: String) -> (min: Int, max: Int)? {
            guard let node = byID[id], visited.insert(id).inserted else { return nil }
            let children = node.childrenIDs.filter { byID[$0] != nil }
            if children.isEmpty {
                let row = nextRow
                nextRow += 1
                rowByID[id] = row
                return (row, row)
            }
            var minRow = Int.max
            var maxRow = Int.min
            var assignedAnyChild = false
            for child in children {
                guard let range = assignRow(child) else { continue }
                assignedAnyChild = true
                minRow = min(minRow, range.min)
                maxRow = max(maxRow, range.max)
            }
            if !assignedAnyChild {
                let row = nextRow
                nextRow += 1
                rowByID[id] = row
                return (row, row)
            }
            let row = (minRow + maxRow) / 2
            rowByID[id] = row
            return (minRow, maxRow)
        }

        for (index, rootID) in tree.rootIDs.enumerated() {
            if let range = assignRow(rootID), index + 1 < tree.rootIDs.count {
                nextRow = max(nextRow, range.max + 2)
            }
        }
        let maxRowCount = max(nextRow, 1)

        var builtPlacements: [Placement] = []
        var builtFrames: [String: CGRect] = [:]
        var builtEdges: [Edge] = []
        for node in tree.nodes {
            let column = depthColumns[node.depth] ?? node.depth
            let row = rowByID[node.id] ?? 0
            let x = margin + CGFloat(column) * (nodeSize.width + columnGap)
            let y = headerHeight + margin + CGFloat(row) * (nodeSize.height + rowGap)
            let frame = CGRect(x: x, y: y, width: nodeSize.width, height: nodeSize.height)
            builtPlacements.append(Placement(node: node, frame: frame))
            builtFrames[node.id] = frame
            for childID in node.childrenIDs where byID[childID] != nil {
                builtEdges.append(Edge(parentID: node.id, childID: childID))
            }
        }

        var builtHeaders: [ColumnHeader] = []
        let sortedHeaders = builtPlacements.sorted { lhs, rhs in
            lhs.frame.minX < rhs.frame.minX
        }
        var seenColumns = Set<Int>()
        for placement in sortedHeaders {
            let depth = placement.node.depth
            let column = depthColumns[depth] ?? depth
            guard seenColumns.insert(column).inserted else { continue }
            let title: String
            if depth == 0 {
                title = L10n.t("修改内容")
            } else if depth == 1 {
                title = L10n.t("直接引用")
            } else {
                title = L10n.tFormat("第 %d 层引用", depth)
            }
            builtHeaders.append(
                ColumnHeader(
                    id: "tree-depth-\(depth)",
                    title: title,
                    frame: CGRect(x: placement.frame.minX, y: 4, width: nodeSize.width, height: 18)
                )
            )
        }

        let columns = max(depths.count, 1)
        let width = margin * 2
            + CGFloat(columns) * nodeSize.width
            + CGFloat(max(columns - 1, 0)) * columnGap
        let height = headerHeight
            + margin * 2
            + CGFloat(maxRowCount) * nodeSize.height
            + CGFloat(max(maxRowCount - 1, 0)) * rowGap
        placements = builtPlacements
        columnHeaders = builtHeaders
        frames = builtFrames
        edges = builtEdges
        containerSize = CGSize(width: max(width, 520), height: max(height, 160))
    }
}
