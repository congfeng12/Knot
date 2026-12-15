import DesignSystem
import GitKit
import SwiftUI

/// Compact author capsule shared by History, branch details and commit summary.
struct AuthorTag: View {
    let author: BranchAuthor
    var compact = false
    @Environment(\.colorScheme) private var colorScheme

    private var identity: String {
        author.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? author.name
            : author.email
    }

    private var tint: Color {
        AuthorBadgeStyle.color(for: identity, dark: colorScheme == .dark)
    }

    var body: some View {
        Text(author.displayName)
            .font(.system(size: compact ? 9 : 9.5, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, compact ? 5 : 6)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(Capsule().fill(tint.opacity(0.10)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.16), lineWidth: 0.5))
            .help(author.email.isEmpty ? author.name : author.email)
    }
}
