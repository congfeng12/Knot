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
        let color = KnotTheme.Colors.fileTypeColor(
            forExtension: extensionName,
            fileName: fileName
        )
        switch extensionName {
        case "swift":
            return ("swift", color)
        case "java", "kt", "kts", "groovy", "scala":
            return ("cup.and.saucer.fill", color)
        case "js", "jsx", "mjs", "cjs":
            return ("curlybraces", color)
        case "ts", "tsx":
            return ("curlybraces.square", color)
        case "json":
            return ("curlybraces.square", color)
        case "md", "markdown", "rst":
            return ("doc.text", color)
        case "txt", "text", "log":
            return ("text.alignleft", color)
        case "strings", "xml", "plist", "yaml", "yml", "toml", "ini", "cfg",
             "conf", "properties", "env":
            return ("list.bullet.indent", color)
        case "html", "htm", "css", "scss", "sass", "less", "vue", "svelte":
            return ("globe", color)
        case "py", "rb", "php", "go", "rs", "c", "cc", "cpp", "cxx", "h",
             "hpp", "m", "mm", "cs", "dart", "lua", "pl":
            return ("chevron.left.forwardslash.chevron.right", color)
        case "sh", "bash", "zsh", "fish", "ps1":
            return ("terminal", color)
        case "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif",
             "heic", "ico", "icns", "svg":
            return ("photo", color)
        case "pdf":
            return ("doc.richtext", color)
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar":
            return ("archivebox", color)
        case "lock":
            return ("lock", color)
        case "xcodeproj", "xcworkspace", "pbxproj", "xcconfig", "entitlements":
            return ("hammer", color)
        case "gradle", "mvn":
            return ("shippingbox.fill", color)
        case "mp3", "wav", "flac", "aac", "m4a":
            return ("play.rectangle", color)
        default:
            if fileName == "dockerfile" || fileName == "makefile" || fileName.hasPrefix(".git") {
                return ("wrench.and.screwdriver", color)
            }
            return ("doc", color)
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
            .font(KnotTheme.Fonts.microSemibold)
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(color.opacity(0.10)))
            .overlay(Capsule().strokeBorder(color.opacity(0.16), lineWidth: 0.5))
            .accessibilityLabel(Text(title))
    }
}
