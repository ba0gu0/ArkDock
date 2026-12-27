#include "arkdock/release_policy.hpp"
#include "mini_json.hpp"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <sstream>

namespace arkdock {
namespace {

struct PreIdent {
  bool isNum = false;
  uint64_t numVal = 0;
  std::string textVal;
};

struct ParsedVersion {
  std::vector<uint64_t> core;
  std::vector<PreIdent> prerelease;
  bool hasDigits = false;
};

std::string toLowerAscii(const std::string& s) {
  std::string out;
  out.reserve(s.size());
  for (unsigned char c : s) {
    out.push_back(static_cast<char>(std::tolower(c)));
  }
  return out;
}

std::string trimAscii(const std::string& s) {
  size_t b = 0;
  while (b < s.size() && std::isspace(static_cast<unsigned char>(s[b]))) ++b;
  size_t e = s.size();
  while (e > b && std::isspace(static_cast<unsigned char>(s[e - 1]))) --e;
  return s.substr(b, e - b);
}

int preStageRank(const std::string& s) {
  if (s == "dev" || s == "nightly" || s == "snapshot" || s == "canary") return 0;
  if (s == "alpha" || s == "a") return 1;
  if (s == "beta" || s == "b") return 2;
  if (s == "exp" || s == "pre" || s == "preview") return 3;
  if (s == "rc") return 4;
  return -1;
}

void pushPreTokens(const std::string& raw, std::vector<PreIdent>& out) {
  size_t i = 0;
  while (i < raw.size()) {
    while (i < raw.size() && (raw[i] == '.' || raw[i] == '_' || raw[i] == '-')) ++i;
    size_t start = i;
    while (i < raw.size() && raw[i] != '.' && raw[i] != '_' && raw[i] != '-') ++i;
    if (start == i) continue;
    std::string part = raw.substr(start, i - start);
    std::string cur;
    bool curIsDigit = false;
    bool hasCur = false;
    for (unsigned char ch : part) {
      bool isD = std::isdigit(ch) != 0;
      if (hasCur && curIsDigit != isD) {
        PreIdent id;
        id.isNum = curIsDigit;
        if (curIsDigit) id.numVal = std::strtoull(cur.c_str(), nullptr, 10);
        else id.textVal = toLowerAscii(cur);
        out.push_back(std::move(id));
        cur.clear();
      }
      cur.push_back(static_cast<char>(ch));
      curIsDigit = isD;
      hasCur = true;
    }
    if (hasCur && !cur.empty()) {
      PreIdent id;
      id.isNum = curIsDigit;
      if (curIsDigit) id.numVal = std::strtoull(cur.c_str(), nullptr, 10);
      else id.textVal = toLowerAscii(cur);
      out.push_back(std::move(id));
    }
  }
}

ParsedVersion parseSemver(const std::string& ver) {
  ParsedVersion out;
  std::string norm = ReleasePolicy::normalizeVersion(ver);
  size_t plusPos = norm.find('+');
  std::string noBuild = trimAscii(plusPos == std::string::npos ? norm : norm.substr(0, plusPos));
  size_t dashPos = noBuild.find('-');
  std::string mainPart = dashPos == std::string::npos ? noBuild : noBuild.substr(0, dashPos);
  std::string dashPre = dashPos == std::string::npos ? "" : noBuild.substr(dashPos + 1);

  std::string inlinePre;
  size_t pos = 0;
  while (pos <= mainPart.size()) {
    size_t dot = mainPart.find('.', pos);
    std::string seg = dot == std::string::npos ? mainPart.substr(pos) : mainPart.substr(pos, dot - pos);
    size_t dEnd = 0;
    while (dEnd < seg.size() && std::isdigit(static_cast<unsigned char>(seg[dEnd]))) ++dEnd;
    if (dEnd > 0) {
      out.hasDigits = true;
      out.core.push_back(std::strtoull(seg.substr(0, dEnd).c_str(), nullptr, 10));
    }
    if (dEnd < seg.size()) {
      if (!inlinePre.empty()) inlinePre.push_back('.');
      inlinePre += seg.substr(dEnd);
    }
    if (dot == std::string::npos) break;
    pos = dot + 1;
  }
  if (!inlinePre.empty()) pushPreTokens(inlinePre, out.prerelease);
  if (!dashPre.empty()) pushPreTokens(dashPre, out.prerelease);
  return out;
}

bool wildcardMatches(const std::string& pattern, const std::string& text) {
  std::string p = toLowerAscii(pattern);
  std::string t = toLowerAscii(text);
  size_t pi = 0, ti = 0, star = std::string::npos, match = 0;
  while (ti < t.size()) {
    if (pi < p.size() && p[pi] == t[ti]) {
      ++pi; ++ti;
    } else if (pi < p.size() && p[pi] == '*') {
      star = pi++; match = ti;
    } else if (star != std::string::npos) {
      pi = star + 1; ti = ++match;
    } else {
      return false;
    }
  }
  while (pi < p.size() && p[pi] == '*') ++pi;
  return pi == p.size();
}

bool endsWithAscii(const std::string& s, const std::string& suf) {
  return s.size() >= suf.size() && s.compare(s.size() - suf.size(), suf.size(), suf) == 0;
}

std::string jsonEscape(const std::string& raw) {
  std::string out;
  out.reserve(raw.size() + 8);
  for (unsigned char c : raw) {
    if (c == '\\') out += "\\\\";
    else if (c == '"') out += "\\\"";
    else if (c == '\n') out += "\\n";
    else if (c == '\r') out += "\\r";
    else if (c == '\t') out += "\\t";
    else if (c >= 0x20) out.push_back(static_cast<char>(c));
  }
  return out;
}

} // namespace

std::string ReleasePolicy::normalizeVersion(const std::string& ver) {
  std::string t = trimAscii(ver);
  if (!t.empty() && (t[0] == 'v' || t[0] == 'V')) t.erase(0, 1);
  return t;
}

bool ReleasePolicy::isValidVersion(const std::string& ver, bool stableOnly) {
  std::string v = normalizeVersion(ver);
  if (v.empty()) return false;
  size_t plus = v.find('+');
  std::string mainAndPre = plus == std::string::npos ? v : v.substr(0, plus);
  if (plus != std::string::npos) {
    std::string build = v.substr(plus + 1);
    if (build.empty()) return false;
    for (unsigned char c : build) {
      if (!std::isalnum(c) && c != '.' && c != '-') return false;
    }
  }
  size_t i = 0;
  int groups = 0;
  while (i < mainAndPre.size() && groups < 5) {
    size_t dStart = i;
    while (i < mainAndPre.size() && std::isdigit(static_cast<unsigned char>(mainAndPre[i]))) ++i;
    size_t dLen = i - dStart;
    if (dLen == 0 || dLen > 10) return false;
    ++groups;
    if (i < mainAndPre.size() && mainAndPre[i] == '.') {
      ++i;
      if (i == mainAndPre.size()) return false;
      continue;
    }
    break;
  }
  if (groups == 0) return false;
  if (i == mainAndPre.size()) return true;
  if (stableOnly) return false;
  if (mainAndPre[i] == '-') ++i;
  if (i >= mainAndPre.size() || !std::isalnum(static_cast<unsigned char>(mainAndPre[i]))) return false;
  for (; i < mainAndPre.size(); ++i) {
    unsigned char c = static_cast<unsigned char>(mainAndPre[i]);
    if (!std::isalnum(c) && c != '.' && c != '-' && c != '_') return false;
  }
  return true;
}

bool ReleasePolicy::isPrereleaseVersion(const std::string& ver) {
  ParsedVersion p = parseSemver(ver);
  return p.hasDigits && !p.prerelease.empty();
}

int ReleasePolicy::compareVersions(const std::string& a, const std::string& b) {
  ParsedVersion pa = parseSemver(a);
  ParsedVersion pb = parseSemver(b);
  size_t maxCore = std::max(pa.core.size(), pb.core.size());
  for (size_t i = 0; i < maxCore; ++i) {
    uint64_t va = i < pa.core.size() ? pa.core[i] : 0;
    uint64_t vb = i < pb.core.size() ? pb.core[i] : 0;
    if (va != vb) return va > vb ? 1 : -1;
  }
  bool aStable = pa.prerelease.empty();
  bool bStable = pb.prerelease.empty();
  if (aStable && bStable) return 0;
  if (aStable != bStable) return aStable ? 1 : -1;
  size_t minPre = std::min(pa.prerelease.size(), pb.prerelease.size());
  for (size_t i = 0; i < minPre; ++i) {
    const PreIdent& x = pa.prerelease[i];
    const PreIdent& y = pb.prerelease[i];
    if (x.isNum && y.isNum) {
      if (x.numVal != y.numVal) return x.numVal > y.numVal ? 1 : -1;
    } else if (x.isNum != y.isNum) {
      return x.isNum ? -1 : 1;
    } else {
      int rx = preStageRank(x.textVal);
      int ry = preStageRank(y.textVal);
      if (rx >= 0 && ry >= 0 && rx != ry) return rx > ry ? 1 : -1;
      if (x.textVal != y.textVal) return x.textVal > y.textVal ? 1 : -1;
    }
  }
  if (pa.prerelease.size() == pb.prerelease.size()) return 0;
  return pa.prerelease.size() > pb.prerelease.size() ? 1 : -1;
}

bool ReleasePolicy::isNewerVersion(const std::string& remoteVer, const std::string& installedVer) {
  std::string r = normalizeVersion(remoteVer);
  std::string l = normalizeVersion(installedVer);
  std::string rl = toLowerAscii(r);
  if (r.empty() || l.empty() || rl == "latest" || rl == "rolling" || rl == toLowerAscii(l)) {
    return false;
  }
  ParsedVersion pr = parseSemver(r);
  ParsedVersion pl = parseSemver(l);
  if (!pr.hasDigits || !pl.hasDigits) return false;
  return compareVersions(r, l) > 0;
}

bool ReleasePolicy::matchesExpectedHapVersion(const std::string& hapVer, const std::string& expectedVer) {
  if (compareVersions(hapVer, expectedVer) == 0) return true;
  if (isPrereleaseVersion(expectedVer) && !isPrereleaseVersion(hapVer)) {
    ParsedVersion ph = parseSemver(hapVer);
    ParsedVersion pe = parseSemver(expectedVer);
    if (!ph.hasDigits || !pe.hasDigits) return false;
    size_t maxCore = std::max(ph.core.size(), pe.core.size());
    for (size_t i = 0; i < maxCore; ++i) {
      uint64_t vh = i < ph.core.size() ? ph.core[i] : 0;
      uint64_t ve = i < pe.core.size() ? pe.core[i] : 0;
      if (vh != ve) return false;
    }
    return true;
  }
  return false;
}

bool ReleasePolicy::shouldAllowPrerelease(
    const std::string& installedVer,
    const std::string& catalogVer,
    const std::string& tagHint) {
  return isPrereleaseVersion(installedVer) ||
         isPrereleaseVersion(catalogVer) ||
         isPrereleaseVersion(tagHint);
}

int ReleasePolicy::scoreAsset(
    const std::string& filename,
    const std::string& patternHint,
    const std::string& keyHint) {
  std::string clean = filename;
  size_t q = clean.find_first_of("?#");
  if (q != std::string::npos) clean = clean.substr(0, q);
  std::string low = toLowerAscii(clean);
  bool isHap = endsWithAscii(low, ".hap");
  bool isHsp = endsWithAscii(low, ".hsp");
  bool isHar = endsWithAscii(low, ".har");
  bool isApp = endsWithAscii(low, ".app");
  if (!isHap && !isHsp && !isHar && !isApp) return -1000;
  if (low.find("x86") != std::string::npos || low.find("armeabi") != std::string::npos ||
      low.find("arm32") != std::string::npos || low.find("simulator") != std::string::npos ||
      low.find("emulator") != std::string::npos) {
    return -1000;
  }
  int score = 10;
  if (!patternHint.empty() && wildcardMatches(patternHint, clean)) score += 100;
  std::string kl = toLowerAscii(keyHint);
  if (kl.find("ohos") != std::string::npos || kl.find("harmony") != std::string::npos || kl == "mobile") {
    score += 50;
  }
  if (isHap) score += 20;
  else if (isHsp) score += 14;
  else if (isHar) score += 12;
  if (low.find("ohos") != std::string::npos || low.find("harmony") != std::string::npos) score += 40;
  if (low.find("unsigned") != std::string::npos) score += 16;
  if (low.find("arm64") != std::string::npos || low.find("aarch64") != std::string::npos) score += 10;
  if (low.find("debug") == std::string::npos) score += 4;
  return score;
}

ReleaseDecision ReleasePolicy::selectRelease(
    const std::vector<ReleaseCandidateInput>& releases,
    bool allowPrerelease,
    const std::string& installedVer,
    const std::string& patternHint,
    const std::string& upstreamLatestHint,
    bool rejectAmbiguousTie) {
  ReleaseDecision out;
  out.allowPrerelease = allowPrerelease;

  std::string highestUpstream;
  auto considerUpstream = [&](const std::string& ver, bool isPre) {
    std::string nv = normalizeVersion(ver);
    if (!isValidVersion(nv, false)) return;
    if (!allowPrerelease && (isPre || isPrereleaseVersion(nv))) return;
    if (highestUpstream.empty() || compareVersions(nv, highestUpstream) > 0) {
      highestUpstream = nv;
    }
  };
  if (!upstreamLatestHint.empty()) {
    considerUpstream(upstreamLatestHint, isPrereleaseVersion(upstreamLatestHint));
  }

  struct Picked {
    bool valid = false;
    std::string version;
    ReleaseAssetInput asset;
    int score = -1000;
  };
  Picked bestStable;
  Picked bestAny;
  bool sawAmbiguous = false;

  for (const auto& rel : releases) {
    if (rel.draft) continue;
    std::string nv = normalizeVersion(rel.tag);
    if (!isValidVersion(nv, false)) continue;
    bool isPre = rel.prerelease || isPrereleaseVersion(nv);
    considerUpstream(nv, isPre);

    int topScore = -1000;
    bool tied = false;
    const ReleaseAssetInput* topAsset = nullptr;
    for (const auto& a : rel.assets) {
      if (a.name.empty() || a.url.empty()) continue;
      int sc = scoreAsset(a.name, patternHint, a.keyHint);
      if (sc <= 0) continue;
      if (!topAsset || sc > topScore) {
        topAsset = &a;
        topScore = sc;
        tied = false;
      } else if (sc == topScore) {
        tied = true;
      }
    }
    if (!topAsset) continue;
    if (rejectAmbiguousTie && tied) {
      sawAmbiguous = true;
      continue;
    }
    auto updateBest = [&](Picked& slot) {
      if (!slot.valid || compareVersions(nv, slot.version) > 0) {
        slot.valid = true;
        slot.version = nv;
        slot.asset = *topAsset;
        slot.score = topScore;
      }
    };
    if (!isPre) updateBest(bestStable);
    updateBest(bestAny);
  }

  const Picked& chosen = allowPrerelease ? bestAny : (bestStable.valid ? bestStable : bestAny);
  if (!chosen.valid) {
    out.ok = false;
    out.status = "unavailable";
    out.upstreamVersionNoHap = highestUpstream;
    out.error = sawAmbiguous ? "存在多个安装包，请在电脑端选择" : "最近发布中未提供适用的 HAP";
    return out;
  }

  out.ok = true;
  out.latestVersion = chosen.version;
  out.downloadUrl = chosen.asset.url;
  out.assetName = chosen.asset.name;
  out.sizeBytes = chosen.asset.sizeBytes;
  out.bestScore = chosen.score;

  std::string instNorm = normalizeVersion(installedVer);
  if (!instNorm.empty()) {
    out.hasUpdate = isNewerVersion(out.latestVersion, instNorm);
  } else {
    out.hasUpdate = true;
  }
  if (!highestUpstream.empty() && isNewerVersion(highestUpstream, out.latestVersion)) {
    if (instNorm.empty() || isNewerVersion(highestUpstream, instNorm)) {
      size_t plus = highestUpstream.find('+');
      out.upstreamVersionNoHap = plus == std::string::npos ? highestUpstream : highestUpstream.substr(0, plus);
    }
  }
  if (out.hasUpdate) {
    out.status = "update_available";
  } else if (!out.upstreamVersionNoHap.empty()) {
    out.status = "upstream_no_hap";
  } else if (!instNorm.empty() && compareVersions(out.latestVersion, instNorm) < 0) {
    out.status = "local_newer";
  } else {
    out.status = "up_to_date";
  }
  return out;
}

std::string ReleasePolicy::evaluateReleaseJson(const std::string& requestJson) {
  detail::MiniJson root;
  detail::MiniJsonParser parser(requestJson);
  ReleaseDecision dec;
  if (!parser.parse(root) || root.kind != detail::MiniJson::Obj) {
    dec.error = "无效的发布决策请求 JSON";
  } else {
    std::string installedVer = root.get("installedVersion") ? root.get("installedVersion")->asStr() : "";
    std::string catalogVer = root.get("catalogVersion") ? root.get("catalogVersion")->asStr() : "";
    std::string tagHint = root.get("tagHint") ? root.get("tagHint")->asStr() : "";
    std::string patternHint = root.get("patternHint") ? root.get("patternHint")->asStr() : "";
    std::string upstreamHint = root.get("upstreamLatestHint") ? root.get("upstreamLatestHint")->asStr() : "";
    bool rejectTie = root.get("rejectAmbiguousTie") ? root.get("rejectAmbiguousTie")->asBool(false) : false;
    bool allowPre = root.get("allowPrerelease") && root.get("allowPrerelease")->kind == detail::MiniJson::Bool
        ? root.get("allowPrerelease")->asBool(false)
        : shouldAllowPrerelease(installedVer, catalogVer, tagHint);

    std::vector<ReleaseCandidateInput> list;
    if (const detail::MiniJson* rels = root.get("releases"); rels && rels->kind == detail::MiniJson::Arr) {
      for (const auto& r : rels->arr) {
        if (r.kind != detail::MiniJson::Obj) continue;
        ReleaseCandidateInput item;
        item.tag = r.get("tag") ? r.get("tag")->asStr() : "";
        item.prerelease = r.get("prerelease") ? r.get("prerelease")->asBool(false) : false;
        item.draft = r.get("draft") ? r.get("draft")->asBool(false) : false;
        if (const detail::MiniJson* as = r.get("assets"); as && as->kind == detail::MiniJson::Arr) {
          for (const auto& a : as->arr) {
            if (a.kind != detail::MiniJson::Obj) continue;
            ReleaseAssetInput ai;
            ai.name = a.get("name") ? a.get("name")->asStr() : "";
            ai.url = a.get("url") ? a.get("url")->asStr() : "";
            ai.sizeBytes = a.get("sizeBytes") ? a.get("sizeBytes")->asInt(0) : 0;
            ai.keyHint = a.get("keyHint") ? a.get("keyHint")->asStr() : "";
            item.assets.push_back(std::move(ai));
          }
        }
        list.push_back(std::move(item));
      }
    }
    dec = selectRelease(list, allowPre, installedVer, patternHint, upstreamHint, rejectTie);
  }
  std::ostringstream ss;
  ss << "{\"ok\":" << (dec.ok ? "true" : "false")
     << ",\"allowPrerelease\":" << (dec.allowPrerelease ? "true" : "false")
     << ",\"latestVersion\":\"" << jsonEscape(dec.latestVersion) << "\""
     << ",\"downloadUrl\":\"" << jsonEscape(dec.downloadUrl) << "\""
     << ",\"assetName\":\"" << jsonEscape(dec.assetName) << "\""
     << ",\"sizeBytes\":" << dec.sizeBytes
     << ",\"bestScore\":" << dec.bestScore
     << ",\"hasUpdate\":" << (dec.hasUpdate ? "true" : "false")
     << ",\"upstreamVersionNoHap\":\"" << jsonEscape(dec.upstreamVersionNoHap) << "\""
     << ",\"status\":\"" << jsonEscape(dec.status) << "\""
     << ",\"error\":\"" << jsonEscape(dec.error) << "\"}";
  return ss.str();
}

} // namespace arkdock
