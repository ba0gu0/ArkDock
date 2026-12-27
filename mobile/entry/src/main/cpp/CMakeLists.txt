cmake_minimum_required(VERSION 3.20)
project(arkdock_mobile_napi LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(ARKDOCK_CORE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../core")

add_library(arkdock_mobile SHARED
  napi_bridge.cpp
  ${ARKDOCK_CORE_DIR}/src/renew/renew_policy.cpp
  ${ARKDOCK_CORE_DIR}/src/repo/release_policy.cpp
  ${ARKDOCK_CORE_DIR}/src/vault/registry_store.cpp
  ${ARKDOCK_CORE_DIR}/src/signer/hap_inspector.cpp
  ${ARKDOCK_CORE_DIR}/src/signer/hap_rewriter.cpp
  ${ARKDOCK_CORE_DIR}/src/hdc/hdc_discover.cpp
)

target_include_directories(arkdock_mobile PRIVATE
  ${ARKDOCK_CORE_DIR}/include
)

target_link_libraries(arkdock_mobile PUBLIC
  libace_napi.z.so
  libhilog_ndk.z.so
  z
)
