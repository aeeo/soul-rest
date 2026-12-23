import AppKit
import Foundation
import SoulRestCore

// 菜单栏 App：Info.plist LSUIElement + .accessory，不出现 Dock 图标。
// 顶层代码在主线程执行，用 assumeIsolated 把 @MainActor 的 AppKit 调用收进来。
let arguments = Array(CommandLine.arguments.dropFirst())

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate(arguments: arguments)
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    // NSApplication.delegate 是弱引用；必须让 delegate 活过整个 run loop。
    withExtendedLifetime(delegate) {
        application.run()
    }
}
