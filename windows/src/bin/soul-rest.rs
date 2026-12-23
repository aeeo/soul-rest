#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    #[cfg(feature = "gui")]
    {
        soul_rest_core::app::run();
    }
    #[cfg(not(feature = "gui"))]
    {
        eprintln!("soul-rest 需要以 --features gui 构建");
        std::process::exit(2);
    }
}
