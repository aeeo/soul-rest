#!/usr/bin/env node
/**
 * 一次性建立本机自用的代码签名身份。
 *
 * 不进 Apple 开发者体系、不花钱、不需要联网：用 openssl 生成一张带
 * codeSigning EKU 的自签证书，导进一张专用钥匙串，再把钥匙的
 * partition list 放开给 codesign。之后每次构建都由 tools/mac-sign.mjs
 * 用这个身份签名，DR 稳定，TCC 授权不再随重建漂移。
 *
 *   node tools/sign-setup.mjs            # 建（幂等，已存在就什么都不做）
 *   node tools/sign-setup.mjs --check            # 只检查，缺了退出码 1
 *   node tools/sign-setup.mjs --force   # 重建
 *
 * 产物都在 ~/.config/soul-signing/：
 *   signing.keychain-db   专用钥匙串（口令写在同目录 password，600）
 *   cert.pem / key.pem    证书与私钥（私钥别提交、别外传）
 *
 * 刻意不做的事：不写登录钥匙串、不调 sudo、不加系统信任设置。
 * 自签证书加不加信任对签名、运行、TCC 判定都没有影响，只影响 spctl 的可信度，
 * 而本机自用根本用不到 spctl。
 */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { pathToFileURL } from 'node:url';
import {
  DEFAULT_IDENTITY,
  DEFAULT_KEYCHAIN,
  passwordFileFor,
  resolveIdentity,
  runCommand,
} from './mac-sign.mjs';

const DEFAULT_DAYS = 3650;

const USAGE = `用法：
  node tools/sign-setup.mjs [选项]

选项：
  --check          只检查签名身份是否存在（缺了退出码 1）
  --force          已存在也重建（旧钥匙串会被删掉）
  --identity <名>  身份名，默认 $SOUL_SIGN_IDENTITY 或 "${DEFAULT_IDENTITY}"
  --keychain <路径> 钥匙串，默认 $SOUL_SIGN_KEYCHAIN 或 ~/.config/soul-signing/signing.keychain-db
  --days <天数>    证书有效期，默认 ${DEFAULT_DAYS}（10 年）
  --json           机器可读输出
  --help, -h       显示本帮助
`;

export class SetupError extends Error {}

export function parseArgs(argv) {
  const options = {
    check: false,
    force: false,
    // 与 tools/mac-sign.mjs 用同一套环境变量，否则建在一处、签在另一处，会静默退回 ad-hoc。
    identity: process.env.SOUL_SIGN_IDENTITY || DEFAULT_IDENTITY,
    keychain: process.env.SOUL_SIGN_KEYCHAIN || DEFAULT_KEYCHAIN,
    days: DEFAULT_DAYS,
    json: false,
    help: false,
  };
  const take = (index, flag) => {
    const value = argv[index];
    if (value === undefined) throw new SetupError(`${flag} 缺少参数值`);
    return value;
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--help' || arg === '-h') options.help = true;
    else if (arg === '--check') options.check = true;
    else if (arg === '--force') options.force = true;
    else if (arg === '--json') options.json = true;
    else if (arg === '--identity') options.identity = take((i += 1), '--identity');
    else if (arg.startsWith('--identity=')) options.identity = arg.slice('--identity='.length);
    else if (arg === '--keychain') options.keychain = path.resolve(take((i += 1), '--keychain'));
    else if (arg.startsWith('--keychain=')) options.keychain = path.resolve(arg.slice('--keychain='.length));
    else if (arg === '--days') options.days = Number(take((i += 1), '--days'));
    else if (arg.startsWith('--days=')) options.days = Number(arg.slice('--days='.length));
    else throw new SetupError(`未知参数：${arg}`);
  }

  if (!Number.isInteger(options.days) || options.days <= 0) {
    throw new SetupError('--days 必须是正整数');
  }
  return options;
}

/** 口令优先复用已有文件：重建钥匙串时换了口令，旧记录就对不上了。 */
function readOrCreatePassword(keychain) {
  const file = passwordFileFor(keychain);
  try {
    const existing = fs.readFileSync(file, 'utf8').trim();
    if (existing) return existing;
  } catch {
    // 没有就生成
  }
  const value = crypto.randomBytes(24).toString('base64url');
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  fs.writeFileSync(file, `${value}\n`, { mode: 0o600 });
  return value;
}

function must(result, what) {
  if (result.ok) return result;
  const detail = (result.stderr || result.stdout || '').trim();
  throw new SetupError(`${what}失败${detail ? `：${detail}` : `（退出码 ${result.status}）`}`);
}

/**
 * 只允许重建自建钥匙串。
 *
 * --keychain 是用户给的任意路径，删错一次就是不可逆的密钥丢失（把登录钥匙串指过来
 * 就等于把系统钥匙串删了）。所以系统钥匙串目录一律拒绝，其余路径也必须显式 --force。
 */
function assertRemovableKeychain(keychain) {
  // 先解成真实路径：软链到 login.keychain-db 的写法不该绕过检查。
  let resolved = path.resolve(keychain);
  try {
    resolved = fs.realpathSync(resolved);
  } catch {
    // 路径还不存在时保持原样，后面的目录前缀比较仍然有效
  }
  const forbidden = [
    path.join(os.homedir(), 'Library', 'Keychains'),
    '/Library/Keychains',
    '/System/Library/Keychains',
  ];
  for (const dir of forbidden) {
    if (resolved === dir || resolved.startsWith(`${dir}${path.sep}`)) {
      throw new SetupError(
        `拒绝删除系统钥匙串目录下的文件：${keychain}。--keychain 请指向 ~/.config/soul-signing 这类自建路径。`,
      );
    }
  }
}

function describe(identity, keychain) {
  return {
    identity: identity.name,
    keychain,
    passwordFile: passwordFileFor(keychain),
    cert: path.join(path.dirname(keychain), 'cert.pem'),
  };
}

export function setup(options) {
  if (process.platform !== 'darwin') throw new SetupError('sign-setup 只支持 macOS。');

  const identity = resolveIdentity({ identity: options.identity, keychain: options.keychain });
  const exists = identity.found;

  if (options.check) {
    return { ok: exists, changed: false, ...describe(identity, options.keychain) };
  }

  if (exists && !options.force) {
    return { ok: true, changed: false, ...describe(identity, options.keychain) };
  }

  const dir = path.dirname(options.keychain);
  const certPath = path.join(dir, 'cert.pem');
  const keyPath = path.join(dir, 'key.pem');
  const p12Path = path.join(dir, 'identity.p12');

  // 文件在、身份不在：可能是上次建到一半，也可能是用户指错了钥匙串。
  // 不自己删别人的钥匙串，要重建必须显式 --force。
  if (fs.existsSync(options.keychain)) {
    if (!options.force) {
      throw new SetupError(
        `${options.keychain} 已存在，但里面没有 "${options.identity}"。` +
          '确认这个钥匙串可以重建再加 --force；本工具不删没有 --force 的钥匙串。',
      );
    }
    assertRemovableKeychain(options.keychain);
    runCommand('security', ['delete-keychain', options.keychain]);
  }

  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });

  const password = readOrCreatePassword(options.keychain);

  must(runCommand('openssl', ['version']), '调用 openssl ');
  must(
    runCommand('openssl', [
      'req', '-x509', '-newkey', 'rsa:2048', '-sha256',
      '-days', String(options.days), '-nodes',
      '-keyout', keyPath, '-out', certPath,
      '-subj', `/CN=${options.identity}/O=soul`,
      '-addext', 'basicConstraints=critical,CA:false',
      '-addext', 'keyUsage=critical,digitalSignature',
      '-addext', 'extendedKeyUsage=critical,codeSigning',
    ]),
    '生成自签证书',
  );
  fs.chmodSync(keyPath, 0o600);

  must(
    runCommand('openssl', [
      'pkcs12', '-export', '-out', p12Path,
      '-inkey', keyPath, '-in', certPath,
      '-name', options.identity, '-passout', `pass:${password}`,
    ]),
    '打包 p12',
  );

  must(runCommand('security', ['create-keychain', '-p', password, options.keychain]), '建钥匙串');
  // 不按时间自动锁：锁了以后 codesign 取不到私钥，构建就断了。
  runCommand('security', ['set-keychain-settings', options.keychain]);
  must(
    runCommand('security', ['unlock-keychain', '-p', password, options.keychain]),
    '解锁钥匙串',
  );
  must(
    runCommand('security', [
      'import', p12Path, '-k', options.keychain, '-P', password,
      '-T', '/usr/bin/codesign',
    ]),
    '导入证书与私钥',
  );
  // 光有 ACL 不够：macOS 还要 partition list 里有 apple: 才肯让 codesign 取钥匙。
  must(
    runCommand('security', [
      'set-key-partition-list', '-S', 'apple-tool:,apple:,codesign:',
      '-s', '-k', password, options.keychain,
    ]),
    '设置 partition list',
  );
  fs.rmSync(p12Path, { force: true });

  const after = resolveIdentity({ identity: options.identity, keychain: options.keychain });
  if (!after.found) {
    throw new SetupError(
      `证书已导入，但 security find-identity 里没有 "${options.identity}"；检查 ${options.keychain}`,
    );
  }

  return { ok: true, changed: true, ...describe(after, options.keychain) };
}

function printHuman(result, options) {
  if (options.check) {
    if (result.ok) {
      console.log(`ok   签名身份可用：${result.identity}`);
      console.log(`     钥匙串：${result.keychain}`);
    } else {
      console.log(`缺签名身份：${result.identity}`);
      console.log(`  钥匙串：${result.keychain}`);
      console.log('  修：node tools/sign-setup.mjs');
    }
    return;
  }

  if (!result.changed) {
    console.log(`已存在，什么都没改：${result.identity}`);
    console.log(`  钥匙串：${result.keychain}`);
    console.log('  要重建加 --force（旧钥匙串会被删掉）。');
    return;
  }

  console.log('已建立签名身份');
  console.log(`  身份     ${result.identity}`);
  console.log(`  钥匙串   ${result.keychain}`);
  console.log(`  口令     ${result.passwordFile}（600，脚本读它，别提交）`);
  console.log(`  证书     ${result.cert}（${options.days} 天）`);
  console.log('  信任     没有加入系统信任设置 —— 本机签名与运行都不需要它');
  console.log('');
  console.log('下一步：构建并运行项目验收');
}

const isMain = process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;
if (isMain) {
  let options;
  try {
    options = parseArgs(process.argv.slice(2));
  } catch (error) {
    console.error(error.message);
    console.error(USAGE);
    process.exit(2);
  }

  if (options.help) {
    console.log(USAGE);
    process.exit(0);
  }

  try {
    const result = setup(options);
    if (options.json) process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
    else printHuman(result, options);
    process.exit(result.ok ? 0 : 1);
  } catch (error) {
    if (options.json) {
      process.stdout.write(`${JSON.stringify({ ok: false, error: error.message }, null, 2)}\n`);
    } else {
      console.error(error.message);
    }
    process.exit(1);
  }
}
