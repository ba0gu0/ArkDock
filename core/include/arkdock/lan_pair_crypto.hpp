#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace arkdock {

struct LanEcdhKeyPair {
  std::string privHex; // 32-byte big-endian P-256 private scalar (64 hex chars)
  std::string pubHex;  // 65-byte uncompressed SEC1 point 04||X||Y (130 hex chars)
};

struct LanPinDerivation {
  std::string pinProofHex;   // HMAC-SHA256(S, "ARKDOCK_PIN_PROOF:" + pin6 + ":" + saltHex)
  std::string phoneProofHex; // HMAC-SHA256(S, "ARKDOCK_PHONE_PROOF:" + pin6 + ":" + saltHex)
  std::string lanPairKeyHex; // HMAC-SHA256(S, "ARKDOCK_PAIR_KEY:" + pin6 + ":" + saltHex)
};

struct LanSealedPayload {
  std::string ivB64;
  std::string ctB64;
  std::string tagB64;
};

class LanPairCrypto {
public:
  static std::optional<LanEcdhKeyPair> ecdhGenerateP256();

  static std::optional<LanPinDerivation> ecdhDeriveWithPin(
      const std::string& privHex,
      const std::string& peerPubHex,
      const std::string& pin6,
      const std::string& saltHex);

  static std::optional<std::string> hmacSha256Hex(
      const std::string& keyHex,
      const std::string& message);

  static std::optional<LanSealedPayload> sealSessionPayload(
      const std::string& pairKeyHex,
      const std::string& nonceHex,
      const std::string& plaintext);

  static std::optional<std::string> openSessionPayload(
      const std::string& pairKeyHex,
      const std::string& nonceHex,
      const std::string& ivB64,
      const std::string& ctB64,
      const std::string& tagB64);
};

} // namespace arkdock
