#pragma once

#include "arkdock/types.hpp"

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <vector>

namespace arkdock {

class SourceParser {
public:
  static std::string sha256Hex(const uint8_t* data, size_t len);
  static std::optional<std::string> sha256FileHex(
      const std::filesystem::path& filePath);
  static bool verifySha256(const std::filesystem::path& filePath,
                           const std::string& expectedHex);

  // Parse ArkDock source.json manifest
  static std::optional<SourceManifest> parseManifestJson(
      const std::string& jsonText);

  static std::vector<SourceApp> filterByCompatibility(
      const SourceManifest& manifest,
      const std::string& compatFilter);
};

} // namespace arkdock
