#include "arkdock/renew_policy.hpp"
#include "arkdock/vault.hpp"

#include <algorithm>

namespace arkdock {
namespace {
constexpr int64_t kSecondsPerDay = 86400;
} // namespace

RenewTrack RenewPolicy::classifyTrack(bool realName, int validDays) {
  if (!realName || validDays <= 30) {
    return RenewTrack::Short14Days;
  }
  return RenewTrack::Long365Days;
}

int RenewPolicy::prestageThresholdDays(RenewTrack track) {
  return track == RenewTrack::Short14Days ? 4 : 14;
}

std::vector<int> RenewPolicy::notifyLadderHours(RenewTrack track) {
  if (track == RenewTrack::Short14Days) {
    // 4d, 2d, 1d, 6h
    return {96, 48, 24, 6};
  }
  // 14d, 7d, 3d, 1d
  return {336, 168, 72, 24};
}

bool RenewPolicy::shouldOfferSeamlessUpgrade(bool prevRealName, bool nowRealName) {
  return !prevRealName && nowRealName;
}

RenewEvaluation RenewPolicy::evaluateApp(const RegistryApp& app,
                                         bool realName,
                                         int64_t nowUnix) {
  RenewEvaluation ev;
  ev.bundleName = app.bundleName;
  ev.track = classifyTrack(realName, app.validDays);
  ev.isSelf = (app.sourceType == "self");

  int64_t effectiveNotAfter = app.profileNotAfter;
  if (app.certNotAfter > 0 && (effectiveNotAfter <= 0 || app.certNotAfter < effectiveNotAfter)) {
    effectiveNotAfter = app.certNotAfter;
  }
  ev.remainingSeconds = effectiveNotAfter - nowUnix;
  ev.expired = (ev.remainingSeconds <= 0);
  const int64_t thresholdSec = static_cast<int64_t>(prestageThresholdDays(ev.track)) * kSecondsPerDay;
  ev.needsPrestage = app.autoRenew && !app.uninstalled && (ev.remainingSeconds <= thresholdSec);
  return ev;
}

std::vector<RegistryApp> RenewPolicy::buildRenewalQueue(
    const std::vector<RegistryApp>& apps,
    bool realName,
    int64_t nowUnix) {
  struct Item {
    RegistryApp app;
    RenewEvaluation eval;
  };
  std::vector<Item> pending;
  for (const auto& a : apps) {
    auto ev = evaluateApp(a, realName, nowUnix);
    if (ev.needsPrestage) {
      pending.push_back({a, ev});
    }
  }
  std::stable_sort(pending.begin(), pending.end(), [](const Item& lhs, const Item& rhs) {
    // Ironclad rule: ArkDock self ALWAYS strictly last
    if (lhs.eval.isSelf != rhs.eval.isSelf) {
      return !lhs.eval.isSelf;
    }
    return lhs.eval.remainingSeconds < rhs.eval.remainingSeconds;
  });

  std::vector<RegistryApp> ordered;
  ordered.reserve(pending.size());
  for (auto& item : pending) {
    ordered.push_back(std::move(item.app));
  }
  return ordered;
}

CollisionResult RenewPolicy::evaluateCollision(
    const std::string& targetBundleName,
    const std::optional<InstalledPkgInfo>& existing,
    const std::string& currentCertDerSha256) {
  CollisionResult res;
  res.suggestedCoexistBundle = targetBundleName + ".arkdock";

  if (!existing.has_value()) {
    res.action = CollisionAction::DirectInstall;
    res.reason = "设备上未安装同包名应用，可直接原包名安装。";
    return res;
  }

  const std::string curFp = RegistryStore::normalizeHexUpper(currentCertDerSha256);
  const std::string devFp = RegistryStore::normalizeHexUpper(existing->fingerprint);

  if (!curFp.empty() && curFp == devFp) {
    res.action = CollisionAction::SameCertUpgrade;
    res.reason = "设备已有版本与当前 ArkDock 调试证书指纹一致，可保留数据无损覆盖升级。";
    return res;
  }

  res.action = CollisionAction::ConflictRequireGate;
  res.reason = "签名指纹与当前 ArkDock 证书不一致，强制覆盖需先卸载并清空原应用数据。";
  return res;
}

bool RenewPolicy::isExactOverwriteConfirmation(const std::string& userInput) {
  return userInput == kOverwriteConfirmPhrase;
}

} // namespace arkdock
