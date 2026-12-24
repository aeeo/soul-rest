//! 纯状态机：不依赖系统时钟实现，也不访问系统 API，方便单元测试。
//! 运行时（`app` 与 CLI 的 GUI 对端）负责喂入平台观测并把结果写入共享状态文件。

use crate::model::{
    is_valid_action, ControlResult, DisplayState, Observation, PendingCommand, Phase, Settings,
    Signals, StateFile, TodayStats, VideoBasis, VideoKind, CONTROL_COMMAND_MAX_AGE_MS,
    CONTROL_STATUS_APPLIED, CONTROL_STATUS_EXPIRED, CONTROL_STATUS_REJECTED, SNOOZE_MS,
    STATE_VERSION,
    ACTION_FINISH_BREAK, ACTION_PAUSE, ACTION_RESUME, ACTION_SKIP_BREAK, ACTION_SNOOZE,
    ACTION_START_BREAK,
};

/// 一次 tick 间隔超过它（例如系统睡眠、进程被挂起）就不计入任何倒计时。
pub const MAX_TICK_GAP_MS: i64 = 5_000;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TickEffect {
    pub became_due: bool,
    pub rest_completed: bool,
    pub auto_break: bool,
    pub phase_changed: bool,
}

pub struct Engine {
    pub settings: Settings,
    pub phase: Phase,
    pub remaining_ms: i64,
    pub cycle_ms: i64,
    pub snoozed: bool,
    pub today: TodayStats,
    pub signals: Signals,
    last_tick_ms: Option<i64>,
    last_active_ms: i64,
    idle_credited: bool,
}

impl Engine {
    pub fn new(settings: Settings, mut today: TodayStats, now_ms: i64, date: &str) -> Self {
        today.ensure_date(date);
        let cycle_ms = i64::from(settings.work_minutes) * 60_000;
        Self {
            settings,
            phase: Phase::Focus,
            remaining_ms: cycle_ms,
            cycle_ms,
            snoozed: false,
            today,
            signals: Signals::default(),
            last_tick_ms: Some(now_ms),
            last_active_ms: now_ms,
            idle_credited: false,
        }
    }

    pub fn display_state(&self) -> DisplayState {
        if self.phase == Phase::Focus
            && self.signals.video == VideoKind::Video
            && self.settings.video_counts
        {
            return DisplayState::Video;
        }
        match self.phase {
            Phase::Focus => DisplayState::Focus,
            Phase::Idle => DisplayState::Idle,
            Phase::Due => DisplayState::Due,
            Phase::Rest => DisplayState::Rest,
            Phase::Paused => DisplayState::Paused,
        }
    }

    /// 把当前状态机写入一个待持久化的 StateFile 形状（revision 由存储层维护）。
    pub fn to_state(&self, now_ms: i64) -> StateFile {
        StateFile {
            version: STATE_VERSION,
            revision: 0,
            heartbeat_ms: now_ms,
            settings: self.settings.clone(),
            phase: self.phase,
            remaining_ms: self.remaining_ms,
            cycle_ms: self.cycle_ms,
            snoozed: self.snoozed,
            pending: Vec::new(),
            control_results: Vec::new(),
            signals: self.signals.clone(),
            today: self.today.clone(),
        }
    }

    /// 把共享状态文件里的设置合并进来。调用方决定哪些字段对外可见。
    pub fn replace_settings(&mut self, settings: Settings) {
        self.settings = settings;
    }

    fn clear_signals(&mut self) {
        self.signals = Signals {
            mouse_age_ms: None,
            keyboard_age_ms: None,
            video: VideoKind::Unavailable,
            video_app: None,
            video_basis: VideoBasis::Unavailable,
        };
    }

    fn update_signals(&mut self, observation: &Observation) {
        self.signals = Signals {
            mouse_age_ms: observation.mouse_age_ms,
            keyboard_age_ms: observation.keyboard_age_ms,
            video: observation.video,
            video_app: observation.video_app.clone(),
            video_basis: observation.video_basis,
        };
    }

    fn enter_focus_after_rest(&mut self, now_ms: i64) {
        self.phase = Phase::Focus;
        self.cycle_ms = i64::from(self.settings.work_minutes) * 60_000;
        self.remaining_ms = self.cycle_ms;
        self.snoozed = false;
        self.idle_credited = false;
        self.last_active_ms = now_ms;
        self.clear_signals();
    }

    fn enter_rest(&mut self, now_ms: i64) {
        self.phase = Phase::Rest;
        self.cycle_ms = i64::from(self.settings.rest_minutes) * 60_000;
        self.remaining_ms = self.cycle_ms;
        self.snoozed = false;
        self.idle_credited = false;
        self.last_active_ms = now_ms;
        self.clear_signals();
    }

    pub fn tick(
        &mut self,
        now_ms: i64,
        date: &str,
        observation: Option<&Observation>,
    ) -> TickEffect {
        let before = self.phase;
        self.today.ensure_date(date);
        let raw_delta = self.last_tick_ms.map(|last| now_ms - last);
        self.last_tick_ms = Some(now_ms);
        let delta_ms = raw_delta
            .filter(|delta| *delta > 0 && *delta <= MAX_TICK_GAP_MS)
            .unwrap_or(0);
        let mut effect = TickEffect::default();

        match self.phase {
            Phase::Rest => {
                if delta_ms > 0 {
                    self.remaining_ms -= delta_ms;
                    if self.remaining_ms <= 0 {
                        self.remaining_ms = 0;
                        self.today.breaks = self.today.breaks.saturating_add(1);
                        self.enter_focus_after_rest(now_ms);
                        effect.rest_completed = true;
                    }
                }
                effect.phase_changed = before != self.phase;
                return effect;
            }
            Phase::Paused => {
                return effect;
            }
            Phase::Due => {
                if let Some(observation) = observation {
                    self.update_signals(observation);
                }
                return effect;
            }
            Phase::Focus | Phase::Idle => {}
        }

        let Some(observation) = observation else {
            return effect;
        };
        self.update_signals(observation);

        let idle_threshold_ms = i64::from(self.settings.idle_minutes) * 60_000;
        let video_counts_now =
            observation.video == VideoKind::Video && self.settings.video_counts;
        if video_counts_now {
            self.last_active_ms = now_ms;
        }
        if let Some(age) = observation.input_age_ms {
            let input_at = now_ms.saturating_sub(age.min(i64::MAX as u64) as i64);
            if input_at > self.last_active_ms {
                self.last_active_ms = input_at;
            }
        }
        if self.last_active_ms > now_ms {
            self.last_active_ms = now_ms;
        }

        let inactive_for = now_ms.saturating_sub(self.last_active_ms);
        if inactive_for < idle_threshold_ms {
            if self.phase == Phase::Idle {
                self.phase = Phase::Focus;
            }
            self.idle_credited = false;
        } else if self.phase == Phase::Focus {
            self.phase = Phase::Idle;
        }

        if self.phase == Phase::Idle && self.settings.idle_auto_break && !self.idle_credited {
            let rest_ms = i64::from(self.settings.rest_minutes) * 60_000;
            if inactive_for >= rest_ms {
                self.idle_credited = true;
                self.cycle_ms = i64::from(self.settings.work_minutes) * 60_000;
                self.remaining_ms = self.cycle_ms;
                self.today.breaks = self.today.breaks.saturating_add(1);
                effect.auto_break = true;
            }
        }

        if self.phase == Phase::Focus && delta_ms > 0 {
            self.remaining_ms -= delta_ms;
            self.today.focus_seconds = self
                .today
                .focus_seconds
                .saturating_add((delta_ms / 1000) as u64);
            if self.remaining_ms <= 0 {
                self.remaining_ms = 0;
                self.phase = Phase::Due;
                self.snoozed = false;
                effect.became_due = true;
            }
        }

        effect.phase_changed = before != self.phase;
        effect
    }

    pub fn start_break(&mut self, now_ms: i64) -> Result<(), String> {
        if self.phase == Phase::Rest {
            return Err("当前已在休息中".to_string());
        }
        self.enter_rest(now_ms);
        self.last_tick_ms = Some(now_ms);
        Ok(())
    }

    /// 结束休息。`completed` 为 false 表示跳过，不计入今日休息次数。
    pub fn finish_break(&mut self, now_ms: i64, completed: bool) -> Result<(), String> {
        if self.phase != Phase::Rest {
            return Err("当前不在休息中".to_string());
        }
        if completed {
            self.today.breaks = self.today.breaks.saturating_add(1);
        }
        self.enter_focus_after_rest(now_ms);
        self.last_tick_ms = Some(now_ms);
        Ok(())
    }

    pub fn snooze(&mut self, now_ms: i64) -> Result<(), String> {
        if self.phase != Phase::Due {
            return Err("只有到点提醒时可以稍后".to_string());
        }
        self.phase = Phase::Focus;
        self.cycle_ms = SNOOZE_MS;
        self.remaining_ms = SNOOZE_MS;
        self.snoozed = true;
        self.idle_credited = false;
        self.last_active_ms = now_ms;
        self.last_tick_ms = Some(now_ms);
        Ok(())
    }

    pub fn pause(&mut self, now_ms: i64) -> Result<(), String> {
        match self.phase {
            Phase::Focus | Phase::Idle => {
                self.phase = Phase::Paused;
                self.last_tick_ms = Some(now_ms);
                self.clear_signals();
                Ok(())
            }
            Phase::Paused => Ok(()),
            _ => Err("当前状态不能暂停提醒".to_string()),
        }
    }

    pub fn resume(&mut self, now_ms: i64) -> Result<(), String> {
        if !matches!(self.phase, Phase::Paused | Phase::Idle) {
            return Err("当前没有暂停或离开".to_string());
        }
        self.phase = Phase::Focus;
        self.idle_credited = false;
        self.last_active_ms = now_ms;
        self.last_tick_ms = Some(now_ms);
        Ok(())
    }

    pub fn apply_control(&mut self, action: &str, now_ms: i64) -> Result<(), String> {
        match action {
            ACTION_START_BREAK => self.start_break(now_ms),
            ACTION_FINISH_BREAK => self.finish_break(now_ms, true),
            ACTION_SKIP_BREAK => self.finish_break(now_ms, false),
            ACTION_SNOOZE => self.snooze(now_ms),
            ACTION_PAUSE => self.pause(now_ms),
            ACTION_RESUME => self.resume(now_ms),
            _ if is_valid_action(action) => Err(format!("未知动作：{action}")),
            _ => Err(format!("未知动作：{action}")),
        }
    }

    /// 处理 CLI 写入的控制指令，显式返回每条结果，由 GUI 写回状态文件给 CLI 轮询。
    /// 超过时限的请求只记为 expired，绝不执行。
    pub fn process_pending(
        &mut self,
        pending: &[PendingCommand],
        now_ms: i64,
    ) -> Vec<ControlResult> {
        pending
            .iter()
            .map(|command| {
                let expired = command.issued_at_ms <= 0
                    || now_ms
                        .checked_sub(command.issued_at_ms)
                        .map(|age| age > CONTROL_COMMAND_MAX_AGE_MS || age < -5_000)
                        .unwrap_or(true);
                if expired {
                    return Self::expired_result(
                        command,
                        now_ms,
                        "控制指令超过 2 秒未处理，已作废",
                    );
                }
                match self.apply_control(&command.action, now_ms) {
                    Ok(()) => ControlResult {
                        id: command.id.clone(),
                        action: command.action.clone(),
                        status: CONTROL_STATUS_APPLIED.to_string(),
                        message: String::new(),
                        completed_at_ms: now_ms,
                    },
                    Err(message) => ControlResult {
                        id: command.id.clone(),
                        action: command.action.clone(),
                        status: CONTROL_STATUS_REJECTED.to_string(),
                        message,
                        completed_at_ms: now_ms,
                    },
                }
            })
            .collect()
    }

    /// GUI 重启时丢弃上一进程遗留的 pending，并用 expired 结果告知仍在轮询的 CLI。
    pub fn expire_pending(
        pending: &[PendingCommand],
        now_ms: i64,
        message: &str,
    ) -> Vec<ControlResult> {
        pending
            .iter()
            .map(|command| Self::expired_result(command, now_ms, message))
            .collect()
    }

    fn expired_result(command: &PendingCommand, now_ms: i64, message: &str) -> ControlResult {
        ControlResult {
            id: command.id.clone(),
            action: command.action.clone(),
            status: CONTROL_STATUS_EXPIRED.to_string(),
            message: message.to_string(),
            completed_at_ms: now_ms,
        }
    }
}
