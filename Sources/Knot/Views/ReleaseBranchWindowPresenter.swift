import AppKit
import Combine
import SwiftUI

/// 将「合并到发布分支 / 一键创建发布」呈现在独立的可移动窗口中，
/// 与主应用窗口位置解绑；窗口固定宽度并限制最大高度，内容超出后滚动查看。
struct ReleaseBranchWindowPresenter: NSViewRepresentable {
    let model: RepoViewModel
    let center: TestEnvironmentReleaseCenter

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, center: center)
    }

    func makeNSView(context: Context) -> NSView {
        let view = HostView()
        context.coordinator.attach(hostView: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(model: model, center: center, hostView: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        private weak var model: RepoViewModel?
        private var center: TestEnvironmentReleaseCenter
        private weak var hostView: NSView?
        private var cancellable: AnyCancellable?
        private var window: NSWindow?
        private var presentedRequestID: UUID?

        init(model: RepoViewModel, center: TestEnvironmentReleaseCenter) {
            self.model = model
            self.center = center
            super.init()
            self.subscribe(to: model)
        }

        private func subscribe(to model: RepoViewModel) {
            cancellable?.cancel()
            cancellable = model.$releaseBranchRequest.sink { [weak self] request in
                self?.sync(request: request)
            }
        }

        func attach(hostView: NSView) {
            self.hostView = hostView
        }

        func update(
            model: RepoViewModel,
            center: TestEnvironmentReleaseCenter,
            hostView: NSView
        ) {
            self.hostView = hostView
            self.center = center
            if self.model !== model {
                self.model = model
                self.subscribe(to: model)
            }
            sync(request: model.releaseBranchRequest)
        }

        func tearDown() {
            cancellable?.cancel()
            cancellable = nil
            closeWindow()
            model = nil
            hostView = nil
        }

        private func sync(request: RepoViewModel.ReleaseBranchRequest?) {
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
            request: RepoViewModel.ReleaseBranchRequest
        ) {
            let size = ReleaseBranchWindowSizes.content
            let hosting = NSHostingView(
                rootView: ReleaseBranchSheet(
                    model: model,
                    request: request,
                    center: center
                )
            )
            hosting.sizingOptions = []
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            hosting.frame = NSRect(origin: .zero, size: size)

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = L10n.t(
                request.mode == .createRelease ? "一键创建发布" : "合并到发布分支"
            )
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
            window.setFrame(NSRect(origin: .zero, size: size), display: false)
            self.window = window
            presentedRequestID = request.id
            position(window: window, size: size)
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
            origin.x = min(
                max(origin.x, visible.minX),
                max(visible.minX, visible.maxX - size.width)
            )
            origin.y = min(
                max(origin.y, visible.minY),
                max(visible.minY, visible.maxY - size.height)
            )
            window.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        private func closeWindow() {
            guard let window else { return }
            window.delegate = nil
            window.close()
            self.window = nil
            presentedRequestID = nil
        }

        func windowWillClose(_ notification: Notification) {
            guard let closed = notification.object as? NSWindow, closed === window else {
                return
            }
            window = nil
            presentedRequestID = nil
            model?.dismissReleaseBranchRequest()
        }
    }
}

private extension ReleaseBranchWindowPresenter {
    final class HostView: NSView {}
}

enum ReleaseBranchWindowSizes {
    /// 固定宽度；内容超出最大高度时由弹窗内滚动区域承载。
    static let content = NSSize(width: 620, height: 720)
}
