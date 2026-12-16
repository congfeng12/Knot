import DesignSystem
import SwiftUI

/// In-window presentation for `TagDetailSheet`, matching the branch-detail
/// overlay's scrim, rounded card and compact-to-content growth.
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
            overlayContent
        }
    }

    private var overlayContent: some View {
        ZStack(alignment: .top) {
            KnotTheme.Colors.nimbleScrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.dismissTagDetail() }

            TagDetailSheet(
                model: model,
                onClose: { model.dismissTagDetail() }
            )
            .frame(
                width: TagDetailSheet.contentWidth,
                height: TagDetailSheet.contentHeight,
                alignment: .top
            )
            .frame(height: targetHeight, alignment: .top)
            .clipped()
            .background(KnotTheme.Colors.nimbleBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.22), radius: 28, y: 14)
            .padding(.top, 54)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
        }
        .animation(.easeInOut(duration: 0.26), value: targetHeight)
        .accessibilityAddTraits(.isModal)
        .background(
            Button(action: { model.dismissTagDetail() }) {
                EmptyView()
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
        )
    }
}
