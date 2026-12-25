import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// 合并冲突 AI 协助弹窗：针对单个冲突文件生成可编辑的完整解决内容，
/// 用户确认后写回工作区并暂存该文件。
struct MergeConflictAssistSheet: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("settings.ai.mergeConflictAssist") private var aiEnabled = false
    @ObservedObject private var aiAvailability = AIAssistAvailability.shared
    @StateObject private var assistant = AIAssistController()

    @State private var selectedPath = ""
    @State private var originalContent = ""
    @State private var loadError: String?
    @State private var isLoadingContent = false
    @State private var explanation = ""
    @State private var resolvedText = ""
    @State private var hasResolvedContent = false
    @State private var parseError: String?
    @State private var applyError: String?
    @State private var isApplying = false

    private var conflicts: [StatusEntry] { model.conflicts }

    private var aiActive: Bool {
        aiEnabled && aiAvailability.hasUsableKey
    }

    private var activePath: String {
        if conflicts.contains(where: { $0.path == selectedPath }) { return selectedPath }
        return conflicts.first?.path ?? ""
    }

    private var resolvedContainsMarkers: Bool {
        ConflictMarkerScanner.containsMarkers(in: resolvedText)
    }

    private var operationLabel: String {
        switch model.operation {
        case .merging: return L10n.t("合并")
        case .rebasing: return L10n.t("变基")
        case .cherryPicking: return L10n.t("拣选提交")
        case .reverting: return L10n.t("还原提交")
        case .applying: return L10n.t("应用补丁")
        case .bisecting: return L10n.t("二分查找")
        case .idle: return L10n.t("合并")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if conflicts.isEmpty {
                completedState
            } else {
                pathSelector
                contentArea
            }
            KnotDivider()
            footer
        }
        .padding(20)
        .frame(width: 780, height: 660, alignment: .topLeading)
        .knotSheetSurface()
        .onAppear {
            if selectedPath.isEmpty {
                selectedPath = conflicts.first?.path ?? ""
            }
            loadContentIfNeeded()
        }
        .onChange(of: selectedPath) { _, _ in
            assistant.reset()
            resetSuggestion()
            loadContentIfNeeded()
        }
        .onChange(of: assistant.phase) { _, phase in
            handleAssistantPhase(phase)
        }
        .onChange(of: model.snapshot.statusRevision) { _, _ in
            guard !conflicts.isEmpty else {
                assistant.reset()
                return
            }
            if !conflicts.contains(where: { $0.path == selectedPath }) {
                selectedPath = conflicts.first?.path ?? ""
            }
        }
        .onDisappear {
            assistant.reset()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                KnotTheme.Colors.aiAccentStart,
                                KnotTheme.Colors.aiAccentEnd,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 34, height: 34)
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("合并代码协助"))
                    .font(KnotTheme.Fonts.sheetTitle)
                Text(L10n.t("使用 AI 分析当前冲突文件并生成可编辑的完整解决内容；确认后会写回文件并标记为已解决。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            AIStatusBadge(isEnabled: aiActive)
        }
    }

    private var pathSelector: some View {
        HStack(spacing: 8) {
            Text(L10n.t("冲突文件"))
                .font(KnotTheme.Fonts.calloutSemibold)
                .foregroundStyle(.secondary)
            if conflicts.count > 1 {
                Picker("", selection: $selectedPath) {
                    ForEach(conflicts, id: \.path) { entry in
                        Text(verbatim: entry.path).tag(entry.path)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 460, alignment: .leading)
            } else {
                Text(verbatim: activePath)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(activePath)
            }
            Spacer(minLength: 0)
            Text(verbatim: L10n.tFormat("剩余 %d 个冲突文件", conflicts.count))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 36)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.65),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }

    @ViewBuilder
    private var contentArea: some View {
        if !aiActive {
            disabledState
        } else if isLoadingContent {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.t("正在读取冲突文件…"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if let loadError {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: loadError)
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .textSelection(.enabled)
                Button(L10n.t("重试")) {
                    loadContentIfNeeded()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            activeContent
        }
    }

    private var disabledState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("请先在 设置 → AI 协助 中开启「合并代码协助」并保存可用的 API Key。"))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.t("打开 AI 设置")) {
                dismiss()
                appModel.showSettings = true
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.6),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }

    @ViewBuilder
    private var activeContent: some View {
        switch assistant.phase {
        case .idle:
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.t("AI 会读取当前冲突文件中的冲突标记，综合双方改动生成完整解决内容；你可以先检查并编辑，再决定是否应用。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.t("生成 AI 解决方案")) {
                    runAnalysis()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                .disabled(originalContent.isEmpty)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.t("AI 正在分析冲突文件…"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .failure(let message):
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: message)
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Button(L10n.t("重试")) {
                    runAnalysis()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .success:
            VStack(alignment: .leading, spacing: 10) {
                if !explanation.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.t("解决说明"))
                            .font(KnotTheme.Fonts.bodySemibold)
                            .foregroundStyle(.secondary)
                        ScrollView(.vertical, showsIndicators: true) {
                            Text(verbatim: explanation)
                                .font(KnotTheme.Fonts.bodyLarge)
                                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 110)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        KnotTheme.Colors.aiAccentStart.opacity(0.055),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(KnotTheme.Colors.aiAccentStart.opacity(0.18), lineWidth: 0.6)
                    )
                }
                if let parseError {
                    Text(verbatim: parseError)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if hasResolvedContent {
                    HStack(spacing: 6) {
                        Text(L10n.t("完整文件内容（可编辑后应用）"))
                            .font(KnotTheme.Fonts.bodySemibold)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if resolvedContainsMarkers {
                            Text(L10n.t("仍包含冲突标记，请先修改"))
                                .font(KnotTheme.Fonts.footnote)
                                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        }
                    }
                    TextEditor(text: $resolvedText)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(
                            KnotTheme.Colors.nimbleCardBackground.opacity(0.8),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let applyError {
                    Text(verbatim: applyError)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var completedState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimblePositive)
            Text(L10n.t("所有冲突文件都已处理完成。"))
                .font(KnotTheme.Fonts.bodyLargeSemibold)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if !conflicts.isEmpty, hasResolvedContent, !isApplying {
                Button(L10n.t("重新生成")) {
                    runAnalysis()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
            Spacer(minLength: 0)
            Button(L10n.t("关闭")) {
                dismiss()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
            .disabled(isApplying)
            if !conflicts.isEmpty, hasResolvedContent, aiActive {
                Button(action: applySuggestion) {
                    HStack(spacing: 6) {
                        if isApplying {
                            ProgressView().controlSize(.small)
                        }
                        Text(L10n.t("应用并标记为已解决"))
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(
                    isApplying
                        || resolvedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || resolvedContainsMarkers
                )
            }
        }
    }

    private func resetSuggestion() {
        explanation = ""
        resolvedText = ""
        hasResolvedContent = false
        parseError = nil
        applyError = nil
    }

    private func loadContentIfNeeded() {
        let path = activePath
        guard !path.isEmpty else { return }
        isLoadingContent = true
        loadError = nil
        let url = model.repositoryURL.appendingPathComponent(path)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                () -> (String?, String?) in
                do {
                    let text = try String(contentsOf: url, encoding: .utf8)
                    return (text, nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }.value
            guard activePath == path else { return }
            isLoadingContent = false
            if let text = outcome.0 {
                originalContent = text
                loadError = nil
            } else {
                originalContent = ""
                loadError = outcome.1 ?? L10n.t("无法读取冲突文件。")
            }
        }
    }

    private func runAnalysis() {
        let path = activePath
        guard !path.isEmpty, !originalContent.isEmpty else { return }
        resetSuggestion()
        assistant.reset()
        let repositoryURL = model.repositoryURL
        let operation = operationLabel
        let fallbackContent = originalContent
        assistant.run {
            let url = repositoryURL.appendingPathComponent(path)
            let content = (try? String(contentsOf: url, encoding: .utf8)) ?? fallbackContent
            return AIPromptBuilder.mergeConflictPrompt(
                path: path,
                operation: operation,
                content: content
            )
        }
    }

    private func handleAssistantPhase(_ phase: AIAssistController.Phase) {
        guard case .success(let text) = phase else { return }
        let parsed = AIResolvedConflictSuggestionParser.parse(text)
        explanation = parsed.explanation
        if let resolved = parsed.resolvedContent, !resolved.isEmpty {
            resolvedText = resolved
            hasResolvedContent = true
            parseError = nil
        } else {
            resolvedText = ""
            hasResolvedContent = false
            parseError = L10n.t("未在 AI 返回内容中找到完整文件内容，请重试或手动处理该文件。")
        }
    }

    private func applySuggestion() {
        let path = activePath
        guard !path.isEmpty else { return }
        isApplying = true
        applyError = nil
        Task {
            let ok = await model.applyResolvedConflict(path: path, content: resolvedText)
            isApplying = false
            if ok {
                if model.conflicts.isEmpty {
                    dismiss()
                } else {
                    selectedPath = model.conflicts.first?.path ?? ""
                    resetSuggestion()
                    loadContentIfNeeded()
                }
            } else {
                applyError = model.errorMessage ?? L10n.t("应用 AI 建议失败。")
                model.errorMessage = nil
            }
        }
    }
}
