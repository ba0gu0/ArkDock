#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
sdk="${DEVECO_SDK_HOME:-/Applications/DevEco-Studio.app/Contents/sdk}"
native="$sdk/default/openharmony/native"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export PATH="$native/llvm/bin:$PATH"
export CC=aarch64-unknown-linux-ohos-clang AR=llvm-ar RANLIB=llvm-ranlib
sha=b28c91532a8b65a1f983b4c28b7488174e4a01008e29ce8e69bd789f28bc2a89
prefix="${ARKDOCK_OHOS_OPENSSL:-$work/arkdock}"
if [[ ! -f "$prefix/lib/libssl.a" || ! -f "$prefix/lib/libcrypto.a" ]]; then
(
  cd "$work"
  url=https://github.com/openssl/openssl/releases/download/openssl-3.5.5
  curl -fsSL --retry 4 "$url/openssl-3.5.5.tar.gz" -o openssl.tar.gz
  echo "$sha  openssl.tar.gz" | shasum -a 256 -c -
  tar xzf openssl.tar.gz
  cd openssl-3.5.5
  ./Configure linux-aarch64 no-shared no-tests no-asm no-module no-dso \
    --prefix=/arkdock --openssldir=/arkdock/ssl --libdir=lib -fPIC -ffile-prefix-map="$work"=.
  make -j4 build_libs
  make DESTDIR="$work" install_dev
  if [[ "$prefix" != "$work/arkdock" ]]; then
    mkdir -p "$prefix"
    cp -R "$work/arkdock/." "$prefix/"
  fi
)
fi
unset CC AR RANLIB
cmake -S poc/poc1-hdc-connect/entry/src/main/cpp -B "$work/build" \
  -DCMAKE_TOOLCHAIN_FILE="$native/build/cmake/ohos.toolchain.cmake" \
  -DOHOS_ARCH=arm64-v8a -DCMAKE_BUILD_TYPE=Release -DARKDOCK_OPENSSL_DIR="$prefix" \
  -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$root=. -ffile-prefix-map=$work=."
cmake --build "$work/build" --target poc1probe -j4
out=mobile/entry/libs/arm64-v8a
mkdir -p "$out"
llvm-strip --strip-unneeded "$work/build/libpoc1probe.so" -o "$out/libpoc1probe.so"
