import DesignSystem
import SwiftUI

/// In-window presentation for `BranchDetailSheet`.
///
/// The previous AppKit sheet had two visible appearances: the native sheet
/// slide-in, followed by a window resize when Git finished. An overlay has a
/// single appearance, starts at the compact height and grows in place, so a
/// slow `test16-lts`-style branch never flashes or re-presents.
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
            overlayContent
        }
    }

    private var overlayContent: some View {
        ZStack(alignment: .top) {
            KnotTheme.Colors.nimbleScrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.dismissBranchDetail() }

            BranchDetailSheet(
                model: model,
                onClose: { model.dismissBranchDetail() }
            )
            .frame(width: BranchDetailSheet.contentWidth, height: BranchDetailSheet.contentHeight, alignment: .top)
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
        .animation(.easeInOut(duration: 0.28), value: targetHeight)
        .accessibilityAddTraits(.isModal)
        .background(
            Button(action: { model.dismissBranchDetail() }) {
                EmptyView()
            }
            .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        )
    }
}
