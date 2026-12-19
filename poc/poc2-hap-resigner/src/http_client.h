/**
 * [INPUT]: 依赖标准 C++17 (<cstdint>, <map>, <string>, <utility>, <vector>)
 * [OUTPUT]: 声明基于 POSIX Socket + OpenSSL 3.x TLS 的 HTTP/HTTPS 客户端与 URL/表单编解码原语
 * [POS]: poc/poc2-hap-resigner 底层网络传输层，零三方网络库依赖，同时兼容 macOS 宿主机与 HarmonyOS arm64-v8a NAPI
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC2_HTTP_CLIENT_H
#define ARKDOCK_POC2_HTTP_CLIENT_H

#include <cstdint>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace arkdock {

struct ParsedUrl {
    bool valid = false;
    std::string scheme;
    std::string host;
    uint16_t port = 0;
    std::string pathWithQuery;
    std::string error;
};

struct HttpRequest {
    std::string method = "GET";
    std::string url;
    std::vector<std::pair<std::string, std::string>> headers;
    std::string body;
    int connectTimeoutMs = 15000;
    int ioTimeoutMs = 30000;
    bool followRedirects = false;
    int maxRedirects = 5;
    std::string caFile;
};

struct HttpResponse {
    bool ok = false;
    int statusCode = 0;
    std::map<std::string, std::string> headers;  // 全部转换为小写 header 名
    std::string body;
    std::string error;
};

// ============================================================================
// URL 与表单纯函数原语（可离线单元测试）
// ============================================================================

ParsedUrl ParseUrl(const std::string& url);
std::string StripTrailingSlash(const std::string& url);
std::string UrlEncode(const std::string& raw);
std::string UrlDecode(const std::string& encoded);
std::string EncodeFormUrlEncoded(const std::vector<std::pair<std::string, std::string>>& fields);
std::map<std::string, std::string> ParseFormUrlEncoded(const std::string& body);
std::map<std::string, std::string> ParseMultipartFormFields(
    const std::string& body,
    const std::string& contentType
);
std::string JsonEscapeString(const std::string& raw);
std::string ToLowerAscii(const std::string& s);

// ============================================================================
// HTTP/HTTPS 请求与文件下载
// ============================================================================

HttpResponse ExecuteHttpRequest(const HttpRequest& req);

bool DownloadUrlToFile(
    const std::string& url,
    const std::string& outFilePath,
    const std::string& caFile,
    std::string& outError,
    int* outStatusCode = nullptr
);

}  // namespace arkdock

#endif  // ARKDOCK_POC2_HTTP_CLIENT_H
