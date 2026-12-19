/**
 * [INPUT]: 依赖 hdc_discover.h、wire_codec.h、libace_napi.z.so、libhilog_ndk.z.so 与 POSIX socket/poll/ifaddrs
 * [OUTPUT]: 实现 UDP 8710 探测与 127.0.0.1 非阻塞扫口 + OHOS HDC 静默指纹识别 (DiscoverHdcLoopbackAsync)
 * [POS]: poc/poc1-hdc-connect Native 端口发现引擎，在 Wi-Fi/热点/纯 5G 全场景免手输锁定本机 hdcd 5 位端口
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "hdc_discover.h"
#include "wire_codec.h"
#include "hilog/log.h"

#include <algorithm>
#include <arpa/inet.h>
#include <cerrno>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <fstream>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <poll.h>
#include <sstream>
#include <string>
#include <sys/socket.h>
#include <unistd.h>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD001
#define LOG_TAG "ArkDockPoC1"

namespace arkdock {
namespace {

constexpr uint16_t kHdcUdpDiscoverPort = 8710;
constexpr const char* kHdcHandshakeMagic = "OHOS HDC";

std::vector<std::string> CollectUpNonLoopbackIps() {
    std::vector<std::string> ips;
    struct ifaddrs* ifaddr = nullptr;
    if (getifaddrs(&ifaddr) != 0) return ips;
    for (struct ifaddrs* ifa = ifaddr; ifa != nullptr; ifa = ifa->ifa_next) {
        if (ifa->ifa_addr == nullptr || ifa->ifa_addr->sa_family != AF_INET) continue;
        if ((ifa->ifa_flags & IFF_UP) == 0 || (ifa->ifa_flags & IFF_LOOPBACK) != 0) continue;
        char ipBuf[INET_ADDRSTRLEN] = {0};
        auto* sin = reinterpret_cast<struct sockaddr_in*>(ifa->ifa_addr);
        if (inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf)) != nullptr) {
            ips.emplace_back(ipBuf);
        }
    }
    freeifaddrs(ifaddr);
    return ips;
}

// ============================================================================
// 探测方式 1: UDP 8710 探测（兼容保留广播应答的 OpenHarmony 设备）
// ============================================================================

struct UdpDiscoverWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    int32_t timeoutMs = 1200;
    std::string resultJson;
};

int ParseHdcUdpReplyPort(const std::string& reply) {
    const std::string prefix = std::string(kHdcHandshakeMagic) + "-";
    size_t pos = reply.find(prefix);
    if (pos == std::string::npos) return 0;
    int port = std::atoi(reply.c_str() + pos + prefix.size());
    return (port > 0 && port <= 65535) ? port : 0;
}

void ExecuteDiscoverHdcUdp(napi_env /*env*/, void* data) {
    auto* job = static_cast<UdpDiscoverWorkData*>(data);
    auto startTs = std::chrono::steady_clock::now();

    std::vector<std::string> bindCandidates;
    bindCandidates.emplace_back("127.0.0.2");
    for (const std::string& ip : CollectUpNonLoopbackIps()) {
        bindCandidates.push_back(ip);
    }

    bool found = false;
    int discoveredPort = 0;
    std::string matchedBindIp;
    std::string rawReply;
    std::ostringstream attemptsOss;
    attemptsOss << "[";
    bool firstAttempt = true;

    const int perTryTimeout = std::max(250, job->timeoutMs / std::max<int>(1, static_cast<int>(bindCandidates.size())));

    for (const std::string& bindIp : bindCandidates) {
        if (!firstAttempt) attemptsOss << ",";
        firstAttempt = false;

        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) {
            attemptsOss << "{\"bindIp\":\"" << EscapeJson(bindIp) << "\",\"step\":\"socket\",\"errno\":" << errno << "}";
            continue;
        }
        int opt = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));
#ifdef SO_REUSEPORT
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &opt, sizeof(opt));
#endif
        int flags = fcntl(fd, F_GETFL, 0);
        if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

        struct sockaddr_in localAddr {};
        localAddr.sin_family = AF_INET;
        localAddr.sin_port = htons(kHdcUdpDiscoverPort);
        inet_pton(AF_INET, bindIp.c_str(), &localAddr.sin_addr);

        if (bind(fd, reinterpret_cast<struct sockaddr*>(&localAddr), sizeof(localAddr)) != 0) {
            int err = errno;
            attemptsOss << "{\"bindIp\":\"" << EscapeJson(bindIp) << "\",\"step\":\"bind\",\"errno\":" << err
                        << ",\"error\":\"" << EscapeJson(std::strerror(err)) << "\"}";
            close(fd);
            continue;
        }

        struct sockaddr_in dstAddr {};
        dstAddr.sin_family = AF_INET;
        dstAddr.sin_port = htons(kHdcUdpDiscoverPort);
        inet_pton(AF_INET, "127.0.0.1", &dstAddr.sin_addr);

        if (sendto(fd, kHdcHandshakeMagic, std::strlen(kHdcHandshakeMagic), 0,
                   reinterpret_cast<struct sockaddr*>(&dstAddr), sizeof(dstAddr)) < 0) {
            int err = errno;
            attemptsOss << "{\"bindIp\":\"" << EscapeJson(bindIp) << "\",\"step\":\"sendto\",\"errno\":" << err << "}";
            close(fd);
            continue;
        }

        struct pollfd pfd { fd, POLLIN, 0 };
        if (poll(&pfd, 1, perTryTimeout) > 0 && (pfd.revents & POLLIN)) {
            char buf[256] = {0};
            struct sockaddr_in fromAddr {};
            socklen_t fromLen = sizeof(fromAddr);
            ssize_t n = recvfrom(fd, buf, sizeof(buf) - 1, 0, reinterpret_cast<struct sockaddr*>(&fromAddr), &fromLen);
            if (n > 0) {
                std::string reply(buf, static_cast<size_t>(n));
                int parsedPort = ParseHdcUdpReplyPort(reply);
                attemptsOss << "{\"bindIp\":\"" << EscapeJson(bindIp) << "\",\"step\":\"recv\",\"raw\":\""
                            << EscapeJson(reply) << "\",\"port\":" << parsedPort << "}";
                if (parsedPort > 0) {
                    found = true;
                    discoveredPort = parsedPort;
                    matchedBindIp = bindIp;
                    rawReply = reply;
                    close(fd);
                    break;
                }
            }
        } else {
            attemptsOss << "{\"bindIp\":\"" << EscapeJson(bindIp) << "\",\"step\":\"timeout\"}";
        }
        close(fd);
    }
    attemptsOss << "]";

    auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - startTs).count();

    std::ostringstream oss;
    oss << "{\"ok\":" << (found ? "true" : "false")
        << ",\"port\":" << discoveredPort
        << ",\"bindIp\":\"" << EscapeJson(matchedBindIp) << "\""
        << ",\"raw\":\"" << EscapeJson(rawReply) << "\""
        << ",\"elapsedMs\":" << elapsedMs
        << ",\"attempts\":" << attemptsOss.str()
        << "}";

    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "discoverHdcUdpAsync: %{public}s", job->resultJson.c_str());
}

void CompleteDiscoverHdcUdp(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<UdpDiscoverWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

// ============================================================================
// 探测方式 2: 127.0.0.1 非阻塞并发扫口 + 无副作用 AUTH_NONE "OHOS HDC" 指纹核验
// ============================================================================

struct LoopbackDiscoverWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    int32_t hintPort = 0;
    std::string resultJson;
};

bool FingerprintHdcPort(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return false;
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    struct sockaddr_in addr {};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    int rc = connect(fd, reinterpret_cast<struct sockaddr*>(&addr), sizeof(addr));
    if (rc != 0) {
        if (errno != EINPROGRESS) {
            close(fd);
            return false;
        }
        struct pollfd pfd { fd, POLLOUT, 0 };
        if (poll(&pfd, 1, 150) <= 0) {
            close(fd);
            return false;
        }
        int soErr = 0;
        socklen_t soLen = sizeof(soErr);
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) != 0 || soErr != 0) {
            close(fd);
            return false;
        }
    }

    // 仅发送 AUTH_NONE 协商帧，不发送公钥，不触发任何系统授权弹窗
    std::vector<uint8_t> hs;
    WriteStringField(hs, 1, kHdcHandshakeMagic);
    WriteUIntField(hs, 3, 100001);
    WriteStringField(hs, 4, "127.0.0.1:" + std::to_string(port));
    WriteStringField(hs, 5, "authtype        1               1");
    WriteStringField(hs, 6, "Ver: 3.2.0f");

    std::vector<uint8_t> protect;
    WriteUIntField(protect, 2, 1);     // CMD_KERNEL_HANDSHAKE
    WriteUIntField(protect, 4, 0x09);  // vCode

    uint8_t head[11] = { 'H', 'W', 0, 0, 0x01, 0, 0, 0, 0, 0, 0 };
    uint16_t hsNet = htons(static_cast<uint16_t>(protect.size()));
    uint32_t dsNet = htonl(static_cast<uint32_t>(hs.size()));
    std::memcpy(head + 5, &hsNet, 2);
    std::memcpy(head + 7, &dsNet, 4);

    std::vector<uint8_t> frame;
    frame.reserve(11 + protect.size() + hs.size());
    frame.insert(frame.end(), head, head + 11);
    frame.insert(frame.end(), protect.begin(), protect.end());
    frame.insert(frame.end(), hs.begin(), hs.end());

    if (send(fd, frame.data(), frame.size(), MSG_NOSIGNAL) != static_cast<ssize_t>(frame.size())) {
        close(fd);
        return false;
    }

    struct pollfd rpfd { fd, POLLIN, 0 };
    bool matched = false;
    if (poll(&rpfd, 1, 250) > 0 && (rpfd.revents & POLLIN)) {
        uint8_t resp[256] = {0};
        ssize_t n = recv(fd, resp, sizeof(resp), 0);
        if (n >= 16 && resp[0] == 'H' && resp[1] == 'W') {
            std::string body(reinterpret_cast<const char*>(resp), static_cast<size_t>(n));
            matched = body.find(kHdcHandshakeMagic) != std::string::npos;
        }
    }
    close(fd);
    return matched;
}

bool TryReadProcNetTcpListenPorts(std::vector<uint16_t>& outPorts, int& outErrno) {
    outErrno = 0;
    std::ifstream ifs("/proc/net/tcp");
    if (!ifs.is_open()) {
        outErrno = errno;
        return false;
    }
    std::string line;
    std::getline(ifs, line);
    while (std::getline(ifs, line)) {
        std::istringstream iss(line);
        std::string idx, localAddr, remAddr, state;
        if (!(iss >> idx >> localAddr >> remAddr >> state) || state != "0A") continue;
        size_t colon = localAddr.find(':');
        if (colon == std::string::npos) continue;
        std::string ipHex = localAddr.substr(0, colon);
        if (ipHex != "00000000" && ipHex != "0100007F") continue;
        unsigned long portVal = std::strtoul(localAddr.substr(colon + 1).c_str(), nullptr, 16);
        if (portVal >= 1024 && portVal <= 65535) {
            outPorts.push_back(static_cast<uint16_t>(portVal));
        }
    }
    return true;
}

void ScanLoopbackRange(uint16_t startPort, uint16_t endPort, std::vector<uint16_t>& openPorts, int& scannedCount) {
    constexpr size_t kBatchSize = 64;
    struct Slot { int fd; uint16_t port; };
    std::vector<Slot> active;
    active.reserve(kBatchSize);

    uint32_t cur = startPort;
    while (cur <= endPort || !active.empty()) {
        while (cur <= endPort && active.size() < kBatchSize) {
            uint16_t port = static_cast<uint16_t>(cur++);
            int fd = socket(AF_INET, SOCK_STREAM, 0);
            if (fd < 0) break;
            int flags = fcntl(fd, F_GETFL, 0);
            if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

            struct sockaddr_in addr {};
            addr.sin_family = AF_INET;
            addr.sin_port = htons(port);
            addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

            int rc = connect(fd, reinterpret_cast<struct sockaddr*>(&addr), sizeof(addr));
            ++scannedCount;
            if (rc == 0) {
                openPorts.push_back(port);
                close(fd);
            } else if (errno == EINPROGRESS) {
                active.push_back({ fd, port });
            } else {
                close(fd);
            }
        }
        if (active.empty()) break;

        std::vector<struct pollfd> pfds(active.size());
        for (size_t i = 0; i < active.size(); ++i) {
            pfds[i] = { active[i].fd, POLLOUT, 0 };
        }
        int prc = poll(pfds.data(), static_cast<nfds_t>(pfds.size()), 15);
        std::vector<Slot> nextActive;
        nextActive.reserve(kBatchSize);
        for (size_t i = 0; i < active.size(); ++i) {
            if (prc <= 0) {
                close(active[i].fd);
                continue;
            }
            if (pfds[i].revents != 0) {
                int soErr = 0;
                socklen_t soLen = sizeof(soErr);
                if ((pfds[i].revents & (POLLERR | POLLHUP)) == 0 &&
                    getsockopt(active[i].fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0) {
                    openPorts.push_back(active[i].port);
                }
                close(active[i].fd);
            } else {
                nextActive.push_back(active[i]);
            }
        }
        active.swap(nextActive);
    }
}

void ExecuteDiscoverHdcLoopback(napi_env /*env*/, void* data) {
    auto* job = static_cast<LoopbackDiscoverWorkData*>(data);
    auto startTs = std::chrono::steady_clock::now();

    uint16_t foundPort = 0;
    std::string source = "none";
    bool procReadable = false;
    int procErrno = 0;
    int scannedCount = 0;
    std::vector<uint16_t> openPorts;

    if (job->hintPort > 0 && job->hintPort <= 65535) {
        uint16_t hp = static_cast<uint16_t>(job->hintPort);
        if (FingerprintHdcPort(hp)) {
            foundPort = hp;
            source = "hint_port";
            openPorts.push_back(hp);
        }
    }

    if (foundPort == 0) {
        std::vector<uint16_t> procPorts;
        procReadable = TryReadProcNetTcpListenPorts(procPorts, procErrno);
        if (procReadable) {
            openPorts = procPorts;
            for (uint16_t p : procPorts) {
                if (FingerprintHdcPort(p)) {
                    foundPort = p;
                    source = "proc_net_tcp";
                    break;
                }
            }
        }
    }

    if (foundPort == 0) {
        ScanLoopbackRange(32768, 65535, openPorts, scannedCount);
        for (uint16_t p : openPorts) {
            if (FingerprintHdcPort(p)) {
                foundPort = p;
                source = "loopback_scan_32768_65535";
                break;
            }
        }
    }
    if (foundPort == 0) {
        size_t prevCount = openPorts.size();
        ScanLoopbackRange(30000, 32767, openPorts, scannedCount);
        for (size_t i = prevCount; i < openPorts.size(); ++i) {
            if (FingerprintHdcPort(openPorts[i])) {
                foundPort = openPorts[i];
                source = "loopback_scan_30000_32767";
                break;
            }
        }
    }

    auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - startTs).count();

    std::ostringstream oss;
    oss << "{\"ok\":" << (foundPort > 0 ? "true" : "false")
        << ",\"port\":" << foundPort
        << ",\"source\":\"" << source << "\""
        << ",\"procNetTcpReadable\":" << (procReadable ? "true" : "false")
        << ",\"procErrno\":" << procErrno
        << ",\"scannedCount\":" << scannedCount
        << ",\"elapsedMs\":" << elapsedMs
        << ",\"openPorts\":[";
    for (size_t i = 0; i < openPorts.size(); ++i) {
        if (i > 0) oss << ",";
        oss << openPorts[i];
    }
    oss << "]}";

    job->resultJson = oss.str();
    OH_LOG_INFO(LOG_APP, "discoverHdcLoopbackAsync: %{public}s", job->resultJson.c_str());
}

void CompleteDiscoverHdcLoopback(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<LoopbackDiscoverWorkData*>(data);
    napi_resolve_deferred(env, job->deferred, CreateNapiString(env, job->resultJson));
    napi_delete_async_work(env, job->work);
    delete job;
}

}  // namespace

napi_value DiscoverHdcUdpAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new UdpDiscoverWorkData();
    if (argc >= 1) {
        napi_get_value_int32(env, args[0], &job->timeoutMs);
        if (job->timeoutMs <= 0 || job->timeoutMs > 10000) job->timeoutMs = 1200;
    }

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "DiscoverHdcUdpAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteDiscoverHdcUdp, CompleteDiscoverHdcUdp, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value DiscoverHdcLoopbackAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new LoopbackDiscoverWorkData();
    if (argc >= 1) {
        napi_get_value_int32(env, args[0], &job->hintPort);
    }

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value workName = nullptr;
    napi_create_string_utf8(env, "DiscoverHdcLoopbackAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteDiscoverHdcLoopback, CompleteDiscoverHdcLoopback, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

}  // namespace arkdock
