/**
 * [INPUT]: 依赖 hap_bundle_rewriter.h、zlib (inflate/deflate/crc32)、cJSON 与 POSIX/C++17 文件流
 * [OUTPUT]: 实现流式 ZIP 解析、读取 module.json 的 bundleName、原样拷贝 .so/.abc 载荷并剥离旧签名块
 * [POS]: core/hapsigner T2.2 核心实现，输出干净未签名 HAP 交由上游 ZipSigner 执行 4K 对齐与 fs-verity 签名
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "hap_bundle_rewriter.h"

#include "cJSON.h"
#include <zlib.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <vector>

namespace arkdock {
namespace {

constexpr uint32_t kSigLocalHeader = 0x04034b50;
constexpr uint32_t kSigCentralDir = 0x02014b50;
constexpr uint32_t kSigEndOfCentralDir = 0x06054b50;
constexpr uint16_t kMethodStore = 0;
constexpr uint16_t kMethodDeflate = 8;
constexpr size_t kStreamBufSize = 64 * 1024;

// ============================================================================
// 小端整数读写辅助
// ============================================================================

uint16_t ReadU16(const uint8_t* p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t ReadU32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

void WriteU16(uint8_t* p, uint16_t v) {
    p[0] = static_cast<uint8_t>(v & 0xff);
    p[1] = static_cast<uint8_t>((v >> 8) & 0xff);
}

void WriteU32(uint8_t* p, uint32_t v) {
    p[0] = static_cast<uint8_t>(v & 0xff);
    p[1] = static_cast<uint8_t>((v >> 8) & 0xff);
    p[2] = static_cast<uint8_t>((v >> 16) & 0xff);
    p[3] = static_cast<uint8_t>((v >> 24) & 0xff);
}

// ============================================================================
// Raw DEFLATE 编解码（仅用于改写极小的 module.json / pack.info）
// ============================================================================

bool RawInflate(const std::vector<uint8_t>& comp, size_t expectedUncompSize, std::vector<uint8_t>& out) {
    z_stream zs {};
    if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) return false;
    zs.next_in = const_cast<Bytef*>(comp.data());
    zs.avail_in = static_cast<uInt>(comp.size());

    out.clear();
    out.reserve(expectedUncompSize > 0 ? expectedUncompSize : comp.size() * 2);
    uint8_t chunk[16384];
    int rc = Z_OK;
    while (rc != Z_STREAM_END) {
        zs.next_out = chunk;
        zs.avail_out = sizeof(chunk);
        rc = inflate(&zs, Z_NO_FLUSH);
        if (rc != Z_OK && rc != Z_STREAM_END) {
            inflateEnd(&zs);
            return false;
        }
        size_t produced = sizeof(chunk) - zs.avail_out;
        out.insert(out.end(), chunk, chunk + produced);
    }
    inflateEnd(&zs);
    return true;
}

bool RawDeflate(const std::vector<uint8_t>& raw, std::vector<uint8_t>& out) {
    z_stream zs {};
    if (deflateInit2(&zs, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
        return false;
    }
    zs.next_in = const_cast<Bytef*>(raw.data());
    zs.avail_in = static_cast<uInt>(raw.size());

    out.clear();
    out.reserve(raw.size());
    uint8_t chunk[16384];
    int rc = Z_OK;
    while (rc != Z_STREAM_END) {
        zs.next_out = chunk;
        zs.avail_out = sizeof(chunk);
        rc = deflate(&zs, Z_FINISH);
        if (rc != Z_OK && rc != Z_STREAM_END) {
            deflateEnd(&zs);
            return false;
        }
        size_t produced = sizeof(chunk) - zs.avail_out;
        out.insert(out.end(), chunk, chunk + produced);
    }
    deflateEnd(&zs);
    return true;
}

// ============================================================================
// Panda .abc 等长包名原地修补与 Adler-32 校验和重算
// ============================================================================

bool EndsWithIgnoreCase(const std::string& s, const char* suffix) {
    const size_t slen = std::strlen(suffix);
    if (s.size() < slen) return false;
    const size_t off = s.size() - slen;
    for (size_t i = 0; i < slen; ++i) {
        char a = s[off + i];
        char b = suffix[i];
        if (a >= 'A' && a <= 'Z') a = static_cast<char>(a - 'A' + 'a');
        if (b >= 'A' && b <= 'Z') b = static_cast<char>(b - 'A' + 'a');
        if (a != b) return false;
    }
    return true;
}

bool IsTextMetadataEntry(const std::string& filename) {
    return EndsWithIgnoreCase(filename, ".json") ||
           EndsWithIgnoreCase(filename, ".json5") ||
           EndsWithIgnoreCase(filename, ".xml") ||
           EndsWithIgnoreCase(filename, ".txt") ||
           EndsWithIgnoreCase(filename, ".js") ||
           EndsWithIgnoreCase(filename, ".html") ||
           EndsWithIgnoreCase(filename, ".plist") ||
           EndsWithIgnoreCase(filename, ".yaml") ||
           EndsWithIgnoreCase(filename, ".yml") ||
           EndsWithIgnoreCase(filename, ".cfg") ||
           EndsWithIgnoreCase(filename, ".conf");
}

bool IsValidHarmonyBundleName(const std::string& s, std::string& outErr) {
    if (s.size() < 7 || s.size() > 128) {
        outErr = "invalid bundleName length (must be 7..128 bytes): '" + s + "'";
        return false;
    }
    auto isAlpha = [](unsigned char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
    };
    auto isAlnumOrUnder = [&](unsigned char c) {
        return isAlpha(c) || (c >= '0' && c <= '9') || c == '_';
    };
    if (!isAlpha(static_cast<unsigned char>(s[0]))) {
        outErr = "invalid bundleName (must start with ASCII letter): '" + s + "'";
        return false;
    }
    int segments = 1;
    size_t segLen = 0;
    for (size_t i = 0; i < s.size(); ++i) {
        unsigned char c = static_cast<unsigned char>(s[i]);
        if (c == '.') {
            if (segLen == 0) {
                outErr = "invalid bundleName (empty segment): '" + s + "'";
                return false;
            }
            ++segments;
            segLen = 0;
        } else if (isAlnumOrUnder(c)) {
            ++segLen;
        } else {
            outErr = "invalid bundleName (illegal character): '" + s + "'";
            return false;
        }
    }
    if (segLen == 0 || segments < 2) {
        outErr = "invalid bundleName (must contain at least two non-empty segments): '" + s + "'";
        return false;
    }
    return true;
}

std::string DotsToSlashes(const std::string& s) {
    std::string out = s;
    std::replace(out.begin(), out.end(), '.', '/');
    return out;
}

bool ShouldAuditBinaryEntry(const std::string& filename) {
    return EndsWithIgnoreCase(filename, ".so") ||
           filename == "resources.index" ||
           EndsWithIgnoreCase(filename, ".bin") ||
           EndsWithIgnoreCase(filename, ".dex") ||
           EndsWithIgnoreCase(filename, ".dat");
}

size_t CountByteHits(const uint8_t* data, size_t len, const std::string& needle) {
    const size_t n = needle.size();
    if (n == 0 || len < n) return 0;
    size_t hits = 0;
    size_t pos = 0;
    while (pos + n <= len) {
        if (std::memcmp(data + pos, needle.data(), n) == 0) {
            ++hits;
            pos += n;
        } else {
            ++pos;
        }
    }
    return hits;
}

std::string ReplaceAllLiteral(const std::string& input,
                              const std::string& oldStr,
                              const std::string& newStr,
                              size_t& outHits) {
    outHits = 0;
    if (oldStr.empty() || oldStr == newStr) return input;
    std::string out;
    out.reserve(input.size());
    size_t pos = 0;
    while (pos < input.size()) {
        size_t found = input.find(oldStr, pos);
        if (found == std::string::npos) {
            out.append(input, pos, input.size() - pos);
            break;
        }
        out.append(input, pos, found - pos);
        out.append(newStr);
        ++outHits;
        pos = found + oldStr.size();
    }
    return out;
}

size_t ReplaceSameLengthBytes(std::vector<uint8_t>& buf,
                              const std::string& oldStr,
                              const std::string& newStr) {
    if (oldStr.empty() || oldStr == newStr || oldStr.size() != newStr.size()) {
        return 0;
    }
    const size_t n = oldStr.size();
    if (buf.size() < n) return 0;
    size_t hits = 0;
    size_t pos = 0;
    while (pos + n <= buf.size()) {
        if (std::memcmp(buf.data() + pos, oldStr.data(), n) == 0) {
            std::memcpy(buf.data() + pos, newStr.data(), n);
            ++hits;
            pos += n;
        } else {
            ++pos;
        }
    }
    return hits;
}

size_t PatchPandaAbcSameLength(std::vector<uint8_t>& buf,
                               const std::string& oldBundle,
                               const std::string& newBundle) {
    if (oldBundle.empty() || oldBundle == newBundle || oldBundle.size() != newBundle.size()) {
        return 0;
    }
    size_t hits = ReplaceSameLengthBytes(buf, oldBundle, newBundle);
    const std::string oldSlash = DotsToSlashes(oldBundle);
    const std::string newSlash = DotsToSlashes(newBundle);
    if (oldSlash != oldBundle) {
        hits += ReplaceSameLengthBytes(buf, oldSlash, newSlash);
    }
    if (hits > 0 && buf.size() >= 12) {
        static const uint8_t kPandaMagic[8] = {'P', 'A', 'N', 'D', 'A', 0, 0, 0};
        if (std::memcmp(buf.data(), kPandaMagic, 8) == 0) {
            uLong ck = adler32(1L, buf.data() + 12, static_cast<uInt>(buf.size() - 12));
            WriteU32(buf.data() + 8, static_cast<uint32_t>(ck));
        }
    }
    return hits;
}

// ============================================================================
// ZIP 中央目录解析与 JSON 改写
// ============================================================================

struct ZipCdEntry {
    uint16_t versionMade = 20;
    uint16_t versionNeeded = 20;
    uint16_t flags = 0;
    uint16_t method = 0;
    uint16_t modTime = 0;
    uint16_t modDate = 0;
    uint32_t crc = 0;
    uint32_t compSize = 0;
    uint32_t uncompSize = 0;
    uint16_t diskStart = 0;
    uint16_t intAttr = 0;
    uint32_t extAttr = 0;
    uint32_t localHeaderOffset = 0;
    std::string filename;
    std::vector<uint8_t> cdExtra;
    std::vector<uint8_t> comment;
};

bool ParseCentralDirectory(std::ifstream& in, uint64_t fileSize, std::vector<ZipCdEntry>& entries, std::string& err) {
    if (fileSize < 22) {
        err = "input HAP too small to contain ZIP EOCD";
        return false;
    }
    size_t searchLen = static_cast<size_t>(std::min<uint64_t>(fileSize, 65557));
    std::vector<uint8_t> tail(searchLen);
    in.seekg(static_cast<std::streamoff>(fileSize - searchLen), std::ios::beg);
    in.read(reinterpret_cast<char*>(tail.data()), static_cast<std::streamsize>(searchLen));
    if (!in) {
        err = "failed to read ZIP tail for EOCD";
        return false;
    }

    int64_t eocdRel = -1;
    for (int64_t i = static_cast<int64_t>(searchLen) - 22; i >= 0; --i) {
        if (ReadU32(tail.data() + i) == kSigEndOfCentralDir) {
            uint16_t commentLen = ReadU16(tail.data() + i + 20);
            if (static_cast<size_t>(i) + 22 + commentLen == searchLen) {
                eocdRel = i;
                break;
            }
        }
    }
    if (eocdRel < 0) {
        err = "ZIP EOCD signature not found";
        return false;
    }

    const uint8_t* eocd = tail.data() + eocdRel;
    uint16_t entryCount = ReadU16(eocd + 10);
    uint32_t cdSize = ReadU32(eocd + 12);
    uint32_t cdOffset = ReadU32(eocd + 16);
    if (entryCount == 0xffff || cdSize == 0xffffffffu || cdOffset == 0xffffffffu) {
        err = "Zip64 HAP not yet supported in rewriter";
        return false;
    }
    if (static_cast<uint64_t>(cdOffset) + cdSize > fileSize) {
        err = "ZIP central directory out of bounds";
        return false;
    }

    std::vector<uint8_t> cdBuf(cdSize);
    in.seekg(static_cast<std::streamoff>(cdOffset), std::ios::beg);
    in.read(reinterpret_cast<char*>(cdBuf.data()), static_cast<std::streamsize>(cdSize));
    if (!in) {
        err = "failed to read ZIP central directory";
        return false;
    }

    entries.clear();
    entries.reserve(entryCount);
    size_t pos = 0;
    for (uint16_t idx = 0; idx < entryCount; ++idx) {
        if (pos + 46 > cdSize || ReadU32(cdBuf.data() + pos) != kSigCentralDir) {
            err = "invalid central directory header";
            return false;
        }
        const uint8_t* p = cdBuf.data() + pos;
        ZipCdEntry e;
        e.versionMade = ReadU16(p + 4);
        e.versionNeeded = ReadU16(p + 6);
        e.flags = ReadU16(p + 8);
        e.method = ReadU16(p + 10);
        e.modTime = ReadU16(p + 12);
        e.modDate = ReadU16(p + 14);
        e.crc = ReadU32(p + 16);
        e.compSize = ReadU32(p + 20);
        e.uncompSize = ReadU32(p + 24);
        uint16_t fnLen = ReadU16(p + 28);
        uint16_t exLen = ReadU16(p + 30);
        uint16_t cmLen = ReadU16(p + 32);
        e.diskStart = ReadU16(p + 34);
        e.intAttr = ReadU16(p + 36);
        e.extAttr = ReadU32(p + 38);
        e.localHeaderOffset = ReadU32(p + 42);
        pos += 46;
        if (pos + fnLen + exLen + cmLen > cdSize) {
            err = "central directory entry truncated";
            return false;
        }
        e.filename.assign(reinterpret_cast<const char*>(cdBuf.data() + pos), fnLen);
        pos += fnLen;
        e.cdExtra.assign(cdBuf.data() + pos, cdBuf.data() + pos + exLen);
        pos += exLen;
        e.comment.assign(cdBuf.data() + pos, cdBuf.data() + pos + cmLen);
        pos += cmLen;
        entries.push_back(std::move(e));
    }
    return true;
}

void ReplaceAllInCJsonStrings(cJSON* node, const std::string& oldStr, const std::string& newStr) {
    if (node == nullptr || oldStr.empty() || oldStr == newStr) return;
    if (cJSON_IsString(node) && node->valuestring != nullptr) {
        size_t hits = 0;
        std::string updated = ReplaceAllLiteral(node->valuestring, oldStr, newStr, hits);
        if (hits > 0) {
            cJSON_SetValuestring(node, updated.c_str());
        }
        return;
    }
    if (cJSON_IsArray(node) || cJSON_IsObject(node)) {
        for (cJSON* child = node->child; child != nullptr; child = child->next) {
            ReplaceAllInCJsonStrings(child, oldStr, newStr);
        }
    }
}

bool RewriteModuleJson(
    const std::string& rawJson,
    const HapRewriteOptions& opts,
    std::string& outJson,
    std::string& outOldBundleName,
    std::string& err
) {
    cJSON* root = cJSON_ParseWithLength(rawJson.data(), rawJson.size());
    if (root == nullptr) {
        err = "parse module.json failed";
        return false;
    }
    cJSON* appObj = cJSON_GetObjectItemCaseSensitive(root, "app");
    if (appObj == nullptr || !cJSON_IsObject(appObj)) {
        cJSON_Delete(root);
        err = "module.json missing app object";
        return false;
    }
    cJSON* bnNode = cJSON_GetObjectItemCaseSensitive(appObj, "bundleName");
    if (bnNode != nullptr && cJSON_IsString(bnNode) && bnNode->valuestring != nullptr) {
        outOldBundleName = bnNode->valuestring;
    }
    cJSON_DeleteItemFromObjectCaseSensitive(appObj, "bundleName");
    cJSON_AddStringToObject(appObj, "bundleName", opts.newBundleName.c_str());

    if (opts.newVersionCode > 0) {
        cJSON_DeleteItemFromObjectCaseSensitive(appObj, "versionCode");
        cJSON_AddNumberToObject(appObj, "versionCode", static_cast<double>(opts.newVersionCode));
    }
    if (!opts.newVersionName.empty()) {
        cJSON_DeleteItemFromObjectCaseSensitive(appObj, "versionName");
        cJSON_AddStringToObject(appObj, "versionName", opts.newVersionName.c_str());
    }

    // 深度替换 module 对象中所有引用原包名的字符串（覆盖 dependencies、proxyData URI、definePermissions、
    // requestPermissions、abilities/extensionAbilities skills URI、metadata 等）
    cJSON* modObj = cJSON_GetObjectItemCaseSensitive(root, "module");
    if (modObj != nullptr && !outOldBundleName.empty() && outOldBundleName != opts.newBundleName) {
        ReplaceAllInCJsonStrings(modObj, outOldBundleName, opts.newBundleName);
    }

    char* printed = cJSON_PrintUnformatted(root);
    cJSON_Delete(root);
    if (printed == nullptr) {
        err = "serialize module.json failed";
        return false;
    }
    outJson.assign(printed);
    cJSON_free(printed);
    return true;
}

bool RewritePackInfoJson(const std::string& rawJson,
                         const HapRewriteOptions& opts,
                         const std::string& oldBundleName,
                         std::string& outJson) {
    cJSON* root = cJSON_ParseWithLength(rawJson.data(), rawJson.size());
    if (root == nullptr) return false;

    cJSON* summary = cJSON_GetObjectItemCaseSensitive(root, "summary");
    cJSON* app = (summary != nullptr) ? cJSON_GetObjectItemCaseSensitive(summary, "app") : nullptr;
    if (app != nullptr && cJSON_IsObject(app)) {
        cJSON_DeleteItemFromObjectCaseSensitive(app, "bundleName");
        cJSON_AddStringToObject(app, "bundleName", opts.newBundleName.c_str());
        cJSON* ver = cJSON_GetObjectItemCaseSensitive(app, "version");
        if (ver != nullptr && cJSON_IsObject(ver)) {
            if (opts.newVersionCode > 0) {
                cJSON_DeleteItemFromObjectCaseSensitive(ver, "code");
                cJSON_AddNumberToObject(ver, "code", static_cast<double>(opts.newVersionCode));
            }
            if (!opts.newVersionName.empty()) {
                cJSON_DeleteItemFromObjectCaseSensitive(ver, "name");
                cJSON_AddStringToObject(ver, "name", opts.newVersionName.c_str());
            }
        }
    }
    if (!oldBundleName.empty() && oldBundleName != opts.newBundleName) {
        ReplaceAllInCJsonStrings(root, oldBundleName, opts.newBundleName);
    }

    char* printed = cJSON_PrintUnformatted(root);
    cJSON_Delete(root);
    if (printed == nullptr) return false;
    outJson.assign(printed);
    cJSON_free(printed);
    return true;
}

}  // namespace

// ============================================================================
// 公开入口：RewriteHapBundleName
// ============================================================================

HapRewriteResult RewriteHapBundleName(const HapRewriteOptions& opts) {
    auto startTs = std::chrono::steady_clock::now();
    HapRewriteResult result;
    result.newBundleName = opts.newBundleName;

    if (opts.inputHapPath.empty() || opts.outputHapPath.empty() || opts.newBundleName.empty()) {
        result.error = "inputHapPath, outputHapPath and newBundleName are required";
        return result;
    }
    if (!IsValidHarmonyBundleName(opts.newBundleName, result.error)) {
        return result;
    }

    std::ifstream in(opts.inputHapPath, std::ios::binary | std::ios::ate);
    if (!in.is_open()) {
        result.error = "cannot open input HAP: " + opts.inputHapPath;
        return result;
    }
    uint64_t fileSize = static_cast<uint64_t>(in.tellg());

    std::vector<ZipCdEntry> entries;
    if (!ParseCentralDirectory(in, fileSize, entries, result.error)) {
        return result;
    }

    std::ofstream out(opts.outputHapPath, std::ios::binary | std::ios::trunc);
    if (!out.is_open()) {
        result.error = "cannot create output HAP: " + opts.outputHapPath;
        return result;
    }

    std::vector<uint8_t> streamBuf(kStreamBufSize);
    std::vector<ZipCdEntry> outEntries;
    outEntries.reserve(entries.size());
    uint64_t curOffset = 0;
    bool foundModuleJson = false;

    // 预先读取原包名，以便当 .abc 条目排在 module.json 之前时也能执行等长原地修补
    const HapBasicInfo preInfo = ReadHapBasicInfo(opts.inputHapPath);
    const std::string origBundleForAbc = preInfo.ok ? preInfo.bundleName : std::string();
    const std::string origSlashForAbc = DotsToSlashes(origBundleForAbc);
    const bool canPatchAbcSameLength = !origBundleForAbc.empty() &&
                                       !opts.newBundleName.empty() &&
                                       origBundleForAbc != opts.newBundleName &&
                                       origBundleForAbc.size() == opts.newBundleName.size();
    std::vector<std::string> abcMismatchItems;

    for (const ZipCdEntry& src : entries) {
        // 剥离旧签名产物附带的 .pages.info，交由后续签名重新生成干净结构
        if (src.filename == ".pages.info") {
            continue;
        }

        uint8_t lfh[30] = {0};
        in.seekg(static_cast<std::streamoff>(src.localHeaderOffset), std::ios::beg);
        in.read(reinterpret_cast<char*>(lfh), 30);
        const auto lfhRead = in.gcount();
        const uint32_t lfhSig = ReadU32(lfh);
        if (!in || lfhRead != 30 || lfhSig != kSigLocalHeader) {
            out.close();
            std::remove(opts.outputHapPath.c_str());
            char detail[160] = {0};
            if (!in || lfhRead != 30) {
                std::snprintf(detail, sizeof(detail),
                              " [read failed at offset=%u, gcount=%lld, fileSize=%llu]",
                              src.localHeaderOffset,
                              static_cast<long long>(lfhRead),
                              static_cast<unsigned long long>(fileSize));
            } else if (lfhSig == 0u) {
                std::snprintf(detail, sizeof(detail),
                              " [zero-filled/corrupted at offset=%u, got=0x00000000, fileSize=%llu]",
                              src.localHeaderOffset,
                              static_cast<unsigned long long>(fileSize));
            } else {
                std::snprintf(detail, sizeof(detail),
                              " [got=0x%08x at offset=%u, fileSize=%llu]",
                              lfhSig,
                              src.localHeaderOffset,
                              static_cast<unsigned long long>(fileSize));
            }
            result.error = "invalid local file header for entry: " + src.filename + detail;
            return result;
        }
        uint16_t lfhFnLen = ReadU16(lfh + 26);
        uint16_t lfhExLen = ReadU16(lfh + 28);
        uint64_t dataStart = static_cast<uint64_t>(src.localHeaderOffset) + 30 + lfhFnLen + lfhExLen;
        if (dataStart + src.compSize > fileSize) {
            result.error = "entry data truncated: " + src.filename;
            return result;
        }

        ZipCdEntry dst = src;
        dst.flags = static_cast<uint16_t>(src.flags & ~0x0008u);  // 清除 data descriptor 标记，直接写入精确 crc/size
        dst.cdExtra.clear();
        dst.localHeaderOffset = static_cast<uint32_t>(curOffset);

        const bool isModuleJson = (src.filename == "module.json");
        const bool isPackInfo = (src.filename == "pack.info");
        const bool isAbc = EndsWithIgnoreCase(src.filename, ".abc");
        const bool isRenaming = !origBundleForAbc.empty() && origBundleForAbc != opts.newBundleName;
        const bool isTextMeta = !isModuleJson && !isPackInfo && isRenaming &&
                                IsTextMetadataEntry(src.filename) &&
                                src.uncompSize <= 8u * 1024u * 1024u;
        const bool shouldInspectEntry = isModuleJson || isPackInfo || (isAbc && isRenaming) || isTextMeta;

        bool didRewrite = false;
        if (shouldInspectEntry) {
            std::vector<uint8_t> compData(src.compSize);
            if (src.compSize > 0) {
                in.seekg(static_cast<std::streamoff>(dataStart), std::ios::beg);
                in.read(reinterpret_cast<char*>(compData.data()), static_cast<std::streamsize>(src.compSize));
                if (!in || static_cast<uint64_t>(in.gcount()) != src.compSize) {
                    out.close();
                    std::remove(opts.outputHapPath.c_str());
                    result.error = "read input HAP failed at entry: " + src.filename;
                    return result;
                }
            }
            std::vector<uint8_t> plainData;
            if (src.method == kMethodStore) {
                plainData = std::move(compData);
            } else if (src.method == kMethodDeflate) {
                if (!RawInflate(compData, src.uncompSize, plainData)) {
                    result.error = "inflate failed for: " + src.filename;
                    return result;
                }
            } else {
                result.error = "unsupported compression method for: " + src.filename;
                return result;
            }

            std::vector<uint8_t> newPlain;
            if (isAbc) {
                if (canPatchAbcSameLength) {
                    const size_t hits = PatchPandaAbcSameLength(plainData, origBundleForAbc, opts.newBundleName);
                    if (hits > 0) {
                        ++result.abcPatchedFiles;
                        result.abcPatchedHits += static_cast<uint32_t>(hits);
                        newPlain = std::move(plainData);
                        didRewrite = true;
                    }
                } else {
                    size_t hits = CountByteHits(plainData.data(), plainData.size(), origBundleForAbc);
                    if (origSlashForAbc != origBundleForAbc) {
                        hits += CountByteHits(plainData.data(), plainData.size(), origSlashForAbc);
                    }
                    if (hits > 0) {
                        std::string item = src.filename + " (" + std::to_string(hits) + " hits, abc length mismatch)";
                        result.unpatchedBinaryHits.push_back(item);
                        abcMismatchItems.push_back(std::move(item));
                    }
                }
            } else if (isTextMeta) {
                std::string rawText(reinterpret_cast<const char*>(plainData.data()), plainData.size());
                size_t hits = 0;
                std::string updatedText = ReplaceAllLiteral(rawText, origBundleForAbc, opts.newBundleName, hits);
                if (hits > 0) {
                    ++result.textPatchedFiles;
                    result.textPatchedHits += static_cast<uint32_t>(hits);
                    newPlain.assign(updatedText.begin(), updatedText.end());
                    didRewrite = true;
                }
            } else {
                std::string rawText(reinterpret_cast<const char*>(plainData.data()), plainData.size());
                std::string updatedText;
                if (isModuleJson) {
                    foundModuleJson = true;
                    if (!RewriteModuleJson(rawText, opts, updatedText, result.oldBundleName, result.error)) {
                        return result;
                    }
                } else {
                    if (!RewritePackInfoJson(rawText, opts, origBundleForAbc, updatedText)) {
                        updatedText = rawText;
                    }
                }
                newPlain.assign(updatedText.begin(), updatedText.end());
                didRewrite = true;
            }

            if (didRewrite) {
                std::vector<uint8_t> newComp;
                if (src.method == kMethodDeflate) {
                    if (!RawDeflate(newPlain, newComp)) {
                        result.error = "deflate failed for: " + src.filename;
                        return result;
                    }
                } else {
                    newComp = newPlain;
                }

                dst.crc = static_cast<uint32_t>(crc32(0L, newPlain.data(), static_cast<uInt>(newPlain.size())));
                dst.uncompSize = static_cast<uint32_t>(newPlain.size());
                dst.compSize = static_cast<uint32_t>(newComp.size());

                uint8_t outLfh[30] = {0};
                WriteU32(outLfh + 0, kSigLocalHeader);
                WriteU16(outLfh + 4, dst.versionNeeded);
                WriteU16(outLfh + 6, dst.flags);
                WriteU16(outLfh + 8, dst.method);
                WriteU16(outLfh + 10, dst.modTime);
                WriteU16(outLfh + 12, dst.modDate);
                WriteU32(outLfh + 14, dst.crc);
                WriteU32(outLfh + 18, dst.compSize);
                WriteU32(outLfh + 22, dst.uncompSize);
                WriteU16(outLfh + 26, static_cast<uint16_t>(dst.filename.size()));
                WriteU16(outLfh + 28, 0);

                out.write(reinterpret_cast<const char*>(outLfh), 30);
                out.write(dst.filename.data(), static_cast<std::streamsize>(dst.filename.size()));
                if (!newComp.empty()) {
                    out.write(reinterpret_cast<const char*>(newComp.data()), static_cast<std::streamsize>(newComp.size()));
                }
                curOffset += 30 + dst.filename.size() + newComp.size();
                ++result.entriesRewritten;
            }
        }

        if (!didRewrite) {
            // 其余全部条目（含 .so / 未命中文本与资源）零重压缩原样流式拷贝，并对 .so/resources.index 做只读审计
            uint8_t outLfh[30] = {0};
            WriteU32(outLfh + 0, kSigLocalHeader);
            WriteU16(outLfh + 4, dst.versionNeeded);
            WriteU16(outLfh + 6, dst.flags);
            WriteU16(outLfh + 8, dst.method);
            WriteU16(outLfh + 10, dst.modTime);
            WriteU16(outLfh + 12, dst.modDate);
            WriteU32(outLfh + 14, dst.crc);
            WriteU32(outLfh + 18, dst.compSize);
            WriteU32(outLfh + 22, dst.uncompSize);
            WriteU16(outLfh + 26, static_cast<uint16_t>(dst.filename.size()));
            WriteU16(outLfh + 28, 0);

            out.write(reinterpret_cast<const char*>(outLfh), 30);
            out.write(dst.filename.data(), static_cast<std::streamsize>(dst.filename.size()));

            const bool auditStore = isRenaming && src.method == kMethodStore && ShouldAuditBinaryEntry(src.filename);
            std::vector<uint8_t> overlap;
            size_t binaryHits = 0;
            const size_t needleLen = origBundleForAbc.size();

            in.seekg(static_cast<std::streamoff>(dataStart), std::ios::beg);
            uint64_t remaining = dst.compSize;
            while (remaining > 0) {
                size_t toRead = static_cast<size_t>(std::min<uint64_t>(remaining, streamBuf.size()));
                in.read(reinterpret_cast<char*>(streamBuf.data()), static_cast<std::streamsize>(toRead));
                if (!in || static_cast<size_t>(in.gcount()) != toRead) {
                    out.close();
                    std::remove(opts.outputHapPath.c_str());
                    result.error = "read input HAP failed at entry: " + src.filename;
                    return result;
                }
                out.write(reinterpret_cast<const char*>(streamBuf.data()), static_cast<std::streamsize>(toRead));
                if (auditStore && needleLen > 0) {
                    std::vector<uint8_t> scanBuf;
                    scanBuf.reserve(overlap.size() + toRead);
                    scanBuf.insert(scanBuf.end(), overlap.begin(), overlap.end());
                    scanBuf.insert(scanBuf.end(), streamBuf.data(), streamBuf.data() + toRead);
                    binaryHits += CountByteHits(scanBuf.data(), scanBuf.size(), origBundleForAbc);
                    if (needleLen > 1) {
                        const size_t keep = std::min(needleLen - 1, scanBuf.size());
                        overlap.assign(scanBuf.end() - static_cast<std::ptrdiff_t>(keep), scanBuf.end());
                    }
                }
                remaining -= toRead;
            }
            if (auditStore && binaryHits > 0) {
                result.unpatchedBinaryHits.push_back(
                    src.filename + " (" + std::to_string(binaryHits) + " hits, native/binary)");
            }
            curOffset += 30 + dst.filename.size() + dst.compSize;
            ++result.entriesCopied;
        }

        if (!out) {
            result.error = "write output HAP failed at entry: " + src.filename;
            return result;
        }
        outEntries.push_back(std::move(dst));
    }

    if (!foundModuleJson) {
        out.close();
        std::remove(opts.outputHapPath.c_str());
        result.error = "module.json not found in HAP";
        return result;
    }

    if (!opts.allowAbcLengthMismatch && !abcMismatchItems.empty()) {
        out.close();
        std::remove(opts.outputHapPath.c_str());
        std::string joined;
        for (size_t i = 0; i < abcMismatchItems.size(); ++i) {
            if (i > 0) joined += ", ";
            joined += abcMismatchItems[i];
        }
        result.error =
            "abc bundleName length mismatch: old='" + origBundleForAbc + "' (" +
            std::to_string(origBundleForAbc.size()) + " bytes) != new='" + opts.newBundleName + "' (" +
            std::to_string(opts.newBundleName.size()) + " bytes); unpatched: " + joined +
            "; use a " + std::to_string(origBundleForAbc.size()) +
            "-byte bundleName or pass --allow-abc-mismatch";
        return result;
    }

    // 写入干净的 Central Directory 与 EOCD（彻底剥离旧 HAP Signing Block）
    uint64_t cdStartOffset = curOffset;
    uint64_t cdBytes = 0;
    for (const ZipCdEntry& e : outEntries) {
        uint8_t cd[46] = {0};
        WriteU32(cd + 0, kSigCentralDir);
        WriteU16(cd + 4, e.versionMade);
        WriteU16(cd + 6, e.versionNeeded);
        WriteU16(cd + 8, e.flags);
        WriteU16(cd + 10, e.method);
        WriteU16(cd + 12, e.modTime);
        WriteU16(cd + 14, e.modDate);
        WriteU32(cd + 16, e.crc);
        WriteU32(cd + 20, e.compSize);
        WriteU32(cd + 24, e.uncompSize);
        WriteU16(cd + 28, static_cast<uint16_t>(e.filename.size()));
        WriteU16(cd + 30, 0);
        WriteU16(cd + 32, static_cast<uint16_t>(e.comment.size()));
        WriteU16(cd + 34, e.diskStart);
        WriteU16(cd + 36, e.intAttr);
        WriteU32(cd + 38, e.extAttr);
        WriteU32(cd + 42, e.localHeaderOffset);

        out.write(reinterpret_cast<const char*>(cd), 46);
        out.write(e.filename.data(), static_cast<std::streamsize>(e.filename.size()));
        if (!e.comment.empty()) {
            out.write(reinterpret_cast<const char*>(e.comment.data()), static_cast<std::streamsize>(e.comment.size()));
        }
        cdBytes += 46 + e.filename.size() + e.comment.size();
    }

    uint8_t eocd[22] = {0};
    WriteU32(eocd + 0, kSigEndOfCentralDir);
    WriteU16(eocd + 4, 0);
    WriteU16(eocd + 6, 0);
    WriteU16(eocd + 8, static_cast<uint16_t>(outEntries.size()));
    WriteU16(eocd + 10, static_cast<uint16_t>(outEntries.size()));
    WriteU32(eocd + 12, static_cast<uint32_t>(cdBytes));
    WriteU32(eocd + 16, static_cast<uint32_t>(cdStartOffset));
    WriteU16(eocd + 20, 0);
    out.write(reinterpret_cast<const char*>(eocd), 22);
    out.flush();

    if (!out) {
        result.error = "failed to finalize ZIP central directory / EOCD";
        return result;
    }

    result.ok = true;
    result.outputBytes = cdStartOffset + cdBytes + 22;
    result.elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - startTs).count();
    return result;
}

HapBasicInfo ReadHapBasicInfo(const std::string& hapPath) {
    HapBasicInfo info;
    if (hapPath.empty()) {
        info.error = "hapPath is empty";
        return info;
    }

    std::ifstream in(hapPath, std::ios::binary | std::ios::ate);
    if (!in.is_open()) {
        info.error = "cannot open HAP: " + hapPath;
        return info;
    }
    uint64_t fileSize = static_cast<uint64_t>(in.tellg());

    std::vector<ZipCdEntry> entries;
    if (!ParseCentralDirectory(in, fileSize, entries, info.error)) {
        return info;
    }

    for (const ZipCdEntry& src : entries) {
        if (src.filename != "module.json") continue;
        uint8_t lfh[30] = {0};
        in.seekg(static_cast<std::streamoff>(src.localHeaderOffset), std::ios::beg);
        in.read(reinterpret_cast<char*>(lfh), 30);
        if (!in || ReadU32(lfh) != kSigLocalHeader) {
            info.error = "invalid local file header for module.json";
            return info;
        }
        uint16_t lfhFnLen = ReadU16(lfh + 26);
        uint16_t lfhExLen = ReadU16(lfh + 28);
        uint64_t dataStart = static_cast<uint64_t>(src.localHeaderOffset) + 30 + lfhFnLen + lfhExLen;
        if (dataStart + src.compSize > fileSize) {
            info.error = "module.json entry truncated";
            return info;
        }

        std::vector<uint8_t> compData(src.compSize);
        if (src.compSize > 0) {
            in.seekg(static_cast<std::streamoff>(dataStart), std::ios::beg);
            in.read(reinterpret_cast<char*>(compData.data()), static_cast<std::streamsize>(src.compSize));
        }
        std::vector<uint8_t> plainData;
        if (src.method == kMethodStore) {
            plainData = std::move(compData);
        } else if (src.method == kMethodDeflate) {
            if (!RawInflate(compData, src.uncompSize, plainData)) {
                info.error = "inflate failed for module.json";
                return info;
            }
        } else {
            info.error = "unsupported compression method for module.json";
            return info;
        }

        cJSON* root = cJSON_ParseWithLength(reinterpret_cast<const char*>(plainData.data()), plainData.size());
        if (root == nullptr) {
            info.error = "parse module.json failed";
            return info;
        }
        const cJSON* appObj = cJSON_GetObjectItemCaseSensitive(root, "app");
        if (appObj != nullptr && cJSON_IsObject(appObj)) {
            const cJSON* bnNode = cJSON_GetObjectItemCaseSensitive(appObj, "bundleName");
            if (bnNode != nullptr && cJSON_IsString(bnNode) && bnNode->valuestring != nullptr) {
                info.bundleName = bnNode->valuestring;
            }
            const cJSON* dbgNode = cJSON_GetObjectItemCaseSensitive(appObj, "debug");
            if (dbgNode != nullptr && cJSON_IsBool(dbgNode)) {
                info.isDebugBuild = cJSON_IsTrue(dbgNode) != 0;
            }
            const cJSON* vcNode = cJSON_GetObjectItemCaseSensitive(appObj, "versionCode");
            if (vcNode != nullptr && cJSON_IsNumber(vcNode)) {
                info.versionCode = static_cast<int64_t>(vcNode->valuedouble);
            }
            const cJSON* vnNode = cJSON_GetObjectItemCaseSensitive(appObj, "versionName");
            if (vnNode != nullptr && cJSON_IsString(vnNode) && vnNode->valuestring != nullptr) {
                info.versionName = vnNode->valuestring;
            }
        }
        cJSON_Delete(root);

        if (info.bundleName.empty()) {
            info.error = "module.json missing app.bundleName";
            return info;
        }
        info.ok = true;
        return info;
    }

    info.error = "module.json not found in HAP";
    return info;
}

bool ReadHapBundleName(const std::string& hapPath, std::string& outBundleName, std::string& outError) {
    HapBasicInfo info = ReadHapBasicInfo(hapPath);
    outBundleName = info.bundleName;
    outError = info.error;
    return info.ok;
}

}  // namespace arkdock
