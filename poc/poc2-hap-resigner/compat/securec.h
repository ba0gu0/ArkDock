/**
 * [INPUT]: 依赖标准 C/C++ 头文件 (<cstdarg>, <cstddef>, <cstdio>, <cstring>)
 * [OUTPUT]: 提供 EOK、memcpy_s、memset_s、snprintf_s 与 sprintf_s 四个安全内存/格式化内联函数
 * [POS]: poc/poc2-hap-resigner 上游兼容垫片，使 OpenHarmony hapsigntool_cpp 93 个源文件零改动跨平台交叉编译
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_SECUREC_H
#define ARKDOCK_COMPAT_SECUREC_H

#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifndef EOK
#define EOK 0
#endif

#ifndef EINVAL
#define EINVAL 22
#endif

#ifndef ERANGE
#define ERANGE 34
#endif

#if !defined(__APPLE__) && !defined(_WIN32)
typedef int errno_t;
#endif

#ifndef _MSC_VER
static inline errno_t memcpy_s(void* dest, size_t destMax, const void* src, size_t count) {
    if (count == 0) {
        return EOK;
    }
    if (dest == NULL || src == NULL || destMax < count) {
        if (dest != NULL && destMax > 0) {
            memset(dest, 0, destMax);
        }
        return (dest == NULL || src == NULL) ? EINVAL : ERANGE;
    }
    memcpy(dest, src, count);
    return EOK;
}
#endif

#if !defined(__APPLE__)
static inline errno_t memset_s(void* dest, size_t destMax, int c, size_t count) {
    if (dest == NULL) {
        return EINVAL;
    }
    if (count > destMax) {
        memset(dest, c, destMax);
        return ERANGE;
    }
    if (count > 0) {
        memset(dest, c, count);
    }
    return EOK;
}
#endif

static inline int snprintf_s(char* strDest, size_t destMax, size_t count, const char* format, ...) {
    if (strDest == NULL || format == NULL || destMax == 0) {
        return -1;
    }
    size_t limit = (count + 1 < destMax) ? (count + 1) : destMax;
    va_list args;
    va_start(args, format);
    int written = vsnprintf(strDest, limit, format, args);
    va_end(args);
    if (written < 0) {
        strDest[0] = '\0';
        return -1;
    }
    strDest[limit - 1] = '\0';
    return written;
}

#ifndef _MSC_VER
static inline int sprintf_s(char* strDest, size_t destMax, const char* format, ...) {
    if (strDest == NULL || format == NULL || destMax == 0) {
        return -1;
    }
    va_list args;
    va_start(args, format);
    int written = vsnprintf(strDest, destMax, format, args);
    va_end(args);
    if (written < 0 || (size_t)written >= destMax) {
        strDest[0] = '\0';
        return -1;
    }
    return written;
}
#endif

#ifdef __cplusplus
}
#endif

#endif  // ARKDOCK_COMPAT_SECUREC_H
