/**
 * [INPUT]: 依赖 agc_autosign_client.h、http_client.h、OpenSSL RAND_bytes 与 cJSON
 * [OUTPUT]: 实现 DevEco Studio 26.0.1.450 AGC 自动签名云端 REST 客户端与协议纯函数
 * [POS]: poc/poc2-hap-resigner 云端 REST 客户端实现，供 debug_sign_orchestrator 与 cli_main 调用
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "agc_autosign_client.h"
#include "http_client.h"

#include "cJSON.h"
#include <openssl/rand.h>

#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <ctime>

namespace arkdock {
namespace {

// 全部路径与头常量均来自 DevEco Studio 26.0.1.450 (hos-project-mgmt-26.0.1.450.jar) 逆向实测
constexpr const char* kAgcUserAgent = "Chrome/49.0.2623.75";
constexpr const char* kAgcAcceptLang = "zh-CN";
constexpr const char* kPathUserTeam = "/api/ups/user-permission-service/v1/user-team-list";
constexpr const char* kPathCertList = "/api/cps/harmony-cert-manage/v1/cert/list";
constexpr const char* kPathCertAdd = "/api/cps/harmony-cert-manage/v1/cert/add";
constexpr const char* kPathCertDelete = "/api/cps/harmony-cert-manage/v1/cert/delete";
constexpr const char* kPathDeviceList = "/api/cps/device-manage/v1/device/list";
constexpr const char* kPathDeviceAdd = "/api/cps/device-manage/v1/device/add";
constexpr const char* kPathTestProvisionAdd = "/api/cps/provision-manage/v1/ide/test/provision/add";
constexpr const char* kPathProvisionDelete = "/api/cps/provision-manage/v1/provision/delete";
constexpr const char* kPathReapplyUrl = "/api/amis/app-manage/v1/objects/url/reapply";

// ============================================================================
// JSON 解析与规范化辅助
// ============================================================================

std::string JsonStr(const cJSON* obj, const char* key) {
    if (obj == nullptr) return "";
    const cJSON* item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (item == nullptr) return "";
    if (cJSON_IsString(item) && item->valuestring != nullptr) {
        return item->valuestring;
    }
    if (cJSON_IsNumber(item)) {
        char buf[64];
        std::snprintf(buf, sizeof(buf), "%.0f", item->valuedouble);
        return std::string(buf);
    }
    return "";
}

int JsonInt(const cJSON* obj, const char* key, int defaultVal) {
    if (obj == nullptr) return defaultVal;
    const cJSON* item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (item != nullptr && cJSON_IsNumber(item)) {
        return item->valueint;
    }
    return defaultVal;
}

bool CheckAgcRetSuccess(const cJSON* root, int& outCode, std::string& outMsg) {
    outCode = -1;
    outMsg.clear();
    if (root == nullptr || !cJSON_IsObject(root)) {
        outMsg = "invalid JSON root";
        return false;
    }
    const cJSON* ret = cJSON_GetObjectItemCaseSensitive(root, "ret");
    if (ret != nullptr && cJSON_IsObject(ret)) {
        outCode = JsonInt(ret, "code", -1);
        outMsg = JsonStr(ret, "msg");
        return outCode == 0;
    }
    const cJSON* code = cJSON_GetObjectItemCaseSensitive(root, "code");
    if (code != nullptr && cJSON_IsNumber(code)) {
        outCode = code->valueint;
        outMsg = JsonStr(root, "msg");
        return outCode == 0;
    }
    return false;
}

}  // namespace

// ============================================================================
// 协议纯函数（对齐 DevEco Studio 字节码规则）
// ============================================================================

std::string GenerateUniqueProvisionName(const std::string& bundleName) {
    // 对齐 AutoSigningConfigsService.addProvision: auto_<sanitized>_<rand>
    std::string clean;
    clean.reserve(bundleName.size());
    for (char c : bundleName) {
        if (std::isalnum(static_cast<unsigned char>(c)) || c == '_') {
            clean.push_back(c);
        } else {
            clean.push_back('_');
        }
    }
    if (clean.size() > 32) {
        clean.resize(32);
    }
    return "auto_" + clean + "_" + GenerateOAuthNonce().substr(0, 12);
}

bool IsValidHarmonyUdid(const std::string& udid) {
    if (udid.size() != 64) return false;
    for (unsigned char c : udid) {
        if (!std::isxdigit(c)) return false;
    }
    return true;
}

std::string MapDeviceTypeCode(const std::string& deviceType) {
    // 严格对齐 AutoSigningConfigsService.coverDeviceType
    if (deviceType == "1" || deviceType == "2" || deviceType == "4" ||
        deviceType == "8" || deviceType == "9") {
        return deviceType;
    }
    if (deviceType == "liteWearable") return "1";
    if (deviceType == "wearable") return "2";
    if (deviceType == "tv") return "8";
    if (deviceType == "router") return "9";
    return "4";  // phone / default
}

std::string FormatAutoSignCertName(const std::string& baseName) {
    // 严格对齐 AutoSigningConfigsService.addCertificate + CommonUtil.getAutoSignCerFileName
    std::string stripped;
    stripped.reserve(baseName.size());
    for (char c : baseName) {
        if (c == '\\' || c == '/' || c == '.' || c == ':') continue;
        stripped.push_back(c);
    }
    if (stripped.empty()) stripped = "arkdock";
    if (stripped.rfind("auto_debug_", 0) == 0) {
        return stripped + ".cer";
    }
    return "auto_debug_" + stripped + ".cer";
}

std::string GenerateAutoDeviceName() {
    unsigned int r = 0;
    RAND_bytes(reinterpret_cast<unsigned char*>(&r), sizeof(r));
    r %= 100000;
    auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::system_clock::now().time_since_epoch()
    ).count();
    return "auto_sign_device_No." + std::to_string(r) + std::to_string(ms);
}

// ============================================================================
// AgcAutoSignClient 构造与公共认证请求封装
// ============================================================================

AgcAutoSignClient::AgcAutoSignClient(OAuthSession session, std::string caFile)
    : session_(std::move(session)), caFile_(std::move(caFile)) {
    session_.loginHost = StripTrailingSlash(session_.loginHost);
    session_.agcSignHost = StripTrailingSlash(session_.agcSignHost);
    session_.agcUpsHost = StripTrailingSlash(session_.agcUpsHost);
    if (session_.teamId.empty()) {
        session_.teamId = session_.userId;
    }
}

std::vector<std::pair<std::string, std::string>> AgcAutoSignClient::BuildAuthHeaders(bool includeTeamId) const {
    std::vector<std::pair<std::string, std::string>> hdrs;
    hdrs.push_back({"uid", session_.userId});
    if (includeTeamId) {
        hdrs.push_back({"teamId", session_.teamId.empty() ? session_.userId : session_.teamId});
    }
    hdrs.push_back({"oauth2Token", session_.accessToken});
    hdrs.push_back({"User-Agent", kAgcUserAgent});
    hdrs.push_back({"accept-language", kAgcAcceptLang});
    return hdrs;
}

bool AgcAutoSignClient::ExecuteWithAutoRefresh(
    const std::string& method,
    const std::string& url,
    bool includeTeamId,
    const std::string& contentType,
    const std::string& body,
    int& outStatus,
    std::string& outBody,
    std::string& outError
) {
    outStatus = 0;
    outBody.clear();
    outError.clear();

    if (session_.userId.empty() || session_.accessToken.empty()) {
        outError = "OAuth session missing userId or accessToken";
        return false;
    }

    for (int attempt = 0; attempt < 2; ++attempt) {
        HttpRequest req;
        req.method = method;
        req.url = url;
        req.headers = BuildAuthHeaders(includeTeamId);
        if (!contentType.empty()) {
            req.headers.push_back({"Content-Type", contentType});
        }
        req.body = body;
        req.caFile = caFile_;

        HttpResponse resp = ExecuteHttpRequest(req);
        if (!resp.ok) {
            outError = resp.error;
            return false;
        }
        outStatus = resp.statusCode;
        outBody = std::move(resp.body);

        // 遇到 401 且持有 jwtToken 时，自动调用 jwToken/check(refresh=true) 续签并重试一次
        if (outStatus == 401 && attempt == 0 && autoRefreshOn401_ &&
            !session_.jwtToken.empty() && !session_.loginHost.empty()) {
            std::string refreshErr;
            if (CheckOrRefreshJwtToken(session_.loginHost, session_.jwtToken, true, caFile_, session_, refreshErr)) {
                tokenRefreshed_ = true;
                continue;
            }
            outError = "HTTP 401 and jwtToken refresh failed: " + refreshErr;
            return false;
        }
        return true;
    }
    return false;
}

// ============================================================================
// 1. 团队列表 / 证书列表 / 创建证书 / 删除证书
// ============================================================================

bool AgcAutoSignClient::GetUserTeamList(std::vector<AgcTeamInfo>& outTeams, std::string& outError) {
    outTeams.clear();
    if (session_.agcUpsHost.empty()) {
        outError = "agcUpsHost is empty (resolve GRS or pass --agcups-host)";
        return false;
    }
    int status = 0;
    std::string body;
    if (!ExecuteWithAutoRefresh("GET", session_.agcUpsHost + kPathUserTeam, false, "", "", status, body, outError)) {
        return false;
    }
    if (status != 200) {
        outError = "user-team-list HTTP " + std::to_string(status);
        return false;
    }

    cJSON* root = cJSON_ParseWithLength(body.data(), body.size());
    if (root == nullptr || !cJSON_IsObject(root)) {
        if (root != nullptr) cJSON_Delete(root);
        outError = "user-team-list invalid JSON";
        return false;
    }

    const cJSON* teams = cJSON_GetObjectItemCaseSensitive(root, "teams");
    if (teams != nullptr && cJSON_IsArray(teams)) {
        const cJSON* item = nullptr;
        cJSON_ArrayForEach(item, teams) {
            if (!cJSON_IsObject(item)) continue;
            AgcTeamInfo info;
            info.id = JsonStr(item, "id");
            info.name = JsonStr(item, "name");
            if (!info.id.empty()) {
                outTeams.push_back(std::move(info));
            }
        }
    }
    cJSON_Delete(root);
    return true;
}

bool AgcAutoSignClient::ListCertificates(std::vector<AgcCertInfo>& outCerts, std::string& outError) {
    outCerts.clear();
    if (session_.agcSignHost.empty()) {
        outError = "agcSignHost is empty (resolve GRS or pass --agcsign-host)";
        return false;
    }
    int status = 0;
    std::string body;
    if (!ExecuteWithAutoRefresh(
            "POST",
            session_.agcSignHost + kPathCertList,
            true,
            "application/x-www-form-urlencoded; charset=UTF-8",
            "",
            status,
            body,
            outError)) {
        return false;
    }
    if (status != 200) {
        outError = "cert/list HTTP " + std::to_string(status);
        return false;
    }

    cJSON* root = cJSON_ParseWithLength(body.data(), body.size());
    if (root == nullptr || !cJSON_IsObject(root)) {
        if (root != nullptr) cJSON_Delete(root);
        outError = "cert/list invalid JSON";
        return false;
    }

    int code = 0;
    std::string msg;
    if (cJSON_GetObjectItemCaseSensitive(root, "ret") != nullptr && !CheckAgcRetSuccess(root, code, msg)) {
        cJSON_Delete(root);
        outError = "cert/list failed: code=" + std::to_string(code) + " msg=" + msg;
        return false;
    }

    const cJSON* list = cJSON_GetObjectItemCaseSensitive(root, "certList");
    if (list != nullptr && cJSON_IsArray(list)) {
        const cJSON* item = nullptr;
        cJSON_ArrayForEach(item, list) {
            if (!cJSON_IsObject(item)) continue;
            AgcCertInfo info;
            info.id = JsonStr(item, "id");
            info.certName = JsonStr(item, "certName");
            info.certType = JsonStr(item, "certType");
            info.certObjectId = JsonStr(item, "certObjectId");
            info.sha256 = JsonStr(item, "sha256");
            info.createTime = JsonStr(item, "createTime");
            info.expireTime = JsonStr(item, "expireTime");
            outCerts.push_back(std::move(info));
        }
    }
    cJSON_Delete(root);
    return true;
}

bool AgcAutoSignClient::AddDebugCertificate(
    const std::string& csrPem,
    const std::string& certName,
    bool enableCapability,
    std::string& outError
) {
    if (session_.agcSignHost.empty()) {
        outError = "agcSignHost is empty";
        return false;
    }
    if (csrPem.empty() || certName.empty()) {
        outError = "csrPem and certName are required";
        return false;
    }

    std::vector<std::pair<std::string, std::string>> fields = {
        {"csr", csrPem},
        {"certName", certName},
        {"certType", "1"}
    };
    if (enableCapability) {
        fields.push_back({"reqSource", "IDE"});
    }
    std::string formBody = EncodeFormUrlEncoded(fields);

    int status = 0;
    std::string body;
    if (!ExecuteWithAutoRefresh(
            "POST",
            session_.agcSignHost + kPathCertAdd,
            true,
            "application/x-www-form-urlencoded; charset=UTF-8",
            formBody,
            status,
            body,
            outError)) {
        return false;
    }
    if (status == 403) {
        outError = "cert/add HTTP 403 (no AGC permission or real-name verification required)";
        return false;
    }
    if (status != 200) {
        outError = "cert/add HTTP " + std::to_string(status) + " body=" + body;
        return false;
    }

    cJSON* root = cJSON_ParseWithLength(body.data(), body.size());
    int code = -1;
    std::string msg;
    bool ok = CheckAgcRetSuccess(root, code, msg);
    if (root != nullptr) cJSON_Delete(root);
    if (!ok) {
        outError = "cert/add failed: code=" + std::to_string(code) + " msg=" + msg + " raw=" + body;
        return false;
    }
    return true;
}

bool AgcAutoSignClient::DeleteCertificate(const std::string& certId, std::string& outError) {
    if (session_.agcSignHost.empty() || certId.empty()) {
        outError = "agcSignHost and certId are required";
        return false;
    }

    cJSON* payload = cJSON_CreateObject();
    cJSON* ids = cJSON_CreateArray();
    cJSON_AddItemToArray(ids, cJSON_CreateString(certId.c_str()));
    cJSON_AddItemToObject(payload, "certIds", ids);
    char* jsonStr = cJSON_PrintUnformatted(payload);
    cJSON_Delete(payload);
    if (jsonStr == nullptr) {
        outError = "failed to serialize cert/delete JSON";
        return false;
    }
    std::string reqBody(jsonStr);
    cJSON_free(jsonStr);

    int status = 0;
    std::string body;
    if (!ExecuteWithAutoRefresh(
            "DELETE",
            session_.agcSignHost + kPathCertDelete,
            true,
            "application/json; charset=UTF-8",
            reqBody,
            status,
            body,
            outError)) {
        return false;
    }
    if (status != 200) {
        outError = "cert/delete HTTP " + std::to_string(status);
        return false;
    }
    cJSON* root = cJSON_ParseWithLength(body.data(), body.size());
    int code = 0;
    std::string msg;
    bool ok = (root == nullptr) ? false : CheckAgcRetSuccess(root, code, msg);
    if (root != nullptr) cJSON_Delete(root);
    if (!ok) {
        outError = "cert/delete failed: code=" + std::to_string(code) + " msg=" + msg;
        return false;
    }
    return true;
}

// ============================================================================
// 2. 设备列表（1-based 分页）与注册调试设备 UDID
// ============================================================================

bool AgcAutoSignClient::ListDevices(std::vector<AgcDeviceInfo>& outDevices, std::string& outError) {
    outDevices.clear();
    if (session_.agcSignHost.empty()) {
        outError = "agcSignHost is empty";
        return false;
    }

    constexpr int kPageSize = 100;
    constexpr int kMaxPages = 50;  // 边界保护，防止异常 totalCount 死循环
    int totalPages = 1;

    for (int page = 1; page <= totalPages && page <= kMaxPages; ++page) {
        std::string url = session_.agcSignHost + kPathDeviceList +
                          "?encodeFlag=0&start=" + std::to_string(page) +
                          "&pageSize=" + std::to_string(kPageSize);
        int status = 0;
        std::string body;
        if (!ExecuteWithAutoRefresh("GET", url, true, "", "", status, body, outError)) {
            return false;
        }
        if (status != 200) {
            outError = "device/list HTTP " + std::to_string(status);
            return false;
        }

        cJSON* root = cJSON_ParseWithLength(body.data(), body.size());
        if (root == nullptr || !cJSON_IsObject(root)) {
            if (root != nullptr) cJSON_Delete(root);
            outError = "device/list invalid JSON";
            return false;
        }

        int code = 0;
        std::string msg;
        if (cJSON_GetObjectItemCaseSensitive(root, "ret") != nullptr && !CheckAgcRetSuccess(root, code, msg)) {
            cJSON_Delete(root);
            outError = "device/list failed: code=" + std::to_string(code) + " msg=" + msg;
            return false;
        }

        if (page == 1) {
            int totalCount = JsonInt(root, "totalCount", 0);
            if (totalCount > kPageSize) {
                totalPages = (totalCount / kPageSize) + ((totalCount % kPageSize) != 0 ? 1 : 0);
            }
        }

        const cJSON* list = cJSON_GetObjectItemCaseSensitive(root, "list");
        if (list != nullptr && cJSON_IsArray(list)) {
            const cJSON* item = nullptr;
            cJSON_ArrayForEach(item, list) {
                if (!cJSON_IsObject(item)) continue;
                AgcDeviceInfo info;
                info.id = JsonStr(item, "id");
                info.deviceName = JsonStr(item, "deviceName");
                info.udid = JsonStr(item, "udid");
                info.deviceType = JsonStr(item, "deviceType");
                info.createTime = JsonStr(item, "createTime");
                outDevices.push_back(std::move(info));
            }
        }
        cJSON_Delete(root);
    }
    return true;
}

bool AgcAutoSignClient::AddDevice(
    const std::string& udid,
    const std::string& deviceType,
    const std::string& deviceName,
    std::string& outError
) {
    if (session_.agcSignHost.empty()) {
        outError = "agcSignHost is empty";
        return false;
    }
    if (!IsValidHarmonyUdid(udid)) {
        outError = "invalid HarmonyOS UDID (expected 64 hex characters)";
        return false;
    }

    std::string effName = deviceName.empty() ? GenerateAutoDeviceName() : deviceName;
    std::string typeCode = MapDeviceTypeCode(deviceType);

    std::string formBody = EncodeFormUrlEncoded({
        {"deviceName", effName},
        {"udid", udid},
        {"deviceType", typeCode}
    });

    int status = 0;
    std::string body;
    if (!ExecuteWithAutoRefresh(
            "POST",
            session_.agcSignHost + kPathDeviceAdd,
            true,
            "application/x-www-form-urlencoded; charset=UTF-8",
            formBody,
            status,
            body,
            outError)) {
        return false;
    }
    if (status != 200) {
        outError = "device/add HTTP " + std::to_string(status) + " body=" + body;
        return false;
    }

    cJSON* root = cJSON_ParseWithLength(body.data(), body.size());
    int code = -1;
    std::string msg;
    bool ok = CheckAgcRetSuccess(root, code, msg);
    if (root != nullptr) cJSON_Delete(root);
    if (!ok) {
        if (code == 205389859 || body.find("205389859") != std::string::npos) {
            outError = "device/add failed (205389859): AGC debug device limit reached";
        } else if (code == 205389857 || body.find("205389857") != std::string::npos) {
            outError = "device/add failed (205389857): duplicate deviceName";
        } else {
            outError = "device/add failed: code=" + std::to_string(code) + " msg=" + msg + " raw=" + body;
        }
        return false;
    }
    return true;
}

// ============================================================================
// 3. 创建/删除调试 Profile (.p7b) 与对象预签名 URL 换取
// ============================================================================

AgcProvisionCreateResult AgcAutoSignClient::CreateTestDebugProvision(
    const std::vector<std::string>& certIds,
    const std::string& bundleName,
    const std::vector<std::string>& deviceIds,
    const std::string& provisionName,
    const std::vector<std::string>& aclPermissions
) {
    AgcProvisionCreateResult res;
    if (session_.agcSignHost.empty()) {
        res.error = "agcSignHost is empty";
        return res;
    }
    if (certIds.empty() || deviceIds.empty() || bundleName.empty()) {
        res.error = "certIds, deviceIds, and bundleName are required";
        return res;
    }

    std::string effName = provisionName.empty() ? GenerateUniqueProvisionName(bundleName) : provisionName;

    cJSON* payload = cJSON_CreateObject();
    cJSON* certArr = cJSON_CreateArray();
    for (const auto& cid : certIds) cJSON_AddItemToArray(certArr, cJSON_CreateString(cid.c_str()));
    cJSON_AddItemToObject(payload, "certList", certArr);

    cJSON_AddStringToObject(payload, "packageName", bundleName.c_str());

    cJSON* devArr = cJSON_CreateArray();
    for (const auto& did : deviceIds) cJSON_AddItemToArray(devArr, cJSON_CreateString(did.c_str()));
    cJSON_AddItemToObject(payload, "deviceList", devArr);

    cJSON_AddStringToObject(payload, "provisionName", effName.c_str());

    cJSON* aclArr = cJSON_CreateArray();
    for (const auto& perm : aclPermissions) cJSON_AddItemToArray(aclArr, cJSON_CreateString(perm.c_str()));
    cJSON_AddItemToObject(payload, "aclPermissionList", aclArr);

    char* jsonStr = cJSON_PrintUnformatted(payload);
    cJSON_Delete(payload);
    if (jsonStr == nullptr) {
        res.error = "failed to serialize provision/add JSON";
        return res;
    }
    std::string reqBody(jsonStr);
    cJSON_free(jsonStr);

    int status = 0;
    std::string body;
    if (!ExecuteWithAutoRefresh(
            "POST",
            session_.agcSignHost + kPathTestProvisionAdd,
            true,
            "application/json",
            reqBody,
            status,
            body,
            res.error)) {
        return res;
    }
    if (status != 200) {
        res.error = "ide/test/provision/add HTTP " + std::to_string(status) + " body=" + body;
        return res;
    }

    cJSON* root = cJSON_ParseWithLength(body.data(), body.size());
    if (root == nullptr || !cJSON_IsObject(root)) {
        if (root != nullptr) cJSON_Delete(root);
        res.error = "ide/test/provision/add invalid JSON";
        return res;
    }

    int code = -1;
    std::string msg;
    if (!CheckAgcRetSuccess(root, code, msg)) {
        cJSON_Delete(root);
        res.error = "ide/test/provision/add failed: code=" + std::to_string(code) + " msg=" + msg + " raw=" + body;
        return res;
    }

    // 兼容两种返回结构：顶层字段（默认 test 模式）与 provisionInfo 嵌套对象（enableCapability 模式）
    const cJSON* target = root;
    const cJSON* infoObj = cJSON_GetObjectItemCaseSensitive(root, "provisionInfo");
    if (infoObj != nullptr && cJSON_IsObject(infoObj)) {
        target = infoObj;
    }

    res.provisionFileUrl = JsonStr(target, "provisionFileUrl");
    res.provisionId = JsonStr(target, "id");
    cJSON_Delete(root);

    if (res.provisionFileUrl.empty()) {
        res.error = "ide/test/provision/add response missing provisionFileUrl";
        return res;
    }
    res.ok = true;
    return res;
}

bool AgcAutoSignClient::DeleteProvision(const std::string& provisionId, std::string& outError) {
    if (session_.agcSignHost.empty() || provisionId.empty()) {
        outError = "agcSignHost and provisionId are required";
        return false;
    }

    std::string url = session_.agcSignHost + kPathProvisionDelete + "?id=" + UrlEncode(provisionId);
    int status = 0;
    std::string body;
    if (!ExecuteWithAutoRefresh(
            "DELETE",
            url,
            true,
            "application/json; charset=UTF-8",
            "{}",
            status,
            body,
            outError)) {
        return false;
    }
    if (status != 200) {
        outError = "provision/delete HTTP " + std::to_string(status);
        return false;
    }
    return true;
}

bool AgcAutoSignClient::ReapplyDownloadUrl(
    const std::string& sourceUrl,
    std::string& outNewUrl,
    std::string& outError
) {
    outNewUrl.clear();
    if (session_.agcSignHost.empty() || sourceUrl.empty()) {
        outError = "agcSignHost and sourceUrl are required";
        return false;
    }

    std::string formBody = EncodeFormUrlEncoded({{"sourceUrls", sourceUrl}});
    int status = 0;
    std::string body;
    if (!ExecuteWithAutoRefresh(
            "POST",
            session_.agcSignHost + kPathReapplyUrl,
            true,
            "application/x-www-form-urlencoded; charset=UTF-8",
            formBody,
            status,
            body,
            outError)) {
        return false;
    }
    if (status != 200) {
        outError = "objects/url/reapply HTTP " + std::to_string(status);
        return false;
    }

    cJSON* root = cJSON_ParseWithLength(body.data(), body.size());
    if (root == nullptr || !cJSON_IsObject(root)) {
        if (root != nullptr) cJSON_Delete(root);
        outError = "objects/url/reapply invalid JSON";
        return false;
    }

    const cJSON* urlsInfo = cJSON_GetObjectItemCaseSensitive(root, "urlsInfo");
    if (urlsInfo != nullptr && cJSON_IsArray(urlsInfo)) {
        const cJSON* item = nullptr;
        cJSON_ArrayForEach(item, urlsInfo) {
            if (!cJSON_IsObject(item)) continue;
            std::string candidate = JsonStr(item, "newUrl");
            if (!candidate.empty()) {
                outNewUrl = candidate;
                break;
            }
        }
    }
    cJSON_Delete(root);

    if (outNewUrl.empty()) {
        outError = "objects/url/reapply returned no newUrl";
        return false;
    }
    return true;
}

bool AgcAutoSignClient::DownloadObjectToFile(
    const std::string& sourceUrl,
    const std::string& outFilePath,
    std::string& outError
) {
    std::string presignedUrl;
    if (!ReapplyDownloadUrl(sourceUrl, presignedUrl, outError)) {
        return false;
    }
    return DownloadUrlToFile(presignedUrl, outFilePath, caFile_, outError);
}

}  // namespace arkdock
