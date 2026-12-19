/**
 * [INPUT]: 依赖 NAPI (napi/native_api.h) 与标准 C++17 / POSIX socket 头文件
 * [OUTPUT]: 声明 hdcConnectAsync / hdcSendHandshake / hdcSendCommand / hdcRecvFrameAsync / hdcSendFileAsync / hdcClose 导出函数
 * [POS]: poc/poc1-hdc-connect Native 层精简 HDC TCP 协议传输、Protobuf 编解码与流式文件推送模块接口
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC1_HDC_WIRE_H
#define ARKDOCK_POC1_HDC_WIRE_H

#include "napi/native_api.h"

namespace arkdock {

napi_value HdcConnectAsync(napi_env env, napi_callback_info info);
napi_value HdcSendHandshake(napi_env env, napi_callback_info info);
napi_value HdcSendCommand(napi_env env, napi_callback_info info);
napi_value HdcRecvFrameAsync(napi_env env, napi_callback_info info);
napi_value HdcSendFileAsync(napi_env env, napi_callback_info info);
napi_value HdcClose(napi_env env, napi_callback_info info);

}  // namespace arkdock

#endif  // ARKDOCK_POC1_HDC_WIRE_H
