import AppKit
import Combine
import DesignSystem
import SwiftUI

/// Hosts `BranchDetailSheet` in an AppKit sheet window.
///
/// SwiftUI's own `.sheet` sizes the window from the content's ideal height, so
/// when the Git query finishes the window jumps from the loading height to the
/// full height in one step and the sheet looks like it closes and re-opens.
/// Here the content is always laid out at its final height while the window
/// starts compact and grows with an explicit animation.
struct BranchDetailPresenter: NSViewRepresentable {
    @ObservedObject var model: RepoViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = HostView(frame: .zero)
        view.onWindowChange = { [weak coordinator = context.coordinator] in
            coordinator?.sync()
        }
        context.coordinator.attach(to: view, model: model)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(to: nsView, model: model)
        context.coordinator.sync()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    /// SwiftUI views are not flipped, but the window frame is in screen
    /// coordinates; keeping the top edge fixed lets the sheet grow downwards
    /// from the parent's titlebar like a native sheet.
    final class HostView: NSView {
        var onWindowChange: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        private weak var hostView: HostView?
        private weak var model: RepoViewModel?
        private var sheet: NSWindow?
        private var isAnimating = false
        private var targetHeight: CGFloat?
        private var presentedAt: Date?
        private var expansionScheduled = false
        /// `updateNSView` is not guaranteed for a representable that only holds
        /// the same object reference, so the coordinator observes the model
        /// directly.
        private var modelObservation: AnyCancellable?

        func attach(to view: NSView, model: RepoViewModel) {
            hostView = view as? HostView
            guard self.model !== model else { return }
            self.model = model
            modelObservation = model.objectWillChange.sink { [weak self] _ in
                // `objectWillChange` fires before the property is updated.
                DispatchQueue.main.async {
                    self?.sync()
                }
            }
        }

        func sync() {
            guard let model else { return }
            guard let state = model.branchDetailState else {
                dismiss()
                return
            }

            guard sheet != nil else {
                present()
                return
            }

            if state.isLoading {
                resize(to: BranchDetailSheet.compactHeight)
            } else if state.error != nil {
                resize(to: BranchDetailSheet.errorHeight)
            } else if state.details != nil {
                resize(to: BranchDetailSheet.contentHeight)
            }
        }

        private func present() {
            guard sheet == nil,
                  let model,
                  model.branchDetailState != nil,
                  let parent = hostView?.window else { return }

            let width = BranchDetailSheet.contentWidth
            let height = BranchDetailSheet.compactHeight

            let content = BranchDetailSheet(
                model: model,
                onClose: { [weak model] in model?.dismissBranchDetail() },
                onPreferredHeightChange: { [weak self] height in
                    self?.resize(to: height)
                }
            )
            let hosting = NSHostingView(rootView: content)
            hosting.translatesAutoresizingMaskIntoConstraints = false

            let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            container.wantsLayer = true
            container.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: container.topAnchor),
                hosting.heightAnchor.constraint(equalToConstant: BranchDetailSheet.contentHeight)
            ])

            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = L10n.t("分支详情")
            window.titleVisibility = .hidden
            window.delegate = self
            window.titlebarAppearsTransparent = true
            window.isMovable = false
            window.backgroundColor = NSColor(KnotTheme.Colors.nimbleBackground)
            window.contentView = container
            window.isReleasedWhenClosed = false
            window.standardWindowButton(.closeButton)?.isHidden = true
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true

            sheet = window
            presentedAt = Date()

            parent.beginSheet(window)

            #if DEBUG
            if DebugFlags.string("KNOT_CAPTURE_SHEET") == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    self?.capture(to: "/tmp/knot-sheet-loading.png")
                }
            }
            #endif

            // The state may already be loaded for small repositories; let the
            // sheet finish sliding in before growing it.
            if model.branchDetailState?.isLoading == false {
                scheduleExpansionIfNeeded()
            }
        }

        private func resize(to height: CGFloat) {
            targetHeight = height
            scheduleExpansionIfNeeded()
        }

        private func scheduleExpansionIfNeeded() {
            guard !expansionScheduled, let targetHeight else { return }
            guard let sheet, abs(sheet.frame.height - targetHeight) > 0.5 else { return }
            expansionScheduled = true

            var delay: TimeInterval = 0
            if let presentedAt {
                delay = max(0, 0.32 - Date().timeIntervalSince(presentedAt))
            }
            if delay > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.expansionScheduled = false
                    self?.applyResize()
                }
            } else {
                expansionScheduled = false
                applyResize()
            }
        }

        private func applyResize() {
            guard let sheet, let targetHeight, !isAnimating else { return }
            let current = sheet.frame
            guard abs(current.height - targetHeight) > 0.5 else { return }

            var frame = current
            let top = frame.maxY
            frame.size.height = targetHeight
            frame.origin.y = top - targetHeight

            isAnimating = true
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.30
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sheet.animator().setFrame(frame, display: true)
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    self?.isAnimating = false
                    self?.applyResizeIfStillNeeded()
                    #if DEBUG
                    if DebugFlags.string("KNOT_CAPTURE_SHEET") == "1" {
                        self?.capture(to: "/tmp/knot-sheet-loaded.png")
                    }
                    #endif
                }
            })
        }

        private func applyResizeIfStillNeeded() {
            guard let sheet, let targetHeight,
                  abs(sheet.frame.height - targetHeight) > 0.5 else { return }
            // A later state change arrived during the animation (for example a
            // retry going back to the compact height).
            applyResize()
        }

        func dismiss() {
            expansionScheduled = false
            targetHeight = nil
            presentedAt = nil
            isAnimating = false

            guard let window = sheet else { return }
            sheet = nil
            if let parent = window.sheetParent {
                parent.endSheet(window)
            } else {
                window.orderOut(nil)
            }
        }

        func tearDown() {
            modelObservation?.cancel()
            modelObservation = nil
            model?.dismissBranchDetail()
            dismiss()
        }

        func windowWillClose(_ notification: Notification) {
            guard sheet != nil else { return }
            sheet = nil
            expansionScheduled = false
            targetHeight = nil
            presentedAt = nil
            model?.dismissBranchDetail()
        }

        #if DEBUG
        private func capture(to path: String) {
            guard let sheet, let view = sheet.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                print("[sheet-capture] unavailable")
                return
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
                print("[sheet-capture] wrote \(path) frame=\(sheet.frame) view=\(view.bounds)")
            }
        }
        #endif
    }
}