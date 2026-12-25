cmake_minimum_required(VERSION 3.20)
project(arkdock_core LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(ARKDOCK_BUILD_TESTS "Build ArkDock Core unit tests" ON)
option(ARKDOCK_BUILD_CLI "Build arkdock-core-cli executable" ON)

if(APPLE AND CMAKE_OSX_ARCHITECTURES STREQUAL "x86_64" AND EXISTS "/usr/local/opt/openssl@3")
  list(PREPEND CMAKE_PREFIX_PATH "/usr/local/opt/openssl@3")
elseif(APPLE AND EXISTS "/opt/homebrew/opt/openssl@3")
  list(PREPEND CMAKE_PREFIX_PATH "/opt/homebrew/opt/openssl@3")
elseif(APPLE AND EXISTS "/usr/local/opt/openssl@3")
  list(PREPEND CMAKE_PREFIX_PATH "/usr/local/opt/openssl@3")
endif()

find_package(OpenSSL REQUIRED)
find_package(ZLIB QUIET)
if(ZLIB_FOUND)
  set(ARKDOCK_ZLIB_TARGET ZLIB::ZLIB)
else()
  include(FetchContent)
  set(ZLIB_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
  FetchContent_Declare(
    core_zlib
    URL https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz
    URL_HASH SHA256=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
  )
  FetchContent_MakeAvailable(core_zlib)
  set(ARKDOCK_ZLIB_TARGET zlibstatic)
endif()

add_library(arkdock_core STATIC
  src/vault/account_vault.cpp
  src/vault/registry_store.cpp
  src/sync/sync_crypto.cpp
  src/sync/lan_pair_crypto.cpp
  src/renew/renew_policy.cpp
  src/repo/release_policy.cpp
  src/repo/source_parser.cpp
  src/signer/cred_inspector.cpp
  src/signer/hap_inspector.cpp
  src/signer/hap_rewriter.cpp
  src/hdc/hdc_discover.cpp
)

target_include_directories(arkdock_core
  PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)
if(NOT ZLIB_FOUND)
  target_include_directories(arkdock_core PUBLIC "${core_zlib_SOURCE_DIR}" "${core_zlib_BINARY_DIR}")
endif()

target_link_libraries(arkdock_core
  PUBLIC
    OpenSSL::Crypto
    ${ARKDOCK_ZLIB_TARGET}
)

if(WIN32)
  target_link_libraries(arkdock_core PUBLIC ws2_32 crypt32)
endif()

if(ARKDOCK_BUILD_CLI)
  add_executable(arkdock_core_cli src/cli/main.cpp)
  target_link_libraries(arkdock_core_cli PRIVATE arkdock_core)
endif()

if(ARKDOCK_BUILD_TESTS)
  enable_testing()
  add_executable(arkdock_core_tests tests/core_tests.cpp)
  target_link_libraries(arkdock_core_tests PRIVATE arkdock_core)
  target_compile_definitions(arkdock_core_tests PRIVATE
    ARKDOCK_REPO_ROOT="${CMAKE_CURRENT_SOURCE_DIR}/.."
  )
  add_test(NAME arkdock_core_tests COMMAND arkdock_core_tests)
endif()
