#include "arkdock/lan_pair_crypto.hpp"

#include <openssl/bn.h>
#include <openssl/ec.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/obj_mac.h>
#include <openssl/rand.h>

#include <cstring>

namespace arkdock {

namespace {

std::string toHex(const uint8_t* data, size_t len) {
  static const char* kHex = "0123456789abcdef";
  std::string out;
  out.reserve(len * 2);
  for (size_t i = 0; i < len; ++i) {
    out.push_back(kHex[(data[i] >> 4) & 0x0F]);
    out.push_back(kHex[data[i] & 0x0F]);
  }
  return out;
}

std::optional<std::vector<uint8_t>> fromHex(const std::string& hex) {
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

std::string toBase64(const uint8_t* data, size_t len) {
  if (len == 0) return "";
  std::string out(((len + 2) / 3) * 4, '\0');
  int n = EVP_EncodeBlock(reinterpret_cast<unsigned char*>(&out[0]), data, static_cast<int>(len));
  if (n < 0) return "";
  out.resize(static_cast<size_t>(n));
  return out;
}

std::optional<std::vector<uint8_t>> fromBase64(const std::string& b64) {
  if (b64.empty()) return std::vector<uint8_t>{};
  std::vector<uint8_t> out((b64.size() / 4) * 3 + 4);
  int n = EVP_DecodeBlock(out.data(), reinterpret_cast<const unsigned char*>(b64.data()),
                          static_cast<int>(b64.size()));
  if (n < 0) return std::nullopt;
  size_t pad = 0;
  if (b64.size() >= 1 && b64[b64.size() - 1] == '=') pad++;
  if (b64.size() >= 2 && b64[b64.size() - 2] == '=') pad++;
  if (static_cast<size_t>(n) < pad) return std::nullopt;
  out.resize(static_cast<size_t>(n) - pad);
  return out;
}

std::optional<std::vector<uint8_t>> hmacRaw(const std::vector<uint8_t>& key, const std::string& msg) {
  unsigned int outLen = 0;
  std::vector<uint8_t> mac(32);
  if (!HMAC(EVP_sha256(), key.data(), static_cast<int>(key.size()),
            reinterpret_cast<const unsigned char*>(msg.data()), msg.size(),
            mac.data(), &outLen) || outLen != 32) {
    return std::nullopt;
  }
  return mac;
}

} // namespace

std::optional<LanEcdhKeyPair> LanPairCrypto::ecdhGenerateP256() {
  EC_KEY* ec = EC_KEY_new_by_curve_name(NID_X9_62_prime256v1);
  if (!ec) return std::nullopt;
  if (EC_KEY_generate_key(ec) != 1) {
    EC_KEY_free(ec);
    return std::nullopt;
  }
  const BIGNUM* privBn = EC_KEY_get0_private_key(ec);
  const EC_POINT* pubPt = EC_KEY_get0_public_key(ec);
  const EC_GROUP* group = EC_KEY_get0_group(ec);
  if (!privBn || !pubPt || !group) {
    EC_KEY_free(ec);
    return std::nullopt;
  }

  uint8_t privBytes[32];
  if (BN_bn2binpad(privBn, privBytes, 32) != 32) {
    EC_KEY_free(ec);
    return std::nullopt;
  }
  uint8_t pubBytes[65];
  size_t pubLen = EC_POINT_point2oct(group, pubPt, POINT_CONVERSION_UNCOMPRESSED, pubBytes, 65, nullptr);
  EC_KEY_free(ec);
  if (pubLen != 65) return std::nullopt;

  return LanEcdhKeyPair{toHex(privBytes, 32), toHex(pubBytes, 65)};
}

std::optional<LanPinDerivation> LanPairCrypto::ecdhDeriveWithPin(
    const std::string& privHex,
    const std::string& peerPubHex,
    const std::string& pin6,
    const std::string& saltHex) {
  auto privBytes = fromHex(privHex);
  auto peerBytes = fromHex(peerPubHex);
  if (!privBytes || privBytes->size() != 32 || !peerBytes || peerBytes->size() != 65 || peerBytes->at(0) != 0x04) {
    return std::nullopt;
  }

  EC_KEY* myEc = EC_KEY_new_by_curve_name(NID_X9_62_prime256v1);
  if (!myEc) return std::nullopt;
  const EC_GROUP* group = EC_KEY_get0_group(myEc);
  BIGNUM* privBn = BN_bin2bn(privBytes->data(), 32, nullptr);
  EC_POINT* peerPt = EC_POINT_new(group);
  if (!privBn || !peerPt || EC_KEY_set_private_key(myEc, privBn) != 1 ||
      EC_POINT_oct2point(group, peerPt, peerBytes->data(), peerBytes->size(), nullptr) != 1) {
    BN_free(privBn);
    EC_POINT_free(peerPt);
    EC_KEY_free(myEc);
    return std::nullopt;
  }

  std::vector<uint8_t> shared(32);
  int secLen = ECDH_compute_key(shared.data(), shared.size(), peerPt, myEc, nullptr);
  BN_free(privBn);
  EC_POINT_free(peerPt);
  EC_KEY_free(myEc);
  if (secLen != 32) return std::nullopt;

  auto pinProof = hmacRaw(shared, "ARKDOCK_PIN_PROOF:" + pin6 + ":" + saltHex);
  auto phoneProof = hmacRaw(shared, "ARKDOCK_PHONE_PROOF:" + pin6 + ":" + saltHex);
  auto pairKey = hmacRaw(shared, "ARKDOCK_PAIR_KEY:" + pin6 + ":" + saltHex);
  if (!pinProof || !phoneProof || !pairKey) return std::nullopt;

  return LanPinDerivation{
      toHex(pinProof->data(), pinProof->size()),
      toHex(phoneProof->data(), phoneProof->size()),
      toHex(pairKey->data(), pairKey->size())
  };
}

std::optional<std::string> LanPairCrypto::hmacSha256Hex(
    const std::string& keyHex,
    const std::string& message) {
  auto keyBytes = fromHex(keyHex);
  if (!keyBytes || keyBytes->empty()) return std::nullopt;
  auto mac = hmacRaw(*keyBytes, message);
  if (!mac) return std::nullopt;
  return toHex(mac->data(), mac->size());
}

std::optional<LanSealedPayload> LanPairCrypto::sealSessionPayload(
    const std::string& pairKeyHex,
    const std::string& nonceHex,
    const std::string& plaintext) {
  auto pairKey = fromHex(pairKeyHex);
  if (!pairKey || pairKey->size() != 32 || nonceHex.empty()) return std::nullopt;
  auto sessionKey = hmacRaw(*pairKey, "ARKDOCK_SESSION:" + nonceHex);
  if (!sessionKey) return std::nullopt;

  uint8_t iv[12];
  if (RAND_bytes(iv, sizeof(iv)) != 1) return std::nullopt;

  EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
  if (!ctx) return std::nullopt;

  std::vector<uint8_t> ct(plaintext.size());
  uint8_t tag[16];
  int len = 0, total = 0;
  bool ok = EVP_EncryptInit_ex(ctx, EVP_aes_256_gcm(), nullptr, nullptr, nullptr) == 1 &&
            EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, nullptr) == 1 &&
            EVP_EncryptInit_ex(ctx, nullptr, nullptr, sessionKey->data(), iv) == 1 &&
            EVP_EncryptUpdate(ctx, nullptr, &len,
                              reinterpret_cast<const unsigned char*>(nonceHex.data()),
                              static_cast<int>(nonceHex.size())) == 1 &&
            (plaintext.empty() ||
             EVP_EncryptUpdate(ctx, ct.data(), &len,
                               reinterpret_cast<const unsigned char*>(plaintext.data()),
                               static_cast<int>(plaintext.size())) == 1);
  if (ok) {
    total = plaintext.empty() ? 0 : len;
    ok = EVP_EncryptFinal_ex(ctx, ct.data() + total, &len) == 1 &&
         EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, tag) == 1;
    total += len;
  }
  EVP_CIPHER_CTX_free(ctx);
  if (!ok) return std::nullopt;
  ct.resize(static_cast<size_t>(total));

  return LanSealedPayload{
      toBase64(iv, sizeof(iv)),
      toBase64(ct.data(), ct.size()),
      toBase64(tag, sizeof(tag))
  };
}

std::optional<std::string> LanPairCrypto::openSessionPayload(
    const std::string& pairKeyHex,
    const std::string& nonceHex,
    const std::string& ivB64,
    const std::string& ctB64,
    const std::string& tagB64) {
  auto pairKey = fromHex(pairKeyHex);
  auto iv = fromBase64(ivB64);
  auto ct = fromBase64(ctB64);
  auto tag = fromBase64(tagB64);
  if (!pairKey || pairKey->size() != 32 || nonceHex.empty() ||
      !iv || iv->size() != 12 || !ct || !tag || tag->size() != 16) {
    return std::nullopt;
  }
  auto sessionKey = hmacRaw(*pairKey, "ARKDOCK_SESSION:" + nonceHex);
  if (!sessionKey) return std::nullopt;

  EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
  if (!ctx) return std::nullopt;

  std::string pt(ct->size(), '\0');
  int len = 0, total = 0;
  bool ok = EVP_DecryptInit_ex(ctx, EVP_aes_256_gcm(), nullptr, nullptr, nullptr) == 1 &&
            EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, nullptr) == 1 &&
            EVP_DecryptInit_ex(ctx, nullptr, nullptr, sessionKey->data(), iv->data()) == 1 &&
            EVP_DecryptUpdate(ctx, nullptr, &len,
                              reinterpret_cast<const unsigned char*>(nonceHex.data()),
                              static_cast<int>(nonceHex.size())) == 1 &&
            (ct->empty() ||
             EVP_DecryptUpdate(ctx, reinterpret_cast<unsigned char*>(&pt[0]), &len,
                               ct->data(), static_cast<int>(ct->size())) == 1);
  if (ok) {
    total = ct->empty() ? 0 : len;
    ok = EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, tag->data()) == 1 &&
         EVP_DecryptFinal_ex(ctx, reinterpret_cast<unsigned char*>(&pt[0]) + total, &len) == 1;
    total += len;
  }
  EVP_CIPHER_CTX_free(ctx);
  if (!ok) return std::nullopt;
  pt.resize(static_cast<size_t>(total));
  return pt;
}

} // namespace arkdock
