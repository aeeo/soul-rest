//! Windows GUI：托盘、弹出面板、到点提醒卡片、全屏休息浮层和 1 秒计时线程。
//!
//! 窗口只负责呈现；`Runtime` 与 CLI/MCP 共用同一份状态文件与状态机。

use std::error::Error;
use std::fs::OpenOptions;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use fs2::FileExt;
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{
    AppHandle, LogicalSize, Manager, PhysicalPosition, Position, Rect, Size, State, WebviewUrl,
    WebviewWindow, WebviewWindowBuilder, WindowEvent,
};

use crate::engine::{Engine, TickEffect};
use crate::model::{
    local_date, now_ms, DisplayState, Phase, SettingsPatch, StatusReport,
};
use crate::platform;
use crate::store::StateStore;

const TRAY_ID: &str = "soul-rest-tray";
const PANEL_LABEL: &str = "panel";
const NOTICE_LABEL: &str = "notice";
const BREAK_LABEL: &str = "break";

const PANEL_WIDTH: f64 = 408.0;
const PANEL_MAIN_HEIGHT: f64 = 460.0;
const PANEL_SETTINGS_HEIGHT: f64 = 716.0;
const NOTICE_WIDTH: f64 = 384.0;
const NOTICE_DUE_HEIGHT: f64 = 184.0;
const NOTICE_REST_HEIGHT: f64 = 216.0;

#[derive(Clone, Copy, PartialEq, Eq)]
enum PanelMode {
    Main,
    Settings,
}

impl PanelMode {
    fn parse(value: &str) -> Option<Self> {
        match value {
            "main" => Some(Self::Main),
            "settings" => Some(Self::Settings),
            _ => None,
        }
    }

    fn height(self) -> f64 {
        match self {
            Self::Main => PANEL_MAIN_HEIGHT,
            Self::Settings => PANEL_SETTINGS_HEIGHT,
        }
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

struct Runtime {
    store: StateStore,
    engine: Engine,
    monitor: platform::Monitor,
    /// 新进程的第一个 tick 丢弃上一进程遗留的 pending，避免重启后执行旧指令。
    first_tick: bool,
}

impl Runtime {
    fn new() -> Result<Self, String> {
        let store = StateStore::open()?;
        let state = store.read()?;
        let now = now_ms();
        let date = local_date();
        let engine = Engine::new(state.settings, state.today, now, &date);
        Ok(Self {
            store,
            engine,
            monitor: platform::Monitor::new(),
            first_tick: true,
        })
    }

    fn report(&self) -> StatusReport {
        let now = now_ms();
        let state = self.engine.to_state(now);
        StatusReport::from_state(&state, now)
    }

    fn tick(&mut self) -> Result<(TickEffect, StatusReport), String> {
        let store = &self.store;
        let engine = &mut self.engine;
        let monitor = &mut self.monitor;
        let first_tick = self.first_tick;
        let effect = store.update(|state| {
            // 在拿到状态文件锁之后再取时间：避免等锁时已超时的指令被当成新鲜指令执行。
            let now = now_ms();
            let date = local_date();
            engine.replace_settings(state.settings.clone());
            let pending = std::mem::take(&mut state.pending);
            let results = if first_tick {
                Engine::expire_pending(
                    &pending,
                    now,
                    "应用已重启，上一进程遗留的控制指令未执行",
                )
            } else {
                engine.process_pending(&pending, now)
            };
            state.control_results.extend(results);
            state.prune_control_results(now);
            let observation = match engine.phase {
                Phase::Focus | Phase::Idle | Phase::Due => Some(monitor.sample()),
                Phase::Rest | Phase::Paused => None,
            };
            let effect = engine.tick(now, &date, observation.as_ref());
            state.heartbeat_ms = now;
            state.settings = engine.settings.clone();
            state.phase = engine.phase;
            state.remaining_ms = engine.remaining_ms;
            state.cycle_ms = engine.cycle_ms;
            state.snoozed = engine.snoozed;
            state.signals = engine.signals.clone();
            state.today = engine.today.clone();
            state.pending.clear();
            Ok(effect)
        })?;
        self.first_tick = false;
        Ok((effect, self.report()))
    }

    fn control(&mut self, action: &str) -> Result<StatusReport, String> {
        // 先与状态文件中的设置/心跳同步，再在同一个文件锁内应用并立即写回：
        // 让 CLI 预检看到的阶段与 GUI 实际操作一致。
        let engine = &mut self.engine;
        let store = &self.store;
        store.update(|state| {
            let now = now_ms();
            engine.replace_settings(state.settings.clone());
            engine.apply_control(action, now)?;
            state.heartbeat_ms = now;
            state.settings = engine.settings.clone();
            state.phase = engine.phase;
            state.remaining_ms = engine.remaining_ms;
            state.cycle_ms = engine.cycle_ms;
            state.snoozed = engine.snoozed;
            state.signals = engine.signals.clone();
            state.today = engine.today.clone();
            Ok(())
        })?;
        Ok(self.report())
    }

    fn set_settings(&mut self, patch: &SettingsPatch) -> Result<StatusReport, String> {
        let engine = &mut self.engine;
        let settings = self.store.update(|state| {
            state.settings.apply_patch(patch)?;
            Ok(state.settings.clone())
        })?;
        engine.replace_settings(settings);
        Ok(self.report())
    }

    fn set_autostart(&mut self, enabled: bool) -> Result<StatusReport, String> {
        platform::set_autostart(enabled)?;
        let engine = &mut self.engine;
        let settings = self.store.update(|state| {
            state.settings.autostart = enabled;
            Ok(state.settings.clone())
        })?;
        engine.replace_settings(settings);
        Ok(self.report())
    }
}

struct UiFlags {
    panel_visible: bool,
    panel_mode: PanelMode,
    notice_dismissed: bool,
    last_phase: Option<Phase>,
    auto_hidden_at: Option<Instant>,
    last_tooltip: String,
    notice_visible: bool,
    notice_rest: Option<bool>,
    break_visible: bool,
}

impl UiFlags {
    fn new() -> Self {
        Self {
            panel_visible: false,
            panel_mode: PanelMode::Main,
            notice_dismissed: false,
            last_phase: None,
            auto_hidden_at: None,
            last_tooltip: String::new(),
            notice_visible: false,
            notice_rest: None,
            break_visible: false,
        }
    }
}

struct AppState {
    runtime: Mutex<Runtime>,
    ui: Mutex<UiFlags>,
    /// 面板从显示到失焦之间是否真的获得过焦点；没有获得过焦点时不能因为
    /// 一个迟到的 Focused(false) 就隐藏（从终端启动的 --show-panel 尤其如此）。
    panel_focused: AtomicBool,
    /// 托盘退出时先置位，计时线程在 runtime 锁内看到它就不再写心跳。
    quitting: AtomicBool,
}

impl AppState {
    fn new(runtime: Runtime) -> Self {
        Self {
            runtime: Mutex::new(runtime),
            ui: Mutex::new(UiFlags::new()),
            panel_focused: AtomicBool::new(false),
            quitting: AtomicBool::new(false),
        }
    }
}

fn main_error(message: String) -> Box<dyn Error> {
    Box::new(std::io::Error::new(std::io::ErrorKind::Other, message))
}

pub fn run() {
    match claim_single_instance() {
        Ok(true) => {}
        Ok(false) => {
            show_message_box(
                "灵魂小憩",
                "灵魂小憩已经在运行，请到系统托盘查看。",
                false,
            );
            return;
        }
        Err(error) => {
            show_message_box("灵魂小憩启动失败", &error, true);
            return;
        }
    }
    let show_panel_on_start = std::env::args().any(|arg| arg == "--show-panel");
    let built = tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            ui_snapshot,
            ui_control,
            ui_set_settings,
            ui_set_autostart,
            ui_set_panel_mode,
            ui_hide_panel,
            ui_dismiss_notice,
        ])
        .setup(move |app| {
            let handle = app.handle().clone();
            let runtime = Runtime::new().map_err(main_error)?;
            app.manage(AppState::new(runtime));

            let panel = WebviewWindowBuilder::new(
                &handle,
                PANEL_LABEL,
                WebviewUrl::App("index.html".into()),
            )
            .title("灵魂小憩")
            .inner_size(PANEL_WIDTH, PANEL_MAIN_HEIGHT)
            .resizable(false)
            .maximizable(false)
            .minimizable(false)
            .decorations(false)
            .transparent(true)
            .shadow(false)
            .skip_taskbar(true)
            .always_on_top(true)
            .visible(false)
            .build()?;

            let panel_handle = handle.clone();
            panel.on_window_event(move |event| match event {
                WindowEvent::CloseRequested { api, .. } => {
                    api.prevent_close();
                    hide_panel_window(&panel_handle, false);
                }
                WindowEvent::Focused(true) => {
                    if let Some(state) = panel_handle.try_state::<AppState>() {
                        state.panel_focused.store(true, Ordering::SeqCst);
                    }
                }
                WindowEvent::Focused(false) => {
                    let was_focused = panel_handle
                        .try_state::<AppState>()
                        .map(|state| state.panel_focused.swap(false, Ordering::SeqCst))
                        .unwrap_or(false);
                    if was_focused {
                        hide_panel_window(&panel_handle, true);
                    }
                }
                _ => {}
            });

            let notice = WebviewWindowBuilder::new(
                &handle,
                NOTICE_LABEL,
                WebviewUrl::App("notice.html".into()),
            )
            .title("灵魂小憩 · 提醒")
            .inner_size(NOTICE_WIDTH, NOTICE_DUE_HEIGHT)
            .resizable(false)
            .maximizable(false)
            .minimizable(false)
            .decorations(false)
            .transparent(true)
            .shadow(false)
            .skip_taskbar(true)
            .always_on_top(true)
            .focusable(false)
            .visible(false)
            .build()?;
            notice.on_window_event(|event| {
                if let WindowEvent::CloseRequested { api, .. } = event {
                    api.prevent_close();
                }
            });

            let break_window = WebviewWindowBuilder::new(
                &handle,
                BREAK_LABEL,
                WebviewUrl::App("break.html".into()),
            )
            .title("正在休息 · 灵魂小憩")
            .decorations(false)
            .resizable(false)
            .maximizable(false)
            .minimizable(false)
            .skip_taskbar(true)
            .always_on_top(true)
            .fullscreen(true)
            .visible(false)
            .build()?;
            break_window.on_window_event(|event| {
                if let WindowEvent::CloseRequested { api, .. } = event {
                    api.prevent_close();
                }
            });

            let open_item =
                MenuItem::with_id(&handle, "open", "打开面板", true, None::<&str>)?;
            let separator = PredefinedMenuItem::separator(&handle)?;
            let quit_item =
                MenuItem::with_id(&handle, "quit", "退出", true, None::<&str>)?;
            let menu = Menu::with_items(&handle, &[&open_item, &separator, &quit_item])?;

            TrayIconBuilder::with_id(TRAY_ID)
                .icon(tauri::include_image!("icons/32x32.png"))
                .tooltip("灵魂小憩")
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_menu_event(|app, event| match event.id().as_ref() {
                    "open" => show_panel_window(app, tray_rect(app)),
                    "quit" => quit(app),
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        rect,
                        ..
                    } = event
                    {
                        on_tray_left_click(tray.app_handle(), rect);
                    }
                })
                .build(&handle)?;

            let tick_handle = handle.clone();
            thread::spawn(move || {
                platform::init_com();
                loop {
                    tick_and_sync(&tick_handle);
                    thread::sleep(Duration::from_secs(1));
                }
            });

            if show_panel_on_start {
                let show_handle = handle.clone();
                thread::spawn(move || {
                    thread::sleep(Duration::from_millis(500));
                    let main_handle = show_handle.clone();
                    let _ = show_handle.run_on_main_thread(move || {
                        show_panel_window(&main_handle, None);
                    });
                });
            }

            Ok(())
        })
        .build(tauri::generate_context!());

    match built {
        Ok(app) => app.run(|_app, _event| {}),
        Err(error) => {
            let message = format!(
                "灵魂小憩启动失败：{error}\n\n如果本机缺少 Microsoft Edge WebView2 Runtime，请安装后重试。\nWindows 11 自带 WebView2；Windows 10 通常随 Edge 已安装。"
            );
            eprintln!("{message}");
            show_message_box("灵魂小憩启动失败", &message, true);
        }
    }
}

#[tauri::command]
fn ui_snapshot(state: State<'_, AppState>) -> Result<StatusReport, String> {
    let runtime = lock(&state.runtime);
    Ok(runtime.report())
}

#[tauri::command]
fn ui_control(
    app: AppHandle,
    state: State<'_, AppState>,
    action: String,
) -> Result<StatusReport, String> {
    let report = {
        let mut runtime = lock(&state.runtime);
        runtime.control(&action)?
    };
    reconcile(&app, &report);
    Ok(report)
}

#[tauri::command]
fn ui_set_settings(
    app: AppHandle,
    state: State<'_, AppState>,
    patch: SettingsPatch,
) -> Result<StatusReport, String> {
    let report = {
        let mut runtime = lock(&state.runtime);
        runtime.set_settings(&patch)?
    };
    reconcile(&app, &report);
    Ok(report)
}

#[tauri::command]
fn ui_set_autostart(
    app: AppHandle,
    state: State<'_, AppState>,
    enabled: bool,
) -> Result<StatusReport, String> {
    let report = {
        let mut runtime = lock(&state.runtime);
        runtime.set_autostart(enabled)?
    };
    reconcile(&app, &report);
    Ok(report)
}

#[tauri::command]
fn ui_set_panel_mode(
    app: AppHandle,
    state: State<'_, AppState>,
    mode: String,
) -> Result<(), String> {
    let mode = PanelMode::parse(&mode).ok_or_else(|| "未知的面板模式".to_string())?;
    {
        let mut ui = lock(&state.ui);
        ui.panel_mode = mode;
    }
    let Some(window) = app.get_webview_window(PANEL_LABEL) else {
        return Err("面板窗口不存在".to_string());
    };
    window
        .set_size(LogicalSize::new(PANEL_WIDTH, mode.height()))
        .map_err(|error| format!("调整面板高度失败：{error}"))?;
    position_panel_window(&app, &window, None, mode);
    Ok(())
}

#[tauri::command]
fn ui_hide_panel(app: AppHandle) {
    hide_panel_window(&app, false);
}

#[tauri::command]
fn ui_dismiss_notice(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    let report = {
        let runtime = lock(&state.runtime);
        runtime.report()
    };
    if report.phase == Phase::Due {
        lock(&state.ui).notice_dismissed = true;
    }
    reconcile(&app, &report);
    Ok(())
}

fn tick_and_sync(handle: &AppHandle) {
    let Some(state) = handle.try_state::<AppState>() else {
        return;
    };
    let result = {
        let mut runtime = lock(&state.runtime);
        if state.quitting.load(Ordering::SeqCst) {
            return;
        }
        runtime.tick()
    };
    match result {
        Ok((effect, report)) => {
            if effect.became_due && report.settings.remind && report.settings.sound {
                platform::beep();
            }
            reconcile(handle, &report);
        }
        Err(error) => {
            eprintln!("[soul-rest] tick: {error}");
            let report = {
                let runtime = lock(&state.runtime);
                runtime.report()
            };
            reconcile(handle, &report);
        }
    }
}

/// 托盘“退出”路径：先让计时线程停下，再把心跳清零，最后交给 Tauri 退出。
/// 这样 CLI/MCP 在应用退出后立刻看到 not running，而不是留下最长 15 秒的旧心跳。
fn quit(app: &AppHandle) {
    if let Some(state) = app.try_state::<AppState>() {
        state.quitting.store(true, Ordering::SeqCst);
        let runtime = lock(&state.runtime);
        let _ = runtime.store.update(|state| {
            state.heartbeat_ms = 0;
            Ok(())
        });
    }
    app.exit(0);
}

fn reconcile(handle: &AppHandle, report: &StatusReport) {
    let Some(state) = handle.try_state::<AppState>() else {
        return;
    };
    let mut ui = lock(&state.ui);
    if ui.last_phase != Some(report.phase) {
        if report.phase == Phase::Due {
            ui.notice_dismissed = false;
        }
        ui.last_phase = Some(report.phase);
    }
    let resting = report.phase == Phase::Rest;
    let show_break = resting && report.settings.overlay;
    let show_notice = if report.phase == Phase::Due {
        report.settings.remind && !ui.notice_dismissed && !ui.panel_visible
    } else if resting {
        !report.settings.overlay
    } else {
        false
    };
    let hide_panel = resting && ui.panel_visible;
    let old_break_visible = ui.break_visible;
    let old_notice_visible = ui.notice_visible;
    let old_notice_rest = ui.notice_rest;
    let notice_needs_show =
        show_notice && (!old_notice_visible || old_notice_rest != Some(resting));
    let tooltip = tooltip_text(report);
    let tooltip_changed = tooltip != ui.last_tooltip;
    if tooltip_changed {
        ui.last_tooltip = tooltip;
    }
    if hide_panel {
        ui.panel_visible = false;
    }
    ui.break_visible = show_break;
    ui.notice_visible = show_notice;
    ui.notice_rest = if show_notice { Some(resting) } else { None };
    drop(ui);

    if hide_panel {
        state.panel_focused.store(false, Ordering::SeqCst);
        if let Some(window) = handle.get_webview_window(PANEL_LABEL) {
            let _ = window.hide();
        }
    }
    if show_break {
        if !old_break_visible {
            show_break_window(handle);
        }
    } else if old_break_visible {
        if let Some(window) = handle.get_webview_window(BREAK_LABEL) {
            let _ = window.hide();
        }
    }
    if show_notice {
        if notice_needs_show {
            show_notice_window(handle, resting);
        }
    } else if old_notice_visible {
        if let Some(window) = handle.get_webview_window(NOTICE_LABEL) {
            let _ = window.hide();
        }
    }
    if tooltip_changed {
        if let Some(tray) = handle.tray_by_id(TRAY_ID) {
            let _ = tray.set_tooltip(Some(tooltip_text(report)));
        }
    }
}

fn tooltip_text(report: &StatusReport) -> String {
    let label = if report.snoozed {
        "稍后提醒"
    } else {
        match report.display_state {
            DisplayState::Focus => "专注中",
            DisplayState::Video => "视频播放中",
            DisplayState::Idle => "离开中",
            DisplayState::Due => "该休息了",
            DisplayState::Rest => "正在休息",
            DisplayState::Paused => "已暂停",
            DisplayState::Stopped => "未运行",
        }
    };
    match report.phase {
        Phase::Focus | Phase::Rest => {
            format!("灵魂小憩 · {label} · {}", format_clock(report.remaining_ms))
        }
        _ => format!("灵魂小憩 · {label}"),
    }
}

fn format_clock(remaining_ms: i64) -> String {
    let total = (remaining_ms.max(0) + 999) / 1000;
    format!("{:02}:{:02}", total / 60, total % 60)
}

fn show_notice_window(handle: &AppHandle, resting: bool) {
    let Some(window) = handle.get_webview_window(NOTICE_LABEL) else {
        return;
    };
    let height = if resting {
        NOTICE_REST_HEIGHT
    } else {
        NOTICE_DUE_HEIGHT
    };
    let _ = window.set_size(LogicalSize::new(NOTICE_WIDTH, height));
    position_notice_window(&window, height);
    let _ = window.show();
}

fn position_notice_window(window: &WebviewWindow, height: f64) {
    let scale = window.scale_factor().unwrap_or(1.0);
    let Some(monitor) = window.primary_monitor().ok().flatten() else {
        return;
    };
    let work = monitor.work_area();
    let width = (NOTICE_WIDTH * scale).round() as i32;
    let height = (height * scale).round() as i32;
    let left = work.position.x;
    let top = work.position.y;
    let right = left + work.size.width as i32;
    let bottom = top + work.size.height as i32;
    let x = (right - width - 12).clamp(left, (right - width).max(left));
    let y = (bottom - height - 12).clamp(top, (bottom - height).max(top));
    let _ = window.set_position(PhysicalPosition::new(x, y));
}

fn show_break_window(handle: &AppHandle) {
    if let Some(window) = handle.get_webview_window(BREAK_LABEL) {
        let _ = window.show();
        let _ = window.set_focus();
    }
}

/// 显示面板。托盘矩形为 None 时取当前托盘位置；再没有就放在工作区右下角。
fn show_panel_window(handle: &AppHandle, rect: Option<Rect>) {
    let Some(window) = handle.get_webview_window(PANEL_LABEL) else {
        return;
    };
    let Some(state) = handle.try_state::<AppState>() else {
        return;
    };
    // 与 macOS 一致：休息阶段由浮层或紧凑休息卡接管，托盘不再打开面板。
    // 否则 overlay=false 时下一次 reconcile 会再弹出休息卡，和面板重叠。
    let resting = lock(&state.runtime).report().phase == Phase::Rest;
    if resting {
        return;
    }
    let mode = {
        let mut ui = lock(&state.ui);
        if ui.panel_visible {
            None
        } else {
            ui.panel_visible = true;
            ui.auto_hidden_at = None;
            Some(ui.panel_mode)
        }
    };
    let Some(mode) = mode else {
        let _ = window.set_focus();
        return;
    };
    if let Some(notice) = handle.get_webview_window(NOTICE_LABEL) {
        let _ = notice.hide();
    }
    {
        let mut ui = lock(&state.ui);
        ui.notice_visible = false;
        ui.notice_rest = None;
    }
    state.panel_focused.store(false, Ordering::SeqCst);
    position_panel_window(handle, &window, rect, mode);
    let _ = window.show();
    let _ = window.set_focus();
}

fn hide_panel_window(handle: &AppHandle, auto_hidden: bool) {
    if let Some(state) = handle.try_state::<AppState>() {
        {
            let mut ui = lock(&state.ui);
            ui.panel_visible = false;
            if auto_hidden {
                ui.auto_hidden_at = Some(Instant::now());
            }
        }
        state.panel_focused.store(false, Ordering::SeqCst);
    }
    if let Some(window) = handle.get_webview_window(PANEL_LABEL) {
        let _ = window.hide();
    }
}

fn on_tray_left_click(handle: &AppHandle, rect: Rect) {
    let Some(state) = handle.try_state::<AppState>() else {
        return;
    };
    let panel_visible = lock(&state.ui).panel_visible;
    if panel_visible {
        hide_panel_window(handle, false);
        return;
    }
    let recently_auto_hidden = {
        let mut ui = lock(&state.ui);
        let recent = ui
            .auto_hidden_at
            .is_some_and(|at| at.elapsed() < Duration::from_millis(400));
        if recent {
            ui.auto_hidden_at = None;
        }
        recent
    };
    if recently_auto_hidden {
        return;
    }
    show_panel_window(handle, Some(rect));
}

fn tray_rect(handle: &AppHandle) -> Option<Rect> {
    handle
        .tray_by_id(TRAY_ID)
        .and_then(|tray| tray.rect().ok().flatten())
}

fn position_panel_window(
    handle: &AppHandle,
    window: &WebviewWindow,
    rect: Option<Rect>,
    mode: PanelMode,
) {
    let scale = window.scale_factor().unwrap_or(1.0);
    let width = (PANEL_WIDTH * scale).round() as i32;
    let height = (mode.height() * scale).round() as i32;
    let tray = rect
        .or_else(|| tray_rect(handle))
        .as_ref()
        .and_then(|rect| rect_physical(rect, scale));
    let monitor = tray
        .and_then(|(x, y, _, _)| handle.monitor_from_point(x, y).ok().flatten())
        .or_else(|| window.primary_monitor().ok().flatten());
    let Some(monitor) = monitor else {
        return;
    };
    let work = monitor.work_area();
    let left = work.position.x;
    let top = work.position.y;
    let right = left + work.size.width as i32;
    let bottom = top + work.size.height as i32;
    let (mut x, mut y) = match tray {
        Some((rx, ry, rw, rh)) => {
            let center_x = rx + rw / 2.0;
            let center_y = ry + rh / 2.0;
            let x = (center_x - f64::from(width) / 2.0).round() as i32;
            let y = if center_y > f64::from(top + bottom) / 2.0 {
                ry.round() as i32 - height - 8
            } else {
                (ry + rh).round() as i32 + 8
            };
            (x, y)
        }
        None => (right - width - 12, bottom - height - 12),
    };
    let max_x = (right - width).max(left);
    let max_y = (bottom - height).max(top);
    x = x.clamp(left, max_x);
    y = y.clamp(top, max_y);
    let _ = window.set_position(PhysicalPosition::new(x, y));
}

fn rect_physical(rect: &Rect, scale: f64) -> Option<(f64, f64, f64, f64)> {
    let (x, y) = match rect.position {
        Position::Physical(position) => (position.x as f64, position.y as f64),
        Position::Logical(position) => (position.x * scale, position.y * scale),
    };
    let (width, height) = match rect.size {
        Size::Physical(size) => (size.width as f64, size.height as f64),
        Size::Logical(size) => (size.width * scale, size.height * scale),
    };
    if width <= 0.0 || height <= 0.0 {
        return None;
    }
    Some((x, y, width, height))
}

fn claim_single_instance() -> Result<bool, String> {
    let store = StateStore::open()?;
    let path = store.dir().join("gui.lock");
    let file = OpenOptions::new()
        .create(true)
        .read(true)
        .write(true)
        .open(&path)
        .map_err(|error| format!("打开 {} 失败：{error}", path.display()))?;
    match file.try_lock_exclusive() {
        Ok(()) => {
            // 进程存活期间一直持有这把锁，进程退出时由系统释放。
            std::mem::forget(file);
            Ok(true)
        }
        Err(_) => Ok(false),
    }
}

fn show_message_box(title: &str, body: &str, is_error: bool) {
    use windows::core::PCWSTR;
    use windows::Win32::UI::WindowsAndMessaging::{
        MessageBoxW, MB_ICONERROR, MB_ICONINFORMATION, MB_OK, MB_SETFOREGROUND,
    };
    let title: Vec<u16> = title.encode_utf16().chain(std::iter::once(0)).collect();
    let body: Vec<u16> = body.encode_utf16().chain(std::iter::once(0)).collect();
    let icon = if is_error {
        MB_ICONERROR
    } else {
        MB_ICONINFORMATION
    };
    unsafe {
        MessageBoxW(
            None,
            PCWSTR(body.as_ptr()),
            PCWSTR(title.as_ptr()),
            MB_OK | icon | MB_SETFOREGROUND,
        );
    }
}
