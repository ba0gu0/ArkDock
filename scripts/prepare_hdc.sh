#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

detect_target() {
  if [[ -n "${ARKDOCK_TARGET_TRIPLE:-}" ]]; then
    echo "$ARKDOCK_TARGET_TRIPLE"
    return
  fi
  case "$(uname -s)" in
    Darwin)
      if [[ "$(uname -m)" == "arm64" ]]; then
        echo "aarch64-apple-darwin"
      else
        echo "x86_64-apple-darwin"
      fi
      ;;
    Linux)
      echo "x86_64-unknown-linux-gnu"
      ;;
    MINGW*|MSYS*|CYGWIN*)
      echo "x86_64-pc-windows-msvc"
      ;;
    *)
      echo "Unsupported OS: $(uname -s)" >&2
      exit 1
      ;;
  esac
}

TARGET_TRIPLE="$(detect_target)"
VENDOR_ROOT="$ROOT_DIR/desktop/src-tauri/vendor/hdc"
SRC_DIR="$VENDOR_ROOT/$TARGET_TRIPLE"
COMMON_DIR="$VENDOR_ROOT/common"
DEST="$ROOT_DIR/desktop/src-tauri/resources/hdc-runtime"

if [[ ! -d "$SRC_DIR" ]]; then
  echo "[FAIL] 缺少内置 hdc 目录: $SRC_DIR" >&2
  exit 1
fi

case "$TARGET_TRIPLE" in
  *-apple-darwin) exe=hdc; lib=libusb_shared.dylib ;;
  *-unknown-linux-gnu) exe=hdc; lib=libusb_shared.so ;;
  *-pc-windows-msvc) exe=hdc.exe; lib=libusb_shared.dll ;;
  *) echo "[FAIL] 未知目标三元组: $TARGET_TRIPLE" >&2; exit 1 ;;
esac

rm -rf "$DEST"
mkdir -p "$DEST"

cp "$SRC_DIR/$exe" "$SRC_DIR/$lib" "$DEST/"
if [[ -f "$SRC_DIR/NOTICE.txt" ]]; then
  cp "$SRC_DIR/NOTICE.txt" "$DEST/NOTICE.txt"
else
  cp "$COMMON_DIR/NOTICE.txt" "$DEST/NOTICE.txt"
fi
cp "$COMMON_DIR/libusb-1.0.28.tar.gz" "$COMMON_DIR/libusb-LICENSE.txt" "$DEST/"

cd "$DEST"
chmod +x "$exe"
if [[ "$lib" == libusb_shared.so ]] && command -v patchelf >/dev/null 2>&1; then
  patchelf --set-rpath '$ORIGIN' "$exe"
  ldd "$exe" || true
fi
"./$exe" -v
