import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        Form {
            Section("Git") {
                LabeledContent("可执行文件") {
                    Text(appModel.gitExecutablePath)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                }
                LabeledContent("版本") {
                    Text(appModel.gitVersion.isEmpty ? "未知" : appModel.gitVersion)
                        .font(.system(size: 11, design: .monospaced))
                }
                Text("Knot 通过系统 git 子进程执行所有仓库操作，行为与终端保持一致。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Section("关于") {
                LabeledContent("版本", value: "0.1.0 (M1)")
                LabeledContent("项目主页") {
                    Link("github.com/congfeng12/Knot", destination: URL(string: "https://github.com/congfeng12/Knot")!)
                }
                Text("原生、快速、开源的 macOS Git 客户端。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 320)
        .padding()
    }
}
