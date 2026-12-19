/**
 * [INPUT]: 依赖 loopback_http_server.h、http_client.h、net_platform.h 与标准 C++17 库
 * [OUTPUT]: 实现双栈回环监听 (127.0.0.1 + [::1])、Expect: 100-continue 兼容、TCP 优雅半关闭与 302+HTML 重定向
 * [POS]: poc/poc2-hap-resigner 本地回环 HTTP 服务实现，确保桌面与 HarmonyOS 手机浏览器均能平滑跳转至华为官方登录成功页
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "loopback_http_server.h"
#include "http_client.h"

#include <chrono>
#include <cstdlib>
#include <cstring>
#include <sstream>

namespace arkdock {
namespace {

std::string TrimWs(const std::string& s) {
    size_t b = 0;
    while (b < s.size() && (s[b] == ' ' || s[b] == '\t' || s[b] == '\r' || s[b] == '\n')) ++b;
    size_t e = s.size();
    while (e > b && (s[e - 1] == ' ' || s[e - 1] == '\t' || s[e - 1] == '\r' || s[e - 1] == '\n')) --e;
    return s.substr(b, e - b);
}

std::string EscapeHtmlAttr(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 16);
    for (char c : s) {
        switch (c) {
            case '&': out += "&amp;"; break;
            case '"': out += "&quot;"; break;
            case '<': out += "&lt;"; break;
            case '>': out += "&gt;"; break;
            default: out.push_back(c); break;
        }
    }
    return out;
}

void SendAllRaw(net::SocketHandle fd, const std::string& wire) {
    size_t sent = 0;
    while (sent < wire.size()) {
        int n = net::SocketSend(fd, wire.data() + sent, wire.size() - sent);
        if (n < 0 && net::IsSocketInterrupted(net::LastSocketErrorCode())) continue;
        if (n <= 0) break;
        sent += static_cast<size_t>(n);
    }
}

}  // namespace

bool LoopbackListener::Open(uint16_t requestedPort, uint16_t& outBoundPort, std::string& outError) {
    Close();
    outBoundPort = 0;
    outError.clear();
    net::EnsureSocketsInitialized();

    // 1. 绑定 IPv4 127.0.0.1（必须成功）
    net::ScopedSocket v4(::socket(AF_INET, SOCK_STREAM, 0));
    if (!v4.Valid()) {
        outError = "socket(AF_INET) failed: " + net::SocketErrorText(net::LastSocketErrorCode());
        return false;
    }
    int reuse = 1;
    ::setsockopt(v4.Get(), SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&reuse), sizeof(reuse));

    struct sockaddr_in addr4 {};
    addr4.sin_family = AF_INET;
    addr4.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr4.sin_port = htons(requestedPort);
    if (::bind(v4.Get(), reinterpret_cast<struct sockaddr*>(&addr4), sizeof(addr4)) != 0) {
        outError = "bind(127.0.0.1) failed: " + net::SocketErrorText(net::LastSocketErrorCode());
        return false;
    }

    struct sockaddr_in bound4 {};
    socklen_t boundLen = sizeof(bound4);
    if (::getsockname(v4.Get(), reinterpret_cast<struct sockaddr*>(&bound4), &boundLen) != 0) {
        outError = "getsockname(127.0.0.1) failed: " + net::SocketErrorText(net::LastSocketErrorCode());
        return false;
    }
    uint16_t port = ntohs(bound4.sin_port);
    if (::listen(v4.Get(), 16) != 0) {
        outError = "listen(127.0.0.1) failed: " + net::SocketErrorText(net::LastSocketErrorCode());
        return false;
    }
    v4Sock_ = std::move(v4);
    outBoundPort = port;

    // 2. 尽力同端口绑定 IPv6 [::1]（IPV6_V6ONLY=1），兼容浏览器访问 http://localhost:<port> 时优先尝试 ::1
    net::ScopedSocket v6(::socket(AF_INET6, SOCK_STREAM, 0));
    if (v6.Valid()) {
        int v6Only = 1;
        ::setsockopt(v6.Get(), SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&reuse), sizeof(reuse));
        ::setsockopt(v6.Get(), IPPROTO_IPV6, IPV6_V6ONLY, reinterpret_cast<const char*>(&v6Only), sizeof(v6Only));
        struct sockaddr_in6 addr6 {};
        addr6.sin6_family = AF_INET6;
        addr6.sin6_addr = in6addr_loopback;
        addr6.sin6_port = htons(port);
        if (::bind(v6.Get(), reinterpret_cast<struct sockaddr*>(&addr6), sizeof(addr6)) == 0 &&
            ::listen(v6.Get(), 16) == 0) {
            v6Sock_ = std::move(v6);
        }
    }
    return true;
}

int LoopbackListener::AcceptWithTimeout(int timeoutMs, net::ScopedSocket& outClient, std::string& outError) {
    outClient.Reset();
    bool r4 = false;
    bool r6 = false;
    int pr = net::PollTwoSockets(v4Sock_.Get(), v6Sock_.Get(), POLLIN, timeoutMs, r4, r6);
    if (pr < 0) {
        int errCode = net::LastSocketErrorCode();
        if (net::IsSocketInterrupted(errCode)) return 0;
        outError = "poll() on loopback socket failed: " + net::SocketErrorText(errCode);
        return -1;
    }
    if (pr == 0) return 0;

    if (r4 && v4Sock_.Valid()) {
        net::ScopedSocket c(::accept(v4Sock_.Get(), nullptr, nullptr));
        if (c.Valid()) {
            outClient = std::move(c);
            return 1;
        }
    }
    if (r6 && v6Sock_.Valid()) {
        net::ScopedSocket c(::accept(v6Sock_.Get(), nullptr, nullptr));
        if (c.Valid()) {
            outClient = std::move(c);
            return 1;
        }
    }
    return 0;
}

void LoopbackListener::Close() {
    v4Sock_.Reset();
    v6Sock_.Reset();
}

LoopbackHttpReq ReadLoopbackRequest(net::SocketHandle clientFd) {
    LoopbackHttpReq req;
    net::SetSocketTimeouts(clientFd, 5000);

    std::string raw;
    raw.reserve(4096);
    char buf[4096];
    size_t headerEnd = std::string::npos;

    while (headerEnd == std::string::npos && raw.size() < 65536) {
        int n = net::SocketRecv(clientFd, buf, sizeof(buf));
        if (n < 0 && net::IsSocketInterrupted(net::LastSocketErrorCode())) continue;
        if (n <= 0) break;
        raw.append(buf, static_cast<size_t>(n));
        headerEnd = raw.find("\r\n\r\n");
    }
    if (headerEnd == std::string::npos) return req;

    std::string headBlock = raw.substr(0, headerEnd);
    std::string bodyBuf = raw.substr(headerEnd + 4);

    size_t firstEnd = headBlock.find("\r\n");
    std::string reqLine = (firstEnd == std::string::npos) ? headBlock : headBlock.substr(0, firstEnd);
    size_t sp1 = reqLine.find(' ');
    size_t sp2 = (sp1 == std::string::npos) ? std::string::npos : reqLine.find(' ', sp1 + 1);
    if (sp1 == std::string::npos || sp2 == std::string::npos) return req;

    req.method = reqLine.substr(0, sp1);
    std::string target = reqLine.substr(sp1 + 1, sp2 - sp1 - 1);
    size_t qPos = target.find('?');
    if (qPos == std::string::npos) {
        req.path = target;
    } else {
        req.path = target.substr(0, qPos);
        req.query = target.substr(qPos + 1);
    }

    size_t pos = (firstEnd == std::string::npos) ? headBlock.size() : firstEnd + 2;
    while (pos < headBlock.size()) {
        size_t next = headBlock.find("\r\n", pos);
        std::string line = (next == std::string::npos) ? headBlock.substr(pos) : headBlock.substr(pos, next - pos);
        pos = (next == std::string::npos) ? headBlock.size() : next + 2;
        size_t colon = line.find(':');
        if (colon != std::string::npos) {
            req.headers[ToLowerAscii(TrimWs(line.substr(0, colon)))] = TrimWs(line.substr(colon + 1));
        }
    }

    // 若浏览器在 >1KB POST 表单前发送 Expect: 100-continue，立即放行避免 1 秒等待或超时
    auto expIt = req.headers.find("expect");
    if (expIt != req.headers.end() && ToLowerAscii(expIt->second).find("100-continue") != std::string::npos) {
        SendAllRaw(clientFd, "HTTP/1.1 100 Continue\r\n\r\n");
    }

    size_t contentLength = 0;
    auto clIt = req.headers.find("content-length");
    if (clIt != req.headers.end()) {
        unsigned long long parsed = std::strtoull(clIt->second.c_str(), nullptr, 10);
        if (parsed <= 1024 * 1024) {
            contentLength = static_cast<size_t>(parsed);
        }
    }

    while (bodyBuf.size() < contentLength) {
        int n = net::SocketRecv(clientFd, buf, sizeof(buf));
        if (n < 0 && net::IsSocketInterrupted(net::LastSocketErrorCode())) continue;
        if (n <= 0) break;
        bodyBuf.append(buf, static_cast<size_t>(n));
    }
    if (contentLength > 0 && bodyBuf.size() > contentLength) {
        bodyBuf.resize(contentLength);
    }

    req.body = std::move(bodyBuf);
    req.ok = true;
    return req;
}

void SendLoopbackResponse(
    net::SocketHandle clientFd,
    const std::string& statusLine,
    const std::string& extraHeaders,
    const std::string& body
) {
    std::ostringstream oss;
    oss << "HTTP/1.1 " << statusLine << "\r\n"
        << extraHeaders
        << "Content-Length: " << body.size() << "\r\n"
        << "Connection: close\r\n\r\n"
        << body;
    SendAllRaw(clientFd, oss.str());
    net::GracefulDrainSocket(clientFd, 600);
}

std::string EscapeJsString(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 16);
    for (char c : s) {
        if (c == '\\' || c == '"' || c == '\'') {
            out.push_back('\\');
            out.push_back(c);
        } else if (c == '\r' || c == '\n' || c == '<' || c == '>') {
            continue;
        } else {
            out.push_back(c);
        }
    }
    return out;
}

void SendLoopbackRedirect(net::SocketHandle clientFd, const std::string& location) {
    std::string escapedUrl = EscapeHtmlAttr(location);
    std::string jsUrl = EscapeJsString(location);
    std::ostringstream html;
    html << "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
         << "<meta http-equiv=\"refresh\" content=\"0;url=" << escapedUrl << "\">"
         << "<title>HUAWEI DevEco Studio</title></head>"
         << "<body style=\"font-family:sans-serif;padding:24px;\">"
         << "<p>授权已完成，正在跳转至华为确认页面...</p>"
         << "<p><a href=\"" << escapedUrl << "\">如未自动跳转，请点击此处继续</a></p>"
         << "<script>window.location.replace(\"" << jsUrl << "\");</script>"
         << "</body></html>";

    std::ostringstream extra;
    extra << "Location: " << location << "\r\n"
          << "Content-Type: text/html; charset=utf-8\r\n"
          << "Cache-Control: no-store, no-cache, must-revalidate\r\n"
          << "Pragma: no-cache\r\n";

    SendLoopbackResponse(clientFd, "302 Found", extra.str(), html.str());
}

void DrainFollowUpLoopbackRequests(
    LoopbackListener& listener,
    const std::string& redirectLocation,
    int graceMs
) {
    if (!listener.Valid() || graceMs <= 0) return;
    auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(graceMs);
    for (int handled = 0; handled < 8; ++handled) {
        auto now = std::chrono::steady_clock::now();
        if (now >= deadline) break;
        int remain = static_cast<int>(std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now).count());
        net::ScopedSocket clientFd;
        std::string ignoreErr;
        int rc = listener.AcceptWithTimeout(remain, clientFd, ignoreErr);
        if (rc <= 0 || !clientFd.Valid()) break;

        LoopbackHttpReq req = ReadLoopbackRequest(clientFd.Get());
        if (!req.ok) continue;
        if (req.path == "/favicon.ico") {
            SendLoopbackResponse(clientFd.Get(), "204 No Content", "", "");
        } else {
            SendLoopbackRedirect(clientFd.Get(), redirectLocation);
        }
    }
}

}  // namespace arkdock
