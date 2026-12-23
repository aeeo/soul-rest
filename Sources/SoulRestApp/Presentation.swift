import AppKit
import Foundation
import SoulRestCore
import SwiftUI

private func dynamicColor(light: NSColor, dark: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    })
}

enum SoulPalette {
    static let accent = dynamicColor(
        light: NSColor(srgbRed: 0.3725, green: 0.4902, blue: 0.3451, alpha: 1),
        dark: NSColor(srgbRed: 0.5765, green: 0.7059, blue: 0.5255, alpha: 1)
    )
    static let accentStrong = dynamicColor(
        light: NSColor(srgbRed: 0.2941, green: 0.4039, blue: 0.2706, alpha: 1),
        dark: NSColor(srgbRed: 0.6824, green: 0.8039, blue: 0.6275, alpha: 1)
    )
    static let accentContrast = dynamicColor(
        light: .white,
        dark: NSColor(srgbRed: 0.0784, green: 0.1255, blue: 0.0745, alpha: 1)
    )
    static let video = dynamicColor(
        light: NSColor(srgbRed: 0.2353, green: 0.4510, blue: 0.4510, alpha: 1),
        dark: NSColor(srgbRed: 0.5137, green: 0.7216, blue: 0.7098, alpha: 1)
    )
    static let attention = dynamicColor(
        light: NSColor(srgbRed: 0.6588, green: 0.4000, blue: 0.1961, alpha: 1),
        dark: NSColor(srgbRed: 0.8431, green: 0.6314, blue: 0.4314, alpha: 1)
    )
    static let line = Color.primary.opacity(0.09)
    static let card = Color.primary.opacity(0.045)
    static let input = Color.primary.opacity(0.055)
    static let accentSoft = accent.opacity(0.14)
    static let videoSoft = video.opacity(0.14)
    static let attentionSoft = attention.opacity(0.14)
}

enum StatusTone {
    case focus
    case video
    case idle
    case due

    var color: Color {
        switch self {
        case .focus: return SoulPalette.accent
        case .video: return SoulPalette.video
        case .idle: return Color.secondary
        case .due: return SoulPalette.attention
        }
    }
}

enum Formatters {
    static func clock(_ milliseconds: Int64) -> String {
        let total = (max(0, milliseconds) + 999) / 1000
        return String(format: "%02d:%02d", Int(total / 60), Int(total % 60))
    }

    static func duration(_ seconds: Int64) -> String {
        let safe = max(0, seconds)
        if safe >= 3600 {
            return "\(safe / 3600) 小时 \((safe % 3600) / 60) 分"
        }
        if safe >= 60 {
            return "\(safe / 60) 分 \(safe % 60) 秒"
        }
        return "\(safe) 秒"
    }

    static func age(_ milliseconds: Int64?) -> String {
        guard let milliseconds else { return "无法检测" }
        let value = max(0, milliseconds)
        if value < 2000 { return "刚刚活动" }
        if value < 60_000 { return "\((value + 999) / 1000) 秒前" }
        if value < 3_600_000 { return "\((value + 59_999) / 60_000) 分钟前" }
        return "很久以前"
    }
}

struct StateCopy {
    let statusText: String
    let tone: StatusTone
    let label: String
    let primary: String
    let primaryAction: String
    let secondary: String
    let secondaryAction: String

    init(report: StatusReport) {
        let restMinutes = report.settings.restMinutes
        if report.phase == .rest {
            statusText = "休息中"
            tone = .focus
            label = "正在休息"
            primary = "完成休息"
            primaryAction = ServiceInfo.actionFinishBreak
            secondary = "跳过本次"
            secondaryAction = ServiceInfo.actionSkipBreak
        } else if report.phase == .paused {
            statusText = "已暂停"
            tone = .idle
            label = "提醒已暂停"
            primary = "继续提醒"
            primaryAction = ServiceInfo.actionResume
            secondary = "现在休息"
            secondaryAction = ServiceInfo.actionStartBreak
        } else if report.phase == .due {
            statusText = "该休息了"
            tone = .due
            label = "该休息了"
            primary = "开始 \(restMinutes) 分钟休息"
            primaryAction = ServiceInfo.actionStartBreak
            secondary = "稍后 5 分钟"
            secondaryAction = ServiceInfo.actionSnooze
        } else if report.phase == .idle {
            statusText = "离开中"
            tone = .idle
            label = "计时已暂停"
            primary = "继续计时"
            primaryAction = ServiceInfo.actionResume
            secondary = "暂停提醒"
            secondaryAction = ServiceInfo.actionPause
        } else if report.snoozed {
            statusText = "稍后提醒"
            tone = .focus
            label = "稍后提醒"
            primary = "休息一下"
            primaryAction = ServiceInfo.actionStartBreak
            secondary = "暂停提醒"
            secondaryAction = ServiceInfo.actionPause
        } else if report.displayState == .video {
            statusText = "视频播放中"
            tone = .video
            label = "距离下次休息"
            primary = "休息一下"
            primaryAction = ServiceInfo.actionStartBreak
            secondary = "暂停提醒"
            secondaryAction = ServiceInfo.actionPause
        } else {
            statusText = "专注中"
            tone = .focus
            label = "距离下次休息"
            primary = "休息一下"
            primaryAction = ServiceInfo.actionStartBreak
            secondary = "暂停提醒"
            secondaryAction = ServiceInfo.actionPause
        }
    }
}

enum SignalMode: Equatable {
    case active
    case stale
    case off
    case muted
    case video
}

struct SignalLine {
    let mode: SignalMode
    let text: String
}

enum SignalNoteTone: Equatable {
    case video
    case muted
}

struct SignalInfo {
    let mouse: SignalLine
    let keyboard: SignalLine
    let video: SignalLine
    let note: String?
    let noteTone: SignalNoteTone

    init(report: StatusReport) {
        let paused = report.phase == .paused
        let resting = report.phase == .rest
        let signals = report.signals

        if paused {
            mouse = SignalLine(mode: .muted, text: "已暂停")
            keyboard = SignalLine(mode: .muted, text: "已暂停")
        } else if resting {
            mouse = SignalLine(mode: .muted, text: "休息中")
            keyboard = SignalLine(mode: .muted, text: "休息中")
        } else {
            mouse = SignalInfo.inputLine(signals.mouseAgeMs)
            keyboard = SignalInfo.inputLine(signals.keyboardAgeMs)
        }

        let app = signals.videoApp
        if paused {
            video = SignalLine(mode: .muted, text: "已暂停")
        } else if resting {
            video = SignalLine(mode: .muted, text: "休息中")
        } else {
            switch signals.video {
            case .video:
                if let app {
                    video = SignalLine(mode: .video, text: "\(app) · 全屏播放")
                } else {
                    video = SignalLine(mode: .video, text: "全屏播放中")
                }
            case .music:
                video = SignalLine(mode: .active, text: app.map { "\($0) · 音乐播放中" } ?? "音乐播放中")
            case .unknown:
                video = SignalLine(mode: .active, text: app.map { "\($0) · 媒体播放中" } ?? "媒体播放中")
            case .unavailable:
                video = SignalLine(mode: .off, text: "无法检测")
            case .none:
                video = SignalLine(mode: .off, text: "未播放")
            }
        }

        var noteText: String?
        var tone = SignalNoteTone.video
        if paused {
            noteText = "暂停期间不检测活动"
            tone = .muted
        } else if resting {
            noteText = "休息期间暂停检测与计时"
            tone = .muted
        } else if signals.video == .unavailable {
            if report.phase == .focus || report.phase == .idle {
                noteText = "视频检测暂不可用"
                tone = .muted
            }
        } else if report.phase == .idle {
            if signals.video == .video && !report.settings.videoCounts {
                noteText = "视频播放未计入用屏时间"
            } else if signals.video == .unknown {
                noteText = "检测到媒体活动，但未确认为视频，未计入用屏时间"
                tone = .muted
            } else {
                noteText = "没有键鼠活动，也没有视频播放"
                tone = .muted
            }
        } else if report.displayState == .video {
            if signals.videoBasis == .fullscreenAudio {
                noteText = "全屏窗口与音频输出推断；视频计入用屏时间"
            } else {
                noteText = "视频播放也计入用屏时间"
            }
        } else if signals.video == .video && !report.settings.videoCounts {
            noteText = "视频播放未计入用屏时间"
        } else if signals.video == .unknown {
            noteText = "检测到媒体活动，但未确认为视频，未计入用屏时间"
            tone = .muted
        }

        note = noteText
        noteTone = tone
    }

    private static func inputLine(_ age: Int64?) -> SignalLine {
        guard let age else {
            return SignalLine(mode: .off, text: "无法检测")
        }
        return SignalLine(
            mode: age < 60_000 ? .active : .stale,
            text: Formatters.age(age)
        )
    }
}

enum MenuPresentation {
    static func title(for report: StatusReport) -> String {
        if report.phase == .due { return "该休息了" }
        if report.phase == .paused { return "已暂停" }
        if report.phase == .idle { return "离开中" }
        if report.phase == .rest { return "休息中" }
        return Formatters.clock(report.remainingMs)
    }

    static func tooltip(for report: StatusReport) -> String {
        let copy = StateCopy(report: report)
        switch report.phase {
        case .focus, .rest:
            return "灵魂小憩 · \(copy.statusText) · \(Formatters.clock(report.remainingMs))"
        case .idle, .paused, .due:
            return "灵魂小憩 · \(copy.statusText)"
        }
    }
}

struct SoulButtonStyle: ButtonStyle {
    enum Kind: Equatable {
        case primary
        case secondary
    }

    let kind: Kind
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(kind == .primary ? SoulPalette.accentContrast : Color.primary)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(fillColor(configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(kind == .primary ? Color.clear : SoulPalette.line, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(configuration.isPressed ? 0.9 : 1)
    }

    private func fillColor(_ pressed: Bool) -> Color {
        switch kind {
        case .primary:
            return pressed ? SoulPalette.accentStrong : SoulPalette.accent
        case .secondary:
            return Color.primary.opacity(pressed ? 0.12 : 0.06)
        }
    }
}

struct AppMark: View {
    let size: CGFloat

    init(size: CGFloat = 34) {
        self.size = size
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(SoulPalette.accent)
            Image(systemName: "leaf.fill")
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(SoulPalette.accentContrast)
        }
        .frame(width: size, height: size)
    }
}

struct StatusDot: View {
    let tone: StatusTone

    var body: some View {
        ZStack {
            Circle()
                .fill(tone.color.opacity(0.16))
                .frame(width: 14, height: 14)
            Circle()
                .fill(tone.color)
                .frame(width: 6, height: 6)
        }
    }
}

struct IconTile: View {
    let systemName: String
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.14))
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint)
        }
        .frame(width: 28, height: 28)
    }
}

struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.black.opacity(0.82)))
            .padding(.bottom, 18)
            .padding(.horizontal, 16)
    }
}
