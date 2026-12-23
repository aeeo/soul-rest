import Foundation
import CoreGraphics
import CoreAudio
import Darwin

/// macOS 平台监测：CGEventSource 输入年龄 + CGWindowList 全屏窗口 + CoreAudio 输出运行状态。
/// 不读键值、不保存轨迹、不读取窗口标题或网址，也不安装事件监听。
public struct Monitor: Sendable {
    public init() {}

    public func sample() -> Observation {
        let anyInput = Self.secondsSinceLast(Self.anyInputEventType)
        let mouse = Self.minimumSeconds(types: [
            .mouseMoved, .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp, .scrollWheel,
        ])
        let keyboard = Self.minimumSeconds(types: [
            .keyDown, .keyUp, .flagsChanged,
        ])
        let inputAge = Self.minimumAge([anyInput, mouse, keyboard])
        let video = Self.sampleVideo()
        return Observation(
            inputAgeMs: inputAge,
            mouseAgeMs: Self.milliseconds(mouse),
            keyboardAgeMs: Self.milliseconds(keyboard),
            video: video.kind,
            videoApp: video.app,
            videoBasis: video.basis
        )
    }

    public static func probe() -> Observation {
        Monitor().sample()
    }

    // MARK: - 输入

    /// kCGAnyInputEventType 在 C 里是 (CGEventType)(~0)，Swift 没有这个符号。
    private static let anyInputEventType = CGEventType(rawValue: ~UInt32(0)) ?? .null

    private static func secondsSinceLast(_ type: CGEventType) -> Double? {
        let seconds = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: type
        )
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    private static func minimumSeconds(types: [CGEventType]) -> Double? {
        types.compactMap { secondsSinceLast($0) }.min()
    }

    private static func secondsValue(_ value: Double?) -> Int64? {
        guard let value else { return nil }
        let milliseconds = value * 1000.0
        guard milliseconds.isFinite, milliseconds >= 0 else { return nil }
        if milliseconds >= Double(Int64.max) { return Int64.max }
        return Int64(milliseconds)
    }

    private static func milliseconds(_ value: Double?) -> Int64? {
        secondsValue(value)
    }

    private static func minimumAge(_ values: [Double?]) -> Int64? {
        values.compactMap { secondsValue($0) }.min()
    }

    // MARK: - 视频（推断）

    private struct VideoSignal {
        let kind: VideoKind
        let app: String?
        let basis: VideoBasis
    }

    private struct WindowSummary {
        let fullscreenApp: String?
        let frontmostApp: String?
    }

    private static func sampleVideo() -> VideoSignal {
        let windows = windowSummary()
        let audio = audioOutputIsRunning()
        let windowsAvailable = windows != nil
        let audioAvailable = audio != nil

        if !windowsAvailable && !audioAvailable {
            return VideoSignal(kind: .unavailable, app: nil, basis: .unavailable)
        }
        if windowsAvailable && audioAvailable {
            let audioPlaying = audio ?? false
            if windows?.fullscreenApp != nil && audioPlaying {
                return VideoSignal(
                    kind: .video,
                    app: windows?.fullscreenApp,
                    basis: .fullscreenAudio
                )
            }
            if windows?.fullscreenApp != nil || audioPlaying {
                return VideoSignal(
                    kind: .unknown,
                    app: windows?.fullscreenApp ?? windows?.frontmostApp,
                    basis: .fullscreenAudio
                )
            }
            return VideoSignal(kind: .none, app: nil, basis: .fullscreenAudio)
        }

        // 只有一个来源可用时不把“全屏 + 音频”推断当作视频，显示为未确认。
        if let fullscreen = windows?.fullscreenApp {
            return VideoSignal(kind: .unknown, app: fullscreen, basis: .unavailable)
        }
        if let audio, audio {
            return VideoSignal(kind: .unknown, app: windows?.frontmostApp, basis: .unavailable)
        }
        return VideoSignal(kind: .unavailable, app: nil, basis: .unavailable)
    }

    private static func windowSummary() -> WindowSummary? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID),
              let windows = raw as? [[String: Any]] else {
            return nil
        }
        let displays = displayBounds()
        let ownPid = getpid()
        let excludedOwners: Set<String> = [
            "Window Server", "Dock", "Control Center", "Notification Center",
            "Spotlight", "SystemUIServer", "loginwindow",
        ]
        var fullscreenApp: String?
        var frontmostApp: String?

        for window in windows {
            let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            let ownerPid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            guard ownerPid != ownPid else { continue }
            guard let owner = window[kCGWindowOwnerName as String] as? String,
                  !owner.isEmpty,
                  !excludedOwners.contains(owner) else {
                continue
            }
            if frontmostApp == nil {
                frontmostApp = owner
            }
            guard fullscreenApp == nil,
                  let bounds = windowBounds(window),
                  coversAnyDisplay(bounds, displays: displays) else {
                continue
            }
            fullscreenApp = owner
            if frontmostApp != nil {
                break
            }
        }
        return WindowSummary(fullscreenApp: fullscreenApp, frontmostApp: frontmostApp)
    }

    private static func windowBounds(_ window: [String: Any]) -> CGRect? {
        guard let dictionary = window[kCGWindowBounds as String] as? [String: Any] else {
            return nil
        }
        let x = (dictionary["X"] as? NSNumber)?.doubleValue ?? 0
        let y = (dictionary["Y"] as? NSNumber)?.doubleValue ?? 0
        let width = (dictionary["Width"] as? NSNumber)?.doubleValue ?? 0
        let height = (dictionary["Height"] as? NSNumber)?.doubleValue ?? 0
        guard width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        var actual: UInt32 = 0
        guard CGGetActiveDisplayList(count, &ids, &actual) == .success else {
            return []
        }
        return ids.prefix(Int(actual)).map { CGDisplayBounds($0) }
    }

    private static func coversAnyDisplay(_ window: CGRect, displays: [CGRect]) -> Bool {
        displays.contains { display in
            let overlap = window.intersection(display)
            return !overlap.isNull
                && overlap.width >= display.width - 2
                && overlap.height >= display.height - 2
        }
    }

    private static func audioOutputIsRunning() -> Bool? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var deviceSize = UInt32(MemoryLayout<AudioObjectID>.size)
        var deviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let deviceStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &deviceAddress,
            0,
            nil,
            &deviceSize,
            &deviceID
        )
        guard deviceStatus == noErr else { return nil }
        guard deviceID != AudioObjectID(kAudioObjectUnknown) else { return false }

        var running: UInt32 = 0
        var runningSize = UInt32(MemoryLayout<UInt32>.size)
        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let runningStatus = AudioObjectGetPropertyData(
            deviceID,
            &runningAddress,
            0,
            nil,
            &runningSize,
            &running
        )
        guard runningStatus == noErr else { return nil }
        return running != 0
    }
}
