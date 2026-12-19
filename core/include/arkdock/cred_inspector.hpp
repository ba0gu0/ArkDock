#pragma once

#include <cstdint>
#include <filesystem>
#include <string>

namespace arkdock {

struct CertInspectResult {
  bool ok = false;
  std::string subject;
  std::string issuer;
  int64_t notBeforeEpoch = 0;
  int64_t notAfterEpoch = 0;
  int validDays = 0;
  std::string certDerSha256; // uppercase 64-hex DER SHA-256 (matches bm dump fingerprint)
  std::string pubKeySha256;  // uppercase 64-hex SPKI SHA-256
  bool checkedKeystore = false;
  bool matchesKeystore = false;
  std::string error;
};

class CredInspector {
public:
  // Inspect a PEM or DER X.509 certificate file, optionally verifying public key pairing with a .p12 file.
  static CertInspectResult inspectCertFile(
      const std::filesystem::path& cerPath,
      const std::filesystem::path& p12Path = {},
      const std::string& p12Password = "");

  // Extract uppercase SPKI SHA-256 from a PKCS#12 (.p12) keystore.
  static bool computeP12PubKeySha256(
      const std::filesystem::path& p12Path,
      const std::string& p12Password,
      std::string& outSha256Upper,
      std::string& outError);
};

} // namespace arkdock
