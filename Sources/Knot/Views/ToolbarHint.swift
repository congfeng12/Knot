import AppKit
import DesignSystem
import SwiftUI

/// A hover hint for a toolbar control: the button's name plus one short
/// sentence about what it does. It is shown in a tiny borderless panel that
/// floats above the window, because the native toolbar clips any view drawn
/// outside its 52 pt strip.
struct ToolbarHint: Equatable {
    let id: String
    let title: String
    let detail: String
    /// Screen rectangle of the hovered control, top-left origin (points).
    let anchor: CGRect

    /// Anchor for the control under the pointer. The hint appears just below
    /// the cursor, which is both accurate and independent of the toolbar's
    /// internal coordinate space.
    @MainActor
    static func cursorAnchor() -> CGRect {
        let screenHeight = NSScreen.screens.first?.frame.maxY
            ?? NSScreen.main?.frame.maxY
            ?? 0
        let mouse = NSEvent.mouseLocation
        return CGRect(
            x: mouse.x - 17,
            y: screenHeight - mouse.y,
            width: 34,
            height: 1
        )
    }
}

/// Hover delay before a toolbar hint appears. Stored in milliseconds so the
/// Settings pane can expose the raw number.
enum ToolbarHintTiming {
    static let defaultDelayMilliseconds = 2000
    static let maximumDelayMilliseconds = 10_000

    static var delayMilliseconds: Int {
        let stored = UserDefaults.standard.object(forKey: "settings.toolbarHintDelayMS") as? Int
        let value = stored ?? defaultDelayMilliseconds
        return min(max(value, 0), maximumDelayMilliseconds)
    }

    static var delayNanoseconds: UInt64 {
        UInt64(delayMilliseconds) * 1_000_000
    }
}

/// Floating card shown under the hovered toolbar control. It is hosted in a
/// non-activating panel, so it never steals focus from the window.
struct ToolbarHintCard: View {
    let hint: ToolbarHint

    private let cardWidth: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(hint.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            Text(hint.detail)
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .padding(12)
        .accessibilityHidden(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Borderless floating panel that hosts `ToolbarHintCard`. Using a real
/// window keeps the card above the toolbar strip and free of clipping, and it
/// mirrors how AppKit draws its own tooltips.
@MainActor
final class ToolbarHintPanel {
    static let shared = ToolbarHintPanel()

    private var panel: NSPanel?
    private var hosting: NSHostingView<ToolbarHintCard>?

    func update(_ hint: ToolbarHint?) {
        guard let hint else {
            panel?.orderOut(nil)
            return
        }
        let panel = ensurePanel()
        let card = ToolbarHintCard(hint: hint)
        if let hosting {
            hosting.rootView = card
        } else {
            let hosting = NSHostingView(rootView: card)
            self.hosting = hosting
            panel.contentView = hosting
        }
        let fitted = panel.contentView?.fittingSize ?? CGSize(width: 264, height: 60)
        let width = max(fitted.width, 264)
        let height = max(fitted.height, 40)
        let screenHeight = NSScreen.screens.first?.frame.maxY
            ?? NSScreen.main?.frame.maxY
            ?? 0
        let screen = NSScreen.screens.first {
            $0.frame.contains(CGPoint(x: hint.anchor.midX, y: hint.anchor.midY))
        } ?? NSScreen.main
        var x = hint.anchor.midX - width / 2
        if let visible = screen?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - width - 8)
        }
        let topY = hint.anchor.maxY + 4
        let frame = NSRect(
            x: x,
            y: screenHeight - topY - height,
            width: width,
            height: height
        )
        panel.setFrame(frame, display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isMovable = false
        panel.level = .floating
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        // A tooltip only makes sense while Knot is the active app.
        panel.hidesOnDeactivate = true
        self.panel = panel
        return panel
    }
}

/// Reports the hosted control's rectangle in screen coordinates (top-left
/// origin), so a hint can be centred on the control rather than on the pointer.
/// AppKit already stores toolbar layout in window space, so one conversion is
/// all that is needed.
struct ToolbarAnchorReader: NSViewRepresentable {
    var onChange: (CGRect) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.onChange = onChange
        nsView.refresh()
    }

    final class AnchorView: NSView {
        var onChange: ((CGRect) -> Void)?
        private var lastReported: CGRect?

        override func layout() {
            super.layout()
            refresh()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refresh()
        }

        func refresh() {
            guard let window, window.isVisible else { return }
            let inWindow = convert(bounds, to: nil)
            let screen = window.convertToScreen(inWindow)
            let primaryHeight = NSScreen.screens.first?.frame.maxY ?? screen.maxY
            let rect = CGRect(
                x: screen.minX,
                y: primaryHeight - screen.maxY,
                width: screen.width,
                height: screen.height
            )
            guard rect != lastReported, rect.width > 0 else { return }
            lastReported = rect
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(rect)
            }
        }
    }
}
