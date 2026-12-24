import AppKit
import Combine
import DesignSystem
import SwiftUI

/// 将更新提示呈现在独立窗口中，不占用主窗口，也不阻塞主窗口其他操作。
struct UpdatePromptWindowPresenter: NSViewRepresentable {
    let appModel: AppModel
    let locale: Locale
    let colorScheme: ColorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(
            appModel: appModel,
            locale: locale,
            colorScheme: colorScheme
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = HostView()
        context.coordinator.attach(hostView: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(hostView: nsView)
        context.coordinator.update(
            appModel: appModel,
            locale: locale,
            colorScheme: colorScheme
        )
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        private weak var hostView: NSView?
        private var appModel: AppModel?
        private var locale: Locale
        private var colorScheme: ColorScheme
        private var cancellable: AnyCancellable?
        private var window: NSWindow?
        private var hosting: NSHostingView<AnyView>?
        private var presentedUpdate: AppUpdateInfo?

        init(appModel: AppModel, locale: Locale, colorScheme: ColorScheme) {
            self.appModel = appModel
            self.locale = locale
            self.colorScheme = colorScheme
            super.init()
            subscribe(to: appModel)
        }

        private func subscribe(to appModel: AppModel) {
            cancellable?.cancel()
            cancellable = appModel.$updatePrompt.sink { [weak self] update in
                self?.sync(update: update)
            }
        }

        func attach(hostView: NSView) {
            self.hostView = hostView
        }

        func update(appModel: AppModel, locale: Locale, colorScheme: ColorScheme) {
            let needsRefresh = self.locale != locale || self.colorScheme != colorScheme
            self.locale = locale
            self.colorScheme = colorScheme
            if self.appModel !== appModel {
                self.appModel = appModel
                subscribe(to: appModel)
            }
            if needsRefresh, let update = appModel.updatePrompt {
                hosting?.rootView = makeRootView(update: update)
            }
            sync(update: appModel.updatePrompt)
        }

        func tearDown() {
            cancellable?.cancel()
            cancellable = nil
            closeWindow()
            appModel = nil
            hostView = nil
        }

        private func sync(update: AppUpdateInfo?) {
            guard let update else {
                closeWindow()
                return
            }
            if let window, presentedUpdate == update {
                if !window.isVisible {
                    window.makeKeyAndOrderFront(nil)
                }
                return
            }
            guard let appModel else { return }
            if let window, let hosting {
                hosting.rootView = makeRootView(update: update)
                window.title = L10n.tFormat("更新到 %@", update.version)
                presentedUpdate = update
                window.makeKeyAndOrderFront(nil)
                return
            }
            showWindow(appModel: appModel, update: update)
        }

        private func makeRootView(update: AppUpdateInfo) -> AnyView {
            guard let appModel else { return AnyView(EmptyView()) }
            return AnyView(
                UpdatePromptSheet(update: update)
                    .environmentObject(appModel)
                    .environment(\.locale, locale)
                    .preferredColorScheme(colorScheme)
                    .environment(\.colorScheme, colorScheme)
            )
        }

        private func showWindow(appModel: AppModel, update: AppUpdateInfo) {
            let size = UpdatePromptWindowSizes.content
            let hosting = NSHostingView(rootView: makeRootView(update: update))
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
            window.title = L10n.tFormat("更新到 %@", update.version)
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
            self.hosting = hosting
            presentedUpdate = update
            position(window: window, size: size)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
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

        private func closeWindow() {
            guard let window else { return }
            window.delegate = nil
            window.close()
            self.window = nil
            hosting = nil
            presentedUpdate = nil
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard sender === window else { return true }
            return !(appModel?.isUpdating ?? false)
        }

        func windowWillClose(_ notification: Notification) {
            guard let closed = notification.object as? NSWindow, closed === window else { return }
            window = nil
            hosting = nil
            presentedUpdate = nil
            appModel?.dismissUpdatePrompt()
        }
    }
}

private extension UpdatePromptWindowPresenter {
    final class HostView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

enum UpdatePromptWindowSizes {
    static let content = NSSize(width: 460, height: 520)
}
