#pragma once

#include "arkdock/types.hpp"

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace arkdock {

class RenewPolicy {
public:
  static constexpr const char* kOverwriteConfirmPhrase = "确认覆盖";

  static RenewTrack classifyTrack(bool realName, int validDays);
  static int prestageThresholdDays(RenewTrack track);
  static std::vector<int> notifyLadderHours(RenewTrack track);

  static bool shouldOfferSeamlessUpgrade(bool prevRealName, bool nowRealName);

  static RenewEvaluation evaluateApp(const RegistryApp& app,
                                     bool realName,
                                     int64_t nowUnix);

  // Ironclad queue order: all normal apps first (sorted by urgency),
  // ArkDock self ("sourceType == self") ALWAYS strictly last.
  static std::vector<RegistryApp> buildRenewalQueue(
      const std::vector<RegistryApp>& apps,
      bool realName,
      int64_t nowUnix);

  // Collision check before bm install
  static CollisionResult evaluateCollision(
      const std::string& targetBundleName,
      const std::optional<InstalledPkgInfo>& existing,
      const std::string& currentCertDerSha256);

  // Exact 4-character destructive overwrite confirmation gate
  static bool isExactOverwriteConfirmation(const std::string& userInput);
};

} // namespace arkdock
