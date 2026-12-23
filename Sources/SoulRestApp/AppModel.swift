import AppKit
import Combine
import Foundation
import ServiceManagement
import SoulRestCore

struct WindowVisibility: Equatable {
    var due = false
    var compactRest = false
    var breakOverlay = false
}

enum SettingKind {
    case work
    case rest
    case idle
}

enum SettingToggle {
    case videoCounts
    case idleAutoBreak
    case remind
    case overlay
    case sound
    case autostart
}

@MainActor
final class SoulRestModel: ObservableObject {
    @Published private(set) var report: StatusReport?
    @Published var toast: String?

    var onReport: ((StatusReport?) -> Void)?
    var onVisibility: ((WindowVisibility) -> Void)?

    private let store: StateStore
    private var engine: Engine
    private let monitor = Monitor()
    private var timerTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var lastPhase: Phase?
    private var noticeDismissed = false
    private var popoverVisible = false
    private var started = false
    /// 新进程的第一个 tick 丢弃上一进程遗留的 pending，避免重启后执行旧指令。
    private var cleanupPendingOnFirstTick = true

    init(store: StateStore? = nil) throws {
        let resolvedStore: StateStore
        if let store {
            resolvedStore = store
        } else {
            resolvedStore = try StateStore()
        }
        let state = try resolvedStore.read()
        self.store = resolvedStore
        self.engine = Engine(
            settings: state.settings,
            today: state.today,
            nowMs: nowMs(),
            date: localDate()
        )
        let now = nowMs()
        self.report = StatusReport(
            state: self.engine.toState(nowMs: now),
            nowMs: now
        )
    }

    func start() {
        guard !started else { return }
        started = true
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { break }
                self.tick()
            }
        }
        tick()
    }

    func stop() {
        started = false
        timerTask?.cancel()
        timerTask = nil
        do {
            _ = try store.update { state in
                state.heartbeatMs = 0
            }
        } catch {
            // 退出路径不再弹出错误；CLI 会在心跳过期后自动看到未运行。
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        popoverVisible = visible
        reconcile()
    }

    func dismissDueNotice() {
        guard report?.phase == .due else { return }
        noticeDismissed = true
        reconcile()
    }

    func control(_ action: String) {
        // 先同步状态文件里的设置，再在同一个文件锁内应用并立即写回：
        // 让 CLI 预检看到的阶段与 GUI 实际操作一致。
        var engineCopy = engine
        do {
            try store.update { state in
                let now = nowMs()
                engineCopy.replaceSettings(state.settings)
                try engineCopy.applyControl(action, nowMs: now)
                state.heartbeatMs = now
                state.settings = engineCopy.settings
                state.phase = engineCopy.phase
                state.remainingMs = engineCopy.remainingMs
                state.cycleMs = engineCopy.cycleMs
                state.snoozed = engineCopy.snoozed
                state.signals = engineCopy.signals
                state.today = engineCopy.today
            }
            engine = engineCopy
            publish()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func adjust(_ kind: SettingKind, by delta: Int) {
        guard let settings = report?.settings else { return }
        let current: Int
        let minimum: Int
        let maximum: Int
        let step: Int
        let patch: (Int) -> SettingsPatch
        switch kind {
        case .work:
            current = settings.workMinutes
            minimum = ServiceInfo.workMin
            maximum = ServiceInfo.workMax
            step = 5
            patch = { SettingsPatch(workMinutes: $0) }
        case .rest:
            current = settings.restMinutes
            minimum = ServiceInfo.restMin
            maximum = ServiceInfo.restMax
            step = 1
            patch = { SettingsPatch(restMinutes: $0) }
        case .idle:
            current = settings.idleMinutes
            minimum = ServiceInfo.idleMin
            maximum = ServiceInfo.idleMax
            step = 1
            patch = { SettingsPatch(idleMinutes: $0) }
        }
        let next = min(maximum, max(minimum, current + delta * step))
        guard next != current else { return }
        setPatch(patch(next))
    }

    func setToggle(_ toggle: SettingToggle, _ value: Bool) {
        switch toggle {
        case .videoCounts: setPatch(SettingsPatch(videoCounts: value))
        case .idleAutoBreak: setPatch(SettingsPatch(idleAutoBreak: value))
        case .remind: setPatch(SettingsPatch(remind: value))
        case .overlay: setPatch(SettingsPatch(overlay: value))
        case .sound: setPatch(SettingsPatch(sound: value))
        case .autostart: setAutostart(value)
        }
    }

    // MARK: - 状态机

    private func tick() {
        var engineCopy = engine
        let monitorCopy = monitor
        let storeCopy = store
        let isFirstTick = cleanupPendingOnFirstTick
        let effect: TickEffect
        do {
            effect = try storeCopy.update { state in
                // 拿到状态文件锁之后再取时间，避免等锁时已经超时的指令被当成新鲜指令执行。
                let now = nowMs()
                let date = localDate()
                engineCopy.replaceSettings(state.settings)
                let pending = state.pending
                state.pending.removeAll()
                let results: [ControlResult]
                if isFirstTick {
                    results = Engine.expirePending(
                        pending,
                        nowMs: now,
                        message: "应用已重启，上一进程遗留的控制指令未执行"
                    )
                } else {
                    results = engineCopy.processPending(pending, nowMs: now)
                }
                state.controlResults.append(contentsOf: results)
                state.pruneControlResults(nowMs: now)
                let observation: Observation?
                switch engineCopy.phase {
                case .focus, .idle, .due:
                    observation = monitorCopy.sample()
                case .rest, .paused:
                    observation = nil
                }
                let effect = engineCopy.tick(
                    nowMs: now,
                    date: date,
                    observation: observation
                )
                state.heartbeatMs = now
                state.settings = engineCopy.settings
                state.phase = engineCopy.phase
                state.remainingMs = engineCopy.remainingMs
                state.cycleMs = engineCopy.cycleMs
                state.snoozed = engineCopy.snoozed
                state.signals = engineCopy.signals
                state.today = engineCopy.today
                return effect
            }
        } catch {
            showToast("写入状态失败：\(error.localizedDescription)")
            return
        }
        cleanupPendingOnFirstTick = false
        engine = engineCopy
        if effect.becameDue && engineCopy.settings.remind && engineCopy.settings.sound {
            NSSound.beep()
        }
        publish()
    }

    private func publish() {
        let now = nowMs()
        let next = StatusReport(
            state: engine.toState(nowMs: now),
            nowMs: now
        )
        report = next
        onReport?(next)
        reconcile()
    }

    private func reconcile() {
        guard let report else {
            onVisibility?(WindowVisibility())
            return
        }
        if lastPhase != report.phase {
            if report.phase == .due {
                noticeDismissed = false
            }
            lastPhase = report.phase
        }
        let resting = report.phase == .rest
        let due = report.phase == .due
            && report.settings.remind
            && !noticeDismissed
            && !popoverVisible
        let compactRest = resting && !report.settings.overlay
        let breakOverlay = resting && report.settings.overlay
        onVisibility?(WindowVisibility(
            due: due,
            compactRest: compactRest,
            breakOverlay: breakOverlay
        ))
    }

    // MARK: - 设置

    private func setPatch(_ patch: SettingsPatch) {
        do {
            let settings = try store.update { state in
                try state.settings.apply(patch)
                return state.settings
            }
            engine.replaceSettings(settings)
            publish()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    private func setAutostart(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled {
                    try service.register()
                }
            } else if service.status != .notRegistered && service.status != .notFound {
                try service.unregister()
            }
            let active = service.status == .enabled
            let settings = try store.update { state in
                state.settings.autostart = active
                return state.settings
            }
            engine.replaceSettings(settings)
            publish()
            if enabled && !active {
                showToast("已请求登录时启动；请在系统设置 → 通用 → 登录项中允许")
            }
        } catch {
            showToast("登录时启动设置失败：\(error.localizedDescription)")
            publish()
        }
    }

    private func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.toast == message {
                self.toast = nil
            }
        }
    }
}
