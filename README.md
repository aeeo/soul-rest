# 灵魂小憩 · SoulRest

长时间盯着屏幕，眼睛和肩颈最先察觉。灵魂小憩在菜单栏（macOS）或系统托盘（Windows）里安静计时，到点提醒你起身；不打断你正在做的事，也不会把你锁在休息页里。

**macOS 14+** · **Windows 10 1903+ / Windows 11（x64，需 WebView2 Runtime）** · [MIT](LICENSE) · 0.1.0 预览

## 为什么这样做

- **安静**：不强制休息，不锁屏，不弹系统通知。到点该休息时，先给你一张角落里的卡片；想继续就把提醒往后推，准备好再开始。
- **隐私优先**：只看“有没有键鼠活动、是否在播媒体”，不读取按键内容、鼠标轨迹、视频标题或网址，不联网、不上传数据、不收集遥测。
- **本地单一数据源**：GUI、命令行和 MCP 共用同一份 `state.json` 和同一个状态机实现，自动化不会在另一份内存里算出不一致的结论。
- **双端同行为**：macOS 用 Swift 6 + SwiftUI / AppKit，Windows 用 Tauri 2 + Rust；两端共享默认值、JSON 字段、CLI 参数与退出码。

## 能做什么

- 菜单栏 / 托盘的叶子图标旁显示倒计时，左键或点击打开面板；右键菜单可以打开面板或退出。
- 面板显示当前阶段、剩余时间、本轮进度、鼠标最近活动、键盘最近活动和视频播放状态，并给出“休息一下 / 暂停提醒 / 稍后 5 分钟 / 继续计时”等操作。
- 到点时在屏幕角落弹出**应用自己绘制的提醒卡片**（不是 Windows / macOS 系统通知），可直接开始休息或推迟 5 分钟；提醒与提示音可分别关闭。
- 休息可显示全屏浮层（带圆环倒计时和提前完成的“完成休息 / 跳过本次”），关闭浮层时改用紧凑休息卡片；跳过不计入今日休息次数。
- 键鼠与视频都静止超过“离开判定”时长后自动暂停计时；离开满一个休息时长再回来且开启自动休息时，会记一次休息。
- 设置页可调整提醒间隔、休息时长、离开判定、视频计时、自动休息、到点提醒、休息浮层、提示音和登录时启动；界面修改直接写入当前状态文件。
- 今日专注秒数与休息次数在面板底部展示；跨天自动归零。没有长期历史、图表或账号。

## 第一次使用

### macOS

构建后运行：

```bash
open build/SoulRest.app
```

菜单栏出现叶子图标。左键点击打开面板；再次点击或点击外部收起。右键菜单有“打开面板 / 退出灵魂小憩”。应用是 `LSUIElement`，不会出现在 Dock。第一次打开如果被 Gatekeeper 拦下，请到“系统设置 → 隐私与安全性”允许，或在 Finder 里右键 App →“打开”。本地构建默认 ad-hoc 签名，重建后可能需要重新授权。

命令行在 App 内：

```bash
build/SoulRest.app/Contents/MacOS/soul-rest-cli status --json
build/SoulRest.app/Contents/MacOS/soul-rest-cli config set --work-minutes 50 --rest-minutes 10 --json
build/SoulRest.app/Contents/MacOS/soul-rest-cli probe --json
```

### Windows

解压后运行 `soul-rest.exe`。它只在系统托盘出现一片叶子，左键打开面板，再点或点击面板外部收起；右键菜单有“打开面板 / 退出”。关闭面板是隐藏，不是退出。需要 WebView2 Runtime；Windows 11 自带，Windows 10 通常随 Edge 已安装。预览包未签名，首次运行可能被 SmartScreen 拦下。包内 exe 已静态链接 C 运行库，不需要另装 VC++ Redistributable。

命令行在解压目录：

```powershell
.\soul-rest-cli.exe status --json
.\soul-rest-cli.exe config set --work-minutes 50 --rest-minutes 10 --json
.\soul-rest-cli.exe probe --json
```

`commands.build` 会生成 `dist/SoulRest-<版本>-windows-x64.zip` 与 `dist/SHA256SUMS-windows-x64`；包内还有 `README.txt` 与 `LICENSE`。发布包不包含 Node、Python 或完整浏览器引擎，只依赖系统 WebView2 Runtime。

## 计时与检测口径

默认值：每 **45** 分钟提醒、休息 **5** 分钟、离开判定 **3** 分钟、稍后 **5** 分钟。

| 信号 | 怎么判断 | 边界 |
| --- | --- | --- |
| 鼠标 | 最近一次输入空闲时间，加光标位置与鼠标按键状态 | 不记录轨迹，不读取点击目标 |
| 键盘 | 最近一次输入空闲时间 / 键盘事件源 | 不读取键值 |
| 视频 | Windows：系统媒体会话的播放状态 + 媒体类型 + 来源应用；macOS：全屏窗口与默认音频输出同时成立时推断 | 不是精确识别；见下节 |
| 离开 | 键鼠和视频都不再提供活动，且超过离开判定 | 应用自己“暂停”，不是睡眠或锁屏检测 |

状态机：

- 专注倒计时只在有活动（键鼠或计入的视频）时走；完全离开后先有 `idleMinutes` 宽限期，再进入“离开中”。
- 离开满 `restMinutes` 且“离开达到休息时长自动算一次休息”开启时，回来记为完成一次休息，并从新一轮开始；否则继续原来那一轮。
- 应用与系统之间的时间差超过 5 秒（例如电脑睡眠）不计时；心跳超过 15 秒没有更新，CLI 就认为应用没有在运行。
- 到点后可以“稍后 5 分钟”或开始休息。休息完成或提前“完成休息”计入今日休息次数，跳过不计入。
- 提醒间隔和休息时长修改后，当前这一轮继续用旧周期，下一轮使用新值；离开判定和开关类设置立即生效。
- 重新打开应用会开始新的一轮专注，今日统计保留。应用没有长期历史。

## 视频判断不是精确识别

- **Windows**：只读 `GlobalSystemMediaTransportControls` 的会话：`PlaybackStatus == Playing` 且媒体类型为 Video 时才算视频。Music 与 Unknown 分开记录；Unknown 不计入用屏。浏览器、播放器或网页如果不发布系统媒体会话，就无法判断，界面会显示“未播放”或“无法检测”，不把它当成“没有播放”。只取来源应用标识用于展示，不取标题、网址或媒体内容。
- **macOS**：没有系统级的“现在在播什么视频”接口。应用只把“有全屏窗口”与“默认输出正在播放音频”同时成立当作视频播放推断；只有音频或只有全屏窗口都只报告 `unknown`，不把音乐/未知媒体当视频计入。需要 macOS 14+ 的 CoreAudio 默认输出与 CGWindowList 查询；部分虚拟音频设备或全屏游戏可能误报/漏报。

这两种方式都只决定“是否把这段时间算进用屏”，不会读取屏幕内容。界面上的“视频播放中”是推断结果，不是对具体应用的识别。

## 命令行

两个平台的 CLI 共享参数、退出码与 JSON 契约：

```text
soul-rest-cli status [--json]
soul-rest-cli config get [--json]
soul-rest-cli config set [--json] [--work-minutes N] [--rest-minutes N]
   [--idle-minutes N] [--video-counts true|false] [--idle-auto-break true|false]
   [--remind true|false] [--overlay true|false] [--sound true|false]
soul-rest-cli control --action start-break|finish-break|skip-break|snooze|pause|resume [--json]
soul-rest-cli probe [--json]
soul-rest-cli --version
```

退出码：`0` 成功 / `1` 其他失败 / `2` 参数错误 / `3` 应用未运行 / `4` 设置不合法 / `5` 等待应用处理超时 / `6` 当前状态不允许该动作。

- `config` 不需要应用运行，会写同一份 `state.json`；登录时启动只能由应用设置页改。
- `control` 需要 GUI 正在运行且有新鲜心跳。指令写入 `pending`，GUI 在下一次 tick 拿到状态文件锁后处理，并在同一次状态写入里把 `applied` / `rejected` / `expired` 结果写进 `controlResults`；CLI 只按结果返回 0 或 6。等待超过 2.5 秒返回 5 并撤回自己的 `pending`；GUI 不执行超过 2 秒的请求，重开应用后的第一个 tick 会作废上一进程遗留的 `pending`。
- `status` 在应用未运行时仍返回完整报告，`running` 为 `false`、`displayState` 为 `stopped`；不会伪造运行状态。
- `status` / `config` / 错误报告带 `version: 1`；`probe` 返回一次平台观察（`inputAgeMs` 等字段，不带 `version`），字段只增不改。stdout 只有 JSON/协议，诊断写到 stderr。
- `probe` 只读一次当前平台检测结果，不写状态、不依赖 GUI。
- 范围：`workMinutes` 15–120，`restMinutes` 1–30，`idleMinutes` 1–15。

JSON 的形状：

```json
{
  "version": 1,
  "app": "space.soul.rest",
  "platform": "windows",
  "appVersion": "0.1.0",
  "running": true,
  "heartbeatAgeMs": 1234,
  "phase": "focus",
  "displayState": "focus",
  "remainingMs": 2400000,
  "cycleMs": 2700000,
  "snoozed": false,
  "settings": {},
  "signals": {},
  "today": {}
}
```

`platform` 在 macOS 为 `macos`、Windows 为 `windows`。`phase` 取 `focus` / `idle` / `due` / `rest` / `paused`；`displayState` 另有 `video` 与 `stopped`；`video` 取 `none` / `video` / `music` / `unknown` / `unavailable`；`videoBasis` 取 `none` / `mediaSession` / `fullscreenAudio` / `unavailable`。

## MCP

应用带一个原生 stdio MCP 适配程序，**只转发到 CLI**，不复制业务逻辑，不监听端口、不常驻后台。MCP 客户端启动它时只占用 stdio。

发布入口：

- macOS：`build/SoulRest.app/Contents/MacOS/soul-rest-mcp`
- Windows：`build\windows-x64\soul-rest-mcp.exe`

工具：

| 工具 | 作用 |
| --- | --- |
| `soulrest_status` | 读取当前状态，只读 |
| `soulrest_config_set` | 修改设置并立即写入状态文件；参数用 camelCase：`workMinutes`、`restMinutes`、`idleMinutes`、`videoCounts`、`idleAutoBreak`、`remind`、`overlay`、`sound` |
| `soulrest_control` | `start-break` / `finish-break` / `skip-break` / `snooze` / `pause` / `resume`；应用未运行时返回错误 |
| `soulrest_probe` | 读取一次平台检测结果，只读 |

客户端配置示例（command 指向原生入口，args 为 `--mcp-stdio`）：

```json
{
  "mcpServers": {
    "soul-rest": {
      "command": "D:\\path\\to\\soul-rest-mcp.exe",
      "args": ["--mcp-stdio"]
    }
  }
}
```

适配程序默认找同目录的 `soul-rest-cli`；开发构建可以用环境变量 `SOUL_APP_CLI` 覆盖。仓库内 `mcp/dev-bridge.mjs` 只是开发期转发入口，不进入发布包。

当前按仓库主分支约定，`project.json` 暂不登记 `entrypoints.mcpServer`，所以它不会自动出现在 soul-space 工作台的 MCP 工具列表；开发期用 `node mcp/dev-bridge.mjs --list` 检查，客户端按上面的配置直接指向原生入口。这样根 contracts job 在干净 Ubuntu 上不会因为原生 helper 未构建而失败；等仓库工作台支持自动构建原生 helper 后再登记。

## 数据与隐私

数据目录：

- macOS：`~/Library/Application Support/space.soul.rest/`
- Windows：`%APPDATA%\space.soul.rest\`
- 测试/开发用 `SOUL_REST_HOME` 覆盖目录；CLI、GUI 和 MCP 需要指向同一个目录。

目录里的内容：

- `state.json`：设置、当前阶段与剩余时间、周期长度、心跳、最近检测到的键鼠空闲时长、媒体类型与来源应用标识、今日专注秒数和休息次数、待处理的 CLI 控制命令。
- `state.lock`：短暂的跨进程写入锁。
- `gui.lock`：GUI 单实例锁；CLI/MCP 不占它。
- 损坏的 `state.json` 会先改名为 `state.corrupt-<时间>.json` 保留，再从默认值继续；版本比当前应用新的状态文件不会被覆盖。

不保存按键内容、鼠标轨迹、视频标题或网址；不联网、不上传数据、不收集遥测。应用不请求管理员权限；Windows 不注册服务、不写计划任务，macOS 不安装 LaunchAgent。登录时启动只在用户打开设置开关时由系统机制登记。

## 从源码构建

### macOS

需要 macOS 14+、支持 Swift 6 的 Xcode / Command Line Tools、Rust stable 与 Cargo、Node.js 24（用于统一签名脚本）。在仓库根目录执行：

```bash
cd soul-rest
swift test
./scripts/build-app.sh
open build/SoulRest.app
```

构建脚本先做 Swift release 构建，再把 MCP 适配程序编入 App。签名统一走 `node ../tools/mac-sign.mjs "$APP" --nested`；找不到本机签名身份时会退回 ad-hoc 并打印警告。正式分发还需要开发者证书与公证，当前 0.1.0 预览未提供。

可选自检（会启动菜单栏、打开面板、输出一行 JSON 后退出；需要图形会话）：

```bash
build/SoulRest.app/Contents/MacOS/soul-rest --selftest
```

### Windows

需要 Windows 10 1903+ / Windows 11 x64、Rust 1.92+（stable，MSVC 工具链，由锁定的 Tauri 2.13.1 决定 MSRV）/ MSVC Build Tools、Node.js 24、Microsoft Edge WebView2 Runtime。在仓库根目录执行：

```powershell
cd soul-rest
cargo test --locked --manifest-path windows/Cargo.toml
cargo test --locked --manifest-path mcp/Cargo.toml
node scripts/package-windows.mjs
.\build\windows-x64\soul-rest.exe
```

打包脚本依次构建 CLI、GUI（`--features gui`）和 MCP helper，暂存到 `build/windows-x64/`，再写出便携 zip 与校验和；不会生成 MSI，也不会签名。项目根的 `.cargo/config.toml` 让三个 exe 静态链接 C 运行库。脚本读取 `Sources/SoulRestCore/Version.swift` 的版本，并校验 `windows/Cargo.toml`、`windows/tauri.conf.json` 与本文件目录下的 `Resources/Info.plist` 一致。

## 自动验收

```bash
npm run accept -- soul-rest
```

`accept.mjs` 是自包含的协议 v1 验收脚本，写 `build/acceptance.json`。它检查实际上游产物：

- 平台安装包/便携目录可执行文件真实存在且是 Mach-O / PE；
- CLI `--version`、JSON 契约、默认值、配置写入、非法参数与非法设置退出码、未运行控制错误、当前阶段不允许控制返回 6、无 GUI 时超时返回 5 并撤回 pending、模拟 GUI 对端回写 applied / rejected 后的 0 / 6、`probe`；
- 原生 MCP 的 `initialize` → `tools/list` → `tools/call`，包含 `soulrest_status`、`soulrest_config_set` 写入后经 CLI 读取以及 unrunning 控制拒绝；
- Windows：zip 内容、CRC、SHA256SUMS 与暂存文件一致；
- Windows：三个 exe 的 PE 导入表不依赖 VCRUNTIME140 / MSVCP / CONCRT / VCCORLIB 等 VC++ 运行库；
- macOS：`.app` 的 `Info.plist`、`LSUIElement`、图标、嵌套可执行文件与 `codesign --verify`。

GUI 视觉、应用自有提醒卡与休息浮层的出现时机、多屏、登录项、提示音，以及真实 GUI 对 CLI/MCP 控制请求的执行链路属于人工检查，记录在 `manual` 中。产物不存在时验收失败，不打印静态清单冒充可用服务。

## 目录结构

```text
soul-rest/
  Package.swift                 macOS Swift 包（App、CLI、Core、Tests）
  .cargo/config.toml            Windows 发布产物静态链接 CRT
  Sources/SoulRestCore/         共享状态机、模型、存储、平台检测
  Sources/SoulRestApp/          菜单栏 App、SwiftUI 视图、提醒卡与休息浮层
  Sources/SoulRestCLI/          macOS CLI
  Tests/SoulRestCoreTests/      Swift 单元测试
  windows/                      Windows Tauri 2 + Rust：核心、托盘、Web 界面
  mcp/                          原生 stdio MCP 适配程序与开发转发入口
  Resources/                     macOS Info.plist、AppIcon.png（1024px 源）与 AppIcon.svg；.icns 构建时生成
  scripts/                      两端构建/打包脚本
  accept.mjs                    自包含验收
  project.json                  项目契约
  完整界面草稿 v1.html          已确认方向的可点击原型
```

原型里的右侧平台/状态控制台只用于评审，成品没有控制台。原型中“系统通知”的表示已改成应用自有的提醒卡片和全屏休息浮层。

## 已知边界

- 这是 **0.1.0 原型**：没有发布页、安装器、代码签名分发版、公证或自动更新；Windows 只有 x64 未签名便携 zip。
- Windows 本机已通过 `cargo test`（8 engine + 3 store + MCP helper）、打包、`accept.mjs`（CLI / MCP / zip / PE 静态 CRT / control 结果路径）和 `app:mcp` 检查；GUI 面板、设置和休息浮层此前在 WebView2 调试版本中核对过。真实 Windows GUI 上还用临时状态目录复核了 CLI pause/resume 的 applied、阶段不允许的 rejected、超过 2 秒的 expired 与重启作废遗留 pending。登录时启动、提示音与“自然等到到点”的提醒卡还需在发布包中人工复验。
- macOS 端已在 GitHub Actions 的 macos-15-intel runner 上通过 `swift test`（12 项，0 失败）与 `swift build`，并完成 .app 组装与图标生成；当前在共享 `tools/mac-sign.mjs` 的 `--nested` 签名阶段失败（先签主程序时 codesign 会按整包封存，而 CLI/MCP 尚未签），因此应用包未签名、验收未在 Mac 上运行；本机无 Swift / Xcode，arm64 与菜单栏、全屏空间和多屏等真机图形会话交互仍需在 Mac 上确认。
- 视频检测按上文的保守口径实现，漏报/误报都可能在；界面显示“未播放/无法检测”不表示一定没有播放。
- macOS 全屏浮层按每块屏幕创建覆盖窗；Windows 当前只创建一扇全屏窗，多显示器覆盖未实现。
- 应用图标目前是临时苔藓叶子版；正式绒绒工坊布标图标与发布物料尚未按品牌流程完成。
- 不读取系统锁屏/睡眠事件，只依赖心跳和 5 秒 tick 空档；锁屏期间的准确行为没有单独建模。
- 两个平台各自实现状态机，共享契约但不是共享二进制；改字段或阶段语义时必须同时改两端并重跑验收。

## 许可

本项目以 [MIT](LICENSE) 发布。Copyright © 2026 aeeo。
