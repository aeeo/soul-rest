//! 灵魂小憩的 MCP 适配程序（stdio）。
//!
//! 它只做一件事：把 MCP 工具调用换成一次 `soul-rest-cli --json` 调用，再原样返回结果。
//! 业务与状态都在应用的 core/CLI 里，这里不重复实现，也不另外启动计时引擎。

use std::path::PathBuf;
use std::process::Command;

use rmcp::handler::server::router::tool::ToolRouter;
use rmcp::handler::server::wrapper::Parameters;
use rmcp::schemars::JsonSchema;
use rmcp::{tool, tool_handler, tool_router, ServerHandler, ServiceExt};
use serde::Deserialize;

const APP_ID: &str = "space.soul.rest";
const CLI_NAME: &str = "soul-rest-cli";

fn requested(flag: &str) -> bool {
    std::env::args().skip(1).any(|arg| arg == flag)
}

#[derive(Clone)]
struct Server {
    tool_router: ToolRouter<Self>,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct EmptyArgs {}

#[derive(Debug, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct ConfigSetArgs {
    /// 连续用屏多少分钟后提醒；15–120 分钟
    work_minutes: Option<u32>,
    /// 一次休息多少分钟；1–30 分钟
    rest_minutes: Option<u32>,
    /// 键鼠与视频都静止多久后暂停计时；1–15 分钟
    idle_minutes: Option<u32>,
    /// 视频播放时是否继续计时
    video_counts: Option<bool>,
    /// 离开达到一次休息时长后，回来是否自动算作完成一次休息
    idle_auto_break: Option<bool>,
    /// 到点时是否在屏幕角落显示提醒卡片
    remind: Option<bool>,
    /// 休息时是否显示全屏浮层；关闭时改用小提醒卡片
    overlay: Option<bool>,
    /// 到点时是否播放系统提示音
    sound: Option<bool>,
}

#[derive(Debug, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
enum ControlAction {
    StartBreak,
    FinishBreak,
    SkipBreak,
    Snooze,
    Pause,
    Resume,
}

impl ControlAction {
    fn as_str(&self) -> &'static str {
        match self {
            Self::StartBreak => "start-break",
            Self::FinishBreak => "finish-break",
            Self::SkipBreak => "skip-break",
            Self::Snooze => "snooze",
            Self::Pause => "pause",
            Self::Resume => "resume",
        }
    }
}

#[derive(Debug, Deserialize, JsonSchema)]
struct ControlArgs {
    /// 要执行的控制动作
    action: ControlAction,
}

impl Server {
    fn new() -> Self {
        Self {
            tool_router: Self::tool_router(),
        }
    }
}

#[tool_router]
impl Server {
    #[tool(
        name = "soulrest_status",
        description = "读取灵魂小憩当前状态：是否运行、阶段、剩余时间、今日专注与休息、检测信号和设置。只读。"
    )]
    async fn soulrest_status(&self, Parameters(_): Parameters<EmptyArgs>) -> Result<String, String> {
        call_cli(&["status".to_string()])
    }

    #[tool(
        name = "soulrest_config_set",
        description = "修改灵魂小憩设置并写入应用正在使用的 state.json；只传要改的字段。提醒间隔和休息时长在下一轮生效。不控制开机启动。"
    )]
    async fn soulrest_config_set(
        &self,
        Parameters(args): Parameters<ConfigSetArgs>,
    ) -> Result<String, String> {
        let mut argv = vec!["config".to_string(), "set".to_string()];
        if let Some(value) = args.work_minutes {
            argv.extend(["--work-minutes".to_string(), value.to_string()]);
        }
        if let Some(value) = args.rest_minutes {
            argv.extend(["--rest-minutes".to_string(), value.to_string()]);
        }
        if let Some(value) = args.idle_minutes {
            argv.extend(["--idle-minutes".to_string(), value.to_string()]);
        }
        if let Some(value) = args.video_counts {
            argv.extend(["--video-counts".to_string(), value.to_string()]);
        }
        if let Some(value) = args.idle_auto_break {
            argv.extend(["--idle-auto-break".to_string(), value.to_string()]);
        }
        if let Some(value) = args.remind {
            argv.extend(["--remind".to_string(), value.to_string()]);
        }
        if let Some(value) = args.overlay {
            argv.extend(["--overlay".to_string(), value.to_string()]);
        }
        if let Some(value) = args.sound {
            argv.extend(["--sound".to_string(), value.to_string()]);
        }
        call_cli(&argv)
    }

    #[tool(
        name = "soulrest_control",
        description = "控制正在运行的灵魂小憩：开始休息、完成休息、跳过本次、稍后 5 分钟、暂停提醒或继续。应用未运行时返回错误。"
    )]
    async fn soulrest_control(
        &self,
        Parameters(args): Parameters<ControlArgs>,
    ) -> Result<String, String> {
        call_cli(&[
            "control".to_string(),
            "--action".to_string(),
            args.action.as_str().to_string(),
        ])
    }

    #[tool(
        name = "soulrest_probe",
        description = "读取一次平台检测结果：鼠标、键盘空闲时间、是否检测到视频或音乐播放及来源应用；不读取键值、鼠标轨迹、视频标题或网址。只读。"
    )]
    async fn soulrest_probe(&self, Parameters(_): Parameters<EmptyArgs>) -> Result<String, String> {
        call_cli(&["probe".to_string()])
    }
}

#[tool_handler(router = self.tool_router)]
impl ServerHandler for Server {}

/// 解析 CLI 路径：装进 .app／Windows 目录后与适配程序同目录；开发构建可用 SOUL_APP_CLI 覆盖。
fn cli_path() -> Result<PathBuf, String> {
    if let Ok(value) = std::env::var("SOUL_APP_CLI") {
        if !value.trim().is_empty() {
            return Ok(PathBuf::from(value));
        }
    }
    let exe = std::env::current_exe().map_err(|error| format!("取自身路径失败：{error}"))?;
    let dir = exe
        .parent()
        .ok_or_else(|| "取自身目录失败".to_string())?;
    #[cfg(windows)]
    let name = format!("{CLI_NAME}.exe");
    #[cfg(not(windows))]
    let name = CLI_NAME.to_string();
    Ok(dir.join(name))
}

/// 调一次 CLI 并返回它的 JSON。业务失败以字符串错误返回，不伪装成成功结果。
/// CLI 的错误报告形状是 `{ "error": { "message": ... } }`，优先读它。
fn cli_error_message(stdout: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(stdout).ok()?;
    value
        .get("error")
        .and_then(|error| error.get("message"))
        .and_then(serde_json::Value::as_str)
        .map(str::to_string)
}

fn call_cli(args: &[String]) -> Result<String, String> {
    let path = cli_path()?;
    if !path.exists() {
        return Err(format!(
            "找不到应用 CLI：{}。开发构建请设置 SOUL_APP_CLI 或先运行构建脚本",
            path.display()
        ));
    }
    let output = Command::new(&path)
        .args(args)
        .arg("--json")
        .env("SOUL_APP_ID", APP_ID)
        .output()
        .map_err(|error| format!("启动 {} 失败：{error}", path.display()))?;
    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        let json_message = cli_error_message(&stdout);
        return Err(if let Some(message) = json_message {
            message
        } else if !stderr.is_empty() {
            stderr
        } else if !stdout.is_empty() {
            stdout
        } else {
            format!("{} 退出码 {:?}", path.display(), output.status.code())
        });
    }
    serde_json::from_str::<serde_json::Value>(&stdout)
        .map_err(|error| format!("CLI 输出不是 JSON：{error}"))?;
    Ok(stdout)
}

fn print_declaration() -> i32 {
    let tools: Vec<serde_json::Value> = Server::new()
        .tool_router
        .list_all()
        .iter()
        .map(|tool| {
            serde_json::json!({
                "name": tool.name,
                "description": tool.description,
                "inputSchema": tool.input_schema,
            })
        })
        .collect();
    match serde_json::to_string_pretty(&tools) {
        Ok(text) => {
            println!("{text}");
            0
        }
        Err(error) => {
            eprintln!("[mcp] 工具声明序列化失败：{error}");
            1
        }
    }
}

fn main() {
    if requested("--mcp-list") {
        std::process::exit(print_declaration());
    }
    if !requested("--mcp-stdio") {
        eprintln!("[mcp] 用法：soul-rest-mcp --mcp-stdio | --mcp-list");
        std::process::exit(2);
    }

    let runtime = match tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
    {
        Ok(runtime) => runtime,
        Err(error) => {
            eprintln!("[mcp] 建 tokio runtime 失败：{error}");
            std::process::exit(1);
        }
    };
    let code = runtime.block_on(async move {
        let service = match Server::new().serve(rmcp::transport::stdio()).await {
            Ok(service) => service,
            Err(error) => {
                eprintln!("[mcp] 握手失败：{error}");
                return 1;
            }
        };
        match service.waiting().await {
            Ok(_) => 0,
            Err(error) => {
                eprintln!("[mcp] 服务异常结束：{error}");
                1
            }
        }
    });
    std::process::exit(code);
}

#[cfg(test)]
mod tests {
    use super::cli_error_message;

    #[test]
    fn reads_cli_error_message_from_nested_error_object() {
        let stdout = r#"{"version":1,"error":{"code":"action-not-allowed","message":"当前已在休息中"}}"#;
        assert_eq!(
            cli_error_message(stdout).as_deref(),
            Some("当前已在休息中")
        );
        // 顶层 message 不是错误报告契约的一部分。
        assert_eq!(cli_error_message(r#"{"message":"wrong level"}"#), None);
        assert_eq!(cli_error_message("not json"), None);
    }
}
