/**
 * [INPUT]: 依赖 compat/win32_compat.cpp 中的 Win32 标准输入等待实现
 * [OUTPUT]: 为 Windows 构建提供上游 password_guard 所需的 struct pollfd、POLLIN 与 poll() 声明
 * [POS]: poc/poc2-hap-resigner Windows 专属轮询垫片，仅在 CMake WIN32 条件下加入 include 路径
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_WIN32_POLL_H
#define ARKDOCK_COMPAT_WIN32_POLL_H

#ifdef _WIN32

#ifndef _WINSOCK2API_
struct pollfd {
    int fd;
    short events;
    short revents;
};
#ifndef POLLIN
#define POLLIN 0x0001
#endif
#endif

#ifdef __cplusplus
extern "C" {
#endif

int poll(struct pollfd* fds, unsigned long nfds, int timeout);

#ifdef __cplusplus
}
#endif

#endif  // _WIN32

#endif  // ARKDOCK_COMPAT_WIN32_POLL_H
