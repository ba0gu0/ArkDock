/**
 * [INPUT]: 依赖标准 C++ 头文件 (<algorithm>, <cstdint>, <filesystem>, <limits>, <vector>)
 * [OUTPUT]: 为 Linux libstdc++ 环境补齐上游 hapsigntool_cpp 隐式依赖的标准头文件
 * [POS]: poc/poc2-hap-resigner Linux 兼容垫片，通过 CMake Linux 条件 -include 注入 hapsigner_core
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#pragma once

// The upstream signer relies on transitive includes provided by libc++.
#ifdef __cplusplus
#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <limits>
#include <vector>
#endif
