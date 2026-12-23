#!/usr/bin/env node
/**
 * 仅用于仓库开发的薄转发入口。
 *
 * 兼容现有工作台：走 Node，但这里不实现 MCP Server——
 *   --list / --mcp-list  运行原生程序的 --mcp-list，声明只有原生程序一份
 *   stdio                原样启动原生入口的 --mcp-stdio，转发 stdin/stdout 与退出码
 *
 * 发布后的客户端配置直接指向安装包内的原生入口，不经过这个文件：
 *   Windows: SoulRest\soul-rest-mcp.exe
 *   macOS:   /Applications/灵魂小憩.app/Contents/MacOS/soul-rest-mcp
 *
 * 原生产物缺失时明确失败，不打印静态清单冒充可用服务。
 */
import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const PROJECT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const WINDOWS = process.platform === "win32";
const ENTRY = path.join(
  PROJECT,
  "mcp",
  "target",
  "release",
  WINDOWS ? "soul-rest-mcp.exe" : "soul-rest-mcp",
);

function existing(paths) {
  return paths.find((candidate) => fs.existsSync(candidate)) || null;
}

// 开发期 CLI 不在适配程序同目录：Windows 在 windows/target，macOS 在 .build。
const CLI = existing(
  WINDOWS
    ? [
        path.join(PROJECT, "windows", "target", "release", "soul-rest-cli.exe"),
        path.join(PROJECT, "windows", "target", "debug", "soul-rest-cli.exe"),
      ]
    : [
        path.join(PROJECT, ".build", "release", "soul-rest-cli"),
        path.join(PROJECT, ".build", "debug", "soul-rest-cli"),
      ],
);

const ENV = { ...process.env };
if (!ENV.SOUL_APP_CLI && CLI) ENV.SOUL_APP_CLI = CLI;

const BUILD_HINT = WINDOWS
  ? "node scripts/package-windows.mjs（或 cd windows && cargo build --bin soul-rest-cli；cd mcp && cargo build --release）"
  : "./scripts/build-app.sh（或 swift build；cd mcp && cargo build --release）";

function missing(detail) {
  process.stderr.write(
    `[soul-rest] 原生 MCP 入口不可用：${ENTRY}\n` +
      (detail ? `${detail}\n` : "") +
      `先构建：${BUILD_HINT}\n`,
  );
  process.exit(1);
}

const argv = process.argv.slice(2);

if (argv.includes("--list") || argv.includes("--mcp-list")) {
  if (!fs.existsSync(ENTRY)) missing();
  const run = spawnSync(ENTRY, ["--mcp-list"], {
    cwd: PROJECT,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
    env: ENV,
  });
  if (run.error || run.status !== 0) {
    missing(
      ((run.stderr || "") + (run.error ? String(run.error.message) : "")).trim(),
    );
  }
  process.stdout.write(run.stdout);
  process.exit(0);
}

if (!fs.existsSync(ENTRY)) missing();

const child = spawn(ENTRY, ["--mcp-stdio", ...argv], {
  cwd: PROJECT,
  stdio: "inherit",
  env: ENV,
});

for (const signal of ["SIGINT", "SIGTERM"]) {
  process.on(signal, () => child.kill(signal));
}
child.on("error", (error) => missing(error.message));
child.on("exit", (code, signal) => {
  if (signal) {
    process.kill(process.pid, signal);
    return;
  }
  process.exit(code ?? 1);
});
