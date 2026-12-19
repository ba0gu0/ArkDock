/**
 * [INPUT]: 依赖 Win32 API (<windows.h>, <bcrypt.h>)、UCRT (<io.h>, <fcntl.h>) 与 compat/win32/*.h 声明
 * [OUTPUT]: 实现 Windows 平台上的 mmap/munmap、sysconf(_SC_PAGESIZE)、ftruncate、realpath、statfs、mkstemp、dlopen 族与终端 poll/termios
 * [POS]: poc/poc2-hap-resigner Windows 原生兼容实现单元，仅在 WIN32 下编入 hapsigner_core，隔离 <windows.h> 避免宏污染
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifdef _WIN32

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif

#include <windows.h>
#include <bcrypt.h>

#include <atomic>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <io.h>
#include <string>
#include <sys/stat.h>

#include "sys/statfs.h"
#include "win32/dlfcn.h"
#include "win32/poll.h"
#include "win32/sys/mman.h"
#include "win32/termios.h"
#include "win32/unistd.h"

namespace {

thread_local std::string g_dlLastError;
thread_local bool g_dlHasError = false;

void SetDlErrorFromWin32(const char* action) {
    DWORD code = GetLastError();
    char buf[128] = {0};
    std::snprintf(buf, sizeof(buf), "%s failed (win32 error %lu)", action, static_cast<unsigned long>(code));
    g_dlLastError = buf;
    g_dlHasError = true;
}

std::string ResolveExistingDirectoryForStatfs(const char* path) {
    if (path == nullptr || path[0] == '\0') {
        return ".";
    }
    DWORD attrs = GetFileAttributesA(path);
    if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
        return std::string(path);
    }
    std::string candidate(path);
    while (!candidate.empty() && (candidate.back() == '\\' || candidate.back() == '/')) {
        if (candidate.size() <= 3 && candidate.size() >= 2 && candidate[1] == ':') {
            break;
        }
        candidate.pop_back();
    }
    size_t slash = candidate.find_last_of("\\/");
    if (slash == std::string::npos) {
        return ".";
    }
    if (slash == 2 && candidate[1] == ':') {
        return candidate.substr(0, 3);
    }
    return candidate.substr(0, slash);
}

}  // namespace

extern "C" {

char* realpath(const char* path, char* resolved_path) {
    if (path == nullptr || path[0] == '\0') {
        errno = EINVAL;
        return nullptr;
    }
    if (GetFileAttributesA(path) == INVALID_FILE_ATTRIBUTES) {
        errno = ENOENT;
        return nullptr;
    }
    char* target = resolved_path;
    bool allocated = false;
    if (target == nullptr) {
        target = static_cast<char*>(std::malloc(PATH_MAX));
        if (target == nullptr) {
            errno = ENOMEM;
            return nullptr;
        }
        allocated = true;
    }
    if (_fullpath(target, path, PATH_MAX) == nullptr) {
        if (allocated) {
            std::free(target);
        }
        errno = ENOENT;
        return nullptr;
    }
    return target;
}

int statfs(const char* path, struct statfs* buf) {
    if (buf == nullptr) {
        errno = EINVAL;
        return -1;
    }
    std::string dir = ResolveExistingDirectoryForStatfs(path);
    ULARGE_INTEGER freeAvail {};
    ULARGE_INTEGER totalBytes {};
    ULARGE_INTEGER totalFree {};
    if (!GetDiskFreeSpaceExA(dir.c_str(), &freeAvail, &totalBytes, &totalFree)) {
        errno = ENOENT;
        return -1;
    }
    constexpr uint64_t kBlockSize = 4096;
    buf->f_bsize = kBlockSize;
    buf->f_blocks = totalBytes.QuadPart / kBlockSize;
    buf->f_bfree = totalFree.QuadPart / kBlockSize;
    buf->f_bavail = freeAvail.QuadPart / kBlockSize;
    return 0;
}

long sysconf(int name) {
    if (name == _SC_PAGESIZE) {
        // MapViewOfFile 要求偏移按分配粒度 (通常 64KB) 对齐，而非 4KB 页大小
        SYSTEM_INFO si {};
        GetSystemInfo(&si);
        return static_cast<long>(si.dwAllocationGranularity > 0 ? si.dwAllocationGranularity : 65536);
    }
    errno = EINVAL;
    return -1;
}

int ftruncate(int fd, int64_t length) {
    if (fd < 0 || length < 0) {
        errno = EINVAL;
        return -1;
    }
    errno_t rc = _chsize_s(fd, length);
    if (rc != 0) {
        errno = rc;
        return -1;
    }
    return 0;
}

int mkstemp(char* tmpl) {
    if (tmpl == nullptr) {
        errno = EINVAL;
        return -1;
    }
    size_t len = std::strlen(tmpl);
    if (len < 6 || std::memcmp(tmpl + len - 6, "XXXXXX", 6) != 0) {
        errno = EINVAL;
        return -1;
    }
    static constexpr char kAlphabet[] = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
    static std::atomic<uint64_t> s_counter {0};

    for (int attempt = 0; attempt < 128; ++attempt) {
        unsigned char rnd[6] = {0};
        if (BCryptGenRandom(nullptr, rnd, sizeof(rnd), BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) {
            uint64_t seed = GetTickCount64() ^ (static_cast<uint64_t>(GetCurrentProcessId()) << 16)
                ^ (++s_counter * 0x9E3779B97F4A7C15ULL);
            for (int i = 0; i < 6; ++i) {
                rnd[i] = static_cast<unsigned char>((seed >> (i * 8)) & 0xFF);
            }
        }
        for (int i = 0; i < 6; ++i) {
            tmpl[len - 6 + i] = kAlphabet[rnd[i] % (sizeof(kAlphabet) - 1)];
        }
        int fd = _open(tmpl, _O_RDWR | _O_CREAT | _O_EXCL | _O_BINARY, _S_IREAD | _S_IWRITE);
        if (fd >= 0) {
            return fd;
        }
        if (errno != EEXIST) {
            return -1;
        }
    }
    errno = EEXIST;
    return -1;
}

void* mmap(void* /*addr*/, size_t length, int prot, int flags, int fd, int64_t offset) {
    if (length == 0 || fd < 0 || offset < 0) {
        errno = EINVAL;
        return MAP_FAILED;
    }
    intptr_t osf = _get_osfhandle(fd);
    if (osf == -1) {
        errno = EBADF;
        return MAP_FAILED;
    }
    HANDLE hFile = reinterpret_cast<HANDLE>(osf);
    const bool writable = (prot & PROT_WRITE) != 0;
    const bool isPrivate = (flags & MAP_PRIVATE) != 0;
    DWORD flProtect = PAGE_READONLY;
    DWORD dwAccess = FILE_MAP_READ;
    if (writable) {
        flProtect = isPrivate ? PAGE_WRITECOPY : PAGE_READWRITE;
        dwAccess = isPrivate ? FILE_MAP_COPY : (FILE_MAP_READ | FILE_MAP_WRITE);
    }
    HANDLE hMap = CreateFileMappingA(hFile, nullptr, flProtect, 0, 0, nullptr);
    if (hMap == nullptr) {
        errno = EIO;
        return MAP_FAILED;
    }
    uint64_t uoff = static_cast<uint64_t>(offset);
    DWORD offHigh = static_cast<DWORD>(uoff >> 32);
    DWORD offLow = static_cast<DWORD>(uoff & 0xFFFFFFFFULL);
    void* view = MapViewOfFile(hMap, dwAccess, offHigh, offLow, length);
    CloseHandle(hMap);
    if (view == nullptr) {
        errno = EIO;
        return MAP_FAILED;
    }
    return view;
}

int munmap(void* addr, size_t /*length*/) {
    if (addr == nullptr || addr == MAP_FAILED) {
        errno = EINVAL;
        return -1;
    }
    if (!UnmapViewOfFile(addr)) {
        errno = EINVAL;
        return -1;
    }
    return 0;
}

void* dlopen(const char* filename, int /*flags*/) {
    g_dlHasError = false;
    if (filename == nullptr) {
        return reinterpret_cast<void*>(GetModuleHandleA(nullptr));
    }
    HMODULE mod = LoadLibraryA(filename);
    if (mod == nullptr) {
        SetDlErrorFromWin32("LoadLibraryA");
        return nullptr;
    }
    return reinterpret_cast<void*>(mod);
}

void* dlsym(void* handle, const char* symbol) {
    g_dlHasError = false;
    if (handle == nullptr || symbol == nullptr) {
        g_dlLastError = "invalid handle or symbol";
        g_dlHasError = true;
        return nullptr;
    }
    FARPROC proc = GetProcAddress(reinterpret_cast<HMODULE>(handle), symbol);
    if (proc == nullptr) {
        SetDlErrorFromWin32("GetProcAddress");
        return nullptr;
    }
    return reinterpret_cast<void*>(proc);
}

int dlclose(void* handle) {
    g_dlHasError = false;
    if (handle == nullptr) {
        g_dlLastError = "null handle";
        g_dlHasError = true;
        return -1;
    }
    if (!FreeLibrary(reinterpret_cast<HMODULE>(handle))) {
        SetDlErrorFromWin32("FreeLibrary");
        return -1;
    }
    return 0;
}

char* dlerror(void) {
    if (!g_dlHasError) {
        return nullptr;
    }
    g_dlHasError = false;
    return g_dlLastError.data();
}

int tcgetattr(int fd, struct termios* termios_p) {
    if (fd != STDIN_FILENO || termios_p == nullptr) {
        errno = EINVAL;
        return -1;
    }
    HANDLE hIn = GetStdHandle(STD_INPUT_HANDLE);
    DWORD mode = 0;
    if (hIn == INVALID_HANDLE_VALUE || !GetConsoleMode(hIn, &mode)) {
        errno = ENOTTY;
        return -1;
    }
    termios_p->c_lflag = (mode & ENABLE_ECHO_INPUT) ? ECHO : 0;
    return 0;
}

int tcsetattr(int fd, int /*optional_actions*/, const struct termios* termios_p) {
    if (fd != STDIN_FILENO || termios_p == nullptr) {
        errno = EINVAL;
        return -1;
    }
    HANDLE hIn = GetStdHandle(STD_INPUT_HANDLE);
    DWORD mode = 0;
    if (hIn == INVALID_HANDLE_VALUE || !GetConsoleMode(hIn, &mode)) {
        errno = ENOTTY;
        return -1;
    }
    if ((termios_p->c_lflag & ECHO) != 0) {
        mode |= ENABLE_ECHO_INPUT;
    } else {
        mode &= ~static_cast<DWORD>(ENABLE_ECHO_INPUT);
    }
    if (!SetConsoleMode(hIn, mode)) {
        errno = EINVAL;
        return -1;
    }
    return 0;
}

int poll(struct pollfd* fds, unsigned long nfds, int timeout) {
    if (fds == nullptr || nfds == 0) {
        return 0;
    }
    fds[0].revents = 0;
    HANDLE hIn = GetStdHandle(STD_INPUT_HANDLE);
    if (hIn == INVALID_HANDLE_VALUE || hIn == nullptr) {
        return -1;
    }
    DWORD waitMs = (timeout < 0) ? INFINITE : static_cast<DWORD>(timeout);
    DWORD rc = WaitForSingleObject(hIn, waitMs);
    if (rc == WAIT_OBJECT_0) {
        fds[0].revents = POLLIN;
        return 1;
    }
    if (rc == WAIT_TIMEOUT) {
        return 0;
    }
    return -1;
}

}  // extern "C"

#endif  // _WIN32
