import DesignSystem
import SwiftUI

/// In-window presentation for `ProjectDetailSheet` when the details belong to
/// the active repository model.
struct ProjectDetailOverlay: View {
    @ObservedObject var model: RepoViewModel

    @ViewBuilder
    var body: some View {
        if let state = model.projectDetailState {
            ProjectDetailStateOverlay(
                state: state,
                onRetry: { model.loadProjectDetail() },
                onClose: { model.dismissProjectDetail() }
            )
        }
    }
}

/// Shared detail overlay for both the active repository and Home recent items.
struct ProjectDetailStateOverlay: View {
    let state: RepoViewModel.ProjectDetailState
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        KnotDetailOverlayContainer(
            height: ProjectDetailSheet.overlayHeight(for: state),
            onDismiss: onClose
        ) {
            ProjectDetailSheet(
                state: state,
                onRetry: onRetry,
                onClose: onClose
            )
        }
    }
}
