#pragma once

#include <zlib.h>

#include <cstdint>
#include <cstring>
#include <optional>
#include <string>
#include <vector>

namespace arkdock::detail {

constexpr uint32_t kSigLocal = 0x04034b50;
constexpr uint32_t kSigCentral = 0x02014b50;
constexpr uint32_t kSigEocd = 0x06054b50;

inline uint16_t readU16(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

inline uint32_t readU32(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) |
         (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}

inline void writeU16(uint8_t* p, uint16_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFF);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFF);
}

inline void writeU32(uint8_t* p, uint32_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFF);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFF);
  p[2] = static_cast<uint8_t>((v >> 16) & 0xFF);
  p[3] = static_cast<uint8_t>((v >> 24) & 0xFF);
}

inline bool endsWithIgnoreCase(const std::string& s, const char* suffix) {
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

inline bool inflateRaw(const uint8_t* src, size_t srcLen, size_t expectedLen, std::string& out) {
  z_stream zs{};
  if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) return false;
  zs.next_in = const_cast<Bytef*>(src);
  zs.avail_in = static_cast<uInt>(srcLen);

  out.assign(expectedLen > 0 ? expectedLen : srcLen * 4, '\0');
  size_t total = 0;
  int ret = Z_OK;
  while (ret == Z_OK) {
    if (total == out.size()) out.resize(out.size() * 2 + 1024);
    zs.next_out = reinterpret_cast<Bytef*>(&out[total]);
    zs.avail_out = static_cast<uInt>(out.size() - total);
    ret = inflate(&zs, Z_NO_FLUSH);
    total = out.size() - zs.avail_out;
  }
  inflateEnd(&zs);
  if (ret != Z_STREAM_END) return false;
  out.resize(total);
  return true;
}

inline bool deflateRaw(const std::string& src, std::vector<uint8_t>& out) {
  z_stream zs{};
  if (deflateInit2(&zs, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
    return false;
  }
  out.resize(compressBound(static_cast<uLong>(src.size())) + 64);
  zs.next_in = reinterpret_cast<Bytef*>(const_cast<char*>(src.data()));
  zs.avail_in = static_cast<uInt>(src.size());
  zs.next_out = out.data();
  zs.avail_out = static_cast<uInt>(out.size());
  int ret = deflate(&zs, Z_FINISH);
  size_t produced = out.size() - zs.avail_out;
  deflateEnd(&zs);
  if (ret != Z_STREAM_END) return false;
  out.resize(produced);
  return true;
}

inline std::optional<std::string> findJsonStr(const std::string& s, const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  auto pos = s.find(needle);
  if (pos == std::string::npos) return std::nullopt;
  pos = s.find(':', pos + needle.size());
  if (pos == std::string::npos) return std::nullopt;
  pos = s.find('"', pos + 1);
  if (pos == std::string::npos) return std::nullopt;
  auto end = s.find('"', pos + 1);
  if (end == std::string::npos) return std::nullopt;
  return s.substr(pos + 1, end - pos - 1);
}

inline int64_t findJsonInt(const std::string& s, const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  auto pos = s.find(needle);
  if (pos == std::string::npos) return 0;
  pos = s.find(':', pos + needle.size());
  if (pos == std::string::npos) return 0;
  ++pos;
  while (pos < s.size() && (s[pos] == ' ' || s[pos] == '\t')) ++pos;
  size_t end = pos;
  while (end < s.size() && s[end] >= '0' && s[end] <= '9') ++end;
  if (end == pos) return 0;
  return std::stoll(s.substr(pos, end - pos));
}

inline bool findJsonBool(const std::string& s, const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  auto pos = s.find(needle);
  if (pos == std::string::npos) return false;
  pos = s.find(':', pos + needle.size());
  if (pos == std::string::npos) return false;
  ++pos;
  while (pos < s.size() && (s[pos] == ' ' || s[pos] == '\t')) ++pos;
  return s.compare(pos, 4, "true") == 0;
}

struct ZipEntry {
  std::string name;
  uint16_t method = 0;
  uint32_t crc = 0;
  uint32_t compSize = 0;
  uint32_t uncompSize = 0;
  uint32_t localOffset = 0;
  uint16_t modTime = 0;
  uint16_t modDate = 0;
  uint16_t flags = 0;
};

inline bool parseZipCentralDir(const std::vector<uint8_t>& buf, std::vector<ZipEntry>& entries) {
  if (buf.size() < 22) return false;
  size_t eocdPos = std::string::npos;
  size_t minPos = buf.size() > 65557 ? buf.size() - 65557 : 0;
  for (size_t i = buf.size() - 22;; --i) {
    if (readU32(buf.data() + i) == kSigEocd) {
      eocdPos = i;
      break;
    }
    if (i == minPos) break;
  }
  if (eocdPos == std::string::npos) return false;

  uint16_t totalEntries = readU16(buf.data() + eocdPos + 10);
  uint32_t cdOffset = readU32(buf.data() + eocdPos + 16);
  size_t pos = cdOffset;
  for (uint16_t idx = 0; idx < totalEntries; ++idx) {
    if (pos + 46 > buf.size() || readU32(buf.data() + pos) != kSigCentral) return false;
    ZipEntry e;
    e.flags = readU16(buf.data() + pos + 8);
    e.method = readU16(buf.data() + pos + 10);
    e.modTime = readU16(buf.data() + pos + 12);
    e.modDate = readU16(buf.data() + pos + 14);
    e.crc = readU32(buf.data() + pos + 16);
    e.compSize = readU32(buf.data() + pos + 20);
    e.uncompSize = readU32(buf.data() + pos + 24);
    uint16_t nameLen = readU16(buf.data() + pos + 28);
    uint16_t extraLen = readU16(buf.data() + pos + 30);
    uint16_t commentLen = readU16(buf.data() + pos + 32);
    e.localOffset = readU32(buf.data() + pos + 42);
    if (pos + 46 + nameLen > buf.size()) return false;
    e.name.assign(reinterpret_cast<const char*>(buf.data() + pos + 46), nameLen);
    entries.push_back(std::move(e));
    pos += 46 + nameLen + extraLen + commentLen;
  }
  return true;
}

inline bool extractEntryPayload(const std::vector<uint8_t>& buf, const ZipEntry& e, std::string& out) {
  if (e.localOffset + 30 > buf.size() || readU32(buf.data() + e.localOffset) != kSigLocal) {
    return false;
  }
  uint16_t nameLen = readU16(buf.data() + e.localOffset + 26);
  uint16_t extraLen = readU16(buf.data() + e.localOffset + 28);
  size_t dataOff = e.localOffset + 30 + nameLen + extraLen;
  if (dataOff + e.compSize > buf.size()) return false;

  if (e.method == 0) {
    out.assign(reinterpret_cast<const char*>(buf.data() + dataOff), e.compSize);
    return true;
  }
  if (e.method == 8) {
    return inflateRaw(buf.data() + dataOff, e.compSize, e.uncompSize, out);
  }
  return false;
}

} // namespace arkdock::detail
