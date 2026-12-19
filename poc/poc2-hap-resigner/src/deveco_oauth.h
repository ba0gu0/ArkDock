/**
 * [INPUT]: 依赖标准 C++17 (<cstdint>, <functional>, <string>, <vector>)
 * [OUTPUT]: 声明 DevEco Studio GRS 2.0 路由解析、回环 OAuth 登录、tempToken/jwtToken 换票刷新与会话持久化接口
 * [POS]: poc/poc2-hap-resigner DevEco OAuth 认证层，精确对齐 DevEco Studio 26.0.1.450 login/hwlib 协议
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC2_DEVECO_OAUTH_H
#define ARKDOCK_POC2_DEVECO_OAUTH_H

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace arkdock {

// ============================================================================
// GRS 路由与 OAuth 会话数据结构（来源：DevEco Studio 26.0.1.450 逆向实测）
// ============================================================================

struct GrsEndpoints {
    bool ok = false;
    std::string countryCode;
    std::string loginHost;    // GRS com.huawei.devecostudio.region -> spaceintroduce
    std::string agcSignHost;  // GRS com.huawei.devecostudio.region -> agcsign
    std::string agcUpsHost;   // GRS com.huawei.devecostudio.region -> agcups
    std::string sourceRouter; // 命中的 GRS 路由器或 "override"/"fallback"
    std::string error;
};

struct OAuthSession {
    std::string userId;
    std::string teamId;
    std::string userName;
    std::string nationalCode;
    std::string realName;
    std::string siteId;
    std::string countryCode = "CN";
    std::string jwtToken;
    std::string accessToken;
    std::string refreshToken;
    std::string loginHost;
    std::string agcSignHost;
    std::string agcUpsHost;
    int64_t updatedAtEpoch = 0;
};

struct OAuthConfig {
    std::vector<std::string> grsUrls;   // 为空时自动使用 DevEco grs.properties 四路路由
    std::string loginHostOverride;      // 显式覆写 spaceintroduce 域名（测试或离线代理用）
    std::string agcSignHostOverride;    // 显式覆写 agcsign 域名
    std::string agcUpsHostOverride;     // 显式覆写 agcups 域名
    std::string countryCode = "CN";
    std::string clientVersion = "26.0.1.450";
    uint16_t listenPort = 0;            // 0 表示自动分配本地空闲端口
    int timeoutSec = 300;
    bool openBrowser = true;            // macOS 自动拉起默认浏览器
    std::string caFile;
};

struct OAuthLoginResult {
    bool ok = false;
    OAuthSession session;
    std::string authUrl;
    uint16_t boundPort = 0;
    std::string error;
};

// ============================================================================
// 协议纯函数与 GRS/OAuth 核心入口
// ============================================================================

std::vector<std::string> DefaultDevEcoGrsUrls();

void MapSiteIdToRegion(
    const std::string& siteId,
    std::string& outCountryCode,
    std::string& outLanguage
);

std::string GenerateOAuthNonce();

std::string BuildAuthorizeUrl(
    const std::string& loginHost,
    uint16_t port,
    const std::string& nonce
);

GrsEndpoints ResolveGrsEndpoints(const OAuthConfig& cfg);

bool ExchangeTempToken(
    const std::string& loginHost,
    const std::string& tempToken,
    const std::string& countryCode,
    const std::string& clientVersion,
    const std::string& caFile,
    std::string& outJwtToken,
    std::string& outError
);

bool CheckOrRefreshJwtToken(
    const std::string& loginHost,
    const std::string& jwtToken,
    bool refresh,
    const std::string& caFile,
    OAuthSession& inOutSession,
    std::string& outError
);

struct LoopbackOAuthHandle;

struct LoopbackStartResult {
    bool ok = false;
    std::shared_ptr<LoopbackOAuthHandle> handle;
    std::string authUrl;
    uint16_t boundPort = 0;
    std::string error;
};

// 两段式可取消回环登录接口（供 HarmonyOS ArkDock NAPI 异步拉起系统浏览器 + 等待回调复用）
LoopbackStartResult StartLoopbackOAuth(const OAuthConfig& cfg);
OAuthLoginResult WaitLoopbackOAuth(const std::shared_ptr<LoopbackOAuthHandle>& handle);
void CancelLoopbackOAuth(const std::shared_ptr<LoopbackOAuthHandle>& handle);

// 桌面端（macOS / Windows / Linux）一键阻塞式浏览器 OAuth 登录
OAuthLoginResult RunLoopbackOAuthLogin(
    const OAuthConfig& cfg,
    const std::function<void(const std::string& authUrl, uint16_t port)>& onAuthUrlReady = nullptr
);

bool SaveOAuthSession(const std::string& filePath, const OAuthSession& session, std::string& outError);
bool LoadOAuthSession(const std::string& filePath, OAuthSession& outSession, std::string& outError);

}  // namespace arkdock

#endif  // ARKDOCK_POC2_DEVECO_OAUTH_H
