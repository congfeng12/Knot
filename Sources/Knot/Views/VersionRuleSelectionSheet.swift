import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// 在设置页弹出版本号文件内容，让用户鼠标框选版本号并生成正则匹配规则。
struct VersionRuleSelectionSheet: View {
    let filePath: String
    let fileURL: URL
    let initialKind: ReleaseVersionFileRule.Kind
    let initialFieldOrPattern: String
    let onApply: (ReleaseVersionFileRule.Kind, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var content = ""
    @State private var loadError: String?
    @State private var selectedRange = NSRange(location: 0, length: 0)
    @State private var savedSelectionRange: NSRange?
    @State private var selectedText = ""
    @State private var generatedKind: ReleaseVersionFileRule.Kind = .regex
    @State private var generatedFieldOrPattern = ""
    @State private var hasGeneratedRule = false
    @State private var patternError: String?
    @State private var isLoaded = false

    private var fileExtension: String {
        (fileURL.pathExtension.isEmpty
            ? (filePath as NSString).pathExtension
            : fileURL.pathExtension).lowercased()
    }

    private var isYAMLFile: Bool {
        fileExtension == "yaml" || fileExtension == "yml"
    }

    private var syntaxLanguage: SyntaxLanguage {
        SyntaxLanguage(pathExtension: fileExtension)
    }

    private var previewText: String {
        hasGeneratedRule ? generatedFieldOrPattern : ""
    }

    private var generatedRuleSummaryTitle: String {
        generatedKind == .yaml ? L10n.t("生成的 YAML 字段规则") : L10n.t("生成的正则规则")
    }

    private var applyButtonTitle: String {
        generatedKind == .yaml && hasGeneratedRule
            ? L10n.t("应用 YAML 字段规则")
            : L10n.t("生成并应用正则")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let loadError {
                Text(verbatim: loadError)
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            } else {
                selectionEditor
                selectionSummary
            }
            KnotDivider()
            footer
        }
        .padding(18)
        .frame(width: 680, height: 560)
        .knotSheetSurface()
        .onAppear(perform: loadFile)
        .onChange(of: selectedRange) { _, _ in
            regeneratePattern()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "text.cursor")
                .font(KnotTheme.Fonts.sheetTitle)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("框选版本号生成规则"))
                    .font(KnotTheme.Fonts.largeTitle)
                Text(verbatim: filePath)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(filePath)
                Text(L10n.t(isYAMLFile
                    ? "在下方文件内容中框选版本号或前面的变量名，YAML 会自动使用字段规则更新对应值，无需正则；未识别到字段时再生成正则。"
                    : "在下方文件内容中拖动鼠标框选当前版本号，系统会根据所在行上下文生成并应用正则规则（捕获组 1 为版本号）。"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var selectionEditor: some View {
        VersionFileTextView(
            text: content,
            language: syntaxLanguage,
            initialSelection: savedSelectionRange ?? NSRange(location: 0, length: 0),
            selectedText: $selectedText,
            selectedRange: $selectedRange
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KnotTheme.Colors.nimbleCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }

    private var selectionSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(L10n.t("已选文本"))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(.secondary)
                Text(verbatim: selectedText.isEmpty ? L10n.t("未选择") : selectedText)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        selectedText.isEmpty
                            ? KnotTheme.Colors.nimbleTextTertiary
                            : KnotTheme.Colors.nimblePositive
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(generatedRuleSummaryTitle)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: previewText.isEmpty ? "—" : previewText)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.vertical, 2)
            }
            .frame(height: 30)
            .padding(.horizontal, 9)
            .background(
                KnotTheme.Colors.nimbleControlFill,
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
            if let patternError {
                Text(verbatim: patternError)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
            } else if selectedRange.length > 0 && hasGeneratedRule {
                Text(L10n.t(generatedKind == .yaml
                    ? "应用后将使用「YAML 字段」规则，直接按所选字段名更新后面的值，无需编写正则。"
                    : "应用后该规则类型将切换为「正则」，并自动保存到当前项目配置。"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(L10n.t("取消")) {
                dismiss()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)

            Button(applyButtonTitle) {
                guard hasGeneratedRule else { return }
                onApply(generatedKind, generatedFieldOrPattern)
                dismiss()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.primary))
            .keyboardShortcut(.defaultAction)
            .disabled(!hasGeneratedRule)
        }
    }

    private func loadFile() {
        guard !isLoaded else { return }
        isLoaded = true
        do {
            let data = try Data(contentsOf: fileURL)
            guard data.count <= 2 * 1024 * 1024 else {
                loadError = L10n.t("文件过大（超过 2 MB），无法在设置中打开框选。")
                return
            }
            guard let text = String(data: data, encoding: .utf8) else {
                loadError = L10n.t("文件不是 UTF-8 文本，无法框选生成规则。")
                return
            }
            content = text
            let initialRule = ReleaseVersionFileRule(
                filePath: filePath,
                kind: initialKind,
                fieldOrPattern: initialFieldOrPattern
            )
            let savedRange: NSRange?
            if initialKind == .regex {
                savedRange = VersionRulePatternGenerator.captureRange(
                    of: initialFieldOrPattern,
                    in: text
                )
            } else {
                savedRange = initialRule.matchedValueRange(in: text)
            }
            if let savedRange {
                // 重新打开已保存规则时恢复上次框选的版本号范围并保持原规则。
                savedSelectionRange = savedRange
                selectedRange = savedRange
                selectedText = (text as NSString).substring(with: savedRange)
                generatedKind = initialKind
                generatedFieldOrPattern = initialFieldOrPattern
                hasGeneratedRule = true
                patternError = nil
            } else {
                savedSelectionRange = nil
                selectedRange = NSRange(location: 0, length: 0)
                selectedText = ""
                generatedKind = .regex
                generatedFieldOrPattern = ""
                hasGeneratedRule = false
                patternError = nil
            }
        } catch {
            loadError = L10n.tFormat("无法读取文件：%@", error.localizedDescription)
        }
    }

    private func regeneratePattern() {
        guard !content.isEmpty else {
            generatedKind = .regex
            generatedFieldOrPattern = ""
            hasGeneratedRule = false
            patternError = nil
            return
        }
        if let savedSelectionRange,
           selectedRange == savedSelectionRange,
           !initialFieldOrPattern.isEmpty {
            generatedKind = initialKind
            generatedFieldOrPattern = initialFieldOrPattern
            hasGeneratedRule = true
            patternError = nil
            return
        }
        guard selectedRange.length > 0 else {
            generatedKind = .regex
            generatedFieldOrPattern = ""
            hasGeneratedRule = false
            patternError = nil
            return
        }
        if isYAMLFile,
           let key = VersionRulePatternGenerator.yamlFieldName(
               in: content,
               selectedRange: selectedRange
           ) {
            generatedKind = .yaml
            generatedFieldOrPattern = key
            hasGeneratedRule = true
            patternError = nil
            return
        }
        do {
            generatedKind = .regex
            generatedFieldOrPattern = try VersionRulePatternGenerator.pattern(
                in: content,
                selectedRange: selectedRange
            )
            hasGeneratedRule = true
            patternError = nil
        } catch {
            generatedKind = .regex
            generatedFieldOrPattern = ""
            hasGeneratedRule = false
            patternError = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }
}

/// 可鼠标框选的只读 NSTextView，选区使用 UTF-16 NSRange 同步回 SwiftUI。
private struct VersionFileTextView: NSViewRepresentable {
    let text: String
    let language: SyntaxLanguage
    /// 首次显示时恢复并高亮的已保存选区。
    let initialSelection: NSRange
    @Binding var selectedText: String
    @Binding var selectedRange: NSRange

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.drawsBackground = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: scrollView.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        applyText(text, to: textView)
        textView.delegate = context.coordinator
        context.coordinator.textView = textView
        scrollView.documentView = textView
        context.coordinator.applyInitialSelectionIfNeeded(to: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != text {
            applyText(text, to: textView)
            context.coordinator.didApplyInitialSelection = false
        }
        context.coordinator.applyInitialSelectionIfNeeded(to: textView)
    }

    private func applyText(_ text: String, to textView: NSTextView) {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let attributed = SyntaxHighlighter.attributedString(
            text,
            language: language,
            font: font
        )
        textView.textStorage?.setAttributedString(attributed)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: VersionFileTextView
        weak var textView: NSTextView?
        var didApplyInitialSelection = false
        private var highlightedRange: NSRange?

        init(parent: VersionFileTextView) {
            self.parent = parent
        }

        func applyInitialSelectionIfNeeded(to textView: NSTextView) {
            guard !didApplyInitialSelection else { return }
            let range = parent.initialSelection
            let length = (textView.string as NSString).length
            guard range.location != NSNotFound,
                  range.length > 0,
                  range.location >= 0,
                  NSMaxRange(range) <= length else {
                return
            }
            didApplyInitialSelection = true
            highlightedRange = range
            textView.setSelectedRange(range)
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView, self.highlightedRange == range else { return }
                self.applyTemporaryHighlight(range, to: textView)
                textView.scrollRangeToVisible(range)
            }
        }

        private func applyTemporaryHighlight(_ range: NSRange, to textView: NSTextView) {
            guard let layoutManager = textView.layoutManager else { return }
            if let previous = highlightedRange, previous != range {
                layoutManager.removeTemporaryAttribute(
                    .backgroundColor,
                    forCharacterRange: previous
                )
            }
            layoutManager.addTemporaryAttribute(
                .backgroundColor,
                value: NSColor.controlAccentColor.withAlphaComponent(0.28),
                forCharacterRange: range
            )
            highlightedRange = range
        }

        private func clearTemporaryHighlight(in textView: NSTextView) {
            guard let highlightedRange else { return }
            textView.layoutManager?.removeTemporaryAttribute(
                .backgroundColor,
                forCharacterRange: highlightedRange
            )
            self.highlightedRange = nil
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let range = textView.selectedRange()
            if let highlightedRange, range != highlightedRange {
                clearTemporaryHighlight(in: textView)
            }
            let selected = (textView.string as NSString).substring(with: range)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.parent.selectedRange = range
                self.parent.selectedText = selected
            }
        }
    }
}
