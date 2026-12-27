#include "arkdock/hap_inspector.hpp"
#include "hap_zip_internal.hpp"

#include <algorithm>
#include <fstream>
#include <unordered_set>
#include <vector>

namespace arkdock {
namespace {

using namespace detail;

std::vector<std::string> extractRequestPermissions(const std::string& jsonText) {
  std::vector<std::string> perms;
  const std::string key = "\"requestPermissions\"";
  auto kPos = jsonText.find(key);
  if (kPos == std::string::npos) return perms;
  auto arrStart = jsonText.find('[', kPos + key.size());
  if (arrStart == std::string::npos) return perms;

  int depth = 0;
  size_t arrEnd = arrStart;
  for (size_t i = arrStart; i < jsonText.size(); ++i) {
    if (jsonText[i] == '[') ++depth;
    else if (jsonText[i] == ']') {
      --depth;
      if (depth == 0) {
        arrEnd = i;
        break;
      }
    }
  }
  if (arrEnd <= arrStart) return perms;

  std::string block = jsonText.substr(arrStart, arrEnd - arrStart + 1);
  std::unordered_set<std::string> seen;
  size_t pos = 0;
  const std::string nameKey = "\"name\"";
  while ((pos = block.find(nameKey, pos)) != std::string::npos) {
    auto colon = block.find(':', pos + nameKey.size());
    if (colon == std::string::npos) break;
    auto q1 = block.find('"', colon + 1);
    if (q1 == std::string::npos) break;
    auto q2 = block.find('"', q1 + 1);
    if (q2 == std::string::npos) break;
    std::string perm = block.substr(q1 + 1, q2 - q1 - 1);
    if (perm.rfind("ohos.permission.", 0) == 0 && seen.insert(perm).second) {
      perms.push_back(std::move(perm));
    }
    pos = q2 + 1;
  }
  return perms;
}

void classifyPermissions(const std::vector<std::string>& reqPerms,
                         std::vector<std::string>& autoAcl,
                         std::vector<std::string>& restricted,
                         std::string& riskLevel) {
  static const std::unordered_set<std::string> kAutoAclSet = {
      "ohos.permission.FILE_ACCESS_PERSIST",
      "ohos.permission.READ_IMAGEVIDEO",
      "ohos.permission.WRITE_IMAGEVIDEO",
      "ohos.permission.READ_AUDIO",
      "ohos.permission.WRITE_AUDIO",
      "ohos.permission.READ_PASTEBOARD",
      "ohos.permission.SHORT_TERM_WRITE_IMAGEVIDEO",
      "ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY",
      "ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY",
      "ohos.permission.READ_WRITE_DESKTOP_DIRECTORY",
      "ohos.permission.SYSTEM_FLOAT_WINDOW",
      "ohos.permission.KERNEL_ATM_SELF_USE",
      "ohos.permission.ALLOW_BACKGROUND_AUDIO",
      "ohos.permission.PRIVACY_WINDOW",
      "ohos.permission.ACCESS_NEARLINK",
  };
  static const std::unordered_set<std::string> kRestrictedSet = {
      "ohos.permission.INSTALL_BUNDLE",
      "ohos.permission.MANAGE_MISSIONS",
      "ohos.permission.GET_BUNDLE_INFO_PRIVILEGED",
      "ohos.permission.RUNNING_STATE_OBSERVER",
      "ohos.permission.START_ABILITIES_FROM_BACKGROUND",
      "ohos.permission.CAPTURE_SCREEN",
      "ohos.permission.INPUT_MONITORING",
      "ohos.permission.MANAGE_LOCAL_ACCOUNTS",
      "ohos.permission.ACCESS_SCREEN_LOCK_INNER",
      "ohos.permission.INSTALL_SELF_BUNDLE",
      "ohos.permission.CLEAN_BACKGROUND_PROCESSES",
  };

  autoAcl.clear();
  restricted.clear();
  for (const auto& p : reqPerms) {
    if (kAutoAclSet.count(p)) {
      autoAcl.push_back(p);
    } else if (kRestrictedSet.count(p) ||
               p.find(".ENTERPRISE_") != std::string::npos ||
               p.find("_PRIVILEGED") != std::string::npos ||
               p.find(".MANAGE_SECURE_") != std::string::npos) {
      restricted.push_back(p);
    }
  }
  if (!restricted.empty()) {
    riskLevel = "restricted";
  } else if (!autoAcl.empty()) {
    riskLevel = "auto_acl";
  } else {
    riskLevel = "safe";
  }
}

bool readModuleJsonEntry(std::ifstream& in,
                         size_t fileSize,
                         const ZipEntry& moduleEntry,
                         std::string& jsonText) {
  if (static_cast<uint64_t>(moduleEntry.localOffset) + 30 > fileSize) return false;
  uint8_t localHdr[30]{};
  in.seekg(static_cast<std::streamoff>(moduleEntry.localOffset), std::ios::beg);
  if (!in.read(reinterpret_cast<char*>(localHdr), 30) || readU32(localHdr) != kSigLocal) {
    return false;
  }
  uint16_t lNameLen = readU16(localHdr + 26);
  uint16_t lExtraLen = readU16(localHdr + 28);
  uint64_t dataOff = static_cast<uint64_t>(moduleEntry.localOffset) + 30 + lNameLen + lExtraLen;
  if (dataOff + moduleEntry.compSize > fileSize) return false;

  std::vector<uint8_t> compBuf(moduleEntry.compSize);
  in.seekg(static_cast<std::streamoff>(dataOff), std::ios::beg);
  if (!in.read(reinterpret_cast<char*>(compBuf.data()), static_cast<std::streamsize>(moduleEntry.compSize))) {
    return false;
  }
  if (moduleEntry.method == 0) {
    jsonText.assign(reinterpret_cast<const char*>(compBuf.data()), compBuf.size());
    return true;
  }
  if (moduleEntry.method == 8) {
    return inflateRaw(compBuf.data(), compBuf.size(), moduleEntry.uncompSize, jsonText);
  }
  return false;
}

} // namespace

std::string HapInspector::suggestCoexistBundleName(const std::string& origBundleName) {
  if (origBundleName.empty()) return "";
  std::string s = origBundleName;
  for (int i = static_cast<int>(s.size()) - 1; i >= 0; --i) {
    char c = s[static_cast<size_t>(i)];
    if (c >= 'a' && c <= 'z') {
      s[static_cast<size_t>(i)] = (c == 'z') ? 'a' : static_cast<char>(c + 1);
      return s;
    }
    if (c >= '0' && c <= '9') {
      s[static_cast<size_t>(i)] = (c == '9') ? '1' : static_cast<char>(c + 1);
      return s;
    }
  }
  return origBundleName + ".ak";
}

HapMetaInfo HapInspector::inspectHap(const std::filesystem::path& hapPath) {
  HapMetaInfo info;
  std::ifstream in(hapPath, std::ios::binary | std::ios::ate);
  if (!in) {
    info.error = "无法打开 HAP 文件";
    return info;
  }
  const std::streamoff totalSizeOff = in.tellg();
  if (totalSizeOff < 22) {
    info.error = "无效的 ZIP/HAP 归档结构";
    return info;
  }
  const size_t fileSize = static_cast<size_t>(totalSizeOff);
  info.fileSizeBytes = static_cast<int64_t>(fileSize);

  const size_t tailLen = std::min<size_t>(fileSize, 65557);
  std::vector<uint8_t> tail(tailLen);
  in.seekg(static_cast<std::streamoff>(fileSize - tailLen), std::ios::beg);
  if (!in.read(reinterpret_cast<char*>(tail.data()), static_cast<std::streamsize>(tailLen))) {
    info.error = "读取 HAP 尾部失败";
    return info;
  }

  size_t eocdTailPos = std::string::npos;
  const size_t minTailPos = tailLen > 65557 ? tailLen - 65557 : 0;
  for (size_t i = tailLen - 22;; --i) {
    if (readU32(tail.data() + i) == kSigEocd) {
      eocdTailPos = i;
      break;
    }
    if (i == minTailPos) break;
  }
  if (eocdTailPos == std::string::npos) {
    info.error = "无效的 ZIP/HAP 归档结构";
    return info;
  }

  const uint16_t totalEntries = readU16(tail.data() + eocdTailPos + 10);
  const uint32_t cdSize = readU32(tail.data() + eocdTailPos + 12);
  const uint32_t cdOffset = readU32(tail.data() + eocdTailPos + 16);
  if (static_cast<uint64_t>(cdOffset) + cdSize > fileSize) {
    info.error = "无效的 ZIP/HAP 中央目录偏移";
    return info;
  }

  std::vector<uint8_t> cdBuf(cdSize);
  in.seekg(static_cast<std::streamoff>(cdOffset), std::ios::beg);
  if (!in.read(reinterpret_cast<char*>(cdBuf.data()), static_cast<std::streamsize>(cdSize))) {
    info.error = "读取 HAP 中央目录失败";
    return info;
  }

  bool foundModuleJson = false;
  ZipEntry moduleEntry{};
  size_t pos = 0;
  for (uint16_t idx = 0; idx < totalEntries; ++idx) {
    if (pos + 46 > cdBuf.size() || readU32(cdBuf.data() + pos) != kSigCentral) {
      info.error = "无效的 ZIP/HAP 归档结构";
      return info;
    }
    ZipEntry e;
    e.flags = readU16(cdBuf.data() + pos + 8);
    e.method = readU16(cdBuf.data() + pos + 10);
    e.modTime = readU16(cdBuf.data() + pos + 12);
    e.modDate = readU16(cdBuf.data() + pos + 14);
    e.crc = readU32(cdBuf.data() + pos + 16);
    e.compSize = readU32(cdBuf.data() + pos + 20);
    e.uncompSize = readU32(cdBuf.data() + pos + 24);
    uint16_t nameLen = readU16(cdBuf.data() + pos + 28);
    uint16_t extraLen = readU16(cdBuf.data() + pos + 30);
    uint16_t commentLen = readU16(cdBuf.data() + pos + 32);
    e.localOffset = readU32(cdBuf.data() + pos + 42);
    if (pos + 46 + nameLen > cdBuf.size()) {
      info.error = "无效的 ZIP/HAP 归档结构";
      return info;
    }
    e.name.assign(reinterpret_cast<const char*>(cdBuf.data() + pos + 46), nameLen);
    if (endsWithIgnoreCase(e.name, ".so")) {
      info.hasNativeSo = true;
      info.nativeLibs.push_back(e.name);
    }
    if (e.name == "module.json") {
      moduleEntry = std::move(e);
      foundModuleJson = true;
    }
    pos += 46 + nameLen + extraLen + commentLen;
  }

  std::string jsonText;
  if (!foundModuleJson || !readModuleJsonEntry(in, fileSize, moduleEntry, jsonText)) {
    info.error = "HAP 内未找到有效 module.json";
    return info;
  }

  info.bundleName = findJsonStr(jsonText, "bundleName").value_or("");
  info.versionName = findJsonStr(jsonText, "versionName").value_or("");
  info.versionCode = findJsonInt(jsonText, "versionCode");
  info.minApiVersion = static_cast<int>(findJsonInt(jsonText, "minAPIVersion"));
  info.isDebugBuild = findJsonBool(jsonText, "debug");
  info.requestPermissions = extractRequestPermissions(jsonText);
  classifyPermissions(info.requestPermissions, info.autoAclPermissions,
                      info.restrictedPermissions, info.aclRiskLevel);
  info.suggestedCoexistBundle = suggestCoexistBundleName(info.bundleName);
  if (info.bundleName.empty()) {
    info.error = "HAP 内未找到有效 module.json";
    return info;
  }
  info.ok = true;
  return info;
}

} // namespace arkdock
