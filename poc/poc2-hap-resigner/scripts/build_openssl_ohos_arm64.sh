#!/usr/bin/env bash
# [INPUT]: 依赖 DevEco Studio 内置 OHOS NDK (aarch64-unknown-linux-ohos-clang) 与 third_party/openssl-3.0.15（缺失时自动下载）
# [OUTPUT]: 在 third_party/prebuilt/ohos-arm64/openssl/ 生成带静态内置 legacy provider 的 arm64-v8a libcrypto.a / libssl.a 与头文件
# [POS]: poc/poc2-hap-resigner 一次性 OpenSSL 交叉编译脚本，产出可供 CLI 与 App NAPI .so 共同静态链接
# [PROTOCOL]: Update this header on change, then check GEMINI.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
THIRD_PARTY="${REPO_ROOT}/third_party"
OPENSSL_VER="3.0.15"
OPENSSL_SRC="${THIRD_PARTY}/openssl-${OPENSSL_VER}"
BUILD_DIR="${THIRD_PARTY}/build-openssl-ohos-arm64"
INSTALL_PREFIX="${THIRD_PARTY}/prebuilt/ohos-arm64/openssl"

OHOS_NATIVE="${OHOS_NATIVE:-/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native}"
LLVM_BIN="${OHOS_NATIVE}/llvm/bin"
SYSROOT="${OHOS_NATIVE}/sysroot"

if [[ -f "${INSTALL_PREFIX}/lib/libcrypto.a" && -f "${INSTALL_PREFIX}/lib/libssl.a" ]]; then
  echo "[OK] OpenSSL ${OPENSSL_VER} (ohos-arm64) 已存在: ${INSTALL_PREFIX}"
  exit 0
fi

if [[ ! -d "${OPENSSL_SRC}" ]]; then
  echo "[INFO] 自动下载 OpenSSL ${OPENSSL_VER} ..."
  mkdir -p "${THIRD_PARTY}"
  curl -sL "https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VER}/openssl-${OPENSSL_VER}.tar.gz" \
    -o "${THIRD_PARTY}/openssl-${OPENSSL_VER}.tar.gz"
  tar -xzf "${THIRD_PARTY}/openssl-${OPENSSL_VER}.tar.gz" -C "${THIRD_PARTY}"
  rm -f "${THIRD_PARTY}/openssl-${OPENSSL_VER}.tar.gz"
fi

if [[ ! -x "${LLVM_BIN}/aarch64-unknown-linux-ohos-clang" ]]; then
  echo "[ERR] 未找到 OHOS NDK 编译器: ${LLVM_BIN}/aarch64-unknown-linux-ohos-clang" >&2
  exit 1
fi

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}" "${INSTALL_PREFIX}"
cd "${BUILD_DIR}"

# 关键参数：no-shared + no-module 将 legacy provider 静态编入 libcrypto.a，
# 使端侧无需外部 legacy.so 即可解析 Java/DevEco 生成的 RC2-40-CBC .p12 证书库；
# no-async 规避 musl libc 缺失 ucontext 接口的问题。
export CC="${LLVM_BIN}/aarch64-unknown-linux-ohos-clang"
export AR="${LLVM_BIN}/llvm-ar"
export RANLIB="${LLVM_BIN}/llvm-ranlib"
export CFLAGS="--sysroot=${SYSROOT} -fPIC -O2 -D__MUSL__"
export LDFLAGS="--sysroot=${SYSROOT}"

"${OPENSSL_SRC}/Configure" linux-aarch64 \
  --prefix="${INSTALL_PREFIX}" \
  --openssldir="${INSTALL_PREFIX}/ssl" \
  no-shared \
  no-module \
  no-dso \
  no-engine \
  no-async \
  no-tests \
  no-ui-console \
  enable-legacy

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 8)"
make -j"${JOBS}" build_libs
make install_dev

echo "[OK] OpenSSL ${OPENSSL_VER} (ohos-arm64) 交叉编译完成: ${INSTALL_PREFIX}"
ls -lh "${INSTALL_PREFIX}/lib/libcrypto.a" "${INSTALL_PREFIX}/lib/libssl.a"
