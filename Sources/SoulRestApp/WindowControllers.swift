import AppKit
import SwiftUI

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

final class NoticePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 应用自有的角落提醒卡片（到点提醒 / 关闭浮层时的紧凑休息卡），不是系统通知。
@MainActor
final class NoticePanelController {
    private let panel: NoticePanel
    private let width: CGFloat
    private let height: CGFloat

    init<Content: View>(
        width: CGFloat,
        height: CGFloat,
        @ViewBuilder rootView: () -> Content
    ) {
        self.width = width
        self.height = height
        let size = NSSize(width: width, height: height)
        let panel = NoticePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.title = ""
        panel.animationBehavior = .utilityWindow
        let hosting = FirstMouseHostingView(rootView: rootView())
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setContentSize(size)
        self.panel = panel
    }

    func show() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        let origin = NSPoint(
            x: frame.maxX - width - 14,
            y: frame.maxY - height - 14
        )
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 全屏休息浮层；每块屏幕一个 borderless 窗口，全部显示同一份休息状态。
@MainActor
final class BreakOverlayController {
    private let model: SoulRestModel
    private var windows: [OverlayWindow] = []

    init(model: SoulRestModel) {
        self.model = model
    }

    func show() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        if windows.count != screens.count {
            windows.forEach { $0.orderOut(nil) }
            windows = screens.map { makeWindow(for: $0) }
        }
        for (window, screen) in zip(windows, screens) {
            if window.frame != screen.frame {
                window.setFrame(screen.frame, display: true)
            }
        }
        for window in windows {
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        for window in windows {
            window.orderOut(nil)
        }
    }

    private func makeWindow(for screen: NSScreen) -> OverlayWindow {
        let window = OverlayWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.isMovable = false
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.title = "正在休息 · 灵魂小憩"
        let hosting = FirstMouseHostingView(rootView: BreakOverlayView(model: model))
        hosting.frame = NSRect(origin: .zero, size: screen.frame.size)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.setFrame(screen.frame, display: true)
        return window
    }
}
