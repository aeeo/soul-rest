use std::fs;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

use soul_rest_core::model::{Phase, Settings};
use soul_rest_core::store::StateStore;

fn temp_dir(name: &str) -> PathBuf {
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let dir = std::env::temp_dir().join(format!(
        "soul-rest-{name}-{}-{stamp}",
        std::process::id()
    ));
    fs::create_dir_all(&dir).unwrap();
    dir
}

#[test]
fn update_persists_settings_and_increments_revision() {
    let dir = temp_dir("store");
    let store = StateStore::open_at(dir.clone()).unwrap();
    let initial = store.read().unwrap();
    assert_eq!(initial.revision, 0);
    let written = store
        .update(|state| {
            state.settings.work_minutes = 50;
            state.phase = Phase::Paused;
            Ok(state.revision)
        })
        .unwrap();
    assert_eq!(written, 0);
    let state = store.read().unwrap();
    assert_eq!(state.revision, 1);
    assert_eq!(state.settings.work_minutes, 50);
    assert_eq!(state.phase, Phase::Paused);
    // 写入不保留新值以外的运行时状态之外的东西：下一次 update 继续递增。
    store
        .update(|state| {
            state.settings.rest_minutes = 7;
            Ok(())
        })
        .unwrap();
    let state = store.read().unwrap();
    assert_eq!(state.revision, 2);
    assert_eq!(state.settings.rest_minutes, 7);
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn corrupt_file_is_preserved_and_defaults_used() {
    let dir = temp_dir("corrupt");
    let store = StateStore::open_at(dir.clone()).unwrap();
    fs::write(store.state_path(), "{ not valid json").unwrap();
    let state = store.read().unwrap();
    assert_eq!(state.settings, Settings::default());
    let backups: Vec<_> = fs::read_dir(&dir)
        .unwrap()
        .filter_map(|entry| entry.ok())
        .map(|entry| entry.file_name().to_string_lossy().to_string())
        .filter(|name| name.starts_with("state.corrupt-"))
        .collect();
    assert_eq!(backups.len(), 1);
    // 新状态可以继续写入，不回写损坏文件。
    store
        .update(|state| {
            state.settings.work_minutes = 60;
            Ok(())
        })
        .unwrap();
    assert_eq!(store.read().unwrap().settings.work_minutes, 60);
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn future_version_is_not_overwritten() {
    let dir = temp_dir("future");
    let store = StateStore::open_at(dir.clone()).unwrap();
    fs::write(store.state_path(), r#"{"version":2,"settings":{}}"#).unwrap();
    assert!(store.read().is_err());
    assert!(fs::read_to_string(store.state_path())
        .unwrap()
        .contains("\"version\":2"));
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn missing_or_zero_version_is_preserved_as_corrupt_and_defaults_used() {
    for (name, contents) in [
        ("missing-version", r#"{"settings":{"workMinutes":60}}"#),
        ("zero-version", r#"{"version":0,"settings":{"workMinutes":60}}"#),
    ] {
        let dir = temp_dir(name);
        let store = StateStore::open_at(dir.clone()).unwrap();
        fs::write(store.state_path(), contents).unwrap();
        let state = store.read().unwrap();
        assert_eq!(state.settings, Settings::default());
        let backups: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .filter_map(|entry| entry.ok())
            .map(|entry| entry.file_name().to_string_lossy().to_string())
            .filter(|name| name.starts_with("state.corrupt-"))
            .collect();
        assert_eq!(backups.len(), 1, "{name} 应保留为损坏文件");
        assert!(!store.state_path().exists());
        let _ = fs::remove_dir_all(&dir);
    }
}
