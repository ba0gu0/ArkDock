/**
 * [INPUT]: 依赖 deveco_oauth.h 与标准 C++17 (<cstdint>, <string>, <vector>)
 * [OUTPUT]: 声明 DevEco AGC 自动签名云端客户端 (AgcAutoSignClient) 与端到端调试包自签编排器 (AutoProvisionAndSignDebugHap)
 * [POS]: poc/poc2-hap-resigner 云端凭据编排层，将 OAuth Token、Debug 证书、设备 UDID、临时 .p7b 与本地 HAP 签名闭环打通
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC2_AGC_AUTOSIGN_CLIENT_H
#define ARKDOCK_POC2_AGC_AUTOSIGN_CLIENT_H

#include "deveco_oauth.h"

#include <cstdint>
#include <string>
#include <vector>

namespace arkdock {

// ============================================================================
// AGC CPS / UPS / AMIS 响应数据模型（对齐 hos-project-mgmt-26.0.1.450.jar）
// ============================================================================

struct AgcTeamInfo {
    std::string id;
    std::string name;
};

struct AgcCertInfo {
    std::string id;
    std::string certName;
    std::string certType;      // "1" = debug, "2" = release
    std::string certObjectId;
    std::string sha256;
    std::string createTime;
    std::string expireTime;
};

struct AgcDeviceInfo {
    std::string id;
    std::string deviceName;
    std::string udid;
    std::string deviceType;    // "4"=phone, "1"=liteWearable, "2"=wearable, "8"=tv, "9"=router
    std::string createTime;
};

struct AgcProvisionCreateResult {
    bool ok = false;
    std::string provisionId;
    std::string provisionFileUrl;
    std::string error;
};

// ============================================================================
// 端到端 Debug HAP 自动签发请求与结果
// ============================================================================

struct AutoSignDebugRequest {
    OAuthSession session;
    std::string sessionSavePath;       // 非空时若触发 Token 刷新则回写持久化文件
    std::string workDir;               // 存放 .p12 / .csr / .cer / .p7b / 改包中间文件
    std::string deviceUdid;            // 64 位十六进制 HarmonyOS 设备 UDID
    std::string deviceType = "phone";  // phone | liteWearable | wearable | tv | router
    std::string deviceName;            // 为空则按 DevEco 规则自动生成 auto_sign_device_No.<rand><ts>
    std::string inputHapPath;
    std::string outputHapPath;
    std::string newBundleName;         // 非空则通过 T2.2 重写包名并剥离旧签名；为空则读取输入 HAP 原包名
    std::string keystoreFile;          // 为空则默认 <workDir>/arkdock_debug.p12
    std::string keystorePwd = "ArkDockDebug123!";
    std::string keyAlias = "debugkey";
    std::string keyPwd;                // 为空则复用 keystorePwd
    std::string csrSubject = "C=CN,O=ArkDock,OU=Debug,CN=DebugKey";
    std::string certNamePrefix = "arkdock";
    std::vector<std::string> aclPermissions;
    bool reuseExistingLocalCert = true;
    bool stripOldSignature = true;                 // 自动剥离输入 HAP 旧签名块与 .pages.info，兼容已签名输入包
    bool deleteRemoteProfileAfterDownload = true;  // 对齐 DevEco：下载 .p7b 后立即释放远端 Profile 配额
    bool autoRefreshTokenOn401 = true;
    std::string compatibleVersion = "12";
    std::string caFile;
    std::vector<std::string> grsUrls;
};

struct AutoSignDebugResult {
    bool ok = false;
    std::string userId;
    std::string teamId;
    std::string certId;
    std::string certName;
    std::string certPath;
    bool certReused = false;
    std::string deviceId;
    std::string deviceUdid;
    bool deviceNewlyRegistered = false;
    std::string provisionId;
    std::string profilePath;
    bool remoteProfileCleaned = false;
    std::string bundleName;
    std::string hapBuildType;          // "debug" | "release"（来自输入 HAP module.json app.debug）
    std::string signingProfileType = "debug";
    std::string signedHapPath;
    bool verified = false;
    int64_t elapsedMs = 0;
    uint64_t outputBytes = 0;
    std::vector<std::string> unpatchedBinaryHits;
    std::string error;
};

struct PairKeystoreResult {
    bool ok = false;
    bool matched = false;
    std::string pubKeySha256;
    std::string certId;
    std::string certName;
    std::string certPath;
    int remoteDebugCertCount = 0;
    std::string error;
};

// ============================================================================
// 协议纯函数（可离线单元测试）
// ============================================================================

bool IsValidHarmonyUdid(const std::string& udid);
std::string MapDeviceTypeCode(const std::string& deviceType);
std::string FormatAutoSignCertName(const std::string& baseName);
std::string GenerateAutoDeviceName();
std::string GenerateUniqueProvisionName(const std::string& bundleName);

// ============================================================================
// AGC 自动签名云端客户端
// ============================================================================

class AgcAutoSignClient {
public:
    AgcAutoSignClient(OAuthSession session, std::string caFile = "");

    OAuthSession& Session() { return session_; }
    const OAuthSession& Session() const { return session_; }

    bool GetUserTeamList(std::vector<AgcTeamInfo>& outTeams, std::string& outError);
    bool ListCertificates(std::vector<AgcCertInfo>& outCerts, std::string& outError);

    bool AddDebugCertificate(
        const std::string& csrPem,
        const std::string& certName,
        bool enableCapability,
        std::string& outError
    );

    bool DeleteCertificate(const std::string& certId, std::string& outError);

    bool ListDevices(std::vector<AgcDeviceInfo>& outDevices, std::string& outError);

    bool AddDevice(
        const std::string& udid,
        const std::string& deviceType,
        const std::string& deviceName,
        std::string& outError
    );

    AgcProvisionCreateResult CreateTestDebugProvision(
        const std::vector<std::string>& certIds,
        const std::string& bundleName,
        const std::vector<std::string>& deviceIds,
        const std::string& provisionName,
        const std::vector<std::string>& aclPermissions = {}
    );

    bool DeleteProvision(const std::string& provisionId, std::string& outError);

    bool ReapplyDownloadUrl(
        const std::string& sourceUrl,
        std::string& outNewUrl,
        std::string& outError
    );

    bool DownloadObjectToFile(
        const std::string& sourceUrl,
        const std::string& outFilePath,
        std::string& outError
    );

    void SetAutoRefreshOn401(bool enabled) { autoRefreshOn401_ = enabled; }
    bool TokenWasRefreshed() const { return tokenRefreshed_; }

private:
    std::vector<std::pair<std::string, std::string>> BuildAuthHeaders(bool includeTeamId) const;
    bool ExecuteWithAutoRefresh(
        const std::string& method,
        const std::string& url,
        bool includeTeamId,
        const std::string& contentType,
        const std::string& body,
        int& outStatus,
        std::string& outBody,
        std::string& outError
    );

    OAuthSession session_;
    std::string caFile_;
    bool autoRefreshOn401_ = true;
    bool tokenRefreshed_ = false;
};

// ============================================================================
// 将本地已有 .p12（含口令）与 AGC 云端已有调试证书逐一比对公钥指纹，匹配则下载 .cer 复用
PairKeystoreResult PairExistingKeystoreWithAgc(
    AgcAutoSignClient& client,
    const std::string& keystoreFile,
    const std::string& keystorePwd,
    const std::string& keyAlias,
    const std::string& keyPwd,
    const std::string& outCerPath
);

// 一键端到端编排：OAuth 会话 + 设备 UDID -> Debug 证书 + .p7b -> 重签并验签 Debug/Release HAP
AutoSignDebugResult AutoProvisionAndSignDebugHap(const AutoSignDebugRequest& req);

}  // namespace arkdock

#endif  // ARKDOCK_POC2_AGC_AUTOSIGN_CLIENT_H
