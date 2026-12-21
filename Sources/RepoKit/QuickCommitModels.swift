import Foundation
import GitKit

/// Structured outcome for the menu bar Quick Commit flow.
///
/// It distinguishes a failed commit from a successful commit whose optional
/// push failed, so the panel never invites a duplicate commit on push failure.
public struct QuickCommitOutcome: Equatable, Sendable {
    public let committed: Bool
    public let commitOID: String?
    public let pushAttempted: Bool
    public let pushed: Bool?
    public let errorMessage: String?

    public init(
        committed: Bool,
        commitOID: String?,
        pushAttempted: Bool,
        pushed: Bool?,
        errorMessage: String?
    ) {
        self.committed = committed
        self.commitOID = commitOID
        self.pushAttempted = pushAttempted
        self.pushed = pushed
        self.errorMessage = errorMessage
    }

    public static func commitFailure(_ message: String) -> QuickCommitOutcome {
        QuickCommitOutcome(
            committed: false,
            commitOID: nil,
            pushAttempted: false,
            pushed: nil,
            errorMessage: message
        )
    }

    public static func committed(
        oid: String?,
        pushAttempted: Bool,
        pushed: Bool?,
        errorMessage: String?
    ) -> QuickCommitOutcome {
        QuickCommitOutcome(
            committed: true,
            commitOID: oid,
            pushAttempted: pushAttempted,
            pushed: pushed,
            errorMessage: errorMessage
        )
    }
}

/// Outcome of a staging action initiated from the menu bar Quick Commit
/// panel. Conflict-marker or unmerged files are routed to the main window
/// instead of bypassing the shared precheck.
public enum QuickStageOutcome: Equatable, Sendable {
    case completed
    case needsMainWindow(String)
    case failed(String)
}

/// Result of the shared conflict-marker precheck used by both the main
/// Changes list and menu bar Quick Commit.
public enum StageConflictPrecheck: Equatable, Sendable {
    case allowed
    case needsConfirmation(message: String)
}
