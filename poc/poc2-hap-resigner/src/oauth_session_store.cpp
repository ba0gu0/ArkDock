/**
 * [INPUT]: 依赖 deveco_oauth.h、http_client.h、cJSON 与 POSIX 文件控制接口 (open/fchmod/write)
 * [OUTPUT]: 实现 OAuthSession 的 0600 权限 JSON 持久化与反序列化加载 (SaveOAuthSession、LoadOAuthSession)
 * [POS]: poc/poc2-hap-resigner OAuth 会话落盘存储模块，隔离凭据 I/O 与网络认证逻辑
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "deveco_oauth.h"
#include "http_client.h"

#include "cJSON.h"

#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <sys/stat.h>
#ifdef _WIN32
#include <io.h>
#else
#include <unistd.h>
#endif

namespace arkdock {
namespace {

std::string ReadJsonString(const cJSON* obj, const char* key) {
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

}  // namespace

// ============================================================================
// 会话持久化（强制 0600 权限，防止 Token 泄露给同机其他用户）
// ============================================================================

bool SaveOAuthSession(const std::string& filePath, const OAuthSession& session, std::string& outError) {
    outError.clear();
    if (filePath.empty()) {
        outError = "session filePath is empty";
        return false;
    }

    std::error_code ec;
    auto parent = std::filesystem::path(filePath).parent_path();
    if (!parent.empty()) {
        std::filesystem::create_directories(parent, ec);
    }

    cJSON* root = cJSON_CreateObject();
    cJSON_AddStringToObject(root, "userId", session.userId.c_str());
    cJSON_AddStringToObject(root, "teamId", session.teamId.c_str());
    cJSON_AddStringToObject(root, "userName", session.userName.c_str());
    cJSON_AddStringToObject(root, "nationalCode", session.nationalCode.c_str());
    cJSON_AddStringToObject(root, "realName", session.realName.c_str());
    cJSON_AddStringToObject(root, "siteId", session.siteId.c_str());
    cJSON_AddStringToObject(root, "countryCode", session.countryCode.c_str());
    cJSON_AddStringToObject(root, "jwtToken", session.jwtToken.c_str());
    cJSON_AddStringToObject(root, "accessToken", session.accessToken.c_str());
    cJSON_AddStringToObject(root, "refreshToken", session.refreshToken.c_str());
    cJSON_AddStringToObject(root, "loginHost", session.loginHost.c_str());
    cJSON_AddStringToObject(root, "agcSignHost", session.agcSignHost.c_str());
    cJSON_AddStringToObject(root, "agcUpsHost", session.agcUpsHost.c_str());
    cJSON_AddNumberToObject(root, "updatedAtEpoch", static_cast<double>(session.updatedAtEpoch));

    char* jsonText = cJSON_Print(root);
    cJSON_Delete(root);
    if (jsonText == nullptr) {
        outError = "failed to serialize OAuthSession JSON";
        return false;
    }

#ifdef _WIN32
    int fd = ::_open(filePath.c_str(), _O_WRONLY | _O_CREAT | _O_TRUNC | _O_BINARY, _S_IREAD | _S_IWRITE);
    if (fd < 0) {
        cJSON_free(jsonText);
        outError = std::string("_open() session file failed: ") + std::strerror(errno);
        return false;
    }
    size_t len = std::strlen(jsonText);
    size_t written = 0;
    bool writeOk = true;
    while (written < len) {
        int n = ::_write(fd, jsonText + written, static_cast<unsigned int>(len - written));
        if (n <= 0) {
            writeOk = false;
            outError = std::string("_write() session file failed: ") + std::strerror(errno);
            break;
        }
        written += static_cast<size_t>(n);
    }
    ::_close(fd);
#else
    int fd = ::open(filePath.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) {
        cJSON_free(jsonText);
        outError = std::string("open() session file failed: ") + std::strerror(errno);
        return false;
    }
    ::fchmod(fd, 0600);

    size_t len = std::strlen(jsonText);
    size_t written = 0;
    bool writeOk = true;
    while (written < len) {
        ssize_t n = ::write(fd, jsonText + written, len - written);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            writeOk = false;
            outError = std::string("write() session file failed: ") + std::strerror(errno);
            break;
        }
        written += static_cast<size_t>(n);
    }
    ::close(fd);
#endif
    cJSON_free(jsonText);
    return writeOk;
}

bool LoadOAuthSession(const std::string& filePath, OAuthSession& outSession, std::string& outError) {
    outError.clear();
    std::ifstream ifs(filePath, std::ios::binary);
    if (!ifs.is_open()) {
        outError = "cannot open session file: " + filePath;
        return false;
    }
    std::ostringstream oss;
    oss << ifs.rdbuf();
    std::string raw = oss.str();

    cJSON* root = cJSON_ParseWithLength(raw.data(), raw.size());
    if (root == nullptr || !cJSON_IsObject(root)) {
        if (root != nullptr) cJSON_Delete(root);
        outError = "invalid OAuthSession JSON in: " + filePath;
        return false;
    }

    outSession.userId = ReadJsonString(root, "userId");
    outSession.teamId = ReadJsonString(root, "teamId");
    outSession.userName = ReadJsonString(root, "userName");
    outSession.nationalCode = ReadJsonString(root, "nationalCode");
    outSession.realName = ReadJsonString(root, "realName");
    outSession.siteId = ReadJsonString(root, "siteId");
    outSession.countryCode = ReadJsonString(root, "countryCode");
    if (outSession.countryCode.empty()) outSession.countryCode = "CN";
    outSession.jwtToken = ReadJsonString(root, "jwtToken");
    outSession.accessToken = ReadJsonString(root, "accessToken");
    outSession.refreshToken = ReadJsonString(root, "refreshToken");
    outSession.loginHost = StripTrailingSlash(ReadJsonString(root, "loginHost"));
    outSession.agcSignHost = StripTrailingSlash(ReadJsonString(root, "agcSignHost"));
    outSession.agcUpsHost = StripTrailingSlash(ReadJsonString(root, "agcUpsHost"));
    outSession.updatedAtEpoch = ReadJsonInt64(root, "updatedAtEpoch");

    cJSON_Delete(root);
    return true;
}

}  // namespace arkdock
