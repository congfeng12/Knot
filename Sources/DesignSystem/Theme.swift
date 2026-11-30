import SwiftUI

/// Shared visual language for Knot.
public enum KnotTheme {
    public enum Colors {
        public static let sidebarBackground = Color(nsColor: .windowBackgroundColor)
        public static let accent = Color(red: 0.13, green: 0.42, blue: 0.78)
        public static let badgeAdded = Color(red: 0.15, green: 0.62, blue: 0.36)
        public static let badgeModified = Color(red: 0.85, green: 0.62, blue: 0.12)
        public static let badgeDeleted = Color(red: 0.82, green: 0.25, blue: 0.25)
        public static let diffAdditionBackground = Color(red: 0.87, green: 0.96, blue: 0.89)
        public static let diffDeletionBackground = Color(red: 0.99, green: 0.90, blue: 0.90)
        public static let secondaryText = Color.secondary
    }

    public enum Fonts {
        public static let body = Font.system(size: 12.5)
        public static let small = Font.system(size: 11)
        public static let code = Font.system(size: 12, design: .monospaced)
        public static let title = Font.system(size: 20, weight: .semibold)
    }

    public enum Metrics {
        public static let sidebarWidth: CGFloat = 230
        public static let changesWidth: CGFloat = 320
        public static let rowHeight: CGFloat = 26
    }
}
