import SwiftUI

/// Shared visual language for Knot, aligned with Nimble's light palette.
public enum KnotTheme {
    public enum Colors {
        public static let sidebarBackground = Color(red: 0.965, green: 0.965, blue: 0.972)
        public static let contentBackground = Color.white
        public static let listHighlight = Color(red: 0.94, green: 0.94, blue: 0.96) // #F0F0F5
        public static let rowSelection = Color(red: 0.91, green: 0.91, blue: 0.93)
        public static let divider = Color(red: 0.90, green: 0.90, blue: 0.92)

        // Status badges (filled squares with a white letter).
        public static let statusModified = Color(red: 0.04, green: 0.52, blue: 1.0) // blue M
        public static let statusAdded = Color(red: 0.15, green: 0.60, blue: 0.32) // green A
        public static let statusDeleted = Color(red: 0.84, green: 0.06, blue: 0.12) // red D
        public static let statusRenamed = Color(red: 0.45, green: 0.36, blue: 0.85) // purple R
        public static let statusConflict = Color(red: 0.84, green: 0.06, blue: 0.12)

        // Diff highlighting.
        public static let additionHighlight = Color(red: 0.84, green: 0.96, blue: 0.88)
        public static let deletionHighlight = Color(red: 1.0, green: 0.88, blue: 0.88)
        public static let additionText = Color(red: 0.11, green: 0.47, blue: 0.24)
        public static let deletionText = Color(red: 0.70, green: 0.09, blue: 0.13)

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
    }

    public enum Fonts {
        public static let body = Font.system(size: 12.5)
        public static let small = Font.system(size: 11)
        public static let listTitle = Font.system(size: 12.5, weight: .medium)
        public static let listSubtitle = Font.system(size: 10.5)
        public static let code = Font.system(size: 11.5, design: .monospaced)
        public static let codeSmall = Font.system(size: 10, design: .monospaced)
        public static let title = Font.system(size: 20, weight: .semibold)
        public static let sectionHeader = Font.system(size: 11.5, weight: .semibold)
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
    }
}

// MARK: - Nimble 0.0.49 exact palette

/// Tokens sampled from Nimble 0.0.49 (`Assets.car` plus 1200×700 window
/// captures). They are an additive layer: the semantic tokens declared above
/// keep their existing meaning, these names mirror Nimble pixel values.
public extension KnotTheme.Colors {
    static let nimbleBackground = Color(red: 0xFA / 255.0, green: 0xFA / 255.0, blue: 0xFA / 255.0)
    static let nimbleListHighlight = Color(red: 0xEC / 255.0, green: 0xEC / 255.0, blue: 0xEC / 255.0)
    static let nimbleTextPrimary = Color(red: 0x27 / 255.0, green: 0x2A / 255.0, blue: 0x2F / 255.0)
    static let nimbleTextSecondary = Color(red: 0x49 / 255.0, green: 0x4D / 255.0, blue: 0x53 / 255.0)
    static let nimbleTextTertiary = Color(red: 0x87 / 255.0, green: 0x8B / 255.0, blue: 0x91 / 255.0)
    static let nimblePositive = Color(red: 0x00 / 255.0, green: 0x9E / 255.0, blue: 0x66 / 255.0)
    static let nimbleNegative = Color(red: 0xD8 / 255.0, green: 0x48 / 255.0, blue: 0x48 / 255.0)
    static let nimbleModified = Color(red: 0x00 / 255.0, green: 0x5C / 255.0, blue: 0xFF / 255.0)
    static let nimbleUntracked = Color(red: 0x96 / 255.0, green: 0x58 / 255.0, blue: 0xF0 / 255.0)
    static let nimbleRenamed = Color(red: 0x98 / 255.0, green: 0x48 / 255.0, blue: 0xED / 255.0)
    static let nimbleNeutralFill = Color(red: 0xE6 / 255.0, green: 0xE6 / 255.0, blue: 0xE6 / 255.0)
    static let nimbleAdditionHighlight = Color(red: 0xE1 / 255.0, green: 0xF0 / 255.0, blue: 0xE4 / 255.0)
    static let nimbleDeletionHighlight = Color(red: 0xFA / 255.0, green: 0xE6 / 255.0, blue: 0xE6 / 255.0)
    static let nimblePinned = Color(red: 0xE3 / 255.0, green: 0xA8 / 255.0, blue: 0x00 / 255.0)
    static let nimbleGroupOrange = Color(red: 0xFF / 255.0, green: 0x8E / 255.0, blue: 0x00 / 255.0)
    static let nimbleGroupPink = Color(red: 0xFF / 255.0, green: 0x3A / 255.0, blue: 0x98 / 255.0)
    static let nimbleGroupPurple = Color(red: 0x98 / 255.0, green: 0x48 / 255.0, blue: 0xED / 255.0)
    static let nimbleGroupTeal = Color(red: 0x00 / 255.0, green: 0xB3 / 255.0, blue: 0xBA / 255.0)
    static let nimbleDivider = Color.black.opacity(0.08)
    static let nimbleSidebar = Color(red: 0.929, green: 0.929, blue: 0.922)
    static let nimbleSelection = Color(red: 0.851, green: 0.851, blue: 0.847)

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
