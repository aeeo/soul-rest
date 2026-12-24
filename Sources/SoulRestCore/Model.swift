import Foundation

/// 两端共享的数据契约常量；字段名与 Windows/Rust 的 JSON 完全一致。
public enum ServiceInfo {
    public static let appID = "space.soul.rest"
    public static let platform = "macos"
    public static let stateVersion: UInt32 = 1
    public static let heartbeatStaleMs: Int64 = 15_000
    public static let snoozeMs: Int64 = 300_000
    public static let controlTimeoutMs: Int64 = 2_500
    public static let controlCommandMaxAgeMs: Int64 = 2_000
    public static let controlResultTtlMs: Int64 = 60_000
    public static let controlResultLimit = 32
    public static let controlStatusApplied = "applied"
    public static let controlStatusRejected = "rejected"
    public static let controlStatusExpired = "expired"

    public static let workMin = 15
    public static let workMax = 120
    public static let restMin = 1
    public static let restMax = 30
    public static let idleMin = 1
    public static let idleMax = 15

    public static let actionStartBreak = "start-break"
    public static let actionFinishBreak = "finish-break"
    public static let actionSkipBreak = "skip-break"
    public static let actionSnooze = "snooze"
    public static let actionPause = "pause"
    public static let actionResume = "resume"
    public static let actions = [
        actionStartBreak, actionFinishBreak, actionSkipBreak,
        actionSnooze, actionPause, actionResume,
    ]
}

public enum SoulRestError: LocalizedError, Sendable {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

public func nowMs() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
}

public func localDate() -> String {
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    return String(
        format: "%04d-%02d-%02d",
        parts.year ?? 1970,
        parts.month ?? 1,
        parts.day ?? 1
    )
}

public func isValidAction(_ action: String) -> Bool {
    ServiceInfo.actions.contains(action)
}

public enum Phase: String, Codable, Sendable, Equatable {
    case focus
    case idle
    case due
    case rest
    case paused
}

public enum VideoKind: String, Codable, Sendable, Equatable {
    case none
    case video
    case music
    case unknown
    case unavailable
}

public enum VideoBasis: String, Codable, Sendable, Equatable {
    case none
    case mediaSession
    case fullscreenAudio
    case unavailable
}

public enum DisplayState: String, Codable, Sendable, Equatable {
    case focus
    case video
    case idle
    case due
    case rest
    case paused
    case stopped
}

public struct SettingsPatch: Sendable, Equatable {
    public var workMinutes: Int?
    public var restMinutes: Int?
    public var idleMinutes: Int?
    public var videoCounts: Bool?
    public var idleAutoBreak: Bool?
    public var remind: Bool?
    public var overlay: Bool?
    public var sound: Bool?

    public init(
        workMinutes: Int? = nil,
        restMinutes: Int? = nil,
        idleMinutes: Int? = nil,
        videoCounts: Bool? = nil,
        idleAutoBreak: Bool? = nil,
        remind: Bool? = nil,
        overlay: Bool? = nil,
        sound: Bool? = nil
    ) {
        self.workMinutes = workMinutes
        self.restMinutes = restMinutes
        self.idleMinutes = idleMinutes
        self.videoCounts = videoCounts
        self.idleAutoBreak = idleAutoBreak
        self.remind = remind
        self.overlay = overlay
        self.sound = sound
    }
}

public struct Settings: Codable, Equatable, Sendable {
    public var workMinutes: Int
    public var restMinutes: Int
    public var idleMinutes: Int
    public var videoCounts: Bool
    public var idleAutoBreak: Bool
    public var remind: Bool
    public var overlay: Bool
    public var sound: Bool
    public var autostart: Bool

    public init(
        workMinutes: Int = 45,
        restMinutes: Int = 5,
        idleMinutes: Int = 3,
        videoCounts: Bool = true,
        idleAutoBreak: Bool = true,
        remind: Bool = true,
        overlay: Bool = true,
        sound: Bool = true,
        autostart: Bool = false
    ) {
        self.workMinutes = workMinutes
        self.restMinutes = restMinutes
        self.idleMinutes = idleMinutes
        self.videoCounts = videoCounts
        self.idleAutoBreak = idleAutoBreak
        self.remind = remind
        self.overlay = overlay
        self.sound = sound
        self.autostart = autostart
    }

    enum CodingKeys: String, CodingKey {
        case workMinutes, restMinutes, idleMinutes
        case videoCounts, idleAutoBreak, remind, overlay, sound, autostart
    }

    public init(from decoder: Decoder) throws {
        let defaults = Settings()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workMinutes = try container.decodeIfPresent(Int.self, forKey: .workMinutes) ?? defaults.workMinutes
        restMinutes = try container.decodeIfPresent(Int.self, forKey: .restMinutes) ?? defaults.restMinutes
        idleMinutes = try container.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? defaults.idleMinutes
        videoCounts = try container.decodeIfPresent(Bool.self, forKey: .videoCounts) ?? defaults.videoCounts
        idleAutoBreak = try container.decodeIfPresent(Bool.self, forKey: .idleAutoBreak) ?? defaults.idleAutoBreak
        remind = try container.decodeIfPresent(Bool.self, forKey: .remind) ?? defaults.remind
        overlay = try container.decodeIfPresent(Bool.self, forKey: .overlay) ?? defaults.overlay
        sound = try container.decodeIfPresent(Bool.self, forKey: .sound) ?? defaults.sound
        autostart = try container.decodeIfPresent(Bool.self, forKey: .autostart) ?? defaults.autostart
    }

    public func validate() throws {
        guard (ServiceInfo.workMin...ServiceInfo.workMax).contains(workMinutes) else {
            throw SoulRestError.message("workMinutes 必须在 \(ServiceInfo.workMin)–\(ServiceInfo.workMax) 之间")
        }
        guard (ServiceInfo.restMin...ServiceInfo.restMax).contains(restMinutes) else {
            throw SoulRestError.message("restMinutes 必须在 \(ServiceInfo.restMin)–\(ServiceInfo.restMax) 之间")
        }
        guard (ServiceInfo.idleMin...ServiceInfo.idleMax).contains(idleMinutes) else {
            throw SoulRestError.message("idleMinutes 必须在 \(ServiceInfo.idleMin)–\(ServiceInfo.idleMax) 之间")
        }
    }

    public mutating func sanitize() {
        workMinutes = min(max(workMinutes, ServiceInfo.workMin), ServiceInfo.workMax)
        restMinutes = min(max(restMinutes, ServiceInfo.restMin), ServiceInfo.restMax)
        idleMinutes = min(max(idleMinutes, ServiceInfo.idleMin), ServiceInfo.idleMax)
    }

    public mutating func apply(_ patch: SettingsPatch) throws {
        var next = self
        if let value = patch.workMinutes { next.workMinutes = value }
        if let value = patch.restMinutes { next.restMinutes = value }
        if let value = patch.idleMinutes { next.idleMinutes = value }
        if let value = patch.videoCounts { next.videoCounts = value }
        if let value = patch.idleAutoBreak { next.idleAutoBreak = value }
        if let value = patch.remind { next.remind = value }
        if let value = patch.overlay { next.overlay = value }
        if let value = patch.sound { next.sound = value }
        try next.validate()
        self = next
    }
}

public struct Signals: Codable, Equatable, Sendable {
    public var mouseAgeMs: Int64?
    public var keyboardAgeMs: Int64?
    public var video: VideoKind
    public var videoApp: String?
    public var videoBasis: VideoBasis

    public init(
        mouseAgeMs: Int64? = nil,
        keyboardAgeMs: Int64? = nil,
        video: VideoKind = .none,
        videoApp: String? = nil,
        videoBasis: VideoBasis = .none
    ) {
        self.mouseAgeMs = mouseAgeMs
        self.keyboardAgeMs = keyboardAgeMs
        self.video = video
        self.videoApp = videoApp
        self.videoBasis = videoBasis
    }

    enum CodingKeys: String, CodingKey {
        case mouseAgeMs, keyboardAgeMs, video, videoApp, videoBasis
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mouseAgeMs = try container.decodeIfPresent(Int64.self, forKey: .mouseAgeMs)
        keyboardAgeMs = try container.decodeIfPresent(Int64.self, forKey: .keyboardAgeMs)
        video = try container.decodeIfPresent(VideoKind.self, forKey: .video) ?? .none
        videoApp = try container.decodeIfPresent(String.self, forKey: .videoApp)
        videoBasis = try container.decodeIfPresent(VideoBasis.self, forKey: .videoBasis) ?? .none
    }

    /// JSON 契约要求所有字段都在：nil 写 null，不能像 Swift 默认那样省略。
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mouseAgeMs, forKey: .mouseAgeMs)
        try container.encode(keyboardAgeMs, forKey: .keyboardAgeMs)
        try container.encode(video, forKey: .video)
        try container.encode(videoApp, forKey: .videoApp)
        try container.encode(videoBasis, forKey: .videoBasis)
    }
}

public struct Observation: Codable, Sendable {
    public var inputAgeMs: Int64?
    public var mouseAgeMs: Int64?
    public var keyboardAgeMs: Int64?
    public var video: VideoKind
    public var videoApp: String?
    public var videoBasis: VideoBasis

    public init(
        inputAgeMs: Int64? = nil,
        mouseAgeMs: Int64? = nil,
        keyboardAgeMs: Int64? = nil,
        video: VideoKind = .unavailable,
        videoApp: String? = nil,
        videoBasis: VideoBasis = .unavailable
    ) {
        self.inputAgeMs = inputAgeMs
        self.mouseAgeMs = mouseAgeMs
        self.keyboardAgeMs = keyboardAgeMs
        self.video = video
        self.videoApp = videoApp
        self.videoBasis = videoBasis
    }

    enum CodingKeys: String, CodingKey {
        case inputAgeMs, mouseAgeMs, keyboardAgeMs, video, videoApp, videoBasis
    }

    /// probe 是原始观察对象，同样保证 nil 字段也带 key 并写 null。
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(inputAgeMs, forKey: .inputAgeMs)
        try container.encode(mouseAgeMs, forKey: .mouseAgeMs)
        try container.encode(keyboardAgeMs, forKey: .keyboardAgeMs)
        try container.encode(video, forKey: .video)
        try container.encode(videoApp, forKey: .videoApp)
        try container.encode(videoBasis, forKey: .videoBasis)
    }
}

public struct TodayStats: Codable, Equatable, Sendable {
    public var date: String
    public var focusSeconds: Int64
    public var breaks: Int

    public init(date: String = "", focusSeconds: Int64 = 0, breaks: Int = 0) {
        self.date = date
        self.focusSeconds = focusSeconds
        self.breaks = breaks
    }

    public static func forDate(_ date: String) -> TodayStats {
        TodayStats(date: date, focusSeconds: 0, breaks: 0)
    }

    public mutating func ensureDate(_ date: String) {
        if self.date != date {
            self.date = date
            focusSeconds = 0
            breaks = 0
        }
    }

    enum CodingKeys: String, CodingKey {
        case date, focusSeconds, breaks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decodeIfPresent(String.self, forKey: .date) ?? ""
        focusSeconds = try container.decodeIfPresent(Int64.self, forKey: .focusSeconds) ?? 0
        breaks = try container.decodeIfPresent(Int.self, forKey: .breaks) ?? 0
    }
}

public struct PendingCommand: Codable, Equatable, Sendable {
    public var id: String
    public var action: String
    public var issuedAtMs: Int64

    public init(id: String = "", action: String = "", issuedAtMs: Int64 = 0) {
        self.id = id
        self.action = action
        self.issuedAtMs = issuedAtMs
    }

    enum CodingKeys: String, CodingKey {
        case id, action, issuedAtMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        action = try container.decodeIfPresent(String.self, forKey: .action) ?? ""
        issuedAtMs = try container.decodeIfPresent(Int64.self, forKey: .issuedAtMs) ?? 0
    }
}

public struct ControlResult: Codable, Equatable, Sendable {
    public var id: String
    public var action: String
    public var status: String
    public var message: String
    public var completedAtMs: Int64

    public init(
        id: String = "",
        action: String = "",
        status: String = "",
        message: String = "",
        completedAtMs: Int64 = 0
    ) {
        self.id = id
        self.action = action
        self.status = status
        self.message = message
        self.completedAtMs = completedAtMs
    }

    enum CodingKeys: String, CodingKey {
        case id, action, status, message, completedAtMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        action = try container.decodeIfPresent(String.self, forKey: .action) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        completedAtMs = try container.decodeIfPresent(Int64.self, forKey: .completedAtMs) ?? 0
    }
}

public struct StateFile: Codable, Sendable {
    public var version: UInt32
    public var revision: UInt64
    public var heartbeatMs: Int64
    public var settings: Settings
    public var phase: Phase
    public var remainingMs: Int64
    public var cycleMs: Int64
    public var snoozed: Bool
    public var pending: [PendingCommand]
    public var controlResults: [ControlResult]
    public var signals: Signals
    public var today: TodayStats

    public init(
        version: UInt32 = ServiceInfo.stateVersion,
        revision: UInt64 = 0,
        heartbeatMs: Int64 = 0,
        settings: Settings = Settings(),
        phase: Phase = .focus,
        remainingMs: Int64 = 0,
        cycleMs: Int64 = 0,
        snoozed: Bool = false,
        pending: [PendingCommand] = [],
        controlResults: [ControlResult] = [],
        signals: Signals = Signals(),
        today: TodayStats? = nil
    ) {
        self.version = version
        self.revision = revision
        self.heartbeatMs = heartbeatMs
        self.settings = settings
        self.phase = phase
        self.remainingMs = remainingMs
        self.cycleMs = cycleMs
        self.snoozed = snoozed
        self.pending = pending
        self.controlResults = controlResults
        self.signals = signals
        self.today = today ?? TodayStats.forDate(localDate())
    }

    enum CodingKeys: String, CodingKey {
        case version, revision, heartbeatMs, settings, phase, remainingMs, cycleMs
        case snoozed, pending, controlResults, signals, today
    }

    public init(from decoder: Decoder) throws {
        let defaults = StateFile()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(UInt32.self, forKey: .version) ?? 0
        revision = try container.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0
        heartbeatMs = try container.decodeIfPresent(Int64.self, forKey: .heartbeatMs) ?? 0
        settings = try container.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        phase = try container.decodeIfPresent(Phase.self, forKey: .phase) ?? .focus
        remainingMs = try container.decodeIfPresent(Int64.self, forKey: .remainingMs) ?? 0
        cycleMs = try container.decodeIfPresent(Int64.self, forKey: .cycleMs) ?? 0
        snoozed = try container.decodeIfPresent(Bool.self, forKey: .snoozed) ?? false
        pending = try container.decodeIfPresent([PendingCommand].self, forKey: .pending) ?? []
        controlResults = try container.decodeIfPresent([ControlResult].self, forKey: .controlResults) ?? []
        signals = try container.decodeIfPresent(Signals.self, forKey: .signals) ?? Signals()
        today = try container.decodeIfPresent(TodayStats.self, forKey: .today) ?? TodayStats(date: defaults.today.date)
    }

    public func running(at nowMs: Int64) -> Bool {
        guard heartbeatMs > 0 else { return false }
        let age = nowMs - heartbeatMs
        return age > -5_000 && age <= ServiceInfo.heartbeatStaleMs
    }

    public func heartbeatAgeMs(at nowMs: Int64) -> Int64? {
        guard heartbeatMs > 0 else { return nil }
        return max(0, nowMs - heartbeatMs)
    }

    public func displayState(at nowMs: Int64) -> DisplayState {
        guard running(at: nowMs) else { return .stopped }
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

    public mutating func sanitize() {
        version = ServiceInfo.stateVersion
        settings.sanitize()
        if remainingMs < 0 { remainingMs = 0 }
        if cycleMs < 0 { cycleMs = 0 }
        pending.removeAll { !isValidAction($0.action) }
        controlResults.removeAll { result in
            !isValidAction(result.action)
                || ![
                    ServiceInfo.controlStatusApplied,
                    ServiceInfo.controlStatusRejected,
                    ServiceInfo.controlStatusExpired,
                ].contains(result.status)
        }
    }

    /// 只保留最近一小段时间的 CLI 控制结果，供 CLI 在一次控制调用内轮询。
    public mutating func pruneControlResults(nowMs: Int64) {
        let (cutoff, overflow) = nowMs.subtractingReportingOverflow(ServiceInfo.controlResultTtlMs)
        if !overflow {
            controlResults.removeAll { $0.completedAtMs < cutoff }
        }
        if controlResults.count > ServiceInfo.controlResultLimit {
            controlResults.removeFirst(controlResults.count - ServiceInfo.controlResultLimit)
        }
    }
}

public struct StatusReport: Codable, Sendable {
    public let version: UInt32
    public let app: String
    public let platform: String
    public let appVersion: String
    public let running: Bool
    public let heartbeatAgeMs: Int64?
    public let phase: Phase
    public let displayState: DisplayState
    public let remainingMs: Int64
    public let cycleMs: Int64
    public let snoozed: Bool
    public let settings: Settings
    public let signals: Signals
    public let today: TodayStats

    public init(state: StateFile, nowMs: Int64) {
        version = ServiceInfo.stateVersion
        app = ServiceInfo.appID
        platform = ServiceInfo.platform
        appVersion = AppVersion.value
        running = state.running(at: nowMs)
        heartbeatAgeMs = state.heartbeatAgeMs(at: nowMs)
        phase = state.phase
        displayState = state.displayState(at: nowMs)
        remainingMs = state.remainingMs
        cycleMs = state.cycleMs
        snoozed = state.snoozed
        settings = state.settings
        signals = state.signals
        today = state.today
    }

    enum CodingKeys: String, CodingKey {
        case version, app, platform, appVersion, running, heartbeatAgeMs, phase
        case displayState, remainingMs, cycleMs, snoozed, settings, signals, today
    }

    /// heartbeatAgeMs 在未运行时为 nil，也必须写成 null 而不是省略。
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(app, forKey: .app)
        try container.encode(platform, forKey: .platform)
        try container.encode(appVersion, forKey: .appVersion)
        try container.encode(running, forKey: .running)
        try container.encode(heartbeatAgeMs, forKey: .heartbeatAgeMs)
        try container.encode(phase, forKey: .phase)
        try container.encode(displayState, forKey: .displayState)
        try container.encode(remainingMs, forKey: .remainingMs)
        try container.encode(cycleMs, forKey: .cycleMs)
        try container.encode(snoozed, forKey: .snoozed)
        try container.encode(settings, forKey: .settings)
        try container.encode(signals, forKey: .signals)
        try container.encode(today, forKey: .today)
    }
}

public struct ConfigReport: Codable, Sendable {
    public let version: UInt32
    public let settings: Settings

    public init(settings: Settings) {
        version = ServiceInfo.stateVersion
        self.settings = settings
    }
}

public struct ErrorDetail: Codable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct ErrorReport: Codable, Sendable {
    public let version: UInt32
    public let error: ErrorDetail

    public init(code: String, message: String) {
        version = ServiceInfo.stateVersion
        error = ErrorDetail(code: code, message: message)
    }
}
