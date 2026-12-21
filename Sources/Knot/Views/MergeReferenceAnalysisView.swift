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
    let onOpenDiff: ((String) -> Void)?
    let onSelectFile: ((String) -> Void)?
    private let fileDiffs: [FileDiff]

    @State private var isTopologyExpanded = true
    @State private var selectedTreeID: String?
    @State private var selectedTopologyFile: String?
    @StateObject private var layoutCache = ReferenceLayoutCache()

    init(
        analysis: MergeReferenceAnalysis,
        highlightedFilePath: String?,
        fileDiffs: [FileDiff] = [],
        onOpenDiff: ((String) -> Void)? = nil,
        onSelectFile: ((String) -> Void)? = nil
    ) {
        self.analysis = analysis
        self.highlightedFilePath = highlightedFilePath
        self.onOpenDiff = onOpenDiff
        self.onSelectFile = onSelectFile
        self.fileDiffs = fileDiffs
    }

    private var selectedTreeFilePath: String? {
        if let selectedTopologyFile { return selectedTopologyFile }
        return highlightedFilePath
    }

    private var activeTreeID: String? {
        if let selectedTreeID, layoutCache.node(for: selectedTreeID) != nil {
            return selectedTreeID
        }
        return analysis.tree.rootIDs.first
    }

    /// Root declarations in the selected file, in source line order, shown as
    /// chips above the compact diff preview.
    private func modifiedMethodNames(for filePath: String) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for node in analysis.tree.nodes
        where node.depth == 0
            && node.symbol.filePath == filePath
            && node.symbol.isModified
            && node.symbol.kind != .file
            && node.symbol.kind != .topLevel {
            guard seen.insert(node.symbol.name).inserted else { continue }
            names.append(node.symbol.name)
        }
        return names
    }

    private static let topologyHeaderHeight: CGFloat = 30
    private static let splitDividerThickness: CGFloat = 12
    private static let minimumTreeSectionHeight: CGFloat = 160

    var body: some View {
        let layouts = layoutCache.layouts(for: analysis)
        let diffMap = layoutCache.fileDiffMap(for: fileDiffs)
        referenceContent(layouts: layouts, diffMap: diffMap)
            .background(KnotTheme.Colors.nimbleBackground)
            .onChange(of: highlightedFilePath) { _, newValue in
                if selectedTopologyFile != newValue {
                    selectedTopologyFile = nil
                }
            }
    }

    @ViewBuilder
    private func referenceContent(
        layouts: (tree: ReferenceTreeLayout, topology: FileTopologyLayout),
        diffMap: [String: FileDiff]
    ) -> some View {
        if analysis.fileTopology.isEmpty {
            treeSection(layout: layouts.tree)
        } else if isTopologyExpanded {
            splitReferenceSections(layouts: layouts, diffMap: diffMap)
        } else {
            VStack(spacing: 0) {
                topologySection(layout: layouts.topology, fileDiffByPath: diffMap)
                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(height: 1)
                treeSection(layout: layouts.tree)
            }
        }
    }

    /// Topology over reference tree, separated by a vertical drag handle.
    /// Both panes share the available pane height (window size is untouched):
    /// dragging down grows the topology while shrinking the tree below.
    private func splitReferenceSections(
        layouts: (tree: ReferenceTreeLayout, topology: FileTopologyLayout),
        diffMap: [String: FileDiff]
    ) -> some View {
        GeometryReader { proxy in
            let totalHeight = max(proxy.size.height, 1)
            let initialTop = initialTopologySectionHeight(layout: layouts.topology)
            let initialTree = max(
                Self.minimumTreeSectionHeight,
                totalHeight - initialTop - Self.splitDividerThickness
            )
            ResizableSplitView(
                axis: .horizontal,
                primary: topologySection(
                    layout: layouts.topology,
                    fileDiffByPath: diffMap
                ),
                secondary: treeSection(layout: layouts.tree),
                initialSecondarySize: initialTree,
                minimumSecondarySize: Self.minimumTreeSectionHeight,
                maximumSecondarySize: .greatestFiniteMagnitude,
                primaryMinimumSize: minimumTopologySectionHeight,
                showsResizeHandle: true
            )
            .frame(width: proxy.size.width, height: totalHeight)
        }
    }

    private var minimumTopologySectionHeight: CGFloat {
        let canvasHeight: CGFloat = selectedTopologyFile == nil ? 96 : 236
        return Self.topologyHeaderHeight + canvasHeight
    }

    private func initialTopologySectionHeight(layout: FileTopologyLayout) -> CGFloat {
        let graphHeight = min(max(layout.containerSize.height + 4, 96), 202)
        let canvasHeight = selectedTopologyFile == nil
            ? graphHeight
            : max(graphHeight, 236)
        return Self.topologyHeaderHeight + canvasHeight
    }

    // MARK: - File topology

    private func topologySection(
        layout: FileTopologyLayout,
        fileDiffByPath: [String: FileDiff]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            topologyHeader
            if isTopologyExpanded {
                topologyCanvas(layout: layout, fileDiffByPath: fileDiffByPath)
            }
        }
    }

    private var topologyHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "square.stack.3d.up")
                .font(KnotTheme.Fonts.bodySemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
            Text(L10n.t("修改文件引用拓扑"))
                .font(KnotTheme.Fonts.bodyLargeSemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            Text(verbatim: L10n.tFormat("%d 个文件", analysis.fileTopology.nodes.count))
                .font(KnotTheme.Fonts.captionMediumMono)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 5)
                .frame(height: 15)
                .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
            Text(L10n.t("箭头：被引用修改 → 引用它的修改"))
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            if analysis.fileTopology.omittedFileCount > 0 {
                Text(verbatim: L10n.tFormat("另 %d 个文件未绘制", analysis.fileTopology.omittedFileCount))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                    .lineLimit(1)
            }
            if selectedTopologyFile == nil {
                Text(L10n.t("点击文件查看修改内容"))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                KnotMotion.withMotion(KnotMotion.quick) {
                    isTopologyExpanded.toggle()
                }
            } label: {
                Image(systemName: isTopologyExpanded ? "chevron.up" : "chevron.down")
                    .font(KnotTheme.Fonts.microSemibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t(isTopologyExpanded ? "收起文件引用拓扑" : "展开文件引用拓扑"))
        }
        .padding(.horizontal, 12)
        .frame(height: Self.topologyHeaderHeight)
        .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))
    }

    private func topologyCanvas(
        layout: FileTopologyLayout,
        fileDiffByPath: [String: FileDiff]
    ) -> some View {
        let selectedPath = selectedTopologyFile
        return HStack(spacing: 0) {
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
                        let fileDiff = fileDiffByPath[placement.node.filePath]
                        MergeFileTopologyCard(
                            node: placement.node,
                            additions: fileDiff.map(\.additions),
                            removals: fileDiff.map(\.removals),
                            isSelected: selectedPath == placement.node.filePath,
                            isHighlighted: highlightedFilePath == placement.node.filePath
                        )
                        .frame(width: layout.nodeSize.width, height: layout.nodeSize.height)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            let next = selectedPath == placement.node.filePath
                                ? nil
                                : placement.node.filePath
                            selectedTopologyFile = next
                            if let next {
                                onSelectFile?(next)
                            }
                        }
                        // Gesture/contentShape must be attached before
                        // `.position`; applying contentShape after position
                        // expands the hit region to the whole canvas.
                        .position(x: placement.frame.midX, y: placement.frame.midY)
                    }
                }
                .frame(
                    width: layout.containerSize.width,
                    height: layout.containerSize.height,
                    alignment: .topLeading
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let selectedPath {
                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(width: 1)
                MergeFileModificationInspector(
                    filePath: selectedPath,
                    file: fileDiffByPath[selectedPath],
                    modifiedMethods: modifiedMethodNames(for: selectedPath),
                    onClose: { selectedTopologyFile = nil },
                    onOpenDiff: onOpenDiff.map { open in
                        { open(selectedPath) }
                    }
                )
                .frame(width: 356)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            drawReferenceArrowHead(context: &context, tip: end, color: edgeColor)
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

    private func treeSection(layout: ReferenceTreeLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            treeHeader
            if analysis.tree.isEmpty {
                emptyTreeState
            } else {
                MergeReferenceTreeCanvas(
                    layout: layout,
                    activeID: activeTreeID,
                    selectedTreeFilePath: selectedTreeFilePath,
                    selectedTreeID: $selectedTreeID
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var treeHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.triangle.branch")
                .font(KnotTheme.Fonts.bodySemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
            Text(L10n.t("修改方法引用树"))
                .font(KnotTheme.Fonts.bodyLargeSemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            Text(verbatim: L10n.tFormat("%d 个修改方法", analysis.tree.modifiedRootCount))
                .font(KnotTheme.Fonts.captionMediumMono)
                .foregroundStyle(.tertiary)
            Text(verbatim: L10n.tFormat("最多 %d 层引用", analysis.tree.maxDepth))
                .font(KnotTheme.Fonts.captionMediumMono)
                .foregroundStyle(.tertiary)
            if analysis.tree.isTruncated {
                Text(L10n.t("分析内容较大，已截断"))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
            }
            Spacer(minLength: 8)
            if let selected = activeTreeID, let node = layoutCache.node(for: selected) {
                let description = selectedDescription(node)
                Text(verbatim: description)
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(description)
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
                .font(KnotTheme.Fonts.calloutMedium)
                .foregroundStyle(.secondary)
            Text(L10n.t("当前变更可能仅包含非代码文件或尚未识别的声明。"))
                .font(KnotTheme.Fonts.small)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

private struct MergeReferenceTreeCanvas: View {
    let layout: ReferenceTreeLayout
    let activeID: String?
    let selectedTreeFilePath: String?
    @Binding var selectedTreeID: String?
    @State private var viewport = ReferenceCanvasViewport()

    var body: some View {
        let visiblePlacements = visibleTreePlacements(layout.placements)
        let viewWidth = viewport.width > 1 ? viewport.width : 1400
        let viewHeight = viewport.height > 1 ? viewport.height : 900
        let originX = -viewport.contentMinX
        let originY = -viewport.contentMinY
        let visibleRect = CGRect(
            x: originX,
            y: originY,
            width: viewWidth,
            height: viewHeight
        )
        GeometryReader { outer in
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        context.translateBy(x: -originX, y: -originY)
                        drawTreeEdges(
                            context: &context,
                            layout: layout,
                            visibleRect: visibleRect.insetBy(dx: -80, dy: -80)
                        )
                    }
                    .frame(width: viewWidth, height: viewHeight)
                    .offset(x: originX, y: originY)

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
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedTreeID = node.id
                        }
                        .position(x: placement.frame.midX, y: placement.frame.midY)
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
            .onPreferenceChange(ReferenceCanvasViewportKey.self) { newViewport in
                if newViewport != viewport {
                    viewport = newViewport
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
        let width = viewport.width > 1 ? viewport.width : 1400
        let height = viewport.height > 1 ? viewport.height : 900
        let marginX: CGFloat = 280
        let marginY: CGFloat = 220
        let visible = CGRect(
            x: -viewport.contentMinX - marginX,
            y: -viewport.contentMinY - marginY,
            width: width + marginX * 2,
            height: height + marginY * 2
        )
        return placements.filter { visible.intersects($0.frame) }
    }

    private func drawTreeEdges(
        context: inout GraphicsContext,
        layout: ReferenceTreeLayout,
        visibleRect: CGRect
    ) {
        let edgeColor = Color(nsColor: .secondaryLabelColor).opacity(0.38)
        for edge in layout.edges {
            guard let parentFrame = layout.frames[edge.parentID],
                  let childFrame = layout.frames[edge.childID] else { continue }
            guard parentFrame.union(childFrame).intersects(visibleRect) else { continue }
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
            drawReferenceArrowHead(context: &context, tip: end, color: edgeColor)
        }
    }
}

private func drawReferenceArrowHead(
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
                    .font(KnotTheme.Fonts.footnoteSemibold)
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
                    .font(KnotTheme.Fonts.captionMono)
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
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .fill(
                    isSelected
                        ? KnotTheme.Colors.nimbleModified.opacity(0.08)
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : KnotTheme.Colors.nimbleCardBackground)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 1.4 : 0.7)
        )
        .shadow(color: isSelected ? KnotTheme.Elevation.selectionShadow : .clear, radius: KnotTheme.Elevation.selectionRadius, y: KnotTheme.Elevation.selectionY)
        .contentShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous))
        .onHover { isHovered = $0 }
        .knotHoverAnimation(isHovered)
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
    let additions: Int?
    let removals: Int?
    let isSelected: Bool
    let isHighlighted: Bool

    @State private var isHovered = false

    private var borderColor: Color {
        if isSelected { return KnotTheme.Colors.nimbleModified }
        if isHighlighted { return KnotTheme.Colors.nimbleModified.opacity(0.55) }
        return KnotTheme.Colors.nimbleCardBorder
    }

    private var fillColor: Color {
        if isSelected { return KnotTheme.Colors.nimbleModified.opacity(0.08) }
        if isHovered { return KnotTheme.Colors.nimbleHoverFill }
        return KnotTheme.Colors.nimbleCardBackground
    }

    private var helpText: String {
        var parts: [String] = [node.filePath]
        parts.append(
            L10n.tFormat(
                "修改方法 %d · 下级文件 %d",
                node.modifiedSymbolCount,
                node.descendantFileCount
            )
        )
        if let additions { parts.append("+" + String(additions)) }
        if let removals { parts.append("-" + String(removals)) }
        parts.append(L10n.t("点击文件查看修改内容"))
        return parts.joined(separator: "  ")
    }

    var body: some View {
        HStack(spacing: 7) {
            FileTypeIcon(path: node.filePath, size: 14)
            VStack(alignment: .leading, spacing: 3) {
                fileTitleRow
                metadataRow
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
        .contentShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous))
        .onHover { isHovered = $0 }
        .knotHoverAnimation(isHovered)
        .help(helpText)
    }

    private var fileTitleRow: some View {
        HStack(spacing: 4) {
            Text(verbatim: node.fileName)
                .font(KnotTheme.Fonts.smallSemiboldMono)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 2)
            deltaTexts
        }
    }

    @ViewBuilder
    private var deltaTexts: some View {
        if let additions, let removals, additions + removals > 0 {
            Text(verbatim: "+" + String(additions))
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(KnotTheme.Colors.nimblePositive)
            Text(verbatim: "-" + String(removals))
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
        }
    }

    private var metadataRow: some View {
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

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            .fill(fillColor)
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            .strokeBorder(borderColor, lineWidth: isSelected ? 1.4 : 0.7)
    }
}

// MARK: - Selected file modification inspector

/// Compact modification preview docked beside the file topology. It shows the
/// selected file's changed methods and unified diff hunks while keeping the
/// topology graph visible and interactive.
private struct MergeFileModificationInspector: View {
    let filePath: String
    let file: FileDiff?
    let modifiedMethods: [String]
    let onClose: () -> Void
    let onOpenDiff: (() -> Void)?

    private var fileName: String {
        (filePath as NSString).lastPathComponent
    }

    private var language: SyntaxLanguage {
        SyntaxLanguage(pathExtension: (filePath as NSString).pathExtension)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !modifiedMethods.isEmpty {
                methodStrip
            }
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
            Group {
                if let file {
                    diffContent(file)
                } else {
                    noticeContent(L10n.t("该文件没有可显示的文本差异。"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
            footer
        }
        .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            FileTypeIcon(path: filePath, size: 13)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: fileName)
                    .font(KnotTheme.Fonts.smallSemiboldMono)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: filePath)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(filePath)
            }
            Spacer(minLength: 4)
            if let file, file.additions + file.removals > 0 {
                HStack(spacing: 3) {
                    Text(verbatim: "+\(file.additions)")
                        .foregroundStyle(KnotTheme.Colors.nimblePositive)
                    Text(verbatim: "-\(file.removals)")
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                }
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
            }
            KnotCloseButton(
                diameter: 18,
                accessibilityLabel: L10n.t("收起文件修改详情"),
                action: onClose
            )
            .help(L10n.t("收起文件修改详情"))
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
    }

    private var methodStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Text(L10n.t("修改方法"))
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                ForEach(modifiedMethods, id: \.self) { name in
                    Text(verbatim: name)
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                        .padding(.horizontal, 5)
                        .frame(height: 15)
                        .background(KnotTheme.Colors.nimbleModified.opacity(0.10), in: Capsule())
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 23)
    }

    private struct PreviewHunk {
        let hunk: DiffHunk
        let lineRange: Range<Int>
    }

    private struct PreviewContent {
        let hunks: [PreviewHunk]
        let isTruncated: Bool
    }

    private static let maxPreviewLines = 500

    /// 只构造预览范围内的行，避免超大单个 hunk 在主线程创建十万级视图。
    private func previewContent(for file: FileDiff) -> PreviewContent {
        var remaining = Self.maxPreviewLines
        var previewHunks: [PreviewHunk] = []
        var truncated = false
        for hunk in file.hunks {
            if remaining <= 0 {
                truncated = true
                break
            }
            let take = min(hunk.lines.count, remaining)
            previewHunks.append(PreviewHunk(hunk: hunk, lineRange: 0..<take))
            remaining -= take
            if take < hunk.lines.count {
                truncated = true
                break
            }
        }
        return PreviewContent(hunks: previewHunks, isTruncated: truncated)
    }

    @ViewBuilder
    private func diffContent(_ file: FileDiff) -> some View {
        if file.kind == .binary || file.hunks.isEmpty {
            noticeContent(file.notice ?? L10n.t("该文件没有可显示的文本差异。"))
        } else {
            let preview = previewContent(for: file)
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if file.isTruncated || preview.isTruncated {
                        Text(L10n.t("Diff 过大，仅显示前一部分内容"))
                            .font(KnotTheme.Fonts.captionMedium)
                            .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                    }
                    ForEach(preview.hunks.indices, id: \.self) { index in
                        let item = preview.hunks[index]
                        hunkHeader(item.hunk)
                        ForEach(item.lineRange, id: \.self) { lineIndex in
                            MergeModificationDiffLine(line: item.hunk.lines[lineIndex])
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func hunkHeader(_ hunk: DiffHunk) -> some View {
        let section = hunk.section.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@"
        return HStack(spacing: 5) {
            Text(verbatim: range)
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
            if !section.isEmpty {
                Text(verbatim: section)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KnotTheme.Colors.nimbleControlFill.opacity(0.55))
    }

    private func noticeContent(_ message: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "doc.text")
                .font(.system(size: 17))
                .foregroundStyle(.tertiary)
            Text(verbatim: message)
                .font(KnotTheme.Fonts.small)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let file {
                if let status = changeLabel(file) {
                    Text(L10n.t(status))
                        .font(KnotTheme.Fonts.microSemibold)
                        .foregroundStyle(changeColor(file))
                }
                if !file.hunks.isEmpty {
                    Text(verbatim: L10n.tFormat("%d 块", file.hunks.count))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            if let onOpenDiff {
                Button(action: onOpenDiff) {
                    HStack(spacing: 3) {
                        Text(L10n.t("查看完整差异"))
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
    }

    private func changeLabel(_ file: FileDiff) -> String? {
        if file.isNewFile { return "新增" }
        if file.isDeletedFile { return "删除" }
        if file.oldPath != file.newPath { return "重命名" }
        return nil
    }

    private func changeColor(_ file: FileDiff) -> Color {
        if file.isNewFile { return KnotTheme.Colors.nimblePositive }
        if file.isDeletedFile { return KnotTheme.Colors.nimbleNegative }
        return KnotTheme.Colors.nimbleGroupOrange
    }
}

/// One wrapped diff line inside the topology file inspector. Text wraps instead
/// of truncating so the exact modified content stays readable in the narrow panel.
private struct MergeModificationDiffLine: View {
    let line: DiffLine

    private var lineNumber: String {
        let number = line.kind == .deletion
            ? (line.oldLineNumber ?? line.newLineNumber)
            : (line.newLineNumber ?? line.oldLineNumber)
        return number.map(String.init) ?? ""
    }

    private var marker: String {
        switch line.kind {
        case .addition: return "+"
        case .deletion: return "-"
        case .context: return " "
        }
    }

    private var markerColor: Color {
        switch line.kind {
        case .addition: return KnotTheme.Colors.nimblePositive
        case .deletion: return KnotTheme.Colors.nimbleNegative
        case .context: return Color(nsColor: .tertiaryLabelColor)
        }
    }

    private var textColor: Color {
        switch line.kind {
        case .addition: return KnotTheme.Colors.nimbleTextPrimary
        case .deletion: return KnotTheme.Colors.nimbleTextPrimary
        case .context: return KnotTheme.Colors.nimbleTextSecondary
        }
    }

    private var background: Color {
        switch line.kind {
        case .addition: return KnotTheme.Colors.nimblePositive.opacity(0.08)
        case .deletion: return KnotTheme.Colors.nimbleNegative.opacity(0.08)
        case .context: return .clear
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(verbatim: lineNumber)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 26, alignment: .trailing)
            Text(verbatim: marker)
                .font(KnotTheme.Fonts.footnoteSemiboldMono)
                .foregroundStyle(markerColor)
                .frame(width: 14, alignment: .center)
            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .font(KnotTheme.Fonts.footnoteMono)
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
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

private final class ReferenceLayoutCache: ObservableObject {
    private var cachedAnalysis: MergeReferenceAnalysis?
    private var cachedTree: ReferenceTreeLayout?
    private var cachedTopology: FileTopologyLayout?
    private var cachedNodes: [String: MergeReferenceTreeNode] = [:]
    private var cachedDiffs: [FileDiff]?
    private var cachedDiffMap: [String: FileDiff] = [:]

    func layouts(
        for analysis: MergeReferenceAnalysis
    ) -> (tree: ReferenceTreeLayout, topology: FileTopologyLayout) {
        if cachedAnalysis == analysis,
           let tree = cachedTree,
           let topology = cachedTopology {
            return (tree, topology)
        }
        let tree = ReferenceTreeLayout(tree: analysis.tree)
        let topology = FileTopologyLayout(topology: analysis.fileTopology)
        cachedAnalysis = analysis
        cachedTree = tree
        cachedTopology = topology
        cachedNodes = Dictionary(
            analysis.tree.nodes.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return (tree, topology)
    }

    func node(for id: String) -> MergeReferenceTreeNode? {
        cachedNodes[id]
    }

    func fileDiffMap(for fileDiffs: [FileDiff]) -> [String: FileDiff] {
        if let cachedDiffs, cachedDiffs == fileDiffs {
            return cachedDiffMap
        }
        var map: [String: FileDiff] = [:]
        map.reserveCapacity(fileDiffs.count)
        for file in fileDiffs {
            let path = file.newPath.isEmpty ? file.oldPath : file.newPath
            map[path] = file
        }
        cachedDiffs = fileDiffs
        cachedDiffMap = map
        return map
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
