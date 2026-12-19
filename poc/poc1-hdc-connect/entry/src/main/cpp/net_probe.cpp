/**
 * [INPUT]: 依赖 net_probe.h、wire_codec.h、libace_napi.z.so、libhilog_ndk.z.so 与 POSIX ifaddrs/socket/poll
 * [OUTPUT]: 实现非阻塞网卡枚举 (ListInterfaces) 与工作线程异步 TCP 端口探测 (ProbeTcpAsync)
 * [POS]: poc/poc1-hdc-connect Native 层 T1.1 基础连通性探针，确保零 UI 主线程阻塞
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "net_probe.h"
#include "wire_codec.h"
#include "hilog/log.h"

#include <arpa/inet.h>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <poll.h>
#include <sstream>
#include <string>
#include <sys/socket.h>
#include <unistd.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD001
#define LOG_TAG "ArkDockPoC1"

namespace arkdock {
namespace {

std::string ToHex(const unsigned char* data, size_t len) {
    static const char kHex[] = "0123456789abcdef";
    std::string out;
    out.reserve(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out.push_back(kHex[(data[i] >> 4) & 0x0f]);
        out.push_back(kHex[data[i] & 0x0f]);
    }
    return out;
}

std::string ToPrintableAscii(const unsigned char* data, size_t len) {
    std::string out;
    out.reserve(len);
    for (size_t i = 0; i < len; ++i) {
        unsigned char c = data[i];
        out.push_back((c >= 0x20 && c <= 0x7e) ? static_cast<char>(c) : '.');
    }
    return out;
}

struct ProbeWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string host = "127.0.0.1";
    int32_t port = 0;
    int32_t timeoutMs = 2000;
    int32_t peekMs = 150;
    std::string resultJson;
};

void ExecuteProbeTcp(napi_env /*env*/, void* data) {
    auto* job = static_cast<ProbeWorkData*>(data);
    auto startTs = std::chrono::steady_clock::now();

    bool connected = false;
    int lastErr = 0;
    std::string errMsg;
    unsigned char recvBuf[128] = {0};
    ssize_t recvLen = 0;
    int recvErr = 0;

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        lastErr = errno;
        errMsg = std::strerror(lastErr);
    } else {
        int flags = fcntl(fd, F_GETFL, 0);
        if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

        struct sockaddr_in addr {};
        addr.sin_family = AF_INET;
        addr.sin_port = htons(static_cast<uint16_t>(job->port));
        if (inet_pton(AF_INET, job->host.c_str(), &addr.sin_addr) != 1) {
            lastErr = EINVAL;
            errMsg = "invalid IPv4 address";
        } else {
            int rc = connect(fd, reinterpret_cast<struct sockaddr*>(&addr), sizeof(addr));
            if (rc == 0) {
                connected = true;
            } else if (errno == EINPROGRESS) {
                struct pollfd pfd { fd, POLLOUT, 0 };
                int prc = poll(&pfd, 1, job->timeoutMs);
                if (prc > 0) {
                    int soErr = 0;
                    socklen_t soLen = sizeof(soErr);
                    if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0) {
                        connected = true;
                    } else {
                        lastErr = soErr != 0 ? soErr : errno;
                        errMsg = std::strerror(lastErr);
                    }
                } else if (prc == 0) {
                    lastErr = ETIMEDOUT;
                    errMsg = "connect timed out";
                } else {
                    lastErr = errno;
                    errMsg = std::strerror(lastErr);
                }
            } else {
                lastErr = errno;
                errMsg = std::strerror(lastErr);
            }
        }

        if (connected && job->peekMs > 0) {
            struct pollfd rpfd { fd, POLLIN, 0 };
            int rprc = poll(&rpfd, 1, job->peekMs);
            if (rprc > 0 && (rpfd.revents & POLLIN)) {
                ssize_t n = recv(fd, recvBuf, sizeof(recvBuf), 0);
                if (n > 0) recvLen = n;
                else if (n < 0) recvErr = errno;
            }
        }
        close(fd);
    }

    auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - startTs).count();

    std::string recvHex = recvLen > 0 ? ToHex(recvBuf, static_cast<size_t>(recvLen)) : "";
    std::string recvAscii = recvLen > 0 ? ToPrintableAscii(recvBuf, static_cast<size_t>(recvLen)) : "";
    bool hasOhosHdcMagic = recvAscii.find("OHOS HDC") != std::string::npos;

    std::ostringstream oss;
    oss << "{\"host\":\"" << EscapeJson(job->host) << "\""
        << ",\"port\":" << job->port
        << ",\"connected\":" << (connected ? "true" : "false")
        << ",\"connectMs\":" << elapsedMs
        << ",\"errno\":" << lastErr
        << ",\"error\":\"" << EscapeJson(errMsg) << "\""
        << ",\"recvBytes\":" << recvLen
        << ",\"recvErr\":" << recvErr
        << ",\"recvHex\":\"" << recvHex << "\""
        << ",\"recvAscii\":\"" << EscapeJson(recvAscii) << "\""
        << ",\"hasOhosHdcMagic\":" << (hasOhosHdcMagic ? "true" : "false")
        << "}";

    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "probeTcpAsync: %{public}s", job->resultJson.c_str());
}

void CompleteProbeTcp(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<ProbeWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

}  // namespace

napi_value ListInterfaces(napi_env env, napi_callback_info /*info*/) {
    struct ifaddrs* ifaddr = nullptr;
    if (getifaddrs(&ifaddr) == -1) {
        int err = errno;
        std::ostringstream oss;
        oss << "{\"ok\":false,\"errno\":" << err
            << ",\"error\":\"" << EscapeJson(std::strerror(err))
            << "\",\"interfaces\":[]}";
        std::string res = oss.str();
        OH_LOG_ERROR(LOG_APP, "listInterfaces failed: %{public}s", res.c_str());
        return CreateNapiString(env, res);
    }

    std::ostringstream oss;
    oss << "{\"ok\":true,\"interfaces\":[";
    bool first = true;
    for (struct ifaddrs* ifa = ifaddr; ifa != nullptr; ifa = ifa->ifa_next) {
        if (ifa->ifa_addr == nullptr || ifa->ifa_addr->sa_family != AF_INET) continue;
        char ipBuf[INET_ADDRSTRLEN] = {0};
        auto* sin = reinterpret_cast<struct sockaddr_in*>(ifa->ifa_addr);
        if (inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf)) == nullptr) continue;

        if (!first) oss << ",";
        first = false;
        oss << "{\"name\":\"" << EscapeJson(ifa->ifa_name ? ifa->ifa_name : "") << "\""
            << ",\"ip\":\"" << ipBuf << "\""
            << ",\"up\":" << ((ifa->ifa_flags & IFF_UP) ? "true" : "false")
            << ",\"running\":" << ((ifa->ifa_flags & IFF_RUNNING) ? "true" : "false")
            << ",\"loopback\":" << ((ifa->ifa_flags & IFF_LOOPBACK) ? "true" : "false")
            << "}";
    }
    oss << "]}";
    freeifaddrs(ifaddr);

    std::string res = oss.str();
    OH_LOG_INFO(LOG_APP, "listInterfaces: %{public}s", res.c_str());
    return CreateNapiString(env, res);
}

napi_value ProbeTcpAsync(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new ProbeWorkData();
    if (argc >= 1) job->host = GetNapiString(env, args[0]);
    if (argc >= 2) napi_get_value_int32(env, args[1], &job->port);
    if (argc >= 3) {
        napi_get_value_int32(env, args[2], &job->timeoutMs);
        if (job->timeoutMs <= 0 || job->timeoutMs > 15000) job->timeoutMs = 2000;
    }
    if (argc >= 4) {
        napi_get_value_int32(env, args[3], &job->peekMs);
        if (job->peekMs < 0 || job->peekMs > 3000) job->peekMs = 150;
    }

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "ProbeTcpAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteProbeTcp, CompleteProbeTcp, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

}  // namespace arkdock
