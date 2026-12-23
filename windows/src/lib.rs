//! 灵魂小憩的 Windows 实现核心。
//!
//! 状态机、状态文件与 CLI 只写一份：GUI 命令、CLI 与测试都调用这里。
//! MCP 适配程序（仓库根的 `mcp/`）通过同一份 CLI JSON 访问本实现。

pub mod cli;
pub mod engine;
pub mod model;
pub mod store;

#[cfg(windows)]
pub mod platform;

#[cfg(all(windows, feature = "gui"))]
pub mod app;

pub use model::{platform_name, APP_ID, APP_NAME, VERSION};
