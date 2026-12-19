/**
 * [INPUT]: 依赖标准 C++17 (<cstdint>, <string>, <vector>)
 * [OUTPUT]: 声明端侧凭据密码学校验与解析接口 (ComputeKeystorePubKeySha256、InspectCertFile、InspectProfileFile)
 * [POS]: poc/poc2-hap-resigner 凭据只读校验层，用于验证 .p12 / .cer / .p7b 公钥绑定、有效期与 UDID 列表
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC2_CRED_INSPECTOR_H
#define ARKDOCK_POC2_CRED_INSPECTOR_H

#include <cstdint>
#include <string>
#include <vector>

namespace arkdock {

struct CertInspectResult {
    bool ok = false;
    int certCount = 0;
    bool isValidChain = false;
    std::string subject;
    std::string issuer;
    std::string serialHex;
    int64_t notBeforeEpoch = 0;
    int64_t notAfterEpoch = 0;
    std::string notBeforeIso;
    std::string notAfterIso;
    int validDays = 0;
    std::string pubKeySha256;
    std::string certDerSha256;
    bool checkedKeystore = false;
    bool matchesKeystore = false;
    std::string error;
};

struct ProfileInspectResult {
    bool ok = false;
    bool signatureValid = false;
    std::string uuid;
    std::string type;
    std::string distributionType;
    std::string developerId;
    std::string bundleName;
    std::string appIdentifier;
    std::string apl;
    std::string appFeature;
    int64_t notBeforeEpoch = 0;
    int64_t notAfterEpoch = 0;
    std::string notBeforeIso;
    std::string notAfterIso;
    int validDays = 0;
    std::vector<std::string> deviceIds;
    std::vector<std::string> allowedAcls;
    std::vector<std::string> restrictedPermissions;
    std::string devCertPubKeySha256;
    bool checkedCert = false;
    bool matchesCert = false;
    std::string error;
};

bool ComputeKeystorePubKeySha256(
    const std::string& keystoreFile,
    const std::string& keystorePwd,
    const std::string& keyAlias,
    const std::string& keyPwd,
    std::string& outSha256,
    std::string& outError
);

CertInspectResult InspectCertFile(
    const std::string& cerPath,
    const std::string& keystoreFile = "",
    const std::string& keystorePwd = "",
    const std::string& keyAlias = "",
    const std::string& keyPwd = ""
);

ProfileInspectResult InspectProfileFile(
    const std::string& p7bPath,
    const std::string& expectedPubKeySha256 = ""
);

}  // namespace arkdock

#endif  // ARKDOCK_POC2_CRED_INSPECTOR_H
