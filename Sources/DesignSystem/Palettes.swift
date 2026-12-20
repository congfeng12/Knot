import AppKit
import SwiftUI

/// 语言、文件类型与作者语义色板。统一由 DesignSystem 提供并适配深浅色，
/// 避免各视图重复维护相同的硬编码颜色表。
public extension KnotTheme.Colors {
    /// 将一组 RGB 规范化为随外观变化的颜色，深色下提亮以保持对比度。
    static func adaptiveRGB(
        _ red: Double,
        _ green: Double,
        _ blue: Double,
        darkBoost: Double = 1.16
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let factor = isDark ? darkBoost : 1
            return NSColor(
                srgbRed: min(red * factor, 1),
                green: min(green * factor, 1),
                blue: min(blue * factor, 1),
                alpha: 1
            )
        })
    }

    /// GitHub 风格语言占比色。
    static func languageColor(_ name: String) -> Color {
        switch name.lowercased() {
        case "swift": return adaptiveRGB(0.94, 0.32, 0.22)
        case "objective-c": return adaptiveRGB(0.26, 0.56, 1.00)
        case "c": return adaptiveRGB(0.34, 0.34, 0.34)
        case "c++": return adaptiveRGB(0.95, 0.29, 0.49)
        case "java": return adaptiveRGB(0.69, 0.45, 0.10)
        case "kotlin": return adaptiveRGB(0.66, 0.48, 1.00)
        case "javascript": return adaptiveRGB(0.95, 0.88, 0.35)
        case "typescript": return adaptiveRGB(0.19, 0.47, 0.78)
        case "python": return adaptiveRGB(0.21, 0.45, 0.65)
        case "go": return adaptiveRGB(0.00, 0.68, 0.85)
        case "rust": return adaptiveRGB(0.87, 0.65, 0.52)
        case "ruby": return adaptiveRGB(0.44, 0.08, 0.09)
        case "php": return adaptiveRGB(0.31, 0.36, 0.58)
        case "c#": return adaptiveRGB(0.09, 0.52, 0.00)
        case "shell": return adaptiveRGB(0.54, 0.88, 0.32)
        case "html": return adaptiveRGB(0.89, 0.30, 0.15)
        case "css": return adaptiveRGB(0.34, 0.24, 0.49)
        case "vue": return adaptiveRGB(0.25, 0.72, 0.51)
        case "svelte": return adaptiveRGB(1.00, 0.24, 0.00)
        case "sql": return adaptiveRGB(0.89, 0.55, 0.00)
        case "markdown": return adaptiveRGB(0.03, 0.25, 0.63)
        case "json": return adaptiveRGB(0.64, 0.56, 0.28)
        case "yaml": return adaptiveRGB(0.80, 0.09, 0.12)
        case "xml", "property list": return adaptiveRGB(0.00, 0.38, 0.67)
        case "dockerfile": return adaptiveRGB(0.22, 0.30, 0.33)
        case "makefile": return adaptiveRGB(0.26, 0.47, 0.10)
        case "scala": return adaptiveRGB(0.76, 0.18, 0.25)
        case "groovy": return adaptiveRGB(0.26, 0.60, 0.72)
        case "dart": return adaptiveRGB(0.00, 0.71, 0.67)
        case "lua": return adaptiveRGB(0.00, 0.00, 0.50)
        case "perl": return adaptiveRGB(0.01, 0.60, 0.76)
        case "protocol buffer": return adaptiveRGB(0.43, 0.30, 0.07)
        default: return nimbleGraphColor(AuthorBadgeStyle.index(for: name))
        }
    }

    /// 变更列表/元数据视图共用的文件类型色。
    static func fileTypeColor(forExtension extensionName: String, fileName: String = "") -> Color {
        switch extensionName {
        case "swift":
            return adaptiveRGB(0.93, 0.42, 0.20)
        case "java", "kt", "kts", "groovy", "scala":
            return adaptiveRGB(0.72, 0.42, 0.20)
        case "js", "jsx", "mjs", "cjs":
            return adaptiveRGB(0.82, 0.62, 0.08)
        case "ts", "tsx":
            return adaptiveRGB(0.16, 0.46, 0.80)
        case "json":
            return adaptiveRGB(0.16, 0.52, 0.36)
        case "md", "markdown", "rst":
            return adaptiveRGB(0.18, 0.46, 0.78)
        case "strings", "xml", "plist", "yaml", "yml", "toml", "ini", "cfg",
             "conf", "properties", "env":
            return adaptiveRGB(0.48, 0.50, 0.56)
        case "html", "htm", "css", "scss", "sass", "less", "vue", "svelte":
            return adaptiveRGB(0.84, 0.34, 0.20)
        case "py", "rb", "php", "go", "rs", "c", "cc", "cpp", "cxx", "h",
             "hpp", "m", "mm", "cs", "dart", "lua", "pl":
            return adaptiveRGB(0.50, 0.32, 0.72)
        case "sh", "bash", "zsh", "fish", "ps1":
            return adaptiveRGB(0.16, 0.52, 0.30)
        case "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif",
             "heic", "ico", "icns", "svg":
            return adaptiveRGB(0.10, 0.56, 0.62)
        case "pdf":
            return adaptiveRGB(0.78, 0.22, 0.22)
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar":
            return adaptiveRGB(0.64, 0.42, 0.18)
        case "xcodeproj", "xcworkspace", "pbxproj", "xcconfig", "entitlements":
            return adaptiveRGB(0.22, 0.44, 0.80)
        case "gradle", "mvn":
            return adaptiveRGB(0.36, 0.46, 0.26)
        case "mp3", "wav", "flac", "aac", "m4a":
            return adaptiveRGB(0.55, 0.30, 0.66)
        default:
            return nimbleTextSecondary
        }
    }
}

/// 稳定作者色板（FNV-1a），供历史/作者标签/项目贡献者头像共享。
public enum AuthorBadgeStyle {
    private static let palette: [Color] = [
        Color(red: 0.16, green: 0.38, blue: 0.78),
        Color(red: 0.12, green: 0.48, blue: 0.30),
        Color(red: 0.68, green: 0.38, blue: 0.08),
        Color(red: 0.49, green: 0.29, blue: 0.72),
        Color(red: 0.68, green: 0.20, blue: 0.34),
        Color(red: 0.08, green: 0.45, blue: 0.52),
        Color(red: 0.34, green: 0.34, blue: 0.68),
        Color(red: 0.55, green: 0.31, blue: 0.17),
        Color(red: 0.72, green: 0.24, blue: 0.44),
        Color(red: 0.58, green: 0.22, blue: 0.58),
    ]

    /// The same hues lifted for the dark history background.
    private static let darkPalette: [Color] = [
        Color(red: 0.45, green: 0.65, blue: 1.00),
        Color(red: 0.35, green: 0.85, blue: 0.60),
        Color(red: 1.00, green: 0.70, blue: 0.35),
        Color(red: 0.75, green: 0.60, blue: 1.00),
        Color(red: 1.00, green: 0.45, blue: 0.55),
        Color(red: 0.35, green: 0.85, blue: 0.85),
        Color(red: 0.60, green: 0.60, blue: 1.00),
        Color(red: 0.85, green: 0.65, blue: 0.45),
        Color(red: 1.00, green: 0.50, blue: 0.75),
        Color(red: 0.85, green: 0.55, blue: 0.95),
    ]

    public static let paletteCount = palette.count

    public static func key(_ identity: String) -> String {
        identity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func index(for key: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return Int(hash % UInt64(palette.count))
    }

    public static func color(at index: Int, dark: Bool = false) -> Color {
        let colors = dark ? darkPalette : palette
        return colors[index % colors.count]
    }

    public static func color(for identity: String, dark: Bool = false) -> Color {
        color(at: index(for: key(identity)), dark: dark)
    }
}
