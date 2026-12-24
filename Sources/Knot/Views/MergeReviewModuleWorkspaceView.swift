import DesignSystem
import GitKit
import SwiftUI

/// 方案一：模块评审工作台。
/// 按模块聚合本次合并评审的修改文件，按阅读顺序展示修改声明与内嵌差异，
/// 右侧固定显示选中文件的影响范围与调用方信息；不依赖 AI。
struct MergeReviewModuleWorkspaceView: View {
    let workspace: MergeReviewModuleWorkspace
    let highlightedFilePath: String?
    let onOpenFileDiff: (String) -> Void
    let reviewedFilePaths: Set<String>
    let onToggleReviewed: (String) -> Void

    @State private var selectedModuleID: String?
    @State private var selectedFilePath: String?

    init(
        workspace: MergeReviewModuleWorkspace,
        highlightedFilePath: String?,
        onOpenFileDiff: @escaping (String) -> Void,
        reviewedFilePaths: Set<String>,
        onToggleReviewed: @escaping (String) -> Void
    ) {
        self.workspace = workspace
        self.highlightedFilePath = highlightedFilePath
        self.onOpenFileDiff = onOpenFileDiff
        self.reviewedFilePaths = reviewedFilePaths
        self.onToggleReviewed = onToggleReviewed
        let initialFile = highlightedFilePath.flatMap { path in
            workspace.modules.flatMap(\.files).first {
                $0.displayPath == path || $0.filePath == path
            }
        }
        let initialModule = initialFile.flatMap { file in
            workspace.modules.first { module in
                module.files.contains { $0.filePath == file.filePath }
            }
        }
        _selectedModuleID = State(initialValue: initialModule?.id)
        _selectedFilePath = State(initialValue: initialFile?.displayPath)
    }

    private var activeModule: MergeReviewModule? {
        if let selectedModuleID,
           let module = workspace.modules.first(where: { $0.id == selectedModuleID }) {
            return module
        }
        return workspace.modules.first
    }

    private var activeFile: MergeReviewModuleFile? {
        guard let module = activeModule else { return nil }
        if let selectedFilePath,
           let file = module.files.first(where: {
               $0.displayPath == selectedFilePath || $0.filePath == selectedFilePath
           }) {
            return file
        }
        return module.files.first
    }

    private var reviewedCount: Int {
        workspace.allFiles.filter { reviewedFilePaths.contains($0.filePath) }.count
    }

    var body: some View {
        HStack(spacing: 0) {
            moduleSidebar
                .frame(width: 218)
                .fixedSize(horizontal: true, vertical: false)

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(width: 1)

            if let module = activeModule {
                moduleCenter(module)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("没有需要评审的模块"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(width: 1)

            inspector
                .frame(width: 228)
                .fixedSize(horizontal: true, vertical: false)
        }
        .background(KnotTheme.Colors.nimbleBackground)
        .onChange(of: highlightedFilePath) { _, path in
            guard let path,
                  let module = workspace.modules.first(where: { module in
                      module.files.contains(where: {
                          $0.displayPath == path || $0.filePath == path
                      })
                  }) else { return }
            selectedModuleID = module.id
            if let file = module.files.first(where: {
                $0.displayPath == path || $0.filePath == path
            }) {
                selectedFilePath = file.displayPath
            }
        }
    }

    // MARK: - Left module rail

    private var moduleSidebar: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text(L10n.t("评审模块"))
                    .font(KnotTheme.Fonts.bodySemibold)
                Spacer(minLength: 0)
                Text(verbatim: "\(workspace.modules.count)")
                    .font(KnotTheme.Fonts.captionMediumMono)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .frame(height: 15)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(L10n.t("模块化评审进度"))
                        .font(KnotTheme.Fonts.footnoteMedium)
                    Spacer(minLength: 0)
                    Text(verbatim: L10n.tFormat("%d / %d 已看", reviewedCount, workspace.totalFileCount))
                        .font(KnotTheme.Fonts.footnoteMono)
                        .foregroundStyle(.secondary)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(KnotTheme.Colors.nimbleControlFill)
                        Capsule()
                            .fill(KnotTheme.Colors.nimbleModified)
                            .frame(
                                width: max(
                                    workspace.totalFileCount > 0 ? 4 : 0,
                                    proxy.size.width * CGFloat(reviewedCount)
                                        / CGFloat(max(workspace.totalFileCount, 1))
                                )
                            )
                    }
                }
                .frame(height: 4)
                Text(L10n.t("按路径与引用关系聚合；不调用 AI"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
            .padding(9)
            .background(
                KnotTheme.Colors.nimbleCardBackground,
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder.opacity(0.55), lineWidth: 0.5)
            )

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 6) {
                    ForEach(workspace.modules) { module in
                        moduleRow(module)
                    }
                }
                .padding(.vertical, 1)
            }

            Text(L10n.t("入口与核心逻辑优先阅读；未修改上下文在引用树与影响面板中按需查看。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))
    }

    private func moduleRow(_ module: MergeReviewModule) -> some View {
        let selected = module.id == activeModule?.id
        let reviewed = module.files.filter { reviewedFilePaths.contains($0.filePath) }.count
        return Button {
            selectedModuleID = module.id
            selectedFilePath = module.files.first?.displayPath
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(verbatim: module.title)
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(
                            selected ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextPrimary
                        )
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 2)
                    if reviewed > 0 {
                        Image(systemName: reviewed == module.files.count ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(
                                reviewed == module.files.count
                                    ? KnotTheme.Colors.nimblePositive
                                    : KnotTheme.Colors.nimbleModified
                            )
                    }
                }
                HStack(spacing: 4) {
                    Text(verbatim: L10n.tFormat("%d 文件", module.files.count))
                    Text(verbatim: "·")
                    Text(verbatim: L10n.tFormat("%d 修改", module.modifiedDeclarationCount))
                    if !module.modifiedCallerFiles.isEmpty {
                        Text(verbatim: "·")
                        Text(verbatim: L10n.tFormat("调用方 %d", module.modifiedCallerFiles.count))
                    }
                }
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                HStack(spacing: 4) {
                    Text(verbatim: L10n.tFormat("%d / %d", reviewed, module.files.count))
                        .font(KnotTheme.Fonts.footnoteMono)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                    ForEach(roleSummary(for: module), id: \.role) { item in
                        Text(verbatim: "\(item.count)")
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(item.role.color)
                            .padding(.horizontal, 4)
                            .frame(height: 14)
                            .background(item.role.color.opacity(0.10), in: Capsule())
                            .help(item.role.title)
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                    .fill(
                        selected
                            ? KnotTheme.Colors.nimbleModified.opacity(0.10)
                            : KnotTheme.Colors.nimbleCardBackground.opacity(0.55)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                    .strokeBorder(
                        selected
                            ? KnotTheme.Colors.nimbleModified.opacity(0.42)
                            : KnotTheme.Colors.nimbleCardBorder.opacity(0.45),
                        lineWidth: selected ? 0.8 : 0.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private struct RoleCount {
        let role: MergeReviewModuleRole
        let count: Int
    }

    private func roleSummary(for module: MergeReviewModule) -> [RoleCount] {
        MergeReviewModuleRole.allCases.compactMap { role in
            let count = module.fileCount(for: role)
            return count > 0 ? RoleCount(role: role, count: count) : nil
        }
    }

    // MARK: - Center module stream

    private func moduleCenter(_ module: MergeReviewModule) -> some View {
        let reviewed = module.files.filter { reviewedFilePaths.contains($0.filePath) }.count
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 7) {
                    Text(verbatim: module.title)
                        .font(KnotTheme.Fonts.sheetTitle)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: L10n.tFormat("%d 文件", module.files.count))
                        .font(KnotTheme.Fonts.footnoteMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(KnotTheme.Colors.nimbleModified.opacity(0.10), in: Capsule())
                    Text(verbatim: L10n.tFormat("%d 修改声明", module.modifiedDeclarationCount))
                        .font(KnotTheme.Fonts.footnoteMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                    Spacer(minLength: 0)
                    Text(verbatim: L10n.tFormat("已看 %d / %d", reviewed, module.files.count))
                        .font(KnotTheme.Fonts.footnoteMono)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    ForEach(roleSummary(for: module), id: \.role) { item in
                        HStack(spacing: 3) {
                            Circle()
                                .fill(item.role.color)
                                .frame(width: 5, height: 5)
                            Text(verbatim: item.role.title)
                                .font(KnotTheme.Fonts.footnote)
                                .foregroundStyle(.secondary)
                            Text(verbatim: "\(item.count)")
                                .font(KnotTheme.Fonts.footnoteSemiboldMono)
                                .foregroundStyle(item.role.color)
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 19)
                        .background(item.role.color.opacity(0.08), in: Capsule())
                    }
                    if !module.modifiedCallerFiles.isEmpty || !module.unmodifiedCallerFiles.isEmpty {
                        Text(verbatim: L10n.tFormat(
                            "调用方：修改 %d · 未修改 %d",
                            module.modifiedCallerFiles.count,
                            module.unmodifiedCallerFiles.count
                        ))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 9)
            .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            if module.files.isEmpty {
                Text(L10n.t("当前模块没有修改文件"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(module.files) { file in
                            moduleFileCard(file)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func moduleFileCard(_ file: MergeReviewModuleFile) -> some View {
        let selected = activeFile?.displayPath == file.displayPath
        let reviewed = reviewedFilePaths.contains(file.filePath)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Text(verbatim: file.role.title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(file.role.color)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(file.role.color.opacity(0.11), in: Capsule())
                    .padding(.top, 1)
                FileTypeIcon(path: file.filePath, size: 14)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(verbatim: (file.filePath as NSString).lastPathComponent)
                            .font(KnotTheme.Fonts.smallSemiboldMono)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        moduleChangeBadge(file.file)
                    }
                    Text(verbatim: file.displayPath)
                        .font(KnotTheme.Fonts.captionMono)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(file.displayPath)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(verbatim: "+\(file.additions)")
                            .foregroundStyle(KnotTheme.Colors.nimblePositive)
                        Text(verbatim: "-\(file.removals)")
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    }
                    .font(KnotTheme.Fonts.footnoteSemiboldMono)
                    Text(verbatim: L10n.tFormat("%d 块", file.file.hunks.count))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                }
            }

            if !file.modifiedSymbols.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(file.modifiedSymbols.prefix(6)) { symbol in
                            HStack(spacing: 3) {
                                Image(systemName: moduleSymbolIcon(symbol.kind))
                                    .font(.system(size: 8.5, weight: .medium))
                                Text(verbatim: symbol.name)
                                    .lineLimit(1)
                                if let line = symbol.lineLabel {
                                    Text(verbatim: line)
                                        .font(KnotTheme.Fonts.captionMono)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(KnotTheme.Colors.nimbleModified)
                            .padding(.horizontal, 5)
                            .frame(height: 18)
                            .background(KnotTheme.Colors.nimbleModified.opacity(0.08), in: Capsule())
                        }
                        if file.modifiedSymbols.count > 6 {
                            Text(verbatim: "+\(file.modifiedSymbols.count - 6)")
                                .font(KnotTheme.Fonts.footnoteMedium)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if file.snippets.isEmpty {
                Text(verbatim: file.file.kind == .binary
                    ? L10n.t("二进制文件，不显示内嵌差异")
                    : L10n.t("没有可显示的文本差异"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 2)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(file.snippets) { snippet in
                        moduleSnippet(snippet)
                    }
                    if file.omittedHunkCount > 0 || file.omittedLineCount > 0 {
                        Text(verbatim: L10n.tFormat(
                            "已折叠其余 %d 块 / %d 行，点击「查看完整差异」阅读全文",
                            file.omittedHunkCount,
                            file.omittedLineCount
                        ))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                    }
                }
            }

            HStack(spacing: 8) {
                if file.file.isTruncated {
                    Text(L10n.t("Diff 过大，仅显示前一部分内容"))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                }
                Spacer(minLength: 0)
                Button(L10n.t("查看完整差异")) {
                    selectedModuleID = activeModule?.id
                    selectedFilePath = file.displayPath
                    onOpenFileDiff(file.filePath)
                }
                .buttonStyle(.plain)
                .font(KnotTheme.Fonts.footnoteMedium)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                .help(L10n.t("在代码差异标签页查看该文件完整修改"))

                Button {
                    toggleReviewed(file.filePath)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: reviewed ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 10, weight: .semibold))
                        Text(verbatim: reviewed ? L10n.t("已看") : L10n.t("标为已看"))
                    }
                }
                .buttonStyle(.plain)
                .font(KnotTheme.Fonts.footnoteMedium)
                .foregroundStyle(
                    reviewed ? KnotTheme.Colors.nimblePositive : KnotTheme.Colors.nimbleTextSecondary
                )
                .help(reviewed ? L10n.t("取消已看标记") : L10n.t("标为已看"))
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .fill(KnotTheme.Colors.nimbleCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(
                    selected
                        ? KnotTheme.Colors.nimbleModified.opacity(0.60)
                        : KnotTheme.Colors.nimbleCardBorder.opacity(0.55),
                    lineWidth: selected ? 1.2 : 0.5
                )
        )
        .shadow(
            color: selected ? KnotTheme.Elevation.selectionShadow : .clear,
            radius: selected ? KnotTheme.Elevation.selectionRadius : 0,
            y: selected ? KnotTheme.Elevation.selectionY : 0
        )
        .contentShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous))
        .onTapGesture {
            selectedModuleID = activeModule?.id
            selectedFilePath = file.displayPath
        }
    }

    private func moduleSnippet(_ snippet: MergeReviewModuleSnippet) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text(verbatim: snippet.header)
                    .font(KnotTheme.Fonts.captionMono)
                    .foregroundStyle(.tertiary)
                if !snippet.section.isEmpty {
                    Text(verbatim: snippet.section)
                        .font(KnotTheme.Fonts.captionMono)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 19)
            .background(KnotTheme.Colors.nimbleControlFill.opacity(0.50))

            ForEach(snippet.lines) { line in
                HStack(spacing: 0) {
                    Text(verbatim: lineNumber(line))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .frame(width: 31, alignment: .trailing)
                        .padding(.trailing, 6)
                    Text(verbatim: line.kind == .addition ? "+" : (line.kind == .deletion ? "-" : " "))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(
                            line.kind == .addition
                                ? KnotTheme.Colors.nimblePositive
                                : (line.kind == .deletion
                                    ? KnotTheme.Colors.nimbleNegative
                                    : KnotTheme.Colors.nimbleTextTertiary)
                        )
                        .frame(width: 10, alignment: .center)
                    Text(verbatim: line.text.isEmpty ? " " : line.text)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .frame(height: 16)
                .background(snippetLineBackground(line.kind))
            }
            if snippet.omittedLineCount > 0 {
                Text(verbatim: "… +\(snippet.omittedLineCount)")
                    .font(KnotTheme.Fonts.captionMono)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .frame(height: 15)
            }
        }
        .background(KnotTheme.Colors.nimbleBackground.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.5)
        )
    }

    private func lineNumber(_ line: MergeReviewModuleSnippetLine) -> String {
        let number = line.kind == .deletion ? line.oldLineNumber : line.newLineNumber
        return number.map(String.init) ?? ""
    }

    private func snippetLineBackground(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .addition:
            return KnotTheme.Colors.nimblePositive.opacity(0.09)
        case .deletion:
            return KnotTheme.Colors.nimbleNegative.opacity(0.09)
        case .context:
            return .clear
        }
    }

    @ViewBuilder
    private func moduleChangeBadge(_ file: FileDiff) -> some View {
        if let label = moduleChangeLabel(file) {
            Text(verbatim: label)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(moduleChangeColor(file))
                .padding(.horizontal, 4)
                .frame(height: 14)
                .background(moduleChangeColor(file).opacity(0.11), in: Capsule())
        }
    }

    private func moduleChangeLabel(_ file: FileDiff) -> String? {
        if file.isNewFile { return L10n.t("新增") }
        if file.isDeletedFile { return L10n.t("删除") }
        if file.oldPath != file.newPath { return L10n.t("重命名") }
        return nil
    }

    private func moduleChangeColor(_ file: FileDiff) -> Color {
        if file.isNewFile { return KnotTheme.Colors.nimblePositive }
        if file.isDeletedFile { return KnotTheme.Colors.nimbleNegative }
        return KnotTheme.Colors.nimbleGroupOrange
    }

    // MARK: - Right inspector

    private var inspector: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(L10n.t("影响与上下文"))
                        .font(KnotTheme.Fonts.bodySemibold)
                    Spacer(minLength: 0)
                    Text(L10n.t("仅本地分析"))
                        .font(KnotTheme.Fonts.footnoteMedium)
                        .foregroundStyle(KnotTheme.Colors.nimblePositive)
                        .padding(.horizontal, 5)
                        .frame(height: 17)
                        .background(KnotTheme.Colors.nimblePositive.opacity(0.10), in: Capsule())
                }

                if let file = activeFile {
                    inspectorSelectedFile(file)
                } else {
                    Text(L10n.t("选择文件查看影响范围"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                }

                if let module = activeModule {
                    inspectorModuleSummary(module)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
        }
        .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))
    }

    private func inspectorSelectedFile(_ file: MergeReviewModuleFile) -> some View {
        let reviewed = reviewedFilePaths.contains(file.filePath)
        return VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("当前选中"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                Text(verbatim: (file.filePath as NSString).lastPathComponent)
                    .font(KnotTheme.Fonts.smallSemiboldMono)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.displayPath)
                HStack(spacing: 5) {
                    Text(verbatim: file.role.title)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(file.role.color)
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(file.role.color.opacity(0.10), in: Capsule())
                    moduleChangeBadge(file.file)
                    Spacer(minLength: 0)
                    Text(verbatim: "+\(file.additions) -\(file.removals)")
                        .font(KnotTheme.Fonts.footnoteSemiboldMono)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleBackground.opacity(0.65),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder.opacity(0.65), lineWidth: 0.5)
            )

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 6),
                    GridItem(.flexible(), spacing: 6),
                ],
                spacing: 6
            ) {
                inspectorMetric(
                    title: L10n.t("修改声明"),
                    value: "\(file.modifiedDeclarationCount)"
                )
                inspectorMetric(
                    title: L10n.t("修改调用方"),
                    value: "\(file.modifiedCallerFiles.count)"
                )
                inspectorMetric(
                    title: L10n.t("未修改调用方"),
                    value: "\(file.unmodifiedCallerFiles.count)"
                )
                inspectorMetric(
                    title: L10n.t("下级文件"),
                    value: "\(file.descendantFileCount)"
                )
            }

            if !file.modifiedSymbols.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("修改声明"))
                        .font(KnotTheme.Fonts.footnoteSemibold)
                        .foregroundStyle(.secondary)
                    ForEach(file.modifiedSymbols.prefix(8)) { symbol in
                        HStack(spacing: 5) {
                            Image(systemName: moduleSymbolIcon(symbol.kind))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                                .frame(width: 11)
                            Text(verbatim: symbol.name)
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            if let line = symbol.lineLabel {
                                Text(verbatim: line)
                                    .font(KnotTheme.Fonts.captionMono)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    if file.modifiedSymbols.count > 8 {
                        Text(verbatim: "+\(file.modifiedSymbols.count - 8)")
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("相关调用方"))
                    .font(KnotTheme.Fonts.footnoteSemibold)
                    .foregroundStyle(.secondary)
                if file.modifiedCallerFiles.isEmpty && file.unmodifiedCallerFiles.isEmpty {
                    Text(L10n.t("暂无直接调用方记录"))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(file.modifiedCallerFiles.prefix(3), id: \.self) { path in
                        callerRow(path: path, modified: true)
                    }
                    if file.modifiedCallerFiles.count > 3 {
                        Text(verbatim: "+\(file.modifiedCallerFiles.count - 3)")
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(.tertiary)
                    }
                    ForEach(file.unmodifiedCallerFiles.prefix(3), id: \.self) { path in
                        callerRow(path: path, modified: false)
                    }
                    if file.unmodifiedCallerFiles.count > 3 {
                        Text(verbatim: "+\(file.unmodifiedCallerFiles.count - 3)")
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            HStack(spacing: 6) {
                Button(L10n.t("查看完整差异")) {
                    onOpenFileDiff(file.filePath)
                }
                .buttonStyle(.plain)
                .font(KnotTheme.Fonts.footnoteMedium)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)

                Spacer(minLength: 0)

                Button {
                    toggleReviewed(file.filePath)
                } label: {
                    Text(verbatim: reviewed ? L10n.t("已看") : L10n.t("标为已看"))
                        .font(KnotTheme.Fonts.footnoteMedium)
                        .foregroundStyle(
                            reviewed ? KnotTheme.Colors.nimblePositive : KnotTheme.Colors.nimbleTextSecondary
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(9)
        .background(
            KnotTheme.Colors.nimbleCardBackground,
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder.opacity(0.55), lineWidth: 0.5)
        )
    }

    private func inspectorMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
            Text(verbatim: value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleBackground.opacity(0.65),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }

    private func callerRow(path: String, modified: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.turn.up.left")
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(modified ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextTertiary)
            Text(verbatim: (path as NSString).lastPathComponent)
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(
                    modified ? KnotTheme.Colors.nimbleTextPrimary : KnotTheme.Colors.nimbleTextSecondary
                )
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            Text(verbatim: modified ? L10n.t("修改") : L10n.t("未修改"))
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(modified ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextTertiary)
        }
        .help(path)
    }

    private func inspectorModuleSummary(_ module: MergeReviewModule) -> some View {
        let reviewed = module.files.filter { reviewedFilePaths.contains($0.filePath) }.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(L10n.t("本模块文件"))
                    .font(KnotTheme.Fonts.footnoteSemibold)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(verbatim: L10n.tFormat("%d / %d 已看", reviewed, module.files.count))
                    .font(KnotTheme.Fonts.footnoteMono)
                    .foregroundStyle(.tertiary)
            }
            ForEach(module.files.prefix(10)) { file in
                let done = reviewedFilePaths.contains(file.filePath)
                Button {
                    selectedModuleID = module.id
                    selectedFilePath = file.displayPath
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(
                                done ? KnotTheme.Colors.nimblePositive : KnotTheme.Colors.nimbleTextTertiary
                            )
                        Text(verbatim: (file.filePath as NSString).lastPathComponent)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(verbatim: "+\(file.additions)")
                            .font(KnotTheme.Fonts.captionMono)
                            .foregroundStyle(KnotTheme.Colors.nimblePositive)
                        Text(verbatim: "-\(file.removals)")
                            .font(KnotTheme.Fonts.captionMono)
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if module.files.count > 10 {
                Text(verbatim: "+\(module.files.count - 10)")
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground,
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder.opacity(0.55), lineWidth: 0.5)
        )
    }

    // MARK: - Helpers

    private func toggleReviewed(_ path: String) {
        onToggleReviewed(path)
    }

    private func moduleSymbolIcon(_ kind: MergeReferenceSymbol.Kind) -> String {
        switch kind {
        case .method:
            return "function"
        case .type:
            return "cube"
        case .file:
            return "doc.text"
        case .topLevel:
            return "square.stack"
        }
    }
}

private extension MergeReviewModuleRole {
    var title: String {
        switch self {
        case .entry: return L10n.t("入口变更")
        case .core: return L10n.t("核心逻辑")
        case .adapter: return L10n.t("调用适配")
        case .model: return L10n.t("模型与配置")
        case .support: return L10n.t("测试与迁移")
        }
    }

    var color: Color {
        switch self {
        case .entry: return KnotTheme.Colors.nimbleGroupOrange
        case .core: return KnotTheme.Colors.nimbleModified
        case .adapter: return KnotTheme.Colors.nimblePositive
        case .model: return KnotTheme.Colors.nimbleRenamed
        case .support: return KnotTheme.Colors.nimbleTextSecondary
        }
    }
}
