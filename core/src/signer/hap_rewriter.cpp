#include "arkdock/hap_inspector.hpp"
#include "hap_zip_internal.hpp"

#include <cstring>
#include <fstream>
#include <vector>

namespace arkdock {
namespace {

using namespace detail;

bool isTextMetadataEntry(const std::string& name) {
  return endsWithIgnoreCase(name, ".json") ||
         endsWithIgnoreCase(name, ".xml") ||
         endsWithIgnoreCase(name, ".txt") ||
         endsWithIgnoreCase(name, ".js") ||
         endsWithIgnoreCase(name, ".html") ||
         endsWithIgnoreCase(name, ".plist") ||
         endsWithIgnoreCase(name, ".yaml") ||
         endsWithIgnoreCase(name, ".yml") ||
         endsWithIgnoreCase(name, ".cfg") ||
         endsWithIgnoreCase(name, ".conf");
}

bool shouldAuditBinaryEntry(const std::string& name) {
  return endsWithIgnoreCase(name, ".so") ||
         name == "resources.index" ||
         endsWithIgnoreCase(name, ".bin") ||
         endsWithIgnoreCase(name, ".dex") ||
         endsWithIgnoreCase(name, ".dat");
}

size_t countByteHits(const uint8_t* data, size_t len, const std::string& needle) {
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

std::string replaceAllLiteral(const std::string& input,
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

size_t patchPandaAbcSameLength(std::string& buf,
                               const std::string& oldBundle,
                               const std::string& newBundle) {
  if (oldBundle.empty() || oldBundle == newBundle || oldBundle.size() != newBundle.size()) {
    return 0;
  }
  const size_t n = oldBundle.size();
  if (buf.size() < n) return 0;
  size_t hits = 0;
  size_t pos = 0;
  while (pos + n <= buf.size()) {
    if (std::memcmp(buf.data() + pos, oldBundle.data(), n) == 0) {
      std::memcpy(&buf[pos], newBundle.data(), n);
      ++hits;
      pos += n;
    } else {
      ++pos;
    }
  }
  if (hits > 0 && buf.size() >= 12) {
    static const uint8_t kPandaMagic[8] = {'P', 'A', 'N', 'D', 'A', 0, 0, 0};
    if (std::memcmp(buf.data(), kPandaMagic, 8) == 0) {
      uLong ck = adler32(1L, reinterpret_cast<const Bytef*>(buf.data() + 12),
                         static_cast<uInt>(buf.size() - 12));
      writeU32(reinterpret_cast<uint8_t*>(&buf[8]), static_cast<uint32_t>(ck));
    }
  }
  return hits;
}

void appendLocalAndPayload(std::vector<uint8_t>& outZip,
                           const ZipEntry& ne,
                           const std::vector<uint8_t>& payload) {
  uint8_t lh[30]{};
  writeU32(lh + 0, kSigLocal);
  writeU16(lh + 4, 20);
  writeU16(lh + 6, ne.flags);
  writeU16(lh + 8, ne.method);
  writeU16(lh + 10, ne.modTime);
  writeU16(lh + 12, ne.modDate);
  writeU32(lh + 14, ne.crc);
  writeU32(lh + 18, ne.compSize);
  writeU32(lh + 22, ne.uncompSize);
  writeU16(lh + 26, static_cast<uint16_t>(ne.name.size()));
  writeU16(lh + 28, 0);
  outZip.insert(outZip.end(), lh, lh + 30);
  outZip.insert(outZip.end(), ne.name.begin(), ne.name.end());
  outZip.insert(outZip.end(), payload.begin(), payload.end());
}

void appendCentralDirAndEocd(std::vector<uint8_t>& outZip, const std::vector<ZipEntry>& outEntries) {
  uint32_t cdStart = static_cast<uint32_t>(outZip.size());
  for (const auto& ne : outEntries) {
    uint8_t cd[46]{};
    writeU32(cd + 0, kSigCentral);
    writeU16(cd + 4, 20);
    writeU16(cd + 6, 20);
    writeU16(cd + 8, ne.flags);
    writeU16(cd + 10, ne.method);
    writeU16(cd + 12, ne.modTime);
    writeU16(cd + 14, ne.modDate);
    writeU32(cd + 16, ne.crc);
    writeU32(cd + 20, ne.compSize);
    writeU32(cd + 24, ne.uncompSize);
    writeU16(cd + 28, static_cast<uint16_t>(ne.name.size()));
    writeU32(cd + 42, ne.localOffset);
    outZip.insert(outZip.end(), cd, cd + 46);
    outZip.insert(outZip.end(), ne.name.begin(), ne.name.end());
  }
  uint32_t cdSize = static_cast<uint32_t>(outZip.size()) - cdStart;

  uint8_t eocd[22]{};
  writeU32(eocd + 0, kSigEocd);
  writeU16(eocd + 8, static_cast<uint16_t>(outEntries.size()));
  writeU16(eocd + 10, static_cast<uint16_t>(outEntries.size()));
  writeU32(eocd + 12, cdSize);
  writeU32(eocd + 16, cdStart);
  outZip.insert(outZip.end(), eocd, eocd + 22);
}

} // namespace

HapRewriteSummary HapInspector::rewriteBundleNameDetailed(const std::filesystem::path& inputHap,
                                                          const std::filesystem::path& outputHap,
                                                          const std::string& newBundleName) {
  HapRewriteSummary summary;
  summary.newBundleName = newBundleName;
  if (newBundleName.empty()) {
    summary.error = "目标包名不能为空";
    return summary;
  }

  std::ifstream in(inputHap, std::ios::binary | std::ios::ate);
  if (!in) {
    summary.error = "无法读取输入 HAP";
    return summary;
  }
  const std::streamoff sz = in.tellg();
  if (sz <= 0) {
    summary.error = "输入 HAP 为空";
    return summary;
  }
  std::vector<uint8_t> buf(static_cast<size_t>(sz));
  in.seekg(0, std::ios::beg);
  if (!in.read(reinterpret_cast<char*>(buf.data()), sz)) {
    summary.error = "读取输入 HAP 失败";
    return summary;
  }
  std::vector<ZipEntry> entries;
  if (!parseZipCentralDir(buf, entries)) {
    summary.error = "解析输入 HAP 中央目录失败";
    return summary;
  }

  std::string origBundle;
  for (const auto& e : entries) {
    if (e.name == "module.json") {
      std::string modText;
      if (extractEntryPayload(buf, e, modText)) {
        origBundle = findJsonStr(modText, "bundleName").value_or("");
      }
      break;
    }
  }
  if (origBundle.empty()) {
    summary.error = "未能在 module.json 中找到 bundleName 字段";
    return summary;
  }
  summary.oldBundleName = origBundle;

  const bool isRenaming = (origBundle != newBundleName);
  const bool canPatchAbcSameLength = isRenaming && (origBundle.size() == newBundleName.size());

  std::vector<uint8_t> outZip;
  outZip.reserve(buf.size());
  std::vector<ZipEntry> outEntries;
  outEntries.reserve(entries.size());
  bool rewroteModule = false;

  for (const auto& e : entries) {
    if (e.name == ".pages.info") continue;
    if (e.localOffset + 30 > buf.size()) continue;
    uint16_t nameLen = readU16(buf.data() + e.localOffset + 26);
    uint16_t extraLen = readU16(buf.data() + e.localOffset + 28);
    size_t dataOff = e.localOffset + 30 + nameLen + extraLen;
    if (dataOff + e.compSize > buf.size()) continue;

    ZipEntry ne = e;
    ne.flags &= ~static_cast<uint16_t>(0x0008);
    ne.localOffset = static_cast<uint32_t>(outZip.size());

    const bool isModuleJson = (e.name == "module.json");
    const bool isPackInfo = (e.name == "pack.info");
    const bool isAbc = endsWithIgnoreCase(e.name, ".abc");
    const bool isTextMeta = !isModuleJson && !isPackInfo && isRenaming &&
                            isTextMetadataEntry(e.name) && e.uncompSize <= 8u * 1024u * 1024u;

    std::vector<uint8_t> payload;
    bool didRewrite = false;

    if (isModuleJson || isPackInfo || (isAbc && isRenaming) || isTextMeta) {
      std::string plain;
      if (!extractEntryPayload(buf, e, plain)) {
        summary.error = "解压条目失败: " + e.name;
        return summary;
      }
      if (isModuleJson) {
        size_t hits = 0;
        plain = replaceAllLiteral(plain, origBundle, newBundleName, hits);
        rewroteModule = (hits > 0 || !isRenaming);
        didRewrite = true;
      } else if (isPackInfo) {
        size_t hits = 0;
        plain = replaceAllLiteral(plain, origBundle, newBundleName, hits);
        didRewrite = (hits > 0);
      } else if (isAbc) {
        if (canPatchAbcSameLength) {
          size_t hits = patchPandaAbcSameLength(plain, origBundle, newBundleName);
          if (hits > 0) {
            ++summary.abcPatchedFiles;
            summary.abcPatchedHits += static_cast<uint32_t>(hits);
            didRewrite = true;
          }
        } else {
          size_t hits = countByteHits(reinterpret_cast<const uint8_t*>(plain.data()), plain.size(), origBundle);
          if (hits > 0) {
            summary.unpatchedBinaryHits.push_back(
                e.name + " (" + std::to_string(hits) + " hits, abc length mismatch)");
          }
        }
      } else if (isTextMeta) {
        size_t hits = 0;
        std::string updated = replaceAllLiteral(plain, origBundle, newBundleName, hits);
        if (hits > 0) {
          plain = std::move(updated);
          ++summary.textPatchedFiles;
          summary.textPatchedHits += static_cast<uint32_t>(hits);
          didRewrite = true;
        }
      }

      if (didRewrite) {
        ne.crc = static_cast<uint32_t>(crc32(0L, reinterpret_cast<const Bytef*>(plain.data()),
                                             static_cast<uInt>(plain.size())));
        ne.uncompSize = static_cast<uint32_t>(plain.size());
        if (ne.method == 8) {
          if (!deflateRaw(plain, payload)) {
            summary.error = "重压缩条目失败: " + e.name;
            return summary;
          }
          ne.compSize = static_cast<uint32_t>(payload.size());
        } else {
          ne.method = 0;
          payload.assign(plain.begin(), plain.end());
          ne.compSize = ne.uncompSize;
        }
        ++summary.entriesRewritten;
      }
    }

    if (!didRewrite) {
      if (isRenaming && e.method == 0 && shouldAuditBinaryEntry(e.name)) {
        size_t hits = countByteHits(buf.data() + dataOff, e.compSize, origBundle);
        if (hits > 0) {
          summary.unpatchedBinaryHits.push_back(
              e.name + " (" + std::to_string(hits) + " hits, native/binary)");
        }
      }
      payload.assign(buf.begin() + dataOff, buf.begin() + dataOff + e.compSize);
      ++summary.entriesCopied;
    }

    appendLocalAndPayload(outZip, ne, payload);
    outEntries.push_back(std::move(ne));
  }

  if (!rewroteModule) {
    summary.error = "未能在 module.json 中重写 bundleName";
    return summary;
  }

  appendCentralDirAndEocd(outZip, outEntries);
  std::ofstream out(outputHap, std::ios::binary | std::ios::trunc);
  if (!out) {
    summary.error = "无法写入目标 HAP";
    return summary;
  }
  out.write(reinterpret_cast<const char*>(outZip.data()), static_cast<std::streamsize>(outZip.size()));
  if (!out.good()) {
    summary.error = "写入目标 HAP 失败";
    return summary;
  }
  summary.ok = true;
  summary.outputBytes = static_cast<int64_t>(outZip.size());
  return summary;
}

bool HapInspector::rewriteBundleName(const std::filesystem::path& inputHap,
                                     const std::filesystem::path& outputHap,
                                     const std::string& newBundleName,
                                     std::string& outError) {
  auto res = rewriteBundleNameDetailed(inputHap, outputHap, newBundleName);
  if (!res.ok) {
    outError = res.error;
    return false;
  }
  return true;
}

} // namespace arkdock
