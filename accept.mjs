#!/usr/bin/env node
/**
 * 灵魂小憩 自动验收（协议 v1，自包含，不 import 仓库 kit）。
 *
 * 只验证真实构建产物：
 *   - 平台安装包/便携目录与可执行文件
 *   - CLI 版本、JSON 契约、配置写入、错误退出码、probe
 *   - 原生 MCP 适配程序：真实 stdio initialize → tools/list → tools/call
 *   - Windows 便携 zip 的目录、CRC 与 SHA256SUMS
 *   - macOS .app 的 Info.plist、嵌套可执行文件与 codesign --verify
 *
 * 不验证 GUI 视觉与提醒出现时机：那需要图形会话与人工观察，写在 manual 里。
 * 产物不存在时失败，不打印静态清单或伪造成功。
 */

import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const IS_WINDOWS = process.platform === "win32";
const IS_MAC = process.platform === "darwin";
const APP_ID = "space.soul.rest";
const CLI_NAME = "soul-rest-cli";
const MCP_PROTOCOL = "2025-11-25";
const EXPECTED_TOOLS = [
  "soulrest_config_set",
  "soulrest_control",
  "soulrest_probe",
  "soulrest_status",
];
const MANUAL = [
  "真机 GUI：macOS 菜单栏弹出面板、设置页、到点提醒卡、全屏休息浮层，含多屏与系统全屏空间；需要 Mac 图形会话，未由本脚本覆盖",
  "真机 GUI：Windows 托盘面板、到点提醒卡、全屏休息浮层和关闭浮层后的紧凑休息卡；需要交互桌面，未由本脚本覆盖",
  "真机：Windows 登录时启动重启后生效并在设置页关闭；macOS SMAppService 登录后生效并在系统设置「登录项」允许",
  "真机：提示音、系统静音/专注模式、锁屏与休眠恢复后的计时表现",
  "真机 GUI：应用运行中，GUI 对 CLI/MCP control 的实际执行、拒绝与超时；验收以模拟对端覆盖 CLI 协议，指令处理由 Rust/Swift 单测覆盖，不启动真实 GUI",
];

const temps = [];
const checks = [];

function assert(condition, message) {
  if (!condition) throw new Error(message);
}

function expect(condition, message) {
  assert(condition, message);
}

function firstLine(text) {
  return String(text ?? "").split(/\r?\n/).find((line) => line.trim()) ?? "";
}

function readVersion() {
  const swift = fs.readFileSync(path.join(ROOT, "Sources/SoulRestCore/Version.swift"), "utf8");
  const match = swift.match(/static let value = "([^"]+)"/);
  if (!match) throw new Error("读不到 Sources/SoulRestCore/Version.swift 的版本号");
  return match[1];
}

function sha256(buffer) {
  return crypto.createHash("sha256").update(buffer).digest("hex");
}

function tempDirectory(name) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), `soul-rest-accept-${name}-`));
  temps.push(directory);
  return directory;
}

function cleanup() {
  for (const directory of temps.splice(0)) {
    try {
      fs.rmSync(directory, { recursive: true, force: true });
    } catch {
      // 清理失败不改变验收结论。
    }
  }
}

function git(args) {
  const result = spawnSync("git", args, {
    cwd: ROOT,
    encoding: "utf8",
    timeout: 15000,
    windowsHide: true,
    stdio: ["ignore", "pipe", "ignore"],
  });
  return result.status === 0 ? result.stdout.trim() : null;
}

function readFirstBytes(file, count = 4) {
  const descriptor = fs.openSync(file, "r");
  try {
    const buffer = Buffer.alloc(count);
    fs.readSync(descriptor, buffer, 0, count, 0);
    return buffer;
  } finally {
    fs.closeSync(descriptor);
  }
}

function isMachOBinary(file) {
  const bytes = readFirstBytes(file, 4);
  const value = bytes.readUInt32BE(0);
  return [0xfeedface, 0xfeedfacf, 0xcafebabe, 0xbebafeca, 0xcffaedfe].includes(value);
}

const VERSION = readVersion();
const cli = IS_WINDOWS
  ? path.join(ROOT, "build/windows-x64/soul-rest-cli.exe")
  : path.join(ROOT, "build/SoulRest.app/Contents/MacOS/soul-rest-cli");
const mcp = IS_WINDOWS
  ? path.join(ROOT, "build/windows-x64/soul-rest-mcp.exe")
  : path.join(ROOT, "build/SoulRest.app/Contents/MacOS/soul-rest-mcp");

function runCli(args, home, timeout = 20000) {
  const result = spawnSync(cli, args, {
    cwd: ROOT,
    encoding: "utf8",
    env: { ...process.env, SOUL_REST_HOME: home },
    windowsHide: true,
    timeout,
    maxBuffer: 8 * 1024 * 1024,
  });
  if (result.error) throw new Error(`启动 CLI 失败：${result.error.message}`);
  return result;
}

function readStateFile(filePath) {
  return JSON.parse(fs.readFileSync(filePath, "utf8"));
}

async function writeStateFile(filePath, state) {
  const tempPath = `${filePath}.accept-${process.pid}.tmp`;
  fs.writeFileSync(tempPath, `${JSON.stringify(state, null, 2)}\n`, "utf8");
  let lastError;
  for (let attempt = 0; attempt < 40; attempt += 1) {
    try {
      fs.renameSync(tempPath, filePath);
      return;
    } catch (error) {
      lastError = error;
      if (!["EPERM", "EBUSY", "EACCES"].includes(error.code)) break;
      await new Promise((resolve) => setTimeout(resolve, 25));
    }
  }
  try {
    fs.unlinkSync(tempPath);
  } catch {
    // 已清理
  }
  throw lastError;
}

async function freshControlState(home, phase) {
  jsonReport(
    runCli(["config", "set", "--work-minutes", "50", "--json"], home),
    "为 control 验收准备 state.json"
  );
  const statePath = path.join(home, "state.json");
  const state = readStateFile(statePath);
  state.heartbeatMs = Date.now();
  state.phase = phase;
  state.pending = [];
  state.controlResults = [];
  await writeStateFile(statePath, state);
  return statePath;
}

function spawnCliAsync(args, home, timeout = 20000) {
  const child = spawn(cli, args, {
    cwd: ROOT,
    env: { ...process.env, SOUL_REST_HOME: home },
    windowsHide: true,
  });
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", (chunk) => {
    stdout += chunk;
  });
  child.stderr.on("data", (chunk) => {
    stderr += chunk;
  });
  let settled = false;
  const exit = new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      try {
        child.kill();
      } catch {
        // 已退出
      }
      reject(new Error(`CLI 在 ${timeout}ms 内没有退出：${firstLine(stderr) || args.join(" ")}`));
    }, timeout);
    child.on("error", (error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      reject(error);
    });
    child.on("close", (code) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve({ status: code, stdout, stderr });
    });
  });
  return { child, exit };
}

async function waitForPending(statePath, timeout = 2000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    let state = null;
    try {
      state = readStateFile(statePath);
    } catch {
      state = null;
    }
    if (state && Array.isArray(state.pending) && state.pending.length > 0) {
      return state.pending[0];
    }
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  throw new Error("CLI 没有在 2 秒内写入 pending");
}

function jsonReport(result, label) {
  if (result.status !== 0) {
    throw new Error(
      `${label} 退出码 ${result.status}；${firstLine(result.stderr) || firstLine(result.stdout)}`
    );
  }
  try {
    return JSON.parse(result.stdout);
  } catch (error) {
    throw new Error(`${label} 的 stdout 不是 JSON：${error.message}`);
  }
}

function jsonError(result, expectedCode, label) {
  if (result.status !== expectedCode) {
    throw new Error(
      `${label} 应为退出码 ${expectedCode}，实际 ${result.status}；${firstLine(result.stderr)}`
    );
  }
  let report;
  try {
    report = JSON.parse(result.stdout);
  } catch (error) {
    throw new Error(`${label} 的错误输出不是 JSON：${error.message}`);
  }
  expect(report.version === 1, `${label} 缺少 version=1`);
  expect(report.error && typeof report.error.code === "string", `${label} 缺少 error.code`);
  expect(report.error && typeof report.error.message === "string" && report.error.message.trim(), `${label} 缺少 error.message`);
  return report.error.code;
}

function check(id, run) {
  checks.push({ id, run });
}

check("artifact", async () => {
  if (IS_WINDOWS) {
    const directory = path.join(ROOT, "build/windows-x64");
    for (const name of [
      "soul-rest.exe",
      "soul-rest-cli.exe",
      "soul-rest-mcp.exe",
      "README.txt",
      "LICENSE",
    ]) {
      const file = path.join(directory, name);
      assert(fs.existsSync(file), `缺少 Windows 产物：${path.relative(ROOT, file)}`);
      assert(fs.statSync(file).size > 0, `Windows 产物为空：${name}`);
    }
    for (const name of ["soul-rest.exe", "soul-rest-cli.exe", "soul-rest-mcp.exe"]) {
      const bytes = readFirstBytes(path.join(directory, name), 2);
      expect(bytes.toString("ascii") === "MZ", `${name} 不是 Windows PE 可执行文件`);
    }
    return "Windows 便携目录含 3 个 exe 与 README/LICENSE";
  }
  if (IS_MAC) {
    const app = path.join(ROOT, "build/SoulRest.app");
    assert(fs.existsSync(app), "缺少 macOS 产物：build/SoulRest.app");
    for (const name of ["soul-rest", "soul-rest-cli", "soul-rest-mcp"]) {
      const file = path.join(app, "Contents/MacOS", name);
      assert(fs.existsSync(file), `缺少 macOS 可执行文件：${name}`);
      assert(fs.statSync(file).size > 0, `macOS 可执行文件为空：${name}`);
      assert(Boolean(fs.statSync(file).mode & 0o111), `${name} 没有可执行权限`);
      expect(isMachOBinary(file), `${name} 不是 Mach-O 可执行文件`);
    }
    return "SoulRest.app 含 3 个 Mach-O 可执行文件";
  }
  throw new Error(`不支持的验收平台：${process.platform}`);
});

check("cli-version", async () => {
  const result = runCli(["--version"], tempDirectory("version"));
  expect(result.status === 0, `--version 退出码 ${result.status}`);
  expect(result.stdout.trim() === VERSION, `--version 输出 ${JSON.stringify(result.stdout.trim())}`);
  return VERSION;
});

check("cli-json-contract", async () => {
  const home = tempDirectory("cli");
  const status = jsonReport(runCli(["status", "--json"], home), "status --json");
  expect(status.version === 1, "status.version 不是 1");
  expect(status.app === APP_ID, `status.app 是 ${JSON.stringify(status.app)}`);
  expect(status.platform === (IS_WINDOWS ? "windows" : "macos"), `status.platform 是 ${JSON.stringify(status.platform)}`);
  expect(status.appVersion === VERSION, "status.appVersion 与 Version.swift 不一致");
  expect(status.running === false, "全新状态下 status.running 应为 false");
  expect(status.phase === "focus", `全新状态 phase 应为 focus，实际 ${status.phase}`);
  expect(status.displayState === "stopped", `未运行时 displayState 应为 stopped，实际 ${status.displayState}`);
  expect(status.settings && status.settings.workMinutes === 45, "默认 workMinutes 不是 45");
  expect(status.settings.restMinutes === 5, "默认 restMinutes 不是 5");
  expect(status.settings.idleMinutes === 3, "默认 idleMinutes 不是 3");
  expect(status.today && status.today.breaks === 0, "默认 today.breaks 不是 0");
  for (const key of [
    "version", "app", "platform", "appVersion", "running", "heartbeatAgeMs",
    "phase", "displayState", "remainingMs", "cycleMs", "snoozed", "settings",
    "signals", "today",
  ]) {
    expect(Object.hasOwn(status, key), `status 缺少字段 ${key}`);
  }
  expect(status.heartbeatAgeMs === null, "未运行时 heartbeatAgeMs 应为 null");
  for (const key of ["mouseAgeMs", "keyboardAgeMs", "video", "videoApp", "videoBasis"]) {
    expect(Object.hasOwn(status.signals, key), `status.signals 缺少字段 ${key}`);
  }
  expect(status.signals.mouseAgeMs === null, "signals.mouseAgeMs 应为 null");
  expect(status.signals.keyboardAgeMs === null, "signals.keyboardAgeMs 应为 null");
  expect(status.signals.videoApp === null, "signals.videoApp 应为 null");

  const config = jsonReport(runCli(["config", "get", "--json"], home), "config get --json");
  expect(config.version === 1, "config.version 不是 1");
  expect(config.settings.workMinutes === 45, "默认配置 workMinutes 不是 45");
  expect(config.settings.videoCounts === true, "默认 videoCounts 不是 true");
  expect(config.settings.autostart === false, "默认 autostart 不是 false");
  return "status/config get 字段与默认值符合契约";
});

check("cli-config-write", async () => {
  const home = tempDirectory("config");
  const set = jsonReport(
    runCli([
      "config", "set",
      "--work-minutes", "50",
      "--rest-minutes", "10",
      "--idle-minutes", "4",
      "--video-counts", "false",
      "--json",
    ], home),
    "config set"
  );
  expect(set.version === 1, "config set 返回版本不是 1");
  expect(set.settings.workMinutes === 50, "config set 未返回 workMinutes=50");
  expect(set.settings.restMinutes === 10, "config set 未返回 restMinutes=10");
  expect(set.settings.idleMinutes === 4, "config set 未返回 idleMinutes=4");
  expect(set.settings.videoCounts === false, "config set 未返回 videoCounts=false");

  const get = jsonReport(runCli(["config", "get", "--json"], home), "config get after set");
  expect(get.settings.workMinutes === 50, "config get 读不到 workMinutes=50");
  expect(get.settings.videoCounts === false, "config get 读不到 videoCounts=false");

  const statePath = path.join(home, "state.json");
  assert(fs.existsSync(statePath), "config set 没有写 state.json");
  const state = JSON.parse(fs.readFileSync(statePath, "utf8"));
  expect(state.version === 1, "state.json 版本不是 1");
  expect(state.settings.workMinutes === 50, "state.json 未保存 workMinutes=50");
  expect(state.pending.length === 0, "state.json 的 pending 应为空");
  expect(state.phase === "focus", "state.json 的 phase 应为 focus");

  const invalid = runCli(["config", "set", "--work-minutes", "5", "--json"], home);
  expect(jsonError(invalid, 4, "非法 workMinutes") === "invalid-settings", "非法 workMinutes 的错误码不是 invalid-settings");
  const afterInvalid = jsonReport(runCli(["config", "get", "--json"], home), "config get after invalid");
  expect(afterInvalid.settings.workMinutes === 50, "非法配置写进了 state.json");

  const badFlag = runCli(["config", "set", "--no-such-flag", "1", "--json"], home);
  expect(jsonError(badFlag, 2, "未知 config 参数") === "bad-args", "未知参数的错误码不是 bad-args");
  return "配置写入、拒绝非法值和参数错误均符合契约";
});

check("cli-control-not-running", async () => {
  const home = tempDirectory("control");
  const report = jsonReport(runCli(["status", "--json"], home), "status before control");
  expect(report.running === false, "未启动 GUI 时 running 应为 false");
  const control = runCli(["control", "--action", "pause", "--json"], home);
  expect(
    jsonError(control, 3, "应用未运行时 control") === "app-not-running",
    "未运行时的错误码不是 app-not-running"
  );
  return "control 在应用未运行时返回 3 / app-not-running";
});

check("cli-control-rejected", async () => {
  const home = tempDirectory("control-rejected");
  const statePath = await freshControlState(home, "focus");
  const control = runCli(["control", "--action", "finish-break", "--json"], home);
  expect(
    jsonError(control, 6, "阶段不允许的 control") === "action-not-allowed",
    "阶段不允许的错误码不是 action-not-allowed"
  );
  const state = readStateFile(statePath);
  expect(state.pending.length === 0, "被拒绝的 control 不应留下 pending");
  return "当前阶段不允许的动作返回 6 / action-not-allowed，不留下 pending";
});

check("cli-control-rest-start-break-rejected", async () => {
  const home = tempDirectory("control-rest-start-break");
  const statePath = await freshControlState(home, "rest");
  const control = runCli(["control", "--action", "start-break", "--json"], home);
  expect(
    jsonError(control, 6, "休息中再次 start-break") === "action-not-allowed",
    "休息中 start-break 的错误码不是 action-not-allowed"
  );
  const state = readStateFile(statePath);
  expect(state.phase === "rest", "休息中再次 start-break 不应改变 phase");
  expect(state.pending.length === 0, "被拒绝的 start-break 不应留下 pending");
  return "休息中 start-break 返回 6 / action-not-allowed";
});

check("cli-corrupt-version-fallback", async () => {
  for (const [name, text] of [
    ["missing-version", '{"settings":{"workMinutes":60}}'],
    ["zero-version", '{"version":0,"settings":{"workMinutes":60}}'],
  ]) {
    const home = tempDirectory(`corrupt-${name}`);
    fs.writeFileSync(path.join(home, "state.json"), `${text}\n`, "utf8");
    const status = jsonReport(
      runCli(["status", "--json"], home),
      `${name} 状态文件应回退默认`
    );
    expect(status.settings.workMinutes === 45, `${name} 应回退默认 workMinutes=45`);
    const backups = fs
      .readdirSync(home)
      .filter((entry) => entry.startsWith("state.corrupt-"));
    expect(backups.length === 1, `${name} 应保留一份损坏文件备份`);
  }
  return "version 缺失或为 0 按损坏文件保留并回退默认值";
});

check("cli-control-timeout", async () => {
  const home = tempDirectory("control-timeout");
  const statePath = await freshControlState(home, "focus");
  const control = runCli(["control", "--action", "pause", "--json"], home);
  expect(
    jsonError(control, 5, "没有 GUI 响应的 control") === "control-timeout",
    "超时的错误码不是 control-timeout"
  );
  const state = readStateFile(statePath);
  expect(state.pending.length === 0, "control 超时后没有撤回 pending");
  return "GUI 不响应时 control 返回 5，并撤回 pending";
});

check("cli-control-result-applied", async () => {
  const home = tempDirectory("control-result-applied");
  const statePath = await freshControlState(home, "focus");
  const proc = spawnCliAsync(["control", "--action", "pause", "--json"], home);
  try {
    const pending = await waitForPending(statePath);
    const state = readStateFile(statePath);
    state.pending = [];
    state.controlResults = [
      ...(state.controlResults || []),
      {
        id: pending.id,
        action: pending.action,
        status: "applied",
        message: "",
        completedAtMs: Date.now(),
      },
    ];
    state.phase = "paused";
    state.heartbeatMs = Date.now();
    await writeStateFile(statePath, state);
    const result = await proc.exit;
    const report = jsonReport(result, "模拟 GUI 已处理的 control");
    expect(report.phase === "paused", `control 成功后 phase 应为 paused，实际 ${report.phase}`);
    expect(report.running === true, "control 成功后心跳应仍为运行");
    const after = readStateFile(statePath);
    expect(after.pending.length === 0, "模拟 GUI 处理后的 pending 应为空");
    return "CLI 读取 applied 结果后返回 0 与当前状态";
  } finally {
    if (proc.child.exitCode === null) {
      try {
        proc.child.kill();
      } catch {
        // 已退出
      }
    }
    await proc.exit.catch(() => {});
  }
});

check("cli-control-result-rejected", async () => {
  const home = tempDirectory("control-result-rejected");
  const statePath = await freshControlState(home, "rest");
  const proc = spawnCliAsync(["control", "--action", "finish-break", "--json"], home);
  try {
    const pending = await waitForPending(statePath);
    const state = readStateFile(statePath);
    state.pending = [];
    state.phase = "focus";
    state.controlResults = [
      ...(state.controlResults || []),
      {
        id: pending.id,
        action: pending.action,
        status: "rejected",
        message: "当前不在休息中",
        completedAtMs: Date.now(),
      },
    ];
    state.heartbeatMs = Date.now();
    await writeStateFile(statePath, state);
    const result = await proc.exit;
    expect(
      jsonError(result, 6, "模拟 GUI 拒绝的 control") === "action-not-allowed",
      "拒绝结果的错误码不是 action-not-allowed"
    );
    return "CLI 读取 rejected 结果后返回 6 / action-not-allowed";
  } finally {
    if (proc.child.exitCode === null) {
      try {
        proc.child.kill();
      } catch {
        // 已退出
      }
    }
    await proc.exit.catch(() => {});
  }
});

check("probe", async () => {
  const home = tempDirectory("probe");
  const probe = jsonReport(
    runCli(["probe", "--json"], home, 30000),
    "probe --json"
  );
  for (const key of ["inputAgeMs", "mouseAgeMs", "keyboardAgeMs", "video", "videoApp", "videoBasis"]) {
    expect(Object.hasOwn(probe, key), `probe 缺少字段 ${key}`);
  }
  expect(
    ["none", "video", "music", "unknown", "unavailable"].includes(probe.video),
    `probe.video 不是已知枚举值：${probe.video}`
  );
  expect(
    ["none", "mediaSession", "fullscreenAudio", "unavailable"].includes(probe.videoBasis),
    `probe.videoBasis 不是已知枚举值：${probe.videoBasis}`
  );
  return `probe 可用（video=${probe.video}, basis=${probe.videoBasis}）`;
});

/* ---------- Windows zip ---------- */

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

function readZip(buffer) {
  let eocd = -1;
  for (let index = buffer.length - 22; index >= 0; index -= 1) {
    if (buffer.readUInt32LE(index) === 0x06054b50) {
      eocd = index;
      break;
    }
  }
  if (eocd < 0) throw new Error("zip 缺少 EOCD");
  const count = buffer.readUInt16LE(eocd + 10);
  let pointer = buffer.readUInt32LE(eocd + 16);
  const entries = new Map();
  for (let index = 0; index < count; index += 1) {
    if (buffer.readUInt32LE(pointer) !== 0x02014b50) throw new Error("zip 中央目录损坏");
    const method = buffer.readUInt16LE(pointer + 10);
    const crc = buffer.readUInt32LE(pointer + 16);
    const compressedSize = buffer.readUInt32LE(pointer + 20);
    const size = buffer.readUInt32LE(pointer + 24);
    const nameLength = buffer.readUInt16LE(pointer + 28);
    const extraLength = buffer.readUInt16LE(pointer + 30);
    const commentLength = buffer.readUInt16LE(pointer + 32);
    const localOffset = buffer.readUInt32LE(pointer + 42);
    const name = buffer.subarray(pointer + 46, pointer + 46 + nameLength).toString("utf8");
    if (buffer.readUInt32LE(localOffset) !== 0x04034b50) throw new Error(`zip 本地头损坏：${name}`);
    const localNameLength = buffer.readUInt16LE(localOffset + 26);
    const localExtraLength = buffer.readUInt16LE(localOffset + 28);
    const dataStart = localOffset + 30 + localNameLength + localExtraLength;
    const compressed = buffer.subarray(dataStart, dataStart + compressedSize);
    let data;
    if (method === 0) data = Buffer.from(compressed);
    else if (method === 8) data = zlib.inflateRawSync(compressed);
    else throw new Error(`zip 使用了未知压缩方法 ${method}：${name}`);
    if (data.length !== size) throw new Error(`zip 解压长度不符：${name}`);
    if (crc32(data) !== crc) throw new Error(`zip CRC 不符：${name}`);
    entries.set(name, data);
    pointer += 46 + nameLength + extraLength + commentLength;
  }
  return entries;
}

/** 读 PE 的导入 DLL 名（PE32 / PE32+，只用 Node 内置 Buffer，不依赖 dumpbin）。 */
function readPeImports(file) {
  const image = fs.readFileSync(file);
  if (image.length < 0x40 || image.readUInt16LE(0) !== 0x5a4d) {
    throw new Error(`${path.basename(file)} 不是 MZ 文件`);
  }
  const peOffset = image.readUInt32LE(0x3c);
  if (peOffset + 24 > image.length || image.readUInt32LE(peOffset) !== 0x00004550) {
    throw new Error(`${path.basename(file)} 的 PE 签名损坏`);
  }
  const coff = peOffset + 4;
  const sectionCount = image.readUInt16LE(coff + 2);
  const optionalSize = image.readUInt16LE(coff + 16);
  const optional = coff + 20;
  const magic = image.readUInt16LE(optional);
  let dataDirectory;
  if (magic === 0x10b) dataDirectory = optional + 96;
  else if (magic === 0x20b) dataDirectory = optional + 112;
  else throw new Error(`${path.basename(file)} 的 Optional Header magic 是 0x${magic.toString(16)}`);

  const sectionTable = optional + optionalSize;
  const sections = [];
  for (let index = 0; index < sectionCount; index += 1) {
    const header = sectionTable + index * 40;
    if (header + 40 > image.length) throw new Error(`${path.basename(file)} 的节表越界`);
    sections.push({
      virtualSize: image.readUInt32LE(header + 8),
      virtualAddress: image.readUInt32LE(header + 12),
      rawSize: image.readUInt32LE(header + 16),
      rawPointer: image.readUInt32LE(header + 20),
    });
  }
  function offsetOf(rva) {
    for (const section of sections) {
      const span = Math.max(section.virtualSize, section.rawSize);
      if (rva >= section.virtualAddress && rva < section.virtualAddress + span) {
        return section.rawPointer + (rva - section.virtualAddress);
      }
    }
    throw new Error(`${path.basename(file)} 的 RVA 0x${rva.toString(16)} 不在任何节中`);
  }
  function cString(offset) {
    let end = offset;
    while (end < image.length && image[end] !== 0) end += 1;
    if (end >= image.length) throw new Error(`${path.basename(file)} 的字符串没有结尾`);
    return image.toString("utf8", offset, end);
  }

  const importRva = image.readUInt32LE(dataDirectory + 8);
  if (!importRva) return [];
  const importOffset = offsetOf(importRva);
  const names = [];
  for (let index = 0; index < 512; index += 1) {
    const descriptor = importOffset + index * 20;
    if (descriptor + 20 > image.length) throw new Error(`${path.basename(file)} 的导入表越界`);
    const originalThunk = image.readUInt32LE(descriptor);
    const nameRva = image.readUInt32LE(descriptor + 12);
    const firstThunk = image.readUInt32LE(descriptor + 16);
    if (originalThunk === 0 && nameRva === 0 && firstThunk === 0) break;
    if (!nameRva) throw new Error(`${path.basename(file)} 的导入描述符缺少 DLL 名`);
    names.push(cString(offsetOf(nameRva)));
  }
  return [...new Set(names)];
}

check("windows-zip", async () => {
  if (!IS_WINDOWS) return { skipped: "非 Windows 平台" };
  const stage = path.join(ROOT, "build/windows-x64");
  const zipName = `SoulRest-${VERSION}-windows-x64.zip`;
  const zipPath = path.join(ROOT, "dist", zipName);
  assert(fs.existsSync(zipPath), `缺少发布包：${path.relative(ROOT, zipPath)}`);
  const zipBuffer = fs.readFileSync(zipPath);
  const entries = readZip(zipBuffer);
  const names = [...entries.keys()].sort();
  const expected = [
    "soul-rest-windows-x64/LICENSE",
    "soul-rest-windows-x64/README.txt",
    "soul-rest-windows-x64/soul-rest-cli.exe",
    "soul-rest-windows-x64/soul-rest-mcp.exe",
    "soul-rest-windows-x64/soul-rest.exe",
  ].sort();
  expect(
    names.join("|") === expected.join("|"),
    `zip 内容不符：${names.join(", ")}`
  );
  for (const name of [
    "soul-rest.exe",
    "soul-rest-cli.exe",
    "soul-rest-mcp.exe",
    "README.txt",
    "LICENSE",
  ]) {
    const inZip = entries.get(`soul-rest-windows-x64/${name}`);
    const onDisk = fs.readFileSync(path.join(stage, name));
    expect(inZip && inZip.equals(onDisk), `zip 内 ${name} 与暂存文件不一致`);
  }
  const sumsPath = path.join(ROOT, "dist", "SHA256SUMS-windows-x64");
  assert(fs.existsSync(sumsPath), "缺少 dist/SHA256SUMS-windows-x64");
  const sums = fs.readFileSync(sumsPath, "utf8").trim().split(/\s+/);
  expect(sums[0] === sha256(zipBuffer), "SHA256SUMS-windows-x64 与 zip 不一致");
  expect(sums[1] === zipName, "SHA256SUMS-windows-x64 的文件名不符");
  return `${zipName}（${(zipBuffer.length / 1024 / 1024).toFixed(2)} MiB）CRC 与校验和通过`;
});

check("windows-system-deps", async () => {
  if (!IS_WINDOWS) return { skipped: "非 Windows 平台" };
  const directory = path.join(ROOT, "build/windows-x64");
  const failures = [];
  for (const name of ["soul-rest.exe", "soul-rest-cli.exe", "soul-rest-mcp.exe"]) {
    const imports = readPeImports(path.join(directory, name));
    expect(imports.length > 0, `${name} 的 PE 导入表为空`);
    expect(
      imports.some((dll) => dll.toLowerCase() === "kernel32.dll"),
      `${name} 的 PE 导入表里没有 kernel32.dll`
    );
    const runtime = imports.filter((dll) => /^(vcruntime|msvcp|concrt|vccorlib)/i.test(dll));
    if (runtime.length) failures.push(`${name} 依赖 ${runtime.join(", ")}`);
  }
  expect(failures.length === 0, `发现动态 VC++ 运行库依赖：${failures.join("；")}`);
  return "3 个 exe 均不依赖 VCRUNTIME / MSVCP / CONCRT / VCCORLIB";
});

/* ---------- macOS app bundle ---------- */

check("macos-app", async () => {
  if (!IS_MAC) return { skipped: "非 macOS 平台" };
  const app = path.join(ROOT, "build/SoulRest.app");
  const infoPath = path.join(app, "Contents/Info.plist");
  const infoResult = spawnSync("plutil", ["-convert", "json", "-o", "-", infoPath], {
    encoding: "utf8",
    windowsHide: true,
  });
  assert(infoResult.status === 0, `plutil 失败：${firstLine(infoResult.stderr)}`);
  const info = JSON.parse(infoResult.stdout);
  expect(info.CFBundleIdentifier === APP_ID, "Info.plist 的 CFBundleIdentifier 不符");
  expect(info.CFBundleShortVersionString === VERSION, "Info.plist 的版本号不符");
  expect(info.CFBundleExecutable === "soul-rest", "Info.plist 的 CFBundleExecutable 不符");
  expect(info.LSUIElement === true, "Info.plist 的 LSUIElement 应为 true");
  const icon = path.join(app, "Contents/Resources/AppIcon.icns");
  assert(fs.existsSync(icon) && fs.statSync(icon).size > 0, "缺少 AppIcon.icns");
  const verify = spawnSync("codesign", ["--verify", "--strict", app], {
    encoding: "utf8",
    windowsHide: true,
  });
  assert(verify.status === 0, `codesign --verify 失败：${firstLine(verify.stderr)}`);
  const detail = spawnSync("plutil", [
    "-extract", "CFBundleShortVersionString", "raw", "-o", "-", infoPath,
  ], { encoding: "utf8", windowsHide: true });
  expect(detail.stdout.trim() === VERSION, "App 版本号复读不符");
  return "SoulRest.app：LSUIElement、版本、Info.plist、AppIcon、codesign 验证通过";
});

/* ---------- MCP stdio ---------- */

function toolText(result) {
  if (!result) throw new Error("tool call 返回空 result");
  const text = (result.content || [])
    .filter((item) => item && item.type === "text")
    .map((item) => item.text)
    .join("\n");
  return text;
}

function startMcp(helper, env) {
  const child = spawn(helper, ["--mcp-stdio"], {
    cwd: ROOT,
    env,
    stdio: ["pipe", "pipe", "pipe"],
    windowsHide: true,
  });
  let buffer = "";
  let stderr = "";
  let exited = false;
  let exitInfo = "服务未退出";
  let nextId = 1;
  const pending = new Map();
  const unsolicited = [];
  const exitPromise = new Promise((resolve) => {
    child.on("exit", (code, signal) => {
      exited = true;
      exitInfo = stderr.trim() || `退出码 ${code}, 信号 ${signal}`;
      for (const [id, entry] of pending) {
        clearTimeout(entry.timer);
        entry.reject(new Error(`MCP 提前退出：${exitInfo}`));
        pending.delete(id);
      }
      resolve(code ?? 1);
    });
  });
  child.on("error", (error) => {
    exitInfo = error.message;
    for (const [id, entry] of pending) {
      clearTimeout(entry.timer);
      entry.reject(new Error(`MCP 启动失败：${error.message}`));
      pending.delete(id);
    }
  });
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (chunk) => {
    stderr += chunk;
  });
  child.stdout.setEncoding("utf8");
  child.stdout.on("data", (chunk) => {
    buffer += chunk;
    while (true) {
      const index = buffer.indexOf("\n");
      if (index < 0) break;
      const line = buffer.slice(0, index).trim();
      buffer = buffer.slice(index + 1);
      if (!line) continue;
      let message;
      try {
        message = JSON.parse(line);
      } catch (error) {
        for (const [id, entry] of pending) {
          clearTimeout(entry.timer);
          entry.reject(new Error(`MCP stdout 不是 JSON：${error.message}；${line.slice(0, 160)}`));
          pending.delete(id);
        }
        continue;
      }
      if (message.id !== undefined && pending.has(message.id)) {
        const entry = pending.get(message.id);
        pending.delete(message.id);
        clearTimeout(entry.timer);
        entry.resolve(message);
      } else {
        unsolicited.push(message);
      }
    }
  });
  function sendRaw(message) {
    if (exited) throw new Error(`MCP 已退出：${exitInfo}`);
    child.stdin.write(`${JSON.stringify(message)}\n`);
  }
  function request(method, params, timeoutMs = 15000) {
    const id = nextId;
    nextId += 1;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        const entry = pending.get(id);
        pending.delete(id);
        reject(new Error(`MCP ${method} 在 ${timeoutMs}ms 内没有响应；${stderr.trim() || exitInfo}`));
      }, timeoutMs);
      pending.set(id, { resolve, reject, timer });
      try {
        sendRaw({ jsonrpc: "2.0", id, method, params });
      } catch (error) {
        clearTimeout(timer);
        pending.delete(id);
        reject(error);
      }
    });
  }
  function notify(method, params) {
    sendRaw({ jsonrpc: "2.0", method, params });
  }
  async function close() {
    try {
      child.stdin.end();
    } catch {
      // 已退出
    }
    const done = await Promise.race([
      exitPromise.then(() => true),
      new Promise((resolve) => setTimeout(() => resolve(false), 2500)),
    ]);
    if (!done) {
      try {
        child.kill();
      } catch {
        // 已退出
      }
    }
    return { exitInfo, unsolicited };
  }
  return { child, request, notify, close, getStderr: () => stderr };
}

check("mcp-stdio", async () => {
  assert(fs.existsSync(mcp), `缺少原生 MCP 入口：${path.relative(ROOT, mcp)}`);
  const home = tempDirectory("mcp");
  const env = { ...process.env, SOUL_REST_HOME: home, SOUL_APP_CLI: cli };
  const mcpClient = startMcp(mcp, env);
  try {
    const initialize = await mcpClient.request("initialize", {
      protocolVersion: MCP_PROTOCOL,
      capabilities: {},
      clientInfo: { name: "soul-rest-accept", version: VERSION },
    });
    expect(!initialize.error, `initialize 返回错误：${JSON.stringify(initialize.error)}`);
    expect(initialize.result && initialize.result.serverInfo, "initialize 响应缺少 serverInfo");
    mcpClient.notify("notifications/initialized", {});

    const list = await mcpClient.request("tools/list", {});
    expect(!list.error, `tools/list 返回错误：${JSON.stringify(list.error)}`);
    const tools = list.result?.tools;
    expect(Array.isArray(tools), "tools/list 响应缺少 tools 数组");
    const names = tools.map((tool) => tool.name).sort();
    expect(names.join("|") === EXPECTED_TOOLS.join("|"), `MCP 工具名不符：${names.join(", ")}`);
    for (const tool of tools) {
      expect(typeof tool.description === "string" && tool.description.trim(), `MCP 工具 ${tool.name} 缺描述`);
      expect(tool.inputSchema && typeof tool.inputSchema === "object", `MCP 工具 ${tool.name} 缺 inputSchema`);
    }

    const statusCall = await mcpClient.request("tools/call", {
      name: "soulrest_status",
      arguments: {},
    });
    expect(!statusCall.error, `soulrest_status 返回协议错误：${JSON.stringify(statusCall.error)}`);
    expect(statusCall.result && statusCall.result.isError !== true, `soulrest_status 返回 isError：${toolText(statusCall.result)}`);
    const status = JSON.parse(toolText(statusCall.result));
    expect(status.version === 1 && status.app === APP_ID, "MCP status 业务 JSON 不符");
    expect(status.running === false, "MCP 新建状态目录 running 应为 false");

    const configCall = await mcpClient.request("tools/call", {
      name: "soulrest_config_set",
      arguments: { workMinutes: 52, restMinutes: 9 },
    });
    expect(!configCall.error, `soulrest_config_set 返回协议错误：${JSON.stringify(configCall.error)}`);
    expect(configCall.result && configCall.result.isError !== true, `soulrest_config_set 返回 isError：${toolText(configCall.result)}`);
    const config = JSON.parse(toolText(configCall.result));
    expect(config.version === 1 && config.settings.workMinutes === 52, "MCP config_set 未生效");
    expect(config.settings.restMinutes === 9, "MCP config_set 未写入 restMinutes");

    const verify = runCli(["config", "get", "--json"], home);
    const persisted = jsonReport(verify, "CLI config get after MCP config_set");
    expect(persisted.settings.workMinutes === 52, "MCP 写入没有落到应用 CLI 共用的 state.json");
    expect(persisted.settings.restMinutes === 9, "MCP 的 restMinutes 没有落到 state.json");

    const controlCall = await mcpClient.request("tools/call", {
      name: "soulrest_control",
      arguments: { action: "pause" },
    });
    const rejected = Boolean(controlCall.error)
      || Boolean(controlCall.result && controlCall.result.isError === true);
    expect(rejected, "应用未运行时 MCP control 应返回错误");
    return "MCP initialize、tools/list、status/config_set 合法调用与未运行控制拒绝均通过";
  } finally {
    await mcpClient.close();
  }
});

/* ---------- 末尾生成协议 v1 记录 ---------- */

const startedAt = Date.now();
const passed = [];
const failed = [];
const skipped = [];
let unsupported = null;
for (const item of checks) {
  try {
    const result = await item.run();
    if (result && typeof result === "object" && typeof result.skipped === "string") {
      skipped.push({ id: item.id, reason: result.skipped });
      console.log(`跳过 ${item.id}：${result.skipped}`);
    } else {
      passed.push(item.id);
      console.log(`通过 ${item.id}${result ? `：${result}` : ""}`);
    }
  } catch (error) {
    const reason = firstLine(error && error.message ? error.message : String(error));
    failed.push({ id: item.id, reason });
    console.log(`失败 ${item.id}：${reason}`);
  }
}
cleanup();

if (!IS_WINDOWS && !IS_MAC) {
  unsupported = `不支持的平台：${process.platform}（仅 darwin / win32）`;
  failed.push({ id: "platform", reason: unsupported });
}

const commit = git(["rev-parse", "--short", "HEAD"]);
const status = git(["status", "--porcelain", "--", "."]);
const record = {
  version: 1,
  tool: "soul-rest",
  at: new Date().toISOString(),
  commit,
  dirty: status === null ? null : status !== "",
  platform: process.platform,
  node: process.version,
  durationMs: Date.now() - startedAt,
  passed,
  failed,
  skipped,
  screenshots: [],
  manual: MANUAL,
};
fs.mkdirSync(path.join(ROOT, "build"), { recursive: true });
const recordPath = path.join(ROOT, "build/acceptance.json");
const temporary = `${recordPath}.tmp-${process.pid}`;
fs.writeFileSync(temporary, `${JSON.stringify(record, null, 2)}\n`);
fs.renameSync(temporary, recordPath);
console.log(`\n验收记录：${path.relative(ROOT, recordPath)}`);
console.log(`通过 ${passed.length}，失败 ${failed.length}，跳过 ${skipped.length}`);
if (failed.length) {
  for (const item of failed) console.log(`  - ${item.id}: ${item.reason}`);
}
process.exitCode = failed.length ? 1 : 0;
