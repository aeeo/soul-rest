import AppKit
import Darwin
import Foundation
import SoulRestCore
import SwiftUI

private enum InstanceLockFailure: Error {
    case alreadyRunning
    case message(String)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let selftest: Bool
    private let arguments: [String]
    private var model: SoulRestModel?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var dueController: NoticePanelController?
    private var compactController: NoticePanelController?
    private var breakController: BreakOverlayController?
    private var instanceLockFD: Int32 = -1
    private var lastVisibility: WindowVisibility?
    private var applyingVisibility = false

    init(arguments: [String]) {
        self.arguments = arguments
        self.selftest = arguments.contains("--selftest")
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store: StateStore
        do {
            store = try StateStore()
        } catch {
            fail("灵魂小憩启动失败", error.localizedDescription)
        }

        switch acquireInstanceLock(directory: store.directory) {
        case .success(let fd):
            instanceLockFD = fd
        case .failure(.alreadyRunning):
            fail("灵魂小憩", "灵魂小憩已经在运行，请到菜单栏查看。")
        case .failure(.message(let message)):
            fail("灵魂小憩启动失败", message)
        }

        let resolvedModel: SoulRestModel
        do {
            resolvedModel = try SoulRestModel(store: store)
        } catch {
            fail("灵魂小憩启动失败", error.localizedDescription)
        }
        model = resolvedModel

        dueController = NoticePanelController(width: 356, height: 168) {
            DueNoticeView(model: resolvedModel)
        }
        compactController = NoticePanelController(width: 356, height: 168) {
            CompactRestNoticeView(model: resolvedModel)
        }
        breakController = BreakOverlayController(model: resolvedModel)

        createStatusItem()
        resolvedModel.onReport = { [weak self] report in
            self?.updateStatusItem(report)
        }
        resolvedModel.onVisibility = { [weak self] visibility in
            self?.applyVisibility(visibility)
        }
        resolvedModel.start()

        if selftest {
            runSelfTest()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.stop()
        if instanceLockFD >= 0 {
            close(instanceLockFD)
            instanceLockFD = -1
        }
        popover?.delegate = nil
    }

    // MARK: - 单实例

    private func acquireInstanceLock(directory: URL) -> Result<Int32, InstanceLockFailure> {
        let path = directory.appendingPathComponent("gui.lock").path
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            return .failure(.message("无法打开 \(path)：\(String(cString: strerror(errno)))"))
        }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            return .success(fd)
        }
        let code = errno
        close(fd)
        if code == EWOULDBLOCK {
            return .failure(.alreadyRunning)
        }
        return .failure(.message("无法锁定 \(path)：\(String(cString: strerror(code)))"))
    }

    // MARK: - 状态栏

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            var image = NSImage(systemSymbolName: "leaf.fill", accessibilityDescription: "灵魂小憩")
            image = image?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            )
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            button.title = " …"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "灵魂小憩"
        }
        statusItem = item
    }

    private func updateStatusItem(_ report: StatusReport?) {
        guard let button = statusItem?.button else { return }
        guard let report else {
            button.title = " …"
            button.toolTip = "灵魂小憩"
            return
        }
        button.title = " " + MenuPresentation.title(for: report)
        button.toolTip = MenuPresentation.tooltip(for: report)
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.type == .rightMouseDown {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func showContextMenu() {
        guard let button = statusItem?.button else { return }
        let menu = NSMenu()
        let openItem = NSMenuItem(
            title: "打开面板",
            action: #selector(openFromMenu),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(
            title: "退出灵魂小憩",
            action: #selector(quitFromMenu),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button
        )
    }

    @objc private func openFromMenu() {
        togglePopover()
    }

    @objc private func quitFromMenu() {
        quit()
    }

    private func quit() {
        model?.stop()
        NSApp.terminate(nil)
    }

    // MARK: - 弹出面板

    private func togglePopover() {
        guard let model else { return }
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        // 休息中由浮层或小卡片接管，不再打开面板。
        if model.report?.phase == .rest {
            return
        }
        if popover == nil {
            let newPopover = NSPopover()
            newPopover.behavior = .transient
            newPopover.animates = false
            newPopover.delegate = self
            popover = newPopover
        }
        guard let popover, let button = statusItem?.button else { return }
        showMainContent()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        model.setPopoverVisible(true)
    }

    private func showMainContent() {
        guard let model, let popover else { return }
        let rootView = PanelMainView(model: model) { [weak self] in
            self?.showSettingsContent()
        }
        popover.contentViewController = NSHostingController(rootView: rootView)
        popover.contentSize = NSSize(width: 356, height: 460)
    }

    private func showSettingsContent() {
        guard let model, let popover else { return }
        let rootView = PanelSettingsView(model: model) { [weak self] in
            self?.showMainContent()
        }
        popover.contentViewController = NSHostingController(rootView: rootView)
        popover.contentSize = NSSize(width: 356, height: 690)
    }

    func popoverDidClose(_ notification: Notification) {
        model?.setPopoverVisible(false)
    }

    // MARK: - 提醒卡片 / 休息浮层

    private func applyVisibility(_ visibility: WindowVisibility) {
        guard !applyingVisibility else { return }
        if lastVisibility == visibility {
            return
        }
        applyingVisibility = true
        lastVisibility = visibility
        defer { applyingVisibility = false }

        if visibility.breakOverlay || visibility.compactRest {
            if popover?.isShown == true {
                popover?.performClose(nil)
            }
        }
        if visibility.due {
            dueController?.show()
        } else {
            dueController?.hide()
        }
        if visibility.compactRest {
            compactController?.show()
        } else {
            compactController?.hide()
        }
        if visibility.breakOverlay {
            breakController?.show()
        } else {
            breakController?.hide()
        }
    }

    // MARK: - 自检

    private func runSelfTest() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self else { return }
            self.togglePopover()
            try? await Task.sleep(nanoseconds: 400_000_000)
            let shown = self.popover?.isShown ?? false
            let report = self.model?.report
            let payload: [String: Any] = [
                "statusItem": self.statusItem != nil,
                "popover": shown,
                "phase": report?.phase.rawValue ?? "",
                "displayState": report?.displayState.rawValue ?? "",
                "heartbeatFresh": report?.running ?? false,
                "appVersion": AppVersion.value,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            self.model?.stop()
            exit(shown ? 0 : 1)
        }
    }

    private func fail(_ title: String, _ message: String) -> Never {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        _ = alert.runModal()
        exit(1)
    }
}
