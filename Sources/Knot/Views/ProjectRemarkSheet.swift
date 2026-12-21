import DesignSystem
import SwiftUI

/// Edits the custom remark shown first in the project column and Home. Saving
/// an empty value removes the remark and restores the folder name.
struct ProjectRemarkSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    let editor: AppModel.ProjectRemarkEditor

    @State private var draft: String
    @FocusState private var isFieldFocused: Bool

    init(editor: AppModel.ProjectRemarkEditor) {
        self.editor = editor
        _draft = State(initialValue: editor.initialName)
    }

    private var hasExistingRemark: Bool {
        !editor.initialName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var title: String {
        hasExistingRemark ? L10n.t("修改备注名") : L10n.t("设置备注名")
    }

    private var folderName: String {
        editor.url.lastPathComponent.isEmpty ? editor.url.path : editor.url.lastPathComponent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "square.and.pencil")
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.largeTitle)
            }

            Text(L10n.t("备注名会优先显示在项目列和首页；留空保存可恢复默认名称。"))
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("自定义备注名"))
                    .font(KnotTheme.Fonts.smallMedium)
                    .foregroundStyle(.secondary)
                TextField(L10n.t("输入自定义备注名"), text: $draft)
                    .knotFieldSurface()
                    .focused($isFieldFocused)
                    .onSubmit { save() }
                Text(verbatim: L10n.tFormat("文件夹：%@", folderName))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(editor.url.path)
            }

            HStack(spacing: 8) {
                if hasExistingRemark {
                    Button(L10n.t("清除备注")) {
                        appModel.clearProjectRemark(for: editor.url)
                        dismiss()
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                }
                Spacer(minLength: 0)
                Button(L10n.t("取消")) {
                    dismiss()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)

                Button(L10n.t("Save")) {
                    save()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .knotSheetSurface()
        .onAppear {
            DispatchQueue.main.async {
                isFieldFocused = true
            }
        }
    }

    private func save() {
        appModel.setProjectRemark(draft, for: editor.url)
        dismiss()
    }
}
