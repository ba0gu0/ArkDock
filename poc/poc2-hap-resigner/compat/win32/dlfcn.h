/**
 * [INPUT]: 依赖 compat/win32_compat.cpp 中的 LoadLibraryA/GetProcAddress/FreeLibrary 实现
 * [OUTPUT]: 为 Windows 构建提供 POSIX <dlfcn.h> 常量与 dlopen/dlsym/dlclose/dlerror 声明
 * [POS]: poc/poc2-hap-resigner Windows 专属动态库加载垫片，仅在 CMake WIN32 条件下加入 include 路径
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_WIN32_DLFCN_H
#define ARKDOCK_COMPAT_WIN32_DLFCN_H

#ifdef _WIN32

#ifndef RTLD_LAZY
#define RTLD_LAZY 0x0001
#endif
#ifndef RTLD_NOW
#define RTLD_NOW 0x0002
#endif
#ifndef RTLD_LOCAL
#define RTLD_LOCAL 0x0000
#endif
#ifndef RTLD_GLOBAL
#define RTLD_GLOBAL 0x0100
#endif

#ifdef __cplusplus
extern "C" {
#endif

void* dlopen(const char* filename, int flags);
void* dlsym(void* handle, const char* symbol);
int dlclose(void* handle);
char* dlerror(void);

#ifdef __cplusplus
}
#endif

#endif  // _WIN32

#endif  // ARKDOCK_COMPAT_WIN32_DLFCN_H
