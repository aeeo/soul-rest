#!/usr/bin/env node
/**
 * 组装 Windows x64 未签名便携版：
 *   build/windows-x64/{soul-rest.exe, soul-rest-cli.exe, soul-rest-mcp.exe, README.txt, LICENSE}
 *   dist/SoulRest-<版本>-windows-x64.zip
 *   dist/SHA256SUMS-windows-x64
 *
 * 只用 Node 内置模块与系统 cargo；不引入 npm 依赖。
 * 版本号唯一事实源是 Sources/SoulRestCore/Version.swift，并与 windows/Cargo.toml、
 * windows/tauri.conf.json、Resources/Info.plist 校验一致。
 *
 * 环境变量：
 *   EXPECTED_VERSION=tag 去掉 v 后的版本；不一致时失败（release 用）。
 */

import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const EXPECTED_VERSION = process.env.EXPECTED_VERSION || "";
const APP_ID = "space.soul.rest";
const TOOL_NAMES = [
  "soulrest_config_set",
  "soulrest_control",
  "soulrest_probe",
  "soulrest_status",
];

function fail(message) {
  console.error(`\n[package-windows] 失败：${message}`);
  process.exit(1);
}

function readVersion() {
  const swift = fs.readFileSync(path.join(ROOT, "Sources/SoulRestCore/Version.swift"), "utf8");
  const match = swift.match(/static let value = "([^"]+)"/);
  if (!match) fail("未能从 Sources/SoulRestCore/Version.swift 读出版本号");
  return match[1];
}

function run(command, args, options = {}) {
  console.log(`==> ${command} ${args.join(" ")}`);
  const result = spawnSync(command, args, {
    cwd: ROOT,
    stdio: "inherit",
    shell: false,
    ...options,
  });
  if (result.error) fail(`启动 ${command} 失败：${result.error.message}`);
  if (result.status !== 0) fail(`${command} 退出码 ${result.status}`);
}

function sha256(buffer) {
  return crypto.createHash("sha256").update(buffer).digest("hex");
}

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let index = 0; index < 256; index += 1) {
    let value = index;
    for (let bit = 0; bit < 8; bit += 1) {
      value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
    }
    table[index] = value >>> 0;
  }
  return table;
})();

function crc32(buffer) {
  let crc = 0xffffffff;
  for (let index = 0; index < buffer.length; index += 1) {
    crc = CRC_TABLE[(crc ^ buffer[index]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function dosDateTime(date) {
  const year = Math.max(1980, date.getFullYear());
  const time = ((date.getHours() & 0x1f) << 11)
    | ((date.getMinutes() & 0x3f) << 5)
    | ((date.getSeconds() >> 1) & 0x1f);
  const day = (((year - 1980) & 0x7f) << 9)
    | (((date.getMonth() + 1) & 0x0f) << 5)
    | (date.getDate() & 0x1f);
  return { time, day };
}

// 最小 ZIP 写入器：deflate + CRC32，UTF-8 文件名；不依赖 npm 包或系统 tar。
function buildZip(entries) {
  const { time, day } = dosDateTime(new Date());
  const chunks = [];
  const central = [];
  let offset = 0;
  for (const entry of entries) {
    const name = Buffer.from(entry.name, "utf8");
    const data = entry.data;
    const compressed = zlib.deflateRawSync(data, { level: 9 });
    const crc = crc32(data);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6);
    local.writeUInt16LE(8, 8);
    local.writeUInt16LE(time, 10);
    local.writeUInt16LE(day, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(compressed.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(name.length, 26);
    local.writeUInt16LE(0, 28);
    chunks.push(local, name, compressed);

    const header = Buffer.alloc(46);
    header.writeUInt32LE(0x02014b50, 0);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(20, 6);
    header.writeUInt16LE(0x0800, 8);
    header.writeUInt16LE(8, 10);
    header.writeUInt16LE(time, 12);
    header.writeUInt16LE(day, 14);
    header.writeUInt32LE(crc, 16);
    header.writeUInt32LE(compressed.length, 20);
    header.writeUInt32LE(data.length, 24);
    header.writeUInt16LE(name.length, 28);
    header.writeUInt16LE(0, 30);
    header.writeUInt16LE(0, 32);
    header.writeUInt16LE(0, 34);
    header.writeUInt16LE(0, 36);
    header.writeUInt32LE(0, 38);
    header.writeUInt32LE(offset, 42);
    central.push(header, name);

    offset += local.length + name.length + compressed.length;
  }
  const centralDirectory = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(0, 4);
  end.writeUInt16LE(0, 6);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(centralDirectory.length, 12);
  end.writeUInt32LE(offset, 16);
  end.writeUInt16LE(0, 20);
  return Buffer.concat([...chunks, centralDirectory, end]);
}

function zipEntryNames(zip) {
  let eocd = -1;
  for (let index = zip.length - 22; index >= 0; index -= 1) {
    if (zip.readUInt32LE(index) === 0x06054b50) {
      eocd = index;
      break;
    }
  }
  if (eocd < 0) fail("zip 缺少 EOCD");
  const count = zip.readUInt16LE(eocd + 10);
  let pointer = zip.readUInt32LE(eocd + 16);
  const names = [];
  for (let index = 0; index < count; index += 1) {
    if (zip.readUInt32LE(pointer) !== 0x02014b50) fail("zip 中央目录损坏");
    const nameLength = zip.readUInt16LE(pointer + 28);
    const extraLength = zip.readUInt16LE(pointer + 30);
    const commentLength = zip.readUInt16LE(pointer + 32);
    names.push(zip.subarray(pointer + 46, pointer + 46 + nameLength).toString("utf8"));
    pointer += 46 + nameLength + extraLength + commentLength;
  }
  return names;
}

const VERSION = readVersion();
if (EXPECTED_VERSION && EXPECTED_VERSION !== VERSION) {
  fail(`EXPECTED_VERSION=${EXPECTED_VERSION} 与 Version.swift 的 ${VERSION} 不一致`);
}
const tauriConf = JSON.parse(
  fs.readFileSync(path.join(ROOT, "windows/tauri.conf.json"), "utf8")
);
if (tauriConf.version !== VERSION) {
  fail(`windows/tauri.conf.json 版本 ${tauriConf.version} 与 Version.swift 的 ${VERSION} 不一致`);
}
const cargoToml = fs.readFileSync(path.join(ROOT, "windows/Cargo.toml"), "utf8");
const cargoVersion = (cargoToml.match(/^version = "([^"]+)"/m) || [])[1];
if (cargoVersion !== VERSION) {
  fail(`windows/Cargo.toml 版本 ${cargoVersion} 与 Version.swift 的 ${VERSION} 不一致`);
}
const infoPlist = fs.readFileSync(path.join(ROOT, "Resources/Info.plist"), "utf8");
const plistVersion = (
  infoPlist.match(/<key>CFBundleShortVersionString<\/key>\s*<string>([^<]+)<\/string>/) || []
)[1];
if (plistVersion !== VERSION) {
  fail(`Resources/Info.plist 版本 ${plistVersion} 与 Version.swift 的 ${VERSION} 不一致`);
}
if (process.platform !== "win32" || process.arch !== "x64") {
  fail(`Windows 便携版必须在 Windows x64 上构建（当前 ${process.platform}/${process.arch}）`);
}

run("cargo", [
  "build", "--release", "--locked", "--manifest-path", "windows/Cargo.toml",
  "--bin", "soul-rest-cli",
]);
run("cargo", [
  "build", "--release", "--locked", "--manifest-path", "windows/Cargo.toml",
  "--features", "gui", "--bin", "soul-rest",
]);
run("cargo", ["build", "--release", "--locked", "--manifest-path", "mcp/Cargo.toml"]);

const binaries = [
  {
    name: "soul-rest.exe",
    source: path.join(ROOT, "windows/target/release/soul-rest.exe"),
    note: "托盘应用（无主窗口）",
  },
  {
    name: "soul-rest-cli.exe",
    source: path.join(ROOT, "windows/target/release/soul-rest-cli.exe"),
    note: "命令行 status / config / control / probe",
  },
  {
    name: "soul-rest-mcp.exe",
    source: path.join(ROOT, "mcp/target/release/soul-rest-mcp.exe"),
    note: "MCP stdio 适配程序",
  },
];
for (const binary of binaries) {
  if (!fs.existsSync(binary.source)) fail(`缺少构建产物 ${binary.source}`);
}

const stage = path.join(ROOT, "build/windows-x64");
fs.rmSync(stage, { recursive: true, force: true });
fs.mkdirSync(stage, { recursive: true });
for (const binary of binaries) {
  fs.copyFileSync(binary.source, path.join(stage, binary.name));
}
fs.copyFileSync(path.join(ROOT, "LICENSE"), path.join(stage, "LICENSE"));

const cli = path.join(stage, "soul-rest-cli.exe");
const versionRun = spawnSync(cli, ["--version"], {
  encoding: "utf8",
  timeout: 20000,
  windowsHide: true,
});
if (
  versionRun.error
  || versionRun.status !== 0
  || (versionRun.stdout || "").trim() !== VERSION
) {
  fail(`soul-rest-cli.exe --version 输出 ${JSON.stringify(versionRun.stdout)} 与 ${VERSION} 不一致`);
}

const tmpHome = fs.mkdtempSync(path.join(os.tmpdir(), "soul-rest-package-"));
// fail() 直接退出时不会执行 finally，退出前也要同步清理本轮校验目录。
const cleanupValidation = () => fs.rmSync(tmpHome, { recursive: true, force: true });
process.once("exit", cleanupValidation);
try {
  const env = { ...process.env, SOUL_REST_HOME: tmpHome };
  const statusRun = spawnSync(cli, ["status", "--json"], {
    encoding: "utf8",
    env,
    windowsHide: true,
    timeout: 20000,
  });
  if (statusRun.status !== 0) {
    fail(`soul-rest-cli.exe status --json 退出码 ${statusRun.status}：${statusRun.stderr}`);
  }
  let report;
  try {
    report = JSON.parse(statusRun.stdout);
  } catch (error) {
    fail(`status --json 输出不是 JSON：${error.message}`);
  }
  if (
    report.version !== 1
    || report.app !== APP_ID
    || report.platform !== "windows"
    || report.appVersion !== VERSION
    || report.running !== false
  ) {
    fail("status --json 形状不符合契约");
  }
  const probeRun = spawnSync(cli, ["probe", "--json"], {
    encoding: "utf8",
    env,
    windowsHide: true,
    timeout: 30000,
  });
  if (probeRun.status !== 0) fail("soul-rest-cli.exe probe --json 失败");
  try {
    const probe = JSON.parse(probeRun.stdout);
    for (const key of ["inputAgeMs", "mouseAgeMs", "keyboardAgeMs", "video", "videoApp", "videoBasis"]) {
      if (!(key in probe)) fail(`probe --json 缺少字段 ${key}`);
    }
  } catch (error) {
    fail(`probe --json 输出不是 JSON：${error.message}`);
  }
} finally {
  process.off("exit", cleanupValidation);
  cleanupValidation();
}

const mcp = path.join(stage, "soul-rest-mcp.exe");
const mcpRun = spawnSync(mcp, ["--mcp-list"], {
  encoding: "utf8",
  windowsHide: true,
  env: { ...process.env, SOUL_APP_CLI: cli },
  timeout: 20000,
});
if (mcpRun.status !== 0) {
  fail(`soul-rest-mcp.exe --mcp-list 退出码 ${mcpRun.status}：${mcpRun.stderr}`);
}
const toolNames = JSON.parse(mcpRun.stdout).map((tool) => tool.name).sort();
if (toolNames.join(",") !== TOOL_NAMES.join(",")) {
  fail(`MCP 工具清单不符：${toolNames.join(",")}`);
}

const readme = `SoulRest ${VERSION} — Windows x64 便携版（未签名预览）
============================================================

支持：Windows 10 1903+ / Windows 11，仅 x64。不提供 ARM64、MSI、代码签名与自动更新。
运行库：GUI 需要 Microsoft Edge WebView2 Runtime（Windows 11 自带；Windows 10 通常随 Edge
已安装，缺失时请从微软官网安装：
https://developer.microsoft.com/microsoft-edge/webview2/ ）。
包内 exe 已静态链接 C 运行库，不需要另装 VC++ Redistributable。
未签名：首次运行可能被 SmartScreen 拦下，点「更多信息」→「仍要运行」。
应用不联网、不需要管理员权限。

压缩包内文件
------------
soul-rest.exe        托盘应用：正常启动只在系统托盘出现一片叶子。左键点托盘打开面板，
                     右键菜单有「打开面板 / 退出」。
soul-rest-cli.exe    命令行：status / config / control / probe / --version；加 --json 给脚本读。
soul-rest-mcp.exe    MCP（stdio）适配程序：由 MCP 客户端按需启动，默认调用同目录的
                     soul-rest-cli.exe（可用环境变量 SOUL_APP_CLI 覆盖）。
LICENSE              AGPL-3.0-only 许可证全文。
README.txt           本文件。

使用
----
1. 解压到任意目录（不需要安装）。
2. 双击 soul-rest.exe：托盘出现叶子图标。默认每 45 分钟提醒一次，休息 5 分钟。
   到点会弹出应用自己绘制的提醒卡片（不是 Windows 系统通知），可以直接开始休息或稍后 5 分钟。
3. 面板里可看到倒计时、鼠标/键盘空闲时间、视频是否正在播放、今日专注与休息统计；
   可以开始休息、暂停提醒、在设置里调整提醒间隔 / 休息时长 / 离开判定等。
4. 命令行（PowerShell / cmd）：
     .\\soul-rest-cli.exe status --json
     .\\soul-rest-cli.exe config set --work-minutes 50 --rest-minutes 10 --json
     .\\soul-rest-cli.exe control --action start-break --json
     .\\soul-rest-cli.exe probe --json
   退出码：0 成功 / 1 其他失败 / 2 参数错误 / 3 应用未运行 / 4 设置不合法 /
           5 等待应用处理超时 / 6 当前状态不允许该动作。
5. MCP 客户端：command 指向 soul-rest-mcp.exe，args 为 ["--mcp-stdio"]；
   soul-rest-mcp.exe --mcp-list 列出四个工具：
   soulrest_status / soulrest_config_set / soulrest_control / soulrest_probe。
   应用未运行时控制类工具会返回错误；配置可以先于应用写入。

检测口径与限制
--------------
- 键鼠只看最近输入空闲时间（GetLastInputInfo）、光标位置与鼠标按键状态；不读取键值。
- 视频看 Windows 媒体会话（GSMTC / GlobalSystemMediaTransportControls）：
  PlaybackStatus 为 Playing 且 PlaybackType 为 Video 才算视频；Music 与 Unknown 分开报告。
  只读取媒体会话的应用标识用于显示来源，不读取视频标题、网址或媒体内容。
  某些浏览器、播放器或网页不发布媒体会话时无法检测视频，界面会显示未播放或无法检测；
  这不是“没有播放”，而是系统没有可读的会话。
- 键盘、鼠标和视频都静止满“离开判定”时长后暂停倒计时；离开满一个休息时长且开启自动休息时，
  记为完成一次休息。视频播放时继续计时可以单独关闭。
- 关闭“休息浮层”时，开始休息会改用屏幕角落的小卡片倒计时，不会显示全屏。
- 提醒卡片与休息浮层都是应用自己的窗口，不是 Windows 系统通知；关闭“到点提醒”后不会显示卡片，
  也不会有提示音（提示音还需要“提示音”开关打开）。
- 提醒间隔和休息时长修改后，当前这一轮继续按旧周期走，下一轮生效；离开判定立即生效。
- 重新打开应用会开始新的一轮专注；今日专注与休息统计保存在同一份 state.json 中。
- 关闭面板只是隐藏；要真正退出请用托盘右键菜单的“退出”。
- “登录时启动”由应用设置界面写入 HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run。
  移动解压目录或删除 exe 后该启动项会失效，需要重新开关或删除。

验收开关（可选）
----------------
  soul-rest.exe --show-panel
      启动后约半秒显示面板，进程保持运行直到被关闭，便于截图验收。

隐私
----
只判断有没有活动、是否在播放媒体、媒体类型与来源应用；不保存按键内容、鼠标轨迹、
视频标题或网址，不联网、不上传数据、不收集遥测。
状态与设置保存在 %APPDATA%\\space.soul.rest\\state.json；测试可用 SOUL_REST_HOME 覆盖目录。
同一份状态由 GUI、CLI 和 MCP 共用；迁移或手工编辑前请先退出应用。
应用只创建一个 GUI 实例；同时再启动会弹出提示，不会产生第二个计时器。

构建与许可
----------
源码与问题反馈：https://github.com/aeeo/soul-rest
从源码构建（Windows x64，需 Rust 1.92+ / MSVC Build Tools / WebView2 Runtime / Node 24）：
  node scripts/package-windows.mjs
许可：AGPL-3.0-only。Copyright © 2026 aeeo。
`;
fs.writeFileSync(path.join(stage, "README.txt"), readme, "utf8");

const zipName = `SoulRest-${VERSION}-windows-x64.zip`;
const entries = [
  { name: "soul-rest-windows-x64/README.txt", data: fs.readFileSync(path.join(stage, "README.txt")) },
  { name: "soul-rest-windows-x64/LICENSE", data: fs.readFileSync(path.join(stage, "LICENSE")) },
  ...binaries.map((binary) => ({
    name: `soul-rest-windows-x64/${binary.name}`,
    data: fs.readFileSync(path.join(stage, binary.name)),
  })),
];
const zip = buildZip(entries);
const names = zipEntryNames(zip);
const expectedNames = entries.map((entry) => entry.name).sort();
if (names.slice().sort().join("|") !== expectedNames.join("|")) {
  fail(`zip 内容校验失败：${names.join(", ")}`);
}

const dist = path.join(ROOT, "dist");
fs.mkdirSync(dist, { recursive: true });
const zipPath = path.join(dist, zipName);
fs.writeFileSync(zipPath, zip);
const checksumPath = path.join(dist, "SHA256SUMS-windows-x64");
fs.writeFileSync(checksumPath, `${sha256(zip)}  ${zipName}\n`, "utf8");

console.log("\n打包完成：");
console.log(`  版本：${VERSION}（Sources/SoulRestCore/Version.swift）`);
for (const binary of binaries) {
  const file = path.join(stage, binary.name);
  const bytes = fs.statSync(file).size;
  console.log(
    `  ${binary.name}  ${(bytes / 1024).toFixed(1)} KiB  sha256=${sha256(fs.readFileSync(file))}`
  );
}
console.log(
  `  ${path.relative(ROOT, path.join(stage, "README.txt"))}  ${fs.statSync(path.join(stage, "README.txt")).size} B`
);
console.log(`  暂存目录：${path.relative(ROOT, stage)}`);
console.log(
  `  ${path.relative(ROOT, zipPath)}  ${(zip.length / 1024 / 1024).toFixed(2)} MiB  sha256=${sha256(zip)}`
);
console.log(`  ${path.relative(ROOT, checksumPath)}`);
console.log(`  MCP 工具：${toolNames.join(", ")}`);
console.log("注意：未签名、仅 x64；提醒卡片和休息浮层是应用自有窗口，不是系统通知。");
