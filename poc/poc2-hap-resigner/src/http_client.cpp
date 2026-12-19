/**
 * [INPUT]: 依赖 http_client.h、huawei_ca_bundle.h、net_platform.h、resigner_engine.h、Win32 CryptoAPI/Winsock2 或 POSIX Socket 与 OpenSSL 3.x
 * [OUTPUT]: 实现跨平台 HTTP/1.1 + HTTPS (TLS 1.2/1.3, SNI, 系统根证书 + 华为 CBG 信任锚校验, chunked 解码, 3xx 跳转) 与文件下载
 * [POS]: poc/poc2-hap-resigner 底层传输实现，兼容 macOS / Windows / Linux / HarmonyOS，供 OAuth 与 AGC 客户端复用
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "http_client.h"
#include "huawei_ca_bundle.h"
#include "net_platform.h"
#include "resigner_engine.h"

#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

#ifdef _WIN32
#include <wincrypt.h>
#endif

#include <cctype>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <memory>
#include <sstream>
#include <sys/stat.h>

namespace arkdock {
namespace {

constexpr size_t kMaxHeaderBytes = 64 * 1024;
constexpr size_t kMaxBodyBytes = 64 * 1024 * 1024;

// ============================================================================
// RAII 资源守卫
// ============================================================================

using ScopedFd = net::ScopedSocket;

class ScopedSslCtx {
public:
    explicit ScopedSslCtx(SSL_CTX* ctx = nullptr) : ctx_(ctx) {}
    ~ScopedSslCtx() {
        if (ctx_ != nullptr) SSL_CTX_free(ctx_);
    }
    ScopedSslCtx(const ScopedSslCtx&) = delete;
    ScopedSslCtx& operator=(const ScopedSslCtx&) = delete;
    SSL_CTX* Get() const { return ctx_; }

private:
    SSL_CTX* ctx_ = nullptr;
};

class ScopedSsl {
public:
    explicit ScopedSsl(SSL* ssl = nullptr) : ssl_(ssl) {}
    ~ScopedSsl() {
        if (ssl_ != nullptr) {
            SSL_shutdown(ssl_);
            SSL_free(ssl_);
        }
    }
    ScopedSsl(const ScopedSsl&) = delete;
    ScopedSsl& operator=(const ScopedSsl&) = delete;
    SSL* Get() const { return ssl_; }

private:
    SSL* ssl_ = nullptr;
};

// ============================================================================
// 字符串与 OpenSSL 错误辅助
// ============================================================================

std::string TrimAscii(const std::string& s) {
    size_t b = 0;
    while (b < s.size() && (s[b] == ' ' || s[b] == '\t' || s[b] == '\r' || s[b] == '\n')) ++b;
    size_t e = s.size();
    while (e > b && (s[e - 1] == ' ' || s[e - 1] == '\t' || s[e - 1] == '\r' || s[e - 1] == '\n')) --e;
    return s.substr(b, e - b);
}

std::string LastOpenSslError() {
    unsigned long code = ERR_get_error();
    if (code == 0) return "unknown OpenSSL error";
    char buf[256] = {0};
    ERR_error_string_n(code, buf, sizeof(buf));
    return std::string(buf);
}

bool FileExistsRegular(const std::string& path) {
    struct stat st {};
    return !path.empty() && stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

bool DirExists(const std::string& path) {
    struct stat st {};
    return !path.empty() && stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

bool IsIpLiteral(const std::string& host) {
    struct in_addr v4 {};
    struct in6_addr v6 {};
    return inet_pton(AF_INET, host.c_str(), &v4) == 1 ||
           inet_pton(AF_INET6, host.c_str(), &v6) == 1;
}

bool ConnectTcpWithTimeout(const std::string& host, uint16_t port, int timeoutMs, ScopedFd& outFd, std::string& err) {
    net::EnsureSocketsInitialized();
    struct addrinfo hints {};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    std::string portStr = std::to_string(port);
    struct addrinfo* res = nullptr;
    int gai = ::getaddrinfo(host.c_str(), portStr.c_str(), &hints, &res);
    if (gai != 0 || res == nullptr) {
        err = "DNS resolve failed for " + host + ": " + gai_strerror(gai);
        return false;
    }

    std::string lastErr = "unable to connect";
    for (struct addrinfo* rp = res; rp != nullptr; rp = rp->ai_next) {
        ScopedFd fd(::socket(rp->ai_family, rp->ai_socktype, rp->ai_protocol));
        if (!fd.Valid()) {
            lastErr = "socket() failed: " + net::SocketErrorText(net::LastSocketErrorCode());
            continue;
        }

        net::SetNonBlocking(fd.Get(), true);

        int rc = ::connect(fd.Get(), rp->ai_addr, static_cast<int>(rp->ai_addrlen));
        if (rc != 0) {
            int errCode = net::LastSocketErrorCode();
            if (!net::IsSocketInProgress(errCode)) {
                lastErr = "connect() failed: " + net::SocketErrorText(errCode);
                continue;
            }
            int pr = net::PollSingleSocket(fd.Get(), POLLOUT, timeoutMs);
            if (pr <= 0) {
                lastErr = (pr == 0) ? "TCP connect timeout" : ("poll() failed: " + net::SocketErrorText(net::LastSocketErrorCode()));
                continue;
            }
            int soErr = 0;
            socklen_t soLen = sizeof(soErr);
            if (::getsockopt(fd.Get(), SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&soErr), &soLen) != 0 || soErr != 0) {
                lastErr = "TCP connect error: " + net::SocketErrorText(soErr != 0 ? soErr : net::LastSocketErrorCode());
                continue;
            }
        }

        net::SetNonBlocking(fd.Get(), false);
        outFd = std::move(fd);
        ::freeaddrinfo(res);
        return true;
    }

    ::freeaddrinfo(res);
    err = "connect " + host + ":" + portStr + " failed: " + lastErr;
    return false;
}

bool ConfigureTlsTrustStore(SSL_CTX* ctx, const std::string& caFile, std::string& err) {
    if (!caFile.empty()) {
        if (SSL_CTX_load_verify_locations(ctx, caFile.c_str(), nullptr) != 1) {
            err = "failed to load CA bundle " + caFile + ": " + LastOpenSslError();
            return false;
        }
        return true;
    }

    // 优先使用 OpenSSL 默认信任路径，并补齐 Windows / macOS / Linux / HarmonyOS 系统根证书
    SSL_CTX_set_default_verify_paths(ctx);
#ifdef _WIN32
    HCERTSTORE hStore = CertOpenSystemStoreA(0, "ROOT");
    if (hStore != nullptr) {
        X509_STORE* store = SSL_CTX_get_cert_store(ctx);
        PCCERT_CONTEXT certCtx = nullptr;
        while ((certCtx = CertEnumCertificatesInStore(hStore, certCtx)) != nullptr) {
            const unsigned char* der = certCtx->pbCertEncoded;
            X509* x509 = d2i_X509(nullptr, &der, static_cast<long>(certCtx->cbCertEncoded));
            if (x509 != nullptr) {
                X509_STORE_add_cert(store, x509);
                X509_free(x509);
            }
        }
        CertCloseStore(hStore, 0);
    }
#else
    const char* kKnownCaFiles[] = {
        "/etc/ssl/cert.pem",
        "/etc/ssl/certs/ca-certificates.crt",
        "/etc/pki/tls/certs/ca-bundle.crt",
        "/etc/security/certificates/cacert.pem"
    };
    for (const char* path : kKnownCaFiles) {
        if (FileExistsRegular(path)) {
            SSL_CTX_load_verify_locations(ctx, path, nullptr);
        }
    }
    const char* kKnownCaDirs[] = {
        "/etc/ssl/certs",
        "/system/etc/security/cacerts",
        "/etc/security/certificates"
    };
    for (const char* dir : kKnownCaDirs) {
        if (DirExists(dir)) {
            SSL_CTX_load_verify_locations(ctx, nullptr, dir);
        }
    }
#endif

    // 追加 DevEco Studio 内置的华为 CBG 私有 CA 信任锚（用于校验 grs.dbankcloud.com 等华为私有根签发链）
    // 启用 X509_V_FLAG_PARTIAL_CHAIN 以对齐 Java PKIX 语义：仅信任锚点中精确固定下来的中级 CA，不影响非受信自签拒签。
    X509_STORE* store = SSL_CTX_get_cert_store(ctx);
    if (store != nullptr) {
        BIO* mem = BIO_new_mem_buf(kHuaweiCbgCaBundlePem, -1);
        if (mem != nullptr) {
            while (X509* cert = PEM_read_bio_X509(mem, nullptr, nullptr, nullptr)) {
                X509_STORE_add_cert(store, cert);
                X509_free(cert);
            }
            BIO_free(mem);
            ERR_clear_error();
        }
        X509_STORE_set_flags(store, X509_V_FLAG_PARTIAL_CHAIN);
    }
    return true;
}

class Transport {
public:
    bool Open(const ParsedUrl& u, int connectTimeoutMs, int ioTimeoutMs, const std::string& caFile, std::string& err) {
        if (!ConnectTcpWithTimeout(u.host, u.port, connectTimeoutMs, fd_, err)) {
            return false;
        }
        net::SetSocketTimeouts(fd_.Get(), ioTimeoutMs);

        if (u.scheme == "https") {
            EnsureOpenSslProviders();
            ctx_ = std::make_unique<ScopedSslCtx>(SSL_CTX_new(TLS_client_method()));
            if (ctx_->Get() == nullptr) {
                err = "SSL_CTX_new failed: " + LastOpenSslError();
                return false;
            }
            SSL_CTX_set_min_proto_version(ctx_->Get(), TLS1_2_VERSION);
#ifdef SSL_OP_IGNORE_UNEXPECTED_EOF
            // 兼容部分云网关/OBS 发完响应直接关闭 TCP 而不发送 TLS close_notify 的行为（OpenSSL 3.0 默认报错）
            SSL_CTX_set_options(ctx_->Get(), SSL_OP_IGNORE_UNEXPECTED_EOF);
#endif
            if (!ConfigureTlsTrustStore(ctx_->Get(), caFile, err)) {
                return false;
            }
            SSL_CTX_set_verify(ctx_->Get(), SSL_VERIFY_PEER, nullptr);

            ssl_ = std::make_unique<ScopedSsl>(SSL_new(ctx_->Get()));
            if (ssl_->Get() == nullptr) {
                err = "SSL_new failed: " + LastOpenSslError();
                return false;
            }

            if (!IsIpLiteral(u.host)) {
                SSL_set_tlsext_host_name(ssl_->Get(), u.host.c_str());
            }
            X509_VERIFY_PARAM* param = SSL_get0_param(ssl_->Get());
            if (param != nullptr) {
                X509_VERIFY_PARAM_set_hostflags(param, X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS);
                if (IsIpLiteral(u.host)) {
                    X509_VERIFY_PARAM_set1_ip_asc(param, u.host.c_str());
                } else {
                    X509_VERIFY_PARAM_set1_host(param, u.host.c_str(), u.host.size());
                }
            }

            SSL_set_fd(ssl_->Get(), static_cast<int>(fd_.Get()));
            if (SSL_connect(ssl_->Get()) != 1) {
                long vr = SSL_get_verify_result(ssl_->Get());
                err = "TLS handshake failed with " + u.host + ": " + LastOpenSslError();
                if (vr != X509_V_OK) {
                    err += std::string(" (verify: ") + X509_verify_cert_error_string(vr) + ")";
                }
                return false;
            }
        }
        return true;
    }

    bool WriteAll(const char* data, size_t len, std::string& err) {
        size_t sent = 0;
        while (sent < len) {
            ssize_t n = 0;
            if (ssl_ != nullptr) {
                n = SSL_write(ssl_->Get(), data + sent, static_cast<int>(len - sent));
                if (n <= 0) {
                    err = "SSL_write failed: " + LastOpenSslError();
                    return false;
                }
            } else {
                int n = net::SocketSend(fd_.Get(), data + sent, len - sent);
                if (n < 0 && net::IsSocketInterrupted(net::LastSocketErrorCode())) continue;
                if (n <= 0) {
                    err = "send() failed: " + net::SocketErrorText(net::LastSocketErrorCode());
                    return false;
                }
                sent += static_cast<size_t>(n);
                continue;
            }
            sent += static_cast<size_t>(n);
        }
        return true;
    }

    ssize_t ReadSome(char* buf, size_t maxLen, std::string& err) {
        if (ssl_ != nullptr) {
            int n = SSL_read(ssl_->Get(), buf, static_cast<int>(maxLen));
            if (n > 0) return n;
            int sslErr = SSL_get_error(ssl_->Get(), n);
            if (sslErr == SSL_ERROR_ZERO_RETURN) return 0;
            if (sslErr == SSL_ERROR_SYSCALL && errno == 0) return 0;
            err = "SSL_read failed: " + LastOpenSslError();
            return -1;
        }
        for (;;) {
            int n = net::SocketRecv(fd_.Get(), buf, maxLen);
            if (n < 0 && net::IsSocketInterrupted(net::LastSocketErrorCode())) continue;
            if (n < 0) {
                err = "recv() failed: " + net::SocketErrorText(net::LastSocketErrorCode());
                return -1;
            }
            return static_cast<ssize_t>(n);
        }
    }

private:
    ScopedFd fd_;
    std::unique_ptr<ScopedSslCtx> ctx_;
    std::unique_ptr<ScopedSsl> ssl_;
};

bool DecodeChunkedBody(const std::string& raw, std::string& out, std::string& err) {
    out.clear();
    size_t pos = 0;
    while (pos < raw.size()) {
        size_t lineEnd = raw.find("\r\n", pos);
        if (lineEnd == std::string::npos) {
            err = "truncated chunked size line";
            return false;
        }
        std::string sizeLine = raw.substr(pos, lineEnd - pos);
        size_t semi = sizeLine.find(';');
        if (semi != std::string::npos) {
            sizeLine.resize(semi);
        }
        sizeLine = TrimAscii(sizeLine);
        if (sizeLine.empty()) {
            err = "empty chunk size";
            return false;
        }
        char* endPtr = nullptr;
        unsigned long long chunkLen = std::strtoull(sizeLine.c_str(), &endPtr, 16);
        if (endPtr == sizeLine.c_str() || *endPtr != '\0') {
            err = "invalid chunk hex size: " + sizeLine;
            return false;
        }
        pos = lineEnd + 2;
        if (chunkLen == 0) {
            return true;
        }
        if (pos + chunkLen > raw.size() || out.size() + chunkLen > kMaxBodyBytes) {
            err = "chunked payload out of bounds";
            return false;
        }
        out.append(raw, pos, static_cast<size_t>(chunkLen));
        pos += static_cast<size_t>(chunkLen);
        if (pos + 2 > raw.size() || raw[pos] != '\r' || raw[pos + 1] != '\n') {
            err = "missing CRLF after chunk payload";
            return false;
        }
        pos += 2;
    }
    err = "chunked stream ended before terminal zero chunk";
    return false;
}

std::string ResolveRedirectUrl(const ParsedUrl& current, const std::string& location) {
    if (location.rfind("http://", 0) == 0 || location.rfind("https://", 0) == 0) {
        return location;
    }
    std::string origin = current.scheme + "://" + current.host;
    bool defaultPort = (current.scheme == "https" && current.port == 443) ||
                       (current.scheme == "http" && current.port == 80);
    if (!defaultPort) {
        origin += ":" + std::to_string(current.port);
    }
    if (!location.empty() && location[0] == '/') {
        return origin + location;
    }
    return origin + "/" + location;
}

bool IsSensitiveHeader(const std::string& lowerName) {
    return lowerName == "authorization" ||
           lowerName == "oauth2token" ||
           lowerName == "jwttoken" ||
           lowerName == "uid" ||
           lowerName == "teamid" ||
           lowerName == "cookie";
}

HttpResponse ExecuteSingleRequest(const HttpRequest& req, const ParsedUrl& u) {
    HttpResponse resp;
    Transport tx;
    if (!tx.Open(u, req.connectTimeoutMs, req.ioTimeoutMs, req.caFile, resp.error)) {
        return resp;
    }

    std::ostringstream wire;
    wire << req.method << " " << u.pathWithQuery << " HTTP/1.1\r\n";

    bool hasHost = false;
    bool hasConnection = false;
    bool hasContentLength = false;
    bool hasUserAgent = false;
    bool hasAcceptEncoding = false;
    for (const auto& kv : req.headers) {
        std::string lk = ToLowerAscii(kv.first);
        if (lk == "host") hasHost = true;
        else if (lk == "connection") hasConnection = true;
        else if (lk == "content-length") hasContentLength = true;
        else if (lk == "user-agent") hasUserAgent = true;
        else if (lk == "accept-encoding") hasAcceptEncoding = true;
    }

    if (!hasHost) {
        bool defaultPort = (u.scheme == "https" && u.port == 443) ||
                           (u.scheme == "http" && u.port == 80);
        wire << "Host: " << u.host;
        if (!defaultPort) wire << ":" << u.port;
        wire << "\r\n";
    }
    if (!hasUserAgent) {
        wire << "User-Agent: ArkDock/1.0\r\n";
    }
    if (!hasAcceptEncoding) {
        wire << "Accept-Encoding: identity\r\n";
    }
    for (const auto& kv : req.headers) {
        wire << kv.first << ": " << kv.second << "\r\n";
    }
    if (!hasContentLength && (!req.body.empty() || req.method == "POST" || req.method == "PUT" || req.method == "DELETE")) {
        wire << "Content-Length: " << req.body.size() << "\r\n";
    }
    if (!hasConnection) {
        wire << "Connection: close\r\n";
    }
    wire << "\r\n";

    std::string headerBytes = wire.str();
    if (!tx.WriteAll(headerBytes.data(), headerBytes.size(), resp.error)) {
        return resp;
    }
    if (!req.body.empty() && !tx.WriteAll(req.body.data(), req.body.size(), resp.error)) {
        return resp;
    }

    // 读取响应头
    std::string raw;
    raw.reserve(4096);
    size_t headerEnd = std::string::npos;
    char buf[8192];
    while (headerEnd == std::string::npos) {
        ssize_t n = tx.ReadSome(buf, sizeof(buf), resp.error);
        if (n < 0) return resp;
        if (n == 0) break;
        raw.append(buf, static_cast<size_t>(n));
        headerEnd = raw.find("\r\n\r\n");
        if (headerEnd == std::string::npos && raw.size() > kMaxHeaderBytes) {
            resp.error = "HTTP response header exceeded 64KB limit";
            return resp;
        }
    }
    if (headerEnd == std::string::npos) {
        resp.error = "incomplete HTTP response header";
        return resp;
    }

    // 解析状态行与响应头
    std::string headBlock = raw.substr(0, headerEnd);
    std::string bodyBuf = raw.substr(headerEnd + 4);
    size_t firstLineEnd = headBlock.find("\r\n");
    std::string statusLine = (firstLineEnd == std::string::npos) ? headBlock : headBlock.substr(0, firstLineEnd);

    size_t sp1 = statusLine.find(' ');
    if (sp1 == std::string::npos || statusLine.rfind("HTTP/", 0) != 0) {
        resp.error = "malformed HTTP status line: " + statusLine;
        return resp;
    }
    resp.statusCode = std::atoi(statusLine.c_str() + sp1 + 1);
    if (resp.statusCode <= 0) {
        resp.error = "invalid HTTP status code in: " + statusLine;
        return resp;
    }

    size_t linePos = (firstLineEnd == std::string::npos) ? headBlock.size() : (firstLineEnd + 2);
    while (linePos < headBlock.size()) {
        size_t nextEnd = headBlock.find("\r\n", linePos);
        std::string line = (nextEnd == std::string::npos)
            ? headBlock.substr(linePos)
            : headBlock.substr(linePos, nextEnd - linePos);
        linePos = (nextEnd == std::string::npos) ? headBlock.size() : (nextEnd + 2);
        size_t colon = line.find(':');
        if (colon != std::string::npos) {
            std::string k = ToLowerAscii(TrimAscii(line.substr(0, colon)));
            std::string v = TrimAscii(line.substr(colon + 1));
            resp.headers[k] = v;
        }
    }

    // 读取响应体
    bool isChunked = false;
    auto teIt = resp.headers.find("transfer-encoding");
    if (teIt != resp.headers.end() && ToLowerAscii(teIt->second).find("chunked") != std::string::npos) {
        isChunked = true;
    }

    bool hasCl = false;
    size_t contentLength = 0;
    auto clIt = resp.headers.find("content-length");
    if (!isChunked && clIt != resp.headers.end()) {
        char* endPtr = nullptr;
        unsigned long long parsed = std::strtoull(clIt->second.c_str(), &endPtr, 10);
        if (endPtr != clIt->second.c_str()) {
            if (parsed > kMaxBodyBytes) {
                resp.error = "HTTP Content-Length exceeds 64MB limit";
                return resp;
            }
            hasCl = true;
            contentLength = static_cast<size_t>(parsed);
        }
    }

    if (req.method != "HEAD" && resp.statusCode != 204 && resp.statusCode != 304) {
        while (true) {
            if (hasCl && bodyBuf.size() >= contentLength) {
                bodyBuf.resize(contentLength);
                break;
            }
            if (isChunked) {
                std::string probeOut;
                std::string probeErr;
                if (DecodeChunkedBody(bodyBuf, probeOut, probeErr)) {
                    break;
                }
            }
            ssize_t n = tx.ReadSome(buf, sizeof(buf), resp.error);
            if (n < 0) return resp;
            if (n == 0) break;
            if (bodyBuf.size() + static_cast<size_t>(n) > kMaxBodyBytes) {
                resp.error = "HTTP response body exceeded 64MB limit";
                return resp;
            }
            bodyBuf.append(buf, static_cast<size_t>(n));
        }
    } else {
        bodyBuf.clear();
    }

    if (isChunked) {
        if (!DecodeChunkedBody(bodyBuf, resp.body, resp.error)) {
            return resp;
        }
    } else {
        resp.body = std::move(bodyBuf);
    }

    resp.ok = true;
    return resp;
}

}  // namespace

// ============================================================================
// 公开网络入口：ExecuteHttpRequest / DownloadUrlToFile
// ============================================================================

HttpResponse ExecuteHttpRequest(const HttpRequest& req) {
    HttpRequest currentReq = req;
    int hops = 0;

    while (true) {
        ParsedUrl u = ParseUrl(currentReq.url);
        if (!u.valid) {
            HttpResponse r;
            r.error = u.error;
            return r;
        }

        HttpResponse resp = ExecuteSingleRequest(currentReq, u);
        if (!resp.ok || !currentReq.followRedirects) {
            return resp;
        }

        bool isRedirect = (resp.statusCode == 301 || resp.statusCode == 302 ||
                           resp.statusCode == 303 || resp.statusCode == 307 || resp.statusCode == 308);
        auto locIt = resp.headers.find("location");
        if (!isRedirect || locIt == resp.headers.end() || locIt->second.empty()) {
            return resp;
        }
        if (hops >= currentReq.maxRedirects) {
            resp.ok = false;
            resp.error = "too many HTTP redirects";
            return resp;
        }

        std::string nextUrl = ResolveRedirectUrl(u, locIt->second);
        ParsedUrl nextParsed = ParseUrl(nextUrl);
        if (!nextParsed.valid) {
            resp.ok = false;
            resp.error = "invalid redirect Location: " + nextParsed.error;
            return resp;
        }

        // 跨主机重定向时剥离敏感认证头，防止 Token 泄漏到 OBS/第三方域名
        if (ToLowerAscii(nextParsed.host) != ToLowerAscii(u.host)) {
            std::vector<std::pair<std::string, std::string>> filtered;
            for (const auto& kv : currentReq.headers) {
                if (!IsSensitiveHeader(ToLowerAscii(kv.first))) {
                    filtered.push_back(kv);
                }
            }
            currentReq.headers = std::move(filtered);
        }

        if (resp.statusCode == 303 || ((resp.statusCode == 301 || resp.statusCode == 302) && currentReq.method == "POST")) {
            currentReq.method = "GET";
            currentReq.body.clear();
        }
        currentReq.url = nextUrl;
        ++hops;
    }
}

bool DownloadUrlToFile(
    const std::string& url,
    const std::string& outFilePath,
    const std::string& caFile,
    std::string& outError,
    int* outStatusCode
) {
    outError.clear();
    HttpRequest req;
    req.method = "GET";
    req.url = url;
    req.followRedirects = true;
    req.maxRedirects = 5;
    req.caFile = caFile;
    req.headers.push_back({"User-Agent", "DevEco Studio"});

    HttpResponse resp = ExecuteHttpRequest(req);
    if (outStatusCode != nullptr) {
        *outStatusCode = resp.statusCode;
    }
    if (!resp.ok) {
        outError = resp.error;
        return false;
    }
    if (resp.statusCode != 200) {
        outError = "download failed with HTTP " + std::to_string(resp.statusCode);
        return false;
    }
    if (resp.body.empty()) {
        outError = "downloaded file is empty";
        return false;
    }

    std::error_code ec;
    auto parent = std::filesystem::path(outFilePath).parent_path();
    if (!parent.empty()) {
        std::filesystem::create_directories(parent, ec);
    }

    std::ofstream out(outFilePath, std::ios::binary | std::ios::trunc);
    if (!out.is_open()) {
        outError = "cannot open file for write: " + outFilePath;
        return false;
    }
    out.write(resp.body.data(), static_cast<std::streamsize>(resp.body.size()));
    out.flush();
    if (!out) {
        outError = "failed writing downloaded bytes to: " + outFilePath;
        return false;
    }
    return true;
}

}  // namespace arkdock
