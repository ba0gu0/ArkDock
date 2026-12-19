#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace arkdock {

struct CertMeta {
  std::string certId;
  std::string certName;
  std::string certDerSha256; // uppercase 64-hex DER SHA-256
  int64_t notBefore = 0;
  int64_t notAfter = 0;
  int validDays = 365;
};

struct AccountSession {
  std::string userId;
  std::string teamId;
  std::string userName;
  std::string countryCode = "CN";
  bool realName = false;
  std::string accessToken;
  std::string jwtToken;
};

struct RegistryApp {
  std::string bundleName;
  std::string originalBundleName;
  std::string displayName;
  std::string sourceType; // "repo" | "local_import" | "self"
  std::string sourceUrl;
  std::string repoAppId;
  std::string versionName;
  int64_t versionCode = 0;
  std::string hapSha256;
  std::string cachedHapPath;
  std::string signedByUserId;
  std::string certId;
  std::string certDerSha256;
  int64_t certNotAfter = 0;
  int64_t profileNotAfter = 0;
  int validDays = 365;
  std::string installedBy; // "desktop" | "mobile"
  int64_t installedAt = 0;
  int64_t updatedAt = 0;
  bool autoRenew = true;
  bool uninstalled = false;
};

struct DeviceRegistry {
  int schemaVersion = 1;
  std::string deviceUdid;
  std::vector<RegistryApp> apps;
};

struct InstalledPkgInfo {
  std::string bundleName;
  std::string versionName;
  int64_t versionCode = 0;
  std::string fingerprint;      // uppercase DER SHA-256 from bm dump
  std::string appIdentifier;
  std::string appProvisionType; // "debug" | "release"
};

enum class CollisionAction {
  DirectInstall,
  SameCertUpgrade,
  ConflictRequireGate
};

struct CollisionResult {
  CollisionAction action = CollisionAction::DirectInstall;
  std::string suggestedCoexistBundle;
  std::string reason;
};

enum class RenewTrack {
  Long365Days,
  Short14Days
};

struct RenewEvaluation {
  std::string bundleName;
  RenewTrack track = RenewTrack::Long365Days;
  int64_t remainingSeconds = 0;
  bool expired = false;
  bool needsPrestage = false;
  bool isSelf = false;
};

struct SourceApp {
  std::string id;
  std::string name;
  std::string category;
  std::string originalBundleName;
  std::string summary;
  std::string sourceRepo;
  std::string sourceUrl;
  std::string updateUrl;
  std::string license;
  std::string versionName;
  int64_t versionCode = 0;
  int minApiVersion = 12;
  std::string signCompatibility; // "full" | "trimmed" | "manual_acl"
  bool hasNativeSo = false;
  std::string hapUrl;
  std::string sha256;
  int64_t sizeBytes = 0;
};

struct SourceManifest {
  int schemaVersion = 1;
  std::string repoName;
  std::string repoUrl;
  int64_t updatedAt = 0;
  std::vector<SourceApp> apps;
};

} // namespace arkdock
