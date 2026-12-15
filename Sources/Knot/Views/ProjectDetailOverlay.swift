import DesignSystem
import SwiftUI

/// In-window presentation for `ProjectDetailSheet`, matching the branch-detail
/// overlay's scrim, rounded card and compact-to-content growth.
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
            overlayContent(state)
        }
    }

    private func overlayContent(_ state: RepoViewModel.ProjectDetailState) -> some View {
        let height = targetHeight(state)
        return ZStack(alignment: .top) {
            KnotTheme.Colors.nimbleScrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.dismissProjectDetail() }

            ProjectDetailSheet(
                model: model,
                state: state,
                onClose: { model.dismissProjectDetail() }
            )
            .frame(
                width: ProjectDetailSheet.contentWidth,
                height: ProjectDetailSheet.contentHeight,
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
            Button(action: { model.dismissProjectDetail() }) {
                EmptyView()
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
        )
    }
}
