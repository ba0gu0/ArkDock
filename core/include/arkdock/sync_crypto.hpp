#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace arkdock {

struct AesGcmEnvelope {
  std::vector<uint8_t> nonce;      // 12 bytes
  std::vector<uint8_t> ciphertext; // variable length
  std::vector<uint8_t> tag;        // 16 bytes
};

struct ArkSyncFile {
  std::vector<uint8_t> salt;       // 16 bytes
  uint32_t iterations = 210000;
  AesGcmEnvelope envelope;
};

class SyncCrypto {
public:
  static std::vector<uint8_t> randomBytes(size_t count);
  static std::string toHex(const std::vector<uint8_t>& data, bool upper = false);
  static std::optional<std::vector<uint8_t>> fromHex(const std::string& hex);

  // Channel A: one-shot AES-256-GCM with 32-byte syncKey
  static std::optional<AesGcmEnvelope> encryptOneShot(
      const std::string& plaintext,
      const std::vector<uint8_t>& key32);

  static std::optional<std::string> decryptOneShot(
      const AesGcmEnvelope& env,
      const std::vector<uint8_t>& key32);

  // Channel B: 6-digit PIN PBKDF2-HMAC-SHA256 + AES-256-GCM (.arksync)
  static std::optional<ArkSyncFile> encryptWithPin(
      const std::string& plaintext,
      const std::string& pin6,
      uint32_t iterations = 210000);

  static std::optional<std::string> decryptWithPin(
      const ArkSyncFile& file,
      const std::string& pin6);

  // Serialize / deserialize .arksync binary container
  static std::vector<uint8_t> serializeArkSync(const ArkSyncFile& file);
  static std::optional<ArkSyncFile> deserializeArkSync(
      const std::vector<uint8_t>& blob);
};

} // namespace arkdock
