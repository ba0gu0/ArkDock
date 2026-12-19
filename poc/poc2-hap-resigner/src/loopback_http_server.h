/**
 * [INPUT]: 依赖 net_platform.h 与标准 C++17 (<cstdint>, <map>, <string>)
 * [OUTPUT]: 声明跨平台 OAuth 本地双栈回环监听 (127.0.0.1 + [::1])、HTTP 请求读取、优雅半关闭响应与 302+HTML 兜底重定向接口
 * [POS]: poc/poc2-hap-resigner 本地回环 HTTP 服务模块，供 deveco_oauth.cpp 复用并消除移动端浏览器跳转 RST 问题
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC2_LOOPBACK_HTTP_SERVER_H
#define ARKDOCK_POC2_LOOPBACK_HTTP_SERVER_H

#include "net_platform.h"

#include <cstdint>
#include <map>
#include <string>

namespace arkdock {

struct LoopbackHttpReq {
    bool ok = false;
    std::string method;
    std::string path;
    std::string query;
    std::map<std::string, std::string> headers;
    std::string body;
};

class LoopbackListener {
public:
    bool Open(uint16_t requestedPort, uint16_t& outBoundPort, std::string& outError);
    bool Valid() const { return v4Sock_.Valid() || v6Sock_.Valid(); }
    // 返回值: 1=成功 accept 客户端，0=超时无连接，-1=错误
    int AcceptWithTimeout(int timeoutMs, net::ScopedSocket& outClient, std::string& outError);
    void Close();

private:
    net::ScopedSocket v4Sock_;
    net::ScopedSocket v6Sock_;
};

LoopbackHttpReq ReadLoopbackRequest(net::SocketHandle clientFd);

void SendLoopbackResponse(
    net::SocketHandle clientFd,
    const std::string& statusLine,
    const std::string& extraHeaders,
    const std::string& body
);

void SendLoopbackRedirect(net::SocketHandle clientFd, const std::string& location);

// 回调完成后短暂排空浏览器尾随请求（如重试、二次打开或 favicon），全部友好重定向到目标确认页
void DrainFollowUpLoopbackRequests(
    LoopbackListener& listener,
    const std::string& redirectLocation,
    int graceMs
);

}  // namespace arkdock

#endif  // ARKDOCK_POC2_LOOPBACK_HTTP_SERVER_H
