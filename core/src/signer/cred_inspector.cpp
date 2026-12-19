#include "arkdock/cred_inspector.hpp"
#include "arkdock/sync_crypto.hpp"

#include <openssl/bio.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

#include <ctime>
#include <fstream>
#include <sstream>
#include <vector>

namespace arkdock {
namespace {

int64_t asn1TimeToEpoch(const ASN1_TIME* t) {
  if (!t) return 0;
  struct tm tmVal {};
  if (ASN1_TIME_to_tm(t, &tmVal) != 1) return 0;
#if defined(_WIN32)
  return static_cast<int64_t>(_mkgmtime(&tmVal));
#else
  return static_cast<int64_t>(timegm(&tmVal));
#endif
}

std::string x509NameToString(X509_NAME* name) {
  if (!name) return "";
  BIO* bio = BIO_new(BIO_s_mem());
  if (!bio) return "";
  X509_NAME_print_ex(bio, name, 0, XN_FLAG_ONELINE);
  char* ptr = nullptr;
  long len = BIO_get_mem_data(bio, &ptr);
  std::string out(ptr && len > 0 ? ptr : "", len > 0 ? static_cast<size_t>(len) : 0);
  BIO_free(bio);
  return out;
}

std::string computeSpkiSha256Upper(EVP_PKEY* pkey) {
  if (!pkey) return "";
  int derLen = i2d_PUBKEY(pkey, nullptr);
  if (derLen <= 0) return "";
  std::vector<uint8_t> der(static_cast<size_t>(derLen));
  unsigned char* p = der.data();
  if (i2d_PUBKEY(pkey, &p) != derLen) return "";

  std::vector<uint8_t> digest(EVP_MAX_MD_SIZE);
  unsigned int outLen = 0;
  if (EVP_Digest(der.data(), der.size(), digest.data(), &outLen, EVP_sha256(), nullptr) != 1) {
    return "";
  }
  digest.resize(outLen);
  return SyncCrypto::toHex(digest, true);
}

X509* loadCertFromFile(const std::filesystem::path& cerPath) {
  std::ifstream in(cerPath, std::ios::binary);
  if (!in) return nullptr;
  std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
  if (data.empty()) return nullptr;

  BIO* bio = BIO_new_mem_buf(data.data(), static_cast<int>(data.size()));
  if (!bio) return nullptr;

  // 华为 AGC .cer 多为 Root-first 证书链（Root CA -> Intermediate CA -> Leaf Debug Cert）
  // 遍历全部 PEM 块，优先返回非 CA 叶子证书；若无明显标记则返回链尾证书
  std::vector<X509*> chain;
  while (X509* c = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr)) {
    chain.push_back(c);
  }
  BIO_free(bio);

  if (!chain.empty()) {
    X509* chosen = nullptr;
    for (X509* c : chain) {
      if (X509_check_ca(c) == 0) {
        chosen = c;
        break;
      }
    }
    if (!chosen) {
      chosen = chain.back();
    }
    for (X509* c : chain) {
      if (c != chosen) X509_free(c);
    }
    return chosen;
  }

  const unsigned char* p = data.data();
  return d2i_X509(nullptr, &p, static_cast<long>(data.size()));
}

} // namespace

bool CredInspector::computeP12PubKeySha256(
    const std::filesystem::path& p12Path,
    const std::string& p12Password,
    std::string& outSha256Upper,
    std::string& outError) {
  std::ifstream in(p12Path, std::ios::binary);
  if (!in) {
    outError = "无法打开 .p12 文件";
    return false;
  }
  std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
  if (data.empty()) {
    outError = ".p12 文件为空";
    return false;
  }

  BIO* bio = BIO_new_mem_buf(data.data(), static_cast<int>(data.size()));
  if (!bio) {
    outError = "创建 OpenSSL BIO 失败";
    return false;
  }
  PKCS12* p12 = d2i_PKCS12_bio(bio, nullptr);
  BIO_free(bio);
  if (!p12) {
    outError = "解析 PKCS#12 结构失败";
    return false;
  }

  EVP_PKEY* pkey = nullptr;
  X509* cert = nullptr;
  STACK_OF(X509)* ca = nullptr;
  int ok = PKCS12_parse(p12, p12Password.c_str(), &pkey, &cert, &ca);
  PKCS12_free(p12);
  if (ok != 1 || !pkey) {
    if (pkey) EVP_PKEY_free(pkey);
    if (cert) X509_free(cert);
    if (ca) sk_X509_pop_free(ca, X509_free);
    outError = "PKCS#12 密码错误或缺少私钥";
    return false;
  }

  outSha256Upper = computeSpkiSha256Upper(pkey);
  EVP_PKEY_free(pkey);
  if (cert) X509_free(cert);
  if (ca) sk_X509_pop_free(ca, X509_free);

  if (outSha256Upper.empty()) {
    outError = "计算 SPKI SHA-256 失败";
    return false;
  }
  return true;
}

CertInspectResult CredInspector::inspectCertFile(
    const std::filesystem::path& cerPath,
    const std::filesystem::path& p12Path,
    const std::string& p12Password) {
  CertInspectResult res;
  X509* cert = loadCertFromFile(cerPath);
  if (!cert) {
    res.error = "无法解析 X.509 证书文件";
    return res;
  }

  res.subject = x509NameToString(X509_get_subject_name(cert));
  res.issuer = x509NameToString(X509_get_issuer_name(cert));
  res.notBeforeEpoch = asn1TimeToEpoch(X509_get0_notBefore(cert));
  res.notAfterEpoch = asn1TimeToEpoch(X509_get0_notAfter(cert));
  if (res.notAfterEpoch > res.notBeforeEpoch) {
    res.validDays = static_cast<int>((res.notAfterEpoch - res.notBeforeEpoch + 43200) / 86400);
  }

  std::vector<uint8_t> derDigest(EVP_MAX_MD_SIZE);
  unsigned int derLen = 0;
  if (X509_digest(cert, EVP_sha256(), derDigest.data(), &derLen) == 1) {
    derDigest.resize(derLen);
    res.certDerSha256 = SyncCrypto::toHex(derDigest, true);
  }

  EVP_PKEY* pkey = X509_get0_pubkey(cert);
  res.pubKeySha256 = computeSpkiSha256Upper(pkey);
  X509_free(cert);

  if (!p12Path.empty()) {
    res.checkedKeystore = true;
    std::string p12Pub;
    std::string p12Err;
    if (computeP12PubKeySha256(p12Path, p12Password, p12Pub, p12Err)) {
      res.matchesKeystore = (!res.pubKeySha256.empty() && res.pubKeySha256 == p12Pub);
    } else {
      res.error = p12Err;
      return res;
    }
  }

  res.ok = !res.certDerSha256.empty();
  return res;
}

} // namespace arkdock
