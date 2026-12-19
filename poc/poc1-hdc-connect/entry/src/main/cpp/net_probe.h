/**
 * [INPUT]: 依赖 NAPI (napi/native_api.h)
 * [OUTPUT]: 声明 listInterfaces 与 probeTcpAsync 两个基础网络探测函数
 * [POS]: poc/poc1-hdc-connect Native 层 T1.1 网卡枚举与异步 TCP 连通探测接口
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC1_NET_PROBE_H
#define ARKDOCK_POC1_NET_PROBE_H

#include "napi/native_api.h"

namespace arkdock {

napi_value ListInterfaces(napi_env env, napi_callback_info info);
napi_value ProbeTcpAsync(napi_env env, napi_callback_info info);

}  // namespace arkdock

#endif  // ARKDOCK_POC1_NET_PROBE_H
