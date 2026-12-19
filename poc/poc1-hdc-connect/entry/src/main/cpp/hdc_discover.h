/**
 * [INPUT]: 依赖 NAPI (napi/native_api.h)
 * [OUTPUT]: 声明 discoverHdcUdpAsync 与 discoverHdcLoopbackAsync 两个无线调试端口自动发现函数
 * [POS]: poc/poc1-hdc-connect Native 层 T1.3 端口自动发现模块接口
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC1_HDC_DISCOVER_H
#define ARKDOCK_POC1_HDC_DISCOVER_H

#include "napi/native_api.h"

namespace arkdock {

napi_value DiscoverHdcUdpAsync(napi_env env, napi_callback_info info);
napi_value DiscoverHdcLoopbackAsync(napi_env env, napi_callback_info info);

}  // namespace arkdock

#endif  // ARKDOCK_POC1_HDC_DISCOVER_H
