#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "=== [1/6] Core C++17 构建与全部单元测试 ==="
cmake -S core -B core/build-mac -DOPENSSL_ROOT_DIR=/opt/homebrew/opt/openssl@3 >/dev/null
cmake --build core/build-mac -j
ctest --test-dir core/build-mac --output-on-failure

echo "=== [2/6] Repo 去中心化软件源校验 ==="
./core/build-mac/arkdock_core_cli verify-source repo/default-source.json
./core/build-mac/arkdock_core_cli check-confirm "确认覆盖" >/dev/null

echo "=== [3/6] 业务文件 500 行上限门禁 ==="
OVER_LIMIT="$(find core/src desktop/src desktop/src-tauri/src mobile/entry/src/main/ets mobile/entry/src/main/cpp \
  -type f \( -name '*.rs' -o -name '*.ts' -o -name '*.ets' -o -name '*.cpp' -o -name '*.hpp' -o -name '*.h' \) \
  -exec wc -l {} + | awk '$2 != "total" && $1 > 500 { print $1, $2 }')"
if [ -n "$OVER_LIMIT" ]; then
  echo "[FAIL] 以下业务文件超过 500 行："
  echo "$OVER_LIMIT"
  exit 1
fi
echo "[PASS] 全部业务文件均 <= 500 行"

echo "=== [4/6] Desktop 前端 (Bun + Vite) 构建与 Rust 离线单测 ==="
bash scripts/generate_icons.sh --check
bun run scripts/generate_device_art.mjs --check
bun test desktop/tests
bun run scripts/test_mobile_store.ts
(cd desktop && bun run build)
cargo test --offline --manifest-path desktop/src-tauri/Cargo.toml

echo "=== [5/6] Mobile HarmonyOS NEXT ArkTS 构建与告警检查 ==="
HVIGORW="/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw"
if [ -x "$HVIGORW" ]; then
  HVIGORW="$HVIGORW" bash mobile/build.sh hap
else
  echo "[SKIP] 未检测到 DevEco Studio hvigorw，跳过移动端 ArkTS 构建"
fi

echo "=== [6/6] Mobile HarmonyOS NEXT NAPI (arm64-v8a) 交叉编译 ==="
OHOS_TOOLCHAIN="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native/build/cmake/ohos.toolchain.cmake"
if [ -f "$OHOS_TOOLCHAIN" ]; then
  cmake -S mobile/entry/src/main/cpp -B mobile/entry/build-ohos-arm64 \
    -DCMAKE_TOOLCHAIN_FILE="$OHOS_TOOLCHAIN" -DOHOS_ARCH=arm64-v8a >/dev/null
  cmake --build mobile/entry/build-ohos-arm64 -j
  file mobile/entry/build-ohos-arm64/libarkdock_mobile.so
else
  echo "[SKIP] 未检测到 DevEco Studio OHOS NDK 工具链，跳过 arm64-v8a 交叉编译"
fi

echo "=== ALL CHECKS PASSED ==="
