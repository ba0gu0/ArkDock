/**
 * [INPUT]: 依赖 macOS <libkern/OSByteOrder.h>
 * [OUTPUT]: 为 macOS 宿主机编译提供 Linux 字节序转换宏 (be16toh/be32toh/be64toh 等) 与 MAP_POPULATE 兼容定义
 * [POS]: poc/poc2-hap-resigner 上游兼容垫片，通过 CMake APPLE 条件 -include 注入 hapsigner_core，零改动上游源码
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_COMPAT_DARWIN_COMPAT_H
#define ARKDOCK_COMPAT_DARWIN_COMPAT_H

#ifdef __APPLE__
#include <libkern/OSByteOrder.h>
#ifdef __cplusplus
#include <cstdint>
#include <vector>
#endif

#ifndef MAP_POPULATE
#define MAP_POPULATE 0
#endif

#ifndef htobe16
#define htobe16(x) OSSwapHostToBigInt16(x)
#endif
#ifndef htole16
#define htole16(x) OSSwapHostToLittleInt16(x)
#endif
#ifndef be16toh
#define be16toh(x) OSSwapBigToHostInt16(x)
#endif
#ifndef le16toh
#define le16toh(x) OSSwapLittleToHostInt16(x)
#endif

#ifndef htobe32
#define htobe32(x) OSSwapHostToBigInt32(x)
#endif
#ifndef htole32
#define htole32(x) OSSwapHostToLittleInt32(x)
#endif
#ifndef be32toh
#define be32toh(x) OSSwapBigToHostInt32(x)
#endif
#ifndef le32toh
#define le32toh(x) OSSwapLittleToHostInt32(x)
#endif

#ifndef htobe64
#define htobe64(x) OSSwapHostToBigInt64(x)
#endif
#ifndef htole64
#define htole64(x) OSSwapHostToLittleInt64(x)
#endif
#ifndef be64toh
#define be64toh(x) OSSwapBigToHostInt64(x)
#endif
#ifndef le64toh
#define le64toh(x) OSSwapLittleToHostInt64(x)
#endif

#endif  // __APPLE__

#endif  // ARKDOCK_COMPAT_DARWIN_COMPAT_H
