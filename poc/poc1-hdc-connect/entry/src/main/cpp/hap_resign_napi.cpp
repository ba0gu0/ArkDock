/**
 * [INPUT]: 依赖 hap_resign_napi.h、wire_codec.h、poc2-hap-resigner (hap_bundle_rewriter.h / cred_inspector.h / resigner_engine.h) 与 cJSON
 * [OUTPUT]: 实现全异步 NAPI 桥接，在 HarmonyOS 工作线程执行 T2.2 改包名、T2.1 零 JVM 签名、本地密钥/CSR 生成与 .cer/.p7b 校验
 * [POS]: poc/poc1-hdc-connect Native 层 PoC-2/PoC-3 桥接实现，直接链接静态 OpenSSL 3.0.15 + 上游 hapsigntool_cpp
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "hap_resign_napi.h"
#include "wire_codec.h"
#include "cred_inspector.h"
#include "hap_bundle_rewriter.h"
#include "resigner_engine.h"

#include "cJSON.h"
#include "hilog/log.h"

#include <sstream>
#include <string>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD001
#define LOG_TAG "ArkDockPoC2"

namespace arkdock {
namespace {

std::string ReadJsonStr(cJSON* root, const char* key, const std::string& fallback = "") {
    cJSON* item = cJSON_GetObjectItemCaseSensitive(root, key);
    if (item != nullptr && cJSON_IsString(item) && item->valuestring != nullptr) {
        return item->valuestring;
    }
    return fallback;
}

bool ReadJsonBool(cJSON* root, const char* key, bool fallback = true) {
    cJSON* item = cJSON_GetObjectItemCaseSensitive(root, key);
    if (item != nullptr && cJSON_IsBool(item)) {
        return cJSON_IsTrue(item) != 0;
    }
    return fallback;
}

void AppendJsonStringArray(std::ostringstream& oss, const std::vector<std::string>& items) {
    oss << "[";
    for (size_t i = 0; i < items.size(); ++i) {
        if (i > 0) oss << ",";
        oss << "\"" << EscapeJson(items[i]) << "\"";
    }
    oss << "]";
}

// ============================================================================
// 异步任务 1: RewriteHapBundleAsync (T2.2)
// ============================================================================

struct RewriteWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    HapRewriteOptions opts;
    std::string resultJson;
};

void ExecuteRewrite(napi_env /*env*/, void* data) {
    auto* job = static_cast<RewriteWorkData*>(data);
    HapRewriteResult r = RewriteHapBundleName(job->opts);

    std::ostringstream oss;
    oss << "{\"ok\":" << (r.ok ? "true" : "false")
        << ",\"oldBundleName\":\"" << EscapeJson(r.oldBundleName) << "\""
        << ",\"newBundleName\":\"" << EscapeJson(r.newBundleName) << "\""
        << ",\"entriesCopied\":" << r.entriesCopied
        << ",\"entriesRewritten\":" << r.entriesRewritten
        << ",\"outputBytes\":" << r.outputBytes
        << ",\"elapsedMs\":" << r.elapsedMs
        << ",\"error\":\"" << EscapeJson(r.error) << "\""
        << "}";
    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "T22_REWRITE=%{public}s", job->resultJson.c_str());
}

void CompleteRewrite(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<RewriteWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

// ============================================================================
// 异步任务 2: SignHapAsync (T2.1 真实凭据重签)
// ============================================================================

struct SignWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string configJson;
    std::string resultJson;
};

void ExecuteSignHap(napi_env /*env*/, void* data) {
    auto* job = static_cast<SignWorkData*>(data);
    cJSON* root = cJSON_Parse(job->configJson.c_str());
    if (root == nullptr) {
        job->resultJson = "{\"ok\":false,\"error\":\"invalid sign config JSON\"}";
        return;
    }

    SignHapRequest req;
    req.inputHapPath = ReadJsonStr(root, "inputHapPath");
    req.outputHapPath = ReadJsonStr(root, "outputHapPath");
    req.keystoreFile = ReadJsonStr(root, "keystoreFile");
    req.keystorePwd = ReadJsonStr(root, "keystorePwd");
    req.keyAlias = ReadJsonStr(root, "keyAlias");
    req.keyPwd = ReadJsonStr(root, "keyPwd");
    req.appCertFile = ReadJsonStr(root, "appCertFile");
    req.profileFile = ReadJsonStr(root, "profileFile");
    req.signAlg = ReadJsonStr(root, "signAlg", "SHA256withECDSA");
    req.signCode = ReadJsonBool(root, "signCode", true);
    req.compatibleVersion = ReadJsonStr(root, "compatibleVersion", "12");
    cJSON_Delete(root);

    SignHapResult r = SignHapLocal(req);
    std::ostringstream oss;
    oss << "{\"ok\":" << (r.ok ? "true" : "false")
        << ",\"elapsedMs\":" << r.elapsedMs
        << ",\"peakRssKB\":" << r.peakRssKB
        << ",\"outputBytes\":" << r.outputBytes
        << ",\"error\":\"" << EscapeJson(r.error) << "\""
        << "}";
    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "T21_SIGN=%{public}s", job->resultJson.c_str());
}

void CompleteSignHap(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<SignWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

// ============================================================================
// 异步任务 3: BenchSelfSignAsync (T2.1 + T2.2 端侧全链路压测)
// ============================================================================

struct BenchWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string workDir;
    std::string inputHapPath;
    std::string newBundleName;
    std::string resultJson;
};

void ExecuteBenchSelfSign(napi_env /*env*/, void* data) {
    auto* job = static_cast<BenchWorkData*>(data);
    SelfSignBenchResult b = RunSelfSignBenchmark(job->workDir, job->inputHapPath, job->newBundleName);

    std::ostringstream oss;
    oss << "{\"ok\":" << (b.ok ? "true" : "false")
        << ",\"oldBundleName\":\"" << EscapeJson(b.oldBundleName) << "\""
        << ",\"newBundleName\":\"" << EscapeJson(b.newBundleName) << "\""
        << ",\"keygenMs\":" << b.keygenMs
        << ",\"rewriteMs\":" << b.rewriteMs
        << ",\"signMs\":" << b.signMs
        << ",\"verifyMs\":" << b.verifyMs
        << ",\"peakRssKB\":" << b.peakRssKB
        << ",\"outputBytes\":" << b.outputBytes
        << ",\"signedHapPath\":\"" << EscapeJson(b.signedHapPath) << "\""
        << ",\"error\":\"" << EscapeJson(b.error) << "\""
        << "}";
    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "T21_BENCH=%{public}s", job->resultJson.c_str());
}

void CompleteBenchSelfSign(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<BenchWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

// ============================================================================
// 异步任务 4: GenerateKeyAndCsrAsync (PoC-3 端侧 ECDSA P-256 密钥与 CSR 生成)
// ============================================================================

struct GenCsrWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string configJson;
    std::string resultJson;
};

void ExecuteGenKeyAndCsr(napi_env /*env*/, void* data) {
    auto* job = static_cast<GenCsrWorkData*>(data);
    cJSON* root = cJSON_Parse(job->configJson.c_str());
    if (root == nullptr) {
        job->resultJson = "{\"ok\":false,\"error\":\"invalid csr config JSON\"}";
        return;
    }

    GenerateKeyCsrRequest req;
    req.keystoreFile = ReadJsonStr(root, "keystoreFile");
    req.keystorePwd = ReadJsonStr(root, "keystorePwd");
    req.keyAlias = ReadJsonStr(root, "keyAlias", "arkdock_debug_key");
    req.keyPwd = ReadJsonStr(root, "keyPwd");
    req.subject = ReadJsonStr(root, "subject", "C=CN,O=ArkDock,OU=Personal,CN=ArkDock Debug Key");
    req.csrOutPath = ReadJsonStr(root, "csrOutPath");
    req.overwrite = ReadJsonBool(root, "overwrite", false);
    cJSON_Delete(root);

    GenerateKeyCsrResult r = GenerateKeyAndCsr(req);
    std::ostringstream oss;
    oss << "{\"ok\":" << (r.ok ? "true" : "false")
        << ",\"reusedExisting\":" << (r.reusedExisting ? "true" : "false")
        << ",\"elapsedMs\":" << r.elapsedMs
        << ",\"keystoreFile\":\"" << EscapeJson(r.keystoreFile) << "\""
        << ",\"csrOutPath\":\"" << EscapeJson(r.csrOutPath) << "\""
        << ",\"pubKeySha256\":\"" << EscapeJson(r.pubKeySha256) << "\""
        << ",\"csrPem\":\"" << EscapeJson(r.csrPem) << "\""
        << ",\"error\":\"" << EscapeJson(r.error) << "\""
        << "}";
    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "POC3_GEN_CSR=ok:%{public}s reused:%{public}s ms:%{public}lld fp:%{public}s",
                r.ok ? "true" : "false", r.reusedExisting ? "true" : "false",
                static_cast<long long>(r.elapsedMs), r.pubKeySha256.c_str());
}

void CompleteGenKeyAndCsr(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<GenCsrWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

// ============================================================================
// 异步任务 5: InspectCertAsync (.cer 证书链解析与 .p12 私钥指纹比对)
// ============================================================================

struct InspectCertWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string configJson;
    std::string resultJson;
};

void ExecuteInspectCert(napi_env /*env*/, void* data) {
    auto* job = static_cast<InspectCertWorkData*>(data);
    cJSON* root = cJSON_Parse(job->configJson.c_str());
    if (root == nullptr) {
        job->resultJson = "{\"ok\":false,\"error\":\"invalid inspectCert config JSON\"}";
        return;
    }

    std::string cerPath = ReadJsonStr(root, "cerPath");
    std::string keystoreFile = ReadJsonStr(root, "keystoreFile");
    std::string keystorePwd = ReadJsonStr(root, "keystorePwd");
    std::string keyAlias = ReadJsonStr(root, "keyAlias");
    std::string keyPwd = ReadJsonStr(root, "keyPwd");
    cJSON_Delete(root);

    CertInspectResult r = InspectCertFile(cerPath, keystoreFile, keystorePwd, keyAlias, keyPwd);
    std::ostringstream oss;
    oss << "{\"ok\":" << (r.ok ? "true" : "false")
        << ",\"certCount\":" << r.certCount
        << ",\"isValidChain\":" << (r.isValidChain ? "true" : "false")
        << ",\"subject\":\"" << EscapeJson(r.subject) << "\""
        << ",\"issuer\":\"" << EscapeJson(r.issuer) << "\""
        << ",\"serialHex\":\"" << EscapeJson(r.serialHex) << "\""
        << ",\"notBeforeEpoch\":" << r.notBeforeEpoch
        << ",\"notAfterEpoch\":" << r.notAfterEpoch
        << ",\"notBeforeIso\":\"" << EscapeJson(r.notBeforeIso) << "\""
        << ",\"notAfterIso\":\"" << EscapeJson(r.notAfterIso) << "\""
        << ",\"validDays\":" << r.validDays
        << ",\"pubKeySha256\":\"" << EscapeJson(r.pubKeySha256) << "\""
        << ",\"checkedKeystore\":" << (r.checkedKeystore ? "true" : "false")
        << ",\"matchesKeystore\":" << (r.matchesKeystore ? "true" : "false")
        << ",\"error\":\"" << EscapeJson(r.error) << "\""
        << "}";
    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "POC3_INSPECT_CERT=%{public}s", job->resultJson.c_str());
}

void CompleteInspectCert(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<InspectCertWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

// ============================================================================
// 异步任务 6: InspectProfileAsync (.p7b Provision Profile 验签与字段解析)
// ============================================================================

struct InspectProfileWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string p7bPath;
    std::string expectedPubKeySha256;
    std::string resultJson;
};

void ExecuteInspectProfile(napi_env /*env*/, void* data) {
    auto* job = static_cast<InspectProfileWorkData*>(data);
    ProfileInspectResult r = InspectProfileFile(job->p7bPath, job->expectedPubKeySha256);

    std::ostringstream oss;
    oss << "{\"ok\":" << (r.ok ? "true" : "false")
        << ",\"signatureValid\":" << (r.signatureValid ? "true" : "false")
        << ",\"uuid\":\"" << EscapeJson(r.uuid) << "\""
        << ",\"type\":\"" << EscapeJson(r.type) << "\""
        << ",\"distributionType\":\"" << EscapeJson(r.distributionType) << "\""
        << ",\"developerId\":\"" << EscapeJson(r.developerId) << "\""
        << ",\"bundleName\":\"" << EscapeJson(r.bundleName) << "\""
        << ",\"appIdentifier\":\"" << EscapeJson(r.appIdentifier) << "\""
        << ",\"apl\":\"" << EscapeJson(r.apl) << "\""
        << ",\"appFeature\":\"" << EscapeJson(r.appFeature) << "\""
        << ",\"notBeforeEpoch\":" << r.notBeforeEpoch
        << ",\"notAfterEpoch\":" << r.notAfterEpoch
        << ",\"notBeforeIso\":\"" << EscapeJson(r.notBeforeIso) << "\""
        << ",\"notAfterIso\":\"" << EscapeJson(r.notAfterIso) << "\""
        << ",\"validDays\":" << r.validDays
        << ",\"deviceIds\":";
    AppendJsonStringArray(oss, r.deviceIds);
    oss << ",\"allowedAcls\":";
    AppendJsonStringArray(oss, r.allowedAcls);
    oss << ",\"restrictedPermissions\":";
    AppendJsonStringArray(oss, r.restrictedPermissions);
    oss << ",\"devCertPubKeySha256\":\"" << EscapeJson(r.devCertPubKeySha256) << "\""
        << ",\"checkedCert\":" << (r.checkedCert ? "true" : "false")
        << ",\"matchesCert\":" << (r.matchesCert ? "true" : "false")
        << ",\"error\":\"" << EscapeJson(r.error) << "\""
        << "}";
    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "POC3_INSPECT_PROFILE=%{public}s", job->resultJson.c_str());
}

void CompleteInspectProfile(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<InspectProfileWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

}  // namespace

napi_value RewriteHapBundleAsync(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new RewriteWorkData();
    if (argc >= 1) job->opts.inputHapPath = GetNapiString(env, args[0]);
    if (argc >= 2) job->opts.outputHapPath = GetNapiString(env, args[1]);
    if (argc >= 3) job->opts.newBundleName = GetNapiString(env, args[2]);
    if (argc >= 4) {
        int64_t vc = 0;
        napi_get_value_int64(env, args[3], &vc);
        job->opts.newVersionCode = vc;
    }
    if (argc >= 5) job->opts.newVersionName = GetNapiString(env, args[4]);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "RewriteHapBundleAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteRewrite, CompleteRewrite, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value SignHapAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new SignWorkData();
    if (argc >= 1) job->configJson = GetNapiString(env, args[0]);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "SignHapAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteSignHap, CompleteSignHap, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value BenchSelfSignAsync(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new BenchWorkData();
    if (argc >= 1) job->workDir = GetNapiString(env, args[0]);
    if (argc >= 2) job->inputHapPath = GetNapiString(env, args[1]);
    if (argc >= 3) job->newBundleName = GetNapiString(env, args[2]);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "BenchSelfSignAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteBenchSelfSign, CompleteBenchSelfSign, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value GenerateKeyAndCsrAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new GenCsrWorkData();
    if (argc >= 1) job->configJson = GetNapiString(env, args[0]);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "GenerateKeyAndCsrAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteGenKeyAndCsr, CompleteGenKeyAndCsr, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value InspectCertAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new InspectCertWorkData();
    if (argc >= 1) job->configJson = GetNapiString(env, args[0]);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "InspectCertAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteInspectCert, CompleteInspectCert, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value InspectProfileAsync(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new InspectProfileWorkData();
    if (argc >= 1) job->p7bPath = GetNapiString(env, args[0]);
    if (argc >= 2) job->expectedPubKeySha256 = GetNapiString(env, args[1]);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "InspectProfileAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteInspectProfile, CompleteInspectProfile, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

}  // namespace arkdock
