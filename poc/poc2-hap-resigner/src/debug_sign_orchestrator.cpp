/**
 * [INPUT]: 依赖 agc_autosign_client.h、cred_inspector.h、hap_bundle_rewriter.h、resigner_engine.h 与标准 C++17 文件系统
 * [OUTPUT]: 实现端到端 Debug HAP 自动签发编排器 AutoProvisionAndSignDebugHap
 * [POS]: poc/poc2-hap-resigner 顶层编排层，串联 OAuth Token、Debug 证书复用/申请、设备 UDID 注册、.p7b 下载校验与本地重签验签
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "agc_autosign_client.h"
#include "cred_inspector.h"
#include "hap_bundle_rewriter.h"
#include "resigner_engine.h"

#include <cctype>
#include <chrono>
#include <filesystem>
#include <string>
#include <vector>

namespace arkdock {
namespace {

std::string NormalizeHexLower(const std::string& raw) {
    std::string out;
    out.reserve(raw.size());
    for (unsigned char c : raw) {
        if (c == ':' || c == '-' || std::isspace(c)) continue;
        out.push_back(static_cast<char>(std::tolower(c)));
    }
    return out;
}

bool ContainsDeviceUdid(const std::vector<std::string>& deviceIds, const std::string& targetUdid) {
    std::string needle = NormalizeHexLower(targetUdid);
    for (const std::string& d : deviceIds) {
        if (NormalizeHexLower(d) == needle) {
            return true;
        }
    }
    return false;
}

}  // namespace

// ============================================================================
// 已有本地 .p12 与云端 AGC Debug 证书公钥指纹自动配对
// ============================================================================

PairKeystoreResult PairExistingKeystoreWithAgc(
    AgcAutoSignClient& client,
    const std::string& keystoreFile,
    const std::string& keystorePwd,
    const std::string& keyAlias,
    const std::string& keyPwd,
    const std::string& outCerPath
) {
    PairKeystoreResult res;
    if (keystoreFile.empty() || keystorePwd.empty() || keyAlias.empty() || outCerPath.empty()) {
        res.error = "keystoreFile, keystorePwd, keyAlias, and outCerPath are required";
        return res;
    }

    const std::string effKeyPwd = keyPwd.empty() ? keystorePwd : keyPwd;
    if (!ComputeKeystorePubKeySha256(keystoreFile, keystorePwd, keyAlias, effKeyPwd, res.pubKeySha256, res.error)) {
        return res;
    }

    std::vector<AgcCertInfo> remoteCerts;
    if (!client.ListCertificates(remoteCerts, res.error)) {
        return res;
    }

    std::error_code ec;
    auto outParent = std::filesystem::path(outCerPath).parent_path();
    if (!outParent.empty()) {
        std::filesystem::create_directories(outParent, ec);
    }

    std::string tmpCer = outCerPath + ".probe.tmp";
    for (const AgcCertInfo& rc : remoteCerts) {
        if (rc.certType != "1" || rc.certObjectId.empty()) continue;
        ++res.remoteDebugCertCount;

        std::string dlErr;
        if (!client.DownloadObjectToFile(rc.certObjectId, tmpCer, dlErr)) {
            continue;
        }
        CertInspectResult ci = InspectCertFile(tmpCer, keystoreFile, keystorePwd, keyAlias, effKeyPwd);
        if (ci.ok && ci.matchesKeystore) {
            std::filesystem::rename(tmpCer, outCerPath, ec);
            if (ec) {
                std::filesystem::copy_file(tmpCer, outCerPath, std::filesystem::copy_options::overwrite_existing, ec);
                std::filesystem::remove(tmpCer, ec);
            }
            res.ok = true;
            res.matched = true;
            res.certId = rc.id;
            res.certName = rc.certName;
            res.certPath = outCerPath;
            return res;
        }
        std::filesystem::remove(tmpCer, ec);
    }

    res.ok = true;
    res.matched = false;
    res.error = "no remote AGC debug cert matches this .p12 private key (AGC only stores public .cer, never private keys or passwords)";
    return res;
}

// ============================================================================
// 一键端到端编排：OAuth -> Debug 证书 -> 注册 UDID -> .p7b -> 重签并验签 Debug/Release HAP
// ============================================================================

AutoSignDebugResult AutoProvisionAndSignDebugHap(const AutoSignDebugRequest& req) {
    auto startTs = std::chrono::steady_clock::now();
    AutoSignDebugResult res;
    res.deviceUdid = req.deviceUdid;
    res.signedHapPath = req.outputHapPath;

    // 步骤 1: 前置边界校验
    if (!IsValidHarmonyUdid(req.deviceUdid)) {
        res.error = "deviceUdid must be a 64-character hex HarmonyOS UDID";
        return res;
    }
    if (req.inputHapPath.empty() || req.outputHapPath.empty() || req.workDir.empty()) {
        res.error = "inputHapPath, outputHapPath, and workDir are required";
        return res;
    }
    std::error_code inEc;
    if (!std::filesystem::exists(req.inputHapPath, inEc) || !std::filesystem::is_regular_file(req.inputHapPath, inEc)) {
        res.error = "inputHapPath does not exist: " + req.inputHapPath;
        return res;
    }

    OAuthSession session = req.session;
    if (session.userId.empty() || session.accessToken.empty()) {
        res.error = "OAuthSession missing userId or accessToken (run oauth-login first)";
        return res;
    }

    // 步骤 2: 若 session 缺少 agcSignHost/agcUpsHost，则通过 GRS 2.0 自动解析
    if (session.agcSignHost.empty() || session.agcUpsHost.empty()) {
        OAuthConfig grsCfg;
        grsCfg.grsUrls = req.grsUrls;
        grsCfg.countryCode = session.countryCode.empty() ? "CN" : session.countryCode;
        if (session.loginHost != "https://devecostudio.huawei.com") {
            grsCfg.loginHostOverride = session.loginHost;
        }
        grsCfg.agcSignHostOverride = session.agcSignHost;
        grsCfg.agcUpsHostOverride = session.agcUpsHost;
        grsCfg.caFile = req.caFile;
        GrsEndpoints grs = ResolveGrsEndpoints(grsCfg);
        if (!grs.ok || grs.agcSignHost.empty()) {
            res.error = "failed to resolve AGC GRS endpoints: " + grs.error;
            return res;
        }
        if (!grs.loginHost.empty()) session.loginHost = grs.loginHost;
        if (session.agcSignHost.empty()) session.agcSignHost = grs.agcSignHost;
        if (session.agcUpsHost.empty()) session.agcUpsHost = grs.agcUpsHost;
        if (!req.sessionSavePath.empty()) {
            std::string ignoreErr;
            SaveOAuthSession(req.sessionSavePath, session, ignoreErr);
        }
    }

    std::error_code ec;
    std::filesystem::create_directories(req.workDir, ec);

    AgcAutoSignClient client(session, req.caFile);
    client.SetAutoRefreshOn401(req.autoRefreshTokenOn401);

    // 步骤 3: 确定 teamId（个人账号默认 userId；若有 agcUpsHost 且未指定则查询团队列表）
    if (client.Session().teamId.empty() && !client.Session().agcUpsHost.empty()) {
        std::vector<AgcTeamInfo> teams;
        std::string teamErr;
        if (client.GetUserTeamList(teams, teamErr) && !teams.empty()) {
            client.Session().teamId = teams.front().id;
        }
    }
    if (client.Session().teamId.empty()) {
        client.Session().teamId = client.Session().userId;
    }
    res.userId = client.Session().userId;
    res.teamId = client.Session().teamId;

    // 步骤 4: 识别输入 HAP 构建类型（debug/release）与 bundleName，并按需改包名/剥离旧签名块
    HapBasicInfo hapInfo = ReadHapBasicInfo(req.inputHapPath);
    if (!hapInfo.ok) {
        res.error = "failed to inspect input HAP module.json: " + hapInfo.error;
        return res;
    }
    res.hapBuildType = hapInfo.isDebugBuild ? "debug" : "release";

    std::string hapToSign = req.inputHapPath;
    if (!req.newBundleName.empty()) {
        std::string rewrittenHap = req.workDir + "/rewritten_unsigned.hap";
        HapRewriteOptions rwOpts;
        rwOpts.inputHapPath = req.inputHapPath;
        rwOpts.outputHapPath = rewrittenHap;
        rwOpts.newBundleName = req.newBundleName;
        HapRewriteResult rwRes = RewriteHapBundleName(rwOpts);
        if (!rwRes.ok) {
            res.error = "rewrite bundleName failed: " + rwRes.error;
            return res;
        }
        hapToSign = rewrittenHap;
        res.bundleName = req.newBundleName;
        res.unpatchedBinaryHits = std::move(rwRes.unpatchedBinaryHits);
    } else {
        res.bundleName = hapInfo.bundleName;
        if (req.stripOldSignature) {
            std::string strippedHap = req.workDir + "/prepared_unsigned.hap";
            HapRewriteOptions rwOpts;
            rwOpts.inputHapPath = req.inputHapPath;
            rwOpts.outputHapPath = strippedHap;
            rwOpts.newBundleName = res.bundleName;
            HapRewriteResult rwRes = RewriteHapBundleName(rwOpts);
            if (!rwRes.ok) {
                res.error = "strip old signature failed: " + rwRes.error;
                return res;
            }
            hapToSign = strippedHap;
        }
    }

    // 步骤 5: 本地生成或复用 ECC NIST-P-256 .p12 密钥与 .csr
    const std::string p12Path = req.keystoreFile.empty() ? (req.workDir + "/arkdock_debug.p12") : req.keystoreFile;
    const std::string csrPath = req.workDir + "/arkdock_debug.csr";
    const std::string cerPath = req.workDir + "/arkdock_debug.cer";
    const std::string p7bPath = req.workDir + "/arkdock_debug.p7b";
    const std::string effKeyPwd = req.keyPwd.empty() ? req.keystorePwd : req.keyPwd;

    GenerateKeyCsrRequest kcReq;
    kcReq.keystoreFile = p12Path;
    kcReq.keystorePwd = req.keystorePwd;
    kcReq.keyAlias = req.keyAlias;
    kcReq.keyPwd = effKeyPwd;
    kcReq.subject = req.csrSubject;
    kcReq.csrOutPath = csrPath;
    kcReq.overwrite = false;

    GenerateKeyCsrResult kcRes = GenerateKeyAndCsr(kcReq);
    if (!kcRes.ok) {
        res.error = "GenerateKeyAndCsr failed: " + kcRes.error;
        return res;
    }

    // 步骤 6: 复用或向 AGC 申请 Debug 证书 (.cer)，并本地校验公私钥严格绑定
    std::vector<AgcCertInfo> remoteCerts;
    if (!client.ListCertificates(remoteCerts, res.error)) {
        return res;
    }

    std::string targetCertName = FormatAutoSignCertName(req.certNamePrefix);
    bool matchedLocalCert = false;
    if (req.reuseExistingLocalCert && std::filesystem::exists(cerPath, ec)) {
        CertInspectResult localCi = InspectCertFile(cerPath, p12Path, req.keystorePwd, req.keyAlias, effKeyPwd);
        if (localCi.ok && localCi.matchesKeystore && localCi.isValidChain) {
            // 严禁仅凭 certName 复用（电脑与手机共用同一华为账号时，同名 auto_debug_arkdock.cer 对应不同私钥）；
            // 必须按叶子证书 DER SHA-256 或公钥 SPKI SHA-256 严格匹配，若远端未返回 sha256 则交由下方公钥下载配对兜底。
            const std::string localDerSha = NormalizeHexLower(localCi.certDerSha256);
            const std::string localPubSha = NormalizeHexLower(localCi.pubKeySha256);
            for (const AgcCertInfo& rc : remoteCerts) {
                if (rc.certType != "1") continue;
                std::string remoteSha = NormalizeHexLower(rc.sha256);
                if (!remoteSha.empty() &&
                    (remoteSha == localDerSha || remoteSha == localPubSha)) {
                    res.certId = rc.id;
                    res.certName = rc.certName;
                    res.certPath = cerPath;
                    res.certReused = true;
                    matchedLocalCert = true;
                    break;
                }
            }
        }
    }

    // 若用户提供了已有 .p12 但本地尚无对应 .cer，先尝试按公钥指纹与云端已有 Debug 证书自动配对（零配额消耗）
    if (!matchedLocalCert && req.reuseExistingLocalCert && kcRes.reusedExisting) {
        PairKeystoreResult paired = PairExistingKeystoreWithAgc(
            client, p12Path, req.keystorePwd, req.keyAlias, effKeyPwd, cerPath
        );
        if (paired.ok && paired.matched) {
            res.certId = paired.certId;
            res.certName = paired.certName;
            res.certPath = paired.certPath;
            res.certReused = true;
            matchedLocalCert = true;
        }
    }

    if (!matchedLocalCert) {
        int remoteDebugCount = 0;
        const AgcCertInfo* oldestDebug = nullptr;
        bool nameExists = false;
        for (const AgcCertInfo& rc : remoteCerts) {
            if (rc.certType == "1") {
                ++remoteDebugCount;
                if (oldestDebug == nullptr) {
                    oldestDebug = &rc;
                } else {
                    const std::string& curKey = rc.expireTime.empty() ? rc.createTime : rc.expireTime;
                    const std::string& bestKey = oldestDebug->expireTime.empty() ? oldestDebug->createTime : oldestDebug->expireTime;
                    if (!curKey.empty() && (bestKey.empty() || curKey < bestKey)) {
                        oldestDebug = &rc;
                    }
                }
            }
            if (rc.certName == targetCertName) {
                nameExists = true;
            }
        }
        // 对齐 DevEco Studio 自动签名模式：同华为账号换调试证书不影响应用数据，满 3/3 槽位时自动删除最旧证书并新建
        if (remoteDebugCount >= 3) {
            if (oldestDebug == nullptr || oldestDebug->id.empty()) {
                res.error = "AGC debug certificate quota (3/3) reached and no removable debug cert id found";
                return res;
            }
            std::string delErr;
            if (!client.DeleteCertificate(oldestDebug->id, delErr)) {
                res.error = "AGC debug cert quota (3/3) reached and failed to rotate oldest cert (" + oldestDebug->id + "): " + delErr;
                return res;
            }
        }
        if (nameExists) {
            targetCertName = FormatAutoSignCertName(req.certNamePrefix + "_" + GenerateOAuthNonce().substr(0, 6));
        }

        if (!client.AddDebugCertificate(kcRes.csrPem, targetCertName, false, res.error)) {
            return res;
        }

        remoteCerts.clear();
        if (!client.ListCertificates(remoteCerts, res.error)) {
            return res;
        }

        const AgcCertInfo* created = nullptr;
        for (const AgcCertInfo& rc : remoteCerts) {
            if (rc.certName == targetCertName) {
                created = &rc;
                break;
            }
        }
        if (created == nullptr || created->id.empty() || created->certObjectId.empty()) {
            res.error = "created debug cert not found in cert/list: " + targetCertName;
            return res;
        }

        if (!client.DownloadObjectToFile(created->certObjectId, cerPath, res.error)) {
            res.error = "download debug .cer failed: " + res.error;
            return res;
        }

        CertInspectResult ci = InspectCertFile(cerPath, p12Path, req.keystorePwd, req.keyAlias, effKeyPwd);
        if (!ci.ok || !ci.matchesKeystore) {
            res.error = "downloaded .cer does not match local .p12 private key (" + ci.error + ")";
            return res;
        }

        res.certId = created->id;
        res.certName = created->certName;
        res.certPath = cerPath;
        res.certReused = false;
    }

    // 步骤 7: 查询并确保目标设备 UUID/UDID 已注册到 AGC 调试设备池
    std::vector<AgcDeviceInfo> devices;
    if (!client.ListDevices(devices, res.error)) {
        return res;
    }

    std::string targetUdidNorm = NormalizeHexLower(req.deviceUdid);
    for (const AgcDeviceInfo& dev : devices) {
        if (NormalizeHexLower(dev.udid) == targetUdidNorm) {
            res.deviceId = dev.id;
            break;
        }
    }

    if (res.deviceId.empty()) {
        if (!client.AddDevice(req.deviceUdid, req.deviceType, req.deviceName, res.error)) {
            return res;
        }
        res.deviceNewlyRegistered = true;

        devices.clear();
        if (!client.ListDevices(devices, res.error)) {
            return res;
        }
        for (const AgcDeviceInfo& dev : devices) {
            if (NormalizeHexLower(dev.udid) == targetUdidNorm) {
                res.deviceId = dev.id;
                break;
            }
        }
        if (res.deviceId.empty()) {
            res.error = "device registered but not returned by device/list";
            return res;
        }
    }

    // 步骤 8: 绑定 certId + deviceId + bundleName 申请临时 Debug Profile (.p7b)
    AgcProvisionCreateResult prov = client.CreateTestDebugProvision(
        {res.certId},
        res.bundleName,
        {res.deviceId},
        GenerateUniqueProvisionName(res.bundleName),
        req.aclPermissions
    );
    if (!prov.ok) {
        res.error = prov.error;
        return res;
    }
    res.provisionId = prov.provisionId;

    if (!client.DownloadObjectToFile(prov.provisionFileUrl, p7bPath, res.error)) {
        res.error = "download debug .p7b failed: " + res.error;
        if (req.deleteRemoteProfileAfterDownload && !prov.provisionId.empty()) {
            std::string ignoreErr;
            client.DeleteProvision(prov.provisionId, ignoreErr);
        }
        return res;
    }
    res.profilePath = p7bPath;

    // 对齐 DevEco：下载 .p7b 后立即清理云端临时 Profile，避免占用 AGC 配额
    if (req.deleteRemoteProfileAfterDownload && !prov.provisionId.empty()) {
        std::string delErr;
        if (client.DeleteProvision(prov.provisionId, delErr)) {
            res.remoteProfileCleaned = true;
        }
    }

    // 校验 .p7b 确实绑定了当前证书、包名与设备 UDID
    ProfileInspectResult pi = InspectProfileFile(p7bPath, kcRes.pubKeySha256);
    if (!pi.ok) {
        res.error = "downloaded .p7b failed inspection: " + pi.error;
        return res;
    }
    if (!pi.matchesCert) {
        res.error = "downloaded .p7b development-certificate does not match local .p12 key";
        return res;
    }
    if (!pi.bundleName.empty() && pi.bundleName != res.bundleName) {
        res.error = "downloaded .p7b bundleName mismatch: got " + pi.bundleName + ", expected " + res.bundleName;
        return res;
    }
    if (!ContainsDeviceUdid(pi.deviceIds, req.deviceUdid)) {
        res.error = "downloaded .p7b device-ids does not contain target UDID";
        return res;
    }

    if (client.TokenWasRefreshed() && !req.sessionSavePath.empty()) {
        std::string saveErr;
        SaveOAuthSession(req.sessionSavePath, client.Session(), saveErr);
    }

    // 步骤 9: 使用零 JVM hapsigntool_cpp 签署 Debug HAP（含 fs-verity 代码签名）并验签闭环
    SignHapRequest signReq;
    signReq.inputHapPath = hapToSign;
    signReq.outputHapPath = req.outputHapPath;
    signReq.keystoreFile = p12Path;
    signReq.keystorePwd = req.keystorePwd;
    signReq.keyAlias = req.keyAlias;
    signReq.keyPwd = effKeyPwd;
    signReq.appCertFile = cerPath;
    signReq.profileFile = p7bPath;
    signReq.signAlg = "SHA256withECDSA";
    signReq.signCode = true;
    signReq.compatibleVersion = req.compatibleVersion;

    SignHapResult signRes = SignHapLocal(signReq);
    if (!signRes.ok) {
        res.error = "SignHapLocal failed: " + signRes.error;
        return res;
    }
    res.outputBytes = signRes.outputBytes;

    SignHapResult verifyRes = VerifyHapLocal(req.outputHapPath);
    if (!verifyRes.ok) {
        res.error = "VerifyHapLocal failed: " + verifyRes.error;
        return res;
    }
    res.verified = true;

    res.elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - startTs
    ).count();
    res.ok = true;
    return res;
}

}  // namespace arkdock
