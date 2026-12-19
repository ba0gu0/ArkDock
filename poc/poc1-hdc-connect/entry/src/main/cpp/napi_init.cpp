/**
 * [INPUT]: 依赖 libace_napi.z.so、net_probe.h、hdc_discover.h、hdc_wire.h、hap_resign_napi.h 与 deveco_autosign_napi.h
 * [OUTPUT]: 注册并导出网络探测、HDC 协议、HAP 重签名、本地凭据校验与 DevEco OAuth/AGC 自动签名全套 NAPI 原语
 * [POS]: poc/poc1-hdc-connect Native NAPI 唯一模块注册入口，按职责委派至五个 Native 子模块
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "napi/native_api.h"
#include "net_probe.h"
#include "hdc_discover.h"
#include "hdc_wire.h"
#include "hap_resign_napi.h"
#include "deveco_autosign_napi.h"

// ============================================================================
// NAPI 模块注册
// ============================================================================

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        { "listInterfaces", nullptr, arkdock::ListInterfaces, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "probeTcpAsync", nullptr, arkdock::ProbeTcpAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "discoverHdcUdpAsync", nullptr, arkdock::DiscoverHdcUdpAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "discoverHdcLoopbackAsync", nullptr, arkdock::DiscoverHdcLoopbackAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "hdcConnectAsync", nullptr, arkdock::HdcConnectAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "hdcSendHandshake", nullptr, arkdock::HdcSendHandshake, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "hdcSendCommand", nullptr, arkdock::HdcSendCommand, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "hdcRecvFrameAsync", nullptr, arkdock::HdcRecvFrameAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "hdcSendFileAsync", nullptr, arkdock::HdcSendFileAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "hdcClose", nullptr, arkdock::HdcClose, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "rewriteHapBundleAsync", nullptr, arkdock::RewriteHapBundleAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "signHapAsync", nullptr, arkdock::SignHapAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "benchSelfSignAsync", nullptr, arkdock::BenchSelfSignAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "generateKeyAndCsrAsync", nullptr, arkdock::GenerateKeyAndCsrAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "inspectCertAsync", nullptr, arkdock::InspectCertAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "inspectProfileAsync", nullptr, arkdock::InspectProfileAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoStartOAuthLoopbackAsync", nullptr, arkdock::DevecoStartOAuthLoopbackAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoAwaitOAuthLoginAsync", nullptr, arkdock::DevecoAwaitOAuthLoginAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoCancelOAuthLogin", nullptr, arkdock::DevecoCancelOAuthLogin, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoGetSessionStatus", nullptr, arkdock::DevecoGetSessionStatus, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoRefreshSessionAsync", nullptr, arkdock::DevecoRefreshSessionAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoListCertsAsync", nullptr, arkdock::DevecoListCertsAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoDeleteCertAsync", nullptr, arkdock::DevecoDeleteCertAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoPairKeystoreAsync", nullptr, arkdock::DevecoPairKeystoreAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoListDevicesAsync", nullptr, arkdock::DevecoListDevicesAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoRegisterDeviceAsync", nullptr, arkdock::DevecoRegisterDeviceAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoIssueDebugCertAsync", nullptr, arkdock::DevecoIssueDebugCertAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoIssueDebugProfileAsync", nullptr, arkdock::DevecoIssueDebugProfileAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "devecoAutoSignAppAsync", nullptr, arkdock::DevecoAutoSignAppAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "readHapInfoAsync", nullptr, arkdock::ReadHapInfoAsync, nullptr, nullptr, nullptr, napi_default, nullptr },
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module poc1ProbeModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "poc1probe",
    .nm_priv = nullptr,
    .reserved = { 0 },
};

extern "C" __attribute__((constructor)) void RegisterPoc1ProbeModule(void) {
    napi_module_register(&poc1ProbeModule);
}
