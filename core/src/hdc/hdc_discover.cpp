#include "arkdock/hdc_discover.hpp"

#include <chrono>
#include "../../../poc/poc2-hap-resigner/src/net_platform.h"
#include <vector>

namespace arkdock {
namespace {

constexpr const char* kHdcMagic = "OHOS HDC";

using net::SocketHandle;
using net::kInvalidSocket;
#ifdef _WIN32
using PollEntry = WSAPOLLFD;
#else
using PollEntry = pollfd;
#endif

int waitSockets(PollEntry* entries, size_t count, int timeoutMs) {
#ifdef _WIN32
  return WSAPoll(entries, static_cast<ULONG>(count), timeoutMs);
#else
  return ::poll(entries, count, timeoutMs);
#endif
}

bool socketReady(SocketHandle fd) {
  int error = 0;
  socklen_t length = sizeof(error);
  auto value = reinterpret_cast<char*>(&error);
  return ::getsockopt(fd, SOL_SOCKET, SO_ERROR, value, &length) == 0 && error == 0;
}

SocketHandle createNonBlockingSocket() {
  net::EnsureSocketsInitialized();
  auto fd = ::socket(AF_INET, SOCK_STREAM, 0);
  if (fd == kInvalidSocket) return fd;
  if (net::SetNonBlocking(fd, true)) return fd;
  net::CloseSocket(fd);
  return kInvalidSocket;
}

bool checkHdcBannerOnConnectedFd(SocketHandle fd, int readTimeoutMs, std::string& outBanner) {
  PollEntry pfd{};
  pfd.fd = fd;
  pfd.events = POLLIN;
  if (waitSockets(&pfd, 1, readTimeoutMs) <= 0) return false;
  if ((pfd.revents & (POLLIN | POLLHUP)) == 0) return false;

  char buf[128]{};
  auto n = ::recv(fd, buf, sizeof(buf) - 1, 0);
  if (n <= 0) return false;
  outBanner.assign(buf, static_cast<size_t>(n));
  return outBanner.find(kHdcMagic) != std::string::npos;
}

} // namespace

HdcProbeResult HdcDiscover::probeSinglePort(const std::string& host,
                                            uint16_t port,
                                            int timeoutMs) {
  HdcProbeResult res;
  res.host = host;
  res.port = port;
  auto t0 = std::chrono::steady_clock::now();

  auto fd = createNonBlockingSocket();
  if (fd == kInvalidSocket) {
    res.error = "创建 socket 失败";
    return res;
  }

  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_port = htons(port);
  if (::inet_pton(AF_INET, host.c_str(), &addr.sin_addr) != 1) {
    net::CloseSocket(fd);
    res.error = "无效 IPv4 地址";
    return res;
  }

  int rc = ::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
  if (rc < 0 && !net::IsSocketInProgress(net::LastSocketErrorCode())) {
    net::CloseSocket(fd);
    res.error = "连接被拒绝";
    return res;
  }

  if (rc < 0) {
    PollEntry pfd{};
    pfd.fd = fd;
    pfd.events = POLLOUT;
    int pr = waitSockets(&pfd, 1, timeoutMs);
    if (pr <= 0) {
      net::CloseSocket(fd);
      res.error = "连接超时";
      return res;
    }
    if (!socketReady(fd)) {
      net::CloseSocket(fd);
      res.error = "端口未监听";
      return res;
    }
  }

  std::string banner;
  if (checkHdcBannerOnConnectedFd(fd, timeoutMs, banner)) {
    res.found = true;
    res.banner = banner;
  } else {
    res.error = "端口在线但非 OHOS HDC 握手帧";
  }

  net::CloseSocket(fd);
  res.elapsedMs = static_cast<int>(
      std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::steady_clock::now() - t0)
          .count());
  return res;
}

HdcProbeResult HdcDiscover::scanLoopbackRange(uint16_t startPort,
                                              uint16_t endPort,
                                              int batchSize,
                                              int connectTimeoutMs) {
  HdcProbeResult res;
  res.host = "127.0.0.1";
  if (endPort < startPort || batchSize <= 0) {
    res.error = "无效端口范围";
    return res;
  }

  auto t0 = std::chrono::steady_clock::now();
  uint32_t cur = startPort;
  while (cur <= endPort) {
    std::vector<PollEntry> pfds;
    std::vector<uint16_t> ports;
    pfds.reserve(static_cast<size_t>(batchSize));
    ports.reserve(static_cast<size_t>(batchSize));

    for (int i = 0; i < batchSize && cur <= endPort; ++i, ++cur) {
      auto fd = createNonBlockingSocket();
      if (fd == kInvalidSocket) continue;
      sockaddr_in addr{};
      addr.sin_family = AF_INET;
      addr.sin_port = htons(static_cast<uint16_t>(cur));
      addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

      int rc = ::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
      if (rc == 0 || net::IsSocketInProgress(net::LastSocketErrorCode())) {
        PollEntry pfd{};
        pfd.fd = fd;
        pfd.events = POLLOUT;
        pfds.push_back(pfd);
        ports.push_back(static_cast<uint16_t>(cur));
      } else {
        net::CloseSocket(fd);
      }
    }

    if (!pfds.empty()) {
      size_t remaining = pfds.size();
      auto batchDeadline = std::chrono::steady_clock::now() +
                           std::chrono::milliseconds(connectTimeoutMs);
      while (remaining > 0 && !res.found) {
        auto now = std::chrono::steady_clock::now();
        int waitMs = static_cast<int>(
            std::chrono::duration_cast<std::chrono::milliseconds>(batchDeadline - now)
                .count());
        if (waitMs <= 0) break;

        int ready = waitSockets(pfds.data(), pfds.size(), waitMs);
        if (ready <= 0) break;

        for (size_t i = 0; i < pfds.size(); ++i) {
          if (pfds[i].fd == kInvalidSocket || pfds[i].revents == 0) continue;
          auto fd = pfds[i].fd;
          short rev = pfds[i].revents;
          pfds[i].fd = kInvalidSocket;
          --remaining;

          if (rev & (POLLOUT | POLLIN)) {
            if (socketReady(fd)) {
              std::string banner;
              if (checkHdcBannerOnConnectedFd(fd, 80, banner)) {
                res.found = true;
                res.port = ports[i];
                res.banner = banner;
                net::CloseSocket(fd);
                break;
              }
            }
          }
          net::CloseSocket(fd);
        }
      }
      for (const auto& pfd : pfds) {
        if (pfd.fd != kInvalidSocket) net::CloseSocket(pfd.fd);
      }
      if (res.found) break;
    }
  }

  res.elapsedMs = static_cast<int>(
      std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::steady_clock::now() - t0)
          .count());
  if (!res.found) {
    res.error = "指定范围内未发现 OHOS HDC 无线调试端口";
  }
  return res;
}

} // namespace arkdock
