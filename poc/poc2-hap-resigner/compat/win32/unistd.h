/**
 * [INPUT]: 依赖 Windows UCRT <io.h>、<fcntl.h>、<process.h> 与 compat/win32_compat.cpp 实现
 * [OUTPUT]: 为 Windows 构建提供 <unistd.h> 所需的 STDIN_FILENO、_SC_PAGESIZE、sysconf、ftruncate 与 mkstemp 声明
 * [POS]: poc/poc2-hap-resigner Windows 专属 POSIX 头文件垫片，仅在 CMake WIN32 条件下加入 include 路径
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_WIN32_UNISTD_H
#define ARKDOCK_COMPAT_WIN32_UNISTD_H

#ifdef _WIN32

#include <direct.h>
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <stdint.h>
#include <sys/stat.h>

#ifndef STDIN_FILENO
#define STDIN_FILENO 0
#endif
#ifndef STDOUT_FILENO
#define STDOUT_FILENO 1
#endif
#ifndef STDERR_FILENO
#define STDERR_FILENO 2
#endif

#ifndef F_OK
#define F_OK 0
#endif
#ifndef W_OK
#define W_OK 2
#endif
#ifndef R_OK
#define R_OK 4
#endif
#ifndef X_OK
#define X_OK 4
#endif

#ifndef _SC_PAGESIZE
#define _SC_PAGESIZE 30
#endif

#ifdef __cplusplus
extern "C" {
#endif

long sysconf(int name);
int ftruncate(int fd, int64_t length);
int mkstemp(char* tmpl);

#ifdef __cplusplus
}
#endif

#endif  // _WIN32

#endif  // ARKDOCK_COMPAT_WIN32_UNISTD_H
