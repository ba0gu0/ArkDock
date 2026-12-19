/**
 * [INPUT]: 依赖 NAPI (napi/native_api.h)
 * [OUTPUT]: 声明 rewriteHapBundleAsync、signHapAsync、benchSelfSignAsync、generateKeyAndCsrAsync、inspectCertAsync 与 inspectProfileAsync 异步 NAPI 接口
 * [POS]: poc/poc1-hdc-connect Native 层 PoC-2/PoC-3 桥接入口，将零 JVM 重签名、包名重写与凭据校验引擎暴露给 ArkTS
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC1_HAP_RESIGN_NAPI_H
#define ARKDOCK_POC1_HAP_RESIGN_NAPI_H

#include "napi/native_api.h"

namespace arkdock {

napi_value RewriteHapBundleAsync(napi_env env, napi_callback_info info);
napi_value SignHapAsync(napi_env env, napi_callback_info info);
napi_value BenchSelfSignAsync(napi_env env, napi_callback_info info);
napi_value GenerateKeyAndCsrAsync(napi_env env, napi_callback_info info);
napi_value InspectCertAsync(napi_env env, napi_callback_info info);
napi_value InspectProfileAsync(napi_env env, napi_callback_info info);

}  // namespace arkdock

#endif  // ARKDOCK_POC1_HAP_RESIGN_NAPI_H
