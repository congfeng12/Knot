import AppKit
import SwiftUI

/// Draws a small capsule drag block centered on the native sidebar splitter
/// and resizes the branch column through the enclosing `NSSplitView`.
///
/// `NavigationSplitView` keeps its toolbar integration, while this overlay
/// gives the sidebar the same explicit drag-handle affordance as the commit
/// detail drawer.
struct BranchSidebarResizeHandleOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> BranchSidebarResizeHandleView {
        BranchSidebarResizeHandleView(frame: .zero)
    }

    func updateNSView(_ nsView: BranchSidebarResizeHandleView, context: Context) {
        nsView.refreshHandlePosition()
    }
}

final class BranchSidebarResizeHandleView: NSView {
    private weak var splitView: NSSplitView?
    private weak var sidebarWrapper: NSView?
    private var resizeObserver: NSObjectProtocol?

    private var handleFrame: NSRect = .zero
    private var dragStartWindowX: CGFloat?
    private var dragStartWidth: CGFloat = 0
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    private let minimumSidebarWidth: CGFloat = 220
    private let maximumSidebarWidth: CGFloat = 360
    private let handleThickness: CGFloat = 4
    private let handleLength: CGFloat = 32
    private let hitWidth: CGFloat = 28
    private let hitHeight: CGFloat = 56

    deinit {
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
        }
    }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachToSplitViewIfNeeded()
        refreshHandlePosition()
    }

    override func layout() {
        super.layout()
        attachToSplitViewIfNeeded()
        refreshHandlePosition()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !handleFrame.isEmpty, handleFrame.contains(point) else { return nil }
        return self
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !handleFrame.isEmpty else { return }
        addCursorRect(handleFrame, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        guard !handleFrame.isEmpty else {
            trackingArea = nil
            return
        }
        let area = NSTrackingArea(
            rect: handleFrame,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let sidebarWrapper else { return }
        dragStartWindowX = event.locationInWindow.x
        dragStartWidth = sidebarWrapper.frame.width
    }

    override func mouseDragged(with event: NSEvent) {
        guard let splitView,
              let startX = dragStartWindowX,
              let sidebarWrapper else { return }
        let delta = event.locationInWindow.x - startX
        let proposed = min(
            maximumSidebarWidth,
            max(minimumSidebarWidth, dragStartWidth + delta)
        )
        splitView.setPosition(proposed, ofDividerAt: 0)
        _ = sidebarWrapper
        refreshHandlePosition()
    }

    override func mouseUp(with event: NSEvent) {
        dragStartWindowX = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard handleFrame.width > 0, handleFrame.height > 0 else { return }
        let capsule = NSRect(
            x: handleFrame.midX - handleThickness / 2,
            y: handleFrame.midY - handleLength / 2,
            width: handleThickness,
            height: handleLength
        )
        let color = isHovered
            ? NSColor.secondaryLabelColor.withAlphaComponent(0.78)
            : NSColor.tertiaryLabelColor.withAlphaComponent(0.5)
        color.setFill()
        NSBezierPath(roundedRect: capsule, xRadius: 2, yRadius: 2).fill()
    }

    func refreshHandlePosition() {
        attachToSplitViewIfNeeded()
        guard let splitView,
              window != nil,
              let sidebarWrapper = resolvedSidebarWrapper(in: splitView) else {
            setHandleFrame(.zero)
            return
        }
        self.sidebarWrapper = sidebarWrapper
        let dividerX = sidebarWrapper.frame.maxX
        let total = splitView.bounds.width
        guard dividerX > 10, dividerX < total - 10 else {
            setHandleFrame(.zero)
            return
        }
        let point = convert(
            NSPoint(x: dividerX, y: splitView.bounds.midY),
            from: splitView
        )
        let frame = NSRect(
            x: point.x - hitWidth / 2,
            y: self.bounds.midY - hitHeight / 2,
            width: hitWidth,
            height: hitHeight
        )
        setHandleFrame(frame)
    }

    private func setHandleFrame(_ frame: NSRect) {
        guard frame != handleFrame else { return }
        handleFrame = frame
        window?.invalidateCursorRects(for: self)
        updateTrackingAreas()
        needsDisplay = true
    }

    private func attachToSplitViewIfNeeded() {
        guard let current = splitView ?? findSplitView(in: window?.contentView) else { return }
        guard current !== splitView else { return }
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
        }
        splitView = current
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification,
            object: current,
            queue: .main
        ) { [weak self] _ in
            self?.refreshHandlePosition()
        }
    }

    private func findSplitView(in view: NSView?) -> NSSplitView? {
        guard let view else { return nil }
        if let split = view as? NSSplitView,
           split.bounds.width > 300,
           split.bounds.height > 200 {
            return split
        }
        for sub in view.subviews {
            if let found = findSplitView(in: sub) { return found }
        }
        return nil
    }

    /// The sidebar item wrapper is the tall leading child; the other item
    /// wrapper spans the full width and the shadow/divider helper views are
    /// very narrow.
    private func resolvedSidebarWrapper(in splitView: NSSplitView) -> NSView? {
        let total = splitView.bounds.width
        return splitView.subviews.first { sub in
            let frame = sub.frame
            return frame.height > splitView.bounds.height * 0.5
                && frame.minX <= 0.5
                && frame.width > 80
                && frame.width < total - 80
        }
    }
}
