cmake_minimum_required(VERSION 3.16)
project(poc1probe)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

if(DEFINED PACKAGE_FIND_FILE)
    include(${PACKAGE_FIND_FILE})
endif()

# 复用 poc2-hap-resigner 零 JVM 原生签名与包名重写核心库（仅构建静态库，不构建独立 CLI）
set(ARKDOCK_BUILD_CLI OFF CACHE BOOL "Disable standalone CLI inside HarmonyOS NAPI build" FORCE)
get_filename_component(POC2_RESIGNER_DIR "${NATIVERENDER_ROOT_PATH}/../../../../../poc2-hap-resigner" ABSOLUTE)
add_subdirectory("${POC2_RESIGNER_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/poc2_resigner")

include_directories(${NATIVERENDER_ROOT_PATH})

add_library(poc1probe SHARED
    napi_init.cpp
    net_probe.cpp
    hdc_discover.cpp
    hdc_wire.cpp
    hap_resign_napi.cpp
    deveco_autosign_napi.cpp
)
target_compile_options(poc1probe PRIVATE -fno-rtti)
target_link_libraries(poc1probe PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    arkdock_resigner
)
