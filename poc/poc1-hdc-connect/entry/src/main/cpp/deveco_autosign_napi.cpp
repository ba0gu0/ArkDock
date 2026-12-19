/**
 * [INPUT]: 依赖 deveco_autosign_napi.h、wire_codec.h、arkdock_resigner (deveco_oauth.h/agc_autosign_client.h/hap_bundle_rewriter.h) 与 cJSON
 * [OUTPUT]: 实现 HarmonyOS 端侧全异步 DevEco OAuth 回环、AGC 凭据签发/复用/配对与 Debug/Release HAP 自签 NAPI 桥接
 * [POS]: poc/poc1-hdc-connect Native 层云端自签实现，所有网络与加密计算均在 NAPI 工作线程完成，零主线程阻塞
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "deveco_autosign_napi.h"
#include "wire_codec.h"

#include "agc_autosign_client.h"
#include "deveco_oauth.h"
#include "hap_bundle_rewriter.h"

#include "cJSON.h"
#include "hilog/log.h"

#include <fstream>
#include <functional>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD001
#define LOG_TAG "ArkDockOAuthNapi"

namespace arkdock {
namespace {

std::mutex g_oauthHandleMutex;
std::shared_ptr<LoopbackOAuthHandle> g_activeOAuthHandle;

std::string MaskToken(const std::string& tok) {
    if (tok.empty()) return "";
    if (tok.size() <= 10) return "***";
    return tok.substr(0, 4) + "..." + tok.substr(tok.size() - 4);
}

std::string ReadJsonStr(cJSON* obj, const char* key, const std::string& fallback = "") {
    if (obj == nullptr) return fallback;
    cJSON* item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (item != nullptr && cJSON_IsString(item) && item->valuestring != nullptr) {
        return item->valuestring;
    }
    return fallback;
}

int ReadJsonInt(cJSON* obj, const char* key, int fallback = 0) {
    if (obj == nullptr) return fallback;
    cJSON* item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (item != nullptr && cJSON_IsNumber(item)) {
        return item->valueint;
    }
    return fallback;
}

bool ReadJsonBool(cJSON* obj, const char* key, bool fallback = false) {
    if (obj == nullptr) return fallback;
    cJSON* item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (item != nullptr && cJSON_IsBool(item)) {
        return cJSON_IsTrue(item) != 0;
    }
    return fallback;
}

bool ReadFileToString(const std::string& path, std::string& out) {
    std::ifstream ifs(path, std::ios::binary);
    if (!ifs.is_open()) return false;
    std::ostringstream oss;
    oss << ifs.rdbuf();
    out = oss.str();
    return true;
}

// 通用异步 JSON Promise 调度器（消除重复 NAPI 样板代码）
struct JsonAsyncJob {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::function<std::string()> task;
    std::string resultJson;
};

void ExecuteJsonJob(napi_env /*env*/, void* data) {
    auto* job = static_cast<JsonAsyncJob*>(data);
    job->resultJson = job->task();
}

void CompleteJsonJob(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<JsonAsyncJob*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

napi_value QueueJsonAsyncWork(napi_env env, const char* workLabel, std::function<std::string()> task) {
    auto* job = new JsonAsyncJob();
    job->task = std::move(task);
    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, workLabel, NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteJsonJob, CompleteJsonJob, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

std::string FormatSessionJson(bool ok, const OAuthSession& s, const std::string& error) {
    std::ostringstream oss;
    oss << "{\"ok\":" << (ok ? "true" : "false")
        << ",\"hasSession\":" << ((!s.userId.empty() && !s.accessToken.empty()) ? "true" : "false")
        << ",\"userId\":\"" << EscapeJson(s.userId) << "\""
        << ",\"teamId\":\"" << EscapeJson(s.teamId) << "\""
        << ",\"userName\":\"" << EscapeJson(s.userName) << "\""
        << ",\"countryCode\":\"" << EscapeJson(s.countryCode) << "\""
        << ",\"realName\":\"" << EscapeJson(s.realName) << "\""
        << ",\"loginHost\":\"" << EscapeJson(s.loginHost) << "\""
        << ",\"agcSignHost\":\"" << EscapeJson(s.agcSignHost) << "\""
        << ",\"agcUpsHost\":\"" << EscapeJson(s.agcUpsHost) << "\""
        << ",\"updatedAtEpoch\":" << s.updatedAtEpoch
        << ",\"maskedAccessToken\":\"" << EscapeJson(MaskToken(s.accessToken)) << "\""
        << ",\"error\":\"" << EscapeJson(error) << "\"}";
    return oss.str();
}

}  // namespace

// ============================================================================
// 1. 两段式 OAuth 回环登录（Start -> ArkTS 拉起系统浏览器 -> Await / Cancel）
// ============================================================================

napi_value DevecoStartOAuthLoopbackAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string cfgJson = (argc >= 1) ? GetNapiString(env, args[0]) : "{}";

    return QueueJsonAsyncWork(env, "DevecoStartOAuthLoopbackAsync", [cfgJson]() -> std::string {
        OAuthConfig cfg;
        cfg.openBrowser = false;  // 端侧由 ArkTS UIAbilityContext.startAbility 拉起系统浏览器
        cJSON* root = cJSON_Parse(cfgJson.c_str());
        if (root != nullptr && cJSON_IsObject(root)) {
            cfg.countryCode = ReadJsonStr(root, "countryCode", "CN");
            cfg.clientVersion = ReadJsonStr(root, "clientVersion", "26.0.1.450");
            cfg.loginHostOverride = ReadJsonStr(root, "loginHost");
            cfg.agcSignHostOverride = ReadJsonStr(root, "agcSignHost");
            cfg.agcUpsHostOverride = ReadJsonStr(root, "agcUpsHost");
            std::string grsUrl = ReadJsonStr(root, "grsUrl");
            if (!grsUrl.empty()) cfg.grsUrls.push_back(grsUrl);
            cfg.listenPort = static_cast<uint16_t>(ReadJsonInt(root, "port", 0));
            cfg.timeoutSec = ReadJsonInt(root, "timeoutSec", 300);
            cJSON_Delete(root);
        } else if (root != nullptr) {
            cJSON_Delete(root);
        }

        {
            std::lock_guard<std::mutex> lk(g_oauthHandleMutex);
            if (g_activeOAuthHandle != nullptr) {
                CancelLoopbackOAuth(g_activeOAuthHandle);
                g_activeOAuthHandle.reset();
            }
        }

        LoopbackStartResult started = StartLoopbackOAuth(cfg);
        if (started.ok) {
            std::lock_guard<std::mutex> lk(g_oauthHandleMutex);
            g_activeOAuthHandle = started.handle;
        }

        OH_LOG_INFO(LOG_APP, "OAUTH_LOOPBACK_START ok=%{public}s port=%{public}u err=%{public}s",
                    started.ok ? "true" : "false", static_cast<unsigned>(started.boundPort), started.error.c_str());

        std::ostringstream oss;
        oss << "{\"ok\":" << (started.ok ? "true" : "false")
            << ",\"authUrl\":\"" << EscapeJson(started.authUrl) << "\""
            << ",\"port\":" << started.boundPort
            << ",\"error\":\"" << EscapeJson(started.error) << "\"}";
        return oss.str();
    });
}

napi_value DevecoAwaitOAuthLoginAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string sessionPath = (argc >= 1) ? GetNapiString(env, args[0]) : "";

    return QueueJsonAsyncWork(env, "DevecoAwaitOAuthLoginAsync", [sessionPath]() -> std::string {
        std::shared_ptr<LoopbackOAuthHandle> handle;
        {
            std::lock_guard<std::mutex> lk(g_oauthHandleMutex);
            handle = g_activeOAuthHandle;
        }
        if (handle == nullptr) {
            return "{\"ok\":false,\"error\":\"no active OAuth loopback session; call devecoStartOAuthLoopbackAsync first\"}";
        }

        OAuthLoginResult r = WaitLoopbackOAuth(handle);
        {
            std::lock_guard<std::mutex> lk(g_oauthHandleMutex);
            if (g_activeOAuthHandle == handle) {
                g_activeOAuthHandle.reset();
            }
        }

        if (r.ok && !sessionPath.empty()) {
            std::string saveErr;
            if (!SaveOAuthSession(sessionPath, r.session, saveErr)) {
                r.ok = false;
                r.error = "OAuth succeeded but save session failed: " + saveErr;
            }
        }
        OH_LOG_INFO(LOG_APP, "OAUTH_LOOPBACK_DONE ok=%{public}s uid=%{public}s err=%{public}s",
                    r.ok ? "true" : "false", r.session.userId.c_str(), r.error.c_str());
        return FormatSessionJson(r.ok, r.session, r.error);
    });
}

napi_value DevecoCancelOAuthLogin(napi_env env, napi_callback_info /*info*/) {
    std::lock_guard<std::mutex> lk(g_oauthHandleMutex);
    if (g_activeOAuthHandle != nullptr) {
        CancelLoopbackOAuth(g_activeOAuthHandle);
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value DevecoGetSessionStatus(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string sessionPath = (argc >= 1) ? GetNapiString(env, args[0]) : "";

    OAuthSession s;
    std::string err;
    bool loaded = LoadOAuthSession(sessionPath, s, err);
    return CreateNapiString(env, FormatSessionJson(loaded, s, loaded ? "" : err));
}

napi_value DevecoRefreshSessionAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string sessionPath = (argc >= 1) ? GetNapiString(env, args[0]) : "";

    return QueueJsonAsyncWork(env, "DevecoRefreshSessionAsync", [sessionPath]() -> std::string {
        OAuthSession s;
        std::string err;
        if (!LoadOAuthSession(sessionPath, s, err)) {
            return FormatSessionJson(false, s, err);
        }
        bool ok = CheckOrRefreshJwtToken(s.loginHost, s.jwtToken, true, "", s, err);
        if (ok) {
            ok = SaveOAuthSession(sessionPath, s, err);
        }
        return FormatSessionJson(ok, s, err);
    });
}

// ============================================================================
// 2. AGC 证书池 / 已有 .p12 配对 / 设备注册 / 临时 Profile 签发
// ============================================================================

napi_value DevecoListCertsAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string sessionPath = (argc >= 1) ? GetNapiString(env, args[0]) : "";

    return QueueJsonAsyncWork(env, "DevecoListCertsAsync", [sessionPath]() -> std::string {
        OAuthSession s;
        std::string err;
        if (!LoadOAuthSession(sessionPath, s, err)) {
            return "{\"ok\":false,\"certList\":[],\"error\":\"" + EscapeJson(err) + "\"}";
        }
        AgcAutoSignClient client(s);
        std::vector<AgcCertInfo> certs;
        bool ok = client.ListCertificates(certs, err);
        if (client.TokenWasRefreshed()) {
            std::string ignoreErr;
            SaveOAuthSession(sessionPath, client.Session(), ignoreErr);
        }
        std::ostringstream oss;
        oss << "{\"ok\":" << (ok ? "true" : "false") << ",\"certList\":[";
        for (size_t i = 0; i < certs.size(); ++i) {
            if (i > 0) oss << ",";
            oss << "{\"id\":\"" << EscapeJson(certs[i].id) << "\""
                << ",\"certName\":\"" << EscapeJson(certs[i].certName) << "\""
                << ",\"certType\":\"" << EscapeJson(certs[i].certType) << "\""
                << ",\"certObjectId\":\"" << EscapeJson(certs[i].certObjectId) << "\""
                << ",\"expireTime\":\"" << EscapeJson(certs[i].expireTime) << "\"}";
        }
        oss << "],\"error\":\"" << EscapeJson(err) << "\"}";
        return oss.str();
    });
}

napi_value DevecoDeleteCertAsync(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string sessionPath = (argc >= 1) ? GetNapiString(env, args[0]) : "";
    std::string certId = (argc >= 2) ? GetNapiString(env, args[1]) : "";

    return QueueJsonAsyncWork(env, "DevecoDeleteCertAsync", [sessionPath, certId]() -> std::string {
        OAuthSession s;
        std::string err;
        if (!LoadOAuthSession(sessionPath, s, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        AgcAutoSignClient client(s);
        bool ok = client.DeleteCertificate(certId, err);
        return std::string("{\"ok\":") + (ok ? "true" : "false") +
               ",\"certId\":\"" + EscapeJson(certId) + "\",\"error\":\"" + EscapeJson(err) + "\"}";
    });
}

napi_value DevecoPairKeystoreAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string cfgJson = (argc >= 1) ? GetNapiString(env, args[0]) : "{}";

    return QueueJsonAsyncWork(env, "DevecoPairKeystoreAsync", [cfgJson]() -> std::string {
        cJSON* root = cJSON_Parse(cfgJson.c_str());
        if (root == nullptr) return "{\"ok\":false,\"matched\":false,\"error\":\"invalid JSON\"}";
        std::string sessionPath = ReadJsonStr(root, "sessionPath");
        std::string keystoreFile = ReadJsonStr(root, "keystoreFile");
        std::string keystorePwd = ReadJsonStr(root, "keystorePwd");
        std::string keyAlias = ReadJsonStr(root, "keyAlias", "debugkey");
        std::string keyPwd = ReadJsonStr(root, "keyPwd");
        std::string outCerPath = ReadJsonStr(root, "outCerPath");
        cJSON_Delete(root);

        OAuthSession s;
        std::string err;
        if (!LoadOAuthSession(sessionPath, s, err)) {
            return "{\"ok\":false,\"matched\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        AgcAutoSignClient client(s);
        PairKeystoreResult r = PairExistingKeystoreWithAgc(client, keystoreFile, keystorePwd, keyAlias, keyPwd, outCerPath);
        std::ostringstream oss;
        oss << "{\"ok\":" << (r.ok ? "true" : "false")
            << ",\"matched\":" << (r.matched ? "true" : "false")
            << ",\"pubKeySha256\":\"" << EscapeJson(r.pubKeySha256) << "\""
            << ",\"certId\":\"" << EscapeJson(r.certId) << "\""
            << ",\"certName\":\"" << EscapeJson(r.certName) << "\""
            << ",\"certPath\":\"" << EscapeJson(r.certPath) << "\""
            << ",\"remoteDebugCertCount\":" << r.remoteDebugCertCount
            << ",\"error\":\"" << EscapeJson(r.error) << "\"}";
        return oss.str();
    });
}

napi_value DevecoListDevicesAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string sessionPath = (argc >= 1) ? GetNapiString(env, args[0]) : "";

    return QueueJsonAsyncWork(env, "DevecoListDevicesAsync", [sessionPath]() -> std::string {
        OAuthSession s;
        std::string err;
        if (!LoadOAuthSession(sessionPath, s, err)) {
            return "{\"ok\":false,\"devices\":[],\"error\":\"" + EscapeJson(err) + "\"}";
        }
        AgcAutoSignClient client(s);
        std::vector<AgcDeviceInfo> devs;
        bool ok = client.ListDevices(devs, err);
        std::ostringstream oss;
        oss << "{\"ok\":" << (ok ? "true" : "false") << ",\"devices\":[";
        for (size_t i = 0; i < devs.size(); ++i) {
            if (i > 0) oss << ",";
            oss << "{\"id\":\"" << EscapeJson(devs[i].id) << "\""
                << ",\"deviceName\":\"" << EscapeJson(devs[i].deviceName) << "\""
                << ",\"udid\":\"" << EscapeJson(devs[i].udid) << "\""
                << ",\"deviceType\":\"" << EscapeJson(devs[i].deviceType) << "\"}";
        }
        oss << "],\"error\":\"" << EscapeJson(err) << "\"}";
        return oss.str();
    });
}

napi_value DevecoRegisterDeviceAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string cfgJson = (argc >= 1) ? GetNapiString(env, args[0]) : "{}";

    return QueueJsonAsyncWork(env, "DevecoRegisterDeviceAsync", [cfgJson]() -> std::string {
        cJSON* root = cJSON_Parse(cfgJson.c_str());
        if (root == nullptr) return "{\"ok\":false,\"error\":\"invalid JSON\"}";
        std::string sessionPath = ReadJsonStr(root, "sessionPath");
        std::string udid = ReadJsonStr(root, "udid");
        std::string deviceType = ReadJsonStr(root, "deviceType", "phone");
        std::string deviceName = ReadJsonStr(root, "deviceName");
        cJSON_Delete(root);

        OAuthSession s;
        std::string err;
        if (!LoadOAuthSession(sessionPath, s, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        AgcAutoSignClient client(s);
        std::vector<AgcDeviceInfo> devs;
        if (!client.ListDevices(devs, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        auto eqHex = [](const std::string& a, const std::string& b) {
            if (a.size() != b.size()) return false;
            for (size_t i = 0; i < a.size(); ++i) {
                if (std::tolower(static_cast<unsigned char>(a[i])) != std::tolower(static_cast<unsigned char>(b[i]))) {
                    return false;
                }
            }
            return true;
        };
        for (const auto& d : devs) {
            if (eqHex(d.udid, udid)) {
                std::ostringstream oss;
                oss << "{\"ok\":true,\"newlyRegistered\":false,\"deviceId\":\"" << EscapeJson(d.id)
                    << "\",\"deviceName\":\"" << EscapeJson(d.deviceName)
                    << "\",\"udid\":\"" << EscapeJson(d.udid) << "\",\"error\":\"\"}";
                return oss.str();
            }
        }
        if (!client.AddDevice(udid, deviceType, deviceName, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        devs.clear();
        if (!client.ListDevices(devs, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        for (const auto& d : devs) {
            if (eqHex(d.udid, udid)) {
                std::ostringstream oss;
                oss << "{\"ok\":true,\"newlyRegistered\":true,\"deviceId\":\"" << EscapeJson(d.id)
                    << "\",\"deviceName\":\"" << EscapeJson(d.deviceName)
                    << "\",\"udid\":\"" << EscapeJson(d.udid) << "\",\"error\":\"\"}";
                return oss.str();
            }
        }
        return "{\"ok\":false,\"error\":\"device added but not found in device/list\"}";
    });
}

napi_value DevecoIssueDebugCertAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string cfgJson = (argc >= 1) ? GetNapiString(env, args[0]) : "{}";

    return QueueJsonAsyncWork(env, "DevecoIssueDebugCertAsync", [cfgJson]() -> std::string {
        cJSON* root = cJSON_Parse(cfgJson.c_str());
        if (root == nullptr) return "{\"ok\":false,\"error\":\"invalid JSON\"}";
        std::string sessionPath = ReadJsonStr(root, "sessionPath");
        std::string csrPem = ReadJsonStr(root, "csrPem");
        std::string certName = FormatAutoSignCertName(ReadJsonStr(root, "certName", "arkdock"));
        std::string outCerPath = ReadJsonStr(root, "outCerPath");
        cJSON_Delete(root);

        OAuthSession s;
        std::string err;
        if (!LoadOAuthSession(sessionPath, s, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        AgcAutoSignClient client(s);
        if (!client.AddDebugCertificate(csrPem, certName, false, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        std::vector<AgcCertInfo> certs;
        if (!client.ListCertificates(certs, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        for (const auto& c : certs) {
            if (c.certName == certName && !c.certObjectId.empty()) {
                if (!client.DownloadObjectToFile(c.certObjectId, outCerPath, err)) {
                    return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
                }
                std::string pem;
                ReadFileToString(outCerPath, pem);
                std::ostringstream oss;
                oss << "{\"ok\":true,\"certId\":\"" << EscapeJson(c.id)
                    << "\",\"certName\":\"" << EscapeJson(c.certName)
                    << "\",\"certPath\":\"" << EscapeJson(outCerPath)
                    << "\",\"certPem\":\"" << EscapeJson(pem) << "\",\"error\":\"\"}";
                return oss.str();
            }
        }
        return "{\"ok\":false,\"error\":\"issued cert not found in cert/list\"}";
    });
}

napi_value DevecoIssueDebugProfileAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string cfgJson = (argc >= 1) ? GetNapiString(env, args[0]) : "{}";

    return QueueJsonAsyncWork(env, "DevecoIssueDebugProfileAsync", [cfgJson]() -> std::string {
        cJSON* root = cJSON_Parse(cfgJson.c_str());
        if (root == nullptr) return "{\"ok\":false,\"error\":\"invalid JSON\"}";
        std::string sessionPath = ReadJsonStr(root, "sessionPath");
        std::string certId = ReadJsonStr(root, "certId");
        std::string deviceId = ReadJsonStr(root, "deviceId");
        std::string bundleName = ReadJsonStr(root, "bundleName");
        std::string outP7bPath = ReadJsonStr(root, "outP7bPath");
        bool cleanRemote = ReadJsonBool(root, "deleteRemoteAfterDownload", true);
        std::vector<std::string> acls;
        cJSON* aclArr = cJSON_GetObjectItemCaseSensitive(root, "aclPermissions");
        if (aclArr != nullptr && cJSON_IsArray(aclArr)) {
            cJSON* el = nullptr;
            cJSON_ArrayForEach(el, aclArr) {
                if (cJSON_IsString(el) && el->valuestring != nullptr) acls.emplace_back(el->valuestring);
            }
        }
        cJSON_Delete(root);

        OAuthSession s;
        std::string err;
        if (!LoadOAuthSession(sessionPath, s, err)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        AgcAutoSignClient client(s);
        auto prov = client.CreateTestDebugProvision({certId}, bundleName, {deviceId}, "", acls);
        if (!prov.ok) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(prov.error) + "\"}";
        }
        if (!client.DownloadObjectToFile(prov.provisionFileUrl, outP7bPath, err)) {
            if (cleanRemote && !prov.provisionId.empty()) {
                std::string ignoreErr;
                client.DeleteProvision(prov.provisionId, ignoreErr);
            }
            return "{\"ok\":false,\"error\":\"" + EscapeJson(err) + "\"}";
        }
        bool cleaned = false;
        if (cleanRemote && !prov.provisionId.empty()) {
            std::string delErr;
            cleaned = client.DeleteProvision(prov.provisionId, delErr);
        }
        std::string rawBytes;
        ReadFileToString(outP7bPath, rawBytes);
        std::string b64 = Base64Encode(reinterpret_cast<const uint8_t*>(rawBytes.data()), rawBytes.size());

        std::ostringstream oss;
        oss << "{\"ok\":true,\"profileId\":\"" << EscapeJson(prov.provisionId)
            << "\",\"profilePath\":\"" << EscapeJson(outP7bPath)
            << "\",\"remoteCleaned\":" << (cleaned ? "true" : "false")
            << ",\"p7bBase64\":\"" << b64 << "\",\"error\":\"\"}";
        return oss.str();
    });
}

// ============================================================================
// 3. 一键端到端签发 Debug/Release HAP（绑定系统 UDID）与 HAP 元信息读取
// ============================================================================

napi_value DevecoAutoSignAppAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string cfgJson = (argc >= 1) ? GetNapiString(env, args[0]) : "{}";

    return QueueJsonAsyncWork(env, "DevecoAutoSignAppAsync", [cfgJson]() -> std::string {
        cJSON* root = cJSON_Parse(cfgJson.c_str());
        if (root == nullptr) return "{\"ok\":false,\"error\":\"invalid JSON\"}";

        std::string sessionPath = ReadJsonStr(root, "sessionPath");
        AutoSignDebugRequest req;
        req.sessionSavePath = sessionPath;
        req.workDir = ReadJsonStr(root, "workDir");
        req.deviceUdid = ReadJsonStr(root, "deviceUdid");
        req.deviceType = ReadJsonStr(root, "deviceType", "phone");
        req.deviceName = ReadJsonStr(root, "deviceName");
        req.inputHapPath = ReadJsonStr(root, "inputHapPath");
        req.outputHapPath = ReadJsonStr(root, "outputHapPath");
        if (req.outputHapPath.empty() && !req.workDir.empty()) {
            req.outputHapPath = req.workDir + "/signed_output.hap";
        }
        req.newBundleName = ReadJsonStr(root, "newBundleName");
        req.keystoreFile = ReadJsonStr(root, "keystoreFile");
        req.keystorePwd = ReadJsonStr(root, "keystorePwd", "ArkDockDebug123!");
        req.keyAlias = ReadJsonStr(root, "keyAlias", "debugkey");
        if (req.keyAlias.empty()) {
            req.keyAlias = "debugkey";
        }
        req.keyPwd = ReadJsonStr(root, "keyPwd");
        req.certNamePrefix = ReadJsonStr(root, "certNamePrefix", "arkdock");
        req.reuseExistingLocalCert = ReadJsonBool(root, "reuseExistingLocalCert", true);
        req.deleteRemoteProfileAfterDownload = ReadJsonBool(root, "deleteRemoteProfileAfterDownload", true);
        cJSON_Delete(root);

        std::string loadErr;
        if (!LoadOAuthSession(sessionPath, req.session, loadErr)) {
            return "{\"ok\":false,\"error\":\"" + EscapeJson(loadErr) + "\"}";
        }

        AutoSignDebugResult r = AutoProvisionAndSignDebugHap(req);
        OH_LOG_INFO(LOG_APP, "DEVECO_AUTO_SIGN ok=%{public}s build=%{public}s bundle=%{public}s ms=%{public}lld err=%{public}s",
                    r.ok ? "true" : "false", r.hapBuildType.c_str(), r.bundleName.c_str(),
                    static_cast<long long>(r.elapsedMs), r.error.c_str());

        std::ostringstream oss;
        oss << "{\"ok\":" << (r.ok ? "true" : "false")
            << ",\"userId\":\"" << EscapeJson(r.userId) << "\""
            << ",\"teamId\":\"" << EscapeJson(r.teamId) << "\""
            << ",\"certId\":\"" << EscapeJson(r.certId) << "\""
            << ",\"certName\":\"" << EscapeJson(r.certName) << "\""
            << ",\"certPath\":\"" << EscapeJson(r.certPath) << "\""
            << ",\"certReused\":" << (r.certReused ? "true" : "false")
            << ",\"deviceId\":\"" << EscapeJson(r.deviceId) << "\""
            << ",\"deviceUdid\":\"" << EscapeJson(r.deviceUdid) << "\""
            << ",\"deviceNewlyRegistered\":" << (r.deviceNewlyRegistered ? "true" : "false")
            << ",\"provisionId\":\"" << EscapeJson(r.provisionId) << "\""
            << ",\"profilePath\":\"" << EscapeJson(r.profilePath) << "\""
            << ",\"remoteProfileCleaned\":" << (r.remoteProfileCleaned ? "true" : "false")
            << ",\"bundleName\":\"" << EscapeJson(r.bundleName) << "\""
            << ",\"hapBuildType\":\"" << EscapeJson(r.hapBuildType) << "\""
            << ",\"signingProfileType\":\"" << EscapeJson(r.signingProfileType) << "\""
            << ",\"signedHapPath\":\"" << EscapeJson(r.signedHapPath) << "\""
            << ",\"verified\":" << (r.verified ? "true" : "false")
            << ",\"outputBytes\":" << r.outputBytes
            << ",\"elapsedMs\":" << r.elapsedMs
            << ",\"error\":\"" << EscapeJson(r.error) << "\"}";
        return oss.str();
    });
}

napi_value ReadHapInfoAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string hapPath = (argc >= 1) ? GetNapiString(env, args[0]) : "";

    return QueueJsonAsyncWork(env, "ReadHapInfoAsync", [hapPath]() -> std::string {
        HapBasicInfo hi = ReadHapBasicInfo(hapPath);
        std::ostringstream oss;
        oss << "{\"ok\":" << (hi.ok ? "true" : "false")
            << ",\"bundleName\":\"" << EscapeJson(hi.bundleName) << "\""
            << ",\"hapBuildType\":\"" << (hi.isDebugBuild ? "debug" : "release") << "\""
            << ",\"versionCode\":" << hi.versionCode
            << ",\"versionName\":\"" << EscapeJson(hi.versionName) << "\""
            << ",\"error\":\"" << EscapeJson(hi.error) << "\"}";
        return oss.str();
    });
}

}  // namespace arkdock
