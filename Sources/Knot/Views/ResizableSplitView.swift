import AppKit
import SwiftUI

/// Orientation for `ResizableSplitView`.
enum ResizableSplitAxis {
    /// Stacked panes with a horizontal divider (top / bottom).
    case horizontal
    /// Side-by-side panes with a vertical divider (left / right).
    case vertical
}

/// A lightweight, frame-based split view for the commit inspector.
///
/// `NSSplitView` insists on laying its arranged subviews out itself and, with
/// SwiftUI hosting views, collapsed the trailing inspector to its fitting
/// width instead of the requested width. A SwiftUI `DragGesture` that updates
/// an `@State` height re-evaluated the whole History view on every mouse
/// event, which caused the bottom drawer to flash.
///
/// This container owns both hosting views and a divider, sizes them in
/// `layout()`, and handles the divider drag entirely in AppKit. Resizing
/// therefore never invalidates SwiftUI state.
struct ResizableSplitView<Primary: View, Secondary: View>: NSViewRepresentable {
    let axis: ResizableSplitAxis
    let primary: Primary
    let secondary: Secondary
    let initialSecondarySize: CGFloat
    let minimumSecondarySize: CGFloat
    let maximumSecondarySize: CGFloat
    let primaryMinimumSize: CGFloat
    var showsResizeHandle = false

    func makeNSView(context: Context) -> ResizableSplitContainer<Primary, Secondary> {
        ResizableSplitContainer(
            axis: axis,
            primary: primary,
            secondary: secondary,
            initialSecondarySize: initialSecondarySize,
            minimumSecondarySize: minimumSecondarySize,
            maximumSecondarySize: maximumSecondarySize,
            primaryMinimumSize: primaryMinimumSize,
            showsResizeHandle: showsResizeHandle
        )
    }

    func updateNSView(
        _ splitView: ResizableSplitContainer<Primary, Secondary>,
        context: Context
    ) {
        splitView.update(
            primary: primary,
            secondary: secondary,
            minimumSecondarySize: minimumSecondarySize,
            maximumSecondarySize: maximumSecondarySize,
            primaryMinimumSize: primaryMinimumSize,
            showsResizeHandle: showsResizeHandle
        )
    }
}

@MainActor
final class ResizableSplitContainer<Primary: View, Secondary: View>: NSView {
    private let axis: ResizableSplitAxis
    private let primaryHost: NSHostingView<Primary>
    private let secondaryHost: NSHostingView<Secondary>
    private let divider: SplitDividerView

    private var secondarySize: CGFloat
    private var minimumSecondarySize: CGFloat
    private var maximumSecondarySize: CGFloat
    private var primaryMinimumSize: CGFloat
    private var dragStartSecondarySize: CGFloat?

    init(
        axis: ResizableSplitAxis,
        primary: Primary,
        secondary: Secondary,
        initialSecondarySize: CGFloat,
        minimumSecondarySize: CGFloat,
        maximumSecondarySize: CGFloat,
        primaryMinimumSize: CGFloat,
        showsResizeHandle: Bool
    ) {
        self.axis = axis
        self.primaryHost = NSHostingView(rootView: primary)
        self.secondaryHost = NSHostingView(rootView: secondary)
        self.divider = SplitDividerView(axis: axis, showsHandle: showsResizeHandle)
        self.secondarySize = initialSecondarySize
        self.minimumSecondarySize = minimumSecondarySize
        self.maximumSecondarySize = maximumSecondarySize
        self.primaryMinimumSize = primaryMinimumSize
        super.init(frame: .zero)

        for host in [primaryHost, secondaryHost] {
            host.translatesAutoresizingMaskIntoConstraints = true
            host.autoresizingMask = []
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
            addSubview(host)
        }
        addSubview(divider)

        divider.onDragBegan = { [weak self] in
            self?.dragStartSecondarySize = self?.secondarySize
        }
        divider.onDrag = { [weak self] translation in
            guard let self, let start = self.dragStartSecondarySize else { return }
            let delta = self.axis == .horizontal ? translation : -translation
            self.setSecondarySize(start + delta)
        }
        divider.onDragEnded = { [weak self] in
            self?.dragStartSecondarySize = nil
        }
    }

    required init?(coder: NSCoder) {
        nil
    }

    func update(
        primary: Primary,
        secondary: Secondary,
        minimumSecondarySize: CGFloat,
        maximumSecondarySize: CGFloat,
        primaryMinimumSize: CGFloat,
        showsResizeHandle: Bool
    ) {
        primaryHost.rootView = primary
        secondaryHost.rootView = secondary
        self.minimumSecondarySize = minimumSecondarySize
        self.maximumSecondarySize = maximumSecondarySize
        self.primaryMinimumSize = primaryMinimumSize
        divider.showsHandle = showsResizeHandle
        needsLayout = true
    }

    override func layout() {
        super.layout()

        let total = axis == .vertical ? bounds.width : bounds.height
        guard total > 0 else { return }

        let thickness = divider.thickness
        let available = max(0, total - thickness)
        let minimum = min(minimumSecondarySize, max(0, available - primaryMinimumSize))
        let maximum = min(
            maximumSecondarySize,
            max(minimum, available - primaryMinimumSize)
        )
        secondarySize = min(max(secondarySize, minimum), maximum)

        if axis == .vertical {
            let primaryWidth = max(0, bounds.width - secondarySize - thickness)
            primaryHost.frame = NSRect(
                x: 0,
                y: 0,
                width: primaryWidth,
                height: bounds.height
            )
            divider.frame = NSRect(
                x: primaryWidth,
                y: 0,
                width: thickness,
                height: bounds.height
            )
            secondaryHost.frame = NSRect(
                x: primaryWidth + thickness,
                y: 0,
                width: secondarySize,
                height: bounds.height
            )
        } else {
            let primaryHeight = max(0, bounds.height - secondarySize - thickness)
            secondaryHost.frame = NSRect(
                x: 0,
                y: 0,
                width: bounds.width,
                height: secondarySize
            )
            divider.frame = NSRect(
                x: 0,
                y: secondarySize,
                width: bounds.width,
                height: thickness
            )
            primaryHost.frame = NSRect(
                x: 0,
                y: secondarySize + thickness,
                width: bounds.width,
                height: primaryHeight
            )
        }
    }

    private func setSecondarySize(_ value: CGFloat) {
        let total = axis == .vertical ? bounds.width : bounds.height
        let thickness = divider.thickness
        let available = max(0, total - thickness)
        let minimum = min(minimumSecondarySize, max(0, available - primaryMinimumSize))
        let maximum = min(
            maximumSecondarySize,
            max(minimum, available - primaryMinimumSize)
        )
        secondarySize = min(max(value, minimum), maximum)
        needsLayout = true
    }
}

@MainActor
private final class SplitDividerView: NSView {
    let axis: ResizableSplitAxis
    var showsHandle: Bool {
        didSet { needsDisplay = true }
    }
    var onDragBegan: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    private var dragStart: NSPoint?

    init(axis: ResizableSplitAxis, showsHandle: Bool) {
        self.axis = axis
        self.showsHandle = showsHandle
        super.init(frame: .zero)
        setAccessibilityRole(.splitter)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    private var handleLength: CGFloat { 32 }
    private var handleThickness: CGFloat { 4 }
    private var handleClearanceLength: CGFloat { 40 }
    private var handleClearanceThickness: CGFloat { 10 }
    private var handleGap: CGFloat { 10 }

    var thickness: CGFloat {
        12
    }

    private var handleRect: NSRect {
        if axis == .horizontal {
            return NSRect(
                x: bounds.midX - handleLength / 2,
                y: bounds.midY - handleThickness / 2,
                width: handleLength,
                height: handleThickness
            )
        }
        return NSRect(
            x: bounds.midX - handleThickness / 2,
            y: bounds.midY - handleLength / 2,
            width: handleThickness,
            height: handleLength
        )
    }

    private var handleClearanceRect: NSRect {
        if axis == .horizontal {
            return NSRect(
                x: bounds.midX - handleClearanceLength / 2,
                y: bounds.midY - handleClearanceThickness / 2,
                width: handleClearanceLength,
                height: handleClearanceThickness
            )
        }
        return NSRect(
            x: bounds.midX - handleClearanceThickness / 2,
            y: bounds.midY - handleClearanceLength / 2,
            width: handleClearanceThickness,
            height: handleClearanceLength
        )
    }

    private var handleHitRect: NSRect {
        if axis == .horizontal {
            return NSRect(
                x: handleClearanceRect.minX - handleGap,
                y: 0,
                width: handleClearanceRect.width + handleGap * 2,
                height: bounds.height
            )
        }
        return NSRect(
            x: 0,
            y: handleClearanceRect.minY - handleGap,
            width: bounds.width,
            height: handleClearanceRect.height + handleGap * 2
        )
    }

    override var isOpaque: Bool {
        false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard showsHandle, let superview else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) && handleHitRect.contains(local) ? self : nil
    }

    override func resetCursorRects() {
        addCursorRect(
            handleHitRect,
            cursor: axis == .horizontal ? .resizeUpDown : .resizeLeftRight
        )
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard showsHandle else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard handleHitRect.contains(local) else { return }
        dragStart = event.locationInWindow
        onDragBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let current = event.locationInWindow
        let translation = axis == .horizontal
            ? current.y - start.y
            : current.x - start.x
        onDrag?(translation)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        onDragEnded?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let lineRect: NSRect
        let angle: CGFloat
        if axis == .vertical {
            lineRect = NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height)
            angle = 90
        } else {
            lineRect = NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1)
            angle = 0
        }

        // Fade the divider toward both ends so it reads as a soft seam rather
        // than a hard black rule against the pane backgrounds.
        let edge = NSColor.secondaryLabelColor.withAlphaComponent(0.02)
        let center = NSColor.secondaryLabelColor.withAlphaComponent(0.30)
        if let gradient = NSGradient(colors: [edge, center, edge]) {
            drawLine(gradient, lineRect: lineRect, angle: angle)
        }

        guard showsHandle else { return }
        NSColor.tertiaryLabelColor.withAlphaComponent(0.46).setFill()
        NSBezierPath(roundedRect: handleRect, xRadius: 2, yRadius: 2).fill()
    }

    /// Draws the gradient line in two segments so the handle sits in a clear gap.
    private func drawLine(_ gradient: NSGradient, lineRect: NSRect, angle: CGFloat) {
        let path = NSBezierPath()
        if axis == .horizontal {
            let leftEdge = max(0, handleClearanceRect.minX - handleGap)
            let rightEdge = min(bounds.width, handleClearanceRect.maxX + handleGap)
            if leftEdge > 0 {
                path.appendRect(NSRect(x: 0, y: lineRect.minY, width: leftEdge, height: lineRect.height))
            }
            if rightEdge < bounds.width {
                path.appendRect(NSRect(
                    x: rightEdge,
                    y: lineRect.minY,
                    width: bounds.width - rightEdge,
                    height: lineRect.height
                ))
            }
        } else {
            let lowerEdge = max(0, handleClearanceRect.minY - handleGap)
            let upperEdge = min(bounds.height, handleClearanceRect.maxY + handleGap)
            if lowerEdge > 0 {
                path.appendRect(NSRect(x: lineRect.minX, y: 0, width: lineRect.width, height: lowerEdge))
            }
            if upperEdge < bounds.height {
                path.appendRect(NSRect(
                    x: lineRect.minX,
                    y: upperEdge,
                    width: lineRect.width,
                    height: bounds.height - upperEdge
                ))
            }
        }
        guard !path.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        gradient.draw(in: lineRect, angle: angle)
        NSGraphicsContext.restoreGraphicsState()
    }
}
