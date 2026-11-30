import SwiftUI

struct NewBranchSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建分支")
                .font(.system(size: 16, weight: .semibold))
            Text("基于当前 HEAD 创建并切换。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            TextField("feature/my-change", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { create() }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("创建") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func create() {
        let branchName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branchName.isEmpty, let model = appModel.viewModel else { return }
        Task {
            await model.createBranch(name: branchName)
            if model.errorMessage == nil { dismiss() }
        }
    }
}
