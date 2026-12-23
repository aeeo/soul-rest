use std::env;
use std::fs;
use std::path::PathBuf;

/// 版本号唯一事实源是 `Sources/SoulRestCore/Version.swift`。
/// Windows 的 Cargo 版本与 Swift 的 App 版本必须在同一提交里一致。
fn read_version() -> String {
    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
    let version_file = manifest_dir.join("../Sources/SoulRestCore/Version.swift");
    println!("cargo:rerun-if-changed={}", version_file.display());
    let text = fs::read_to_string(&version_file)
        .unwrap_or_else(|error| panic!("读取 {} 失败：{error}", version_file.display()));
    let version = text
        .lines()
        .find_map(|line| {
            let line = line.trim();
            line.split_once("static let value = \"")
                .and_then(|(_, rest)| rest.split_once('"').map(|(value, _)| value))
        })
        .unwrap_or_else(|| panic!("{} 里找不到 static let value", version_file.display()));
    let cargo_version = env::var("CARGO_PKG_VERSION").expect("CARGO_PKG_VERSION");
    if version != cargo_version {
        panic!(
            "windows/Cargo.toml 版本 {cargo_version} 与 Version.swift 的 {version} 不一致"
        );
    }
    version.to_string()
}

fn main() {
    let version = read_version();
    println!("cargo:rustc-env=SOUL_REST_VERSION={version}");
    // 只有 GUI feature 才生成 Tauri 资源；CLI 与单元测试不依赖 Tauri 构建脚本。
    if env::var_os("CARGO_FEATURE_GUI").is_some() {
        tauri_build::build();
    }
}
