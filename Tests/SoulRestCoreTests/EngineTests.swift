import XCTest
import SoulRestCore

final class EngineTests: XCTestCase {
    private let date = "2026-12-23"

    private func settings(work: Int = 45, rest: Int = 5, idle: Int = 3) -> Settings {
        Settings(workMinutes: work, restMinutes: rest, idleMinutes: idle)
    }

    private func observation(_ inputAge: Int64?, video: VideoKind = .none) -> Observation {
        Observation(
            inputAgeMs: inputAge,
            mouseAgeMs: inputAge,
            keyboardAgeMs: inputAge,
            video: video,
            videoApp: nil,
            videoBasis: video == .unavailable ? .unavailable : .fullscreenAudio
        )
    }

    private func active() -> Observation {
        observation(0)
    }

    private func makeEngine(_ settings: Settings, now: Int64) -> Engine {
        Engine(settings: settings, today: TodayStats(), nowMs: now, date: date)
    }

    func testActiveFocusCountsDownAndBecomesDue() {
        var engine = makeEngine(settings(work: 2, rest: 1, idle: 3), now: 0)
        var due = false
        for second in 1...120 {
            let effect = engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: active()
            )
            if second < 120 {
                XCTAssertFalse(effect.becameDue)
            }
            due = effect.becameDue
        }
        XCTAssertTrue(due)
        XCTAssertEqual(engine.phase, .due)
        XCTAssertEqual(engine.remainingMs, 0)
        XCTAssertEqual(engine.today.focusSeconds, 120)
    }

    func testIdlePausesAfterThresholdAndLongIdleCountsAsBreak() {
        var engine = makeEngine(settings(work: 5, rest: 2, idle: 1), now: 0)
        for second in 1...10 {
            engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: active()
            )
        }
        var becameIdleAt: Int?
        var autoBreakAt: Int?
        for second in 11...150 {
            let noInput = observation(Int64(second - 10) * 1000)
            let effect = engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: noInput
            )
            if engine.phase == .idle && becameIdleAt == nil {
                becameIdleAt = second
            }
            if effect.autoBreak {
                autoBreakAt = second
            }
        }
        XCTAssertEqual(becameIdleAt, 70)
        XCTAssertEqual(autoBreakAt, 130)
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertEqual(engine.cycleMs, 300_000)
        XCTAssertEqual(engine.remainingMs, 300_000)
        XCTAssertEqual(engine.today.breaks, 1)

        let focusBeforeReturn = engine.today.focusSeconds
        for second in 151...200 {
            let noInput = observation(Int64(second - 10) * 1000)
            engine.tick(nowMs: Int64(second) * 1000, date: date, observation: noInput)
        }
        XCTAssertEqual(engine.today.breaks, 1)
        XCTAssertEqual(engine.today.focusSeconds, focusBeforeReturn)

        engine.tick(nowMs: 201_000, date: date, observation: active())
        XCTAssertEqual(engine.phase, .focus)
        XCTAssertEqual(engine.remainingMs, 299_000)
        XCTAssertEqual(engine.today.breaks, 1)
    }

    func testVideoCountsOnlyWhenEnabled() {
        var engine = makeEngine(settings(work: 5, rest: 1, idle: 1), now: 0)
        let noInputWithVideo = observation(600_000, video: .video)
        for second in 1...70 {
            engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: noInputWithVideo
            )
        }
        XCTAssertEqual(engine.phase, .focus)
        XCTAssertEqual(engine.displayState(), .video)
        XCTAssertGreaterThanOrEqual(engine.today.focusSeconds, 60)

        engine.settings.videoCounts = false
        var becameIdle = false
        for second in 71...200 {
            engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: noInputWithVideo
            )
            if engine.phase == .idle {
                becameIdle = true
                break
            }
        }
        XCTAssertTrue(becameIdle)
        XCTAssertEqual(engine.displayState(), .idle)
    }

    func testBreakLifecycleAndSkipAccounting() throws {
        var engine = makeEngine(settings(work: 15, rest: 1, idle: 3), now: 0)
        try engine.startBreak(nowMs: 0)
        XCTAssertEqual(engine.phase, .rest)
        for second in 1...60 {
            let effect = engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: nil
            )
            if second < 60 {
                XCTAssertFalse(effect.restCompleted)
            } else {
                XCTAssertTrue(effect.restCompleted)
            }
        }
        XCTAssertEqual(engine.phase, .focus)
        XCTAssertEqual(engine.today.breaks, 1)
        XCTAssertEqual(engine.remainingMs, 900_000)

        try engine.startBreak(nowMs: 60_000)
        try engine.finishBreak(nowMs: 61_000, completed: false)
        XCTAssertEqual(engine.today.breaks, 1)
        try engine.startBreak(nowMs: 62_000)
        try engine.finishBreak(nowMs: 63_000, completed: true)
        XCTAssertEqual(engine.today.breaks, 2)
        XCTAssertEqual(engine.phase, .focus)
    }

    func testStartBreakWhileRestingIsRejectedNotReportedApplied() throws {
        var engine = makeEngine(settings(work: 15, rest: 1, idle: 3), now: 0)
        try engine.startBreak(nowMs: 0)
        let remaining = engine.remainingMs
        XCTAssertThrowsError(try engine.startBreak(nowMs: 1_000))
        XCTAssertEqual(engine.phase, .rest)
        XCTAssertEqual(engine.remainingMs, remaining)

        let results = engine.processPending(
            [
                PendingCommand(
                    id: "rest",
                    action: ServiceInfo.actionStartBreak,
                    issuedAtMs: 1_000
                ),
            ],
            nowMs: 1_000
        )
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].status, ServiceInfo.controlStatusRejected)
        XCTAssertEqual(results[0].message, "当前已在休息中")
        XCTAssertEqual(engine.phase, .rest)
    }

    func testPauseResumePreservesRemainingAndSkipsSleepGap() throws {
        var engine = makeEngine(settings(work: 2, rest: 1, idle: 3), now: 0)
        for second in 1...5 {
            engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: active()
            )
        }
        let before = engine.remainingMs
        try engine.pause(nowMs: 6_000)
        for second in 7...20 {
            engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: active()
            )
        }
        XCTAssertEqual(engine.remainingMs, before)
        try engine.resume(nowMs: 21_000)
        engine.tick(nowMs: 22_000, date: date, observation: active())
        XCTAssertEqual(engine.remainingMs, before - 1000)

        let beforeGap = engine.remainingMs
        engine.tick(nowMs: 30_000, date: date, observation: active())
        XCTAssertEqual(engine.remainingMs, beforeGap)
    }

    func testDueSnoozeWaitsFiveMinutes() throws {
        var engine = makeEngine(settings(work: 1, rest: 1, idle: 3), now: 0)
        var due = false
        for second in 1...60 {
            let effect = engine.tick(
                nowMs: Int64(second) * 1000,
                date: date,
                observation: active()
            )
            due = effect.becameDue || due
        }
        XCTAssertTrue(due)
        XCTAssertEqual(engine.phase, .due)
        try engine.snooze(nowMs: 61_000)
        XCTAssertEqual(engine.phase, .focus)
        XCTAssertTrue(engine.snoozed)
        XCTAssertEqual(engine.cycleMs, 300_000)
        XCTAssertEqual(engine.remainingMs, 300_000)
        engine.tick(nowMs: 62_000, date: date, observation: active())
        XCTAssertEqual(engine.remainingMs, 299_000)
    }

    func testSettingsValidationAndDayRollover() {
        var valid = Settings()
        XCTAssertNoThrow(try valid.validate())
        valid.restMinutes = 0
        XCTAssertThrowsError(try valid.validate())
        var invalid = Settings()
        invalid.workMinutes = 121
        XCTAssertThrowsError(try invalid.validate())

        var engine = makeEngine(settings(work: 2, rest: 1, idle: 3), now: 0)
        engine.tick(nowMs: 1_000, date: date, observation: active())
        XCTAssertGreaterThan(engine.today.focusSeconds, 0)
        engine.tick(nowMs: 2_000, date: "2026-12-24", observation: active())
        XCTAssertEqual(engine.today.date, "2026-12-24")
        XCTAssertEqual(engine.today.focusSeconds, 1)
        XCTAssertEqual(engine.today.breaks, 0)
    }

    func testPendingControlReportsAppliedRejectedAndExpired() {
        let now: Int64 = 100_000

        var appliedEngine = makeEngine(settings(work: 15, rest: 1, idle: 3), now: now)
        let applied = appliedEngine.processPending(
            [
                PendingCommand(
                    id: "a",
                    action: ServiceInfo.actionStartBreak,
                    issuedAtMs: now
                ),
            ],
            nowMs: now
        )
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(applied[0].id, "a")
        XCTAssertEqual(applied[0].action, ServiceInfo.actionStartBreak)
        XCTAssertEqual(applied[0].status, ServiceInfo.controlStatusApplied)
        XCTAssertEqual(applied[0].completedAtMs, now)
        XCTAssertEqual(appliedEngine.phase, .rest)

        var rejectedEngine = makeEngine(settings(work: 15, rest: 1, idle: 3), now: now)
        let rejected = rejectedEngine.processPending(
            [
                PendingCommand(
                    id: "b",
                    action: ServiceInfo.actionFinishBreak,
                    issuedAtMs: now
                ),
            ],
            nowMs: now
        )
        XCTAssertEqual(rejected.count, 1)
        XCTAssertEqual(rejected[0].status, ServiceInfo.controlStatusRejected)
        XCTAssertFalse(rejected[0].message.isEmpty)
        XCTAssertEqual(rejectedEngine.phase, .focus)

        let expired = rejectedEngine.processPending(
            [
                PendingCommand(
                    id: "c",
                    action: ServiceInfo.actionPause,
                    issuedAtMs: now - ServiceInfo.controlCommandMaxAgeMs - 1
                ),
            ],
            nowMs: now
        )
        XCTAssertEqual(expired.count, 1)
        XCTAssertEqual(expired[0].status, ServiceInfo.controlStatusExpired)
        XCTAssertEqual(rejectedEngine.phase, .focus)

        let restarted = Engine.expirePending(
            [
                PendingCommand(
                    id: "d",
                    action: ServiceInfo.actionStartBreak,
                    issuedAtMs: now
                ),
            ],
            nowMs: now,
            message: "应用已重启"
        )
        XCTAssertEqual(restarted.count, 1)
        XCTAssertEqual(restarted[0].status, ServiceInfo.controlStatusExpired)
        XCTAssertEqual(restarted[0].message, "应用已重启")
    }
}
