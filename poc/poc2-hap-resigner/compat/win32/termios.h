/**
 * [INPUT]: 依赖 compat/win32_compat.cpp 中的 Win32 Console 模式控制实现
 * [OUTPUT]: 为 Windows 构建提供上游 password_guard 所需的 struct termios、ECHO 掩码与 tcgetattr/tcsetattr 声明
 * [POS]: poc/poc2-hap-resigner Windows 专属终端回显控制垫片，仅在 CMake WIN32 条件下加入 include 路径
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_WIN32_TERMIOS_H
#define ARKDOCK_COMPAT_WIN32_TERMIOS_H

#ifdef _WIN32

typedef unsigned int tcflag_t;

struct termios {
    tcflag_t c_lflag;
};

#ifndef ECHO
#define ECHO 0x0008
#endif
#ifndef ECHOE
#define ECHOE 0x0010
#endif
#ifndef ECHOK
#define ECHOK 0x0020
#endif
#ifndef ECHONL
#define ECHONL 0x0040
#endif
#ifndef TCSANOW
#define TCSANOW 0
#endif

#ifdef __cplusplus
extern "C" {
#endif

int tcgetattr(int fd, struct termios* termios_p);
int tcsetattr(int fd, int optional_actions, const struct termios* termios_p);

#ifdef __cplusplus
}
#endif

#endif  // _WIN32

#endif  // ARKDOCK_COMPAT_WIN32_TERMIOS_H
