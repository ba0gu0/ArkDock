#include "arkdock/cred_inspector.hpp"
#include "arkdock/hap_inspector.hpp"
#include "arkdock/hdc_discover.hpp"
#include "arkdock/release_policy.hpp"
#include "arkdock/renew_policy.hpp"
#include "arkdock/lan_pair_crypto.hpp"
#include "arkdock/source_parser.hpp"
#include "arkdock/sync_crypto.hpp"
#include "arkdock/vault.hpp"

#include <cstdlib>
#include <fstream>
#include <iostream>
#include <sstream>

namespace {

std::string jsonEscape(const std::string& raw) {
  std::string out;
  out.reserve(raw.size() + 8);
  for (char c : raw) {
    if (c == '\\') out += "\\\\";
    else if (c == '"') out += "\\\"";
    else if (c == '\n') out += "\\n";
    else if (c == '\r') out += "\\r";
    else if (c == '\t') out += "\\t";
    else out += c;
  }
  return out;
}

std::string jsonStrArray(const std::vector<std::string>& items) {
  std::string out = "[";
  for (size_t i = 0; i < items.size(); ++i) {
    if (i > 0) out += ",";
    out += "\"" + jsonEscape(items[i]) + "\"";
  }
  out += "]";
  return out;
}

} // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    std::cerr << "Usage: arkdock_core_cli <sha256|check-confirm|encrypt-arksync|decrypt-arksync|verify-source|inspect-hap|rewrite-hap|inspect-cert|verify-p12|eval-release|scan-hdc>\n";
    return 2;
  }
  const std::string cmd = argv[1];

  if (cmd == "sha256" && argc == 3) {
    auto hex = arkdock::SourceParser::sha256FileHex(argv[2]);
    if (!hex) return 1;
    std::cout << *hex << "\n";
    return 0;
  }

  if (cmd == "check-confirm" && argc == 3) {
    bool ok = arkdock::RenewPolicy::isExactOverwriteConfirmation(argv[2]);
    std::cout << (ok ? "ALLOWED" : "DENIED") << "\n";
    return ok ? 0 : 1;
  }

  if (cmd == "encrypt-arksync" && argc == 5) {
    std::ifstream in(argv[2], std::ios::binary);
    if (!in) return 1;
    std::ostringstream ss;
    ss << in.rdbuf();
    auto file = arkdock::SyncCrypto::encryptWithPin(ss.str(), argv[3]);
    if (!file) return 1;
    auto blob = arkdock::SyncCrypto::serializeArkSync(*file);
    std::ofstream out(argv[4], std::ios::binary | std::ios::trunc);
    if (!out) return 1;
    out.write(reinterpret_cast<const char*>(blob.data()), static_cast<std::streamsize>(blob.size()));
    return out.good() ? 0 : 1;
  }

  if (cmd == "decrypt-arksync" && argc == 4) {
    std::ifstream in(argv[2], std::ios::binary);
    if (!in) return 1;
    std::vector<uint8_t> blob((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    auto parsed = arkdock::SyncCrypto::deserializeArkSync(blob);
    if (!parsed) return 1;
    auto pt = arkdock::SyncCrypto::decryptWithPin(*parsed, argv[3]);
    if (!pt) return 1;
    std::cout << *pt;
    return 0;
  }

  if (cmd == "verify-source" && argc == 3) {
    std::ifstream in(argv[2], std::ios::binary);
    if (!in) return 1;
    std::ostringstream ss;
    ss << in.rdbuf();
    auto manifest = arkdock::SourceParser::parseManifestJson(ss.str());
    if (!manifest) return 1;
    std::cout << manifest->repoName << " (" << manifest->apps.size() << " apps)\n";
    return 0;
  }

  if (cmd == "inspect-hap" && argc == 3) {
    auto meta = arkdock::HapInspector::inspectHap(argv[2]);
    if (!meta.ok) {
      std::cerr << "ERR: " << meta.error << "\n";
      return 1;
    }
    std::cout << "{\"bundleName\":\"" << jsonEscape(meta.bundleName)
              << "\",\"versionName\":\"" << jsonEscape(meta.versionName)
              << "\",\"versionCode\":" << meta.versionCode
              << ",\"minApiVersion\":" << meta.minApiVersion
              << ",\"hasNativeSo\":" << (meta.hasNativeSo ? "true" : "false")
              << ",\"nativeLibCount\":" << meta.nativeLibs.size()
              << ",\"aclRiskLevel\":\"" << jsonEscape(meta.aclRiskLevel)
              << "\",\"suggestedCoexistBundle\":\"" << jsonEscape(meta.suggestedCoexistBundle)
              << "\",\"requestPermissions\":" << jsonStrArray(meta.requestPermissions)
              << ",\"autoAclPermissions\":" << jsonStrArray(meta.autoAclPermissions)
              << ",\"restrictedPermissions\":" << jsonStrArray(meta.restrictedPermissions)
              << "}\n";
    return 0;
  }

  if (cmd == "rewrite-hap" && argc == 5) {
    std::string err;
    if (!arkdock::HapInspector::rewriteBundleName(argv[2], argv[3], argv[4], err)) {
      std::cerr << "ERR: " << err << "\n";
      return 1;
    }
    std::cout << "OK " << argv[3] << " -> " << argv[4] << "\n";
    return 0;
  }

  if (cmd == "inspect-cert" && (argc == 3 || argc == 5)) {
    std::filesystem::path p12Path = (argc == 5) ? std::filesystem::path(argv[3]) : std::filesystem::path{};
    std::string p12Pwd = (argc == 5) ? std::string(argv[4]) : std::string{};
    auto res = arkdock::CredInspector::inspectCertFile(argv[2], p12Path, p12Pwd);
    if (!res.ok) {
      std::cerr << "ERR: " << res.error << "\n";
      return 1;
    }
    std::cout << "{\"certDerSha256\":\"" << res.certDerSha256
              << "\",\"validDays\":" << res.validDays
              << ",\"checkedKeystore\":" << (res.checkedKeystore ? "true" : "false")
              << ",\"matchesKeystore\":" << (res.matchesKeystore ? "true" : "false") << "}\n";
    return 0;
  }

  if (cmd == "verify-p12" && (argc == 3 || argc == 4)) {
    std::string pwd;
    if (argc == 4) {
      pwd = argv[3];
    } else if (const char* envPwd = std::getenv("ARKDOCK_P12_PWD")) {
      pwd = envPwd;
    }
    std::string pubKeySha;
    std::string err;
    if (!arkdock::CredInspector::computeP12PubKeySha256(argv[2], pwd, pubKeySha, err)) {
      std::cerr << "ERR: " << err << "\n";
      return 1;
    }
    std::cout << "{\"unlocked\":true,\"pubKeySha256\":\"" << jsonEscape(pubKeySha) << "\"}\n";
    return 0;
  }

  if (cmd == "eval-release" && (argc == 2 || argc == 3)) {
    std::ostringstream ss;
    if (argc == 3) {
      std::ifstream in(argv[2], std::ios::binary);
      if (!in) return 1;
      ss << in.rdbuf();
    } else {
      ss << std::cin.rdbuf();
    }
    std::cout << arkdock::ReleasePolicy::evaluateReleaseJson(ss.str()) << "\n";
    return 0;
  }

  if (cmd == "scan-hdc" && (argc == 2 || argc == 4)) {
    uint16_t startPort = (argc == 4) ? static_cast<uint16_t>(std::atoi(argv[2])) : 30000;
    uint16_t endPort = (argc == 4) ? static_cast<uint16_t>(std::atoi(argv[3])) : 49999;
    auto res = arkdock::HdcDiscover::scanLoopbackRange(startPort, endPort, 64, 40);
    std::cout << "{\"found\":" << (res.found ? "true" : "false")
              << ",\"host\":\"" << res.host
              << "\",\"port\":" << res.port
              << ",\"elapsedMs\":" << res.elapsedMs << "}\n";
    return res.found ? 0 : 1;
  }

  if (cmd == "lan-ecdh-gen" && argc == 2) {
    auto kp = arkdock::LanPairCrypto::ecdhGenerateP256();
    if (!kp) return 1;
    std::cout << "{\"privHex\":\"" << kp->privHex << "\",\"pubHex\":\"" << kp->pubHex << "\"}\n";
    return 0;
  }

  if (cmd == "lan-ecdh-derive" && argc == 6) {
    auto d = arkdock::LanPairCrypto::ecdhDeriveWithPin(argv[2], argv[3], argv[4], argv[5]);
    if (!d) return 1;
    std::cout << "{\"pinProofHex\":\"" << d->pinProofHex
              << "\",\"phoneProofHex\":\"" << d->phoneProofHex
              << "\",\"lanPairKeyHex\":\"" << d->lanPairKeyHex << "\"}\n";
    return 0;
  }

  if (cmd == "lan-hmac" && argc == 4) {
    auto mac = arkdock::LanPairCrypto::hmacSha256Hex(argv[2], argv[3]);
    if (!mac) return 1;
    std::cout << *mac << "\n";
    return 0;
  }

  if (cmd == "lan-seal" && argc == 5) {
    std::ifstream in(argv[4], std::ios::binary);
    if (!in) return 1;
    std::ostringstream ss;
    ss << in.rdbuf();
    auto sealed = arkdock::LanPairCrypto::sealSessionPayload(argv[2], argv[3], ss.str());
    if (!sealed) return 1;
    std::cout << "{\"ivB64\":\"" << sealed->ivB64
              << "\",\"ctB64\":\"" << sealed->ctB64
              << "\",\"tagB64\":\"" << sealed->tagB64 << "\"}\n";
    return 0;
  }

  if (cmd == "lan-open" && argc == 7) {
    auto pt = arkdock::LanPairCrypto::openSessionPayload(argv[2], argv[3], argv[4], argv[5], argv[6]);
    if (!pt) return 1;
    std::cout << *pt;
    return 0;
  }

  std::cerr << "Unknown command or wrong arguments\n";
  return 2;
}
