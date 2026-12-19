/**
 * [INPUT]: 依赖 macOS <sys/param.h> / <sys/mount.h>、Windows win32_compat.cpp 或 Linux/OHOS 原生 <sys/statfs.h>
 * [OUTPUT]: 为 macOS 与 Windows 宿主机提供 <sys/statfs.h> 结构体与 statfs() 声明，保持上游 hapsigntool_cpp 跨平台编译
 * [POS]: poc/poc2-hap-resigner 上游兼容垫片，在 OHOS/Linux 上透传系统原生头文件
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_SYS_STATFS_H
#define ARKDOCK_COMPAT_SYS_STATFS_H

#ifdef __APPLE__
#include <sys/mount.h>
#include <sys/param.h>
#elif defined(_WIN32)
#include <stdint.h>
struct statfs {
    uint64_t f_bsize;
    uint64_t f_blocks;
    uint64_t f_bfree;
    uint64_t f_bavail;
};
#ifdef __cplusplus
extern "C" {
#endif
int statfs(const char* path, struct statfs* buf);
#ifdef __cplusplus
}
#endif
#else
#include_next <sys/statfs.h>
#endif

#endif  // ARKDOCK_COMPAT_SYS_STATFS_H
