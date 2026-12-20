import AppKit
import SwiftUI

/// Draws the branch-column splitter and a capsule drag block that is hidden
/// until the pointer enters the divider strip. The block resizes the sidebar
/// through the enclosing `NSSplitView`; the divider line breaks around the
/// handle like `ResizableSplitView` does for the commit-detail drawer.
struct BranchSidebarResizeHandleOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> BranchSidebarResizeHandleView {
        BranchSidebarResizeHandleView(frame: .zero)
    }

    func updateNSView(_ nsView: BranchSidebarResizeHandleView, context: Context) {
        nsView.refreshHandlePositionIfNeeded()
    }
}

final class BranchSidebarResizeHandleView: NSView {
    private weak var splitView: NSSplitView?
    private weak var sidebarWrapper: NSView?
    private var resizeObserver: NSObjectProtocol?

    private let capsuleView = CapsuleHandleView(frame: .zero)
    private var dividerHoverRect: NSRect = .zero
    private var handleHitFrame: NSRect = .zero
    private var dividerX: CGFloat?
    private var trackingArea: NSTrackingArea?
    private var isHandleRevealed = false
    private var isDragging = false
    private var dragStartWindowX: CGFloat?
    private var dragStartWidth: CGFloat = 0
    private var hiddenNativeDividers: [ObjectIdentifier: (view: NSView, wasHidden: Bool)] = [:]

    private let minimumSidebarWidth: CGFloat = 220
    private let maximumSidebarWidth: CGFloat = 360
    private let handleThickness: CGFloat = 4
    private let handleLength: CGFloat = 32
    private let hitWidth: CGFloat = 28
    private let hitHeight: CGFloat = 56
    private let hoverWidth: CGFloat = 28
    private let handleGap: CGFloat = 10
    private let revealDuration: TimeInterval = 0.16
    private let hideDuration: TimeInterval = 0.14

    deinit {
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
        }
        restoreNativeDividers()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            restoreNativeDividers()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        capsuleView.isHidden = true
        capsuleView.alphaValue = 0
        addSubview(capsuleView)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachToSplitViewIfNeeded()
        refreshHandlePosition()
        refreshHoverStateFromPointer()
    }

    override func layout() {
        super.layout()
        attachToSplitViewIfNeeded()
        refreshHandlePosition()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isHandleRevealed, !handleHitFrame.isEmpty, handleHitFrame.contains(point) {
            return self
        }
        // Swallow mouse-downs on the native divider line so the split view
        // cannot be resized from anywhere except the revealed drag block.
        if let dividerX, abs(point.x - dividerX) <= 3 {
            return self
        }
        return nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isHandleRevealed, !handleHitFrame.isEmpty else { return }
        addCursorRect(handleHitFrame, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        guard !dividerHoverRect.isEmpty, dividerHoverRect.width > 0 else {
            trackingArea = nil
            return
        }
        let area = NSTrackingArea(
            rect: dividerHoverRect,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isDragging else { return }
        revealHandle(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        guard !isDragging else { return }
        hideHandle(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard let sidebarWrapper,
              isHandleRevealed,
              handleHitFrame.contains(local) else { return }
        isDragging = true
        dragStartWindowX = event.locationInWindow.x
        dragStartWidth = sidebarWrapper.frame.width
    }

    override func mouseDragged(with event: NSEvent) {
        guard let splitView, let startX = dragStartWindowX else { return }
        let delta = event.locationInWindow.x - startX
        let proposed = min(
            maximumSidebarWidth,
            max(minimumSidebarWidth, dragStartWidth + delta)
        )
        splitView.setPosition(proposed, ofDividerAt: 0)
        refreshHandlePosition()
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
        dragStartWindowX = nil
        refreshHoverStateFromPointer()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let dividerX else { return }
        let lineRect = NSRect(
            x: dividerX - 0.5,
            y: 0,
            width: 1,
            height: bounds.height
        )
        let edge = BranchColumnPalette.lineEdge
        let center = BranchColumnPalette.lineCenter
        guard let gradient = NSGradient(colors: [edge, center, edge]) else { return }

        let path = NSBezierPath()
        if capsuleView.isHidden {
            path.appendRect(lineRect)
        } else {
            let clearance = handleLength / 2 + handleGap
            let lower = max(0, bounds.midY - clearance)
            let upper = min(bounds.height, bounds.midY + clearance)
            if lower > 0 {
                path.appendRect(NSRect(x: lineRect.minX, y: 0, width: lineRect.width, height: lower))
            }
            if upper < bounds.height {
                path.appendRect(NSRect(
                    x: lineRect.minX,
                    y: upper,
                    width: lineRect.width,
                    height: bounds.height - upper
                ))
            }
        }
        guard !path.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        gradient.draw(in: lineRect, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// SwiftUI re-runs updateNSView for unrelated model changes; geometry is
    /// already maintained by layout/resize notifications once attached.
    func refreshHandlePositionIfNeeded() {
        guard window != nil, splitView == nil else { return }
        refreshHandlePosition()
    }

    func refreshHandlePosition() {
        attachToSplitViewIfNeeded()
        guard let splitView,
              window != nil,
              let sidebarWrapper = resolvedSidebarWrapper(in: splitView) else {
            clearHandleGeometry()
            return
        }
        self.sidebarWrapper = sidebarWrapper
        let divider = sidebarWrapper.frame.maxX
        let total = splitView.bounds.width
        guard divider > 10, divider < total - 10 else {
            clearHandleGeometry()
            return
        }
        hideNativeDivider(in: splitView)
        let point = convert(
            NSPoint(x: divider, y: splitView.bounds.midY),
            from: splitView
        )
        let newHandleFrame = NSRect(
            x: point.x - hitWidth / 2,
            y: bounds.midY - hitHeight / 2,
            width: hitWidth,
            height: hitHeight
        )
        let newHoverRect = NSRect(
            x: point.x - hoverWidth / 2,
            y: 0,
            width: hoverWidth,
            height: bounds.height
        )
        let changed = point.x != dividerX
            || newHandleFrame != handleHitFrame
            || newHoverRect != dividerHoverRect
        dividerX = point.x
        handleHitFrame = newHandleFrame
        dividerHoverRect = newHoverRect
        capsuleView.frame = newHandleFrame
        if changed {
            window?.invalidateCursorRects(for: self)
            updateTrackingAreas()
            needsDisplay = true
        }
        if isHandleRevealed {
            capsuleView.isHidden = false
        }
    }

    private func clearHandleGeometry() {
        let hadGeometry = dividerX != nil || !handleHitFrame.isEmpty
        dividerX = nil
        handleHitFrame = .zero
        dividerHoverRect = .zero
        sidebarWrapper = nil
        if !capsuleView.isHidden {
            capsuleView.isHidden = true
            capsuleView.alphaValue = 0
        }
        isHandleRevealed = false
        if hadGeometry {
            window?.invalidateCursorRects(for: self)
            updateTrackingAreas()
            needsDisplay = true
        }
    }

    private func revealHandle(animated: Bool) {
        guard !isHandleRevealed, dividerX != nil else { return }
        isHandleRevealed = true
        capsuleView.isHidden = false
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        guard animated else {
            capsuleView.alphaValue = 1
            return
        }
        capsuleView.alphaValue = min(capsuleView.alphaValue, 0.2)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = revealDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            capsuleView.animator().alphaValue = 1
        }
    }

    private func hideHandle(animated: Bool) {
        guard isHandleRevealed else { return }
        isHandleRevealed = false
        window?.invalidateCursorRects(for: self)
        guard animated else {
            capsuleView.isHidden = true
            capsuleView.alphaValue = 0
            needsDisplay = true
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = hideDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            capsuleView.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            DispatchQueue.main.async {
                guard let self, !self.isHandleRevealed, !self.isDragging else { return }
                self.capsuleView.isHidden = true
                self.needsDisplay = true
            }
        })
    }

    private func refreshHoverStateFromPointer() {
        guard let window, dividerX != nil else { return }
        let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if dividerHoverRect.contains(local) {
            revealHandle(animated: true)
        } else if !isDragging {
            hideHandle(animated: true)
        }
    }

    private func attachToSplitViewIfNeeded() {
        guard let current = splitView ?? findSplitView(in: window?.contentView) else { return }
        guard current !== splitView else { return }
        if splitView != nil {
            restoreNativeDividers()
        }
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

    /// Hidden native divider is replaced by the gradient line drawn by this
    /// overlay so it can open a clearance gap around the hover capsule.
    private func hideNativeDivider(in splitView: NSSplitView) {
        for subview in splitView.subviews
        where String(describing: type(of: subview)).contains("NSSplitDividerView") {
            let key = ObjectIdentifier(subview)
            if hiddenNativeDividers[key] == nil {
                hiddenNativeDividers[key] = (subview, subview.isHidden)
            }
            if !subview.isHidden {
                subview.isHidden = true
            }
        }
    }

    /// Restores the original hidden state of AppKit's private divider views
    /// when the overlay is detached or deallocated.
    private func restoreNativeDividers() {
        for entry in hiddenNativeDividers.values {
            entry.view.isHidden = entry.wasHidden
        }
        hiddenNativeDividers.removeAll()
    }

    private func findSplitView(in view: NSView?) -> NSSplitView? {
        guard let view else { return nil }
        if let split = view as? NSSplitView,
           split.bounds.width > 300,
           split.bounds.height > 200,
           split.subviews.contains(where: { subview in
               let frame = subview.frame
               return frame.height > split.bounds.height * 0.5
                   && frame.minX <= 0.5
                   && frame.width > 80
                   && frame.width < split.bounds.width - 80
           }) {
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

/// Visible capsule that fades/scales in when the pointer approaches the
/// branch-column divider.
private final class CapsuleHandleView: NSView {
    private let thickness: CGFloat = 4
    private let length: CGFloat = 32

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let capsule = NSRect(
            x: bounds.midX - thickness / 2,
            y: bounds.midY - length / 2,
            width: thickness,
            height: length
        )
        BranchColumnPalette.capsule.setFill()
        NSBezierPath(roundedRect: capsule, xRadius: 2, yRadius: 2).fill()
    }
}

/// Colors derived from the branch-column background (#E7EDF5 / #262B34),
/// darkened slightly for the seam and drag capsule instead of neutral gray.
private enum BranchColumnPalette {
    static let lineEdge = adaptive(light: 0xD5DFEC, dark: 0x1D222A)
    static let lineCenter = adaptive(light: 0xC4D2E2, dark: 0x10141B)
    static let capsule = adaptive(light: 0xB6C7D9, dark: 0x46536A)

    private static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}
