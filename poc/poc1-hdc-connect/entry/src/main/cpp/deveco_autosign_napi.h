/**
 * [INPUT]: 依赖 NAPI (napi/native_api.h)
 * [OUTPUT]: 声明 DevEco 回环 OAuth、会话管理、AGC 证书/配对/设备/Profile 与一键 Debug/Release 重签名异步 NAPI 接口
 * [POS]: poc/poc1-hdc-connect Native 层云端自签桥接入口，直接复用静态库 arkdock_resigner 暴露给 ArkTS 与 AutoProvisionFlow
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC1_DEVECO_AUTOSIGN_NAPI_H
#define ARKDOCK_POC1_DEVECO_AUTOSIGN_NAPI_H

#include "napi/native_api.h"

namespace arkdock {

napi_value DevecoStartOAuthLoopbackAsync(napi_env env, napi_callback_info info);
napi_value DevecoAwaitOAuthLoginAsync(napi_env env, napi_callback_info info);
napi_value DevecoCancelOAuthLogin(napi_env env, napi_callback_info info);
napi_value DevecoGetSessionStatus(napi_env env, napi_callback_info info);
napi_value DevecoRefreshSessionAsync(napi_env env, napi_callback_info info);
napi_value DevecoListCertsAsync(napi_env env, napi_callback_info info);
napi_value DevecoDeleteCertAsync(napi_env env, napi_callback_info info);
napi_value DevecoPairKeystoreAsync(napi_env env, napi_callback_info info);
napi_value DevecoListDevicesAsync(napi_env env, napi_callback_info info);
napi_value DevecoRegisterDeviceAsync(napi_env env, napi_callback_info info);
napi_value DevecoIssueDebugCertAsync(napi_env env, napi_callback_info info);
napi_value DevecoIssueDebugProfileAsync(napi_env env, napi_callback_info info);
napi_value DevecoAutoSignAppAsync(napi_env env, napi_callback_info info);
napi_value ReadHapInfoAsync(napi_env env, napi_callback_info info);

}  // namespace arkdock

#endif  // ARKDOCK_POC1_DEVECO_AUTOSIGN_NAPI_H
