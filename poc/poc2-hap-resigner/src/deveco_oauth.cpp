/**
 * [INPUT]: 依赖 deveco_oauth.h、http_client.h、loopback_http_server.h、OpenSSL RAND_bytes 与 cJSON
 * [OUTPUT]: 实现跨平台 GRS 2.0 路由查询、两段式可取消本地回环 OAuth 授权与 tempToken/jwtToken 交换
 * [POS]: poc/poc2-hap-resigner 认证核心实现，同时服务 macOS/Windows/Linux PC CLI 与 HarmonyOS ArkDock NAPI
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "deveco_oauth.h"
#include "http_client.h"
#include "loopback_http_server.h"

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <shellapi.h>
#endif

#include "cJSON.h"
#include <openssl/rand.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <sstream>

namespace arkdock {
namespace {

// 全部协议常量均来自 DevEco Studio 26.0.1.450 (login-26.0.1.450.jar / hwlib.jar) 字节码实测
constexpr const char* kLoginHostFallback = "https://devecostudio.huawei.com";
constexpr const char* kGrsUserAgent = "com.huawei.deveco.common-grs/0.1 (Windows;Linux;Mac) Deveco-grs/-1";
constexpr const char* kGrsServiceRegion = "com.huawei.devecostudio.region";
constexpr const char* kDevEcoAppId = "1007";
constexpr const char* kAuthApplyPath = "/console/DevEcoIDE/apply";
constexpr const char* kLoginSuccessPath = "/console/DevEcoIDE/loginSuccess";
constexpr const char* kLoginFailedPath = "/console/DevEcoIDE/loginFailed";
constexpr const char* kCheckTempTokenPath = "/authrouter/auth/api/temptoken/check";
constexpr const char* kCheckJwtTokenPath = "/authrouter/auth/api/jwToken/check";

// ============================================================================
// 辅助工具：JSON 读取、JWT 格式校验、浏览器拉起、HTTP 回环解析
// ============================================================================

std::string ReadJsonString(const cJSON* obj, const char* key) {
    if (obj == nullptr) return "";
    const cJSON* item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (item == nullptr) return "";
    if (cJSON_IsString(item) && item->valuestring != nullptr) {
        return item->valuestring;
    }
    if (cJSON_IsBool(item)) {
        return cJSON_IsTrue(item) ? "true" : "false";
    }
    if (cJSON_IsNumber(item)) {
        char buf[64];
        std::snprintf(buf, sizeof(buf), "%.0f", item->valuedouble);
        return std::string(buf);
    }
    return "";
}

std::string TrimWhitespace(const std::string& s) {
    size_t b = 0;
    while (b < s.size() && (s[b] == ' ' || s[b] == '\t' || s[b] == '\r' || s[b] == '\n')) ++b;
    size_t e = s.size();
    while (e > b && (s[e - 1] == ' ' || s[e - 1] == '\t' || s[e - 1] == '\r' || s[e - 1] == '\n')) --e;
    return s.substr(b, e - b);
}

bool IsThreeSegmentJwt(const std::string& token) {
    if (token.empty()) return false;
    size_t dot1 = token.find('.');
    if (dot1 == std::string::npos || dot1 == 0) return false;
    size_t dot2 = token.find('.', dot1 + 1);
    if (dot2 == std::string::npos || dot2 == dot1 + 1 || dot2 + 1 >= token.size()) return false;
    return token.find('.', dot2 + 1) == std::string::npos;
}

void TryOpenUrlInBrowser(const std::string& url) {
#ifdef __APPLE__
    pid_t pid = ::fork();
    if (pid == 0) {
        char* const argv[] = {
            const_cast<char*>("/usr/bin/open"),
            const_cast<char*>(url.c_str()),
            nullptr
        };
        ::execv("/usr/bin/open", argv);
        ::_exit(127);
    }
#elif defined(_WIN32)
    ShellExecuteA(nullptr, "open", url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
#elif defined(__linux__) && !defined(__OHOS__)
    pid_t pid = ::fork();
    if (pid == 0) {
        char* const argv[] = {
            const_cast<char*>("xdg-open"),
            const_cast<char*>(url.c_str()),
            nullptr
        };
        ::execvp("xdg-open", argv);
        ::_exit(127);
    }
#else
    (void)url;
#endif
}

std::string ResolveRedirectLoginHost(const std::string& currentHost, const std::string& siteId) {
    if (!currentHost.empty() && currentHost != kLoginHostFallback) {
        return currentHost;
    }
    if (siteId == "1") {
        return "https://cn.devecostudio.huawei.com";
    }
    return kLoginHostFallback;
}

bool ParseGrsJson(const std::string& jsonStr, GrsEndpoints& out, std::string& err) {
    cJSON* root = cJSON_ParseWithLength(jsonStr.data(), jsonStr.size());
    if (root == nullptr || !cJSON_IsObject(root)) {
        if (root != nullptr) cJSON_Delete(root);
        err = "GRS response is not valid JSON";
        return false;
    }

    std::string resultCode = ReadJsonString(root, "resultCode");
    if (resultCode != "0") {
        cJSON_Delete(root);
        err = "GRS returned non-zero resultCode: " + resultCode;
        return false;
    }

    const cJSON* services = cJSON_GetObjectItemCaseSensitive(root, "services");
    const cJSON* region = (services != nullptr)
        ? cJSON_GetObjectItemCaseSensitive(services, kGrsServiceRegion)
        : nullptr;
    if (region == nullptr || !cJSON_IsObject(region)) {
        cJSON_Delete(root);
        err = std::string("GRS response missing ") + kGrsServiceRegion;
        return false;
    }

    std::string loginHost = StripTrailingSlash(ReadJsonString(region, "spaceintroduce"));
    std::string agcSignHost = StripTrailingSlash(ReadJsonString(region, "agcsign"));
    std::string agcUpsHost = StripTrailingSlash(ReadJsonString(region, "agcups"));
    cJSON_Delete(root);

    if (loginHost.empty() && agcSignHost.empty() && agcUpsHost.empty()) {
        err = "GRS region object contains no known endpoints";
        return false;
    }
    if (!loginHost.empty()) out.loginHost = loginHost;
    if (!agcSignHost.empty()) out.agcSignHost = agcSignHost;
    if (!agcUpsHost.empty()) out.agcUpsHost = agcUpsHost;
    return true;
}

}  // namespace

// ============================================================================
// 协议纯函数实现
// ============================================================================

std::vector<std::string> DefaultDevEcoGrsUrls() {
    // 来自 DevEco Studio hwlib.jar :: grs.properties
    return {
        "https://grs.dbankcloud.com/grs/2.0/router",
        "https://grs.dbankcloud.cn/grs/2.0/router",
        "https://grs.dbankcloud.asia/grs/2.0/router",
        "https://grs.platform.dbankcloud.ru/grs/2.0/router"
    };
}

void MapSiteIdToRegion(
    const std::string& siteId,
    std::string& outCountryCode,
    std::string& outLanguage
) {
    // 对齐 HiAiLoginService$LoginTask.getLoginParams
    if (siteId == "1") {
        outCountryCode = "CN";
        outLanguage = "zh_CN";
    } else if (siteId == "5") {
        outCountryCode = "SG";
        outLanguage = "zh_CN";
    } else if (siteId == "7") {
        outCountryCode = "DE";
        outLanguage = "de_DE";
    } else if (siteId == "8") {
        outCountryCode = "RU";
        outLanguage = "ru_RU";
    } else {
        outCountryCode = "CN";
        outLanguage = "zh_CN";
    }
}

std::string GenerateOAuthNonce() {
    unsigned char bytes[16] = {0};
    if (RAND_bytes(bytes, sizeof(bytes)) != 1) {
        // 极端退化保护：混入高精度时间
        auto now = std::chrono::steady_clock::now().time_since_epoch().count();
        std::memcpy(bytes, &now, std::min(sizeof(bytes), sizeof(now)));
    }
    static const char kHex[] = "0123456789abcdef";
    std::string out;
    out.reserve(32);
    for (unsigned char b : bytes) {
        out.push_back(kHex[(b >> 4) & 0x0F]);
        out.push_back(kHex[b & 0x0F]);
    }
    return out;
}

std::string BuildAuthorizeUrl(
    const std::string& loginHost,
    uint16_t port,
    const std::string& nonce
) {
    std::string base = StripTrailingSlash(loginHost.empty() ? kLoginHostFallback : loginHost);
    return base + kAuthApplyPath +
           "?port=" + std::to_string(port) +
           "&appid=" + kDevEcoAppId +
           "&code=" + UrlEncode(nonce);
}

// ============================================================================
// GRS 2.0 路由动态解析
// ============================================================================

GrsEndpoints ResolveGrsEndpoints(const OAuthConfig& cfg) {
    GrsEndpoints res;
    res.countryCode = cfg.countryCode.empty() ? "CN" : cfg.countryCode;

    // 若三个域名均已显式覆写，无需触网查询 GRS
    if (!cfg.loginHostOverride.empty() && !cfg.agcSignHostOverride.empty() && !cfg.agcUpsHostOverride.empty()) {
        res.loginHost = StripTrailingSlash(cfg.loginHostOverride);
        res.agcSignHost = StripTrailingSlash(cfg.agcSignHostOverride);
        res.agcUpsHost = StripTrailingSlash(cfg.agcUpsHostOverride);
        res.sourceRouter = "override";
        res.ok = true;
        return res;
    }

    std::vector<std::string> routers = cfg.grsUrls.empty() ? DefaultDevEcoGrsUrls() : cfg.grsUrls;
    std::string firstErr;
    std::string lastErr;
    for (const std::string& router : routers) {
        if (router.empty()) continue;
        HttpRequest req;
        req.method = "POST";
        req.url = router + "?issue_country=" + UrlEncode(res.countryCode) + "&app_name=devecostudio";
        req.headers.push_back({"User-Agent", kGrsUserAgent});
        req.headers.push_back({"Content-Type", "application/json; charset=utf-8"});
        req.caFile = cfg.caFile;
        req.connectTimeoutMs = 8000;
        req.ioTimeoutMs = 10000;

        HttpResponse resp = ExecuteHttpRequest(req);
        if (!resp.ok) {
            if (firstErr.empty()) firstErr = resp.error;
            lastErr = resp.error;
            continue;
        }
        if (resp.statusCode != 200) {
            std::string e = "GRS HTTP " + std::to_string(resp.statusCode);
            if (firstErr.empty()) firstErr = e;
            lastErr = e;
            continue;
        }
        std::string parseErr;
        if (ParseGrsJson(resp.body, res, parseErr)) {
            res.sourceRouter = router;
            res.ok = true;
            break;
        }
        if (firstErr.empty()) firstErr = parseErr;
        lastErr = parseErr;
    }

    // 应用局部覆写
    if (!cfg.loginHostOverride.empty()) res.loginHost = StripTrailingSlash(cfg.loginHostOverride);
    if (!cfg.agcSignHostOverride.empty()) res.agcSignHost = StripTrailingSlash(cfg.agcSignHostOverride);
    if (!cfg.agcUpsHostOverride.empty()) res.agcUpsHost = StripTrailingSlash(cfg.agcUpsHostOverride);

    if (res.loginHost.empty()) {
        res.loginHost = kLoginHostFallback;
    }
    if (!res.ok) {
        std::string diagErr = !firstErr.empty() ? firstErr : (lastErr.empty() ? "all GRS routers failed" : lastErr);
        if (!cfg.agcSignHostOverride.empty()) {
            res.ok = true;
            res.sourceRouter = "override+fallback";
        } else {
            res.error = diagErr;
        }
    }
    return res;
}

// ============================================================================
// tempToken -> jwtToken 与 jwtToken -> accessToken 交换/刷新
// ============================================================================

bool ExchangeTempToken(
    const std::string& loginHost,
    const std::string& tempToken,
    const std::string& countryCode,
    const std::string& clientVersion,
    const std::string& caFile,
    std::string& outJwtToken,
    std::string& outError
) {
    outJwtToken.clear();
    outError.clear();
    if (tempToken.empty()) {
        outError = "tempToken is empty";
        return false;
    }

    std::string base = StripTrailingSlash(loginHost.empty() ? kLoginHostFallback : loginHost);
    std::string site = countryCode.empty() ? "CN" : countryCode;
    std::string ver = clientVersion.empty() ? "26.0.1.450" : clientVersion;

    HttpRequest req;
    req.method = "GET";
    req.url = base + kCheckTempTokenPath +
              "?site=" + UrlEncode(site) +
              "&tempToken=" + UrlEncode(tempToken) +
              "&appid=" + kDevEcoAppId +
              "&version=" + UrlEncode(ver);
    req.headers.push_back({"User-Agent", "Chrome/49.0.2623.75"});
    req.headers.push_back({"accept-language", "zh-CN"});
    req.headers.push_back({"Accept-Encoding", "identity"});
    req.caFile = caFile;

    HttpResponse resp = ExecuteHttpRequest(req);
    if (!resp.ok) {
        outError = "temptoken/check network error: " + resp.error;
        return false;
    }
    if (resp.statusCode != 200) {
        outError = "temptoken/check HTTP " + std::to_string(resp.statusCode);
        return false;
    }

    std::string candidate = TrimWhitespace(resp.body);
    // 兼容服务端直接返回裸 JWT 或 JSON 包裹字符串
    if (candidate.size() >= 2 && candidate.front() == '"' && candidate.back() == '"') {
        candidate = candidate.substr(1, candidate.size() - 2);
    }
    if (!IsThreeSegmentJwt(candidate)) {
        outError = "temptoken/check did not return a valid 3-segment JWT";
        return false;
    }
    outJwtToken = candidate;
    return true;
}

bool CheckOrRefreshJwtToken(
    const std::string& loginHost,
    const std::string& jwtToken,
    bool refresh,
    const std::string& caFile,
    OAuthSession& inOutSession,
    std::string& outError
) {
    outError.clear();
    if (jwtToken.empty()) {
        outError = "jwtToken is empty";
        return false;
    }

    std::string base = StripTrailingSlash(loginHost.empty() ? kLoginHostFallback : loginHost);
    HttpRequest req;
    req.method = "GET";
    req.url = base + kCheckJwtTokenPath;
    // 严格按实网抓包与 HttpHelpDeveco.checkNewToken：jwtToken/refresh 位于 HTTP Request Headers
    req.headers.push_back({"jwtToken", jwtToken});
    req.headers.push_back({"refresh", refresh ? "true" : "false"});
    req.headers.push_back({"User-Agent", "Chrome/49.0.2623.75"});
    req.headers.push_back({"accept-language", "zh-CN"});
    req.headers.push_back({"Accept-Encoding", "identity"});
    req.caFile = caFile;

    HttpResponse resp = ExecuteHttpRequest(req);
    if (!resp.ok) {
        outError = "jwToken/check network error: " + resp.error;
        return false;
    }
    if (resp.statusCode != 200) {
        outError = "jwToken/check HTTP " + std::to_string(resp.statusCode);
        return false;
    }

    cJSON* root = cJSON_ParseWithLength(resp.body.data(), resp.body.size());
    if (root == nullptr || !cJSON_IsObject(root)) {
        if (root != nullptr) cJSON_Delete(root);
        outError = "jwToken/check response is not valid JSON";
        return false;
    }

    const cJSON* statusItem = cJSON_GetObjectItemCaseSensitive(root, "status");
    bool statusOk = (statusItem != nullptr && cJSON_IsTrue(statusItem));
    const cJSON* userInfo = cJSON_GetObjectItemCaseSensitive(root, "userInfo");
    if (!statusOk || userInfo == nullptr || !cJSON_IsObject(userInfo)) {
        cJSON_Delete(root);
        outError = "jwToken/check returned status=false or missing userInfo (token may be expired)";
        return false;
    }

    std::string accessToken = ReadJsonString(userInfo, "accessToken");
    std::string userId = ReadJsonString(userInfo, "userId");
    if (accessToken.empty() || userId.empty()) {
        cJSON_Delete(root);
        outError = "jwToken/check userInfo missing accessToken or userId";
        return false;
    }

    inOutSession.jwtToken = jwtToken;
    inOutSession.accessToken = accessToken;
    inOutSession.refreshToken = ReadJsonString(userInfo, "refreshToken");
    inOutSession.userId = userId;
    if (inOutSession.teamId.empty()) {
        inOutSession.teamId = userId;
    }
    std::string nickName = ReadJsonString(userInfo, "nickName");
    std::string rawName = ReadJsonString(userInfo, "name");
    inOutSession.userName = (!nickName.empty() && nickName.find("****") == std::string::npos)
                                ? nickName
                                : (!nickName.empty() ? nickName : rawName);
    inOutSession.nationalCode = ReadJsonString(userInfo, "nationalCode");
    inOutSession.realName = ReadJsonString(userInfo, "realName");
    inOutSession.loginHost = base;
    inOutSession.updatedAtEpoch = static_cast<int64_t>(std::time(nullptr));

    cJSON_Delete(root);
    return true;
}

// ============================================================================
// 两段式可取消回环 OAuth 监听实现（PC 与 ArkDock 端侧共用）
// ============================================================================

struct LoopbackOAuthHandle {
    OAuthConfig cfg;
    std::string loginHost;
    std::string nonce;
    std::string authUrl;
    uint16_t boundPort = 0;
    LoopbackListener listener;
    std::atomic<bool> cancelled{false};
};

LoopbackStartResult StartLoopbackOAuth(const OAuthConfig& cfg) {
    LoopbackStartResult start;

    // 1. 解析初始 GRS 登录入口（若 GRS 暂不可达仍允许使用 login.url.back 保底发起登录）
    GrsEndpoints grs = ResolveGrsEndpoints(cfg);
    std::string loginHost = grs.loginHost.empty() ? kLoginHostFallback : grs.loginHost;

    // 2. 启动 127.0.0.1 + [::1] 双栈回环监听
    auto h = std::make_shared<LoopbackOAuthHandle>();
    uint16_t boundPort = 0;
    if (!h->listener.Open(cfg.listenPort, boundPort, start.error)) {
        return start;
    }

    // 3. 生成本次登录专属 CSRF Nonce 并构造授权 URL
    h->cfg = cfg;
    h->loginHost = loginHost;
    h->nonce = GenerateOAuthNonce();
    h->boundPort = boundPort;
    h->authUrl = BuildAuthorizeUrl(loginHost, boundPort, h->nonce);

    start.ok = true;
    start.handle = h;
    start.authUrl = h->authUrl;
    start.boundPort = boundPort;
    return start;
}

void CancelLoopbackOAuth(const std::shared_ptr<LoopbackOAuthHandle>& handle) {
    if (handle != nullptr) {
        handle->cancelled.store(true);
    }
}

OAuthLoginResult WaitLoopbackOAuth(const std::shared_ptr<LoopbackOAuthHandle>& handle) {
    OAuthLoginResult res;
    if (handle == nullptr || !handle->listener.Valid()) {
        res.error = "invalid loopback OAuth handle";
        return res;
    }

    res.authUrl = handle->authUrl;
    res.boundPort = handle->boundPort;
    std::string loginHost = handle->loginHost;
    const OAuthConfig& cfg = handle->cfg;

    auto deadline = std::chrono::steady_clock::now() +
                    std::chrono::seconds(cfg.timeoutSec > 0 ? cfg.timeoutSec : 300);
    std::string tempToken;
    std::string siteId = "1";
    std::string successRedirectUrl;
    bool gotCallback = false;

    while (!gotCallback) {
        if (handle->cancelled.load()) {
            handle->listener.Close();
            res.error = "OAuth login cancelled by user";
            return res;
        }
        auto now = std::chrono::steady_clock::now();
        if (now >= deadline) {
            handle->listener.Close();
            res.error = "OAuth loopback callback timed out";
            return res;
        }
        int remainMs = static_cast<int>(
            std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now).count()
        );
        int sliceMs = std::min(remainMs, 250);
        net::ScopedSocket clientFd;
        std::string acceptErr;
        int ar = handle->listener.AcceptWithTimeout(sliceMs, clientFd, acceptErr);
        if (ar < 0) {
            handle->listener.Close();
            res.error = acceptErr;
            return res;
        }
        if (ar == 0 || !clientFd.Valid()) {
            continue;
        }

        LoopbackHttpReq req = ReadLoopbackRequest(clientFd.Get());
        if (!req.ok) continue;

        if (req.path == "/favicon.ico") {
            SendLoopbackResponse(clientFd.Get(), "204 No Content", "", "");
            continue;
        }
        if (req.path != "/callback") {
            SendLoopbackResponse(clientFd.Get(), "404 Not Found", "Content-Type: text/plain\r\n", "Not Found");
            continue;
        }

        // 同时支持 POST form-urlencoded / multipart（DevEco 实测）与 GET query 兜底
        std::map<std::string, std::string> params;
        if (req.method == "POST") {
            auto ctIt = req.headers.find("content-type");
            if (ctIt != req.headers.end() && ToLowerAscii(ctIt->second).find("multipart/form-data") != std::string::npos) {
                params = ParseMultipartFormFields(req.body, ctIt->second);
            } else {
                params = ParseFormUrlEncoded(req.body);
            }
            if (params.empty() && !req.query.empty()) {
                params = ParseFormUrlEncoded(req.query);
            }
        } else {
            params = ParseFormUrlEncoded(req.query);
        }

        const std::string cbCode = params.count("code") ? params["code"] : "";
        const std::string cbQuit = params.count("quit") ? params["quit"] : "";
        const std::string cbTemp = params.count("tempToken") ? params["tempToken"] : "";
        const std::string cbSite = params.count("siteId") ? params["siteId"] : "";

        // CSRF 防护：严格比对本地随机 nonce
        if (cbCode != handle->nonce) {
            SendLoopbackResponse(clientFd.Get(), "403 Forbidden", "Content-Type: text/plain\r\n", "Invalid OAuth state code");
            continue;
        }

        std::string redirectHost = ResolveRedirectLoginHost(loginHost, cbSite.empty() ? siteId : cbSite);
        if (!cbQuit.empty()) {
            SendLoopbackRedirect(clientFd.Get(), redirectHost + kLoginFailedPath);
            handle->listener.Close();
            res.error = "user cancelled OAuth authorization (" + cbQuit + ")";
            return res;
        }

        if (cbTemp.empty()) {
            SendLoopbackRedirect(clientFd.Get(), redirectHost + kLoginFailedPath);
            handle->listener.Close();
            res.error = "OAuth callback missing tempToken";
            return res;
        }

        tempToken = cbTemp;
        if (!cbSite.empty()) siteId = cbSite;
        successRedirectUrl = redirectHost + kLoginSuccessPath;
        SendLoopbackRedirect(clientFd.Get(), successRedirectUrl);
        gotCallback = true;
    }

    // 5. 在保持 listener 短暂就绪期间完成换票，确保浏览器尾随重试/favicon 均友好重定向而非 ECONNREFUSED
    std::string countryCode;
    std::string language;
    MapSiteIdToRegion(siteId, countryCode, language);

    OAuthConfig regionCfg = cfg;
    regionCfg.countryCode = countryCode;
    GrsEndpoints regionGrs = ResolveGrsEndpoints(regionCfg);
    if (!regionGrs.loginHost.empty()) loginHost = regionGrs.loginHost;

    // 6. tempToken -> jwtToken
    std::string jwtToken;
    if (!ExchangeTempToken(loginHost, tempToken, countryCode, cfg.clientVersion, cfg.caFile, jwtToken, res.error)) {
        DrainFollowUpLoopbackRequests(handle->listener, successRedirectUrl, 200);
        handle->listener.Close();
        return res;
    }

    // 7. jwtToken -> accessToken + userInfo
    res.session.siteId = siteId;
    res.session.countryCode = countryCode;
    res.session.loginHost = loginHost;
    res.session.agcSignHost = regionGrs.agcSignHost;
    res.session.agcUpsHost = regionGrs.agcUpsHost;
    if (!CheckOrRefreshJwtToken(loginHost, jwtToken, false, cfg.caFile, res.session, res.error)) {
        DrainFollowUpLoopbackRequests(handle->listener, successRedirectUrl, 200);
        handle->listener.Close();
        return res;
    }

    if (res.session.agcSignHost.empty() && !res.session.nationalCode.empty() &&
        res.session.nationalCode != countryCode) {
        regionCfg.countryCode = res.session.nationalCode;
        GrsEndpoints natGrs = ResolveGrsEndpoints(regionCfg);
        if (!natGrs.agcSignHost.empty()) res.session.agcSignHost = natGrs.agcSignHost;
        if (!natGrs.agcUpsHost.empty()) res.session.agcUpsHost = natGrs.agcUpsHost;
    }

    DrainFollowUpLoopbackRequests(handle->listener, successRedirectUrl, 250);
    handle->listener.Close();
    res.ok = true;
    return res;
}

OAuthLoginResult RunLoopbackOAuthLogin(
    const OAuthConfig& cfg,
    const std::function<void(const std::string& authUrl, uint16_t port)>& onAuthUrlReady
) {
    LoopbackStartResult started = StartLoopbackOAuth(cfg);
    if (!started.ok) {
        OAuthLoginResult res;
        res.error = started.error;
        return res;
    }
    if (onAuthUrlReady) {
        onAuthUrlReady(started.authUrl, started.boundPort);
    }
    if (cfg.openBrowser) {
        TryOpenUrlInBrowser(started.authUrl);
    }
    return WaitLoopbackOAuth(started.handle);
}

}  // namespace arkdock
