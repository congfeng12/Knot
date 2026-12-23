import DesignSystem
import SwiftUI

/// 错误提示中统一的「上报问题」按钮。
struct IssueReportButton: View {
    let operation: String
    let errorText: String
    var repositoryPath: String?
    var branchName: String?
    var gitVersion: String?
    var extraInfo: [String: String] = [:]
    var style: KnotCapsuleButtonStyle.Kind = .secondary
    var size: KnotCapsuleButtonStyle.Size = .compact

    var body: some View {
        Button(L10n.t("上报问题")) {
            IssueReportCenter.shared.report(
                errorText: errorText,
                context: IssueReportContext(
                    operation: operation,
                    repositoryPath: repositoryPath,
                    branchName: branchName,
                    gitVersion: gitVersion,
                    extraInfo: extraInfo
                )
            )
        }
        .buttonStyle(KnotCapsuleButtonStyle(style, size: size))
        .disabled(errorText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
