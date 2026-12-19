/**
 * [INPUT]: 依赖 cred_inspector.h、resigner_engine.h、OpenSSL 3.x (X509/EVP/SHA256)、cJSON 与上游 KeyStoreHelper / PKCS7Data
 * [OUTPUT]: 实现 .p12 公钥指纹提取、.cer 证书链解析与私钥匹配校验、.p7b Profile 验签及字段提取
 * [POS]: poc/poc2-hap-resigner 凭据校验实现，确保端侧重签前 .p12 / .cer / .p7b / UDID / bundleName 完整一致
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "cred_inspector.h"
#include "resigner_engine.h"

#include "cJSON.h"
#include "file_utils.h"
#include "key_store_helper.h"
#include "pkcs7_data.h"
#include "securec.h"

#include <openssl/bio.h>
#include <openssl/bn.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/sha.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

#include <cstdio>
#include <cstring>
#include <ctime>
#include <sstream>
#include <vector>

namespace arkdock {
namespace {

// ============================================================================
// 通用编码、时间与指纹原语
// ============================================================================

std::string BytesToHex(const unsigned char* data, size_t len) {
    static const char kHex[] = "0123456789abcdef";
    std::string out;
    out.reserve(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out.push_back(kHex[(data[i] >> 4) & 0x0F]);
        out.push_back(kHex[data[i] & 0x0F]);
    }
    return out;
}

int64_t CivilDaysFromYmd(int64_t y, unsigned m, unsigned d) {
    y -= m <= 2;
    const int64_t era = (y >= 0 ? y : y - 399) / 400;
    const unsigned yoe = static_cast<unsigned>(y - era * 400);
    const unsigned doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    const unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + static_cast<int64_t>(doe) - 719468;
}

int64_t UtcTmToEpoch(const struct tm& t) {
    const int64_t days = CivilDaysFromYmd(
        static_cast<int64_t>(t.tm_year) + 1900,
        static_cast<unsigned>(t.tm_mon + 1),
        static_cast<unsigned>(t.tm_mday)
    );
    return days * 86400 + static_cast<int64_t>(t.tm_hour) * 3600
        + static_cast<int64_t>(t.tm_min) * 60 + static_cast<int64_t>(t.tm_sec);
}

std::string EpochToIsoUtc(int64_t epochSec) {
    if (epochSec <= 0) {
        return "";
    }
    time_t tt = static_cast<time_t>(epochSec);
    struct tm utc {};
#ifdef _WIN32
    if (gmtime_s(&utc, &tt) != 0) {
        return "";
    }
#else
    if (gmtime_r(&tt, &utc) == nullptr) {
        return "";
    }
#endif
    char buf[32] = {0};
    snprintf_s(buf, sizeof(buf), sizeof(buf) - 1, "%04d-%02d-%02d %02d:%02d:%02dZ",
               utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday,
               utc.tm_hour, utc.tm_min, utc.tm_sec);
    return std::string(buf);
}

bool Asn1TimeToUtc(const ASN1_TIME* t, int64_t& outEpoch, std::string& outIso) {
    if (t == nullptr) return false;
    struct tm utc {};
    if (ASN1_TIME_to_tm(t, &utc) != 1) {
        return false;
    }
    outEpoch = UtcTmToEpoch(utc);
    char buf[32] = {0};
    snprintf_s(buf, sizeof(buf), sizeof(buf) - 1, "%04d-%02d-%02d %02d:%02d:%02dZ",
               utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday,
               utc.tm_hour, utc.tm_min, utc.tm_sec);
    outIso = buf;
    return true;
}

std::string X509NameToString(const X509_NAME* name) {
    if (name == nullptr) return "";
    BIO* mem = BIO_new(BIO_s_mem());
    if (mem == nullptr) return "";
    X509_NAME_print_ex(mem, name, 0, XN_FLAG_RFC2253);
    char* ptr = nullptr;
    long len = BIO_get_mem_data(mem, &ptr);
    std::string out = (ptr != nullptr && len > 0) ? std::string(ptr, static_cast<size_t>(len)) : "";
    BIO_free(mem);
    return out;
}

std::string X509SerialToHex(const X509* cert) {
    const ASN1_INTEGER* serial = X509_get0_serialNumber(cert);
    if (serial == nullptr) return "";
    BIGNUM* bn = ASN1_INTEGER_to_BN(serial, nullptr);
    if (bn == nullptr) return "";
    char* hex = BN_bn2hex(bn);
    std::string out = hex != nullptr ? std::string(hex) : "";
    OPENSSL_free(hex);
    BN_free(bn);
    return out;
}

std::string ComputeEvpPubKeySha256(EVP_PKEY* pkey) {
    if (pkey == nullptr) return "";
    int len = i2d_PUBKEY(pkey, nullptr);
    if (len <= 0) return "";
    std::vector<unsigned char> der(static_cast<size_t>(len));
    unsigned char* p = der.data();
    if (i2d_PUBKEY(pkey, &p) != len) {
        return "";
    }
    unsigned char digest[SHA256_DIGEST_LENGTH] = {0};
    SHA256(der.data(), der.size(), digest);
    return BytesToHex(digest, SHA256_DIGEST_LENGTH);
}

std::string ComputeX509PubKeySha256(X509* cert) {
    if (cert == nullptr) return "";
    EVP_PKEY* pub = X509_get_pubkey(cert);
    if (pub == nullptr) return "";
    std::string fp = ComputeEvpPubKeySha256(pub);
    EVP_PKEY_free(pub);
    return fp;
}

std::string ComputeX509DerSha256(X509* cert) {
    if (cert == nullptr) return "";
    int len = i2d_X509(cert, nullptr);
    if (len <= 0) return "";
    std::vector<unsigned char> der(static_cast<size_t>(len));
    unsigned char* p = der.data();
    if (i2d_X509(cert, &p) != len) {
        return "";
    }
    unsigned char digest[SHA256_DIGEST_LENGTH] = {0};
    SHA256(der.data(), der.size(), digest);
    return BytesToHex(digest, SHA256_DIGEST_LENGTH);
}

// 华为 AGC 实网下发的 .cer PEM 链顺序为 Root CA -> Sub CA -> Leaf，而 OpenSSL 常用链为 Leaf -> Sub -> Root；
// 优先通过上游 PKCS7Data::SortX509Stack 拓扑排序定位叶子证书，并辅以非 CA 基本约束筛选。
X509* SelectLeafCertificate(const std::vector<X509*>& certs) {
    if (certs.empty()) return nullptr;
    if (certs.size() == 1) return certs[0];

    STACK_OF(X509)* stack = sk_X509_new_null();
    if (stack != nullptr) {
        for (X509* c : certs) {
            sk_X509_push(stack, c);
        }
        if (OHOS::SignatureTools::PKCS7Data::SortX509Stack(stack) == 0 && sk_X509_num(stack) > 0) {
            X509* sortedLeaf = sk_X509_value(stack, 0);
            sk_X509_free(stack);
            if (sortedLeaf != nullptr) {
                return sortedLeaf;
            }
        } else {
            sk_X509_free(stack);
        }
    }

    for (X509* c : certs) {
        if (X509_check_ca(c) == 0) {
            return c;
        }
    }
    return certs.back();
}

std::string ComputePemCertPubKeySha256(const std::string& certPem) {
    if (certPem.empty()) return "";
    BIO* bio = BIO_new_mem_buf(certPem.data(), static_cast<int>(certPem.size()));
    if (bio == nullptr) return "";
    std::vector<X509*> certs;
    while (X509* c = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr)) {
        certs.push_back(c);
    }
    BIO_free(bio);
    if (certs.empty()) return "";
    X509* leaf = SelectLeafCertificate(certs);
    std::string fp = ComputeX509PubKeySha256(leaf);
    for (X509* c : certs) {
        X509_free(c);
    }
    return fp;
}

std::string ReadJsonStr(const cJSON* obj, const char* key) {
    if (obj == nullptr) return "";
    const cJSON* item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (item != nullptr && cJSON_IsString(item) && item->valuestring != nullptr) {
        return item->valuestring;
    }
    return "";
}

int64_t ReadJsonInt64(const cJSON* obj, const char* key) {
    if (obj == nullptr) return 0;
    const cJSON* item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (item != nullptr && cJSON_IsNumber(item)) {
        return static_cast<int64_t>(item->valuedouble);
    }
    return 0;
}

void ReadJsonStrArray(const cJSON* obj, const char* key, std::vector<std::string>& out) {
    if (obj == nullptr) return;
    const cJSON* arr = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (arr == nullptr || !cJSON_IsArray(arr)) return;
    const cJSON* elem = nullptr;
    cJSON_ArrayForEach(elem, arr) {
        if (cJSON_IsString(elem) && elem->valuestring != nullptr) {
            out.emplace_back(elem->valuestring);
        }
    }
}

}  // namespace

// ============================================================================
// 1. 提取 .p12 密钥库中指定 alias 的公钥 SHA-256 指纹
// ============================================================================

bool ComputeKeystorePubKeySha256(
    const std::string& keystoreFile,
    const std::string& keystorePwd,
    const std::string& keyAlias,
    const std::string& keyPwd,
    std::string& outSha256,
    std::string& outError
) {
    EnsureOpenSslProviders();
    outSha256.clear();
    outError.clear();

    std::string pathCopy = keystoreFile;
    std::vector<char> ksPwdBuf(keystorePwd.begin(), keystorePwd.end());
    ksPwdBuf.push_back('\0');
    std::string effKeyPwd = keyPwd.empty() ? keystorePwd : keyPwd;
    std::vector<char> kPwdBuf(effKeyPwd.begin(), effKeyPwd.end());
    kPwdBuf.push_back('\0');

    OHOS::SignatureTools::KeyStoreHelper helper;
    EVP_PKEY* pkey = nullptr;
    int rc = helper.ReadKeyStore(pathCopy, ksPwdBuf.data(), keyAlias, kPwdBuf.data(), &pkey);
    if (rc != 0 || pkey == nullptr) {
        // 上游 hapsigntool_cpp generate-keypair 会将 keyAlias 小写化写入 .p12，此处兼容大小写别名回退
        std::string lowerAlias = keyAlias;
        for (char& c : lowerAlias) {
            if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
        }
        if (lowerAlias != keyAlias) {
            if (pkey != nullptr) {
                EVP_PKEY_free(pkey);
                pkey = nullptr;
            }
            OHOS::SignatureTools::KeyStoreHelper retryHelper;
            rc = retryHelper.ReadKeyStore(pathCopy, ksPwdBuf.data(), lowerAlias, kPwdBuf.data(), &pkey);
        }
    }

    memset_s(ksPwdBuf.data(), ksPwdBuf.size(), 0, ksPwdBuf.size());
    memset_s(kPwdBuf.data(), kPwdBuf.size(), 0, kPwdBuf.size());

    if (rc != 0 || pkey == nullptr) {
        if (pkey != nullptr) EVP_PKEY_free(pkey);
        outError = "failed to read key alias from keystore (check path/password/alias)";
        return false;
    }

    outSha256 = ComputeEvpPubKeySha256(pkey);
    EVP_PKEY_free(pkey);
    if (outSha256.empty()) {
        outError = "failed to compute SPKI SHA-256 for keystore key";
        return false;
    }
    return true;
}

// ============================================================================
// 2. 解析 .cer 证书链（兼容 PEM 链与 DER 单证书）并与本地 .p12 交叉比对
// ============================================================================

CertInspectResult InspectCertFile(
    const std::string& cerPath,
    const std::string& keystoreFile,
    const std::string& keystorePwd,
    const std::string& keyAlias,
    const std::string& keyPwd
) {
    EnsureOpenSslProviders();
    CertInspectResult res;

    BIO* bio = BIO_new_file(cerPath.c_str(), "rb");
    if (bio == nullptr) {
        res.error = "cannot open cert file: " + cerPath;
        return res;
    }

    std::vector<X509*> certs;
    while (X509* c = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr)) {
        certs.push_back(c);
    }
    BIO_free(bio);

    // 若非 PEM，回退尝试 DER 单证书解析
    if (certs.empty()) {
        BIO* derBio = BIO_new_file(cerPath.c_str(), "rb");
        if (derBio != nullptr) {
            X509* c = d2i_X509_bio(derBio, nullptr);
            if (c != nullptr) {
                certs.push_back(c);
            }
            BIO_free(derBio);
        }
    }

    if (certs.empty()) {
        res.error = "file is neither PEM nor DER X.509 certificate";
        return res;
    }

    X509* leaf = SelectLeafCertificate(certs);
    res.certCount = static_cast<int>(certs.size());
    // 上游 hapsigntool_cpp 要求 appCertFile 包含 2~3 级完整 PEM 证书链
    res.isValidChain = (res.certCount >= 2 && res.certCount <= 3);
    res.subject = X509NameToString(X509_get_subject_name(leaf));
    res.issuer = X509NameToString(X509_get_issuer_name(leaf));
    res.serialHex = X509SerialToHex(leaf);
    Asn1TimeToUtc(X509_get0_notBefore(leaf), res.notBeforeEpoch, res.notBeforeIso);
    Asn1TimeToUtc(X509_get0_notAfter(leaf), res.notAfterEpoch, res.notAfterIso);
    if (res.notAfterEpoch > res.notBeforeEpoch) {
        res.validDays = static_cast<int>((res.notAfterEpoch - res.notBeforeEpoch) / 86400);
    }
    res.pubKeySha256 = ComputeX509PubKeySha256(leaf);
    res.certDerSha256 = ComputeX509DerSha256(leaf);

    for (X509* c : certs) {
        X509_free(c);
    }

    if (!keystoreFile.empty() && !keyAlias.empty()) {
        res.checkedKeystore = true;
        std::string ksFp;
        std::string ksErr;
        if (ComputeKeystorePubKeySha256(keystoreFile, keystorePwd, keyAlias, keyPwd, ksFp, ksErr)) {
            res.matchesKeystore = (!res.pubKeySha256.empty() && res.pubKeySha256 == ksFp);
        } else {
            res.matchesKeystore = false;
        }
    }

    res.ok = true;
    return res;
}

// ============================================================================
// 3. 解析并验签 .p7b Provision Profile，提取 bundleName / UDID / 有效期与绑定证书指纹
// ============================================================================

ProfileInspectResult InspectProfileFile(
    const std::string& p7bPath,
    const std::string& expectedPubKeySha256
) {
    EnsureOpenSslProviders();
    ProfileInspectResult res;

    std::string rawBytes;
    if (OHOS::SignatureTools::FileUtils::ReadFile(p7bPath, rawBytes) < 0 || rawBytes.empty()) {
        res.error = "cannot read profile file: " + p7bPath;
        return res;
    }

    OHOS::SignatureTools::PKCS7Data p7Data;
    if (p7Data.Parse(rawBytes) < 0) {
        res.error = "invalid PKCS7 .p7b structure";
        return res;
    }
    res.signatureValid = (p7Data.Verify() == 0);

    std::string profileJson;
    if (p7Data.GetContent(profileJson) < 0 || profileJson.empty()) {
        res.error = "failed to extract JSON payload from .p7b";
        return res;
    }

    cJSON* root = cJSON_Parse(profileJson.c_str());
    if (root == nullptr || !cJSON_IsObject(root)) {
        if (root != nullptr) cJSON_Delete(root);
        res.error = "embedded profile content is not valid JSON";
        return res;
    }

    res.uuid = ReadJsonStr(root, "uuid");
    res.type = ReadJsonStr(root, "type");
    res.distributionType = ReadJsonStr(root, "app-distribution-type");

    const cJSON* bundleInfo = cJSON_GetObjectItemCaseSensitive(root, "bundle-info");
    if (bundleInfo != nullptr && cJSON_IsObject(bundleInfo)) {
        res.developerId = ReadJsonStr(bundleInfo, "developer-id");
        res.bundleName = ReadJsonStr(bundleInfo, "bundle-name");
        res.appIdentifier = ReadJsonStr(bundleInfo, "app-identifier");
        res.apl = ReadJsonStr(bundleInfo, "apl");
        res.appFeature = ReadJsonStr(bundleInfo, "app-feature");
        std::string certPem = ReadJsonStr(bundleInfo, "development-certificate");
        if (certPem.empty()) {
            certPem = ReadJsonStr(bundleInfo, "distribution-certificate");
        }
        res.devCertPubKeySha256 = ComputePemCertPubKeySha256(certPem);
    }

    const cJSON* validity = cJSON_GetObjectItemCaseSensitive(root, "validity");
    if (validity != nullptr && cJSON_IsObject(validity)) {
        res.notBeforeEpoch = ReadJsonInt64(validity, "not-before");
        res.notAfterEpoch = ReadJsonInt64(validity, "not-after");
        res.notBeforeIso = EpochToIsoUtc(res.notBeforeEpoch);
        res.notAfterIso = EpochToIsoUtc(res.notAfterEpoch);
        if (res.notAfterEpoch > res.notBeforeEpoch) {
            res.validDays = static_cast<int>((res.notAfterEpoch - res.notBeforeEpoch) / 86400);
        }
    }

    const cJSON* debugInfo = cJSON_GetObjectItemCaseSensitive(root, "debug-info");
    if (debugInfo != nullptr && cJSON_IsObject(debugInfo)) {
        ReadJsonStrArray(debugInfo, "device-ids", res.deviceIds);
    }

    const cJSON* acls = cJSON_GetObjectItemCaseSensitive(root, "acls");
    if (acls != nullptr && cJSON_IsObject(acls)) {
        ReadJsonStrArray(acls, "allowed-acls", res.allowedAcls);
    }

    const cJSON* perms = cJSON_GetObjectItemCaseSensitive(root, "permissions");
    if (perms != nullptr && cJSON_IsObject(perms)) {
        ReadJsonStrArray(perms, "restricted-permissions", res.restrictedPermissions);
    }

    cJSON_Delete(root);

    if (!expectedPubKeySha256.empty()) {
        res.checkedCert = true;
        res.matchesCert = (!res.devCertPubKeySha256.empty() && res.devCertPubKeySha256 == expectedPubKeySha256);
    }

    res.ok = true;
    return res;
}

}  // namespace arkdock
