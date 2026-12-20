import DesignSystem
import SwiftUI

/// In-window presentation for `ProjectDetailSheet`, sharing the detail overlay container.
struct ProjectDetailOverlay: View {
    @ObservedObject var model: RepoViewModel

    private func targetHeight(_ state: RepoViewModel.ProjectDetailState) -> CGFloat {
        if state.isLoadingSummary { return ProjectDetailSheet.compactHeight }
        if state.summaryError != nil { return ProjectDetailSheet.errorHeight }
        return ProjectDetailSheet.contentHeight
    }

    @ViewBuilder
    var body: some View {
        if let state = model.projectDetailState {
            KnotDetailOverlayContainer(
                height: targetHeight(state),
                onDismiss: { model.dismissProjectDetail() }
            ) {
                ProjectDetailSheet(
                    model: model,
                    state: state,
                    onClose: { model.dismissProjectDetail() }
                )
            }
        }
    }
}
