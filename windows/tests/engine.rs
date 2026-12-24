use soul_rest_core::engine::Engine;
use soul_rest_core::model::{
    Observation, PendingCommand, Phase, Settings, TodayStats, VideoBasis, VideoKind,
    ACTION_FINISH_BREAK, ACTION_PAUSE, ACTION_START_BREAK, CONTROL_COMMAND_MAX_AGE_MS,
    CONTROL_STATUS_APPLIED, CONTROL_STATUS_EXPIRED, CONTROL_STATUS_REJECTED,
};

const DATE: &str = "2026-12-23";

fn settings(work: u32, rest: u32, idle: u32) -> Settings {
    let mut settings = Settings::default();
    settings.work_minutes = work;
    settings.rest_minutes = rest;
    settings.idle_minutes = idle;
    settings
}

fn observation(input_age_ms: Option<u64>, video: VideoKind) -> Observation {
    Observation {
        input_age_ms,
        mouse_age_ms: input_age_ms,
        keyboard_age_ms: input_age_ms,
        video,
        video_app: None,
        video_basis: if video == VideoKind::Unavailable {
            VideoBasis::Unavailable
        } else {
            VideoBasis::MediaSession
        },
    }
}

fn active() -> Observation {
    observation(Some(0), VideoKind::None)
}

fn engine(settings: Settings, now_ms: i64) -> Engine {
    Engine::new(settings, TodayStats::default(), now_ms, DATE)
}

#[test]
fn active_focus_counts_down_and_becomes_due() {
    let mut engine = engine(settings(2, 1, 3), 0);
    let mut due = false;
    for second in 1..=120 {
        let effect = engine.tick(second * 1000, DATE, Some(&active()));
        if second < 120 {
            assert!(!effect.became_due);
        }
        due = effect.became_due;
    }
    assert!(due);
    assert_eq!(engine.phase, Phase::Due);
    assert_eq!(engine.remaining_ms, 0);
    assert_eq!(engine.today.focus_seconds, 120);
}

#[test]
fn idle_pauses_after_threshold_and_long_idle_counts_as_break() {
    let mut engine = engine(settings(5, 2, 1), 0);
    // 10 秒有输入；之后停止输入。暂停阈值 1 分钟，自动休息阈值 2 分钟。
    for second in 1..=10 {
        engine.tick(second * 1000, DATE, Some(&active()));
    }
    let mut became_idle_at = None;
    let mut auto_break_at = None;
    for second in 11..=150i64 {
        let no_input = observation(Some(((second - 10) * 1000) as u64), VideoKind::None);
        let effect = engine.tick(second * 1000, DATE, Some(&no_input));
        if engine.phase == Phase::Idle && became_idle_at.is_none() {
            became_idle_at = Some(second);
        }
        if effect.auto_break {
            auto_break_at = Some(second);
        }
    }
    assert_eq!(became_idle_at, Some(70));
    assert_eq!(auto_break_at, Some(130));
    assert_eq!(engine.phase, Phase::Idle);
    assert_eq!(engine.cycle_ms, 300_000);
    assert_eq!(engine.remaining_ms, 300_000);
    assert_eq!(engine.today.breaks, 1);
    let focus_before_return = engine.today.focus_seconds;
    // 继续离开不会重复记一次休息。
    for second in 151..=200i64 {
        let no_input = observation(Some(((second - 10) * 1000) as u64), VideoKind::None);
        engine.tick(second * 1000, DATE, Some(&no_input));
    }
    assert_eq!(engine.today.breaks, 1);
    assert_eq!(engine.today.focus_seconds, focus_before_return);
    // 回来以后自动回到专注，并从完整一轮重新计时。
    engine.tick(201_000, DATE, Some(&active()));
    assert_eq!(engine.phase, Phase::Focus);
    assert_eq!(engine.remaining_ms, 299_000);
    assert_eq!(engine.today.breaks, 1);
}

#[test]
fn video_counts_only_when_enabled() {
    let mut engine = engine(settings(5, 1, 1), 0);
    let no_input_with_video = observation(Some(600_000), VideoKind::Video);
    for second in 1..=70 {
        engine.tick(second * 1000, DATE, Some(&no_input_with_video));
    }
    assert_eq!(engine.phase, Phase::Focus);
    assert_eq!(engine.display_state(), soul_rest_core::model::DisplayState::Video);
    assert!(engine.today.focus_seconds >= 60);

    engine.settings.video_counts = false;
    let mut became_idle = false;
    for second in 71..=200 {
        engine.tick(second * 1000, DATE, Some(&no_input_with_video));
        if engine.phase == Phase::Idle {
            became_idle = true;
            break;
        }
    }
    assert!(became_idle);
    assert_eq!(engine.display_state(), soul_rest_core::model::DisplayState::Idle);
}

#[test]
fn break_lifecycle_and_skip_accounting() {
    let mut engine = engine(settings(15, 1, 3), 0);
    engine.start_break(0).unwrap();
    assert_eq!(engine.phase, Phase::Rest);
    for second in 1..=60 {
        let effect = engine.tick(second * 1000, DATE, None);
        if second < 60 {
            assert!(!effect.rest_completed);
        } else {
            assert!(effect.rest_completed);
        }
    }
    assert_eq!(engine.phase, Phase::Focus);
    assert_eq!(engine.today.breaks, 1);
    assert_eq!(engine.remaining_ms, 900_000);

    engine.start_break(60_000).unwrap();
    engine.finish_break(61_000, false).unwrap();
    assert_eq!(engine.today.breaks, 1);
    engine.start_break(62_000).unwrap();
    engine.finish_break(63_000, true).unwrap();
    assert_eq!(engine.today.breaks, 2);
    assert_eq!(engine.phase, Phase::Focus);
}

#[test]
fn start_break_while_resting_is_rejected_not_reported_applied() {
    let mut engine = engine(settings(15, 1, 3), 0);
    engine.start_break(0).unwrap();
    let remaining = engine.remaining_ms;
    assert!(engine.start_break(1_000).is_err());
    assert_eq!(engine.phase, Phase::Rest);
    assert_eq!(engine.remaining_ms, remaining);

    let results = engine.process_pending(
        &[PendingCommand {
            id: "rest".into(),
            action: ACTION_START_BREAK.into(),
            issued_at_ms: 1_000,
        }],
        1_000,
    );
    assert_eq!(results.len(), 1);
    assert_eq!(results[0].status, CONTROL_STATUS_REJECTED);
    assert_eq!(results[0].message, "当前已在休息中");
    assert_eq!(engine.phase, Phase::Rest);
}

#[test]
fn pause_resume_preserves_remaining_and_skip_sleep_gap() {
    let mut engine = engine(settings(2, 1, 3), 0);
    for second in 1..=5 {
        engine.tick(second * 1000, DATE, Some(&active()));
    }
    let before = engine.remaining_ms;
    engine.pause(6_000).unwrap();
    for second in 7..=20 {
        // 暂停期间即使有人活动也不倒计时、不采样。
        engine.tick(second * 1000, DATE, Some(&active()));
    }
    assert_eq!(engine.remaining_ms, before);
    engine.resume(21_000).unwrap();
    engine.tick(22_000, DATE, Some(&active()));
    assert_eq!(engine.remaining_ms, before - 1000);

    let before_gap = engine.remaining_ms;
    engine.tick(30_000, DATE, Some(&active())); // 间隔 8 秒，视为挂起/睡眠，不计时
    assert_eq!(engine.remaining_ms, before_gap);
}

#[test]
fn due_snooze_waits_five_minutes() {
    let mut engine = engine(settings(1, 1, 3), 0);
    let mut due = false;
    for second in 1..=60 {
        due = engine.tick(second * 1000, DATE, Some(&active())).became_due || due;
    }
    assert!(due);
    assert_eq!(engine.phase, Phase::Due);
    engine.snooze(61_000).unwrap();
    assert_eq!(engine.phase, Phase::Focus);
    assert!(engine.snoozed);
    assert_eq!(engine.cycle_ms, 300_000);
    assert_eq!(engine.remaining_ms, 300_000);
    engine.tick(62_000, DATE, Some(&active()));
    assert_eq!(engine.remaining_ms, 299_000);
}

#[test]
fn settings_validation_and_day_rollover() {
    let mut valid = Settings::default();
    assert!(valid.validate().is_ok());
    valid.rest_minutes = 0;
    assert!(valid.validate().is_err());
    let mut invalid = Settings::default();
    invalid.work_minutes = 121;
    assert!(invalid.validate().is_err());

    let mut engine = engine(settings(2, 1, 3), 0);
    engine.tick(1_000, DATE, Some(&active()));
    assert!(engine.today.focus_seconds > 0);
    engine.tick(2_000, "2026-12-24", Some(&active()));
    assert_eq!(engine.today.date, "2026-12-24");
    assert_eq!(engine.today.focus_seconds, 1);
    assert_eq!(engine.today.breaks, 0);
}

#[test]
fn pending_control_reports_applied_rejected_and_expired() {
    let now = 100_000;

    let mut applied_engine = engine(settings(15, 1, 3), now);
    let applied = applied_engine.process_pending(
        &[PendingCommand {
            id: "a".into(),
            action: ACTION_START_BREAK.into(),
            issued_at_ms: now,
        }],
        now,
    );
    assert_eq!(applied.len(), 1);
    assert_eq!(applied[0].id, "a");
    assert_eq!(applied[0].action, ACTION_START_BREAK);
    assert_eq!(applied[0].status, CONTROL_STATUS_APPLIED);
    assert_eq!(applied[0].completed_at_ms, now);
    assert_eq!(applied_engine.phase, Phase::Rest);

    let mut rejected_engine = engine(settings(15, 1, 3), now);
    let rejected = rejected_engine.process_pending(
        &[PendingCommand {
            id: "b".into(),
            action: ACTION_FINISH_BREAK.into(),
            issued_at_ms: now,
        }],
        now,
    );
    assert_eq!(rejected.len(), 1);
    assert_eq!(rejected[0].status, CONTROL_STATUS_REJECTED);
    assert!(!rejected[0].message.is_empty());
    assert_eq!(rejected_engine.phase, Phase::Focus);

    let expired = rejected_engine.process_pending(
        &[PendingCommand {
            id: "c".into(),
            action: ACTION_PAUSE.into(),
            issued_at_ms: now - CONTROL_COMMAND_MAX_AGE_MS - 1,
        }],
        now,
    );
    assert_eq!(expired.len(), 1);
    assert_eq!(expired[0].status, CONTROL_STATUS_EXPIRED);
    assert_eq!(rejected_engine.phase, Phase::Focus);

    let restarted = Engine::expire_pending(
        &[PendingCommand {
            id: "d".into(),
            action: ACTION_START_BREAK.into(),
            issued_at_ms: now,
        }],
        now,
        "应用已重启",
    );
    assert_eq!(restarted.len(), 1);
    assert_eq!(restarted[0].status, CONTROL_STATUS_EXPIRED);
    assert_eq!(restarted[0].message, "应用已重启");
    assert_eq!(rejected_engine.phase, Phase::Focus);
}
