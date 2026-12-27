#include "arkdock/vault.hpp"

#include <fstream>
#include <sstream>

namespace arkdock {
namespace {

bool writeTextFile(const std::filesystem::path& path, const std::string& content) {
  std::error_code ec;
  std::filesystem::create_directories(path.parent_path(), ec);
  if (ec) return false;
  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  if (!out) return false;
  out.write(content.data(), static_cast<std::streamsize>(content.size()));
  return out.good();
}

std::optional<std::string> readTextFile(const std::filesystem::path& path) {
  std::ifstream in(path, std::ios::binary);
  if (!in) return std::nullopt;
  std::ostringstream ss;
  ss << in.rdbuf();
  return ss.str();
}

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

std::optional<std::string> extractJsonString(const std::string& json, const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  auto pos = json.find(needle);
  if (pos == std::string::npos) return std::nullopt;
  pos = json.find(':', pos + needle.size());
  if (pos == std::string::npos) return std::nullopt;
  pos = json.find('"', pos + 1);
  if (pos == std::string::npos) return std::nullopt;
  std::string val;
  for (size_t i = pos + 1; i < json.size(); ++i) {
    if (json[i] == '\\' && i + 1 < json.size()) {
      char n = json[++i];
      if (n == 'n') val += '\n';
      else if (n == 'r') val += '\r';
      else if (n == 't') val += '\t';
      else val += n;
    } else if (json[i] == '"') {
      return val;
    } else {
      val += json[i];
    }
  }
  return std::nullopt;
}

std::optional<int64_t> extractJsonInt(const std::string& json, const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  auto pos = json.find(needle);
  if (pos == std::string::npos) return std::nullopt;
  pos = json.find(':', pos + needle.size());
  if (pos == std::string::npos) return std::nullopt;
  ++pos;
  while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) ++pos;
  size_t end = pos;
  if (end < json.size() && json[end] == '-') ++end;
  while (end < json.size() && json[end] >= '0' && json[end] <= '9') ++end;
  if (end == pos) return std::nullopt;
  return std::stoll(json.substr(pos, end - pos));
}

std::optional<bool> extractJsonBool(const std::string& json, const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  auto pos = json.find(needle);
  if (pos == std::string::npos) return std::nullopt;
  pos = json.find(':', pos + needle.size());
  if (pos == std::string::npos) return std::nullopt;
  ++pos;
  while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) ++pos;
  if (json.compare(pos, 4, "true") == 0) return true;
  if (json.compare(pos, 5, "false") == 0) return false;
  return std::nullopt;
}

} // namespace

AccountVault::AccountVault(std::filesystem::path baseDir)
    : baseDir_(std::move(baseDir)) {}

std::filesystem::path AccountVault::accountDir(const std::string& userId) const {
  return baseDir_ / "accounts" / userId;
}

bool AccountVault::saveActiveUser(const std::string& userId) const {
  const auto path = baseDir_ / "accounts" / "active_account.json";
  std::ostringstream ss;
  ss << "{\"activeUserId\":\"" << jsonEscape(userId) << "\"}\n";
  return writeTextFile(path, ss.str());
}

std::optional<std::string> AccountVault::activeUser() const {
  const auto path = baseDir_ / "accounts" / "active_account.json";
  auto text = readTextFile(path);
  if (!text) return std::nullopt;
  auto uid = extractJsonString(*text, "activeUserId");
  if (!uid || uid->empty()) return std::nullopt;
  return uid;
}

bool AccountVault::saveSession(const AccountSession& s) const {
  const auto path = accountDir(s.userId) / "session.enc";
  std::ostringstream ss;
  ss << "{\n"
     << "  \"userId\": \"" << jsonEscape(s.userId) << "\",\n"
     << "  \"teamId\": \"" << jsonEscape(s.teamId) << "\",\n"
     << "  \"userName\": \"" << jsonEscape(s.userName) << "\",\n"
     << "  \"countryCode\": \"" << jsonEscape(s.countryCode) << "\",\n"
     << "  \"realName\": " << (s.realName ? "true" : "false") << ",\n"
     << "  \"accessToken\": \"" << jsonEscape(s.accessToken) << "\",\n"
     << "  \"jwtToken\": \"" << jsonEscape(s.jwtToken) << "\"\n"
     << "}\n";
  return writeTextFile(path, ss.str()) && saveActiveUser(s.userId);
}

std::optional<AccountSession> AccountVault::loadSession(const std::string& userId) const {
  auto text = readTextFile(accountDir(userId) / "session.enc");
  if (!text) return std::nullopt;
  AccountSession s;
  s.userId = extractJsonString(*text, "userId").value_or("");
  s.teamId = extractJsonString(*text, "teamId").value_or("");
  s.userName = extractJsonString(*text, "userName").value_or("");
  s.countryCode = extractJsonString(*text, "countryCode").value_or("CN");
  s.realName = extractJsonBool(*text, "realName").value_or(false);
  s.accessToken = extractJsonString(*text, "accessToken").value_or("");
  s.jwtToken = extractJsonString(*text, "jwtToken").value_or("");
  if (s.userId.empty()) return std::nullopt;
  return s;
}

bool AccountVault::saveCredentialFiles(const std::string& userId,
                                       const std::string& p12Bytes,
                                       const std::string& cerPem,
                                       const CertMeta& meta) const {
  const auto dir = accountDir(userId);
  if (!writeTextFile(dir / "keystore.p12", p12Bytes)) return false;
  if (!writeTextFile(dir / "cert.cer", cerPem)) return false;
  std::ostringstream ss;
  ss << "{\n"
     << "  \"certId\": \"" << jsonEscape(meta.certId) << "\",\n"
     << "  \"certName\": \"" << jsonEscape(meta.certName) << "\",\n"
     << "  \"certDerSha256\": \"" << jsonEscape(RegistryStore::normalizeHexUpper(meta.certDerSha256)) << "\",\n"
     << "  \"notBefore\": " << meta.notBefore << ",\n"
     << "  \"notAfter\": " << meta.notAfter << ",\n"
     << "  \"validDays\": " << meta.validDays << "\n"
     << "}\n";
  return writeTextFile(dir / "cert_meta.json", ss.str());
}

bool AccountVault::hasLocalP12(const std::string& userId) const {
  std::error_code ec;
  return std::filesystem::exists(accountDir(userId) / "keystore.p12", ec);
}

std::optional<CertMeta> AccountVault::loadCertMeta(const std::string& userId) const {
  auto text = readTextFile(accountDir(userId) / "cert_meta.json");
  if (!text) return std::nullopt;
  CertMeta m;
  m.certId = extractJsonString(*text, "certId").value_or("");
  m.certName = extractJsonString(*text, "certName").value_or("");
  m.certDerSha256 = extractJsonString(*text, "certDerSha256").value_or("");
  m.notBefore = extractJsonInt(*text, "notBefore").value_or(0);
  m.notAfter = extractJsonInt(*text, "notAfter").value_or(0);
  m.validDays = static_cast<int>(extractJsonInt(*text, "validDays").value_or(365));
  if (m.certDerSha256.empty()) return std::nullopt;
  return m;
}

bool AccountVault::signOut(const std::string& userId, bool keepP12) const {
  std::error_code ec;
  if (!saveActiveUser("")) return false;
  const auto dir = accountDir(userId);
  if (keepP12) {
    std::filesystem::remove(dir / "session.enc", ec);
    return !ec;
  }
  std::filesystem::remove_all(dir, ec);
  return !ec;
}

} // namespace arkdock
