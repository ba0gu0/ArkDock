/**
 * [INPUT]: 依赖 <stddef.h>、<stdint.h> 与 compat/win32_compat.cpp 中的 CreateFileMappingA/MapViewOfFile 实现
 * [OUTPUT]: 为 Windows 构建提供 POSIX <sys/mman.h> 常量 (PROT_*, MAP_*, MAP_FAILED) 与 mmap/munmap 声明
 * [POS]: poc/poc2-hap-resigner Windows 专属内存映射垫片，仅在 CMake WIN32 条件下加入 include 路径
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_WIN32_SYS_MMAN_H
#define ARKDOCK_COMPAT_WIN32_SYS_MMAN_H

#ifdef _WIN32

#include <stddef.h>
#include <stdint.h>

#ifndef PROT_NONE
#define PROT_NONE 0x0
#endif
#ifndef PROT_READ
#define PROT_READ 0x1
#endif
#ifndef PROT_WRITE
#define PROT_WRITE 0x2
#endif
#ifndef PROT_EXEC
#define PROT_EXEC 0x4
#endif

#ifndef MAP_SHARED
#define MAP_SHARED 0x01
#endif
#ifndef MAP_PRIVATE
#define MAP_PRIVATE 0x02
#endif
#ifndef MAP_POPULATE
#define MAP_POPULATE 0x0
#endif
#ifndef MAP_FAILED
#define MAP_FAILED ((void*)-1)
#endif

#ifdef __cplusplus
extern "C" {
#endif

void* mmap(void* addr, size_t length, int prot, int flags, int fd, int64_t offset);
int munmap(void* addr, size_t length);

#ifdef __cplusplus
}
#endif

#endif  // _WIN32

#endif  // ARKDOCK_COMPAT_WIN32_SYS_MMAN_H
