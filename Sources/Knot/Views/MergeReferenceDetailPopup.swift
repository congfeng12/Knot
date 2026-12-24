import AppKit
import DesignSystem
import GitKit
import SwiftUI

/// Identifies the modification detail popup opened from either the file
/// reference topology or the method reference tree.
struct MergeReferenceDetailRequest: Identifiable, Equatable {
    enum Kind: Equatable {
        case file
        case method
    }

    let id = UUID()
    let kind: Kind
    let filePath: String
    let symbol: MergeReferenceSymbol?
    let modifiedSymbolCount: Int?
    let directChildCount: Int?
    let descendantNodeCount: Int?
    let descendantFileCount: Int?
    let modifiedMethods: [String]
    var isReviewed = false
}

/// 将修改方法与引用节点的详情呈现在独立的可拖动、可缩放窗口中。
/// 与合并代码评审窗口保持一致的独立窗口体验，可从任意边缘调整大小，
/// 并通过标题区域拖动位置。
struct MergeReferenceDetailWindowPresenter: NSViewRepresentable {
    let request: MergeReferenceDetailRequest?
    let file: FileDiff?
    let onOpenDiff: (() -> Void)?
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = HostView()
        context.coordinator.attach(hostView: view)
        context.coordinator.update(
            request: request,
            file: file,
            onOpenDiff: onOpenDiff,
            onClose: onClose
        )
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(hostView: nsView)
        context.coordinator.update(
            request: request,
            file: file,
            onOpenDiff: onOpenDiff,
            onClose: onClose
        )
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        private final class Actions {
            var openDiff: (() -> Void)?
            var close: (() -> Void)?
        }

        private weak var hostView: NSView?
        private var window: NSWindow?
        private var hosting: NSHostingView<MergeReferenceDetailCard>?
        private var presentedRequest: MergeReferenceDetailRequest?
        private var presentedFile: FileDiff?
        private var presentedCanOpenDiff = false
        private let actions = Actions()

        func attach(hostView: NSView) {
            self.hostView = hostView
        }

        func update(
            request: MergeReferenceDetailRequest?,
            file: FileDiff?,
            onOpenDiff: (() -> Void)?,
            onClose: @escaping () -> Void
        ) {
            actions.openDiff = onOpenDiff
            actions.close = onClose
            guard let request else {
                closeWindow()
                return
            }
            let canOpenDiff = onOpenDiff != nil
            if let window,
               presentedRequest == request,
               presentedFile == file,
               presentedCanOpenDiff == canOpenDiff {
                if !window.isVisible {
                    window.makeKeyAndOrderFront(nil)
                }
                return
            }
            if let window, let hosting {
                // 已打开详情窗口时切换节点，复用当前窗口与用户调整后的位置/尺寸。
                hosting.rootView = makeRootView(
                    request: request,
                    file: file,
                    canOpenDiff: canOpenDiff
                )
                window.title = request.detailTitle
                presentedRequest = request
                presentedFile = file
                presentedCanOpenDiff = canOpenDiff
                window.makeKeyAndOrderFront(nil)
                return
            }
            showWindow(request: request, file: file, canOpenDiff: canOpenDiff)
        }

        func tearDown() {
            actions.openDiff = nil
            actions.close = nil
            closeWindow()
            hostView = nil
        }

        private func makeRootView(
            request: MergeReferenceDetailRequest,
            file: FileDiff?,
            canOpenDiff: Bool
        ) -> MergeReferenceDetailCard {
            let actions = self.actions
            return MergeReferenceDetailCard(
                request: request,
                file: file,
                onOpenDiff: canOpenDiff ? { actions.openDiff?() } : nil,
                onClose: { actions.close?() }
            )
        }

        private func showWindow(
            request: MergeReferenceDetailRequest,
            file: FileDiff?,
            canOpenDiff: Bool
        ) {
            let initialSize = self.initialWindowSize()
            let hosting = NSHostingView(
                rootView: makeRootView(
                    request: request,
                    file: file,
                    canOpenDiff: canOpenDiff
                )
            )
            // 使用 frame-based 的 NSHostingView，避免嵌套宿主视图触发窗口约束更新循环。
            hosting.sizingOptions = []
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            hosting.frame = NSRect(origin: .zero, size: initialSize)
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: initialSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = request.detailTitle
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.minSize = MergeReferenceDetailWindowSizeStore.minimumSize
            window.delegate = self
            for button in [
                NSWindow.ButtonType.closeButton,
                .miniaturizeButton,
                .zoomButton,
            ] {
                window.standardWindowButton(button)?.isHidden = true
            }
            window.contentView = hosting
            window.setFrame(NSRect(origin: .zero, size: initialSize), display: false)
            self.window = window
            self.hosting = hosting
            presentedRequest = request
            presentedFile = file
            presentedCanOpenDiff = canOpenDiff
            position(window: window, size: initialSize)
            window.makeKeyAndOrderFront(nil)
        }

        private func initialWindowSize() -> NSSize {
            let screen = hostView?.window?.screen ?? NSScreen.main
            let preferred = MergeReferenceDetailWindowSizeStore.load()
                ?? MergeReferenceDetailWindowSizeStore.defaultSize
            return MergeReferenceDetailWindowSizeStore.clamped(
                preferred,
                visibleFrame: screen?.visibleFrame
            )
        }

        private func position(window: NSWindow, size: NSSize) {
            guard let host = hostView?.window, host !== window else {
                window.center()
                return
            }
            let screen = host.screen ?? window.screen ?? NSScreen.main
            let visible = screen?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var origin = NSPoint(
                x: host.frame.midX - size.width / 2,
                y: host.frame.midY - size.height / 2
            )
            origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - size.width))
            origin.y = min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - size.height))
            window.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
            guard sender === window else { return frameSize }
            return NSSize(
                width: max(frameSize.width, MergeReferenceDetailWindowSizeStore.minimumSize.width),
                height: max(frameSize.height, MergeReferenceDetailWindowSizeStore.minimumSize.height)
            )
        }

        func windowDidEndLiveResize(_ notification: Notification) {
            guard let resized = notification.object as? NSWindow, resized === window else { return }
            MergeReferenceDetailWindowSizeStore.save(resized.frame.size)
        }

        func windowWillClose(_ notification: Notification) {
            guard let closed = notification.object as? NSWindow, closed === window else { return }
            MergeReferenceDetailWindowSizeStore.save(closed.frame.size)
            window = nil
            hosting = nil
            presentedRequest = nil
            presentedFile = nil
            presentedCanOpenDiff = false
            actions.close?()
        }

        private func closeWindow() {
            guard let window else { return }
            window.delegate = nil
            window.close()
            self.window = nil
            hosting = nil
            presentedRequest = nil
            presentedFile = nil
            presentedCanOpenDiff = false
        }
    }

}

/// 记住修改详情窗口上次调整后的尺寸，重新打开拓扑/引用树详情时沿用。
enum MergeReferenceDetailWindowSizeStore {
    static let widthKey = "settings.mergeReferenceDetailWindowSize.width"
    static let heightKey = "settings.mergeReferenceDetailWindowSize.height"
    static let defaultSize = NSSize(width: 840, height: 560)
    static let minimumSize = NSSize(width: 520, height: 360)

    static func load(defaults: UserDefaults = .standard) -> NSSize? {
        guard defaults.object(forKey: widthKey) != nil,
              defaults.object(forKey: heightKey) != nil else {
            return nil
        }
        let width = defaults.double(forKey: widthKey)
        let height = defaults.double(forKey: heightKey)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return NSSize(width: width, height: height)
    }

    static func save(_ size: NSSize, defaults: UserDefaults = .standard) {
        guard size.width.isFinite, size.height.isFinite,
              size.width >= minimumSize.width,
              size.height >= minimumSize.height else { return }
        defaults.set(Double(size.width), forKey: widthKey)
        defaults.set(Double(size.height), forKey: heightKey)
    }

    static func clamped(_ size: NSSize, visibleFrame: NSRect?) -> NSSize {
        let maxWidth = visibleFrame.map { max(minimumSize.width, $0.width - 40) } ?? size.width
        let maxHeight = visibleFrame.map { max(minimumSize.height, $0.height - 40) } ?? size.height
        return NSSize(
            width: min(max(size.width, minimumSize.width), maxWidth),
            height: min(max(size.height, minimumSize.height), maxHeight)
        )
    }
}

private extension MergeReferenceDetailWindowPresenter {
    final class HostView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

private extension MergeReferenceDetailRequest {
    var detailTitle: String {
        if kind == .method, let symbol {
            if let line = symbol.lineLabel {
                return "\(symbol.name) · \(symbol.filePath):\(line)"
            }
            return "\(symbol.name) · \(symbol.filePath)"
        }
        return (filePath as NSString).lastPathComponent
    }
}

struct MergeReferenceDetailCard: View {
    let request: MergeReferenceDetailRequest
    let file: FileDiff?
    let onOpenDiff: (() -> Void)?
    let onClose: () -> Void

    private var fileName: String {
        (request.filePath as NSString).lastPathComponent
    }

    private var title: String {
        if request.kind == .method, let symbol = request.symbol {
            return symbolTitle(symbol)
        }
        return fileName
    }

    private var subtitle: String {
        if request.kind == .method, let symbol = request.symbol {
            if let line = symbol.lineLabel {
                return "\(symbol.filePath):\(line)"
            }
            return symbol.filePath
        }
        return request.filePath
    }

    private var accent: Color {
        if request.kind == .method, let symbol = request.symbol {
            return symbol.isModified ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextSecondary
        }
        return KnotTheme.Colors.nimbleModified
    }

    private var syntaxLanguage: SyntaxLanguage {
        SyntaxLanguage(pathExtension: (request.filePath as NSString).pathExtension)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if request.kind == .file, !request.modifiedMethods.isEmpty {
                methodStrip
            }
            KnotDivider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if file != nil || onOpenDiff != nil {
                KnotDivider()
                footer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(accent.opacity(0.12))
                        .frame(width: 34, height: 34)
                    if request.kind == .file {
                        FileTypeIcon(path: request.filePath, size: 17)
                    } else if let symbol = request.symbol {
                        Image(systemName: symbolIcon(symbol.kind))
                            .font(KnotTheme.Fonts.bodySemibold)
                            .foregroundStyle(accent)
                    } else {
                        Image(systemName: "doc.text")
                            .font(KnotTheme.Fonts.bodySemibold)
                            .foregroundStyle(accent)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: title)
                            .font(KnotTheme.Fonts.sheetTitle)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        headerBadges
                    }
                    Text(verbatim: subtitle)
                        .font(KnotTheme.Fonts.footnoteMono)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(subtitle)
                }
            }
            .overlay(MergeReviewWindowDragArea())

            Spacer(minLength: 8)

            if let file, file.additions + file.removals > 0 {
                HStack(spacing: 4) {
                    Text(verbatim: "+\(file.additions)")
                        .foregroundStyle(KnotTheme.Colors.nimblePositive)
                    Text(verbatim: "-\(file.removals)")
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
            }

            KnotCloseButton(
                diameter: 22,
                accessibilityLabel: L10n.t("关闭修改详情")
            ) {
                onClose()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var headerBadges: some View {
        if request.isReviewed {
            badge(L10n.t("已看"), color: KnotTheme.Colors.nimblePositive)
        }
        if request.kind == .method, let symbol = request.symbol {
            if symbol.isModified {
                badge(L10n.t("修改"), color: KnotTheme.Colors.nimbleModified)
            } else if symbol.isInModifiedFile {
                badge(L10n.t("修改文件"), color: KnotTheme.Colors.nimbleTextSecondary)
            } else {
                badge(L10n.t("引用位置"), color: KnotTheme.Colors.nimbleTextSecondary)
            }
            if let direct = request.directChildCount {
                badge(L10n.tFormat("直接引用 %d", direct), color: KnotTheme.Colors.nimbleTextSecondary)
            }
            if let nodes = request.descendantNodeCount {
                badge(L10n.tFormat("下级方法 %d", nodes), color: KnotTheme.Colors.nimbleTextSecondary)
            }
            if let files = request.descendantFileCount {
                badge(L10n.tFormat("下级文件 %d", files), color: KnotTheme.Colors.nimbleModified)
            }
        } else {
            if let file, let status = changeLabel(file) {
                badge(L10n.t(status), color: changeColor(file))
            }
            if let count = request.modifiedSymbolCount {
                badge(L10n.tFormat("修改 %d", count), color: KnotTheme.Colors.nimbleTextSecondary)
            }
            if let files = request.descendantFileCount {
                badge(L10n.tFormat("下级文件 %d", files), color: KnotTheme.Colors.nimbleModified)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(color.opacity(0.12), in: Capsule())
            .lineLimit(1)
    }

    private var methodStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                Text(L10n.t("修改方法"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                ForEach(request.modifiedMethods, id: \.self) { name in
                    Text(verbatim: name)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(KnotTheme.Colors.nimbleModified.opacity(0.10), in: Capsule())
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Diff / detail content

    private struct PreviewHunk {
        let hunk: DiffHunk
        let lineIndices: [Int]
    }

    private struct PreviewContent {
        let hunks: [PreviewHunk]
        let isTruncated: Bool
        let note: String?
    }

    private static let maxPreviewLines = 500

    @ViewBuilder
    private var content: some View {
        if let file, file.kind != .binary, !file.hunks.isEmpty {
            diffContent(file)
        } else if request.kind == .method,
                  let symbol = request.symbol,
                  !symbol.isModified {
            noticeContent(L10n.t("该引用方法所在文件未修改，没有可显示的代码差异。"))
        } else if let file, let notice = file.notice {
            noticeContent(notice)
        } else {
            noticeContent(L10n.t("该文件没有可显示的文本差异。"))
        }
    }

    private func fullPreview(for file: FileDiff) -> PreviewContent {
        var remaining = Self.maxPreviewLines
        var hunks: [PreviewHunk] = []
        var truncated = false
        for hunk in file.hunks {
            if remaining <= 0 {
                truncated = true
                break
            }
            let take = min(hunk.lines.count, remaining)
            hunks.append(
                PreviewHunk(hunk: hunk, lineIndices: Array(0..<take))
            )
            remaining -= take
            if take < hunk.lines.count {
                truncated = true
                break
            }
        }
        return PreviewContent(hunks: hunks, isTruncated: truncated, note: nil)
    }

    /// Keeps hunks that intersect the declaration's line range (old or new
    /// coordinates, covering deleted declarations and shifted diffs). If the
    /// method itself is unchanged, the file-level diff is shown with a note.
    private func focusedPreview(
        for file: FileDiff,
        startLine: Int,
        endLine: Int
    ) -> PreviewContent {
        let lower = min(startLine, endLine)
        let upper = max(startLine, endLine)
        var remaining = Self.maxPreviewLines
        var hunks: [PreviewHunk] = []
        var truncated = false
        for hunk in file.hunks {
            let newUpper = hunk.newStart + max(hunk.newCount, 1) - 1
            let oldUpper = hunk.oldStart + max(hunk.oldCount, 1) - 1
            let touchesNew = lower <= newUpper && upper >= hunk.newStart
            let touchesOld = lower <= oldUpper && upper >= hunk.oldStart
            guard touchesNew || touchesOld else { continue }
            if remaining <= 0 {
                truncated = true
                break
            }
            let take = min(hunk.lines.count, remaining)
            hunks.append(
                PreviewHunk(hunk: hunk, lineIndices: Array(0..<take))
            )
            remaining -= take
            if take < hunk.lines.count {
                truncated = true
                break
            }
        }
        return PreviewContent(hunks: hunks, isTruncated: truncated, note: nil)
    }

    private func previewContent(for file: FileDiff) -> PreviewContent {
        if request.kind == .method, let symbol = request.symbol {
            if !symbol.isModified {
                var full = fullPreview(for: file)
                full = PreviewContent(
                    hunks: full.hunks,
                    isTruncated: full.isTruncated,
                    note: L10n.t("该方法未被修改，以下显示所在文件的修改内容。")
                )
                return full
            }
            if let start = symbol.startLine {
                let focused = focusedPreview(
                    for: file,
                    startLine: start,
                    endLine: symbol.endLine ?? start
                )
                if !focused.hunks.isEmpty {
                    return focused
                }
                var fallback = fullPreview(for: file)
                fallback = PreviewContent(
                    hunks: fallback.hunks,
                    isTruncated: fallback.isTruncated,
                    note: L10n.t("未能在差异中定位该方法的修改行，以下显示所在文件修改内容。")
                )
                return fallback
            }
        }
        return fullPreview(for: file)
    }

    private func diffContent(_ file: FileDiff) -> some View {
        let preview = previewContent(for: file)
        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if file.isTruncated || preview.isTruncated {
                    Text(L10n.t("Diff 过大，仅显示前一部分内容"))
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                }
                if let note = preview.note {
                    Text(verbatim: note)
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(KnotTheme.Colors.nimbleControlFill.opacity(0.55))
                }
                ForEach(preview.hunks.indices, id: \.self) { index in
                    let item = preview.hunks[index]
                    hunkHeader(item.hunk)
                    ForEach(item.lineIndices, id: \.self) { lineIndex in
                        MergeModificationDiffLine(
                            line: item.hunk.lines[lineIndex],
                            language: syntaxLanguage
                        )
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .background(KnotTheme.Colors.nimbleBackground)
    }

    private func hunkHeader(_ hunk: DiffHunk) -> some View {
        let section = hunk.section.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@"
        return HStack(spacing: 5) {
            Text(verbatim: range)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
            if !section.isEmpty {
                Text(verbatim: section)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KnotTheme.Colors.nimbleControlFill.opacity(0.55))
    }

    private func noticeContent(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 23))
                .foregroundStyle(.tertiary)
            Text(verbatim: message)
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let file {
                if let status = changeLabel(file) {
                    Text(verbatim: L10n.t(status))
                        .font(KnotTheme.Fonts.microSemibold)
                        .foregroundStyle(changeColor(file))
                }
                if !file.hunks.isEmpty {
                    Text(verbatim: L10n.tFormat("%d 块", file.hunks.count))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            if let onOpenDiff {
                Button(action: onOpenDiff) {
                    HStack(spacing: 4) {
                        Text(L10n.t("查看完整差异"))
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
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

/// One wrapped diff line inside the modification detail popup. Text wraps
/// instead of truncating so modified content stays readable.
private struct MergeModificationDiffLine: View {
    let line: DiffLine
    let language: SyntaxLanguage
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true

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
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 34, alignment: .trailing)
            Text(verbatim: marker)
                .font(KnotTheme.Fonts.footnoteSemiboldMono)
                .foregroundStyle(markerColor)
                .frame(width: 16, alignment: .center)
            Text(SyntaxHighlighter.highlighted(
                line.text.isEmpty ? " " : line.text,
                language: language,
                enabled: syntaxHighlighting,
                appearance: colorScheme == .dark ? "dark" : "light"
            ))
                .font(KnotTheme.Fonts.footnoteMono)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
    }
}
