import AppKit
import DesignSystem
import SwiftUI

/// Compact copy-to-pasteboard icon used for branch names and other inline
/// metadata next to selectable text.
struct CopyIconButton: View {
    let text: String
    var help: String = "复制分支名"
    var fontSize: CGFloat = 9.5
    @State private var copied = false

    var body: some View {
        Button {
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(
                    copied
                        ? KnotTheme.Colors.nimblePositive
                        : KnotTheme.Colors.nimbleTextTertiary
                )
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t(copied ? "已复制" : help))
        .accessibilityLabel(Text(L10n.t(help)))
    }
}
