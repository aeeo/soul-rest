//! `soul-rest-cli` 的命令行实现。Swift 版必须保持同一套参数、退出码与 JSON 字段。

use std::thread;
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::model::{
    is_valid_action, now_ms, ConfigReport, ControlResult, ErrorReport, PendingCommand, Phase,
    SettingsPatch, StateFile, StatusReport, ACTION_FINISH_BREAK, ACTION_PAUSE, ACTION_RESUME,
    ACTION_SKIP_BREAK, ACTION_SNOOZE, ACTION_START_BREAK, CONTROL_STATUS_APPLIED,
    CONTROL_STATUS_EXPIRED, CONTROL_STATUS_REJECTED, CONTROL_TIMEOUT_MS, VERSION,
};
use crate::store::StateStore;

const EXIT_OTHER: i32 = 1;
const EXIT_USAGE: i32 = 2;
const EXIT_NOT_RUNNING: i32 = 3;
const EXIT_INVALID: i32 = 4;
const EXIT_TIMEOUT: i32 = 5;
const EXIT_REJECTED: i32 = 6;

const USAGE: &str = "用法：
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
配置只改同一份 state.json；登录时启动只能由应用设置界面修改。";

pub fn run() -> i32 {
    run_args(std::env::args().skip(1).collect())
}

pub fn run_args(raw_args: Vec<String>) -> i32 {
    let json_mode = raw_args.iter().any(|arg| arg == "--json");
    let args: Vec<String> = raw_args
        .into_iter()
        .filter(|arg| arg != "--json")
        .collect();
    if args.is_empty() {
        return usage(json_mode, None);
    }
    match args[0].as_str() {
        "--version" => {
            if args.len() > 1 {
                return usage(json_mode, None);
            }
            println!("{VERSION}");
            0
        }
        "--help" | "-h" | "help" => {
            println!("{USAGE}");
            0
        }
        "status" => {
            if args.len() > 1 {
                return usage(json_mode, None);
            }
            with_store(json_mode, |store| status_command(store, json_mode))
        }
        "config" => {
            if args.len() < 2 {
                return usage(json_mode, None);
            }
            match args[1].as_str() {
                "get" => {
                    if args.len() > 2 {
                        return usage(json_mode, None);
                    }
                    with_store(json_mode, |store| config_get(store, json_mode))
                }
                "set" => with_store(json_mode, |store| {
                    config_set(store, &args[2..], json_mode)
                }),
                _ => usage(json_mode, None),
            }
        }
        "control" => with_store(json_mode, |store| control(store, &args[1..], json_mode)),
        "probe" => {
            if args.len() > 1 {
                return usage(json_mode, None);
            }
            probe_command(json_mode)
        }
        _ => usage(json_mode, None),
    }
}

fn with_store(json_mode: bool, body: impl FnOnce(&StateStore) -> i32) -> i32 {
    match StateStore::open() {
        Ok(store) => body(&store),
        Err(message) => fail(json_mode, EXIT_OTHER, "store-open-failed", &message),
    }
}

fn usage(json_mode: bool, message: Option<&str>) -> i32 {
    if let Some(message) = message {
        return fail(json_mode, EXIT_USAGE, "bad-args", message);
    }
    if json_mode {
        return fail(json_mode, EXIT_USAGE, "bad-args", "缺少命令或参数不正确");
    } else {
        eprintln!("{USAGE}");
        EXIT_USAGE
    }
}

fn fail(json_mode: bool, code: i32, error_code: &str, message: &str) -> i32 {
    if json_mode {
        print_json(&ErrorReport::new(error_code, message));
    }
    eprintln!("[soul-rest-cli] {message}");
    code
}

fn print_json<T: Serialize>(value: &T) {
    match serde_json::to_string_pretty(value) {
        Ok(text) => println!("{text}"),
        Err(error) => eprintln!("[soul-rest-cli] JSON 编码失败：{error}"),
    }
}

fn duration_text(ms: i64) -> String {
    let total = (ms.max(0) + 500) / 1000;
    let minutes = total / 60;
    let seconds = total % 60;
    format!("{minutes:02}:{seconds:02}")
}

fn status_command(store: &StateStore, json_mode: bool) -> i32 {
    let state = match store.read() {
        Ok(state) => state,
        Err(message) => return fail(json_mode, EXIT_OTHER, "read-failed", &message),
    };
    let now = now_ms();
    let report = StatusReport::from_state(&state, now);
    if json_mode {
        print_json(&report);
    } else if report.running {
        println!(
            "应用在运行 · 状态 {} · 剩余 {}",
            display_label(&report),
            duration_text(report.remaining_ms)
        );
        println!(
            "今日专注 {} 秒 · 休息 {} 次 · 键鼠 {}",
            report.today.focus_seconds,
            report.today.breaks,
            if report.signals.mouse_age_ms.is_some() || report.signals.keyboard_age_ms.is_some() {
                "检测中"
            } else {
                "无数据"
            }
        );
    } else {
        println!("应用未运行（没有新鲜心跳）。配置仍可用 config 修改。");
    }
    0
}

fn display_label(report: &StatusReport) -> &'static str {
    match report.display_state {
        crate::model::DisplayState::Focus => "专注中",
        crate::model::DisplayState::Video => "视频播放中",
        crate::model::DisplayState::Idle => "离开中",
        crate::model::DisplayState::Due => "该休息了",
        crate::model::DisplayState::Rest => "休息中",
        crate::model::DisplayState::Paused => "已暂停",
        crate::model::DisplayState::Stopped => "未运行",
    }
}

fn config_get(store: &StateStore, json_mode: bool) -> i32 {
    let state = match store.read() {
        Ok(state) => state,
        Err(message) => return fail(json_mode, EXIT_OTHER, "read-failed", &message),
    };
    let report = ConfigReport::new(&state.settings);
    if json_mode {
        print_json(&report);
    } else {
        println!(
            "提醒间隔 {} 分钟 · 休息 {} 分钟 · 离开判定 {} 分钟",
            state.settings.work_minutes, state.settings.rest_minutes, state.settings.idle_minutes
        );
        println!(
            "视频计时 {} · 自动休息 {} · 到点提醒 {} · 休息浮层 {} · 提示音 {}",
            bool_label(state.settings.video_counts),
            bool_label(state.settings.idle_auto_break),
            bool_label(state.settings.remind),
            bool_label(state.settings.overlay),
            bool_label(state.settings.sound)
        );
    }
    0
}

fn bool_label(value: bool) -> &'static str {
    if value {
        "开"
    } else {
        "关"
    }
}

fn config_set(store: &StateStore, args: &[String], json_mode: bool) -> i32 {
    let patch = match parse_patch(args) {
        Ok(Some(patch)) => patch,
        Ok(None) => return usage(json_mode, Some("config set 至少需要一个设置参数")),
        Err(message) => return fail(json_mode, EXIT_USAGE, "bad-args", &message),
    };
    // 先单独验证，避免把“设置不合法”混成写文件失败。
    let current = match store.read() {
        Ok(state) => state,
        Err(message) => return fail(json_mode, EXIT_OTHER, "read-failed", &message),
    };
    let mut probe = current.settings.clone();
    if let Err(message) = probe.apply_patch(&patch) {
        return fail(json_mode, EXIT_INVALID, "invalid-settings", &message);
    }
    let result = store.update(|state| {
        state.settings.apply_patch(&patch)?;
        Ok(ConfigReport::new(&state.settings))
    });
    match result {
        Ok(report) => {
            if json_mode {
                print_json(&report);
            } else {
                println!(
                    "已更新：提醒 {} 分钟，休息 {} 分钟，离开判定 {} 分钟",
                    report.settings.work_minutes,
                    report.settings.rest_minutes,
                    report.settings.idle_minutes
                );
                println!("运行中的提醒周期从下一轮开始使用新值。");
            }
            0
        }
        Err(message) => fail(json_mode, EXIT_OTHER, "write-failed", &message),
    }
}

fn parse_patch(args: &[String]) -> Result<Option<SettingsPatch>, String> {
    if args.is_empty() {
        return Ok(None);
    }
    let mut patch = SettingsPatch::default();
    let mut index = 0;
    while index < args.len() {
        let flag = args[index].as_str();
        let Some(value) = args.get(index + 1) else {
            return Err(format!("{flag} 缺少值"));
        };
        match flag {
            "--work-minutes" => patch.work_minutes = Some(parse_u32(flag, value)?),
            "--rest-minutes" => patch.rest_minutes = Some(parse_u32(flag, value)?),
            "--idle-minutes" => patch.idle_minutes = Some(parse_u32(flag, value)?),
            "--video-counts" => patch.video_counts = Some(parse_bool(flag, value)?),
            "--idle-auto-break" => patch.idle_auto_break = Some(parse_bool(flag, value)?),
            "--remind" => patch.remind = Some(parse_bool(flag, value)?),
            "--overlay" => patch.overlay = Some(parse_bool(flag, value)?),
            "--sound" => patch.sound = Some(parse_bool(flag, value)?),
            _ => return Err(format!("未知参数 {flag}")),
        }
        index += 2;
    }
    if patch.is_empty() {
        Ok(None)
    } else {
        Ok(Some(patch))
    }
}

fn parse_u32(flag: &str, value: &str) -> Result<u32, String> {
    value
        .parse::<u32>()
        .map_err(|_| format!("{flag} 需要一个非负整数"))
}

fn parse_bool(flag: &str, value: &str) -> Result<bool, String> {
    match value.to_ascii_lowercase().as_str() {
        "true" | "1" | "yes" | "on" => Ok(true),
        "false" | "0" | "no" | "off" => Ok(false),
        _ => Err(format!("{flag} 需要 true 或 false")),
    }
}

fn control_allowed(phase: Phase, action: &str) -> bool {
    match action {
        ACTION_START_BREAK => phase != Phase::Rest,
        ACTION_FINISH_BREAK | ACTION_SKIP_BREAK => phase == Phase::Rest,
        ACTION_SNOOZE => phase == Phase::Due,
        ACTION_PAUSE => matches!(phase, Phase::Focus | Phase::Idle),
        ACTION_RESUME => matches!(phase, Phase::Paused | Phase::Idle),
        _ => false,
    }
}

fn finish_control_result(
    json_mode: bool,
    action: &str,
    state: &StateFile,
    result: &ControlResult,
) -> i32 {
    match result.status.as_str() {
        CONTROL_STATUS_APPLIED => {
            let report = StatusReport::from_state(state, now_ms());
            if json_mode {
                print_json(&report);
            } else {
                println!(
                    "{action} 已处理；当前状态 {}",
                    display_label(&report)
                );
            }
            0
        }
        CONTROL_STATUS_REJECTED => {
            let message = if result.message.is_empty() {
                "当前状态不允许该动作"
            } else {
                result.message.as_str()
            };
            fail(json_mode, EXIT_REJECTED, "action-not-allowed", message)
        }
        CONTROL_STATUS_EXPIRED => {
            let message = if result.message.is_empty() {
                "应用没有在时限内处理这条指令"
            } else {
                result.message.as_str()
            };
            fail(json_mode, EXIT_TIMEOUT, "control-timeout", message)
        }
        _ => fail(
            json_mode,
            EXIT_OTHER,
            "control-failed",
            "应用返回了无法识别的控制结果",
        ),
    }
}

fn control(store: &StateStore, args: &[String], json_mode: bool) -> i32 {
    let mut action: Option<String> = None;
    let mut index = 0;
    while index < args.len() {
        match args[index].as_str() {
            "--action" => {
                let Some(value) = args.get(index + 1) else {
                    return fail(json_mode, EXIT_USAGE, "bad-args", "--action 缺少值");
                };
                action = Some(value.clone());
                index += 2;
            }
            other => return fail(json_mode, EXIT_USAGE, "bad-args", &format!("未知参数 {other}")),
        }
    }
    let Some(action) = action else {
        return fail(json_mode, EXIT_USAGE, "bad-args", "control 需要 --action");
    };
    if !is_valid_action(&action) {
        return fail(
            json_mode,
            EXIT_USAGE,
            "bad-args",
            &format!("未知 --action {action}"),
        );
    }
    let state = match store.read() {
        Ok(state) => state,
        Err(message) => return fail(json_mode, EXIT_OTHER, "read-failed", &message),
    };
    let now = now_ms();
    if !state.running(now) {
        return fail(
            json_mode,
            EXIT_NOT_RUNNING,
            "app-not-running",
            "灵魂小憩没有在运行；先打开应用再执行控制命令",
        );
    }
    if !control_allowed(state.phase, &action) {
        return fail(
            json_mode,
            EXIT_REJECTED,
            "action-not-allowed",
            &format!(
                "当前阶段 {} 不允许动作 {action}",
                state.phase.as_str()
            ),
        );
    }
    let id = format!(
        "{}-{}-{}",
        now_ms(),
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|duration| duration.subsec_nanos())
            .unwrap_or(0)
    );
    if let Err(message) = store.update(|state| {
        state.pending.push(PendingCommand {
            id: id.clone(),
            action: action.clone(),
            issued_at_ms: now_ms(),
        });
        Ok(())
    }) {
        return fail(json_mode, EXIT_OTHER, "write-failed", &message);
    }

    let deadline = Instant::now() + Duration::from_millis(CONTROL_TIMEOUT_MS as u64);
    loop {
        let state = match store.read() {
            Ok(state) => state,
            Err(message) => return fail(json_mode, EXIT_OTHER, "read-failed", &message),
        };
        if let Some(result) = state
            .control_results
            .iter()
            .rev()
            .find(|result| result.id == id)
        {
            return finish_control_result(json_mode, &action, &state, result);
        }
        if !state.pending.iter().any(|command| command.id == id) {
            return fail(
                json_mode,
                EXIT_TIMEOUT,
                "control-timeout",
                "应用已读取这条控制指令，但没有返回处理结果；请确认应用版本一致",
            );
        }
        if Instant::now() >= deadline {
            break;
        }
        thread::sleep(Duration::from_millis(100));
    }

    // 超时后撤回自己写入的请求；随后再读一次，处理刚好在边界写入的结果。
    let revocation = store.update(|state| {
        state.pending.retain(|command| command.id != id);
        Ok(())
    });
    let state = match store.read() {
        Ok(state) => state,
        Err(message) => return fail(json_mode, EXIT_OTHER, "read-failed", &message),
    };
    if let Some(result) = state
        .control_results
        .iter()
        .rev()
        .find(|result| result.id == id)
    {
        return finish_control_result(json_mode, &action, &state, result);
    }
    let message = if revocation.is_ok() {
        "应用没有在 2.5 秒内处理这条指令；请确认应用仍在运行且未卡住"
    } else {
        "应用没有在 2.5 秒内处理这条指令，且撤回请求失败；指令已过期，请重试"
    };
    fail(json_mode, EXIT_TIMEOUT, "control-timeout", message)
}

#[cfg(windows)]
fn probe_command(json_mode: bool) -> i32 {
    match crate::platform::probe() {
        Ok(observation) => {
            if json_mode {
                print_json(&observation);
            } else {
                println!(
                    "输入最近活动 {:?} · 鼠标 {:?} · 键盘 {:?}",
                    observation.input_age_ms,
                    observation.mouse_age_ms,
                    observation.keyboard_age_ms
                );
                println!(
                    "视频 {} · 来源 {:?} · 依据 {}",
                    observation.video.as_str(),
                    observation.video_app,
                    observation.video_basis.as_str()
                );
            }
            0
        }
        Err(message) => fail(json_mode, EXIT_OTHER, "probe-failed", &message),
    }
}

#[cfg(not(windows))]
fn probe_command(json_mode: bool) -> i32 {
    fail(
        json_mode,
        EXIT_OTHER,
        "probe-unavailable",
        "此构建不包含 Windows 监测探针",
    )
}
