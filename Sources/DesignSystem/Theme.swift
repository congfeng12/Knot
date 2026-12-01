import SwiftUI

/// Shared visual language for Knot, aligned with Nimble's light palette.
public enum KnotTheme {
    public enum Colors {
        /// Control accent (checkboxes, selection, buttons).
        public static let accent = Color(red: 0.04, green: 0.52, blue: 1.0) // #0A84FF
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
            graphPalette[abs(index) % graphPalette.count]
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
        public static let sidebarWidth: CGFloat = 228
        public static let changesWidth: CGFloat = 330
        public static let rowHeight: CGFloat = 26
        public static let changeRowHeight: CGFloat = 34
        public static let historyRowHeight: CGFloat = 46
        public static let graphLaneWidth: CGFloat = 14
    }
}
