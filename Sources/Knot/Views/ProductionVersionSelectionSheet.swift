import DesignSystem
import GitKit
import SwiftUI

/// 生产发布执行到「修改版本号」节点时弹出的选择弹窗：
/// 用户可在此选择发布全部文件，或只修改勾选的文件。
struct ProductionVersionSelectionSheet: View {
    @ObservedObject var task: ProductionReleaseTask
    let request: ProductionReleaseTask.VersionSelectionRequest

    @State private var modifiesAllFiles = true
    @State private var checkedRuleIDs: Set<UUID>

    init(task: ProductionReleaseTask, request: ProductionReleaseTask.VersionSelectionRequest) {
        self.task = task
        self.request = request
        _checkedRuleIDs = State(initialValue: Set(request.rules.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            optionList
            ruleList
            Spacer(minLength: 0)
            KnotDivider()
            footer
        }
        .padding(20)
        .frame(width: 600, height: 560, alignment: .topLeading)
        .knotSheetSurface()
        .interactiveDismissDisabled()
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle()
                    .fill(ReleaseDockPalette.productionAccent.opacity(0.14))
                    .frame(width: 32, height: 32)
                Image(systemName: "number")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ReleaseDockPalette.productionAccent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("选择要修改的版本号文件"))
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text(L10n.tFormat(
                    "生产发布已执行到「修改版本号」节点（版本 %@），请选择本次要修改的文件范围。",
                    task.version
                ))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var optionList: some View {
        VStack(spacing: 8) {
            optionCard(
                isSelected: modifiesAllFiles,
                title: L10n.t("发布全部文件"),
                subtitle: L10n.tFormat("修改节点配置的全部 %d 个版本号文件。", request.rules.count)
            ) {
                modifiesAllFiles = true
            }
            optionCard(
                isSelected: !modifiesAllFiles,
                title: L10n.t("按勾选的文件修改"),
                subtitle: L10n.t("只修改下方勾选的版本号文件，未勾选的文件保持不变。")
            ) {
                modifiesAllFiles = false
            }
        }
    }

    private func optionCard(
        isSelected: Bool,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                ZStack {
                    Circle()
                        .strokeBorder(
                            isSelected
                                ? KnotTheme.Colors.actionPrimary
                                : KnotTheme.Colors.nimbleTextTertiary.opacity(0.55),
                            lineWidth: 1.2
                        )
                        .frame(width: 16, height: 16)
                    if isSelected {
                        Circle()
                            .fill(KnotTheme.Colors.actionPrimary)
                            .frame(width: 8, height: 8)
                    }
                }
                .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    Text(verbatim: subtitle)
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? KnotTheme.Colors.actionPrimary.opacity(0.08)
                    : KnotTheme.Colors.nimbleCardBackground.opacity(0.55),
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? KnotTheme.Colors.actionPrimary.opacity(0.55)
                            : KnotTheme.Colors.nimbleDivider,
                        lineWidth: isSelected ? 1.1 : 0.6
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var ruleList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.tFormat("版本号文件（%d）", request.rules.count))
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !modifiesAllFiles {
                    Button(L10n.t("全选")) {
                        checkedRuleIDs = Set(request.rules.map(\.id))
                    }
                    .buttonStyle(.plain)
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    Button(L10n.t("全不选")) {
                        checkedRuleIDs = []
                    }
                    .buttonStyle(.plain)
                    .font(KnotTheme.Fonts.captionMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                }
            }
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 6) {
                    ForEach(request.rules) { rule in
                        ruleRow(rule)
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !modifiesAllFiles {
                if checkedRuleIDs.isEmpty {
                    Text(L10n.t("请至少勾选一个文件，或选择「发布全部文件」。"))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                } else {
                    Text(L10n.tFormat(
                        "将修改勾选的 %d 个文件；未勾选的文件保持不变。",
                        checkedRuleIDs.count
                    ))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func ruleRow(_ rule: ReleaseVersionFileRule) -> some View {
        let isOn = modifiesAllFiles || checkedRuleIDs.contains(rule.id)
        return Button {
            guard !modifiesAllFiles else { return }
            if checkedRuleIDs.contains(rule.id) {
                checkedRuleIDs.remove(rule.id)
            } else {
                checkedRuleIDs.insert(rule.id)
            }
        } label: {
            HStack(spacing: 9) {
                SelectionCheckbox(isOn: isOn, size: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: rule.displayTitle)
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(verbatim: rule.compactFilePath)
                        Text(verbatim: "·")
                        Text(verbatim: kindTitle(rule.kind))
                    }
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleCardBackground.opacity(0.55),
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(modifiesAllFiles)
        .opacity(modifiesAllFiles ? 0.78 : 1)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(L10n.t("取消任务")) {
                task.cancelVersionSelection()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            Spacer(minLength: 0)
            Button(L10n.t("确认并继续")) {
                let selectedIDs = modifiesAllFiles
                    ? Set(request.rules.map(\.id))
                    : checkedRuleIDs
                task.confirmVersionSelection(ruleIDs: selectedIDs)
            }
            .buttonStyle(KnotCapsuleButtonStyle(.primary))
            .disabled(!modifiesAllFiles && checkedRuleIDs.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func kindTitle(_ kind: ReleaseVersionFileRule.Kind) -> String {
        switch kind {
        case .json: return "JSON"
        case .yaml: return "YAML"
        case .plist: return "Plist"
        case .regex: return L10n.t("正则")
        }
    }
}

/// 监听所有生产发布任务；当有任务停在「修改版本号」节点等待选择时自动弹出选择弹窗。
struct ProductionVersionSelectionPresenter: View {
    @ObservedObject var center: TestEnvironmentReleaseCenter

    private struct Prompt: Identifiable {
        let task: ProductionReleaseTask
        let request: ProductionReleaseTask.VersionSelectionRequest

        var id: String {
            "\(task.id.uuidString)-\(request.id.uuidString)"
        }
    }

    private var activePrompt: Prompt? {
        for task in center.productionTasks where task.phase == .running {
            if let request = task.pendingVersionSelection {
                return Prompt(task: task, request: request)
            }
        }
        return nil
    }

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .sheet(item: Binding(get: { activePrompt }, set: { _ in })) { prompt in
                ProductionVersionSelectionSheet(task: prompt.task, request: prompt.request)
                    .id(prompt.id)
            }
    }
}