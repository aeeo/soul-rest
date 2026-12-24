use soul_rest_core::model::{Observation, Signals, StateFile, StatusReport, VideoKind};

#[test]
fn nil_optional_fields_are_serialized_as_null_with_keys_present() {
    let mut state = StateFile::default();
    state.heartbeat_ms = 0;
    state.signals = Signals::default();
    let report = StatusReport::from_state(&state, 0);
    let value = serde_json::to_value(&report).unwrap();
    let object = value.as_object().unwrap();
    assert!(object.contains_key("heartbeatAgeMs"));
    assert!(object["heartbeatAgeMs"].is_null());
    let signals = object["signals"].as_object().unwrap();
    for key in ["mouseAgeMs", "keyboardAgeMs", "videoApp"] {
        assert!(signals.contains_key(key), "signals 缺少字段 {key}");
        assert!(signals[key].is_null(), "signals.{key} 应为 null");
    }
    assert_eq!(signals["video"], "none");
    assert_eq!(signals["videoBasis"], "none");

    let probe = Observation::default();
    assert_eq!(probe.video, VideoKind::None);
    let value = serde_json::to_value(&probe).unwrap();
    let object = value.as_object().unwrap();
    for key in ["inputAgeMs", "mouseAgeMs", "keyboardAgeMs", "videoApp"] {
        assert!(object.contains_key(key), "probe 缺少字段 {key}");
        assert!(object[key].is_null(), "probe.{key} 应为 null");
    }
    assert_eq!(object["video"], "none");
    assert_eq!(object["videoBasis"], "none");
}
