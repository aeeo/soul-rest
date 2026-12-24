import Foundation
import Darwin
import SoulRestCore

private let exitOther: Int32 = 1
private let exitUsage: Int32 = 2
private let exitNotRunning: Int32 = 3
private let exitInvalid: Int32 = 4
private let exitTimeout: Int32 = 5
private let exitRejected: Int32 = 6

private let usageText = """
用法：
  soul-rest-cli status [--json]
  soul-rest-cli config get [--json]
  soul-rest-cli config set [--json] [--work-minutes N] [--rest-minutes N]
                         [--idle-minutes N] [--video-counts true|false]
                         [--idle-auto-break true|false] [--remind true|false]
                         [--overlay true|false] [--sound true|false]
  soul-rest-cli control --action start-break|finish-break|skip-break|snooze|pause|resume [--json]
  soul-rest-cli probe [--json]
  soul-rest-cli --version

退出码：0 成功 / 1 其他失败 / 2 参数错误 / 3 应用未运行 / 4 设置不合法 /
        5 等待应用处理超时 / 6 当前状态不允许该动作
配置只改同一份 state.json；登录时启动只能由应用设置界面修改。
"""

private func writeJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        let data = try encoder.encode(value)
        print(String(decoding: data, as: UTF8.self))
    } catch {
        FileHandle.standardError.write(Data("[soul-rest-cli] JSON 编码失败：\(error.localizedDescription)\n".utf8))
    }
}

private func fail(_ jsonMode: Bool, _ code: Int32, _ errorCode: String, _ message: String) -> Int32 {
    if jsonMode {
        writeJSON(ErrorReport(code: errorCode, message: message))
    }
    FileHandle.standardError.write(Data("[soul-rest-cli] \(message)\n".utf8))
    return code
}

private func usage(_ jsonMode: Bool, _ message: String? = nil) -> Int32 {
    if let message {
        return fail(jsonMode, exitUsage, "bad-args", message)
    }
    if jsonMode {
        return fail(jsonMode, exitUsage, "bad-args", "缺少命令或参数不正确")
    }
    FileHandle.standardError.write(Data("\(usageText)\n".utf8))
    return exitUsage
}

private func withStore(_ jsonMode: Bool, _ body: (StateStore) -> Int32) -> Int32 {
    do {
        return body(try StateStore())
    } catch {
        return fail(jsonMode, exitOther, "store-open-failed", error.localizedDescription)
    }
}

private func durationText(_ milliseconds: Int64) -> String {
    let total = (max(0, milliseconds) + 500) / 1000
    let minutes = total / 60
    let seconds = total % 60
    return String(format: "%02lld:%02lld", minutes, seconds)
}

private func displayLabel(_ state: DisplayState) -> String {
    switch state {
    case .focus: return "专注中"
    case .video: return "视频播放中"
    case .idle: return "离开中"
    case .due: return "该休息了"
    case .rest: return "休息中"
    case .paused: return "已暂停"
    case .stopped: return "未运行"
    }
}

private func boolLabel(_ value: Bool) -> String {
    value ? "开" : "关"
}

private func statusCommand(_ store: StateStore, _ jsonMode: Bool) -> Int32 {
    let state: StateFile
    do {
        state = try store.read()
    } catch {
        return fail(jsonMode, exitOther, "read-failed", error.localizedDescription)
    }
    let report = StatusReport(state: state, nowMs: nowMs())
    if jsonMode {
        writeJSON(report)
    } else if report.running {
        print("应用在运行 · 状态 \(displayLabel(report.displayState)) · 剩余 \(durationText(report.remainingMs))")
        let signals = report.signals
        let input = signals.mouseAgeMs != nil || signals.keyboardAgeMs != nil ? "检测中" : "无数据"
        print("今日专注 \(report.today.focusSeconds) 秒 · 休息 \(report.today.breaks) 次 · 键鼠 \(input)")
    } else {
        print("应用未运行（没有新鲜心跳）。配置仍可用 config 修改。")
    }
    return 0
}

private func configGet(_ store: StateStore, _ jsonMode: Bool) -> Int32 {
    let state: StateFile
    do {
        state = try store.read()
    } catch {
        return fail(jsonMode, exitOther, "read-failed", error.localizedDescription)
    }
    let report = ConfigReport(settings: state.settings)
    if jsonMode {
        writeJSON(report)
    } else {
        let s = state.settings
        print("提醒间隔 \(s.workMinutes) 分钟 · 休息 \(s.restMinutes) 分钟 · 离开判定 \(s.idleMinutes) 分钟")
        print("视频计时 \(boolLabel(s.videoCounts)) · 自动休息 \(boolLabel(s.idleAutoBreak)) · 到点提醒 \(boolLabel(s.remind)) · 休息浮层 \(boolLabel(s.overlay)) · 提示音 \(boolLabel(s.sound))")
    }
    return 0
}

private func parseUInt(_ flag: String, _ value: String) throws -> Int {
    guard let number = Int(value), number >= 0 else {
        throw SoulRestError.message("\(flag) 需要一个非负整数")
    }
    return number
}

private func parseBool(_ flag: String, _ value: String) throws -> Bool {
    switch value.lowercased() {
    case "true", "1", "yes", "on": return true
    case "false", "0", "no", "off": return false
    default: throw SoulRestError.message("\(flag) 需要 true 或 false")
    }
}

private func parsePatch(_ args: [String]) throws -> SettingsPatch? {
    guard !args.isEmpty else { return nil }
    var patch = SettingsPatch()
    var index = 0
    while index < args.count {
        let flag = args[index]
        guard index + 1 < args.count else {
            throw SoulRestError.message("\(flag) 缺少值")
        }
        let value = args[index + 1]
        switch flag {
        case "--work-minutes": patch.workMinutes = try parseUInt(flag, value)
        case "--rest-minutes": patch.restMinutes = try parseUInt(flag, value)
        case "--idle-minutes": patch.idleMinutes = try parseUInt(flag, value)
        case "--video-counts": patch.videoCounts = try parseBool(flag, value)
        case "--idle-auto-break": patch.idleAutoBreak = try parseBool(flag, value)
        case "--remind": patch.remind = try parseBool(flag, value)
        case "--overlay": patch.overlay = try parseBool(flag, value)
        case "--sound": patch.sound = try parseBool(flag, value)
        default: throw SoulRestError.message("未知参数 \(flag)")
        }
        index += 2
    }
    return patch == SettingsPatch() ? nil : patch
}

private func configSet(_ store: StateStore, _ args: [String], _ jsonMode: Bool) -> Int32 {
    let patch: SettingsPatch
    do {
        guard let parsed = try parsePatch(args) else {
            return usage(jsonMode, "config set 至少需要一个设置参数")
        }
        patch = parsed
    } catch {
        return fail(jsonMode, exitUsage, "bad-args", error.localizedDescription)
    }

    let current: StateFile
    do {
        current = try store.read()
    } catch {
        return fail(jsonMode, exitOther, "read-failed", error.localizedDescription)
    }
    var probe = current.settings
    do {
        try probe.apply(patch)
    } catch {
        return fail(jsonMode, exitInvalid, "invalid-settings", error.localizedDescription)
    }

    do {
        let report = try store.update { state in
            try state.settings.apply(patch)
            return ConfigReport(settings: state.settings)
        }
        if jsonMode {
            writeJSON(report)
        } else {
            print("已更新：提醒 \(report.settings.workMinutes) 分钟，休息 \(report.settings.restMinutes) 分钟，离开判定 \(report.settings.idleMinutes) 分钟")
            print("运行中的提醒周期从下一轮开始使用新值。")
        }
        return 0
    } catch {
        return fail(jsonMode, exitOther, "write-failed", error.localizedDescription)
    }
}

private func controlAllowed(_ phase: Phase, _ action: String) -> Bool {
    switch action {
    case ServiceInfo.actionStartBreak:
        return phase != .rest
    case ServiceInfo.actionFinishBreak, ServiceInfo.actionSkipBreak:
        return phase == .rest
    case ServiceInfo.actionSnooze:
        return phase == .due
    case ServiceInfo.actionPause:
        return phase == .focus || phase == .idle
    case ServiceInfo.actionResume:
        return phase == .paused || phase == .idle
    default:
        return false
    }
}

private func finishControlResult(
    _ jsonMode: Bool,
    _ action: String,
    _ state: StateFile,
    _ result: ControlResult
) -> Int32 {
    switch result.status {
    case ServiceInfo.controlStatusApplied:
        let report = StatusReport(state: state, nowMs: nowMs())
        if jsonMode {
            writeJSON(report)
        } else {
            print("\(action) 已处理；当前状态 \(displayLabel(report.displayState))")
        }
        return 0
    case ServiceInfo.controlStatusRejected:
        return fail(
            jsonMode,
            exitRejected,
            "action-not-allowed",
            result.message.isEmpty ? "当前状态不允许该动作" : result.message
        )
    case ServiceInfo.controlStatusExpired:
        return fail(
            jsonMode,
            exitTimeout,
            "control-timeout",
            result.message.isEmpty ? "应用没有在时限内处理这条指令" : result.message
        )
    default:
        return fail(
            jsonMode,
            exitOther,
            "control-failed",
            "应用返回了无法识别的控制结果"
        )
    }
}

private func control(_ store: StateStore, _ args: [String], _ jsonMode: Bool) -> Int32 {
    var action: String?
    var index = 0
    while index < args.count {
        switch args[index] {
        case "--action":
            guard index + 1 < args.count else {
                return fail(jsonMode, exitUsage, "bad-args", "--action 缺少值")
            }
            action = args[index + 1]
            index += 2
        case let other:
            return fail(jsonMode, exitUsage, "bad-args", "未知参数 \(other)")
        }
    }
    guard let action else {
        return fail(jsonMode, exitUsage, "bad-args", "control 需要 --action")
    }
    guard isValidAction(action) else {
        return fail(jsonMode, exitUsage, "bad-args", "未知 --action \(action)")
    }

    let state: StateFile
    do {
        state = try store.read()
    } catch {
        return fail(jsonMode, exitOther, "read-failed", error.localizedDescription)
    }
    let now = nowMs()
    guard state.running(at: now) else {
        return fail(jsonMode, exitNotRunning, "app-not-running", "灵魂小憩没有在运行；先打开应用再执行控制命令")
    }
    guard controlAllowed(state.phase, action) else {
        return fail(
            jsonMode,
            exitRejected,
            "action-not-allowed",
            "当前阶段 \(state.phase.rawValue) 不允许动作 \(action)"
        )
    }

    let id = UUID().uuidString
    do {
        _ = try store.update { state in
            state.pending.append(PendingCommand(id: id, action: action, issuedAtMs: nowMs()))
        }
    } catch {
        return fail(jsonMode, exitOther, "write-failed", error.localizedDescription)
    }

    let deadline = Date().addingTimeInterval(
        Double(ServiceInfo.controlTimeoutMs) / 1000.0
    )
    while Date() < deadline {
        let current: StateFile
        do {
            current = try store.read()
        } catch {
            return fail(jsonMode, exitOther, "read-failed", error.localizedDescription)
        }
        if let result = current.controlResults.last(where: { $0.id == id }) {
            return finishControlResult(jsonMode, action, current, result)
        }
        if !current.pending.contains(where: { $0.id == id }) {
            return fail(
                jsonMode,
                exitTimeout,
                "control-timeout",
                "应用已读取这条控制指令，但没有返回处理结果；请确认应用版本一致"
            )
        }
        Thread.sleep(forTimeInterval: 0.1)
    }

    // 超时后撤回自己写入的请求；随后再读一次，处理刚好在边界写入的结果。
    var revocationError: String?
    do {
        _ = try store.update { state in
            state.pending.removeAll { $0.id == id }
        }
    } catch {
        revocationError = error.localizedDescription
    }

    do {
        let current = try store.read()
        if let result = current.controlResults.last(where: { $0.id == id }) {
            return finishControlResult(jsonMode, action, current, result)
        }
    } catch {
        return fail(jsonMode, exitOther, "read-failed", error.localizedDescription)
    }
    return fail(
        jsonMode,
        exitTimeout,
        "control-timeout",
        revocationError == nil
            ? "应用没有在 2.5 秒内处理这条指令；请确认应用仍在运行且未卡住"
            : "应用没有在 2.5 秒内处理这条指令，且撤回请求失败；指令已过期，请重试"
    )
}

private func optionalMillis(_ value: Int64?) -> String {
    value.map { "\($0) ms" } ?? "无数据"
}

private func probeCommand(_ jsonMode: Bool) -> Int32 {
    let observation = Monitor.probe()
    if jsonMode {
        writeJSON(observation)
    } else {
        print("输入最近活动 \(optionalMillis(observation.inputAgeMs)) · 鼠标 \(optionalMillis(observation.mouseAgeMs)) · 键盘 \(optionalMillis(observation.keyboardAgeMs))")
        print("视频 \(observation.video.rawValue) · 来源 \(observation.videoApp ?? "无") · 依据 \(observation.videoBasis.rawValue)")
    }
    return 0
}

private func runCLI(_ rawArguments: [String]) -> Int32 {
    let jsonMode = rawArguments.contains("--json")
    let args = rawArguments.filter { $0 != "--json" }
    guard let command = args.first else {
        return usage(jsonMode)
    }
    switch command {
    case "--version":
        guard args.count == 1 else { return usage(jsonMode) }
        print(AppVersion.value)
        return 0
    case "--help", "-h", "help":
        print(usageText)
        return 0
    case "status":
        guard args.count == 1 else { return usage(jsonMode) }
        return withStore(jsonMode) { statusCommand($0, jsonMode) }
    case "config":
        guard args.count >= 2 else { return usage(jsonMode) }
        switch args[1] {
        case "get":
            guard args.count == 2 else { return usage(jsonMode) }
            return withStore(jsonMode) { configGet($0, jsonMode) }
        case "set":
            return withStore(jsonMode) { configSet($0, Array(args.dropFirst(2)), jsonMode) }
        default:
            return usage(jsonMode)
        }
    case "control":
        return withStore(jsonMode) { control($0, Array(args.dropFirst()), jsonMode) }
    case "probe":
        guard args.count == 1 else { return usage(jsonMode) }
        return probeCommand(jsonMode)
    default:
        return usage(jsonMode)
    }
}

exit(runCLI(Array(CommandLine.arguments.dropFirst())))
