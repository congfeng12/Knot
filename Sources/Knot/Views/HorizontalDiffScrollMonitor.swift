import AppKit
import DesignSystem
import SwiftUI

/// 左右对比共用的双列同步横向滚动条：拖动任意一侧滑块更新同一个横向偏移。
struct HorizontalDiffScrollBar: View {
    let maxOffset: CGFloat
    let columnWidth: CGFloat
    @Binding var panOffset: CGFloat

    static let height: CGFloat = 16

    var body: some View {
        GeometryReader { geometry in
            let totalWidth = max(geometry.size.width, 1)
            let trackWidth = max((totalWidth - 1) / 2, 1)
            let visibleCodeWidth = max(
                columnWidth - SideBySideCell.horizontalChromeWidth,
                1
            )
            let totalCodeWidth = visibleCodeWidth + maxOffset
            let innerWidth = max(trackWidth - 16, 1)
            let thumbWidth = max(
                28,
                min(innerWidth, innerWidth * min(1, visibleCodeWidth / max(totalCodeWidth, 1)))
            )
            let travel = max(innerWidth - thumbWidth, 0)
            let progress = maxOffset > 0
                ? min(max(panOffset / maxOffset, 0), 1)
                : 0
            HStack(spacing: 0) {
                scrollTrack(
                    width: trackWidth,
                    innerWidth: innerWidth,
                    thumbWidth: thumbWidth,
                    travel: travel,
                    maxOffset: maxOffset,
                    progress: progress
                )
                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(width: 1)
                scrollTrack(
                    width: trackWidth,
                    innerWidth: innerWidth,
                    thumbWidth: thumbWidth,
                    travel: travel,
                    maxOffset: maxOffset,
                    progress: progress
                )
            }
            .frame(width: totalWidth, height: geometry.size.height)
        }
        .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
        }
        .help(L10n.t("左右滑动查看完整代码"))
    }

    private func scrollTrack(
        width: CGFloat,
        innerWidth: CGFloat,
        thumbWidth: CGFloat,
        travel: CGFloat,
        maxOffset: CGFloat,
        progress: CGFloat
    ) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(KnotTheme.Colors.nimbleControlFill)
                .frame(width: innerWidth, height: 4)
                .padding(.horizontal, 8)
            Capsule()
                .fill(Color(nsColor: .secondaryLabelColor).opacity(0.46))
                .frame(width: thumbWidth, height: 6)
                .offset(x: 8 + travel * progress)
        }
        .frame(width: width, height: Self.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard maxOffset > 0, travel > 0 else { return }
                    let x = min(max(value.location.x - 8 - thumbWidth / 2, 0), travel)
                    panOffset = (x / travel) * maxOffset
                }
        )
    }
}

/// 捕获差异区域内的触控板横滑 / Shift+滚轮，并写入共享横向滚动偏移。
struct HorizontalDiffScrollMonitor: NSViewRepresentable {
    let maxOffset: CGFloat
    @Binding var panOffset: CGFloat

    func makeNSView(context: Context) -> HorizontalDiffScrollMonitorView {
        let view = HorizontalDiffScrollMonitorView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: HorizontalDiffScrollMonitorView, context: Context) {
        configure(nsView)
    }

    /// 通过 Binding 读取实时状态并累加增量，避免连续触控板事件在 SwiftUI
    /// 重新求值前使用旧捕获值而丢失位移。
    private func configure(_ view: HorizontalDiffScrollMonitorView) {
        view.maxOffset = maxOffset
        let binding = _panOffset
        let limit = maxOffset
        view.onScroll = { delta in
            let current = binding.wrappedValue
            binding.wrappedValue = min(max(current + delta, 0), limit)
        }
    }
}

final class HorizontalDiffScrollMonitorView: NSView {
    var maxOffset: CGFloat = 0
    var onScroll: ((CGFloat) -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  self.maxOffset > 0,
                  let window = self.window else {
                return event
            }
            // 合成/真实滚轮事件的 event.window 可能为空，按当前指针在窗口中的位置判断是否位于差异区。
            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let local = self.convert(windowPoint, from: nil)
            guard self.bounds.contains(local) else { return event }
            let deltaX = event.scrollingDeltaX
            let deltaY = event.scrollingDeltaY
            let shifted = event.modifierFlags.contains(.shift)
            guard abs(deltaX) > abs(deltaY) || (shifted && abs(deltaY) > 0) else {
                return event
            }
            let raw = abs(deltaX) > abs(deltaY) ? deltaX : deltaY
            guard raw != 0 else { return event }
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            self.onScroll?(raw * scale)
            return nil
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}
