/**
 * [INPUT]: 依赖 resigner_engine.h、cred_inspector.h、hap_bundle_rewriter.h、OpenSSL 3.x provider API 与上游 hapsigntool_cpp ParamsRunTool
 * [OUTPUT]: 实现线程安全的进程内密钥/CSR 生成、HAP 签名、验签、VmHWM 内存采样与端侧零配额全链路自签基准测试
 * [POS]: poc/poc2-hap-resigner T2.1 引擎实现，屏蔽命令行解析并自动管理 OpenSSL legacy provider 与口令清零
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "resigner_engine.h"
#include "cred_inspector.h"
#include "hap_bundle_rewriter.h"

#include "params_run_tool.h"
#include "securec.h"

#include <openssl/provider.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <sstream>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <psapi.h>
#else
#include <sys/resource.h>
#endif
#include <sys/stat.h>

namespace arkdock {
namespace {

std::once_flag g_osslInitOnce;
std::mutex g_signerMutex;

uint64_t FileSizeOf(const std::string& path) {
    struct stat st {};
    if (stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode)) {
        return static_cast<uint64_t>(st.st_size);
    }
    return 0;
}

bool WriteTextFile(const std::string& path, const std::string& content) {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    if (!out.is_open()) return false;
    out.write(content.data(), static_cast<std::streamsize>(content.size()));
    return static_cast<bool>(out);
}

bool ReadTextFile(const std::string& path, std::string& out) {
    std::ifstream ifs(path, std::ios::binary);
    if (!ifs.is_open()) return false;
    std::ostringstream oss;
    oss << ifs.rdbuf();
    out = oss.str();
    return true;
}

std::string BuildTestDebugProfileJson(const std::string& bundleName, const std::string& devCertPem) {
    // 将多行 PEM 转为单行 JSON 转义字符串
    std::string escapedCert;
    escapedCert.reserve(devCertPem.size() + 64);
    for (char c : devCertPem) {
        if (c == '\n') escapedCert += "\\n";
        else if (c == '\r') continue;
        else if (c == '"') escapedCert += "\\\"";
        else if (c == '\\') escapedCert += "\\\\";
        else escapedCert.push_back(c);
    }

    std::ostringstream oss;
    oss << "{"
        << "\"version-name\":\"1.0.0\","
        << "\"version-code\":1,"
        << "\"uuid\":\"arkdock-poc2-selfbench-0001\","
        << "\"type\":\"debug\","
        << "\"validity\":{\"not-before\":1700000000,\"not-after\":1893456000},"
        << "\"bundle-info\":{"
        << "\"developer-id\":\"ArkDockBench\","
        << "\"development-certificate\":\"" << escapedCert << "\","
        << "\"bundle-name\":\"" << bundleName << "\","
        << "\"apl\":\"normal\","
        << "\"app-feature\":\"hos_normal_app\""
        << "},"
        << "\"acls\":{\"allowed-acls\":[]},"
        << "\"permissions\":{\"restricted-permissions\":[]},"
        << "\"debug-info\":{\"device-id-type\":\"udid\",\"device-ids\":[\"0000000000000000000000000000000000000000000000000000000000000000\"]},"
        << "\"issuer\":\"ArkDockLocalCA\","
        << "\"app-privilege-capabilities\":[]"
        << "}";
    return oss.str();
}

}  // namespace

void EnsureOpenSslProviders() {
    std::call_once(g_osslInitOnce, []() {
        // 静态内置加载 legacy + default，兼容 Java keytool / hap-sign-tool.jar 生成的 RC2-40-CBC .p12
        OSSL_PROVIDER_load(nullptr, "legacy");
        OSSL_PROVIDER_load(nullptr, "default");
    });
}

uint64_t QueryProcessPeakRssKB() {
#ifdef _WIN32
    PROCESS_MEMORY_COUNTERS pmc {};
    if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc))) {
        return static_cast<uint64_t>(pmc.PeakWorkingSetSize) / 1024;
    }
    return 0;
#else
    // HarmonyOS / Linux 优先读 /proc/self/status 的 VmHWM（精确 KB）
    std::ifstream ifs("/proc/self/status");
    if (ifs.is_open()) {
        std::string line;
        while (std::getline(ifs, line)) {
            if (line.rfind("VmHWM:", 0) == 0) {
                const char* p = line.c_str() + 6;
                while (*p == ' ' || *p == '\t') ++p;
                return static_cast<uint64_t>(std::strtoull(p, nullptr, 10));
            }
        }
    }
    struct rusage ru {};
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
#ifdef __APPLE__
        return static_cast<uint64_t>(ru.ru_maxrss) / 1024;
#else
        return static_cast<uint64_t>(ru.ru_maxrss);
#endif
    }
    return 0;
#endif
}

bool RunHapsignerArgs(const std::vector<std::string>& args) {
    EnsureOpenSslProviders();
    std::lock_guard<std::mutex> lock(g_signerMutex);

    // 构造独立可写 argv 缓冲区（上游 ResetPwd 会就地擦除密码字符数组），用毕统一清零释放
    std::vector<std::vector<char>> buffers;
    buffers.reserve(args.size() + 1);
    std::vector<char*> argv;
    argv.reserve(args.size() + 2);

    const char* prog = "arkdock-hapsigner";
    buffers.emplace_back(prog, prog + std::strlen(prog) + 1);
    argv.push_back(buffers.back().data());

    for (const std::string& a : args) {
        buffers.emplace_back(a.begin(), a.end());
        buffers.back().push_back('\0');
        argv.push_back(buffers.back().data());
    }
    argv.push_back(nullptr);

    bool ok = OHOS::SignatureTools::ParamsRunTool::ProcessCmd(argv.data(), static_cast<int>(args.size() + 1));

    for (auto& buf : buffers) {
        if (!buf.empty()) {
            memset_s(buf.data(), buf.size(), 0, buf.size());
        }
    }
    return ok;
}

GenerateKeyCsrResult GenerateKeyAndCsr(const GenerateKeyCsrRequest& req) {
    auto startTs = std::chrono::steady_clock::now();
    GenerateKeyCsrResult res;
    res.keystoreFile = req.keystoreFile;
    res.csrOutPath = req.csrOutPath;

    if (req.keystoreFile.empty() || req.csrOutPath.empty() || req.keystorePwd.empty() || req.keyAlias.empty()) {
        res.error = "keystoreFile, csrOutPath, keystorePwd, and keyAlias are required";
        return res;
    }

    const std::string effKeyPwd = req.keyPwd.empty() ? req.keystorePwd : req.keyPwd;
    const std::string subject = req.subject.empty()
        ? "C=CN,O=ArkDock,OU=Personal,CN=ArkDock Debug Key"
        : req.subject;

    std::error_code ec;
    auto ksParent = std::filesystem::path(req.keystoreFile).parent_path();
    if (!ksParent.empty()) std::filesystem::create_directories(ksParent, ec);
    auto csrParent = std::filesystem::path(req.csrOutPath).parent_path();
    if (!csrParent.empty()) std::filesystem::create_directories(csrParent, ec);

    bool ksExists = FileSizeOf(req.keystoreFile) > 0;
    if (req.overwrite && ksExists) {
        std::filesystem::remove(req.keystoreFile, ec);
        std::filesystem::remove(req.csrOutPath, ec);
        ksExists = false;
    }

    if (ksExists) {
        // 复用已有 .p12 密钥，避免覆盖已签发 365 天 .cer 对应的私钥
        std::string fp;
        std::string fpErr;
        if (!ComputeKeystorePubKeySha256(req.keystoreFile, req.keystorePwd, req.keyAlias, effKeyPwd, fp, fpErr)) {
            res.error = "existing keystore open failed: " + fpErr;
            return res;
        }
        res.reusedExisting = true;
        res.pubKeySha256 = fp;
        if (FileSizeOf(req.csrOutPath) == 0) {
            bool csrOk = RunHapsignerArgs({
                "generate-csr",
                "-keyAlias", req.keyAlias,
                "-subject", subject,
                "-signAlg", "SHA256withECDSA",
                "-keystoreFile", req.keystoreFile,
                "-keystorePwd", req.keystorePwd,
                "-keyPwd", effKeyPwd,
                "-outFile", req.csrOutPath
            });
            if (!csrOk) {
                res.error = "failed to export CSR from existing keystore";
                return res;
            }
        }
    } else {
        bool keyOk = RunHapsignerArgs({
            "generate-keypair",
            "-keyAlias", req.keyAlias,
            "-keyAlg", "ECC",
            "-keySize", "NIST-P-256",
            "-keystoreFile", req.keystoreFile,
            "-keystorePwd", req.keystorePwd,
            "-keyPwd", effKeyPwd
        });
        if (!keyOk) {
            res.error = "hapsigntool_cpp generate-keypair failed";
            return res;
        }

        bool csrOk = RunHapsignerArgs({
            "generate-csr",
            "-keyAlias", req.keyAlias,
            "-subject", subject,
            "-signAlg", "SHA256withECDSA",
            "-keystoreFile", req.keystoreFile,
            "-keystorePwd", req.keystorePwd,
            "-keyPwd", effKeyPwd,
            "-outFile", req.csrOutPath
        });
        if (!csrOk) {
            res.error = "hapsigntool_cpp generate-csr failed";
            return res;
        }

        std::string fpErr;
        ComputeKeystorePubKeySha256(req.keystoreFile, req.keystorePwd, req.keyAlias, effKeyPwd, res.pubKeySha256, fpErr);
    }

    if (!ReadTextFile(req.csrOutPath, res.csrPem) || res.csrPem.empty()) {
        res.error = "CSR generated but cannot read back PEM text";
        return res;
    }

    res.elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - startTs).count();
    res.ok = true;
    return res;
}

SignHapResult SignHapLocal(const SignHapRequest& req) {
    auto startTs = std::chrono::steady_clock::now();
    SignHapResult res;

    std::vector<std::string> args = {
        "sign-app",
        "-mode", "localSign",
        "-signAlg", req.signAlg,
        "-appCertFile", req.appCertFile,
        "-profileFile", req.profileFile,
        "-inFile", req.inputHapPath,
        "-outFile", req.outputHapPath,
        "-keystoreFile", req.keystoreFile,
        "-keystorePwd", req.keystorePwd,
        "-keyAlias", req.keyAlias,
        "-keyPwd", req.keyPwd,
        "-signCode", req.signCode ? "1" : "0",
        "-compatibleVersion", req.compatibleVersion
    };

    res.ok = RunHapsignerArgs(args);
    res.elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - startTs).count();
    res.peakRssKB = QueryProcessPeakRssKB();
    if (res.ok) {
        res.outputBytes = FileSizeOf(req.outputHapPath);
    } else {
        res.error = "hapsigntool_cpp sign-app failed";
    }
    return res;
}

SignHapResult VerifyHapLocal(const std::string& hapPath) {
    auto startTs = std::chrono::steady_clock::now();
    SignHapResult res;

    std::string outCert = hapPath + ".verify_cert.cer";
    std::string outProfile = hapPath + ".verify_profile.p7b";
    std::vector<std::string> args = {
        "verify-app",
        "-inFile", hapPath,
        "-outCertChain", outCert,
        "-outProfile", outProfile
    };

    res.ok = RunHapsignerArgs(args);
    res.elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - startTs).count();
    res.peakRssKB = QueryProcessPeakRssKB();
    res.outputBytes = FileSizeOf(hapPath);
    std::error_code ec;
    std::filesystem::remove(outCert, ec);
    std::filesystem::remove(outProfile, ec);
    if (!res.ok) {
        res.error = "hapsigntool_cpp verify-app failed";
    }
    return res;
}

SelfSignBenchResult RunSelfSignBenchmark(
    const std::string& workDir,
    const std::string& inputHapPath,
    const std::string& newBundleName
) {
    SelfSignBenchResult res;
    res.newBundleName = newBundleName;

    std::error_code ec;
    std::filesystem::create_directories(workDir, ec);

    const std::string p12Path = workDir + "/bench.p12";
    const std::string rootCer = workDir + "/root.cer";
    const std::string subCer = workDir + "/sub.cer";
    const std::string appCer = workDir + "/app.cer";
    const std::string profCer = workDir + "/profile.cer";
    const std::string profJson = workDir + "/profile.json";
    const std::string profP7b = workDir + "/profile.p7b";
    const std::string rewrittenHap = workDir + "/rewritten.hap";
    const std::string signedHap = workDir + "/signed.hap";
    const std::string pwd = "ArkdockBench123!";

    // 清理旧测试产物，保证每次独立复测
    for (const auto& f : { p12Path, rootCer, subCer, appCer, profCer, profJson, profP7b, rewrittenHap, signedHap }) {
        std::filesystem::remove(f, ec);
    }

    // 阶段 1: 端侧离线生成整套自测 ECDSA P-256 证书链与 .p7b（零 AGC 配额消耗）
    auto t0 = std::chrono::steady_clock::now();
    bool credOk =
        RunHapsignerArgs({
            "generate-keypair", "-keyAlias", "rootca", "-keyAlg", "ECC", "-keySize", "NIST-P-256",
            "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyPwd", pwd
        }) &&
        RunHapsignerArgs({
            "generate-ca", "-keyAlias", "rootca", "-keyAlg", "ECC", "-keySize", "NIST-P-256",
            "-subject", "C=CN,O=ArkDock,OU=Bench,CN=ArkDock Root CA", "-signAlg", "SHA256withECDSA",
            "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyPwd", pwd, "-outFile", rootCer
        }) &&
        RunHapsignerArgs({
            "generate-keypair", "-keyAlias", "subca", "-keyAlg", "ECC", "-keySize", "NIST-P-256",
            "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyPwd", pwd
        }) &&
        RunHapsignerArgs({
            "generate-ca", "-keyAlias", "subca", "-keyAlg", "ECC", "-keySize", "NIST-P-256",
            "-subject", "C=CN,O=ArkDock,OU=Bench,CN=ArkDock Sub CA",
            "-issuer", "C=CN,O=ArkDock,OU=Bench,CN=ArkDock Root CA",
            "-issuerKeyAlias", "rootca", "-issuerKeystoreFile", p12Path,
            "-issuerKeystorePwd", pwd, "-issuerKeyPwd", pwd,
            "-signAlg", "SHA256withECDSA",
            "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyPwd", pwd, "-outFile", subCer
        }) &&
        RunHapsignerArgs({
            "generate-keypair", "-keyAlias", "appkey", "-keyAlg", "ECC", "-keySize", "NIST-P-256",
            "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyPwd", pwd
        }) &&
        RunHapsignerArgs({
            "generate-app-cert", "-keyAlias", "appkey",
            "-subject", "C=CN,O=ArkDock,OU=Bench,CN=ArkDock App Sign",
            "-issuer", "C=CN,O=ArkDock,OU=Bench,CN=ArkDock Sub CA",
            "-issuerKeyAlias", "subca", "-issuerKeystoreFile", p12Path,
            "-issuerKeystorePwd", pwd, "-issuerKeyPwd", pwd,
            "-subCaCertFile", subCer, "-rootCaCertFile", rootCer,
            "-signAlg", "SHA256withECDSA", "-outForm", "certChain",
            "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyPwd", pwd, "-outFile", appCer
        }) &&
        RunHapsignerArgs({
            "generate-keypair", "-keyAlias", "profkey", "-keyAlg", "ECC", "-keySize", "NIST-P-256",
            "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyPwd", pwd
        }) &&
        RunHapsignerArgs({
            "generate-profile-cert", "-keyAlias", "profkey",
            "-subject", "C=CN,O=ArkDock,OU=Bench,CN=ArkDock Profile Sign",
            "-issuer", "C=CN,O=ArkDock,OU=Bench,CN=ArkDock Sub CA",
            "-issuerKeyAlias", "subca", "-issuerKeystoreFile", p12Path,
            "-issuerKeystorePwd", pwd, "-issuerKeyPwd", pwd,
            "-subCaCertFile", subCer, "-rootCaCertFile", rootCer,
            "-signAlg", "SHA256withECDSA", "-outForm", "certChain",
            "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyPwd", pwd, "-outFile", profCer
        });

    if (!credOk) {
        res.error = "failed to generate self-test ECDSA cert chain";
        return res;
    }

    // 提取 app.cer 中的第一张叶证书写入 profile.json，再用 profkey 签发 .p7b
    std::ifstream appCertStream(appCer);
    std::string certLine;
    std::string leafPem;
    while (std::getline(appCertStream, certLine)) {
        leafPem += certLine + "\n";
        if (certLine.find("END CERTIFICATE") != std::string::npos) {
            break;
        }
    }
    if (!WriteTextFile(profJson, BuildTestDebugProfileJson(newBundleName, leafPem))) {
        res.error = "failed to write test profile.json";
        return res;
    }

    bool profOk = RunHapsignerArgs({
        "sign-profile", "-mode", "localSign", "-signAlg", "SHA256withECDSA",
        "-profileCertFile", profCer, "-inFile", profJson, "-outFile", profP7b,
        "-keystoreFile", p12Path, "-keystorePwd", pwd, "-keyAlias", "profkey", "-keyPwd", pwd
    });
    res.keygenMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - t0).count();
    if (!profOk) {
        res.error = "failed to sign test profile.p7b";
        return res;
    }

    // 阶段 2: T2.2 动态改写 bundleName（零重压缩流式拷贝 + 剥离旧签名块）
    HapRewriteOptions rwOpts;
    rwOpts.inputHapPath = inputHapPath;
    rwOpts.outputHapPath = rewrittenHap;
    rwOpts.newBundleName = newBundleName;
    HapRewriteResult rwRes = RewriteHapBundleName(rwOpts);
    res.rewriteMs = rwRes.elapsedMs;
    res.oldBundleName = rwRes.oldBundleName;
    if (!rwRes.ok) {
        res.error = "T2.2 rewrite failed: " + rwRes.error;
        return res;
    }

    // 阶段 3: T2.1 原生零 JVM 重签名（完整 HAP Signing Block + fs-verity Merkle 树代码签名）
    SignHapRequest signReq;
    signReq.inputHapPath = rewrittenHap;
    signReq.outputHapPath = signedHap;
    signReq.keystoreFile = p12Path;
    signReq.keystorePwd = pwd;
    signReq.keyAlias = "appkey";
    signReq.keyPwd = pwd;
    signReq.appCertFile = appCer;
    signReq.profileFile = profP7b;
    signReq.signCode = true;
    SignHapResult signRes = SignHapLocal(signReq);
    res.signMs = signRes.elapsedMs;
    res.outputBytes = signRes.outputBytes;
    if (!signRes.ok) {
        res.error = "T2.1 sign-app failed: " + signRes.error;
        return res;
    }

    // 阶段 4: 原生 verify-app 闭环校验
    SignHapResult verRes = VerifyHapLocal(signedHap);
    res.verifyMs = verRes.elapsedMs;
    res.peakRssKB = QueryProcessPeakRssKB();
    if (!verRes.ok) {
        res.error = "T2.1 verify-app failed: " + verRes.error;
        return res;
    }

    res.ok = true;
    res.signedHapPath = signedHap;
    return res;
}

}  // namespace arkdock
