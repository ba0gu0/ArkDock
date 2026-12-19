/**
 * [INPUT]: 依赖标准 C++17 (<cstdint>, <string>, <vector>)
 * [OUTPUT]: 声明进程内零 JVM 重签名、本地密钥/CSR 生成与自测基准接口 (EnsureOpenSslProviders、GenerateKeyAndCsr、SignHapLocal、VerifyHapLocal、RunSelfSignBenchmark)
 * [POS]: poc/poc2-hap-resigner T2.1 统一引擎门面，供宿主机 CLI 与 HarmonyOS App NAPI .so 共同调用
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC2_RESIGNER_ENGINE_H
#define ARKDOCK_POC2_RESIGNER_ENGINE_H

#include <cstdint>
#include <string>
#include <vector>

namespace arkdock {

struct SignHapRequest {
    std::string inputHapPath;
    std::string outputHapPath;
    std::string keystoreFile;
    std::string keystorePwd;
    std::string keyAlias;
    std::string keyPwd;
    std::string appCertFile;
    std::string profileFile;
    std::string signAlg = "SHA256withECDSA";
    bool signCode = true;
    std::string compatibleVersion = "12";
};

struct SignHapResult {
    bool ok = false;
    int64_t elapsedMs = 0;
    uint64_t peakRssKB = 0;
    uint64_t outputBytes = 0;
    std::string error;
};

struct GenerateKeyCsrRequest {
    std::string keystoreFile;
    std::string keystorePwd;
    std::string keyAlias = "arkdock_debug_key";
    std::string keyPwd;
    std::string subject = "C=CN,O=ArkDock,OU=Personal,CN=ArkDock Debug Key";
    std::string csrOutPath;
    bool overwrite = false;
};

struct GenerateKeyCsrResult {
    bool ok = false;
    bool reusedExisting = false;
    int64_t elapsedMs = 0;
    std::string keystoreFile;
    std::string csrOutPath;
    std::string csrPem;
    std::string pubKeySha256;
    std::string error;
};

struct SelfSignBenchResult {
    bool ok = false;
    std::string oldBundleName;
    std::string newBundleName;
    int64_t keygenMs = 0;
    int64_t rewriteMs = 0;
    int64_t signMs = 0;
    int64_t verifyMs = 0;
    uint64_t peakRssKB = 0;
    uint64_t outputBytes = 0;
    std::string signedHapPath;
    std::string error;
};

void EnsureOpenSslProviders();
uint64_t QueryProcessPeakRssKB();
bool RunHapsignerArgs(const std::vector<std::string>& args);
GenerateKeyCsrResult GenerateKeyAndCsr(const GenerateKeyCsrRequest& req);
SignHapResult SignHapLocal(const SignHapRequest& req);
SignHapResult VerifyHapLocal(const std::string& hapPath);
SelfSignBenchResult RunSelfSignBenchmark(
    const std::string& workDir,
    const std::string& inputHapPath,
    const std::string& newBundleName
);

}  // namespace arkdock

#endif  // ARKDOCK_POC2_RESIGNER_ENGINE_H
