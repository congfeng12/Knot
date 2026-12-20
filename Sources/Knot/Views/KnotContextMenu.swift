import AppKit
import DesignSystem
import SwiftUI

/// One action in a custom Knot context menu.
struct KnotContextMenuItem: Identifiable {
    enum Role {
        case normal
        case destructive
    }

    let id = UUID()
    let title: String
    let systemImage: String
    let role: Role
    let isEnabled: Bool
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String,
        role: Role = .normal,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.isEnabled = isEnabled
        self.action = action
    }

    @ViewBuilder
    var menuRow: some View {
        Button {
            guard isEnabled else { return }
            action()
        } label: {
            Label(title, systemImage: systemImage)
        }
        .disabled(!isEnabled)
    }
}

/// Similar actions belong to the same group; a divider is drawn only between
/// adjacent groups.
struct KnotContextMenuGroup: Identifiable {
    let id = UUID()
    let items: [KnotContextMenuItem]

    init(_ items: [KnotContextMenuItem]) {
        self.items = items
    }
}

enum KnotContextMenuMetrics {
    static let shadowMargin: CGFloat = 18
    static let panelPadding: CGFloat = 7
    static let rowHeight: CGFloat = 32
    static let rowCornerRadius: CGFloat = 8
    static let panelCornerRadius: CGFloat = 12
    static let iconColumnWidth: CGFloat = 16
    static let iconSpacing: CGFloat = 10
    static let rowHorizontalPadding: CGFloat = 10
    static let minimumWidth: CGFloat = 208
    static let maximumWidth: CGFloat = 320
    static let fontSize: CGFloat = 12.5
    static let iconSize: CGFloat = 12.5
}

/// Installs a right-click/control-click handler over a SwiftUI view without
/// interfering with normal left-click gestures. The custom popup replaces the
/// system NSMenu so every context menu shares the same rounded, grouped look.
struct RightClickCatcher: NSViewRepresentable {
    let onTrigger: (NSPoint) -> Void

    func makeNSView(context: Context) -> RightClickCatcherView {
        let view = RightClickCatcherView()
        view.onTrigger = onTrigger
        return view
    }

    func updateNSView(_ nsView: RightClickCatcherView, context: Context) {
        nsView.onTrigger = onTrigger
    }
}

final class RightClickCatcherView: NSView {
    var onTrigger: ((NSPoint) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        switch event.type {
        case .rightMouseDown, .rightMouseUp:
            return self
        case .leftMouseDown where event.modifierFlags.contains(.control):
            return self
        default:
            return nil
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func rightMouseDown(with event: NSEvent) {
        trigger(event)
    }

    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.control) else {
            super.mouseDown(with: event)
            return
        }
        trigger(event)
    }

    private func trigger(_ event: NSEvent) {
        let screenPoint = window?.convertPoint(toScreen: event.locationInWindow)
            ?? NSEvent.mouseLocation
        onTrigger?(screenPoint)
    }
}

extension View {
    /// Replaces the native right-click menu with Knot's styled grouped popup.
    /// `groups` is an autoclosure so rows do not build menu items/UUIDs on
    /// every body evaluation; it materializes only on an actual right-click.
    func knotContextMenu(_ groups: @escaping @autoclosure () -> [KnotContextMenuGroup]) -> some View {
        overlay(
            RightClickCatcher { point in
                KnotContextMenuPresenter.shared.show(groups: groups(), at: point)
            }
        )
    }
}

@MainActor
final class KnotContextMenuPresenter {
    static let shared = KnotContextMenuPresenter()

    private final class MenuPanel: NSPanel {
        var onCancel: (() -> Void)?

        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        override func cancelOperation(_ sender: Any?) {
            onCancel?()
        }
    }

    private var panel: MenuPanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var previousKeyWindow: NSWindow?
    private var resignObserver: NSObjectProtocol?

    private init() {}

    func show(groups: [KnotContextMenuGroup], at screenPoint: NSPoint) {
        let visibleGroups = groups.filter { !$0.items.isEmpty }
        guard !visibleGroups.isEmpty else { return }
        close()

        previousKeyWindow = NSApp.keyWindow
        let cardWidth = Self.menuWidth(for: visibleGroups)
        let margin = KnotContextMenuMetrics.shadowMargin
        let visible = Self.visibleFrame(for: screenPoint)
        let maxPanelHeight = max(
            visible.height - 16,
            KnotContextMenuMetrics.rowHeight + KnotContextMenuMetrics.panelPadding * 2 + margin * 2
        )
        let probe = NSHostingView(
            rootView: KnotContextMenuView(
                groups: visibleGroups,
                width: cardWidth,
                maxContentHeight: nil,
                onSelect: { _ in }
            )
        )
        let fitting = probe.fittingSize
        let needsScroll = fitting.height > maxPanelHeight
        let root = KnotContextMenuView(
            groups: visibleGroups,
            width: cardWidth,
            maxContentHeight: needsScroll ? maxPanelHeight - margin * 2 : nil
        ) { [weak self] item in
            self?.activate(item)
        }
        let hosting = NSHostingView(rootView: root)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        let panelSize = NSSize(
            width: cardWidth + margin * 2,
            height: needsScroll
                ? maxPanelHeight
                : max(fitting.height, KnotContextMenuMetrics.rowHeight + margin * 2)
        )
        hosting.frame = NSRect(origin: .zero, size: panelSize)

        let panel = MenuPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        if let appearance = AppearanceMode.stored().appearance {
            panel.appearance = appearance
        }
        panel.contentView = hosting
        panel.onCancel = { [weak self] in self?.close() }
        panel.setFrame(Self.panelFrame(size: panelSize, near: screenPoint), display: true)
        panel.alphaValue = 0
        self.panel = panel

        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.11
            panel.animator().alphaValue = 1
        }
        installMonitors(for: panel)
    }

    func close() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
        if let previousKeyWindow, previousKeyWindow.isVisible {
            previousKeyWindow.makeKey()
        }
        previousKeyWindow = nil
    }

    private func activate(_ item: KnotContextMenuItem) {
        close()
        // Let the popup disappear before actions present sheets or alerts.
        DispatchQueue.main.async {
            item.action()
        }
    }

    private func installMonitors(for panel: MenuPanel) {
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self, weak panel] event in
            guard let self, let panel else { return event }
            if event.window === panel {
                if event.type == .keyDown, event.keyCode == 53 {
                    self.close()
                    return nil
                }
                return event
            }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.close()
                    return nil
                }
                return event
            }
            self.close()
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.close()
            }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.close()
            }
        }
    }

    private static func menuWidth(for groups: [KnotContextMenuGroup]) -> CGFloat {
        let font = NSFont.systemFont(ofSize: KnotContextMenuMetrics.fontSize)
        let maxTextWidth = groups
            .flatMap(\.items)
            .map { ($0.title as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        let chrome = KnotContextMenuMetrics.panelPadding * 2
            + KnotContextMenuMetrics.rowHorizontalPadding * 2
            + KnotContextMenuMetrics.iconColumnWidth
            + KnotContextMenuMetrics.iconSpacing
            + 8
        return min(
            KnotContextMenuMetrics.maximumWidth,
            max(KnotContextMenuMetrics.minimumWidth, ceil(maxTextWidth) + chrome)
        )
    }

    private static func visibleFrame(for point: NSPoint) -> NSRect {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private static func panelFrame(size: NSSize, near point: NSPoint) -> NSRect {
        let margin = KnotContextMenuMetrics.shadowMargin
        let cardWidth = size.width - margin * 2
        let cardHeight = size.height - margin * 2
        let visible = Self.visibleFrame(for: point)
        let padding: CGFloat = 8

        // Default: the card's top-left corner appears at the pointer.
        var cardX = point.x
        var cardTop = point.y
        if cardX + cardWidth > visible.maxX - padding {
            cardX = point.x - cardWidth
        }
        if cardX < visible.minX + padding {
            cardX = visible.minX + padding
        }
        if cardTop - cardHeight < visible.minY + padding {
            // Not enough room below the pointer: open upward instead.
            cardTop = point.y + cardHeight
        }
        if cardTop > visible.maxY - padding {
            cardTop = visible.maxY - padding
        }
        if cardTop - cardHeight < visible.minY + padding {
            cardTop = visible.minY + padding + cardHeight
        }

        return NSRect(
            x: cardX - margin,
            y: cardTop - cardHeight - margin,
            width: size.width,
            height: size.height
        )
    }
}

private struct KnotContextMenuView: View {
    let groups: [KnotContextMenuGroup]
    let width: CGFloat
    let maxContentHeight: CGFloat?
    let onSelect: (KnotContextMenuItem) -> Void

    var body: some View {
        Group {
            if let maxContentHeight {
                ScrollView(.vertical, showsIndicators: true) {
                    content
                }
                .frame(width: width, height: maxContentHeight, alignment: .top)
            } else {
                content.frame(width: width, alignment: .leading)
            }
        }
        .background(
            RoundedRectangle(
                cornerRadius: KnotContextMenuMetrics.panelCornerRadius,
                style: .continuous
            )
            .fill(KnotTheme.Colors.nimbleCardBackground)
        )
        .overlay(
            RoundedRectangle(
                cornerRadius: KnotContextMenuMetrics.panelCornerRadius,
                style: .continuous
            )
            .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.8)
        )
        .shadow(color: KnotTheme.Elevation.popupShadow, radius: KnotTheme.Elevation.menuRadius, x: 0, y: KnotTheme.Elevation.menuY)
        .padding(KnotContextMenuMetrics.shadowMargin)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 {
                    Rectangle()
                        .fill(KnotTheme.Colors.nimbleDivider)
                        .frame(height: 1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(group.items) { item in
                        KnotContextMenuItemView(item: item) {
                            onSelect(item)
                        }
                    }
                }
            }
        }
        .padding(KnotContextMenuMetrics.panelPadding)
    }
}

private struct KnotContextMenuItemView: View {
    let item: KnotContextMenuItem
    let onSelect: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button {
            guard item.isEnabled else { return }
            onSelect()
        } label: {
            HStack(spacing: KnotContextMenuMetrics.iconSpacing) {
                Image(systemName: item.systemImage)
                    .font(.system(size: KnotContextMenuMetrics.iconSize, weight: .medium))
                    .frame(
                        width: KnotContextMenuMetrics.iconColumnWidth,
                        height: KnotContextMenuMetrics.iconColumnWidth,
                        alignment: .center
                    )
                    .foregroundStyle(foregroundStyle)
                Text(verbatim: item.title)
                    .font(.system(size: KnotContextMenuMetrics.fontSize))
                    .foregroundStyle(foregroundStyle)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, KnotContextMenuMetrics.rowHorizontalPadding)
            .frame(height: KnotContextMenuMetrics.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(
                    cornerRadius: KnotContextMenuMetrics.rowCornerRadius,
                    style: .continuous
                )
                .fill(backgroundColor)
            )
            .contentShape(
                RoundedRectangle(
                    cornerRadius: KnotContextMenuMetrics.rowCornerRadius,
                    style: .continuous
                )
            )
        }
        .buttonStyle(.plain)
        .disabled(!item.isEnabled)
        .onHover { hovering in
            guard item.isEnabled else { return }
            isHovered = hovering
        }
        .knotHoverAnimation(isHovered)
    }

    private var foregroundStyle: Color {
        if item.role == .destructive {
            if !item.isEnabled {
                return KnotTheme.Colors.nimbleNegative.opacity(0.55)
            }
            return isHovered ? .white : KnotTheme.Colors.nimbleNegative
        }
        if !item.isEnabled {
            return KnotTheme.Colors.nimbleTextTertiary.opacity(0.65)
        }
        return isHovered ? .white : KnotTheme.Colors.nimbleTextPrimary
    }

    private var backgroundColor: Color {
        guard item.isEnabled, isHovered else { return .clear }
        if item.role == .destructive {
            return KnotTheme.Colors.actionDestructive
        }
        return KnotTheme.Colors.nimbleModified
    }
}
