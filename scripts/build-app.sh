#!/usr/bin/env bash
# 组装 SoulRest.app：macOS Swift 产物 + 原生 MCP 适配程序 + Info.plist。
# 签名走仓库统一 tools/mac-sign.mjs；分发还需要开发者证书、公证与独立授权。
#
# 环境变量：
#   UNIVERSAL=1     同时构建 arm64 与 x86_64（发布包用；默认只构本机架构）
#   BUILD_NUMBER=n  覆盖 CFBundleVersion
#   SWIFT_FLAGS=""  追加给 swift build 的参数
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
PRODUCT="SoulRest"
APP="build/$PRODUCT.app"
EXE="soul-rest"
CLI="soul-rest-cli"
MCP="soul-rest-mcp"

VERSION="$(sed -n 's/.*static let value = "\(.*\)".*/\1/p' Sources/SoulRestCore/Version.swift | head -1)"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
if [ -z "$VERSION" ]; then
  echo "error: 未能从 Version.swift 读出版本号" >&2
  exit 1
fi

SWIFT_ARGS=(-c "$CONFIG")
if [ -n "${SWIFT_FLAGS:-}" ]; then
  # shellcheck disable=SC2206
  EXTRA_FLAGS=($SWIFT_FLAGS)
  SWIFT_ARGS+=("${EXTRA_FLAGS[@]}")
fi

if [ "${UNIVERSAL:-0}" = "1" ]; then
  echo "==> swift build ${SWIFT_ARGS[*]}（arm64 + x86_64 分架构构建）"
  swift build "${SWIFT_ARGS[@]}" --arch arm64 --scratch-path .build/arm64
  swift build "${SWIFT_ARGS[@]}" --arch x86_64 --scratch-path .build/x86_64
  ARM_BIN_DIR="$(swift build "${SWIFT_ARGS[@]}" --arch arm64 --scratch-path .build/arm64 --show-bin-path)"
  X86_BIN_DIR="$(swift build "${SWIFT_ARGS[@]}" --arch x86_64 --scratch-path .build/x86_64 --show-bin-path)"
  BIN_DIR="build/universal"
  mkdir -p "$BIN_DIR"
  for bin in "$EXE" "$CLI"; do
    lipo -create "$ARM_BIN_DIR/$bin" "$X86_BIN_DIR/$bin" -output "$BIN_DIR/$bin"
  done
else
  echo "==> swift build ${SWIFT_ARGS[*]}"
  swift build "${SWIFT_ARGS[@]}"
  BIN_DIR="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)"
fi

echo "==> cargo build --release --locked（MCP 适配程序）"
if [ "${UNIVERSAL:-0}" = "1" ]; then
  (cd mcp && cargo build --release --locked --target aarch64-apple-darwin)
  (cd mcp && cargo build --release --locked --target x86_64-apple-darwin)
  mkdir -p mcp/target/release
  lipo -create \
    mcp/target/aarch64-apple-darwin/release/"$MCP" \
    mcp/target/x86_64-apple-darwin/release/"$MCP" \
    -output mcp/target/release/"$MCP"
else
  (cd mcp && cargo build --release --locked)
fi

echo "==> assemble $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXE" "$APP/Contents/MacOS/$EXE"
cp "$BIN_DIR/$CLI" "$APP/Contents/MacOS/$CLI"
cp "mcp/target/release/$MCP" "$APP/Contents/MacOS/$MCP"
chmod +x "$APP/Contents/MacOS/$MCP"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f LICENSE ]; then
  cp LICENSE "$APP/Contents/Resources/LICENSE"
fi

# 只在构建时生成 .icns：.icns 是二进制，仓库守卫不允许入库；Resources/AppIcon.png（1024px）才是源。
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP/Contents/Info.plist"

SIGNER="tools/mac-sign.mjs"
if [ ! -f "$SIGNER" ]; then
  echo "error: 找不到 $SIGNER" >&2
  exit 1
fi
node "$SIGNER" "$APP" --nested

echo "built $APP"
echo "版本 ${VERSION}，构建号 ${BUILD_NUMBER}"
echo "运行：open \"$APP\"    自检：\"$APP/Contents/MacOS/$EXE\" --selftest"
echo "命令行：\"$APP/Contents/MacOS/$CLI\" status --json"
