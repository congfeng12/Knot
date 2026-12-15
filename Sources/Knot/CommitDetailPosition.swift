import Foundation

/// Where the History commit inspector appears. The bottom presentation keeps
/// the roomy two-column file list/diff layout; the trailing presentation uses
/// the full window height beside the commit list.
enum CommitDetailPosition: String, CaseIterable, Identifiable {
    case bottom
    case trailing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bottom: L10n.t("下弹窗")
        case .trailing: L10n.t("右侧弹窗")
        }
    }
}