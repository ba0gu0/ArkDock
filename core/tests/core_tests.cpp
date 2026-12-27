#include "arkdock/cred_inspector.hpp"
#include "arkdock/hap_inspector.hpp"
#include "arkdock/hdc_discover.hpp"
#include "arkdock/release_policy.hpp"
#include "arkdock/renew_policy.hpp"
#include "arkdock/lan_pair_crypto.hpp"
#include "arkdock/source_parser.hpp"
#include "arkdock/sync_crypto.hpp"
#include "arkdock/vault.hpp"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/x509.h>
#include <sys/socket.h>
#include <unistd.h>
#include <zlib.h>

#include <cassert>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <thread>

using namespace arkdock;

static void testSyncCrypto() {
  const std::string payload = R"({"schemaVersion":1,"deviceUdid":"DEMO0001","realName":true})";
  auto key = SyncCrypto::randomBytes(32);
  assert(key.size() == 32);

  auto env = SyncCrypto::encryptOneShot(payload, key);
  assert(env.has_value());
  auto decrypted = SyncCrypto::decryptOneShot(*env, key);
  assert(decrypted.has_value() && *decrypted == payload);

  auto tampered = *env;
  tampered.ciphertext[0] ^= 0xFF;
  assert(!SyncCrypto::decryptOneShot(tampered, key).has_value());

  auto arkFile = SyncCrypto::encryptWithPin(payload, "482917", 10000);
  assert(arkFile.has_value());
  auto blob = SyncCrypto::serializeArkSync(*arkFile);
  auto parsed = SyncCrypto::deserializeArkSync(blob);
  assert(parsed.has_value());
  auto ptB = SyncCrypto::decryptWithPin(*parsed, "482917");
  assert(ptB.has_value() && *ptB == payload);
  assert(!SyncCrypto::decryptWithPin(*parsed, "000000").has_value());
  std::cout << "[PASS] testSyncCrypto\n";
}

static void testAccountVaultSignOut() {
  auto tmp = std::filesystem::temp_directory_path() / "arkdock_vault_test";
  std::filesystem::remove_all(tmp);
  AccountVault vault(tmp);

  AccountSession s;
  s.userId = "u_00000001";
  s.userName = "demo_dev";
  s.realName = true;
  s.jwtToken = "jwt_secret";
  assert(vault.saveSession(s));
  assert(vault.activeUser().value_or("") == "u_00000001");

  CertMeta cm;
  cm.certId = "cert_01";
  cm.certName = "ArkDock_Shared_Debug";
  cm.certDerSha256 = "7395a1c044f9e6c0";
  cm.validDays = 365;
  assert(vault.saveCredentialFiles(s.userId, "P12_DATA", "CER_PEM", cm));
  assert(vault.hasLocalP12(s.userId));

  assert(vault.signOut(s.userId, true));
  assert(!vault.activeUser().has_value());
  assert(!vault.loadSession(s.userId).has_value());
  assert(vault.hasLocalP12(s.userId));
  assert(vault.loadCertMeta(s.userId)->certDerSha256 == "7395A1C044F9E6C0");

  assert(vault.signOut(s.userId, false));
  assert(!vault.hasLocalP12(s.userId));
  std::filesystem::remove_all(tmp);
  std::cout << "[PASS] testAccountVaultSignOut\n";
}

static void testRegistryMergeAndReconcile() {
  DeviceRegistry localReg;
  localReg.deviceUdid = "UDID_1";
  RegistryApp a1;
  a1.bundleName = "me.ash.reader";
  a1.versionName = "0.11.3";
  a1.updatedAt = 100;
  localReg.apps.push_back(a1);

  DeviceRegistry remoteReg;
  remoteReg.deviceUdid = "UDID_1";
  RegistryApp a1New = a1;
  a1New.versionName = "0.11.4";
  a1New.updatedAt = 200;
  remoteReg.apps.push_back(a1New);

  auto merged = RegistryStore::mergeLww(localReg, remoteReg);
  assert(merged.apps.size() == 1);
  assert(merged.apps[0].versionName == "0.11.4");

  std::vector<InstalledPkgInfo> bmPkgs = {
      {"org.localsend.hm", "1.16.0", 11600, "7395A1C0", "id1", "debug"},
      {"com.other.market", "9.9.9", 999, "DEADBEEF", "id2", "release"}
  };
  auto reconciled = RegistryStore::reconcileWithBmDump(
      merged, bmPkgs, "7395a1c0", "u_00000001", 300);
  assert(reconciled.apps.size() == 2);
  bool foundUninstalled = false, foundAdopted = false;
  for (const auto& app : reconciled.apps) {
    if (app.bundleName == "me.ash.reader" && app.uninstalled) foundUninstalled = true;
    if (app.bundleName == "org.localsend.hm" && !app.uninstalled) foundAdopted = true;
  }
  assert(foundUninstalled && foundAdopted);
  std::cout << "[PASS] testRegistryMergeAndReconcile\n";
}

static void testDualTrackRenewAndCollisionGate() {
  assert(RenewPolicy::classifyTrack(true, 365) == RenewTrack::Long365Days);
  assert(RenewPolicy::classifyTrack(false, 365) == RenewTrack::Short14Days);
  assert(RenewPolicy::classifyTrack(true, 14) == RenewTrack::Short14Days);
  assert(RenewPolicy::prestageThresholdDays(RenewTrack::Long365Days) == 14);
  assert(RenewPolicy::prestageThresholdDays(RenewTrack::Short14Days) == 4);
  assert(RenewPolicy::shouldOfferSeamlessUpgrade(false, true));
  assert(!RenewPolicy::shouldOfferSeamlessUpgrade(true, true));

  const int64_t now = 1000000;
  RegistryApp selfApp;
  selfApp.bundleName = "dev.arkdock.app";
  selfApp.sourceType = "self";
  selfApp.profileNotAfter = now + 86400;
  selfApp.autoRenew = true;

  RegistryApp normalApp;
  normalApp.bundleName = "me.ash.reader";
  normalApp.sourceType = "repo";
  normalApp.profileNotAfter = now + 3 * 86400;
  normalApp.autoRenew = true;

  auto queue = RenewPolicy::buildRenewalQueue({selfApp, normalApp}, true, now);
  assert(queue.size() == 2);
  assert(queue[0].bundleName == "me.ash.reader");
  assert(queue[1].bundleName == "dev.arkdock.app");

  InstalledPkgInfo marketPkg{"com.clashh.app", "0.9.8", 98, "CC420000", "id_mkt", "release"};
  auto col = RenewPolicy::evaluateCollision("com.clashh.app", marketPkg, "7395A1C0");
  assert(col.action == CollisionAction::ConflictRequireGate);
  assert(col.suggestedCoexistBundle == "com.clashh.app.arkdock");

  assert(!RenewPolicy::isExactOverwriteConfirmation("确认"));
  assert(!RenewPolicy::isExactOverwriteConfirmation("确认覆盖 "));
  assert(RenewPolicy::isExactOverwriteConfirmation("确认覆盖"));
  std::cout << "[PASS] testDualTrackRenewAndCollisionGate\n";
}

static void testSourceParser() {
  std::filesystem::path defaultSrc = std::filesystem::path(ARKDOCK_REPO_ROOT) / "repo" / "default-source.json";
  std::ifstream in(defaultSrc);
  assert(in.good());
  std::ostringstream ss;
  ss << in.rdbuf();
  auto manifest = SourceParser::parseManifestJson(ss.str());
  assert(manifest.has_value());
  assert(manifest->apps.size() >= 60);
  for (const auto& app : manifest->apps) {
    assert(!app.id.empty());
    assert(!app.name.empty());
    assert(!app.originalBundleName.empty());
    assert(app.hapUrl.rfind("file://", 0) != 0);
    assert(app.hapUrl.rfind("releases/", 0) != 0);
    assert(app.sourceUrl.rfind("https://", 0) == 0);
  }
  const size_t fullCount = SourceParser::filterByCompatibility(*manifest, "full").size();
  const size_t trimmedCount = SourceParser::filterByCompatibility(*manifest, "trimmed").size();
  const size_t manualCount = SourceParser::filterByCompatibility(*manifest, "manual_acl").size();
  assert(fullCount > 0);
  assert(fullCount + trimmedCount + manualCount == manifest->apps.size());

  const std::string compatJson = R"({
    "schemaVersion": 2,
    "repoName": "Compat Test",
    "apps": [
      {"id":"a1","name":"FullApp","originalBundleName":"dev.test.full","sourceUrl":"https://github.com/example/a","signCompatibility":"full","sha256":""},
      {"id":"a2","name":"TrimApp","originalBundleName":"dev.test.trim","sourceUrl":"https://github.com/example/b","signCompatibility":"trimmed","sha256":""},
      {"id":"a3","name":"AclApp","originalBundleName":"dev.test.acl","sourceUrl":"https://github.com/example/c","signCompatibility":"manual_acl","sha256":""}
    ]
  })";
  auto compatManifest = SourceParser::parseManifestJson(compatJson);
  assert(compatManifest.has_value());
  assert(SourceParser::filterByCompatibility(*compatManifest, "full").size() == 1);
  assert(SourceParser::filterByCompatibility(*compatManifest, "trimmed").size() == 1);
  assert(SourceParser::filterByCompatibility(*compatManifest, "manual_acl").size() == 1);

  const std::string dynamicJson = R"({
    "schemaVersion": 2,
    "repoName": "Dynamic Test",
    "apps": [
      {
        "id": "dyn-1",
        "name": "DynApp",
        "category": "效率工具",
        "originalBundleName": "dev.dyn.app",
        "summary": "contains } brace in string",
        "sourceUrl": "https://github.com/example/dyn",
        "sha256": ""
      },
      {
        "id": "invalid-no-src-no-sha",
        "name": "BadApp",
        "originalBundleName": "dev.bad.app",
        "sha256": ""
      }
    ]
  })";
  auto dyn = SourceParser::parseManifestJson(dynamicJson);
  assert(dyn.has_value());
  assert(dyn->apps.size() == 1);
  assert(dyn->apps[0].id == "dyn-1");
  assert(dyn->apps[0].category == "效率工具");
  assert(dyn->apps[0].sourceUrl == "https://github.com/example/dyn");
  std::cout << "[PASS] testSourceParser\n";
}

static void testCredInspector() {
  auto tmp = std::filesystem::temp_directory_path() / "arkdock_cred_test";
  std::filesystem::remove_all(tmp);
  std::filesystem::create_directories(tmp);
  auto cerPath = tmp / "debug.cer";
  auto p12Path = tmp / "keystore.p12";

  EVP_PKEY* pkey = EVP_EC_gen("P-256");
  assert(pkey != nullptr);
  X509* cert = X509_new();
  assert(cert != nullptr);
  X509_set_version(cert, 2);
  ASN1_INTEGER_set(X509_get_serialNumber(cert), 1);
  X509_gmtime_adj(X509_getm_notBefore(cert), 0);
  X509_gmtime_adj(X509_getm_notAfter(cert), 365L * 86400L);
  X509_set_pubkey(cert, pkey);
  X509_NAME* name = X509_get_subject_name(cert);
  X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC,
                             reinterpret_cast<const unsigned char*>("ArkDockTest"), -1, -1, 0);
  X509_set_issuer_name(cert, name);
  assert(X509_sign(cert, pkey, EVP_sha256()) > 0);

  FILE* fCer = std::fopen(cerPath.c_str(), "wb");
  assert(fCer != nullptr);
  assert(PEM_write_X509(fCer, cert) == 1);
  std::fclose(fCer);

  PKCS12* p12 = PKCS12_create("secret123", "debugkey", pkey, cert, nullptr, 0, 0, 0, 0, 0);
  assert(p12 != nullptr);
  FILE* fP12 = std::fopen(p12Path.c_str(), "wb");
  assert(fP12 != nullptr);
  assert(i2d_PKCS12_fp(fP12, p12) == 1);
  std::fclose(fP12);
  PKCS12_free(p12);
  X509_free(cert);
  EVP_PKEY_free(pkey);

  auto res = CredInspector::inspectCertFile(cerPath, p12Path, "secret123");
  assert(res.ok);
  assert(res.checkedKeystore && res.matchesKeystore);
  assert(res.certDerSha256.size() == 64);
  assert(res.validDays == 365);

  auto wrongPwd = CredInspector::inspectCertFile(cerPath, p12Path, "wrong");
  assert(!wrongPwd.ok);

  std::filesystem::remove_all(tmp);
  std::cout << "[PASS] testCredInspector\n";
}

static void writeMinimalZip(const std::filesystem::path& path,
                            const std::vector<std::pair<std::string, std::string>>& files) {
  auto putU16 = [](std::vector<uint8_t>& b, uint16_t v) {
    b.push_back(static_cast<uint8_t>(v & 0xFF));
    b.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
  };
  auto putU32 = [](std::vector<uint8_t>& b, uint32_t v) {
    b.push_back(static_cast<uint8_t>(v & 0xFF));
    b.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
    b.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
    b.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
  };

  std::vector<uint8_t> zip;
  struct Rec { std::string name; uint32_t crc; uint32_t sz; uint32_t off; };
  std::vector<Rec> recs;
  for (const auto& [name, content] : files) {
    uint32_t off = static_cast<uint32_t>(zip.size());
    uint32_t crc = static_cast<uint32_t>(crc32(0L, reinterpret_cast<const Bytef*>(content.data()),
                                               static_cast<uInt>(content.size())));
    uint32_t sz = static_cast<uint32_t>(content.size());
    putU32(zip, 0x04034b50); putU16(zip, 20); putU16(zip, 0); putU16(zip, 0);
    putU16(zip, 0); putU16(zip, 0); putU32(zip, crc); putU32(zip, sz); putU32(zip, sz);
    putU16(zip, static_cast<uint16_t>(name.size())); putU16(zip, 0);
    zip.insert(zip.end(), name.begin(), name.end());
    zip.insert(zip.end(), content.begin(), content.end());
    recs.push_back({name, crc, sz, off});
  }
  uint32_t cdStart = static_cast<uint32_t>(zip.size());
  for (const auto& r : recs) {
    putU32(zip, 0x02014b50); putU16(zip, 20); putU16(zip, 20); putU16(zip, 0); putU16(zip, 0);
    putU16(zip, 0); putU16(zip, 0); putU32(zip, r.crc); putU32(zip, r.sz); putU32(zip, r.sz);
    putU16(zip, static_cast<uint16_t>(r.name.size())); putU16(zip, 0); putU16(zip, 0);
    putU16(zip, 0); putU16(zip, 0); putU32(zip, 0); putU32(zip, r.off);
    zip.insert(zip.end(), r.name.begin(), r.name.end());
  }
  uint32_t cdSize = static_cast<uint32_t>(zip.size()) - cdStart;
  putU32(zip, 0x06054b50); putU16(zip, 0); putU16(zip, 0);
  putU16(zip, static_cast<uint16_t>(recs.size())); putU16(zip, static_cast<uint16_t>(recs.size()));
  putU32(zip, cdSize); putU32(zip, cdStart); putU16(zip, 0);

  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  out.write(reinterpret_cast<const char*>(zip.data()), static_cast<std::streamsize>(zip.size()));
}

static void testHapInspectorAndRewrite() {
  auto tmp = std::filesystem::temp_directory_path() / "arkdock_hap_test";
  std::filesystem::remove_all(tmp);
  std::filesystem::create_directories(tmp);
  auto inHap = tmp / "clashh.hap";
  auto outHap = tmp / "clashh_coexist.hap";

  const std::string moduleJson =
      R"({"app":{"bundleName":"com.clashh.app","versionName":"1.0.2","versionCode":1000002,"minAPIVersion":23}})";
  writeMinimalZip(inHap, {
      {"module.json", moduleJson},
      {"libs/arm64-v8a/libmihomo.so", "ELF_MOCK_PAYLOAD"}
  });

  auto meta = HapInspector::inspectHap(inHap);
  assert(meta.ok);
  assert(meta.bundleName == "com.clashh.app");
  assert(meta.versionName == "1.0.2");
  assert(meta.versionCode == 1000002);
  assert(meta.minApiVersion == 23);
  assert(meta.hasNativeSo && meta.nativeLibs.size() == 1);

  std::string err;
  assert(HapInspector::rewriteBundleName(inHap, outHap, "com.clashh.app.arkdock", err));
  auto meta2 = HapInspector::inspectHap(outHap);
  assert(meta2.ok);
  assert(meta2.bundleName == "com.clashh.app.arkdock");
  assert(meta2.hasNativeSo);

  std::filesystem::remove_all(tmp);
  std::cout << "[PASS] testHapInspectorAndRewrite\n";
}

static void testHdcDiscoverLoopback() {
  int srv = ::socket(AF_INET, SOCK_STREAM, 0);
  assert(srv >= 0);
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  addr.sin_port = 0;
  assert(::bind(srv, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0);
  assert(::listen(srv, 4) == 0);

  socklen_t len = sizeof(addr);
  assert(::getsockname(srv, reinterpret_cast<sockaddr*>(&addr), &len) == 0);
  uint16_t port = ntohs(addr.sin_port);

  std::thread mockHdcd([srv]() {
    int cli = ::accept(srv, nullptr, nullptr);
    if (cli >= 0) {
      const char* banner = "\x00\x00\x00\x08OHOS HDC\x00";
      ::send(cli, banner, 13, 0);
      ::close(cli);
    }
    ::close(srv);
  });

  auto res = HdcDiscover::scanLoopbackRange(
      static_cast<uint16_t>(port > 2 ? port - 2 : port),
      static_cast<uint16_t>(port + 2), 16, 80);
  mockHdcd.join();
  assert(res.found && res.port == port);
  std::cout << "[PASS] testHdcDiscoverLoopback (port " << port << ")\n";
}

static void testEdgeCasesAndErrorPaths() {
  // 1. Corrupt/truncated .arksync blob must fail deserialization cleanly
  assert(!SyncCrypto::deserializeArkSync(std::vector<uint8_t>{'N', 'O', 'T', '_', 'A', 'R', 'K', 'S'}).has_value());
  assert(!SyncCrypto::deserializeArkSync(std::vector<uint8_t>{}).has_value());

  // 2. Malformed source manifest JSON must return nullopt
  assert(!SourceParser::parseManifestJson("{broken_json").has_value());
  assert(!SourceParser::parseManifestJson("[]").has_value());

  // 3. Non-existent or non-ZIP HAP must report ok=false
  auto badHap = std::filesystem::temp_directory_path() / "arkdock_not_a_zip.hap";
  {
    std::ofstream out(badHap, std::ios::binary | std::ios::trunc);
    out << "PLAIN_TEXT_NOT_A_ZIP";
  }
  assert(!HapInspector::inspectHap(badHap).ok);
  assert(!HapInspector::inspectHap(badHap.parent_path() / "missing_arkdock.hap").ok);
  std::filesystem::remove(badHap);

  // 4. Collision policy: empty existing -> DirectInstall; case-insensitive matching cert -> SameCertUpgrade
  auto direct = RenewPolicy::evaluateCollision("dev.arkdock.app", std::nullopt, "7395A1C0");
  assert(direct.action == CollisionAction::DirectInstall);
  InstalledPkgInfo sameCertPkg{"dev.arkdock.app", "1.0.0", 100, "7395a1c0", "id_self", "debug"};
  auto upgrade = RenewPolicy::evaluateCollision("dev.arkdock.app", sameCertPkg, "7395A1C0");
  assert(upgrade.action == CollisionAction::SameCertUpgrade);

  std::cout << "[PASS] testEdgeCasesAndErrorPaths\n";
}

static void testLanPairCryptoEcdhAndSession() {
  auto pc = LanPairCrypto::ecdhGenerateP256();
  auto phone = LanPairCrypto::ecdhGenerateP256();
  assert(pc.has_value() && phone.has_value());
  assert(pc->privHex.size() == 64 && pc->pubHex.size() == 130);
  assert(phone->privHex.size() == 64 && phone->pubHex.size() == 130);

  const std::string salt = "a1b2c3d4e5f60718293a4b5c6d7e8f90";
  auto dPc = LanPairCrypto::ecdhDeriveWithPin(pc->privHex, phone->pubHex, "492817", salt);
  auto dPhone = LanPairCrypto::ecdhDeriveWithPin(phone->privHex, pc->pubHex, "492817", salt);
  auto dWrong = LanPairCrypto::ecdhDeriveWithPin(pc->privHex, phone->pubHex, "000000", salt);
  assert(dPc.has_value() && dPhone.has_value() && dWrong.has_value());
  assert(dPc->pinProofHex == dPhone->pinProofHex);
  assert(dPc->phoneProofHex == dPhone->phoneProofHex);
  assert(dPc->lanPairKeyHex == dPhone->lanPairKeyHex);
  assert(dPc->pinProofHex != dWrong->pinProofHex);
  assert(dPc->lanPairKeyHex != dWrong->lanPairKeyHex);

  auto h1 = LanPairCrypto::hmacSha256Hex(dPc->lanPairKeyHex, "ARKDOCK_HANDSHAKE:n1:UDID1:n2");
  auto h2 = LanPairCrypto::hmacSha256Hex(dPhone->lanPairKeyHex, "ARKDOCK_HANDSHAKE:n1:UDID1:n2");
  assert(h1.has_value() && h2.has_value() && *h1 == *h2);

  const std::string secretPayload = R"({"taskId":"t1","devecoSessionJson":"{\"accessToken\":\"secret\"}"})";
  auto sealed = LanPairCrypto::sealSessionPayload(dPc->lanPairKeyHex, "pcNonce:phoneNonce", secretPayload);
  assert(sealed.has_value());
  auto opened = LanPairCrypto::openSessionPayload(
      dPhone->lanPairKeyHex, "pcNonce:phoneNonce", sealed->ivB64, sealed->ctB64, sealed->tagB64);
  assert(opened.has_value() && *opened == secretPayload);
  assert(!LanPairCrypto::openSessionPayload(
      dPhone->lanPairKeyHex, "wrongNonce", sealed->ivB64, sealed->ctB64, sealed->tagB64).has_value());
  assert(!LanPairCrypto::openSessionPayload(
      dWrong->lanPairKeyHex, "pcNonce:phoneNonce", sealed->ivB64, sealed->ctB64, sealed->tagB64).has_value());
  std::cout << "[PASS] testLanPairCryptoEcdhAndSession\n";
}

static void testReleasePolicyUnified() {
  assert(ReleasePolicy::isPrereleaseVersion("0.13.0-exp.6"));
  assert(ReleasePolicy::isPrereleaseVersion("1.17.2-nightly.20261222.e432853"));
  assert(!ReleasePolicy::isPrereleaseVersion("2.3.0"));
  assert(ReleasePolicy::shouldAllowPrerelease("0.12.5", "0.13.0-exp.6", ""));
  assert(ReleasePolicy::shouldAllowPrerelease("1.17.2", "1.17.2-nightly.20261222.e432853", ""));
  assert(!ReleasePolicy::shouldAllowPrerelease("2.3.0", "2.3.0", ""));
  assert(ReleasePolicy::compareVersions("0.13.0-exp.6", "0.12.5") > 0);
  assert(ReleasePolicy::compareVersions("1.17.4-nightly.20261224.e83989f", "1.17.2") > 0);
  assert(ReleasePolicy::compareVersions("2.0.0", "2.0.0-rc.3") > 0);
  assert(ReleasePolicy::matchesExpectedHapVersion("0.13.0", "0.13.0-exp.6"));
  assert(!ReleasePolicy::matchesExpectedHapVersion("0.12.0", "0.13.0-exp.6"));
  assert(!ReleasePolicy::matchesExpectedHapVersion("0.13.0-exp.5", "0.13.0"));
  std::string dshReq = R"({"installedVersion":"2.3.0","catalogVersion":"2.3.0","upstreamLatestHint":"2.3.3","releases":[
    {"tag":"v2.3.3","prerelease":false,"draft":false,"assets":[{"name":"dsh-go-2.3.3-arm64.apk","url":"https://gh/a.apk","sizeBytes":10}]},
    {"tag":"v2.3.0","prerelease":false,"draft":false,"assets":[{"name":"dsh-go-2.3.0-ohos-unsigned.hap","url":"https://gh/b.hap","sizeBytes":125000000}]}
  ]})";
  std::string dshResp = ReleasePolicy::evaluateReleaseJson(dshReq);
  assert(dshResp.find("\"latestVersion\":\"2.3.0\"") != std::string::npos);
  assert(dshResp.find("\"hasUpdate\":false") != std::string::npos);
  assert(dshResp.find("\"upstreamVersionNoHap\":\"2.3.3\"") != std::string::npos);
  assert(dshResp.find("\"status\":\"upstream_no_hap\"") != std::string::npos);
  std::string uuReq = R"({"installedVersion":"0.12.5","catalogVersion":"0.13.0-exp.6","releases":[
    {"tag":"v0.13.0-exp.6","prerelease":true,"draft":false,"assets":[{"name":"OpenUU-v0.13.0-exp.6-HarmonyOS-unsigned-arm64.hap","url":"https://gh/uu.hap","sizeBytes":27000000}]},
    {"tag":"v0.12.5","prerelease":false,"draft":false,"assets":[{"name":"OpenUU-v0.12.5-HarmonyOS-unsigned-arm64.hap","url":"https://gh/old.hap","sizeBytes":26000000}]}
  ]})";
  std::string uuResp = ReleasePolicy::evaluateReleaseJson(uuReq);
  assert(uuResp.find("\"latestVersion\":\"0.13.0-exp.6\"") != std::string::npos);
  assert(uuResp.find("\"hasUpdate\":true") != std::string::npos);
  std::cout << "[PASS] testReleasePolicyUnified\n";
}

int main() {
  testSyncCrypto();
  testAccountVaultSignOut();
  testRegistryMergeAndReconcile();
  testDualTrackRenewAndCollisionGate();
  testSourceParser();
  testCredInspector();
  testHapInspectorAndRewrite();
  testHdcDiscoverLoopback();
  testEdgeCasesAndErrorPaths();
  testLanPairCryptoEcdhAndSession();
  testReleasePolicyUnified();
  std::cout << "ALL 11 ARKDOCK CORE TEST SUITES PASSED!\n";
  return 0;
}
