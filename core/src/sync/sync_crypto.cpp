#include "arkdock/sync_crypto.hpp"

#include <cstring>
#include <openssl/evp.h>
#include <openssl/rand.h>

namespace arkdock {
namespace {

constexpr uint8_t kMagic[8] = {'A', 'R', 'K', 'S', 'Y', 'N', 'C', 1};

uint32_t readBe32(const uint8_t* p) {
  return (static_cast<uint32_t>(p[0]) << 24) |
         (static_cast<uint32_t>(p[1]) << 16) |
         (static_cast<uint32_t>(p[2]) << 8) |
         static_cast<uint32_t>(p[3]);
}

void writeBe32(std::vector<uint8_t>& out, uint32_t v) {
  out.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
  out.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
  out.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
  out.push_back(static_cast<uint8_t>(v & 0xFF));
}

} // namespace

std::vector<uint8_t> SyncCrypto::randomBytes(size_t count) {
  std::vector<uint8_t> buf(count);
  if (count > 0 && RAND_bytes(buf.data(), static_cast<int>(count)) != 1) {
    return {};
  }
  return buf;
}

std::string SyncCrypto::toHex(const std::vector<uint8_t>& data, bool upper) {
  const char* digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";
  std::string out;
  out.reserve(data.size() * 2);
  for (uint8_t b : data) {
    out.push_back(digits[(b >> 4) & 0x0F]);
    out.push_back(digits[b & 0x0F]);
  }
  return out;
}

std::optional<std::vector<uint8_t>> SyncCrypto::fromHex(const std::string& hex) {
  if (hex.size() % 2 != 0) return std::nullopt;
  std::vector<uint8_t> out;
  out.reserve(hex.size() / 2);
  auto nibble = [](char c) -> int {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
  };
  for (size_t i = 0; i < hex.size(); i += 2) {
    int hi = nibble(hex[i]);
    int lo = nibble(hex[i + 1]);
    if (hi < 0 || lo < 0) return std::nullopt;
    out.push_back(static_cast<uint8_t>((hi << 4) | lo));
  }
  return out;
}

std::optional<AesGcmEnvelope> SyncCrypto::encryptOneShot(
    const std::string& plaintext,
    const std::vector<uint8_t>& key32) {
  if (key32.size() != 32) return std::nullopt;

  AesGcmEnvelope env;
  env.nonce = randomBytes(12);
  if (env.nonce.size() != 12) return std::nullopt;
  env.ciphertext.resize(plaintext.size());
  env.tag.resize(16);

  EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
  if (!ctx) return std::nullopt;

  bool ok = false;
  int outLen = 0;
  int finalLen = 0;
  do {
    if (EVP_EncryptInit_ex(ctx, EVP_aes_256_gcm(), nullptr, nullptr, nullptr) != 1) break;
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, nullptr) != 1) break;
    if (EVP_EncryptInit_ex(ctx, nullptr, nullptr, key32.data(), env.nonce.data()) != 1) break;
    if (!plaintext.empty()) {
      if (EVP_EncryptUpdate(ctx, env.ciphertext.data(), &outLen,
                            reinterpret_cast<const uint8_t*>(plaintext.data()),
                            static_cast<int>(plaintext.size())) != 1) break;
    }
    if (EVP_EncryptFinal_ex(ctx, env.ciphertext.data() + outLen, &finalLen) != 1) break;
    env.ciphertext.resize(static_cast<size_t>(outLen + finalLen));
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, env.tag.data()) != 1) break;
    ok = true;
  } while (false);

  EVP_CIPHER_CTX_free(ctx);
  if (!ok) return std::nullopt;
  return env;
}

std::optional<std::string> SyncCrypto::decryptOneShot(
    const AesGcmEnvelope& env,
    const std::vector<uint8_t>& key32) {
  if (key32.size() != 32 || env.nonce.size() != 12 || env.tag.size() != 16) {
    return std::nullopt;
  }

  std::string plaintext(env.ciphertext.size(), '\0');
  EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
  if (!ctx) return std::nullopt;

  bool ok = false;
  int outLen = 0;
  int finalLen = 0;
  do {
    if (EVP_DecryptInit_ex(ctx, EVP_aes_256_gcm(), nullptr, nullptr, nullptr) != 1) break;
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, nullptr) != 1) break;
    if (EVP_DecryptInit_ex(ctx, nullptr, nullptr, key32.data(), env.nonce.data()) != 1) break;
    if (!env.ciphertext.empty()) {
      if (EVP_DecryptUpdate(ctx, reinterpret_cast<uint8_t*>(plaintext.data()), &outLen,
                            env.ciphertext.data(),
                            static_cast<int>(env.ciphertext.size())) != 1) break;
    }
    std::vector<uint8_t> tagCopy = env.tag;
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, tagCopy.data()) != 1) break;
    if (EVP_DecryptFinal_ex(ctx, reinterpret_cast<uint8_t*>(plaintext.data()) + outLen,
                            &finalLen) != 1) break;
    plaintext.resize(static_cast<size_t>(outLen + finalLen));
    ok = true;
  } while (false);

  EVP_CIPHER_CTX_free(ctx);
  if (!ok) return std::nullopt;
  return plaintext;
}

std::optional<ArkSyncFile> SyncCrypto::encryptWithPin(
    const std::string& plaintext,
    const std::string& pin6,
    uint32_t iterations) {
  if (pin6.empty() || iterations < 10000) return std::nullopt;
  ArkSyncFile file;
  file.salt = randomBytes(16);
  if (file.salt.size() != 16) return std::nullopt;
  file.iterations = iterations;

  std::vector<uint8_t> derivedKey(32);
  if (PKCS5_PBKDF2_HMAC(pin6.data(), static_cast<int>(pin6.size()),
                        file.salt.data(), static_cast<int>(file.salt.size()),
                        static_cast<int>(iterations), EVP_sha256(),
                        static_cast<int>(derivedKey.size()), derivedKey.data()) != 1) {
    return std::nullopt;
  }
  auto env = encryptOneShot(plaintext, derivedKey);
  if (!env) return std::nullopt;
  file.envelope = std::move(*env);
  return file;
}

std::optional<std::string> SyncCrypto::decryptWithPin(
    const ArkSyncFile& file,
    const std::string& pin6) {
  if (pin6.empty() || file.salt.size() != 16 || file.iterations < 10000) {
    return std::nullopt;
  }
  std::vector<uint8_t> derivedKey(32);
  if (PKCS5_PBKDF2_HMAC(pin6.data(), static_cast<int>(pin6.size()),
                        file.salt.data(), static_cast<int>(file.salt.size()),
                        static_cast<int>(file.iterations), EVP_sha256(),
                        static_cast<int>(derivedKey.size()), derivedKey.data()) != 1) {
    return std::nullopt;
  }
  return decryptOneShot(file.envelope, derivedKey);
}

std::vector<uint8_t> SyncCrypto::serializeArkSync(const ArkSyncFile& file) {
  std::vector<uint8_t> blob;
  blob.reserve(8 + 16 + 4 + 12 + 16 + 4 + file.envelope.ciphertext.size());
  blob.insert(blob.end(), std::begin(kMagic), std::end(kMagic));
  blob.insert(blob.end(), file.salt.begin(), file.salt.end());
  writeBe32(blob, file.iterations);
  blob.insert(blob.end(), file.envelope.nonce.begin(), file.envelope.nonce.end());
  blob.insert(blob.end(), file.envelope.tag.begin(), file.envelope.tag.end());
  writeBe32(blob, static_cast<uint32_t>(file.envelope.ciphertext.size()));
  blob.insert(blob.end(), file.envelope.ciphertext.begin(), file.envelope.ciphertext.end());
  return blob;
}

std::optional<ArkSyncFile> SyncCrypto::deserializeArkSync(
    const std::vector<uint8_t>& blob) {
  constexpr size_t kHeaderSize = 8 + 16 + 4 + 12 + 16 + 4;
  if (blob.size() < kHeaderSize) return std::nullopt;
  if (std::memcmp(blob.data(), kMagic, 8) != 0) return std::nullopt;

  ArkSyncFile file;
  size_t off = 8;
  file.salt.assign(blob.begin() + off, blob.begin() + off + 16);
  off += 16;
  file.iterations = readBe32(blob.data() + off);
  off += 4;
  file.envelope.nonce.assign(blob.begin() + off, blob.begin() + off + 12);
  off += 12;
  file.envelope.tag.assign(blob.begin() + off, blob.begin() + off + 16);
  off += 16;
  const uint32_t ctLen = readBe32(blob.data() + off);
  off += 4;
  if (off + ctLen != blob.size()) return std::nullopt;
  file.envelope.ciphertext.assign(blob.begin() + off, blob.end());
  return file;
}

} // namespace arkdock
