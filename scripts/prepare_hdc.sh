#!/usr/bin/env bash
set -euo pipefail

sdk="${HOS_SDK_HOME:-/Applications/DevEco-Studio.app/Contents/sdk}"
if command -v cygpath >/dev/null; then sdk="$(cygpath -u "$sdk")"; fi
tools="$sdk/default/openharmony/toolchains"
dest="$PWD/desktop/src-tauri/resources/hdc-runtime"
mkdir -p "$dest"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
revision=6e543579590eb9afe94b4e893d6f9afbb77a6808
src=libusb-1.0.28.tar.gz
if [[ -n "${LIBUSB_SOURCE:-}" ]]; then
  cp "$LIBUSB_SOURCE" "$src"
else
  url="https://github.com/openharmony/third_party_libusb/archive/$revision.tar.gz"
  curl -fsSL --retry 4 "$url" -o "$src"
fi
sha=defe284ce4dd8cd2120674f9dd55de8473f1a3c26c3ebd7295cb840af6db524a
if command -v sha256sum >/dev/null; then
  echo "$sha  $src" | sha256sum -c -
else
  echo "$sha  $src" | shasum -a 256 -c -
fi
cp "$src" "$dest/"
tar -xzf "$src" "third_party_libusb-$revision/COPYING"
cp "third_party_libusb-$revision/COPYING" "$dest/libusb-LICENSE.txt"
cp "$tools/NOTICE.txt" "$dest/NOTICE.txt"
case "$(uname -s)" in
  Darwin) exe=hdc; lib=libusb_shared.dylib ;;
  Linux) exe=hdc; lib=libusb_shared.so ;;
  MINGW*|MSYS*) exe=hdc.exe; lib=libusb_shared.dll ;;
  *) exit 1 ;;
esac
cp "$tools/$exe" "$tools/$lib" "$dest/"
cd "$dest"
chmod +x "$exe"
if [[ "$lib" == libusb_shared.so ]]; then
  patchelf --set-rpath '$ORIGIN' "$exe"
  ldd "$exe"
fi
"./$exe" -v
