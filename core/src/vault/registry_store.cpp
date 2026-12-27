#include "arkdock/vault.hpp"

#include <algorithm>
#include <cctype>
#include <fstream>
#include <map>
#include <sstream>
#include <unordered_map>

namespace arkdock {
namespace {

std::string jsonEscape(const std::string& s) {
  std::string out;
  out.reserve(s.size() + 8);
  for (char c : s) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default: out += c; break;
    }
  }
  return out;
}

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

std::string RegistryStore::normalizeHexUpper(const std::string& hex) {
  std::string out;
  out.reserve(hex.size());
  for (unsigned char c : hex) {
    if (std::isxdigit(c)) {
      out.push_back(static_cast<char>(std::toupper(c)));
    }
  }
  return out;
}

DeviceRegistry RegistryStore::mergeLww(const DeviceRegistry& localReg,
                                       const DeviceRegistry& remoteReg) {
  DeviceRegistry merged;
  merged.schemaVersion = 1;
  merged.deviceUdid = !localReg.deviceUdid.empty() ? localReg.deviceUdid : remoteReg.deviceUdid;

  std::map<std::string, RegistryApp> byBundle;
  for (const auto& app : localReg.apps) {
    byBundle[app.bundleName] = app;
  }
  for (const auto& rApp : remoteReg.apps) {
    auto it = byBundle.find(rApp.bundleName);
    if (it == byBundle.end() || rApp.updatedAt > it->second.updatedAt) {
      byBundle[rApp.bundleName] = rApp;
    }
  }
  for (auto& [_, app] : byBundle) {
    merged.apps.push_back(std::move(app));
  }
  return merged;
}

DeviceRegistry RegistryStore::reconcileWithBmDump(
    const DeviceRegistry& current,
    const std::vector<InstalledPkgInfo>& devicePkgs,
    const std::string& currentCertDerSha256,
    const std::string& currentUserId,
    int64_t nowUnix) {
  const std::string normCert = normalizeHexUpper(currentCertDerSha256);

  std::unordered_map<std::string, InstalledPkgInfo> installedByBundle;
  for (const auto& p : devicePkgs) {
    installedByBundle[p.bundleName] = p;
  }

  DeviceRegistry out = current;
  std::unordered_map<std::string, size_t> indexByBundle;
  for (size_t i = 0; i < out.apps.size(); ++i) {
    indexByBundle[out.apps[i].bundleName] = i;
    auto it = installedByBundle.find(out.apps[i].bundleName);
    if (it == installedByBundle.end()) {
      out.apps[i].uninstalled = true;
      out.apps[i].updatedAt = nowUnix;
    } else {
      out.apps[i].uninstalled = false;
      if (!it->second.versionName.empty()) {
        out.apps[i].versionName = it->second.versionName;
      }
      if (it->second.versionCode > 0) {
        out.apps[i].versionCode = it->second.versionCode;
      }
    }
  }

  // Auto-adopt any device package signed by our shared ArkDock cert
  for (const auto& p : devicePkgs) {
    if (indexByBundle.count(p.bundleName) > 0) continue;
    if (!normCert.empty() && normalizeHexUpper(p.fingerprint) == normCert) {
      RegistryApp adopted;
      adopted.bundleName = p.bundleName;
      adopted.originalBundleName = p.bundleName;
      adopted.displayName = p.bundleName;
      adopted.sourceType = "local_import";
      adopted.versionName = p.versionName;
      adopted.versionCode = p.versionCode;
      adopted.signedByUserId = currentUserId;
      adopted.certDerSha256 = normCert;
      adopted.installedBy = "adopted_bm_dump";
      adopted.installedAt = nowUnix;
      adopted.updatedAt = nowUnix;
      adopted.autoRenew = true;
      adopted.uninstalled = false;
      out.apps.push_back(std::move(adopted));
    }
  }
  return out;
}

bool RegistryStore::saveToFile(const std::filesystem::path& filePath,
                               const DeviceRegistry& reg) {
  std::error_code ec;
  if (filePath.has_parent_path()) {
    std::filesystem::create_directories(filePath.parent_path(), ec);
    if (ec) return false;
  }
  std::ofstream out(filePath, std::ios::binary | std::ios::trunc);
  if (!out) return false;

  out << "{\n"
      << "  \"schemaVersion\": " << reg.schemaVersion << ",\n"
      << "  \"deviceUdid\": \"" << jsonEscape(reg.deviceUdid) << "\",\n"
      << "  \"apps\": [\n";
  for (size_t i = 0; i < reg.apps.size(); ++i) {
    const auto& a = reg.apps[i];
    out << "    {\n"
        << "      \"bundleName\": \"" << jsonEscape(a.bundleName) << "\",\n"
        << "      \"originalBundleName\": \"" << jsonEscape(a.originalBundleName) << "\",\n"
        << "      \"displayName\": \"" << jsonEscape(a.displayName) << "\",\n"
        << "      \"sourceType\": \"" << jsonEscape(a.sourceType) << "\",\n"
        << "      \"sourceUrl\": \"" << jsonEscape(a.sourceUrl) << "\",\n"
        << "      \"repoAppId\": \"" << jsonEscape(a.repoAppId) << "\",\n"
        << "      \"versionName\": \"" << jsonEscape(a.versionName) << "\",\n"
        << "      \"versionCode\": " << a.versionCode << ",\n"
        << "      \"hapSha256\": \"" << jsonEscape(a.hapSha256) << "\",\n"
        << "      \"cachedHapPath\": \"" << jsonEscape(a.cachedHapPath) << "\",\n"
        << "      \"signedByUserId\": \"" << jsonEscape(a.signedByUserId) << "\",\n"
        << "      \"certId\": \"" << jsonEscape(a.certId) << "\",\n"
        << "      \"certDerSha256\": \"" << jsonEscape(a.certDerSha256) << "\",\n"
        << "      \"certNotAfter\": " << a.certNotAfter << ",\n"
        << "      \"profileNotAfter\": " << a.profileNotAfter << ",\n"
        << "      \"validDays\": " << a.validDays << ",\n"
        << "      \"installedBy\": \"" << jsonEscape(a.installedBy) << "\",\n"
        << "      \"installedAt\": " << a.installedAt << ",\n"
        << "      \"updatedAt\": " << a.updatedAt << ",\n"
        << "      \"autoRenew\": " << (a.autoRenew ? "true" : "false") << ",\n"
        << "      \"uninstalled\": " << (a.uninstalled ? "true" : "false") << "\n"
        << "    }" << (i + 1 < reg.apps.size() ? "," : "") << "\n";
  }
  out << "  ]\n}\n";
  return out.good();
}

std::optional<DeviceRegistry> RegistryStore::loadFromFile(
    const std::filesystem::path& filePath) {
  std::ifstream in(filePath, std::ios::binary);
  if (!in) return std::nullopt;
  std::ostringstream ss;
  ss << in.rdbuf();
  const std::string text = ss.str();

  DeviceRegistry reg;
  reg.schemaVersion = static_cast<int>(findInt(text, "schemaVersion", 1));
  reg.deviceUdid = findStr(text, "deviceUdid").value_or("");

  auto appsPos = text.find("\"apps\"");
  if (appsPos == std::string::npos) return reg;
  auto arrStart = text.find('[', appsPos);
  if (arrStart == std::string::npos) return reg;

  size_t pos = arrStart + 1;
  while (pos < text.size()) {
    auto objStart = text.find('{', pos);
    if (objStart == std::string::npos) break;
    auto objEnd = text.find('}', objStart);
    if (objEnd == std::string::npos) break;
    const std::string obj = text.substr(objStart, objEnd - objStart + 1);

    RegistryApp a;
    a.bundleName = findStr(obj, "bundleName").value_or("");
    a.originalBundleName = findStr(obj, "originalBundleName").value_or(a.bundleName);
    a.displayName = findStr(obj, "displayName").value_or(a.bundleName);
    a.sourceType = findStr(obj, "sourceType").value_or("local_import");
    a.sourceUrl = findStr(obj, "sourceUrl").value_or("");
    a.repoAppId = findStr(obj, "repoAppId").value_or("");
    a.versionName = findStr(obj, "versionName").value_or("");
    a.versionCode = findInt(obj, "versionCode", 0);
    a.hapSha256 = findStr(obj, "hapSha256").value_or("");
    a.cachedHapPath = findStr(obj, "cachedHapPath").value_or("");
    a.signedByUserId = findStr(obj, "signedByUserId").value_or("");
    a.certId = findStr(obj, "certId").value_or("");
    a.certDerSha256 = findStr(obj, "certDerSha256").value_or("");
    a.certNotAfter = findInt(obj, "certNotAfter", 0);
    a.profileNotAfter = findInt(obj, "profileNotAfter", 0);
    a.validDays = static_cast<int>(findInt(obj, "validDays", 365));
    a.installedBy = findStr(obj, "installedBy").value_or("");
    a.installedAt = findInt(obj, "installedAt", 0);
    a.updatedAt = findInt(obj, "updatedAt", 0);
    a.autoRenew = findBool(obj, "autoRenew", true);
    a.uninstalled = findBool(obj, "uninstalled", false);
    if (!a.bundleName.empty()) {
      reg.apps.push_back(std::move(a));
    }
    pos = objEnd + 1;
  }
  return reg;
}

} // namespace arkdock
