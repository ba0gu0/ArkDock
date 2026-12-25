#include "arkdock/hap_inspector.hpp"
#include "arkdock/hdc_discover.hpp"
#include "arkdock/release_policy.hpp"
#include "arkdock/renew_policy.hpp"
#include "napi/native_api.h"

#include <string>
#include <vector>

static std::string getUtf8String(napi_env env, napi_value val) {
  size_t len = 0;
  napi_get_value_string_utf8(env, val, nullptr, 0, &len);
  std::string out(len, '\0');
  if (len > 0) {
    napi_get_value_string_utf8(env, val, out.data(), len + 1, &len);
  }
  return out;
}

static napi_value createStringArray(napi_env env, const std::vector<std::string>& items) {
  napi_value arr = nullptr;
  napi_create_array_with_length(env, items.size(), &arr);
  for (size_t i = 0; i < items.size(); ++i) {
    napi_value item = nullptr;
    napi_create_string_utf8(env, items[i].c_str(), NAPI_AUTO_LENGTH, &item);
    napi_set_element(env, arr, static_cast<uint32_t>(i), item);
  }
  return arr;
}

static napi_value ClassifyRenewTrack(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  bool realName = false;
  int32_t validDays = 14;
  if (argc >= 1) napi_get_value_bool(env, args[0], &realName);
  if (argc >= 2) napi_get_value_int32(env, args[1], &validDays);
  auto track = arkdock::RenewPolicy::classifyTrack(realName, validDays);
  const char* label = (track == arkdock::RenewTrack::Long365Days) ? "long_365" : "short_14";
  napi_value result = nullptr;
  napi_create_string_utf8(env, label, NAPI_AUTO_LENGTH, &result);
  return result;
}

static napi_value ScanLoopbackHdc(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  int32_t startPort = 30000;
  int32_t endPort = 49999;
  if (argc >= 1) napi_get_value_int32(env, args[0], &startPort);
  if (argc >= 2) napi_get_value_int32(env, args[1], &endPort);

  auto res = arkdock::HdcDiscover::scanLoopbackRange(
      static_cast<uint16_t>(startPort), static_cast<uint16_t>(endPort), 64, 30);

  napi_value obj = nullptr;
  napi_create_object(env, &obj);
  napi_value vFound = nullptr, vPort = nullptr, vMs = nullptr;
  napi_get_boolean(env, res.found, &vFound);
  napi_create_int32(env, res.port, &vPort);
  napi_create_int32(env, res.elapsedMs, &vMs);
  napi_set_named_property(env, obj, "found", vFound);
  napi_set_named_property(env, obj, "port", vPort);
  napi_set_named_property(env, obj, "elapsedMs", vMs);
  return obj;
}

static napi_value ProbeLoopbackHdc(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  int32_t port = 0;
  if (argc >= 1) napi_get_value_int32(env, args[0], &port);

  bool ok = false;
  if (port > 0 && port <= 65535) {
    auto res = arkdock::HdcDiscover::scanLoopbackRange(
        static_cast<uint16_t>(port), static_cast<uint16_t>(port), 1, 150);
    ok = res.found;
  }
  napi_value result = nullptr;
  napi_get_boolean(env, ok, &result);
  return result;
}

static napi_value SuggestCoexistBundleName(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string orig = argc >= 1 ? getUtf8String(env, args[0]) : "";
  std::string suggested = arkdock::HapInspector::suggestCoexistBundleName(orig);
  napi_value result = nullptr;
  napi_create_string_utf8(env, suggested.c_str(), NAPI_AUTO_LENGTH, &result);
  return result;
}

static napi_value InspectHap(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string path = argc >= 1 ? getUtf8String(env, args[0]) : "";
  auto meta = arkdock::HapInspector::inspectHap(path);

  napi_value obj = nullptr;
  napi_create_object(env, &obj);

  napi_value vOk = nullptr, vBundle = nullptr, vVer = nullptr, vVerCode = nullptr;
  napi_value vMinApi = nullptr, vDebug = nullptr, vSo = nullptr, vSoCount = nullptr;
  napi_value vFileSize = nullptr, vRisk = nullptr, vSuggested = nullptr, vError = nullptr;

  napi_get_boolean(env, meta.ok, &vOk);
  napi_create_string_utf8(env, meta.bundleName.c_str(), NAPI_AUTO_LENGTH, &vBundle);
  napi_create_string_utf8(env, meta.versionName.c_str(), NAPI_AUTO_LENGTH, &vVer);
  napi_create_int64(env, meta.versionCode, &vVerCode);
  napi_create_int32(env, meta.minApiVersion, &vMinApi);
  napi_get_boolean(env, meta.isDebugBuild, &vDebug);
  napi_get_boolean(env, meta.hasNativeSo, &vSo);
  napi_create_int32(env, static_cast<int32_t>(meta.nativeLibs.size()), &vSoCount);
  napi_create_int64(env, meta.fileSizeBytes, &vFileSize);
  napi_create_string_utf8(env, meta.aclRiskLevel.c_str(), NAPI_AUTO_LENGTH, &vRisk);
  napi_create_string_utf8(env, meta.suggestedCoexistBundle.c_str(), NAPI_AUTO_LENGTH, &vSuggested);
  napi_create_string_utf8(env, meta.error.c_str(), NAPI_AUTO_LENGTH, &vError);

  napi_set_named_property(env, obj, "ok", vOk);
  napi_set_named_property(env, obj, "bundleName", vBundle);
  napi_set_named_property(env, obj, "versionName", vVer);
  napi_set_named_property(env, obj, "versionCode", vVerCode);
  napi_set_named_property(env, obj, "minApiVersion", vMinApi);
  napi_set_named_property(env, obj, "isDebugBuild", vDebug);
  napi_set_named_property(env, obj, "hasNativeSo", vSo);
  napi_set_named_property(env, obj, "nativeLibCount", vSoCount);
  napi_set_named_property(env, obj, "fileSizeBytes", vFileSize);
  napi_set_named_property(env, obj, "requestPermissions", createStringArray(env, meta.requestPermissions));
  napi_set_named_property(env, obj, "autoAclPermissions", createStringArray(env, meta.autoAclPermissions));
  napi_set_named_property(env, obj, "restrictedPermissions", createStringArray(env, meta.restrictedPermissions));
  napi_set_named_property(env, obj, "aclRiskLevel", vRisk);
  napi_set_named_property(env, obj, "suggestedCoexistBundle", vSuggested);
  napi_set_named_property(env, obj, "error", vError);
  return obj;
}

static napi_value RewriteHapBundle(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value args[3] = {nullptr, nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string inPath = argc >= 1 ? getUtf8String(env, args[0]) : "";
  std::string outPath = argc >= 2 ? getUtf8String(env, args[1]) : "";
  std::string newBundle = argc >= 3 ? getUtf8String(env, args[2]) : "";

  auto res = arkdock::HapInspector::rewriteBundleNameDetailed(inPath, outPath, newBundle);

  napi_value obj = nullptr;
  napi_create_object(env, &obj);
  napi_value vOk = nullptr, vOld = nullptr, vNew = nullptr, vAbcFiles = nullptr, vAbcHits = nullptr;
  napi_value vTxtFiles = nullptr, vTxtHits = nullptr, vBytes = nullptr, vErr = nullptr;

  napi_get_boolean(env, res.ok, &vOk);
  napi_create_string_utf8(env, res.oldBundleName.c_str(), NAPI_AUTO_LENGTH, &vOld);
  napi_create_string_utf8(env, res.newBundleName.c_str(), NAPI_AUTO_LENGTH, &vNew);
  napi_create_int32(env, static_cast<int32_t>(res.abcPatchedFiles), &vAbcFiles);
  napi_create_int32(env, static_cast<int32_t>(res.abcPatchedHits), &vAbcHits);
  napi_create_int32(env, static_cast<int32_t>(res.textPatchedFiles), &vTxtFiles);
  napi_create_int32(env, static_cast<int32_t>(res.textPatchedHits), &vTxtHits);
  napi_create_int64(env, res.outputBytes, &vBytes);
  napi_create_string_utf8(env, res.error.c_str(), NAPI_AUTO_LENGTH, &vErr);

  napi_set_named_property(env, obj, "ok", vOk);
  napi_set_named_property(env, obj, "oldBundleName", vOld);
  napi_set_named_property(env, obj, "newBundleName", vNew);
  napi_set_named_property(env, obj, "abcPatchedFiles", vAbcFiles);
  napi_set_named_property(env, obj, "abcPatchedHits", vAbcHits);
  napi_set_named_property(env, obj, "textPatchedFiles", vTxtFiles);
  napi_set_named_property(env, obj, "textPatchedHits", vTxtHits);
  napi_set_named_property(env, obj, "unpatchedBinaryHits", createStringArray(env, res.unpatchedBinaryHits));
  napi_set_named_property(env, obj, "outputBytes", vBytes);
  napi_set_named_property(env, obj, "error", vErr);
  return obj;
}

static napi_value CompareVersions(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string a = argc >= 1 ? getUtf8String(env, args[0]) : "";
  std::string b = argc >= 2 ? getUtf8String(env, args[1]) : "";
  napi_value result = nullptr;
  napi_create_int32(env, arkdock::ReleasePolicy::compareVersions(a, b), &result);
  return result;
}

static napi_value IsPrereleaseVersion(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string v = argc >= 1 ? getUtf8String(env, args[0]) : "";
  napi_value result = nullptr;
  napi_get_boolean(env, arkdock::ReleasePolicy::isPrereleaseVersion(v), &result);
  return result;
}

static napi_value MatchesExpectedHapVersion(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string hapVer = argc >= 1 ? getUtf8String(env, args[0]) : "";
  std::string expVer = argc >= 2 ? getUtf8String(env, args[1]) : "";
  napi_value result = nullptr;
  napi_get_boolean(env, arkdock::ReleasePolicy::matchesExpectedHapVersion(hapVer, expVer), &result);
  return result;
}

static napi_value EvaluateReleaseJson(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string req = argc >= 1 ? getUtf8String(env, args[0]) : "{}";
  std::string out = arkdock::ReleasePolicy::evaluateReleaseJson(req);
  napi_value result = nullptr;
  napi_create_string_utf8(env, out.c_str(), NAPI_AUTO_LENGTH, &result);
  return result;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
      {"classifyRenewTrack", nullptr, ClassifyRenewTrack, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"scanLoopbackHdc", nullptr, ScanLoopbackHdc, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"probeLoopbackHdc", nullptr, ProbeLoopbackHdc, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"suggestCoexistBundleName", nullptr, SuggestCoexistBundleName, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"inspectHap", nullptr, InspectHap, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"rewriteHapBundle", nullptr, RewriteHapBundle, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"compareVersions", nullptr, CompareVersions, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"isPrereleaseVersion", nullptr, IsPrereleaseVersion, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"matchesExpectedHapVersion", nullptr, MatchesExpectedHapVersion, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"evaluateReleaseJson", nullptr, EvaluateReleaseJson, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}
EXTERN_C_END

static napi_module arkdockModule = {
    1,
    0,
    nullptr,
    Init,
    "arkdock_mobile",
    nullptr,
    {0},
};

extern "C" __attribute__((constructor)) void RegisterArkDockModule(void) {
  napi_module_register(&arkdockModule);
}
