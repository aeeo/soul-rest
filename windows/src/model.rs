//! 两端共享的数据契约：字段名、枚举值与校验规则必须与 Swift 实现一致。

use serde::{Deserialize, Serialize};

pub const APP_ID: &str = "space.soul.rest";
pub const APP_NAME: &str = "灵魂小憩";
pub const VERSION: &str = env!("SOUL_REST_VERSION");
pub const STATE_VERSION: u32 = 1;

/// 心跳超过这个时间没有更新，就认为 GUI 不在运行。
pub const HEARTBEAT_STALE_MS: i64 = 15_000;
pub const SNOOZE_MS: i64 = 5 * 60 * 1000;

/// CLI/MCP 写入 pending 后等待 GUI 处理的上限。GUI 只执行不超过 2 秒的指令，
/// 避免 CLI 已经报超时后动作又迟到生效。
pub const CONTROL_TIMEOUT_MS: i64 = 2_500;
pub const CONTROL_COMMAND_MAX_AGE_MS: i64 = 2_000;
/// 处理结果保留给 CLI 轮询的时长与最多条数。
pub const CONTROL_RESULT_TTL_MS: i64 = 60_000;
pub const CONTROL_RESULT_LIMIT: usize = 32;
pub const CONTROL_STATUS_APPLIED: &str = "applied";
pub const CONTROL_STATUS_REJECTED: &str = "rejected";
pub const CONTROL_STATUS_EXPIRED: &str = "expired";

pub const WORK_MIN: u32 = 15;
pub const WORK_MAX: u32 = 120;
pub const REST_MIN: u32 = 1;
pub const REST_MAX: u32 = 30;
pub const IDLE_MIN: u32 = 1;
pub const IDLE_MAX: u32 = 15;

pub const ACTION_START_BREAK: &str = "start-break";
pub const ACTION_FINISH_BREAK: &str = "finish-break";
pub const ACTION_SKIP_BREAK: &str = "skip-break";
pub const ACTION_SNOOZE: &str = "snooze";
pub const ACTION_PAUSE: &str = "pause";
pub const ACTION_RESUME: &str = "resume";
pub const ACTIONS: [&str; 6] = [
    ACTION_START_BREAK,
    ACTION_FINISH_BREAK,
    ACTION_SKIP_BREAK,
    ACTION_SNOOZE,
    ACTION_PAUSE,
    ACTION_RESUME,
];

pub fn platform_name() -> &'static str {
    if cfg!(target_os = "windows") {
        "windows"
    } else if cfg!(target_os = "macos") {
        "macos"
    } else {
        "unknown"
    }
}

pub fn now_ms() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn local_date() -> String {
    chrono::Local::now().format("%Y-%m-%d").to_string()
}

pub fn is_valid_action(action: &str) -> bool {
    ACTIONS.contains(&action)
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    pub work_minutes: u32,
    pub rest_minutes: u32,
    pub idle_minutes: u32,
    pub video_counts: bool,
    pub idle_auto_break: bool,
    pub remind: bool,
    pub overlay: bool,
    pub sound: bool,
    pub autostart: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            work_minutes: 45,
            rest_minutes: 5,
            idle_minutes: 3,
            video_counts: true,
            idle_auto_break: true,
            remind: true,
            overlay: true,
            sound: true,
            autostart: false,
        }
    }
}

impl Settings {
    /// 从文件读到的异常值尽量收敛到合法范围，而不是让应用起不来。
    pub fn sanitize(&mut self) {
        self.work_minutes = self.work_minutes.clamp(WORK_MIN, WORK_MAX);
        self.rest_minutes = self.rest_minutes.clamp(REST_MIN, REST_MAX);
        self.idle_minutes = self.idle_minutes.clamp(IDLE_MIN, IDLE_MAX);
    }

    pub fn validate(&self) -> Result<(), String> {
        if !(WORK_MIN..=WORK_MAX).contains(&self.work_minutes) {
            return Err(format!(
                "workMinutes 必须在 {WORK_MIN}–{WORK_MAX} 之间"
            ));
        }
        if !(REST_MIN..=REST_MAX).contains(&self.rest_minutes) {
            return Err(format!("restMinutes 必须在 {REST_MIN}–{REST_MAX} 之间"));
        }
        if !(IDLE_MIN..=IDLE_MAX).contains(&self.idle_minutes) {
            return Err(format!("idleMinutes 必须在 {IDLE_MIN}–{IDLE_MAX} 之间"));
        }
        Ok(())
    }

    pub fn apply_patch(&mut self, patch: &SettingsPatch) -> Result<(), String> {
        let mut next = self.clone();
        if let Some(value) = patch.work_minutes {
            next.work_minutes = value;
        }
        if let Some(value) = patch.rest_minutes {
            next.rest_minutes = value;
        }
        if let Some(value) = patch.idle_minutes {
            next.idle_minutes = value;
        }
        if let Some(value) = patch.video_counts {
            next.video_counts = value;
        }
        if let Some(value) = patch.idle_auto_break {
            next.idle_auto_break = value;
        }
        if let Some(value) = patch.remind {
            next.remind = value;
        }
        if let Some(value) = patch.overlay {
            next.overlay = value;
        }
        if let Some(value) = patch.sound {
            next.sound = value;
        }
        next.validate()?;
        *self = next;
        Ok(())
    }
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SettingsPatch {
    pub work_minutes: Option<u32>,
    pub rest_minutes: Option<u32>,
    pub idle_minutes: Option<u32>,
    pub video_counts: Option<bool>,
    pub idle_auto_break: Option<bool>,
    pub remind: Option<bool>,
    pub overlay: Option<bool>,
    pub sound: Option<bool>,
}

impl SettingsPatch {
    pub fn is_empty(&self) -> bool {
        self.work_minutes.is_none()
            && self.rest_minutes.is_none()
            && self.idle_minutes.is_none()
            && self.video_counts.is_none()
            && self.idle_auto_break.is_none()
            && self.remind.is_none()
            && self.overlay.is_none()
            && self.sound.is_none()
    }
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Phase {
    Focus,
    Idle,
    Due,
    Rest,
    Paused,
}

impl Default for Phase {
    fn default() -> Self {
        Self::Focus
    }
}

impl Phase {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Focus => "focus",
            Self::Idle => "idle",
            Self::Due => "due",
            Self::Rest => "rest",
            Self::Paused => "paused",
        }
    }
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum VideoKind {
    None,
    Video,
    Music,
    Unknown,
    Unavailable,
}

impl Default for VideoKind {
    fn default() -> Self {
        Self::None
    }
}

impl VideoKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Video => "video",
            Self::Music => "music",
            Self::Unknown => "unknown",
            Self::Unavailable => "unavailable",
        }
    }
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum VideoBasis {
    None,
    MediaSession,
    FullscreenAudio,
    Unavailable,
}

impl Default for VideoBasis {
    fn default() -> Self {
        Self::None
    }
}

impl VideoBasis {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::MediaSession => "mediaSession",
            Self::FullscreenAudio => "fullscreenAudio",
            Self::Unavailable => "unavailable",
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", default)]
pub struct Signals {
    pub mouse_age_ms: Option<u64>,
    pub keyboard_age_ms: Option<u64>,
    pub video: VideoKind,
    pub video_app: Option<String>,
    pub video_basis: VideoBasis,
}

/// 平台监测的一帧输入；`input_age_ms` 是任意键鼠输入的最近年龄。
#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Observation {
    pub input_age_ms: Option<u64>,
    pub mouse_age_ms: Option<u64>,
    pub keyboard_age_ms: Option<u64>,
    pub video: VideoKind,
    pub video_app: Option<String>,
    pub video_basis: VideoBasis,
}

impl Observation {
    pub fn unavailable() -> Self {
        Self {
            input_age_ms: None,
            mouse_age_ms: None,
            keyboard_age_ms: None,
            video: VideoKind::Unavailable,
            video_app: None,
            video_basis: VideoBasis::Unavailable,
        }
    }
}

impl Default for Signals {
    fn default() -> Self {
        Self {
            mouse_age_ms: None,
            keyboard_age_ms: None,
            video: VideoKind::None,
            video_app: None,
            video_basis: VideoBasis::None,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", default)]
pub struct TodayStats {
    pub date: String,
    pub focus_seconds: u64,
    pub breaks: u32,
}

impl Default for TodayStats {
    fn default() -> Self {
        Self {
            date: String::new(),
            focus_seconds: 0,
            breaks: 0,
        }
    }
}

impl TodayStats {
    pub fn for_date(date: &str) -> Self {
        Self {
            date: date.to_string(),
            focus_seconds: 0,
            breaks: 0,
        }
    }

    pub fn ensure_date(&mut self, date: &str) {
        if self.date != date {
            self.date = date.to_string();
            self.focus_seconds = 0;
            self.breaks = 0;
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", default)]
pub struct PendingCommand {
    pub id: String,
    pub action: String,
    pub issued_at_ms: i64,
}

impl Default for PendingCommand {
    fn default() -> Self {
        Self {
            id: String::new(),
            action: String::new(),
            issued_at_ms: 0,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", default)]
pub struct ControlResult {
    pub id: String,
    pub action: String,
    pub status: String,
    pub message: String,
    pub completed_at_ms: i64,
}

impl Default for ControlResult {
    fn default() -> Self {
        Self {
            id: String::new(),
            action: String::new(),
            status: String::new(),
            message: String::new(),
            completed_at_ms: 0,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct StateFile {
    pub version: u32,
    pub revision: u64,
    /// GUI 最近一次存活时间；0 表示已主动停掉心跳。CLI 以它判断应用是否在运行。
    pub heartbeat_ms: i64,
    pub settings: Settings,
    pub phase: Phase,
    pub remaining_ms: i64,
    pub cycle_ms: i64,
    pub snoozed: bool,
    pub pending: Vec<PendingCommand>,
    pub control_results: Vec<ControlResult>,
    pub signals: Signals,
    pub today: TodayStats,
}

impl Default for StateFile {
    fn default() -> Self {
        Self {
            version: STATE_VERSION,
            revision: 0,
            heartbeat_ms: 0,
            settings: Settings::default(),
            phase: Phase::Focus,
            remaining_ms: 0,
            cycle_ms: 0,
            snoozed: false,
            pending: Vec::new(),
            control_results: Vec::new(),
            signals: Signals::default(),
            today: TodayStats::for_date(&local_date()),
        }
    }
}

impl StateFile {
    pub fn running(&self, now_ms: i64) -> bool {
        if self.heartbeat_ms <= 0 {
            return false;
        }
        let age = now_ms - self.heartbeat_ms;
        // 时钟回拨几秒内仍按运行处理；更离谱的时间差按未运行。
        age > -5_000 && age <= HEARTBEAT_STALE_MS
    }

    pub fn heartbeat_age_ms(&self, now_ms: i64) -> Option<i64> {
        if self.heartbeat_ms <= 0 {
            return None;
        }
        Some((now_ms - self.heartbeat_ms).max(0))
    }

    pub fn display_state(&self, now_ms: i64) -> DisplayState {
        if !self.running(now_ms) {
            return DisplayState::Stopped;
        }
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

    pub fn sanitize(&mut self) {
        self.version = STATE_VERSION;
        self.settings.sanitize();
        if self.remaining_ms < 0 {
            self.remaining_ms = 0;
        }
        if self.cycle_ms < 0 {
            self.cycle_ms = 0;
        }
        self.pending.retain(|command| is_valid_action(&command.action));
        self.control_results.retain(|result| {
            is_valid_action(&result.action)
                && matches!(
                    result.status.as_str(),
                    CONTROL_STATUS_APPLIED | CONTROL_STATUS_REJECTED | CONTROL_STATUS_EXPIRED
                )
        });
    }

    /// 只保留最近一小段时间的 CLI 控制结果；结果供 CLI 在一次控制调用内轮询。
    pub fn prune_control_results(&mut self, now_ms: i64) {
        let cutoff = now_ms.saturating_sub(CONTROL_RESULT_TTL_MS);
        self.control_results
            .retain(|result| result.completed_at_ms >= cutoff);
        if self.control_results.len() > CONTROL_RESULT_LIMIT {
            let excess = self.control_results.len() - CONTROL_RESULT_LIMIT;
            self.control_results.drain(0..excess);
        }
    }
}

#[derive(Clone, Copy, Debug, Serialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum DisplayState {
    Focus,
    Video,
    Idle,
    Due,
    Rest,
    Paused,
    Stopped,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StatusReport {
    pub version: u32,
    pub app: &'static str,
    pub platform: &'static str,
    pub app_version: &'static str,
    pub running: bool,
    pub heartbeat_age_ms: Option<i64>,
    pub phase: Phase,
    pub display_state: DisplayState,
    pub remaining_ms: i64,
    pub cycle_ms: i64,
    pub snoozed: bool,
    pub settings: Settings,
    pub signals: Signals,
    pub today: TodayStats,
}

impl StatusReport {
    pub fn from_state(state: &StateFile, now_ms: i64) -> Self {
        Self {
            version: STATE_VERSION,
            app: APP_ID,
            platform: platform_name(),
            app_version: VERSION,
            running: state.running(now_ms),
            heartbeat_age_ms: state.heartbeat_age_ms(now_ms),
            phase: state.phase,
            display_state: state.display_state(now_ms),
            remaining_ms: state.remaining_ms,
            cycle_ms: state.cycle_ms,
            snoozed: state.snoozed,
            settings: state.settings.clone(),
            signals: state.signals.clone(),
            today: state.today.clone(),
        }
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConfigReport {
    pub version: u32,
    pub settings: Settings,
}

impl ConfigReport {
    pub fn new(settings: &Settings) -> Self {
        Self {
            version: STATE_VERSION,
            settings: settings.clone(),
        }
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct ErrorDetail {
    pub code: String,
    pub message: String,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ErrorReport {
    pub version: u32,
    pub error: ErrorDetail,
}

impl ErrorReport {
    pub fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            version: STATE_VERSION,
            error: ErrorDetail {
                code: code.to_string(),
                message: message.into(),
            },
        }
    }
}
