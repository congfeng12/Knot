import AppKit
import SwiftUI

/// Shared visual language for Knot, aligned with Nimble's light palette.
public enum KnotTheme {
    public enum Colors {
        public static let sidebarBackground = adaptive(0xF5F5F7, 0x242426)
        public static let contentBackground = adaptive(0xFFFFFF, 0x1C1C1E)
        public static let listHighlight = adaptive(0xF0F0F5, 0x303034)
        public static let rowSelection = adaptive(0xE8E8ED, 0x3A3A3E)
        public static let divider = adaptive(0xE5E5EA, 0x3A3A3E)

        // Status badges (filled squares with a white letter).
        public static let statusModified = Color(red: 0.04, green: 0.52, blue: 1.0) // blue M
        public static let statusAdded = Color(red: 0.15, green: 0.60, blue: 0.32) // green A
        public static let statusDeleted = Color(red: 0.84, green: 0.06, blue: 0.12) // red D
        public static let statusRenamed = Color(red: 0.45, green: 0.36, blue: 0.85) // purple R
        public static let statusConflict = Color(red: 0.84, green: 0.06, blue: 0.12)

        // Diff highlighting.
        public static let additionHighlight = adaptive(0xD6F5E0, 0x1E3A2A)
        public static let deletionHighlight = adaptive(0xFFE0E0, 0x3A2023)
        public static let additionText = adaptive(0x1C783D, 0x6BD89A)
        public static let deletionText = adaptive(0xB31721, 0xFF8A8A)

        // Secondary text.
        public static let secondaryText = Color.secondary
        public static let tertiaryText = Color(nsColor: .tertiaryLabelColor)

        // Graph lanes (Nimble-style saturated palette).
        public static let graphPalette: [Color] = [
            Color(red: 0.04, green: 0.52, blue: 1.0),
            Color(red: 0.19, green: 0.72, blue: 0.35),
            Color(red: 1.0, green: 0.62, blue: 0.04),
            Color(red: 0.75, green: 0.36, blue: 0.95),
            Color(red: 1.0, green: 0.22, blue: 0.37),
            Color(red: 0.22, green: 0.82, blue: 0.80),
            Color(red: 0.37, green: 0.36, blue: 0.90),
            Color(red: 1.0, green: 0.84, blue: 0.04),
        ]

        public static func graphColor(_ index: Int) -> Color {
            // `abs(Int.min)` traps; modulo-first handles every Int value.
            graphPalette[((index % graphPalette.count) + graphPalette.count) % graphPalette.count]
        }

        /// Resolves one semantic colour per appearance. `Color(nsColor:)`
        /// keeps the value dynamic, so switching the app appearance updates
        /// every existing window without rebuilding the view tree.
        static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return nsColor(isDark ? dark : light)
            })
        }

        static func adaptiveAlpha(_ light: CGFloat, _ dark: CGFloat) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark
                    ? NSColor.white.withAlphaComponent(dark)
                    : NSColor.black.withAlphaComponent(light)
            })
        }

        private static func nsColor(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        }
    }

    public enum Fonts {
        // 语义字号档位：覆盖原有 9–16pt 常用组合，新增视图优先使用这些 token。
        public static let micro = Font.system(size: 9)
        public static let microMedium = Font.system(size: 9, weight: .medium)
        public static let microSemibold = Font.system(size: 9, weight: .semibold)
        public static let caption = Font.system(size: 9.5)
        public static let captionMedium = Font.system(size: 9.5, weight: .medium)
        public static let captionSemibold = Font.system(size: 9.5, weight: .semibold)
        public static let captionMono = Font.system(size: 9.5, design: .monospaced)
        public static let footnote = Font.system(size: 10)
        public static let footnoteMedium = Font.system(size: 10, weight: .medium)
        public static let footnoteSemibold = Font.system(size: 10, weight: .semibold)
        public static let footnoteMono = Font.system(size: 10, design: .monospaced)
        public static let small = Font.system(size: 10.5)
        public static let smallMedium = Font.system(size: 10.5, weight: .medium)
        public static let smallSemibold = Font.system(size: 10.5, weight: .semibold)
        public static let smallMono = Font.system(size: 10.5, design: .monospaced)
        public static let smallSemiboldMono = Font.system(size: 10.5, weight: .semibold, design: .monospaced)
        public static let body = Font.system(size: 11)
        public static let bodyMedium = Font.system(size: 11, weight: .medium)
        public static let bodySemibold = Font.system(size: 11, weight: .semibold)
        public static let bodyLarge = Font.system(size: 11.5)
        public static let bodyLargeMedium = Font.system(size: 11.5, weight: .medium)
        public static let bodyLargeSemibold = Font.system(size: 11.5, weight: .semibold)
        public static let bodyLargeMono = Font.system(size: 11.5, design: .monospaced)
        public static let callout = Font.system(size: 12)
        public static let calloutMedium = Font.system(size: 12, weight: .medium)
        public static let calloutSemibold = Font.system(size: 12, weight: .semibold)
        public static let calloutLarge = Font.system(size: 12.5)
        public static let calloutLargeMedium = Font.system(size: 12.5, weight: .medium)
        public static let calloutLargeSemibold = Font.system(size: 12.5, weight: .semibold)
        public static let listTitle = Font.system(size: 12.5, weight: .semibold)
        public static let listSubtitle = Font.system(size: 11)
        public static let title = Font.system(size: 13, weight: .semibold)
        public static let titleMedium = Font.system(size: 13, weight: .medium)
        public static let titleBold = Font.system(size: 13, weight: .bold)
        public static let sectionHeader = Font.system(size: 12, weight: .semibold)
        public static let sheetTitle = Font.system(size: 15, weight: .semibold)
        public static let largeTitle = Font.system(size: 16, weight: .semibold)
        public static let captionMediumMono = Font.system(size: 9.5, weight: .medium, design: .monospaced)
        public static let footnoteSemiboldMono = Font.system(size: 10, weight: .semibold, design: .monospaced)
        public static let smallMediumMono = Font.system(size: 10.5, weight: .medium, design: .monospaced)
        public static let bodyMono = Font.system(size: 11, design: .monospaced)
        public static let bodyLargeSemiboldMono = Font.system(size: 11.5, weight: .semibold, design: .monospaced)
        public static let calloutMono = Font.system(size: 12, design: .monospaced)
        public static let sheetTitleMedium = Font.system(size: 15, weight: .medium)
        public static let code = Font.system(size: 11.5, design: .monospaced)
        public static let codeSmall = Font.system(size: 10, design: .monospaced)
    }

    public enum Metrics {
        public static let windowMin = CGSize(width: 1080, height: 680)
        public static let windowDefault = CGSize(width: 1200, height: 700)
        public static let toolbarHeight: CGFloat = 52
        public static let sidebarWidth: CGFloat = 240
        public static let changesWidth: CGFloat = 350
        public static let commitBarHeight: CGFloat = 100
        public static let sidebarRowHeight: CGFloat = 32
        public static let sectionHeaderHeight: CGFloat = 40
        public static let changeRowHeight: CGFloat = 36
        public static let historyRowHeight: CGFloat = 30
        public static let diffRowHeight: CGFloat = 17
        public static let graphLaneWidth: CGFloat = 16
        public static let detailOverlayTopInset: CGFloat = 60
    }
}

// MARK: - Nimble 0.0.49 exact palette

/// Tokens sampled from Nimble 0.0.49 (`Assets.car` plus 1200×700 window
/// captures). They are an additive layer: the semantic tokens declared above
/// keep their existing meaning, these names mirror Nimble pixel values.
public extension KnotTheme.Colors {
    static let nimbleBackground = adaptive(0xFAFAFA, 0x1C1C1E)
    static let nimbleCardBackground = adaptive(0xFFFFFF, 0x2C2C2E)
    static let nimbleCardBorder = adaptiveAlpha(0.08, 0.10)
    static let nimbleControlFill = adaptiveAlpha(0.055, 0.10)
    static let nimbleHoverFill = adaptiveAlpha(0.045, 0.07)
    static let nimblePressedFill = adaptiveAlpha(0.10, 0.14)
    static let nimbleListHighlight = adaptive(0xECECEC, 0x303034)
    static let nimbleTextPrimary = adaptive(0x272A2F, 0xF2F2F7)
    static let nimbleTextSecondary = adaptive(0x494D53, 0xB8B8BE)
    static let nimbleTextTertiary = adaptive(0x878B91, 0x8E8E93)
    static let nimblePositive = adaptive(0x009E66, 0x30D17E)
    static let nimbleNegative = adaptive(0xD84848, 0xFF6B6B)
    static let nimbleModified = adaptive(0x005CFF, 0x5B8CFF)
    static let nimbleUntracked = adaptive(0x9658F0, 0xB58CFF)
    static let nimbleRenamed = adaptive(0x9848ED, 0xB58CFF)
    static let nimbleNeutralFill = adaptive(0xE6E6E6, 0x3A3A3C)
    static let nimbleAdditionHighlight = adaptive(0xE1F0E4, 0x1E3A2A)
    static let nimbleDeletionHighlight = adaptive(0xFAE6E6, 0x3A2023)
    static let nimblePinned = Color(red: 0xE3 / 255.0, green: 0xA8 / 255.0, blue: 0x00 / 255.0)
    static let nimbleGroupOrange = Color(red: 0xFF / 255.0, green: 0x8E / 255.0, blue: 0x00 / 255.0)
    static let nimbleGroupPink = Color(red: 0xFF / 255.0, green: 0x3A / 255.0, blue: 0x98 / 255.0)
    static let nimbleGroupPurple = Color(red: 0x98 / 255.0, green: 0x48 / 255.0, blue: 0xED / 255.0)
    static let nimbleGroupTeal = Color(red: 0x00 / 255.0, green: 0xB3 / 255.0, blue: 0xBA / 255.0)
    static let nimbleDivider = adaptiveAlpha(0.08, 0.12)
    static let nimbleSidebar = adaptive(0xEDEDEB, 0x242426)
    /// Project strip and branch/tag sidebar use two cool, pale greys so the
    /// boundary reads from colour alone without a hairline divider.
    static let nimbleProjectColumn = adaptive(0xF2F5F9, 0x20242B)
    static let nimbleBranchColumn = adaptive(0xE7EDF5, 0x262B34)
    static let nimbleSelection = adaptive(0xD9D9D8, 0x3A3A3E)
    static let nimbleScrim = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor.black.withAlphaComponent(isDark ? 0.55 : 0.16)
    })

    /// Filled action buttons. Sampled from the branch capsule the user picked:
    /// #265BF6 blue for normal actions, #C8524E red for destructive ones.
    static let actionPrimary = Color(red: 0x26 / 255.0, green: 0x5B / 255.0, blue: 0xF6 / 255.0)
    static let actionDestructive = Color(red: 0xC8 / 255.0, green: 0x52 / 255.0, blue: 0x4E / 255.0)

    /// Branch/ref capsule palette, in Nimble's asset order.
    static let branchPalette: [Color] = [
        Color(red: 0x00 / 255.0, green: 0x5C / 255.0, blue: 0xFF / 255.0), // #005CFF
        Color(red: 0x00 / 255.0, green: 0x9E / 255.0, blue: 0x66 / 255.0), // #009E66
        Color(red: 0xD8 / 255.0, green: 0x48 / 255.0, blue: 0x48 / 255.0), // #D84848
        Color(red: 0x96 / 255.0, green: 0x58 / 255.0, blue: 0xF0 / 255.0), // #9658F0
        Color(red: 0xFF / 255.0, green: 0x8E / 255.0, blue: 0x00 / 255.0), // #FF8E00
        Color(red: 0xFF / 255.0, green: 0x3A / 255.0, blue: 0x98 / 255.0), // #FF3A98
        Color(red: 0x00 / 255.0, green: 0xB3 / 255.0, blue: 0xBA / 255.0), // #00B3BA
        Color(red: 0x98 / 255.0, green: 0x48 / 255.0, blue: 0xED / 255.0), // #9848ED
    ]

    /// Stable per-branch colour derived from the branch short name (FNV-1a).
    static func branchColor(_ name: String) -> Color {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in name.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return branchPalette[Int(hash % UInt64(branchPalette.count))]
    }

    /// Nimble paints commit-graph lanes by cycling the first three branch hues:
    /// sampling the 1200×700 history window gives lane colours
    /// blue `#005CFF`, green `#009E66`, red `#D84848` and then blue again for a
    /// fourth concurrent lane.
    static let nimbleGraphPalette: [Color] = Array(branchPalette.prefix(3))

    static func nimbleGraphColor(_ index: Int) -> Color {
        nimbleGraphPalette[((index % nimbleGraphPalette.count) + nimbleGraphPalette.count) % nimbleGraphPalette.count]
    }
}

public extension KnotTheme.Fonts {
    /// Commit subject in the History list. The 1200×700 Nimble capture measures
    /// 12pt (a 12.5pt render is 2–5pt too wide for every sampled subject).
    static let nimbleHistoryTitle = Font.system(size: 12)
    /// Right-aligned commit date. Measured 12pt as well: "Today, 9:47" is 64px
    /// wide in the reference, exactly the 12pt advance (11pt renders 59px).
    static let nimbleHistoryDate = Font.system(size: 12)
    /// Branch/tag capsule label (Nimble: 10pt semibold, white).
    static let nimbleRefCapsule = Font.system(size: 10, weight: .semibold)
}


public extension Color {
    /// Single shared hex parser for design-system and feature palettes.
    init(knotHex hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
