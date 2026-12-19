/**
 * [INPUT]: 依赖标准 C++17 (<cstdint>, <string>)
 * [OUTPUT]: 声明 HapRewriteOptions、HapRewriteResult、RewriteHapBundleName 与 ReadHapBundleName 接口
 * [POS]: poc/poc2-hap-resigner T2.2 核心模块，负责读取与重写 HAP 中的 bundleName 并自动剥离旧签名块
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC2_HAP_BUNDLE_REWRITER_H
#define ARKDOCK_POC2_HAP_BUNDLE_REWRITER_H

#include <cstdint>
#include <string>
#include <vector>

namespace arkdock {

struct HapRewriteOptions {
    std::string inputHapPath;
    std::string outputHapPath;
    std::string newBundleName;
    int64_t newVersionCode = 0;       // <= 0 表示保持原值
    std::string newVersionName;       // 空字符串表示保持原值
    bool allowAbcLengthMismatch = false;  // 默认严格校验：.abc 命中原包名且新旧包名不等长时报错拦截
};

struct HapRewriteResult {
    bool ok = false;
    std::string oldBundleName;
    std::string newBundleName;
    uint32_t entriesCopied = 0;
    uint32_t entriesRewritten = 0;
    uint64_t outputBytes = 0;
    int64_t elapsedMs = 0;
    std::string error;
    // 以下为增量诊断字段（追加在末尾保持 ABI 兼容）
    uint32_t abcPatchedFiles = 0;
    uint32_t abcPatchedHits = 0;
    uint32_t textPatchedFiles = 0;
    uint32_t textPatchedHits = 0;
    std::vector<std::string> unpatchedBinaryHits;  // 未能修补的二进制命中（如 .so 硬编码或非等长 .abc）
};

struct HapBasicInfo {
    bool ok = false;
    std::string bundleName;
    bool isDebugBuild = false;   // 来自 module.json app.debug（false 表示 release 产物）
    int64_t versionCode = 0;
    std::string versionName;
    std::string error;
};

HapRewriteResult RewriteHapBundleName(const HapRewriteOptions& opts);
HapBasicInfo ReadHapBasicInfo(const std::string& hapPath);
bool ReadHapBundleName(const std::string& hapPath, std::string& outBundleName, std::string& outError);

}  // namespace arkdock

#endif  // ARKDOCK_POC2_HAP_BUNDLE_REWRITER_H
