/**
 * [INPUT]: 依赖标准 C/C++ 头文件 (<stdint.h>, <stdlib.h>, <string.h>, <sys/stat.h>, <filesystem>)
 * [OUTPUT]: 为 Windows (MSVC / MinGW) 提供 __FILE_NAME__、PATH_MAX、MAP_POPULATE、ssize_t、字节序宏与 realpath 声明
 * [POS]: poc/poc2-hap-resigner 顶层 Windows 强制包含垫片 (/FI 或 -include)，刻意不引入 <windows.h> 以避免污染上游与 OpenSSL 宏空间
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_WIN32_COMPAT_H
#define ARKDOCK_COMPAT_WIN32_COMPAT_H

#ifdef _WIN32

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef _CRT_SECURE_NO_WARNINGS
#define _CRT_SECURE_NO_WARNINGS
#endif
#ifndef _CRT_NONSTDC_NO_WARNINGS
#define _CRT_NONSTDC_NO_WARNINGS
#endif

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#ifdef __cplusplus
#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <limits>
#include <vector>
#endif

#ifndef __FILE_NAME__
#define __FILE_NAME__ "hapsigner"
#endif

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

#ifndef MAP_POPULATE
#define MAP_POPULATE 0
#endif

#ifdef _MSC_VER
#include <BaseTsd.h>
typedef SSIZE_T ssize_t;
#define strcasecmp _stricmp
#define strncasecmp _strnicmp
#ifndef S_ISREG
#define S_ISREG(m) (((m) & _S_IFMT) == _S_IFREG)
#endif
#ifndef S_ISDIR
#define S_ISDIR(m) (((m) & _S_IFMT) == _S_IFDIR)
#endif
#define bswap16_compat(x) _byteswap_ushort(x)
#define bswap32_compat(x) _byteswap_ulong(x)
#define bswap64_compat(x) _byteswap_uint64(x)
#else
#define bswap16_compat(x) __builtin_bswap16(x)
#define bswap32_compat(x) __builtin_bswap32(x)
#define bswap64_compat(x) __builtin_bswap64(x)
#endif

// Windows x86/x64/ARM64 均为小端序
#ifndef htobe16
#define htobe16(x) bswap16_compat(x)
#endif
#ifndef htole16
#define htole16(x) (x)
#endif
#ifndef be16toh
#define be16toh(x) bswap16_compat(x)
#endif
#ifndef le16toh
#define le16toh(x) (x)
#endif

#ifndef htobe32
#define htobe32(x) bswap32_compat(x)
#endif
#ifndef htole32
#define htole32(x) (x)
#endif
#ifndef be32toh
#define be32toh(x) bswap32_compat(x)
#endif
#ifndef le32toh
#define le32toh(x) (x)
#endif

#ifndef htobe64
#define htobe64(x) bswap64_compat(x)
#endif
#ifndef htole64
#define htole64(x) (x)
#endif
#ifndef be64toh
#define be64toh(x) bswap64_compat(x)
#endif
#ifndef le64toh
#define le64toh(x) (x)
#endif

#ifdef __cplusplus
extern "C" {
#endif

char* realpath(const char* path, char* resolved_path);

#ifdef __cplusplus
}
#endif

#endif  // _WIN32

#endif  // ARKDOCK_COMPAT_WIN32_COMPAT_H
