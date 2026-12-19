/**
 * [INPUT]: 依赖 resigner_engine.h、hap_bundle_rewriter.h、http_client.h、deveco_oauth.h 与 agc_autosign_client.h
 * [OUTPUT]: 提供上游 11 命令 + rewrite-bundle + bench-selfsign + DevEco OAuth / GRS / AGC 自动签名全流程 CLI 入口
 * [POS]: poc/poc2-hap-resigner 可执行入口，用于宿主机字节级对拍、OAuth 认证、Debug 凭据申请与设备 UDID 调试包自签
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "agc_autosign_client.h"
#include "deveco_oauth.h"
#include "hap_bundle_rewriter.h"
#include "http_client.h"
#include "resigner_engine.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <string>
#include <vector>

namespace {

using arkdock::JsonEscapeString;

struct CliFlags {
    std::string sessionPath = ".arkdock-local/deveco_session.json";
    std::string countryCode = "CN";
    std::string clientVersion = "26.0.1.450";
    std::string loginHost;
    std::string agcSignHost;
    std::string agcUpsHost;
    std::string grsUrl;
    std::string caFile;
    uint16_t port = 0;
    int timeoutSec = 300;
    bool openBrowser = true;
    std::string workDir = ".arkdock-local/autosign";
    std::string udid;
    std::string deviceType = "phone";
    std::string deviceName;
    std::string inHap;
    std::string outHap;
    std::string newBundleName;
    std::string bundleName;
    std::string keystoreFile;
    std::string keystorePwd = "ArkDockDebug123!";
    std::string keyAlias = "debugKey";
    std::string keyPwd;
    std::string csrSubject = "C=CN,O=ArkDock,OU=Debug,CN=DebugKey";
    std::string certName = "arkdock";
    std::string certId;
    std::string deviceId;
    std::string outP7b;
    std::string outCer;
    std::string compatibleVersion = "12";
    std::vector<std::string> aclPermissions;
    bool reuseLocalCert = true;
    bool keepRemoteProfile = false;
    bool loginInteractive = false;
};

void PrintArkDockHelp() {
    std::printf(
        "ArkDock PoC-2 CLI (arkdock-hapsigner)\n"
        "Extended ArkDock Commands:\n"
        "  grs-resolve          [--country CN] [--grs-url <url>] [--ca-file <pem>]\n"
        "  oauth-login          [--session <path>] [--country CN] [--port 0] [--timeout 300]\n"
        "                       [--no-browser] [--login-host <url>] [--agcsign-host <url>]\n"
        "                       [--agcups-host <url>] [--grs-url <url>] [--ca-file <pem>]\n"
        "  oauth-refresh        --session <path> [--ca-file <pem>]\n"
        "  agc-list-teams       --session <path> [--agcups-host <url>] [--ca-file <pem>]\n"
        "  agc-list-certs       --session <path> [--agcsign-host <url>] [--ca-file <pem>]\n"
        "  agc-pair-p12         --session <path> --keystore-file <p12> --keystore-pwd <pwd>\n"
        "                       [--key-alias debugKey] [--key-pwd <pwd>] --out-cer <file>\n"
        "  agc-delete-cert      --session <path> --cert-id <id> [--agcsign-host <url>]\n"
        "  agc-list-devices     --session <path> [--agcsign-host <url>] [--ca-file <pem>]\n"
        "  agc-register-device  --session <path> --udid <64hex> [--device-type phone]\n"
        "                       [--device-name <name>] [--agcsign-host <url>]\n"
        "  agc-create-profile   --session <path> --cert-id <id> --device-id <id>\n"
        "                       --bundle-name <pkg> --out-p7b <file> [--acl <perm>]\n"
        "                       [--keep-remote-profile] [--agcsign-host <url>]\n"
        "  auto-sign-debug      --session <path> --udid <64hex> --in-hap <in.hap> --out-hap <out.hap>\n"
        "                       [--work-dir <dir>] [--new-bundle-name <pkg>] [--device-type phone]\n"
        "                       [--device-name <name>] [--keystore-file <p12>] [--keystore-pwd <pwd>]\n"
        "                       [--key-alias debugKey] [--cert-name arkdock] [--acl <perm>]\n"
        "                       [--no-reuse-cert] [--keep-remote-profile] [--login-interactive]\n"
        "                       [--no-browser] [--login-host <url>] [--agcsign-host <url>]\n"
        "                       [--agcups-host <url>] [--grs-url <url>] [--ca-file <pem>]\n"
        "  rewrite-bundle       <in.hap> <out.hap> <newBundleName> [versionCode] [versionName]\n"
        "                       [--allow-abc-mismatch]\n"
        "  bench-selfsign       <workDir> <in.hap> <newBundleName>\n"
        "All other commands are forwarded directly to upstream hapsigntool_cpp.\n"
    );
}

bool ParseFlags(int argc, char* argv[], int startIdx, CliFlags& f, std::string& outErr) {
    auto needVal = [&](int& i, const char* name) -> const char* {
        if (i + 1 >= argc) {
            outErr = std::string("missing value for ") + name;
            return nullptr;
        }
        return argv[++i];
    };

    for (int i = startIdx; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--session") {
            const char* v = needVal(i, "--session"); if (!v) return false; f.sessionPath = v;
        } else if (a == "--country") {
            const char* v = needVal(i, "--country"); if (!v) return false; f.countryCode = v;
        } else if (a == "--client-version") {
            const char* v = needVal(i, "--client-version"); if (!v) return false; f.clientVersion = v;
        } else if (a == "--login-host") {
            const char* v = needVal(i, "--login-host"); if (!v) return false; f.loginHost = v;
        } else if (a == "--agcsign-host") {
            const char* v = needVal(i, "--agcsign-host"); if (!v) return false; f.agcSignHost = v;
        } else if (a == "--agcups-host") {
            const char* v = needVal(i, "--agcups-host"); if (!v) return false; f.agcUpsHost = v;
        } else if (a == "--grs-url") {
            const char* v = needVal(i, "--grs-url"); if (!v) return false; f.grsUrl = v;
        } else if (a == "--ca-file") {
            const char* v = needVal(i, "--ca-file"); if (!v) return false; f.caFile = v;
        } else if (a == "--port") {
            const char* v = needVal(i, "--port"); if (!v) return false; f.port = static_cast<uint16_t>(std::atoi(v));
        } else if (a == "--timeout") {
            const char* v = needVal(i, "--timeout"); if (!v) return false; f.timeoutSec = std::atoi(v);
        } else if (a == "--no-browser") {
            f.openBrowser = false;
        } else if (a == "--work-dir") {
            const char* v = needVal(i, "--work-dir"); if (!v) return false; f.workDir = v;
        } else if (a == "--udid") {
            const char* v = needVal(i, "--udid"); if (!v) return false; f.udid = v;
        } else if (a == "--device-type") {
            const char* v = needVal(i, "--device-type"); if (!v) return false; f.deviceType = v;
        } else if (a == "--device-name") {
            const char* v = needVal(i, "--device-name"); if (!v) return false; f.deviceName = v;
        } else if (a == "--in-hap") {
            const char* v = needVal(i, "--in-hap"); if (!v) return false; f.inHap = v;
        } else if (a == "--out-hap") {
            const char* v = needVal(i, "--out-hap"); if (!v) return false; f.outHap = v;
        } else if (a == "--new-bundle-name") {
            const char* v = needVal(i, "--new-bundle-name"); if (!v) return false; f.newBundleName = v;
        } else if (a == "--bundle-name") {
            const char* v = needVal(i, "--bundle-name"); if (!v) return false; f.bundleName = v;
        } else if (a == "--keystore-file") {
            const char* v = needVal(i, "--keystore-file"); if (!v) return false; f.keystoreFile = v;
        } else if (a == "--keystore-pwd") {
            const char* v = needVal(i, "--keystore-pwd"); if (!v) return false; f.keystorePwd = v;
        } else if (a == "--key-alias") {
            const char* v = needVal(i, "--key-alias"); if (!v) return false; f.keyAlias = v;
        } else if (a == "--key-pwd") {
            const char* v = needVal(i, "--key-pwd"); if (!v) return false; f.keyPwd = v;
        } else if (a == "--csr-subject") {
            const char* v = needVal(i, "--csr-subject"); if (!v) return false; f.csrSubject = v;
        } else if (a == "--cert-name") {
            const char* v = needVal(i, "--cert-name"); if (!v) return false; f.certName = v;
        } else if (a == "--cert-id") {
            const char* v = needVal(i, "--cert-id"); if (!v) return false; f.certId = v;
        } else if (a == "--device-id") {
            const char* v = needVal(i, "--device-id"); if (!v) return false; f.deviceId = v;
        } else if (a == "--out-p7b") {
            const char* v = needVal(i, "--out-p7b"); if (!v) return false; f.outP7b = v;
        } else if (a == "--out-cer") {
            const char* v = needVal(i, "--out-cer"); if (!v) return false; f.outCer = v;
        } else if (a == "--compatible-version") {
            const char* v = needVal(i, "--compatible-version"); if (!v) return false; f.compatibleVersion = v;
        } else if (a == "--acl") {
            const char* v = needVal(i, "--acl"); if (!v) return false; f.aclPermissions.emplace_back(v);
        } else if (a == "--no-reuse-cert") {
            f.reuseLocalCert = false;
        } else if (a == "--keep-remote-profile") {
            f.keepRemoteProfile = true;
        } else if (a == "--login-interactive") {
            f.loginInteractive = true;
        } else {
            outErr = "unknown option: " + a;
            return false;
        }
    }
    return true;
}

void ApplyHostOverrides(const CliFlags& f, arkdock::OAuthSession& s) {
    if (!f.loginHost.empty()) s.loginHost = arkdock::StripTrailingSlash(f.loginHost);
    if (!f.agcSignHost.empty()) s.agcSignHost = arkdock::StripTrailingSlash(f.agcSignHost);
    if (!f.agcUpsHost.empty()) s.agcUpsHost = arkdock::StripTrailingSlash(f.agcUpsHost);
}

arkdock::OAuthConfig BuildOAuthConfig(const CliFlags& f) {
    arkdock::OAuthConfig cfg;
    if (!f.grsUrl.empty()) cfg.grsUrls.push_back(f.grsUrl);
    cfg.loginHostOverride = f.loginHost;
    cfg.agcSignHostOverride = f.agcSignHost;
    cfg.agcUpsHostOverride = f.agcUpsHost;
    cfg.countryCode = f.countryCode;
    cfg.clientVersion = f.clientVersion;
    cfg.listenPort = f.port;
    cfg.timeoutSec = f.timeoutSec;
    cfg.openBrowser = f.openBrowser;
    cfg.caFile = f.caFile;
    return cfg;
}

int CmdGrsResolve(const CliFlags& f) {
    auto g = arkdock::ResolveGrsEndpoints(BuildOAuthConfig(f));
    std::printf(
        "{\"ok\":%s,\"countryCode\":\"%s\",\"loginHost\":\"%s\",\"agcSignHost\":\"%s\",\"agcUpsHost\":\"%s\",\"sourceRouter\":\"%s\",\"error\":\"%s\"}\n",
        g.ok ? "true" : "false",
        JsonEscapeString(g.countryCode).c_str(),
        JsonEscapeString(g.loginHost).c_str(),
        JsonEscapeString(g.agcSignHost).c_str(),
        JsonEscapeString(g.agcUpsHost).c_str(),
        JsonEscapeString(g.sourceRouter).c_str(),
        JsonEscapeString(g.error).c_str()
    );
    return g.ok ? 0 : 1;
}

int CmdOAuthLogin(const CliFlags& f) {
    auto cfg = BuildOAuthConfig(f);
    auto r = arkdock::RunLoopbackOAuthLogin(cfg, [](const std::string& authUrl, uint16_t port) {
        std::fprintf(stderr, "[ArkDock OAuth] Listening on http://127.0.0.1:%u/callback\n", static_cast<unsigned>(port));
        std::fprintf(stderr, "[ArkDock OAuth] Open this URL to authorize:\n%s\n", authUrl.c_str());
        std::fflush(stderr);
    });

    if (r.ok && !f.sessionPath.empty()) {
        std::string saveErr;
        if (!arkdock::SaveOAuthSession(f.sessionPath, r.session, saveErr)) {
            r.ok = false;
            r.error = "login succeeded but saving session failed: " + saveErr;
        }
    }

    std::printf(
        "{\"ok\":%s,\"userId\":\"%s\",\"teamId\":\"%s\",\"userName\":\"%s\",\"countryCode\":\"%s\",\"realName\":\"%s\",\"loginHost\":\"%s\",\"agcSignHost\":\"%s\",\"agcUpsHost\":\"%s\",\"sessionPath\":\"%s\",\"error\":\"%s\"}\n",
        r.ok ? "true" : "false",
        JsonEscapeString(r.session.userId).c_str(),
        JsonEscapeString(r.session.teamId).c_str(),
        JsonEscapeString(r.session.userName).c_str(),
        JsonEscapeString(r.session.countryCode).c_str(),
        JsonEscapeString(r.session.realName).c_str(),
        JsonEscapeString(r.session.loginHost).c_str(),
        JsonEscapeString(r.session.agcSignHost).c_str(),
        JsonEscapeString(r.session.agcUpsHost).c_str(),
        JsonEscapeString(f.sessionPath).c_str(),
        JsonEscapeString(r.error).c_str()
    );
    return r.ok ? 0 : 1;
}

int CmdOAuthRefresh(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    if (!arkdock::LoadOAuthSession(f.sessionPath, s, err)) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }
    ApplyHostOverrides(f, s);
    bool ok = arkdock::CheckOrRefreshJwtToken(s.loginHost, s.jwtToken, true, f.caFile, s, err);
    if (ok) {
        ok = arkdock::SaveOAuthSession(f.sessionPath, s, err);
    }
    std::printf(
        "{\"ok\":%s,\"userId\":\"%s\",\"userName\":\"%s\",\"updatedAtEpoch\":%lld,\"error\":\"%s\"}\n",
        ok ? "true" : "false",
        JsonEscapeString(s.userId).c_str(),
        JsonEscapeString(s.userName).c_str(),
        static_cast<long long>(s.updatedAtEpoch),
        JsonEscapeString(err).c_str()
    );
    return ok ? 0 : 1;
}

int CmdAgcListTeams(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    if (!arkdock::LoadOAuthSession(f.sessionPath, s, err)) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }
    ApplyHostOverrides(f, s);
    arkdock::AgcAutoSignClient client(s, f.caFile);
    std::vector<arkdock::AgcTeamInfo> teams;
    bool ok = client.GetUserTeamList(teams, err);
    std::printf("{\"ok\":%s,\"teams\":[", ok ? "true" : "false");
    for (size_t i = 0; i < teams.size(); ++i) {
        if (i > 0) std::printf(",");
        std::printf("{\"id\":\"%s\",\"name\":\"%s\"}",
                    JsonEscapeString(teams[i].id).c_str(),
                    JsonEscapeString(teams[i].name).c_str());
    }
    std::printf("],\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
    return ok ? 0 : 1;
}

int CmdAgcListCerts(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    if (!arkdock::LoadOAuthSession(f.sessionPath, s, err)) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }
    ApplyHostOverrides(f, s);
    arkdock::AgcAutoSignClient client(s, f.caFile);
    std::vector<arkdock::AgcCertInfo> certs;
    bool ok = client.ListCertificates(certs, err);
    std::printf("{\"ok\":%s,\"certList\":[", ok ? "true" : "false");
    for (size_t i = 0; i < certs.size(); ++i) {
        if (i > 0) std::printf(",");
        std::printf(
            "{\"id\":\"%s\",\"certName\":\"%s\",\"certType\":\"%s\",\"certObjectId\":\"%s\",\"sha256\":\"%s\",\"expireTime\":\"%s\"}",
            JsonEscapeString(certs[i].id).c_str(),
            JsonEscapeString(certs[i].certName).c_str(),
            JsonEscapeString(certs[i].certType).c_str(),
            JsonEscapeString(certs[i].certObjectId).c_str(),
            JsonEscapeString(certs[i].sha256).c_str(),
            JsonEscapeString(certs[i].expireTime).c_str()
        );
    }
    std::printf("],\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
    return ok ? 0 : 1;
}

int CmdAgcPairP12(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    if (!arkdock::LoadOAuthSession(f.sessionPath, s, err)) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }
    ApplyHostOverrides(f, s);
    arkdock::AgcAutoSignClient client(s, f.caFile);
    std::string outCer = f.outCer.empty() ? (f.workDir + "/paired_debug.cer") : f.outCer;
    auto r = arkdock::PairExistingKeystoreWithAgc(
        client, f.keystoreFile, f.keystorePwd, f.keyAlias, f.keyPwd, outCer
    );
    std::printf(
        "{\"ok\":%s,\"matched\":%s,\"pubKeySha256\":\"%s\",\"certId\":\"%s\",\"certName\":\"%s\",\"certPath\":\"%s\",\"remoteDebugCertCount\":%d,\"error\":\"%s\"}\n",
        r.ok ? "true" : "false",
        r.matched ? "true" : "false",
        JsonEscapeString(r.pubKeySha256).c_str(),
        JsonEscapeString(r.certId).c_str(),
        JsonEscapeString(r.certName).c_str(),
        JsonEscapeString(r.certPath).c_str(),
        r.remoteDebugCertCount,
        JsonEscapeString(r.error).c_str()
    );
    return (r.ok && r.matched) ? 0 : 1;
}

int CmdAgcDeleteCert(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    if (!arkdock::LoadOAuthSession(f.sessionPath, s, err)) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }
    ApplyHostOverrides(f, s);
    arkdock::AgcAutoSignClient client(s, f.caFile);
    bool ok = client.DeleteCertificate(f.certId, err);
    std::printf("{\"ok\":%s,\"certId\":\"%s\",\"error\":\"%s\"}\n",
                ok ? "true" : "false",
                JsonEscapeString(f.certId).c_str(),
                JsonEscapeString(err).c_str());
    return ok ? 0 : 1;
}

int CmdAgcListDevices(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    if (!arkdock::LoadOAuthSession(f.sessionPath, s, err)) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }
    ApplyHostOverrides(f, s);
    arkdock::AgcAutoSignClient client(s, f.caFile);
    std::vector<arkdock::AgcDeviceInfo> devices;
    bool ok = client.ListDevices(devices, err);
    std::printf("{\"ok\":%s,\"devices\":[", ok ? "true" : "false");
    for (size_t i = 0; i < devices.size(); ++i) {
        if (i > 0) std::printf(",");
        std::printf(
            "{\"id\":\"%s\",\"deviceName\":\"%s\",\"udid\":\"%s\",\"deviceType\":\"%s\"}",
            JsonEscapeString(devices[i].id).c_str(),
            JsonEscapeString(devices[i].deviceName).c_str(),
            JsonEscapeString(devices[i].udid).c_str(),
            JsonEscapeString(devices[i].deviceType).c_str()
        );
    }
    std::printf("],\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
    return ok ? 0 : 1;
}

int CmdAgcRegisterDevice(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    if (!arkdock::LoadOAuthSession(f.sessionPath, s, err)) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }
    ApplyHostOverrides(f, s);
    arkdock::AgcAutoSignClient client(s, f.caFile);
    bool ok = client.AddDevice(f.udid, f.deviceType, f.deviceName, err);
    std::printf("{\"ok\":%s,\"udid\":\"%s\",\"deviceType\":\"%s\",\"error\":\"%s\"}\n",
                ok ? "true" : "false",
                JsonEscapeString(f.udid).c_str(),
                JsonEscapeString(arkdock::MapDeviceTypeCode(f.deviceType)).c_str(),
                JsonEscapeString(err).c_str());
    return ok ? 0 : 1;
}

int CmdAgcCreateProfile(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    if (!arkdock::LoadOAuthSession(f.sessionPath, s, err)) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }
    ApplyHostOverrides(f, s);
    arkdock::AgcAutoSignClient client(s, f.caFile);
    auto prov = client.CreateTestDebugProvision({f.certId}, f.bundleName, {f.deviceId}, "", f.aclPermissions);
    bool ok = prov.ok;
    bool cleaned = false;
    if (ok && !f.outP7b.empty()) {
        ok = client.DownloadObjectToFile(prov.provisionFileUrl, f.outP7b, err);
        if (!f.keepRemoteProfile && !prov.provisionId.empty()) {
            std::string delErr;
            cleaned = client.DeleteProvision(prov.provisionId, delErr);
        }
    } else if (!ok) {
        err = prov.error;
    }
    std::printf(
        "{\"ok\":%s,\"provisionId\":\"%s\",\"provisionFileUrl\":\"%s\",\"outP7b\":\"%s\",\"remoteProfileCleaned\":%s,\"error\":\"%s\"}\n",
        ok ? "true" : "false",
        JsonEscapeString(prov.provisionId).c_str(),
        JsonEscapeString(prov.provisionFileUrl).c_str(),
        JsonEscapeString(f.outP7b).c_str(),
        cleaned ? "true" : "false",
        JsonEscapeString(err).c_str()
    );
    return ok ? 0 : 1;
}

int CmdAutoSignDebug(const CliFlags& f) {
    arkdock::OAuthSession s;
    std::string err;
    bool loaded = arkdock::LoadOAuthSession(f.sessionPath, s, err);
    if (!loaded && f.loginInteractive) {
        auto loginRes = arkdock::RunLoopbackOAuthLogin(
            BuildOAuthConfig(f),
            [](const std::string& authUrl, uint16_t port) {
                std::fprintf(stderr, "[ArkDock OAuth] Listening on http://127.0.0.1:%u/callback\n", static_cast<unsigned>(port));
                std::fprintf(stderr, "[ArkDock OAuth] Open this URL to authorize:\n%s\n", authUrl.c_str());
                std::fflush(stderr);
            }
        );
        if (!loginRes.ok) {
            std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(loginRes.error).c_str());
            return 1;
        }
        s = loginRes.session;
        if (!f.sessionPath.empty()) {
            std::string saveErr;
            arkdock::SaveOAuthSession(f.sessionPath, s, saveErr);
        }
        loaded = true;
    }
    if (!loaded) {
        std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(err).c_str());
        return 1;
    }

    ApplyHostOverrides(f, s);

    arkdock::AutoSignDebugRequest req;
    req.session = s;
    req.sessionSavePath = f.sessionPath;
    req.workDir = f.workDir;
    req.deviceUdid = f.udid;
    req.deviceType = f.deviceType;
    req.deviceName = f.deviceName;
    req.inputHapPath = f.inHap;
    req.outputHapPath = f.outHap;
    req.newBundleName = f.newBundleName;
    req.keystoreFile = f.keystoreFile;
    req.keystorePwd = f.keystorePwd;
    req.keyAlias = f.keyAlias;
    req.keyPwd = f.keyPwd;
    req.csrSubject = f.csrSubject;
    req.certNamePrefix = f.certName;
    req.aclPermissions = f.aclPermissions;
    req.reuseExistingLocalCert = f.reuseLocalCert;
    req.deleteRemoteProfileAfterDownload = !f.keepRemoteProfile;
    req.compatibleVersion = f.compatibleVersion;
    req.caFile = f.caFile;
    if (!f.grsUrl.empty()) req.grsUrls.push_back(f.grsUrl);

    auto r = arkdock::AutoProvisionAndSignDebugHap(req);
    std::string hitsJson = "[";
    for (size_t i = 0; i < r.unpatchedBinaryHits.size(); ++i) {
        if (i > 0) hitsJson += ",";
        hitsJson += "\"";
        hitsJson += JsonEscapeString(r.unpatchedBinaryHits[i]);
        hitsJson += "\"";
    }
    hitsJson += "]";
    std::printf(
        "{\"ok\":%s,\"userId\":\"%s\",\"teamId\":\"%s\",\"certId\":\"%s\",\"certName\":\"%s\",\"certPath\":\"%s\",\"certReused\":%s,\"deviceId\":\"%s\",\"deviceUdid\":\"%s\",\"deviceNewlyRegistered\":%s,\"provisionId\":\"%s\",\"profilePath\":\"%s\",\"remoteProfileCleaned\":%s,\"bundleName\":\"%s\",\"hapBuildType\":\"%s\",\"signingProfileType\":\"%s\",\"signedHapPath\":\"%s\",\"verified\":%s,\"outputBytes\":%llu,\"elapsedMs\":%lld,\"unpatchedBinaryHits\":%s,\"error\":\"%s\"}\n",
        r.ok ? "true" : "false",
        JsonEscapeString(r.userId).c_str(),
        JsonEscapeString(r.teamId).c_str(),
        JsonEscapeString(r.certId).c_str(),
        JsonEscapeString(r.certName).c_str(),
        JsonEscapeString(r.certPath).c_str(),
        r.certReused ? "true" : "false",
        JsonEscapeString(r.deviceId).c_str(),
        JsonEscapeString(r.deviceUdid).c_str(),
        r.deviceNewlyRegistered ? "true" : "false",
        JsonEscapeString(r.provisionId).c_str(),
        JsonEscapeString(r.profilePath).c_str(),
        r.remoteProfileCleaned ? "true" : "false",
        JsonEscapeString(r.bundleName).c_str(),
        JsonEscapeString(r.hapBuildType).c_str(),
        JsonEscapeString(r.signingProfileType).c_str(),
        JsonEscapeString(r.signedHapPath).c_str(),
        r.verified ? "true" : "false",
        static_cast<unsigned long long>(r.outputBytes),
        static_cast<long long>(r.elapsedMs),
        hitsJson.c_str(),
        JsonEscapeString(r.error).c_str()
    );
    return r.ok ? 0 : 1;
}

}  // namespace

int main(int argc, char* argv[]) {
    arkdock::EnsureOpenSslProviders();

    if (argc < 2 || std::strcmp(argv[1], "--arkdock-help") == 0) {
        PrintArkDockHelp();
        return argc < 2 ? 1 : 0;
    }

    const std::string cmd = argv[1];

    if (cmd == "rewrite-bundle" && argc >= 5) {
        arkdock::HapRewriteOptions opts;
        opts.inputHapPath = argv[2];
        opts.outputHapPath = argv[3];
        opts.newBundleName = argv[4];
        int positionalIdx = 0;
        for (int i = 5; i < argc; ++i) {
            std::string arg = argv[i];
            if (arg == "--allow-abc-mismatch") {
                opts.allowAbcLengthMismatch = true;
            } else if (positionalIdx == 0) {
                opts.newVersionCode = std::atoll(arg.c_str());
                ++positionalIdx;
            } else if (positionalIdx == 1) {
                opts.newVersionName = arg;
                ++positionalIdx;
            }
        }

        auto r = arkdock::RewriteHapBundleName(opts);
        std::string unpatchedJson = "[";
        for (size_t i = 0; i < r.unpatchedBinaryHits.size(); ++i) {
            if (i > 0) unpatchedJson += ",";
            unpatchedJson += "\"";
            unpatchedJson += JsonEscapeString(r.unpatchedBinaryHits[i]);
            unpatchedJson += "\"";
        }
        unpatchedJson += "]";
        std::printf(
            "{\"ok\":%s,\"oldBundleName\":\"%s\",\"newBundleName\":\"%s\",\"copied\":%u,\"rewritten\":%u,"
            "\"abcPatchedFiles\":%u,\"abcPatchedHits\":%u,\"textPatchedFiles\":%u,\"textPatchedHits\":%u,"
            "\"unpatchedBinaryHits\":%s,\"bytes\":%llu,\"elapsedMs\":%lld,\"error\":\"%s\"}\n",
            r.ok ? "true" : "false",
            JsonEscapeString(r.oldBundleName).c_str(),
            JsonEscapeString(r.newBundleName).c_str(),
            r.entriesCopied,
            r.entriesRewritten,
            r.abcPatchedFiles,
            r.abcPatchedHits,
            r.textPatchedFiles,
            r.textPatchedHits,
            unpatchedJson.c_str(),
            static_cast<unsigned long long>(r.outputBytes),
            static_cast<long long>(r.elapsedMs),
            JsonEscapeString(r.error).c_str()
        );
        return r.ok ? 0 : 1;
    }

    if (cmd == "bench-selfsign" && argc >= 5) {
        auto b = arkdock::RunSelfSignBenchmark(argv[2], argv[3], argv[4]);
        std::printf(
            "{\"ok\":%s,\"oldBundleName\":\"%s\",\"newBundleName\":\"%s\",\"keygenMs\":%lld,\"rewriteMs\":%lld,\"signMs\":%lld,\"verifyMs\":%lld,\"peakRssKB\":%llu,\"outputBytes\":%llu,\"signedHapPath\":\"%s\",\"error\":\"%s\"}\n",
            b.ok ? "true" : "false",
            JsonEscapeString(b.oldBundleName).c_str(),
            JsonEscapeString(b.newBundleName).c_str(),
            static_cast<long long>(b.keygenMs),
            static_cast<long long>(b.rewriteMs),
            static_cast<long long>(b.signMs),
            static_cast<long long>(b.verifyMs),
            static_cast<unsigned long long>(b.peakRssKB),
            static_cast<unsigned long long>(b.outputBytes),
            JsonEscapeString(b.signedHapPath).c_str(),
            JsonEscapeString(b.error).c_str()
        );
        return b.ok ? 0 : 1;
    }

    if (cmd == "grs-resolve" || cmd == "oauth-login" || cmd == "oauth-refresh" ||
        cmd == "agc-list-teams" || cmd == "agc-list-certs" || cmd == "agc-pair-p12" ||
        cmd == "agc-delete-cert" || cmd == "agc-list-devices" || cmd == "agc-register-device" ||
        cmd == "agc-create-profile" || cmd == "auto-sign-debug") {
        CliFlags flags;
        std::string parseErr;
        if (!ParseFlags(argc, argv, 2, flags, parseErr)) {
            std::printf("{\"ok\":false,\"error\":\"%s\"}\n", JsonEscapeString(parseErr).c_str());
            return 1;
        }
        if (cmd == "grs-resolve") return CmdGrsResolve(flags);
        if (cmd == "oauth-login") return CmdOAuthLogin(flags);
        if (cmd == "oauth-refresh") return CmdOAuthRefresh(flags);
        if (cmd == "agc-list-teams") return CmdAgcListTeams(flags);
        if (cmd == "agc-list-certs") return CmdAgcListCerts(flags);
        if (cmd == "agc-pair-p12") return CmdAgcPairP12(flags);
        if (cmd == "agc-delete-cert") return CmdAgcDeleteCert(flags);
        if (cmd == "agc-list-devices") return CmdAgcListDevices(flags);
        if (cmd == "agc-register-device") return CmdAgcRegisterDevice(flags);
        if (cmd == "agc-create-profile") return CmdAgcCreateProfile(flags);
        return CmdAutoSignDebug(flags);
    }

    std::vector<std::string> args;
    args.reserve(static_cast<size_t>(argc - 1));
    for (int i = 1; i < argc; ++i) {
        args.emplace_back(argv[i]);
    }
    return arkdock::RunHapsignerArgs(args) ? 0 : 1;
}
