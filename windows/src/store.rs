//! 共享状态文件：GUI、CLI 与 MCP 适配程序读写的唯一状态。
//! 写入走「进程间锁 + 临时文件 + rename」；损坏文件先改名保留，再从默认值继续。

use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use fs2::FileExt;
use serde_json::Value;

use crate::model::{now_ms, StateFile, STATE_VERSION};

const STATE_FILE: &str = "state.json";
const LOCK_FILE: &str = "state.lock";

pub struct StateStore {
    dir: PathBuf,
}

enum ParseFailure {
    Corrupt(String),
    Version(u64),
}

impl StateStore {
    pub fn open() -> Result<Self, String> {
        let dir = resolve_dir()?;
        Self::open_at(dir)
    }

    pub fn open_at(dir: PathBuf) -> Result<Self, String> {
        fs::create_dir_all(&dir)
            .map_err(|error| format!("创建数据目录 {} 失败：{error}", dir.display()))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&dir, fs::Permissions::from_mode(0o700));
        }
        Ok(Self { dir })
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    pub fn state_path(&self) -> PathBuf {
        self.dir.join(STATE_FILE)
    }

    fn lock_path(&self) -> PathBuf {
        self.dir.join(LOCK_FILE)
    }

    /// 只读。文件缺失时返回默认值；损坏时改名保留并回退到默认值。
    pub fn read(&self) -> Result<StateFile, String> {
        let _lock = self.lock()?;
        self.read_locked()
    }

    /// 读-改-写在同一把锁内完成。闭包返回 Err 时不写文件。
    pub fn update<T>(
        &self,
        mutate: impl FnOnce(&mut StateFile) -> Result<T, String>,
    ) -> Result<T, String> {
        let _lock = self.lock()?;
        let mut state = self.read_locked()?;
        let output = mutate(&mut state)?;
        state.version = STATE_VERSION;
        state.revision = state.revision.saturating_add(1);
        self.write_locked(&state)?;
        Ok(output)
    }

    fn lock(&self) -> Result<File, String> {
        let path = self.lock_path();
        let file = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .truncate(false)
            .open(&path)
            .map_err(|error| format!("打开锁文件 {} 失败：{error}", path.display()))?;
        file.lock_exclusive()
            .map_err(|error| format!("锁住 {} 失败：{error}", path.display()))?;
        Ok(file)
    }

    fn read_locked(&self) -> Result<StateFile, String> {
        let path = self.state_path();
        let text = match fs::read_to_string(&path) {
            Ok(text) => text,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Ok(StateFile::default())
            }
            Err(error) => return Err(format!("读取 {} 失败：{error}", path.display())),
        };
        match parse_state(&text) {
            Ok(mut state) => {
                state.sanitize();
                Ok(state)
            }
            Err(ParseFailure::Version(version)) => Err(format!(
                "状态文件 {} 版本 {version}，本版本只认识 {STATE_VERSION}；未覆盖",
                path.display()
            )),
            Err(ParseFailure::Corrupt(reason)) => {
                let backup = self.corrupt_backup_path();
                fs::rename(&path, &backup).map_err(|error| {
                    format!(
                        "状态文件 {} 损坏（{reason}），改名到 {} 也失败：{error}",
                        path.display(),
                        backup.display()
                    )
                })?;
                eprintln!(
                    "[soul-rest] 状态文件损坏（{reason}），已保留为 {}，从默认状态继续",
                    backup.display()
                );
                Ok(StateFile::default())
            }
        }
    }

    fn corrupt_backup_path(&self) -> PathBuf {
        let stamp = now_ms();
        let mut candidate = self.dir.join(format!("state.corrupt-{stamp}.json"));
        let mut suffix = 1;
        while candidate.exists() {
            candidate = self
                .dir
                .join(format!("state.corrupt-{stamp}-{suffix}.json"));
            suffix += 1;
        }
        candidate
    }

    fn write_locked(&self, state: &StateFile) -> Result<(), String> {
        let text = serde_json::to_string_pretty(state)
            .map_err(|error| format!("序列化状态失败：{error}"))?;
        let path = self.state_path();
        let tmp = self.dir.join(format!("state.json.tmp-{}", std::process::id()));
        {
            let mut file = File::create(&tmp)
                .map_err(|error| format!("写入 {} 失败：{error}", tmp.display()))?;
            file.write_all(text.as_bytes())
                .and_then(|_| file.write_all(b"\n"))
                .map_err(|error| format!("写入 {} 失败：{error}", tmp.display()))?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = file.set_permissions(fs::Permissions::from_mode(0o600));
            }
        }
        fs::rename(&tmp, &path).map_err(|error| {
            let _ = fs::remove_file(&tmp);
            format!("替换 {} 失败：{error}", path.display())
        })
    }
}

fn parse_state(text: &str) -> Result<StateFile, ParseFailure> {
    let value: Value = serde_json::from_str(text)
        .map_err(|error| ParseFailure::Corrupt(error.to_string()))?;
    let version = value.get("version").and_then(Value::as_u64).unwrap_or(0);
    if version > u64::from(STATE_VERSION) {
        return Err(ParseFailure::Version(version));
    }
    if version != u64::from(STATE_VERSION) {
        return Err(ParseFailure::Corrupt(format!(
            "版本 {version} 缺失或不是 {STATE_VERSION}"
        )));
    }
    serde_json::from_value(value).map_err(|error| ParseFailure::Corrupt(error.to_string()))
}

/// 数据目录：测试与开发可用 SOUL_REST_HOME 覆盖；否则用固定 bundle id 目录。
pub fn resolve_dir() -> Result<PathBuf, String> {
    if let Ok(value) = std::env::var("SOUL_REST_HOME") {
        if !value.trim().is_empty() {
            return Ok(PathBuf::from(value));
        }
    }
    #[cfg(windows)]
    if let Ok(value) = std::env::var("APPDATA") {
        if !value.trim().is_empty() {
            return Ok(PathBuf::from(value).join("space.soul.rest"));
        }
    }
    #[cfg(target_os = "macos")]
    if let Ok(value) = std::env::var("HOME") {
        if !value.trim().is_empty() {
            return Ok(PathBuf::from(value)
                .join("Library/Application Support")
                .join("space.soul.rest"));
        }
    }
    Err("找不到用户数据目录：设置 SOUL_REST_HOME 后重试".to_string())
}
