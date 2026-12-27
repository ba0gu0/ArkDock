#include "arkdock/source_parser.hpp"
#include "arkdock/sync_crypto.hpp"
#include "arkdock/vault.hpp"

#include <fstream>
#include <openssl/evp.h>

namespace arkdock {
namespace {

std::optional<std::string> findStr(const std::string& obj, const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  auto pos = obj.find(needle);
  if (pos == std::string::npos) return std::nullopt;
  pos = obj.find(':', pos + needle.size());
  if (pos == std::string::npos) return std::nullopt;
  pos = obj.find('"', pos + 1);
  if (pos == std::string::npos) return std::nullopt;
  std::string val;
  for (size_t i = pos + 1; i < obj.size(); ++i) {
    if (obj[i] == '\\' && i + 1 < obj.size()) {
      char n = obj[++i];
      if (n == 'n') val += '\n';
      else if (n == 'r') val += '\r';
      else if (n == 't') val += '\t';
      else val += n;
    } else if (obj[i] == '"') {
      return val;
    } else {
      val += obj[i];
    }
  }
  return std::nullopt;
}

int64_t findInt(const std::string& obj, const std::string& key, int64_t def = 0) {
  const std::string needle = "\"" + key + "\"";
  auto pos = obj.find(needle);
  if (pos == std::string::npos) return def;
  pos = obj.find(':', pos + needle.size());
  if (pos == std::string::npos) return def;
  ++pos;
  while (pos < obj.size() && (obj[pos] == ' ' || obj[pos] == '\t')) ++pos;
  size_t end = pos;
  if (end < obj.size() && obj[end] == '-') ++end;
  while (end < obj.size() && obj[end] >= '0' && obj[end] <= '9') ++end;
  if (end == pos) return def;
  return std::stoll(obj.substr(pos, end - pos));
}

bool findBool(const std::string& obj, const std::string& key, bool def = false) {
  const std::string needle = "\"" + key + "\"";
  auto pos = obj.find(needle);
  if (pos == std::string::npos) return def;
  pos = obj.find(':', pos + needle.size());
  if (pos == std::string::npos) return def;
  ++pos;
  while (pos < obj.size() && (obj[pos] == ' ' || obj[pos] == '\t')) ++pos;
  if (obj.compare(pos, 4, "true") == 0) return true;
  if (obj.compare(pos, 5, "false") == 0) return false;
  return def;
}

} // namespace

std::string SourceParser::sha256Hex(const uint8_t* data, size_t len) {
  std::vector<uint8_t> digest(EVP_MAX_MD_SIZE);
  unsigned int outLen = 0;
  EVP_MD_CTX* ctx = EVP_MD_CTX_new();
  if (!ctx) return "";
  bool ok = EVP_DigestInit_ex(ctx, EVP_sha256(), nullptr) == 1 &&
            EVP_DigestUpdate(ctx, data, len) == 1 &&
            EVP_DigestFinal_ex(ctx, digest.data(), &outLen) == 1;
  EVP_MD_CTX_free(ctx);
  if (!ok) return "";
  digest.resize(outLen);
  return SyncCrypto::toHex(digest, false);
}

std::optional<std::string> SourceParser::sha256FileHex(
    const std::filesystem::path& filePath) {
  std::ifstream in(filePath, std::ios::binary);
  if (!in) return std::nullopt;
  EVP_MD_CTX* ctx = EVP_MD_CTX_new();
  if (!ctx) return std::nullopt;
  if (EVP_DigestInit_ex(ctx, EVP_sha256(), nullptr) != 1) {
    EVP_MD_CTX_free(ctx);
    return std::nullopt;
  }
  char buf[16384];
  while (in.good()) {
    in.read(buf, sizeof(buf));
    const auto n = in.gcount();
    if (n > 0) {
      if (EVP_DigestUpdate(ctx, buf, static_cast<size_t>(n)) != 1) {
        EVP_MD_CTX_free(ctx);
        return std::nullopt;
      }
    }
  }
  std::vector<uint8_t> digest(EVP_MAX_MD_SIZE);
  unsigned int outLen = 0;
  bool ok = EVP_DigestFinal_ex(ctx, digest.data(), &outLen) == 1;
  EVP_MD_CTX_free(ctx);
  if (!ok) return std::nullopt;
  digest.resize(outLen);
  return SyncCrypto::toHex(digest, false);
}

bool SourceParser::verifySha256(const std::filesystem::path& filePath,
                                const std::string& expectedHex) {
  auto actual = sha256FileHex(filePath);
  if (!actual) return false;
  return RegistryStore::normalizeHexUpper(*actual) ==
         RegistryStore::normalizeHexUpper(expectedHex);
}

std::optional<SourceManifest> SourceParser::parseManifestJson(
    const std::string& jsonText) {
  auto repoName = findStr(jsonText, "repoName");
  if (!repoName || repoName->empty()) return std::nullopt;

  SourceManifest m;
  m.schemaVersion = static_cast<int>(findInt(jsonText, "schemaVersion", 1));
  if (m.schemaVersion < 1 || m.schemaVersion > 2) return std::nullopt;
  m.repoName = *repoName;
  m.repoUrl = findStr(jsonText, "repoUrl").value_or("");
  m.updatedAt = findInt(jsonText, "updatedAt", 0);

  auto appsPos = jsonText.find("\"apps\"");
  if (appsPos == std::string::npos) return m;
  auto arrStart = jsonText.find('[', appsPos);
  if (arrStart == std::string::npos) return m;

  size_t pos = arrStart + 1;
  while (pos < jsonText.size()) {
    while (pos < jsonText.size() &&
           (jsonText[pos] == ' ' || jsonText[pos] == '\t' ||
            jsonText[pos] == '\r' || jsonText[pos] == '\n' ||
            jsonText[pos] == ',')) {
      ++pos;
    }
    if (pos >= jsonText.size() || jsonText[pos] == ']') break;
    if (jsonText[pos] != '{') {
      auto nextObj = jsonText.find('{', pos);
      if (nextObj == std::string::npos) break;
      pos = nextObj;
    }
    const size_t objStart = pos;
    int depth = 0;
    bool inStr = false;
    bool escaped = false;
    size_t objEnd = std::string::npos;
    for (size_t i = objStart; i < jsonText.size(); ++i) {
      char ch = jsonText[i];
      if (inStr) {
        if (escaped) {
          escaped = false;
        } else if (ch == '\\') {
          escaped = true;
        } else if (ch == '"') {
          inStr = false;
        }
        continue;
      }
      if (ch == '"') {
        inStr = true;
      } else if (ch == '{') {
        ++depth;
      } else if (ch == '}') {
        --depth;
        if (depth == 0) {
          objEnd = i;
          break;
        }
      }
    }
    if (objEnd == std::string::npos) break;
    const std::string obj = jsonText.substr(objStart, objEnd - objStart + 1);

    SourceApp a;
    a.id = findStr(obj, "id").value_or("");
    a.name = findStr(obj, "name").value_or("");
    a.category = findStr(obj, "category").value_or("");
    a.originalBundleName = findStr(obj, "originalBundleName").value_or("");
    a.summary = findStr(obj, "summary").value_or("");
    a.sourceRepo = findStr(obj, "sourceRepo").value_or("");
    a.sourceUrl = findStr(obj, "sourceUrl").value_or("");
    a.updateUrl = findStr(obj, "updateJsonUrl")
                      .value_or(findStr(obj, "updateManifestUrl")
                                    .value_or(findStr(obj, "updateUrl").value_or("")));
    a.license = findStr(obj, "license").value_or("");
    a.versionName = findStr(obj, "versionName").value_or("");
    a.versionCode = findInt(obj, "versionCode", 0);
    a.minApiVersion = static_cast<int>(findInt(obj, "minApiVersion", 12));
    a.signCompatibility = findStr(obj, "signCompatibility").value_or("full");
    a.hasNativeSo = findBool(obj, "hasNativeSo", false);
    a.hapUrl = findStr(obj, "hapUrl").value_or("");
    a.sha256 = findStr(obj, "sha256").value_or("");
    a.sizeBytes = findInt(obj, "sizeBytes", 0);

    const bool hasStaticDigest = a.sha256.size() == 64;
    const bool hasDynamicSource = !a.sourceUrl.empty() || !a.updateUrl.empty();
    if (!a.id.empty() && !a.originalBundleName.empty() &&
        (hasStaticDigest || hasDynamicSource)) {
      m.apps.push_back(std::move(a));
    }
    pos = objEnd + 1;
  }
  return m;
}

std::vector<SourceApp> SourceParser::filterByCompatibility(
    const SourceManifest& manifest,
    const std::string& compatFilter) {
  if (compatFilter.empty() || compatFilter == "all") {
    return manifest.apps;
  }
  std::vector<SourceApp> out;
  for (const auto& a : manifest.apps) {
    if (a.signCompatibility == compatFilter) {
      out.push_back(a);
    }
  }
  return out;
}

} // namespace arkdock
