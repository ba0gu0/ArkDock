#!/usr/bin/env bash
set -euo pipefail

MOBILE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$MOBILE_DIR"

DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-/Applications/DevEco-Studio.app/Contents/sdk}"
export DEVECO_SDK_HOME

DEVECO_TOOLS="/Applications/DevEco-Studio.app/Contents/tools"
HVIGORW="${HVIGORW:-$(command -v hvigorw || echo "$DEVECO_TOOLS/hvigor/bin/hvigorw")}"
OHPM="${OHPM:-$(command -v ohpm || echo "$DEVECO_TOOLS/ohpm/bin/ohpm")}"
HAP_BUILD_MODE="${HAP_BUILD_MODE:-debug}"

OHOS_TOOLCHAIN="${DEVECO_SDK_HOME}/default/openharmony/native/build/cmake/ohos.toolchain.cmake"
HAP_OUT="entry/build/default/outputs/default/entry-default-unsigned.hap"

build_hap() (
  if [ ! -x "$HVIGORW" ]; then
    echo "[FAIL] 未检测到 hvigorw，请安装 DevEco Studio 或设置 HVIGORW 环境变量"
    exit 1
  fi
  if [ ! -x "$OHPM" ]; then
    echo "[FAIL] 未检测到 ohpm，请安装 HarmonyOS 命令行工具或设置 OHPM 环境变量"
    exit 1
  fi
  if [ "$HVIGORW" = "$DEVECO_TOOLS/hvigor/bin/hvigorw" ]; then
    export PATH="$DEVECO_TOOLS/node/bin:$PATH"
  fi
  case "$HAP_BUILD_MODE" in
    debug|release) ;;
    *) echo "[FAIL] HAP_BUILD_MODE 仅支持 debug 或 release"; exit 1 ;;
  esac
  # 首次检出时需先创建 entry/oh_modules 下两个本地 NAPI 包的类型链接。
  "$OHPM" install --all
  echo "=== [Mobile] 构建 HarmonyOS NEXT HAP 并检查 ArkTS 告警 ==="
  local log_file
  log_file="$(mktemp)"
  trap 'rm -f "$log_file"' EXIT
  "$HVIGORW" assembleHap --mode module -p product=default -p "buildMode=$HAP_BUILD_MODE" --no-daemon 2>&1 | tee "$log_file"
  if grep -qE "Function may throw exceptions|targetSdkVersion" "$log_file"; then
    echo "[FAIL] 检测到 ArkTS 异常未捕获或 targetSdkVersion 告警"
    exit 1
  fi
  if [ ! -s "$HAP_OUT" ]; then
    echo "[FAIL] 未生成未签名 HAP: $HAP_OUT"
    exit 1
  fi
  echo "[PASS] HAP 输出: $MOBILE_DIR/$HAP_OUT"
)

build_napi() {
  if [ ! -f "$OHOS_TOOLCHAIN" ]; then
    echo "[FAIL] 未检测到 OHOS NDK 工具链: $OHOS_TOOLCHAIN"
    exit 1
  fi
  echo "=== [Mobile] 交叉编译 NAPI (arm64-v8a) ==="
  cmake -S entry/src/main/cpp -B entry/build-ohos-arm64 \
    -DCMAKE_TOOLCHAIN_FILE="$OHOS_TOOLCHAIN" -DOHOS_ARCH=arm64-v8a >/dev/null
  cmake --build entry/build-ohos-arm64 -j
  file entry/build-ohos-arm64/libarkdock_mobile.so
}

sync_desktop() {
  build_hap
  local dst="$MOBILE_DIR/../desktop/src-tauri/resources/mobile/arkdock-mobile-unsigned.hap"
  mkdir -p "$(dirname "$dst")"
  cp "$HAP_OUT" "$dst"
  echo "[PASS] 已同步未签名 HAP 到桌面端资源目录: $dst"
}

clean_all() {
  if [ -x "$HVIGORW" ]; then
    "$HVIGORW" clean --no-daemon
  fi
  rm -rf entry/build-ohos-arm64
  echo "[PASS] 已清理 Mobile 构建产物"
}

CMD="${1:-hap}"
case "$CMD" in
  hap) build_hap ;;
  napi) build_napi ;;
  all) build_hap; build_napi ;;
  sync-desktop) sync_desktop ;;
  clean) clean_all ;;
  *)
    echo "用法: ./build.sh [hap|napi|all|sync-desktop|clean]"
    exit 1
    ;;
esac
