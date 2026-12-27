#pragma once

#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

namespace arkdock {

struct HapMetaInfo {
  bool ok = false;
  std::string bundleName;
  std::string versionName;
  int64_t versionCode = 0;
  int minApiVersion = 0;
  bool isDebugBuild = false;
  bool hasNativeSo = false;
  std::vector<std::string> nativeLibs;
  int64_t fileSizeBytes = 0;
  std::vector<std::string> requestPermissions;
  std::vector<std::string> autoAclPermissions;
  std::vector<std::string> restrictedPermissions;
  std::string aclRiskLevel = "safe"; // "safe" | "auto_acl" | "restricted"
  std::string suggestedCoexistBundle;
  std::string error;
};

struct HapRewriteSummary {
  bool ok = false;
  std::string oldBundleName;
  std::string newBundleName;
  uint32_t entriesCopied = 0;
  uint32_t entriesRewritten = 0;
  uint32_t abcPatchedFiles = 0;
  uint32_t abcPatchedHits = 0;
  uint32_t textPatchedFiles = 0;
  uint32_t textPatchedHits = 0;
  std::vector<std::string> unpatchedBinaryHits;
  int64_t outputBytes = 0;
  std::string error;
};

class HapInspector {
public:
  // Generate a same-length coexist bundleName (e.g. com.clashh.app -> com.clashh.apq)
  static std::string suggestCoexistBundleName(const std::string& origBundleName);

  // Parse a .hap (ZIP) archive and extract module.json metadata, native .so list, and ACL pre-check.
  static HapMetaInfo inspectHap(const std::filesystem::path& hapPath);

  // Comprehensive bundle rename: module.json, pack.info, all *.abc (same-length + Adler-32),
  // all text metadata (*.json/*.xml/etc.), plus read-only binary audit for .so/resources.index.
  static HapRewriteSummary rewriteBundleNameDetailed(const std::filesystem::path& inputHap,
                                                     const std::filesystem::path& outputHap,
                                                     const std::string& newBundleName);

  // Backward-compatible wrapper around rewriteBundleNameDetailed.
  static bool rewriteBundleName(const std::filesystem::path& inputHap,
                                const std::filesystem::path& outputHap,
                                const std::string& newBundleName,
                                std::string& outError);
};

} // namespace arkdock
