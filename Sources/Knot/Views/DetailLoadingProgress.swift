import DesignSystem
import SwiftUI

/// Linear progress indicator shared by the detail overlays. Passing a concrete
/// progress renders a determinate bar; `nil` renders an indeterminate bar with
/// a continuously sliding highlight so every popup has the same loading motion.
struct DetailLoadingProgressBar: View {
    var progress: Double?
    @State private var phase: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let gradient = LinearGradient(
        colors: [
            KnotTheme.Colors.nimbleModified.opacity(0.55),
            KnotTheme.Colors.nimbleModified,
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 0)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(KnotTheme.Colors.nimbleHoverFill)
                if let progress {
                    let clamped = min(max(progress, 0), 1)
                    Capsule()
                        .fill(Self.gradient)
                        .frame(width: max(6, width * CGFloat(clamped)))
                        .animation(.easeOut(duration: 0.30), value: clamped)
                } else {
                    let segment = max(28, width * 0.32)
                    Capsule()
                        .fill(Self.gradient)
                        .frame(width: min(segment, width))
                        .offset(x: max(width - min(segment, width), 0) * phase)
                }
            }
            .frame(height: 6)
            .onAppear {
                guard progress == nil, !reduceMotion else { return }
                phase = 0
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                        phase = 1
                    }
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// Card treatment for in-progress detail popups (project, commit, tag).
struct DetailLoadingCard: View {
    let title: String
    var detail: String? = nil
    var progress: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Spacer(minLength: 8)
                if let progress {
                    let clamped = min(max(progress, 0), 1)
                    Text(verbatim: "\(Int((clamped * 100).rounded()))%")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            DetailLoadingProgressBar(progress: progress)
            if let detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.7)
        )
    }
}
