import DesignSystem
import PlatformKit
import SwiftUI

/// Creates a new requirement/project group or renames an existing one.
/// Grouping only affects the project column and never moves files on disk.
struct ProjectGroupEditorSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    let editor: AppModel.ProjectGroupEditor

    @State private var draft: String
    @FocusState private var isNameFocused: Bool

    init(editor: AppModel.ProjectGroupEditor) {
        self.editor = editor
        _draft = State(initialValue: editor.initialName)
    }

    private var isRenaming: Bool { editor.groupID != nil }
    private var trimmedName: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var canSave: Bool { !trimmedName.isEmpty }

    private var title: String {
        isRenaming ? L10n.t("重命名项目组") : L10n.t("新建项目组")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: isRenaming ? "square.and.pencil" : ProjectGroup.systemImage)
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.largeTitle)
            }

            Text(L10n.t("项目组用于把同一需求下的多个项目归在项目列中，仅影响分组展示，不会移动或修改磁盘上的项目。"))
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("项目组名称"))
                    .font(KnotTheme.Fonts.smallMedium)
                    .foregroundStyle(.secondary)
                TextField(L10n.t("输入项目组名称"), text: $draft)
                    .knotFieldSurface()
                    .focused($isNameFocused)
                    .onSubmit { save() }
            }

            if let url = editor.assignProjectURL {
                Text(verbatim: L10n.tFormat(
                    "保存后会将“%@”加入该项目组。",
                    url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
                ))
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .help(url.path)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.t("取消")) { dismiss() }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)

                Button(L10n.t("Save")) { save() }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 440)
        .knotSheetSurface()
        .onAppear {
            DispatchQueue.main.async {
                isNameFocused = true
            }
        }
    }

    private func save() {
        guard canSave else { return }
        appModel.saveProjectGroup(name: draft, editor: editor)
        dismiss()
    }
}
