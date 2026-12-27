#pragma once

#include "arkdock/types.hpp"

#include <filesystem>
#include <optional>
#include <string>
#include <vector>

namespace arkdock {

class AccountVault {
public:
  explicit AccountVault(std::filesystem::path baseDir);

  std::filesystem::path accountDir(const std::string& userId) const;
  bool saveActiveUser(const std::string& userId) const;
  std::optional<std::string> activeUser() const;

  bool saveSession(const AccountSession& session) const;
  std::optional<AccountSession> loadSession(const std::string& userId) const;

  bool saveCredentialFiles(const std::string& userId,
                           const std::string& p12Bytes,
                           const std::string& cerPem,
                           const CertMeta& meta) const;
  bool hasLocalP12(const std::string& userId) const;
  std::optional<CertMeta> loadCertMeta(const std::string& userId) const;

  // Sign out: always deletes session & clears active_account.
  // If keepP12 == true, keystore.p12 / cert.cer / cert_meta.json remain for SHA-256 reuse.
  // If keepP12 == false, wipes accounts/<userId>/ completely.
  bool signOut(const std::string& userId, bool keepP12) const;

private:
  std::filesystem::path baseDir_;
};

class RegistryStore {
public:
  static std::string normalizeHexUpper(const std::string& hex);

  // Merge two DeviceRegistry snapshots using Last-Write-Wins on updatedAt.
  static DeviceRegistry mergeLww(const DeviceRegistry& localReg,
                                 const DeviceRegistry& remoteReg);

  // Cross-check registry against bm dump -a output:
  // - Auto-adopt unknown packages whose fingerprint matches currentCertDerSha256.
  // - Mark missing packages as uninstalled.
  static DeviceRegistry reconcileWithBmDump(
      const DeviceRegistry& current,
      const std::vector<InstalledPkgInfo>& devicePkgs,
      const std::string& currentCertDerSha256,
      const std::string& currentUserId,
      int64_t nowUnix);

  static bool saveToFile(const std::filesystem::path& filePath,
                         const DeviceRegistry& reg);
  static std::optional<DeviceRegistry> loadFromFile(
      const std::filesystem::path& filePath);
};

} // namespace arkdock
