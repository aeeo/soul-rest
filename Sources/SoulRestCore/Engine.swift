import Foundation

public struct TickEffect: Sendable, Equatable {
    public var becameDue = false
    public var restCompleted = false
    public var autoBreak = false
    public var phaseChanged = false

    public init() {}
}

public struct Engine: Sendable {
    public var settings: Settings
    public var phase: Phase
    public var remainingMs: Int64
    public var cycleMs: Int64
    public var snoozed: Bool
    public var today: TodayStats
    public var signals: Signals
    private var lastTickMs: Int64?
    private var lastActiveMs: Int64
    private var idleCredited: Bool

    public static let maxTickGapMs: Int64 = 5_000

    public init(settings: Settings, today: TodayStats, nowMs: Int64, date: String) {
        var today = today
        today.ensureDate(date)
        let cycleMs = Int64(settings.workMinutes) * 60_000
        self.settings = settings
        self.phase = .focus
        self.remainingMs = cycleMs
        self.cycleMs = cycleMs
        self.snoozed = false
        self.today = today
        self.signals = Signals()
        self.lastTickMs = nowMs
        self.lastActiveMs = nowMs
        self.idleCredited = false
    }

    public func displayState() -> DisplayState {
        if phase == .focus && signals.video == .video && settings.videoCounts {
            return .video
        }
        switch phase {
        case .focus: return .focus
        case .idle: return .idle
        case .due: return .due
        case .rest: return .rest
        case .paused: return .paused
        }
    }

    public func toState(nowMs: Int64) -> StateFile {
        StateFile(
            version: ServiceInfo.stateVersion,
            revision: 0,
            heartbeatMs: nowMs,
            settings: settings,
            phase: phase,
            remainingMs: remainingMs,
            cycleMs: cycleMs,
            snoozed: snoozed,
            pending: [],
            signals: signals,
            today: today
        )
    }

    public mutating func replaceSettings(_ settings: Settings) {
        self.settings = settings
    }

    private mutating func clearSignals() {
        signals = Signals(video: .unavailable, videoBasis: .unavailable)
    }

    private mutating func updateSignals(_ observation: Observation) {
        signals = Signals(
            mouseAgeMs: observation.mouseAgeMs,
            keyboardAgeMs: observation.keyboardAgeMs,
            video: observation.video,
            videoApp: observation.videoApp,
            videoBasis: observation.videoBasis
        )
    }

    private mutating func enterFocusAfterRest(nowMs: Int64) {
        phase = .focus
        cycleMs = Int64(settings.workMinutes) * 60_000
        remainingMs = cycleMs
        snoozed = false
        idleCredited = false
        lastActiveMs = nowMs
        clearSignals()
    }

    private mutating func enterRest(nowMs: Int64) {
        phase = .rest
        cycleMs = Int64(settings.restMinutes) * 60_000
        remainingMs = cycleMs
        snoozed = false
        idleCredited = false
        lastActiveMs = nowMs
        clearSignals()
    }

    public mutating func tick(
        nowMs: Int64,
        date: String,
        observation: Observation?
    ) -> TickEffect {
        let before = phase
        today.ensureDate(date)
        let rawDelta = lastTickMs.map { nowMs - $0 }
        lastTickMs = nowMs
        let deltaMs = rawDelta
            .flatMap { $0 > 0 && $0 <= Self.maxTickGapMs ? $0 : nil } ?? 0
        var effect = TickEffect()

        switch phase {
        case .rest:
            if deltaMs > 0 {
                remainingMs -= deltaMs
                if remainingMs <= 0 {
                    remainingMs = 0
                    today.breaks += 1
                    enterFocusAfterRest(nowMs: nowMs)
                    effect.restCompleted = true
                }
            }
            effect.phaseChanged = before != phase
            return effect
        case .paused:
            return effect
        case .due:
            if let observation {
                updateSignals(observation)
            }
            return effect
        case .focus, .idle:
            break
        }

        guard let observation else {
            return effect
        }
        updateSignals(observation)

        let idleThresholdMs = Int64(settings.idleMinutes) * 60_000
        let videoCountsNow = observation.video == .video && settings.videoCounts
        if videoCountsNow {
            lastActiveMs = nowMs
        }
        if let age = observation.inputAgeMs {
            let (candidate, overflow) = nowMs.subtractingReportingOverflow(age)
            let inputAt = overflow ? Int64.min : candidate
            if inputAt > lastActiveMs {
                lastActiveMs = inputAt
            }
        }
        if lastActiveMs > nowMs {
            lastActiveMs = nowMs
        }

        let inactiveFor = max(0, nowMs - lastActiveMs)
        if inactiveFor < idleThresholdMs {
            if phase == .idle {
                phase = .focus
            }
            idleCredited = false
        } else if phase == .focus {
            phase = .idle
        }

        if phase == .idle && settings.idleAutoBreak && !idleCredited {
            let restMs = Int64(settings.restMinutes) * 60_000
            if inactiveFor >= restMs {
                idleCredited = true
                cycleMs = Int64(settings.workMinutes) * 60_000
                remainingMs = cycleMs
                today.breaks += 1
                effect.autoBreak = true
            }
        }

        if phase == .focus && deltaMs > 0 {
            remainingMs -= deltaMs
            today.focusSeconds += deltaMs / 1000
            if remainingMs <= 0 {
                remainingMs = 0
                phase = .due
                snoozed = false
                effect.becameDue = true
            }
        }

        effect.phaseChanged = before != phase
        return effect
    }

    public mutating func startBreak(nowMs: Int64) throws {
        if phase == .rest {
            throw SoulRestError.message("当前已在休息中")
        }
        enterRest(nowMs: nowMs)
        lastTickMs = nowMs
    }

    /// 结束休息。`completed` 为 false 表示跳过，不计入今日休息次数。
    public mutating func finishBreak(nowMs: Int64, completed: Bool) throws {
        guard phase == .rest else {
            throw SoulRestError.message("当前不在休息中")
        }
        if completed {
            today.breaks += 1
        }
        enterFocusAfterRest(nowMs: nowMs)
        lastTickMs = nowMs
    }

    public mutating func snooze(nowMs: Int64) throws {
        guard phase == .due else {
            throw SoulRestError.message("只有到点提醒时可以稍后")
        }
        phase = .focus
        cycleMs = ServiceInfo.snoozeMs
        remainingMs = ServiceInfo.snoozeMs
        snoozed = true
        idleCredited = false
        lastActiveMs = nowMs
        lastTickMs = nowMs
    }

    public mutating func pause(nowMs: Int64) throws {
        switch phase {
        case .focus, .idle:
            phase = .paused
            lastTickMs = nowMs
            clearSignals()
        case .paused:
            return
        default:
            throw SoulRestError.message("当前状态不能暂停提醒")
        }
    }

    public mutating func resume(nowMs: Int64) throws {
        guard phase == .paused || phase == .idle else {
            throw SoulRestError.message("当前没有暂停或离开")
        }
        phase = .focus
        idleCredited = false
        lastActiveMs = nowMs
        lastTickMs = nowMs
    }

    public mutating func applyControl(_ action: String, nowMs: Int64) throws {
        switch action {
        case ServiceInfo.actionStartBreak:
            try startBreak(nowMs: nowMs)
        case ServiceInfo.actionFinishBreak:
            try finishBreak(nowMs: nowMs, completed: true)
        case ServiceInfo.actionSkipBreak:
            try finishBreak(nowMs: nowMs, completed: false)
        case ServiceInfo.actionSnooze:
            try snooze(nowMs: nowMs)
        case ServiceInfo.actionPause:
            try pause(nowMs: nowMs)
        case ServiceInfo.actionResume:
            try resume(nowMs: nowMs)
        default:
            throw SoulRestError.message("未知动作：\(action)")
        }
    }

    /// 处理 CLI 写入的控制指令，显式返回每条结果，由 GUI 写回状态文件供 CLI 轮询。
    /// 超过时限的请求只记为 expired，绝不执行。
    public mutating func processPending(
        _ pending: [PendingCommand],
        nowMs: Int64
    ) -> [ControlResult] {
        var results: [ControlResult] = []
        for command in pending {
            if Self.isExpired(command, nowMs: nowMs) {
                results.append(
                    Self.expiredResult(
                        command,
                        nowMs: nowMs,
                        message: "控制指令超过 2 秒未处理，已作废"
                    )
                )
                continue
            }
            do {
                try applyControl(command.action, nowMs: nowMs)
                results.append(
                    ControlResult(
                        id: command.id,
                        action: command.action,
                        status: ServiceInfo.controlStatusApplied,
                        message: "",
                        completedAtMs: nowMs
                    )
                )
            } catch {
                results.append(
                    ControlResult(
                        id: command.id,
                        action: command.action,
                        status: ServiceInfo.controlStatusRejected,
                        message: error.localizedDescription,
                        completedAtMs: nowMs
                    )
                )
            }
        }
        return results
    }

    /// GUI 重启时丢弃上一进程遗留的 pending，并用 expired 结果告知仍在轮询的 CLI。
    public static func expirePending(
        _ pending: [PendingCommand],
        nowMs: Int64,
        message: String
    ) -> [ControlResult] {
        pending.map { Self.expiredResult($0, nowMs: nowMs, message: message) }
    }

    private static func isExpired(_ command: PendingCommand, nowMs: Int64) -> Bool {
        guard command.issuedAtMs > 0 else { return true }
        let (age, overflow) = nowMs.subtractingReportingOverflow(command.issuedAtMs)
        if overflow { return true }
        return age < -5_000 || age > ServiceInfo.controlCommandMaxAgeMs
    }

    private static func expiredResult(
        _ command: PendingCommand,
        nowMs: Int64,
        message: String
    ) -> ControlResult {
        ControlResult(
            id: command.id,
            action: command.action,
            status: ServiceInfo.controlStatusExpired,
            message: message,
            completedAtMs: nowMs
        )
    }
}
