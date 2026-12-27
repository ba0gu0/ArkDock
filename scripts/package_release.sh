#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Refuse to package a stale desktop or HarmonyOS brand asset.
bash scripts/generate_icons.sh --check

TARGET_TRIPLE="${ARKDOCK_TARGET_TRIPLE:-aarch64-apple-darwin}"
SIDECAR_DST="desktop/src-tauri/binaries/arkdock-core-cli-${TARGET_TRIPLE}"

echo "=== [1/4] 静态链接 OpenSSL 编译 arkdock-core-cli Sidecar ==="
BUILD_DIR="$(mktemp -d /tmp/arkdock_core_static.XXXXXX)"
trap 'rm -rf "$BUILD_DIR"' EXIT

cmake -S core -B "$BUILD_DIR" -DCMAKE_BUILD_TYPE=Release -DOPENSSL_USE_STATIC_LIBS=TRUE >/dev/null
cmake --build "$BUILD_DIR" -j
ctest --test-dir "$BUILD_DIR" --output-on-failure

mkdir -p "$(dirname "$SIDECAR_DST")"
cp "$BUILD_DIR/arkdock_core_cli" "$SIDECAR_DST"
chmod +x "$SIDECAR_DST"

echo "=== [2/4] 构建并内置移动端未签名 HAP (arkdock-mobile-unsigned.hap) ==="
HVIGORW="/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw"
MOBILE_HAP_SRC="mobile/entry/build/default/outputs/default/entry-default-unsigned.hap"
MOBILE_HAP_DST="desktop/src-tauri/resources/mobile/arkdock-mobile-unsigned.hap"
if [ -x "$HVIGORW" ]; then
  HAP_BUILD_MODE=release HVIGORW="$HVIGORW" bash mobile/build.sh hap
fi
if [ ! -f "$MOBILE_HAP_SRC" ]; then
  echo "[FAIL] 缺少移动端未签名安装包: $MOBILE_HAP_SRC"
  exit 1
fi
mkdir -p "$(dirname "$MOBILE_HAP_DST")"
cp "$MOBILE_HAP_SRC" "$MOBILE_HAP_DST"
shasum -a 256 "$MOBILE_HAP_DST" | awk '{print $1 "  arkdock-mobile-unsigned.hap"}' > "${MOBILE_HAP_DST}.sha256"
echo "Mobile HAP SHA-256: $(cat "${MOBILE_HAP_DST}.sha256")"

echo "=== [3/4] 构建桌面端 macOS 正式包 (.app + .dmg) ==="
bash scripts/prepare_hdc.sh
export RUSTFLAGS="--remap-path-prefix=${HOME}=/build${RUSTFLAGS:+ ${RUSTFLAGS}}"
if [[ -z "${APPLE_SIGNING_IDENTITY:-}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"ArkDock Dev"'; then
    export APPLE_SIGNING_IDENTITY="ArkDock Dev"
    echo "[Sign] 使用本机钥匙串稳定证书: ArkDock Dev"
  else
    export APPLE_SIGNING_IDENTITY="-"
    echo "[Sign] 使用 ad-hoc 绑定签名 (Identifier=dev.arkdock.desktop + Info.plist)"
  fi
fi
if [[ -n "${TAURI_SIGNING_PRIVATE_KEY:-}" ]]; then
  (cd desktop && bun run tauri build --config src-tauri/tauri.portable.json --config '{"bundle":{"createUpdaterArtifacts":true}}')
else
  (cd desktop && bun run tauri build --config src-tauri/tauri.portable.json)
fi

echo "=== [4/4] 审计 ArkDock.app 动态库依赖与随包资源（禁止 Homebrew / 本机路径泄漏） ==="
APP_BUNDLE="desktop/src-tauri/target/release/bundle/macos/ArkDock.app"
BINS=(
  "$APP_BUNDLE/Contents/MacOS/arkdock-desktop"
  "$APP_BUNDLE/Contents/MacOS/arkdock-hapsigner"
  "$APP_BUNDLE/Contents/MacOS/arkdock-core-cli"
)
REQUIRED_FILES=(
  "$APP_BUNDLE/Contents/Resources/resources/mobile/arkdock-mobile-unsigned.hap"
  "$APP_BUNDLE/Contents/Resources/resources/toolchains/OpenHarmonyApplication.pem"
)

if ! grep -q "NSLocalNetworkUsageDescription" "$APP_BUNDLE/Contents/Info.plist"; then
  echo "[FAIL] Info.plist 缺少 NSLocalNetworkUsageDescription（macOS Sequoia 本地网络权限声明）"
  exit 1
fi
if ! grep -q "CFBundleDocumentTypes" "$APP_BUNDLE/Contents/Info.plist" || ! grep -q "<string>hap</string>" "$APP_BUNDLE/Contents/Info.plist"; then
  echo "[FAIL] Info.plist 缺少 .hap 文件关联声明（CFBundleDocumentTypes）"
  exit 1
fi
SIGN_INFO="$(codesign -dvvv "$APP_BUNDLE" 2>&1 || true)"
if ! echo "$SIGN_INFO" | grep -q "Identifier=dev.arkdock.desktop"; then
  echo "[FAIL] ArkDock.app 代码签名未绑定 dev.arkdock.desktop："
  echo "$SIGN_INFO"
  exit 1
fi

env -i PATH=/usr/bin:/bin HOME="$BUILD_DIR" \
  "$APP_BUNDLE/Contents/Resources/resources/hdc-runtime/hdc" -v

for f in "${REQUIRED_FILES[@]}"; do
  if [ ! -f "$f" ]; then
    echo "[FAIL] 缺少随包资源: $f"
    exit 1
  fi
done

for bin in "${BINS[@]}"; do
  if [ ! -f "$bin" ]; then
    echo "[FAIL] 缺少必需产物: $bin"
    exit 1
  fi
  echo "--- otool -L $(basename "$bin") ---"
  DEPS="$(otool -L "$bin")"
  echo "$DEPS"
  if echo "$DEPS" | grep -qE "/opt/homebrew|/usr/local|/Users/"; then
    echo "[FAIL] 检测到非系统动态库依赖: $bin"
    exit 1
  fi
done

python3 scripts/check_release_paths.py "${BINS[@]}"

du -sh "$APP_BUNDLE" desktop/src-tauri/target/release/bundle/dmg/ArkDock_*.dmg
echo "=== RELEASE PACKAGE & AUDIT PASSED ==="
