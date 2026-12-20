import DesignSystem
import SwiftUI

/// In-window presentation for `BranchDetailSheet`.
struct BranchDetailOverlay: View {
    @ObservedObject var model: RepoViewModel

    private var targetHeight: CGFloat {
        guard let state = model.branchDetailState else { return 0 }
        if state.isLoading { return BranchDetailSheet.compactHeight }
        if state.error != nil { return BranchDetailSheet.errorHeight }
        return BranchDetailSheet.contentHeight
    }

    @ViewBuilder
    var body: some View {
        if model.branchDetailState != nil {
            KnotDetailOverlayContainer(
                height: targetHeight,
                onDismiss: { model.dismissBranchDetail() }
            ) {
                BranchDetailSheet(
                    model: model,
                    onClose: { model.dismissBranchDetail() }
                )
            }
        }
    }
}
