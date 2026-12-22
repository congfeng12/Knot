import Foundation

/// Project-column ordering preference persisted in UserDefaults.
public enum ProjectColumnSortOrder: String, CaseIterable, Identifiable, Sendable {
    public static let settingKey = "settings.projectColumnSortOrder"

    /// Keep the manual/open order of project tabs.
    case openOrder
    /// Put projects whose files changed most recently on top.
    case recentFileChange

    public var id: String { rawValue }

    public struct Entry<ID: Hashable>: Equatable {
        public let id: ID
        public let lastFileChange: Date?

        public init(id: ID, lastFileChange: Date?) {
            self.id = id
            self.lastFileChange = lastFileChange
        }
    }

    /// Orders project IDs for display. `recentFileChange` sorts descending by
    /// timestamp, puts projects without a timestamp last, and preserves the
    /// original order for ties; `openOrder` always keeps the input order.
    public static func ordered<ID: Hashable>(
        _ entries: [Entry<ID>],
        order: ProjectColumnSortOrder
    ) -> [ID] {
        guard order == .recentFileChange else { return entries.map(\.id) }
        let indexed = entries.enumerated()
        let sorted = indexed.sorted { lhs, rhs in
            switch (lhs.element.lastFileChange, rhs.element.lastFileChange) {
            case let (left?, right?) where left != right:
                return left > right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.offset < rhs.offset
            }
        }
        return sorted.map(\.element.id)
    }
}
