import Foundation

/// Shared bounds for the commit page used by History.
///
/// History is intentionally paginated: the initial snapshot reads one page,
/// and `RepoSession.loadMoreCommits(pageSize:)` appends exactly one more page.
/// Keeping this in RepoKit lets the preferences window and the repository
/// session use the same default and picker values.
public enum HistoryPagination {
    public static let defaultPageSize = 300
    public static let pageSizeOptions = [100, 200, 300, 500, 1000]
    /// Hard ceiling for the in-memory History window. Beyond this the graph
    /// layout and row models cost more than the feature is worth; the footer
    /// explains that the window is capped.
    public static let maxLoadedCommits = 10_000

    /// Keeps a hand-edited preference from asking git for an absurd window.
    public static func normalized(_ value: Int) -> Int {
        min(max(value, 1), maxLoadedCommits)
    }
}
