#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace arkdock {

struct ReleaseAssetInput {
  std::string name;
  std::string url;
  int64_t sizeBytes = 0;
  std::string keyHint;
};

struct ReleaseCandidateInput {
  std::string tag;
  bool prerelease = false;
  bool draft = false;
  std::vector<ReleaseAssetInput> assets;
};

struct ReleaseDecision {
  bool ok = false;
  bool allowPrerelease = false;
  std::string latestVersion;
  std::string downloadUrl;
  std::string assetName;
  int64_t sizeBytes = 0;
  int bestScore = 0;
  bool hasUpdate = false;
  std::string upstreamVersionNoHap;
  std::string status = "unavailable";
  std::string error;
};

class ReleasePolicy {
public:
  static std::string normalizeVersion(const std::string& ver);
  static bool isValidVersion(const std::string& ver, bool stableOnly);
  static bool isPrereleaseVersion(const std::string& ver);
  static int compareVersions(const std::string& a, const std::string& b);
  static bool isNewerVersion(const std::string& remoteVer, const std::string& installedVer);
  static bool matchesExpectedHapVersion(const std::string& hapVer, const std::string& expectedVer);
  static bool shouldAllowPrerelease(
      const std::string& installedVer,
      const std::string& catalogVer,
      const std::string& tagHint = "");

  static int scoreAsset(
      const std::string& filename,
      const std::string& patternHint = "",
      const std::string& keyHint = "");

  static ReleaseDecision selectRelease(
      const std::vector<ReleaseCandidateInput>& releases,
      bool allowPrerelease,
      const std::string& installedVer = "",
      const std::string& patternHint = "",
      const std::string& upstreamLatestHint = "",
      bool rejectAmbiguousTie = false);

  static std::string evaluateReleaseJson(const std::string& requestJson);
};

} // namespace arkdock
