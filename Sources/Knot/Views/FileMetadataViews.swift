import AppKit
import DesignSystem
import GitKit
import SwiftUI

/// File-type icon resolved from the path extension: each family gets its own
/// glyph and tint so a glance tells Swift from Java, JSON from Markdown, etc.
struct FileTypeIcon: View {
    let path: String
    var size: CGFloat = 17

    private var extensionName: String {
        (path as NSString).pathExtension.lowercased()
    }

    private var fileName: String {
        (path as NSString).lastPathComponent.lowercased()
    }

    private var style: (symbol: String, color: Color) {
        switch extensionName {
        case "swift":
            return ("swift", Color(red: 0.93, green: 0.42, blue: 0.20))
        case "java", "kt", "kts", "groovy", "scala":
            return ("cup.and.saucer.fill", Color(red: 0.72, green: 0.42, blue: 0.20))
        case "js", "jsx", "mjs", "cjs":
            return ("curlybraces", Color(red: 0.82, green: 0.62, blue: 0.08))
        case "ts", "tsx":
            return ("curlybraces.square", Color(red: 0.16, green: 0.46, blue: 0.80))
        case "json":
            return ("curlybraces.square", Color(red: 0.16, green: 0.52, blue: 0.36))
        case "md", "markdown", "rst":
            return ("doc.text", Color(red: 0.18, green: 0.46, blue: 0.78))
        case "txt", "text", "log":
            return ("text.alignleft", Color(nsColor: .secondaryLabelColor))
        case "strings", "xml", "plist", "yaml", "yml", "toml", "ini", "cfg",
             "conf", "properties", "env":
            return ("list.bullet.indent", Color(red: 0.48, green: 0.50, blue: 0.56))
        case "html", "htm", "css", "scss", "sass", "less", "vue", "svelte":
            return ("globe", Color(red: 0.84, green: 0.34, blue: 0.20))
        case "py", "rb", "php", "go", "rs", "c", "cc", "cpp", "cxx", "h",
             "hpp", "m", "mm", "cs", "dart", "lua", "pl":
            return ("chevron.left.forwardslash.chevron.right", Color(red: 0.50, green: 0.32, blue: 0.72))
        case "sh", "bash", "zsh", "fish", "ps1":
            return ("terminal", Color(red: 0.16, green: 0.52, blue: 0.30))
        case "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif",
             "heic", "ico", "icns", "svg":
            return ("photo", Color(red: 0.10, green: 0.56, blue: 0.62))
        case "pdf":
            return ("doc.richtext", Color(red: 0.78, green: 0.22, blue: 0.22))
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar":
            return ("archivebox", Color(red: 0.64, green: 0.42, blue: 0.18))
        case "lock":
            return ("lock", Color(nsColor: .secondaryLabelColor))
        case "xcodeproj", "xcworkspace", "pbxproj", "xcconfig", "entitlements":
            return ("hammer", Color(red: 0.22, green: 0.44, blue: 0.80))
        case "gradle", "mvn":
            return ("shippingbox.fill", Color(red: 0.36, green: 0.46, blue: 0.26))
        case "mp3", "wav", "flac", "aac", "m4a":
            return ("play.rectangle", Color(red: 0.55, green: 0.30, blue: 0.66))
        default:
            if fileName == "dockerfile" || fileName == "makefile" || fileName.hasPrefix(".git") {
                return ("wrench.and.screwdriver", Color(nsColor: .secondaryLabelColor))
            }
            return ("doc", Color(nsColor: .secondaryLabelColor))
        }
    }

    var body: some View {
        Image(systemName: style.symbol)
            .font(.system(size: size * 0.72, weight: .medium))
            .foregroundStyle(style.color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Text tag shown after the file name, spelling out whether the row is a new,
/// deleted, modified (or renamed/conflicting) file.
struct ChangeStatusTag: View {
    let entry: StatusEntry
    /// Which side of the index this row belongs to, so an `AM` file shows
    /// “新增” in Staged and “修改” in Unstaged.
    let isStaged: Bool

    private var statusCode: Character {
        if entry.kind == .unmerged { return "!" }
        if entry.kind == .untracked { return "A" }
        let raw = isStaged ? entry.indexStatus : entry.workTreeStatus
        switch raw {
        case "A": return "A"
        case "D": return "D"
        case "R": return "R"
        case "C": return "C"
        default: return "M"
        }
    }

    private var status: (title: String, color: Color) {
        switch statusCode {
        case "A", "C":
            return (L10n.t("新增"), KnotTheme.Colors.nimblePositive)
        case "D":
            return (L10n.t("删除"), KnotTheme.Colors.nimbleNegative)
        case "R":
            return (L10n.t("重命名"), KnotTheme.Colors.nimbleRenamed)
        case "!":
            return (L10n.t("冲突"), KnotTheme.Colors.nimbleNegative)
        default:
            return (L10n.t("修改"), KnotTheme.Colors.nimbleModified)
        }
    }

    var body: some View {
        FileChangeTag(title: status.title, color: status.color)
    }
}

/// Shared text tag marking a file as added/deleted/modified/renamed. Reused by
/// both the Changes list and the commit-details file list so every file row
/// speaks the same visual language.
struct FileChangeTag: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(color.opacity(0.10)))
            .overlay(Capsule().strokeBorder(color.opacity(0.16), lineWidth: 0.5))
            .accessibilityLabel(Text(title))
    }
}
