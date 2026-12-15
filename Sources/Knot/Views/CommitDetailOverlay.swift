import DesignSystem
import SwiftUI

/// In-window presentation for the commit summary. It mirrors the branch-detail
/// overlay so both inspectors share the same scrim, rounded card and
/// compact-to-content growth instead of flashing a native sheet first.
struct CommitDetailOverlay: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        if let state = model.commitDetailState {
            overlayContent(state)
        }
    }

    private func targetHeight(_ state: RepoViewModel.CommitDetailState) -> CGFloat {
        if state.isLoading { return CommitDetailSheet.compactHeight }
        if state.error != nil { return CommitDetailSheet.errorHeight }
        return CommitDetailSheet.contentHeight
    }

    private func overlayContent(_ state: RepoViewModel.CommitDetailState) -> some View {
        let height = targetHeight(state)
        return ZStack(alignment: .top) {
            KnotTheme.Colors.nimbleScrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.dismissCommitDetail() }

            CommitDetailSheet(
                model: model,
                state: state,
                onClose: { model.dismissCommitDetail() }
            )
            .frame(
                width: CommitDetailSheet.contentWidth,
                height: CommitDetailSheet.contentHeight,
                alignment: .top
            )
            .frame(height: height, alignment: .top)
            .clipped()
            .background(KnotTheme.Colors.nimbleBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.22), radius: 28, y: 14)
            .padding(.top, 64)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
        }
        .animation(.easeInOut(duration: 0.26), value: height)
        .accessibilityAddTraits(.isModal)
        .background(
            Button(action: { model.dismissCommitDetail() }) {
                EmptyView()
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
        )
    }
}
