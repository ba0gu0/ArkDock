/**
 * [INPUT]: 依赖 Win32 Winsock2 (<winsock2.h>/<ws2tcpip.h>) 或 POSIX (<sys/socket.h>/<netdb.h>/<poll.h>/<unistd.h>)
 * [OUTPUT]: 提供跨平台 Socket RAII (ScopedSocket)、Winsock 初始化、非阻塞切换、超时设置与错误描述内联原语
 * [POS]: poc/poc2-hap-resigner 跨平台网络基础层，消除 macOS / Windows / Linux / HarmonyOS 间的 Socket 差异
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC2_NET_PLATFORM_H
#define ARKDOCK_POC2_NET_PLATFORM_H

#include <cerrno>
#include <cstring>
#include <mutex>
#include <string>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <unistd.h>
#endif

namespace arkdock {
namespace net {

#ifdef _WIN32
using SocketHandle = SOCKET;
constexpr SocketHandle kInvalidSocket = INVALID_SOCKET;
#else
using SocketHandle = int;
constexpr SocketHandle kInvalidSocket = -1;
#endif

inline void EnsureSocketsInitialized() {
#ifdef _WIN32
    static std::once_flag s_wsaOnce;
    std::call_once(s_wsaOnce, []() {
        WSADATA wsa {};
        WSAStartup(MAKEWORD(2, 2), &wsa);
    });
#endif
}

inline void CloseSocket(SocketHandle fd) {
    if (fd == kInvalidSocket) return;
#ifdef _WIN32
    ::closesocket(fd);
#else
    ::close(fd);
#endif
}

inline int LastSocketErrorCode() {
#ifdef _WIN32
    return WSAGetLastError();
#else
    return errno;
#endif
}

inline bool IsSocketInProgress(int errCode) {
#ifdef _WIN32
    return errCode == WSAEWOULDBLOCK || errCode == WSAEINPROGRESS;
#else
    return errCode == EINPROGRESS || errCode == EWOULDBLOCK;
#endif
}

inline bool IsSocketInterrupted(int errCode) {
#ifdef _WIN32
    return errCode == WSAEINTR;
#else
    return errCode == EINTR;
#endif
}

inline std::string SocketErrorText(int errCode) {
#ifdef _WIN32
    return "WSA error " + std::to_string(errCode);
#else
    return std::string(std::strerror(errCode));
#endif
}

inline bool SetNonBlocking(SocketHandle fd, bool nonBlocking) {
#ifdef _WIN32
    u_long mode = nonBlocking ? 1UL : 0UL;
    return ::ioctlsocket(fd, FIONBIO, &mode) == 0;
#else
    int flags = ::fcntl(fd, F_GETFL, 0);
    if (flags < 0) return false;
    int next = nonBlocking ? (flags | O_NONBLOCK) : (flags & ~O_NONBLOCK);
    return ::fcntl(fd, F_SETFL, next) == 0;
#endif
}

inline bool SetSocketTimeouts(SocketHandle fd, int timeoutMs) {
#ifdef _WIN32
    DWORD tv = static_cast<DWORD>(timeoutMs > 0 ? timeoutMs : 1);
    bool r1 = (::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&tv), sizeof(tv)) == 0);
    bool r2 = (::setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&tv), sizeof(tv)) == 0);
    return r1 && r2;
#else
    struct timeval tv {};
    tv.tv_sec = timeoutMs / 1000;
    tv.tv_usec = (timeoutMs % 1000) * 1000;
    bool r1 = (::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv)) == 0);
    bool r2 = (::setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv)) == 0);
    return r1 && r2;
#endif
}

inline int PollSingleSocket(SocketHandle fd, short events, int timeoutMs) {
#ifdef _WIN32
    WSAPOLLFD pfd {};
    pfd.fd = fd;
    pfd.events = events;
    return ::WSAPoll(&pfd, 1, timeoutMs);
#else
    struct pollfd pfd {};
    pfd.fd = fd;
    pfd.events = events;
    return ::poll(&pfd, 1, timeoutMs);
#endif
}

inline int SocketSend(SocketHandle fd, const char* data, size_t len) {
#ifdef _WIN32
    return ::send(fd, data, static_cast<int>(len), 0);
#else
    return static_cast<int>(::send(fd, data, len, 0));
#endif
}

inline int SocketRecv(SocketHandle fd, char* buf, size_t len) {
#ifdef _WIN32
    return ::recv(fd, buf, static_cast<int>(len), 0);
#else
    return static_cast<int>(::recv(fd, buf, len, 0));
#endif
}

inline void ShutdownSocketWrite(SocketHandle fd) {
    if (fd == kInvalidSocket) return;
#ifdef _WIN32
    ::shutdown(fd, SD_SEND);
#else
    ::shutdown(fd, SHUT_WR);
#endif
}

// 优雅半关闭并等待对端读完响应后返回 FIN，避免 Linux/HarmonyOS 回环立即 close() 触发 TCP RST 丢弃 302 响应
inline void GracefulDrainSocket(SocketHandle fd, int maxWaitMs = 600) {
    if (fd == kInvalidSocket) return;
    ShutdownSocketWrite(fd);
    char trash[512];
    int remaining = maxWaitMs > 0 ? maxWaitMs : 100;
    while (remaining > 0) {
        int slice = remaining < 100 ? remaining : 100;
        int pr = PollSingleSocket(fd, POLLIN, slice);
        if (pr < 0) {
            if (IsSocketInterrupted(LastSocketErrorCode())) continue;
            break;
        }
        if (pr == 0) {
            remaining -= slice;
            continue;
        }
        int n = SocketRecv(fd, trash, sizeof(trash));
        if (n <= 0) {
            break;
        }
        remaining -= 10;
    }
}

inline int PollTwoSockets(SocketHandle fd1, SocketHandle fd2, short events, int timeoutMs, bool& outReady1, bool& outReady2) {
    outReady1 = false;
    outReady2 = false;
#ifdef _WIN32
    WSAPOLLFD pfds[2] {};
    ULONG cnt = 0;
    if (fd1 != kInvalidSocket) { pfds[cnt].fd = fd1; pfds[cnt].events = events; ++cnt; }
    if (fd2 != kInvalidSocket) { pfds[cnt].fd = fd2; pfds[cnt].events = events; ++cnt; }
    if (cnt == 0) return -1;
    int rc = ::WSAPoll(pfds, cnt, timeoutMs);
    if (rc > 0) {
        ULONG idx = 0;
        if (fd1 != kInvalidSocket) { outReady1 = (pfds[idx++].revents & (events | POLLERR | POLLHUP)) != 0; }
        if (fd2 != kInvalidSocket) { outReady2 = (pfds[idx++].revents & (events | POLLERR | POLLHUP)) != 0; }
    }
    return rc;
#else
    struct pollfd pfds[2] {};
    nfds_t cnt = 0;
    if (fd1 != kInvalidSocket) { pfds[cnt].fd = fd1; pfds[cnt].events = events; ++cnt; }
    if (fd2 != kInvalidSocket) { pfds[cnt].fd = fd2; pfds[cnt].events = events; ++cnt; }
    if (cnt == 0) return -1;
    int rc = ::poll(pfds, cnt, timeoutMs);
    if (rc > 0) {
        nfds_t idx = 0;
        if (fd1 != kInvalidSocket) { outReady1 = (pfds[idx++].revents & (events | POLLERR | POLLHUP)) != 0; }
        if (fd2 != kInvalidSocket) { outReady2 = (pfds[idx++].revents & (events | POLLERR | POLLHUP)) != 0; }
    }
    return rc;
#endif
}

class ScopedSocket {
public:
    explicit ScopedSocket(SocketHandle fd = kInvalidSocket) : fd_(fd) {}
    ~ScopedSocket() { Reset(); }
    ScopedSocket(const ScopedSocket&) = delete;
    ScopedSocket& operator=(const ScopedSocket&) = delete;
    ScopedSocket(ScopedSocket&& o) noexcept : fd_(o.fd_) { o.fd_ = kInvalidSocket; }
    ScopedSocket& operator=(ScopedSocket&& o) noexcept {
        if (this != &o) {
            Reset();
            fd_ = o.fd_;
            o.fd_ = kInvalidSocket;
        }
        return *this;
    }

    SocketHandle Get() const { return fd_; }
    bool Valid() const { return fd_ != kInvalidSocket; }
    SocketHandle Release() {
        SocketHandle tmp = fd_;
        fd_ = kInvalidSocket;
        return tmp;
    }
    void Reset(SocketHandle newFd = kInvalidSocket) {
        if (fd_ != kInvalidSocket) {
            CloseSocket(fd_);
        }
        fd_ = newFd;
    }

private:
    SocketHandle fd_ = kInvalidSocket;
};

}  // namespace net
}  // namespace arkdock

#endif  // ARKDOCK_POC2_NET_PLATFORM_H
