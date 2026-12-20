import DesignSystem
import SwiftUI

/// In-window presentation for `TagDetailSheet`, sharing the detail overlay container.
struct TagDetailOverlay: View {
    @ObservedObject var model: RepoViewModel

    private var targetHeight: CGFloat {
        guard let state = model.tagDetailState else { return 0 }
        if state.isLoading { return TagDetailSheet.compactHeight }
        if state.error != nil { return TagDetailSheet.errorHeight }
        return TagDetailSheet.contentHeight
    }

    @ViewBuilder
    var body: some View {
        if model.tagDetailState != nil {
            KnotDetailOverlayContainer(
                height: targetHeight,
                onDismiss: { model.dismissTagDetail() }
            ) {
                TagDetailSheet(
                    model: model,
                    onClose: { model.dismissTagDetail() }
                )
            }
        }
    }
}
