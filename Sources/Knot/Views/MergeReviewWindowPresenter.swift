import AppKit
import Combine
import SwiftUI

/// 将合并代码评审呈现在独立的可移动、可缩放窗口中，不再使用附着在主窗口上的 sheet。
/// 评审窗口与主工作区窗口完全分离，可自由拖动并从任意边缘缩放，无需临时调整主窗口尺寸。
struct MergeReviewWindowPresenter: NSViewRepresentable {
    let model: RepoViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSView {
        let view = HostView()
        context.coordinator.attach(hostView: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(model: model, hostView: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        private weak var model: RepoViewModel?
        private weak var hostView: NSView?
        private var cancellable: AnyCancellable?
        private var window: NSWindow?
        private var presentedRequestID: UUID?
        private var previewWindowActive = false

        init(model: RepoViewModel) {
            self.model = model
            super.init()
            subscribe(to: model)
        }

        private func subscribe(to model: RepoViewModel) {
            cancellable?.cancel()
            cancellable = model.$mergeReviewRequest.sink { [weak self] request in
                self?.sync(request: request)
            }
        }

        func attach(hostView: NSView) {
            self.hostView = hostView
        }

        func update(model: RepoViewModel, hostView: NSView) {
            self.hostView = hostView
            if self.model !== model {
                self.model = model
                subscribe(to: model)
            }
            sync(request: model.mergeReviewRequest)
        }

        func tearDown() {
            cancellable?.cancel()
            cancellable = nil
            closeWindow()
            model = nil
            hostView = nil
        }

        private func sync(request: RepoViewModel.MergeReviewRequest?) {
            guard let request else {
                closeWindow()
                return
            }
            if let window, presentedRequestID == request.id {
                if !window.isVisible {
                    window.makeKeyAndOrderFront(nil)
                }
                return
            }
            guard let model else { return }
            closeWindow()
            showWindow(model: model, request: request)
        }

        private func showWindow(
            model: RepoViewModel,
            request: RepoViewModel.MergeReviewRequest
        ) {
            let hosting = NSHostingView(
                rootView: MergeReviewSheet(
                    model: model,
                    request: request,
                    onPreviewStateChange: { [weak self] isPreview in
                        self?.schedulePreviewStateChange(isPreview)
                    }
                )
            )
            // 使用 frame-based 的 NSHostingView 直接作为内容视图，不通过
            // NSHostingController 加入 AppKit 约束布局链，避免嵌套 SwiftUI
            // 宿主视图在布局阶段反复触发窗口约束更新。
            hosting.sizingOptions = []
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            hosting.frame = NSRect(origin: .zero, size: MergeReviewWindowSizes.confirm)
            // 始终在创建时带上 .resizable，不在确认/预览切换时修改 styleMask：
            // 运行中切换 styleMask 会让 SwiftUI 宿主视图在布局阶段重算安全区域，
            // 触发窗口约束更新循环（Update Constraints in Window 异常）。
            let window = NSWindow(
                contentRect: NSRect(
                    x: 0,
                    y: 0,
                    width: MergeReviewWindowSizes.confirm.width,
                    height: MergeReviewWindowSizes.confirm.height
                ),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = L10n.t("合并代码评审")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            for button in [
                NSWindow.ButtonType.closeButton,
                .miniaturizeButton,
                .zoomButton,
            ] {
                window.standardWindowButton(button)?.isHidden = true
            }
            window.contentView = hosting
            previewWindowActive = false
            window.setFrame(
                NSRect(origin: .zero, size: MergeReviewWindowSizes.confirm),
                display: false
            )
            self.window = window
            presentedRequestID = request.id
            position(window: window, size: MergeReviewWindowSizes.confirm)
            window.makeKeyAndOrderFront(nil)
        }

        private func position(window: NSWindow, size: NSSize) {
            guard let host = hostView?.window, host !== window else {
                window.center()
                return
            }
            let screen = host.screen ?? window.screen ?? NSScreen.main
            let visible = screen?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var origin = NSPoint(
                x: host.frame.midX - size.width / 2,
                y: host.frame.midY - size.height / 2
            )
            origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - size.width))
            origin.y = min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - size.height))
            window.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        /// 由 MergeReviewSheet 在紧凑确认步骤与大尺寸预览步骤之间切换时调用。
        /// 窗口布局变更延后到下一轮 runloop，避免在 SwiftUI 自身布局过程中修改窗口。
        private func schedulePreviewStateChange(_ isPreview: Bool) {
            DispatchQueue.main.async { [weak self] in
                self?.applyPreviewState(isPreview)
            }
        }

        private func applyPreviewState(_ isPreview: Bool) {
            guard let window, previewWindowActive != isPreview else { return }
            previewWindowActive = isPreview
            let oldFrame = window.frame
            let targetSize = isPreview
                ? MergeReviewWindowSizes.preview
                : MergeReviewWindowSizes.confirm
            var frame = NSRect(
                x: oldFrame.midX - targetSize.width / 2,
                y: oldFrame.midY - targetSize.height / 2,
                width: targetSize.width,
                height: targetSize.height
            )
            let screen = window.screen ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                frame.origin.x = min(
                    max(frame.origin.x, visible.minX),
                    max(visible.minX, visible.maxX - targetSize.width)
                )
                frame.origin.y = min(
                    max(frame.origin.y, visible.minY),
                    max(visible.minY, visible.maxY - targetSize.height)
                )
            }
            window.setFrame(frame, display: true)
        }

        func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
            guard sender === window else { return frameSize }
            // 确认步骤保持紧凑固定尺寸；只有预览步骤允许从任意边缘缩放。
            guard previewWindowActive else { return sender.frame.size }
            return NSSize(
                width: max(frameSize.width, MergeReviewWindowSizes.previewMinimum.width),
                height: max(frameSize.height, MergeReviewWindowSizes.previewMinimum.height)
            )
        }

        private func closeWindow() {
            guard let window else { return }
            window.delegate = nil
            window.close()
            self.window = nil
            presentedRequestID = nil
            previewWindowActive = false
        }

        func windowWillClose(_ notification: Notification) {
            guard let closed = notification.object as? NSWindow, closed === window else { return }
            window = nil
            presentedRequestID = nil
            previewWindowActive = false
            model?.dismissMergeReview()
        }
    }
}

private extension MergeReviewWindowPresenter {
    final class HostView: NSView {}
}

private enum MergeReviewWindowSizes {
    static let confirm = NSSize(width: 700, height: 486)
    static let preview = NSSize(width: 1160, height: 780)
    static let previewMinimum = NSSize(width: 1160, height: 560)
}
