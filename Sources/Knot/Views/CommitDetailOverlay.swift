import DesignSystem
import SwiftUI

/// In-window presentation for the commit summary, sharing the detail overlay container.
struct CommitDetailOverlay: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        if let state = model.commitDetailState {
            KnotDetailOverlayContainer(
                height: targetHeight(state),
                onDismiss: { model.dismissCommitDetail() }
            ) {
                CommitDetailSheet(
                    model: model,
                    state: state,
                    onClose: { model.dismissCommitDetail() }
                )
            }
        }
    }

    private func targetHeight(_ state: RepoViewModel.CommitDetailState) -> CGFloat {
        if state.isLoading { return CommitDetailSheet.compactHeight }
        if state.error != nil { return CommitDetailSheet.errorHeight }
        return CommitDetailSheet.contentHeight
    }
}
