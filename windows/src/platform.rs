//! Windows 平台监测：系统输入空闲时间、光标变化与系统媒体会话。
//! 只读取“有没有活动 / 是否在播放、播放类型”，不读取键值、媒体标题或网址。

use std::cell::RefCell;
use std::mem::size_of;
use std::time::{Duration, Instant};

use windows::core::HSTRING;
use windows::Media::Control::{
    GlobalSystemMediaTransportControlsSessionManager as MediaManager,
    GlobalSystemMediaTransportControlsSessionPlaybackStatus as PlaybackStatus,
};
use windows::Media::MediaPlaybackType;
use windows::Win32::Foundation::{ERROR_SUCCESS, POINT};
use windows::Win32::System::Com::{CoInitializeEx, COINIT_MULTITHREADED};
use windows::Win32::System::Diagnostics::Debug::MessageBeep;
use windows::Win32::System::Registry::{
    RegCloseKey, RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW,
    HKEY, HKEY_CURRENT_USER, KEY_QUERY_VALUE, KEY_SET_VALUE, REG_SZ,
};
use windows::Win32::System::SystemInformation::GetTickCount64;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    GetAsyncKeyState, GetLastInputInfo, LASTINPUTINFO, VK_LBUTTON, VK_MBUTTON, VK_RBUTTON,
};
use windows::Win32::UI::WindowsAndMessaging::{GetCursorPos, MB_ICONINFORMATION};

use crate::model::{Observation, VideoBasis, VideoKind};

const RUN_KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
const RUN_VALUE: &str = "SoulRest";
const MEDIA_RETRY: Duration = Duration::from_secs(30);
const MEDIA_REFRESH: Duration = Duration::from_secs(60);

struct VideoSample {
    kind: VideoKind,
    app: Option<String>,
    basis: VideoBasis,
}

impl VideoSample {
    fn unavailable() -> Self {
        Self {
            kind: VideoKind::Unavailable,
            app: None,
            basis: VideoBasis::Unavailable,
        }
    }
    fn none() -> Self {
        Self {
            kind: VideoKind::None,
            app: None,
            basis: VideoBasis::MediaSession,
        }
    }
}

struct MediaCache {
    manager: Option<MediaManager>,
    requested_at: Option<Instant>,
    retry_after: Option<Instant>,
}

impl MediaCache {
    fn new() -> Self {
        Self {
            manager: None,
            requested_at: None,
            retry_after: None,
        }
    }

    fn manager(&mut self) -> Option<MediaManager> {
        let fresh = self
            .requested_at
            .map(|at| at.elapsed() < MEDIA_REFRESH)
            .unwrap_or(false);
        if let (Some(manager), true) = (&self.manager, fresh) {
            return Some(manager.clone());
        }
        if let Some(retry) = self.retry_after {
            if Instant::now() < retry {
                return None;
            }
        }
        match MediaManager::RequestAsync().and_then(|operation| operation.join()) {
            Ok(manager) => {
                self.manager = Some(manager.clone());
                self.requested_at = Some(Instant::now());
                self.retry_after = None;
                Some(manager)
            }
            Err(_) => {
                self.manager = None;
                self.requested_at = None;
                self.retry_after = Some(Instant::now() + MEDIA_RETRY);
                None
            }
        }
    }
}

thread_local! {
    static MEDIA: RefCell<MediaCache> = RefCell::new(MediaCache::new());
}

pub struct Monitor {
    last_input_tick: Option<u32>,
    last_cursor: Option<(i32, i32)>,
    last_mouse: Option<Instant>,
    last_keyboard: Option<Instant>,
}

impl Monitor {
    pub fn new() -> Self {
        Self {
            last_input_tick: None,
            last_cursor: None,
            last_mouse: None,
            last_keyboard: None,
        }
    }

    pub fn sample(&mut self) -> Observation {
        let now = Instant::now();
        let last_input = last_input_sample();
        let input_age_ms = last_input.map(|(_, age)| age);
        let input_changed = match (self.last_input_tick, last_input) {
            (Some(previous), Some((current, _))) => previous != current,
            _ => false,
        };
        self.last_input_tick = last_input.map(|(tick, _)| tick);

        let cursor = cursor_position();
        let cursor_moved = cursor.is_some() && cursor != self.last_cursor;
        if cursor != self.last_cursor {
            self.last_cursor = cursor;
        }
        let mouse_down = mouse_buttons_down();

        if self.last_mouse.is_none()
            && self.last_keyboard.is_none()
            && input_age_ms.is_some()
        {
            let age = Duration::from_millis(input_age_ms.unwrap_or(0));
            let seeded_at = now.checked_sub(age).unwrap_or(now);
            self.last_mouse = Some(seeded_at);
            self.last_keyboard = Some(seeded_at);
        }
        if cursor_moved || mouse_down {
            self.last_mouse = Some(now);
        }
        if input_changed && !cursor_moved && !mouse_down {
            self.last_keyboard = Some(now);
        }

        let video = sample_video();
        let (mouse_age_ms, keyboard_age_ms) = if input_age_ms.is_some() {
            (
                self.last_mouse
                    .map(|at| now.saturating_duration_since(at).as_millis() as u64),
                self.last_keyboard
                    .map(|at| now.saturating_duration_since(at).as_millis() as u64),
            )
        } else {
            (None, None)
        };
        Observation {
            input_age_ms,
            mouse_age_ms,
            keyboard_age_ms,
            video: video.kind,
            video_app: video.app,
            video_basis: video.basis,
        }
    }
}

pub fn probe() -> Result<Observation, String> {
    init_com();
    let observation = {
        let mut monitor = Monitor::new();
        monitor.sample()
    };
    // 命令行探针是一次性进程。先显式释放线程局部缓存里的 Windows 运行时媒体会话对象，
    // 不要让它在进程退出阶段由线程局部析构负责；否则 release 进程可能在输出 JSON 后
    // 停在系统媒体会话的清理上，调用方永远等不到退出。
    MEDIA.with(|cell| {
        let mut cache = cell.borrow_mut();
        cache.manager = None;
        cache.requested_at = None;
        cache.retry_after = None;
    });
    Ok(observation)
}

/// 必须在真正调用系统媒体会话的线程上执行；GUI 主线程属于 Tao/STA，
/// 不能在这里改成 MTA，负责采样的计时线程在启动时自行调用。
pub fn init_com() {
    // GUI 主线程可能已经初始化过 COM；这里忽略重复初始化与模式冲突的返回值。
    let _ = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
}

fn last_input_sample() -> Option<(u32, u64)> {
    let mut info = LASTINPUTINFO {
        cbSize: size_of::<LASTINPUTINFO>() as u32,
        dwTime: 0,
    };
    let ok = unsafe { GetLastInputInfo(&mut info) };
    if !ok.as_bool() {
        return None;
    }
    let now_tick = unsafe { GetTickCount64() } as u32;
    let age_ms = now_tick.wrapping_sub(info.dwTime) as u64;
    Some((info.dwTime, age_ms))
}

fn cursor_position() -> Option<(i32, i32)> {
    let mut point = POINT::default();
    unsafe { GetCursorPos(&mut point) }.ok()?;
    Some((point.x, point.y))
}

fn mouse_buttons_down() -> bool {
    let keys = [VK_LBUTTON, VK_RBUTTON, VK_MBUTTON];
    keys.iter().any(|key| {
        let state = unsafe { GetAsyncKeyState(i32::from(key.0)) };
        (state as u16 & 0x8000) != 0
    })
}

fn sample_video() -> VideoSample {
    MEDIA.with(|cell| {
        let mut cache = cell.borrow_mut();
        let Some(manager) = cache.manager() else {
            return VideoSample::unavailable();
        };
        let sessions = match manager.GetSessions() {
            Ok(sessions) => sessions,
            Err(_) => {
                cache.manager = None;
                cache.requested_at = None;
                cache.retry_after = Some(Instant::now() + MEDIA_RETRY);
                return VideoSample::unavailable();
            }
        };
        let mut fallback: Option<VideoSample> = None;
        for index in 0..sessions.Size().unwrap_or(0) {
            let Ok(session) = sessions.GetAt(index) else {
                continue;
            };
            let playing = session
                .GetPlaybackInfo()
                .ok()
                .and_then(|info| info.PlaybackStatus().ok())
                .map(|status| status == PlaybackStatus::Playing)
                .unwrap_or(false);
            if !playing {
                continue;
            }
            let app = session
                .SourceAppUserModelId()
                .ok()
                .map(|id| pretty_app(&id.to_string()));
            let kind = session
                .TryGetMediaPropertiesAsync()
                .ok()
                .and_then(|operation| operation.join().ok())
                .and_then(|properties| properties.PlaybackType().ok())
                .and_then(|reference| reference.Value().ok())
                .map(|playback_type| match playback_type {
                    MediaPlaybackType::Video => VideoKind::Video,
                    MediaPlaybackType::Music => VideoKind::Music,
                    _ => VideoKind::Unknown,
                })
                .unwrap_or(VideoKind::Unknown);
            let sample = VideoSample {
                kind,
                app,
                basis: VideoBasis::MediaSession,
            };
            if kind == VideoKind::Video {
                return sample;
            }
            if fallback.is_none() || (fallback.as_ref().map(|v| v.kind) == Some(VideoKind::Unknown) && kind == VideoKind::Music) {
                fallback = Some(sample);
            }
        }
        fallback.unwrap_or_else(VideoSample::none)
    })
}

/// `Spotify.exe` / `MSEdge` 之类的应用标识变成能给用户看的名字。
fn pretty_app(app_id: &str) -> String {
    let tail = app_id.rsplit('!').next().unwrap_or(app_id);
    let tail = tail.trim_end_matches(".exe").trim_end_matches(".EXE");
    let tail = tail.rsplit(['\\', '/']).next().unwrap_or(tail);
    match tail.to_ascii_lowercase().as_str() {
        "msedge" => "Edge".to_string(),
        "chrome" => "Chrome".to_string(),
        "firefox" => "Firefox".to_string(),
        "brave" => "Brave".to_string(),
        "vlc" => "VLC".to_string(),
        "applemusic" | "applemusicwin" => "Apple Music".to_string(),
        "zunemusic" | "microsoft.zunemusic" => "Media Player".to_string(),
        "" => "媒体会话".to_string(),
        _ => {
            let mut chars = tail.chars();
            match chars.next() {
                Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
                None => "媒体会话".to_string(),
            }
        }
    }
}

pub fn beep() {
    let _ = unsafe { MessageBeep(MB_ICONINFORMATION) };
}

pub fn autostart_enabled() -> bool {
    let mut key = HKEY::default();
    let opened = unsafe {
        RegOpenKeyExW(
            HKEY_CURRENT_USER,
            &HSTRING::from(RUN_KEY),
            Some(0),
            KEY_QUERY_VALUE,
            &mut key,
        )
    };
    if opened != ERROR_SUCCESS {
        return false;
    }
    let mut size = 0u32;
    let status = unsafe {
        RegQueryValueExW(
            key,
            &HSTRING::from(RUN_VALUE),
            None,
            None,
            None,
            Some(&mut size),
        )
    };
    let _ = unsafe { RegCloseKey(key) };
    status == ERROR_SUCCESS
}

pub fn set_autostart(enabled: bool) -> Result<(), String> {
    let mut key = HKEY::default();
    let access = if enabled {
        KEY_SET_VALUE | KEY_QUERY_VALUE
    } else {
        KEY_SET_VALUE
    };
    let opened = unsafe {
        RegOpenKeyExW(
            HKEY_CURRENT_USER,
            &HSTRING::from(RUN_KEY),
            Some(0),
            access,
            &mut key,
        )
    };
    if opened != ERROR_SUCCESS {
        return Err(format!("打开启动项注册表失败：{}", opened.0));
    }
    let result = if enabled {
        let exe = std::env::current_exe()
            .map_err(|error| format!("取程序路径失败：{error}"))?;
        let command = format!("\"{}\"", exe.display());
        let wide: Vec<u16> = command.encode_utf16().chain(std::iter::once(0)).collect();
        let bytes = unsafe {
            std::slice::from_raw_parts(wide.as_ptr() as *const u8, wide.len() * 2)
        };
        let status = unsafe {
            RegSetValueExW(
                key,
                &HSTRING::from(RUN_VALUE),
                Some(0),
                REG_SZ,
                Some(bytes),
            )
        };
        if status == ERROR_SUCCESS {
            Ok(())
        } else {
            Err(format!("写入开机启动项失败：{}", status.0))
        }
    } else {
        let status = unsafe { RegDeleteValueW(key, &HSTRING::from(RUN_VALUE)) };
        if status == ERROR_SUCCESS || status.0 == 2 {
            Ok(())
        } else {
            Err(format!("删除开机启动项失败：{}", status.0))
        }
    };
    let _ = unsafe { RegCloseKey(key) };
    result
}
