# [INPUT]: 依赖 OHOS NDK (ohos.toolchain.cmake)、third_party/{developtools_hapsigner,cjson,zlib-1.3.1,prebuilt/ohos-arm64/openssl}
# [OUTPUT]: 构建零修改上游源码的静态库 libhapsigner_core.a 与 arm64-v8a 可执行程序 arkdock-hapsigner
# [POS]: poc/poc2-hap-resigner 顶层 CMake 构建工程，缺失的 cJSON/zlib/hapsigner 依赖由 FetchContent 自动拉取
# [PROTOCOL]: Update this header on change, then check GEMINI.md

cmake_minimum_required(VERSION 3.16)
project(arkdock_poc2_resigner LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

include(FetchContent)

get_filename_component(ARKDOCK_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
set(THIRD_PARTY_DIR "${ARKDOCK_ROOT}/third_party")
if(NOT MSVC)
  add_compile_options(
    "-ffile-prefix-map=${ARKDOCK_ROOT}=."
    "-ffile-prefix-map=${CMAKE_BINARY_DIR}=."
  )
endif()

# ============================================================================
# 1. 自动解析依赖（优先复用 third_party/，缺失时由 FetchContent 自动拉取）
# ============================================================================

if(EXISTS "${THIRD_PARTY_DIR}/developtools_hapsigner/hapsigntool_cpp")
  set(HAPSIGNER_CPP_DIR "${THIRD_PARTY_DIR}/developtools_hapsigner/hapsigntool_cpp")
else()
  FetchContent_Declare(
    developtools_hapsigner
    URL https://github.com/openharmony/developtools_hapsigner/archive/24ef0c843d94f68d16975cac42e377f31def48c6.tar.gz
  )
  FetchContent_MakeAvailable(developtools_hapsigner)
  set(HAPSIGNER_CPP_DIR "${developtools_hapsigner_SOURCE_DIR}/hapsigntool_cpp")
endif()

if(EXISTS "${THIRD_PARTY_DIR}/cjson/cJSON.c")
  set(CJSON_DIR "${THIRD_PARTY_DIR}/cjson")
else()
  FetchContent_Declare(
    cjson_dep
    URL https://github.com/DaveGamble/cJSON/archive/refs/tags/v1.7.18.tar.gz
    URL_HASH SHA256=3aa806844a03442c00769b83e99970be70fbef03735ff898f4811dd03b9f5ee5
  )
  FetchContent_MakeAvailable(cjson_dep)
  set(CJSON_DIR "${cjson_dep_SOURCE_DIR}")
endif()

if(EXISTS "${THIRD_PARTY_DIR}/zlib-1.3.1/contrib/minizip/unzip.c")
  set(ZLIB_SRC_DIR "${THIRD_PARTY_DIR}/zlib-1.3.1")
else()
  set(ZLIB_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
  FetchContent_Declare(
    zlib_dep
    URL https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz
    URL_HASH SHA256=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
  )
  FetchContent_MakeAvailable(zlib_dep)
  set(ZLIB_SRC_DIR "${zlib_dep_SOURCE_DIR}")
endif()

option(ARKDOCK_STATIC_OPENSSL "Prefer static OpenSSL libraries on desktop platforms" OFF)

# OpenSSL 路径解析：OHOS 用预编译静态库，macOS 优先 Homebrew，Windows/Linux 自动查找系统或 OPENSSL_ROOT_DIR
set(ARKDOCK_USE_FIND_OPENSSL OFF)
if(DEFINED ARKDOCK_OPENSSL_DIR AND NOT "${ARKDOCK_OPENSSL_DIR}" STREQUAL "")
  if(NOT EXISTS "${ARKDOCK_OPENSSL_DIR}/include/openssl/evp.h")
    message(FATAL_ERROR "未找到 OpenSSL 头文件: ${ARKDOCK_OPENSSL_DIR}")
  endif()
elseif(OHOS)
  set(ARKDOCK_OPENSSL_DIR "${THIRD_PARTY_DIR}/prebuilt/ohos-arm64/openssl")
  if(NOT EXISTS "${ARKDOCK_OPENSSL_DIR}/include/openssl/evp.h")
    message(FATAL_ERROR "未找到 OHOS OpenSSL 头文件: ${ARKDOCK_OPENSSL_DIR}，请先运行 scripts/build_openssl_ohos_arm64.sh")
  endif()
elseif(APPLE AND CMAKE_OSX_ARCHITECTURES STREQUAL "x86_64" AND EXISTS "/usr/local/opt/openssl@3/include/openssl/evp.h")
  set(ARKDOCK_OPENSSL_DIR "/usr/local/opt/openssl@3")
elseif(APPLE AND EXISTS "/opt/homebrew/opt/openssl@3/include/openssl/evp.h")
  set(ARKDOCK_OPENSSL_DIR "/opt/homebrew/opt/openssl@3")
elseif(APPLE AND EXISTS "/usr/local/opt/openssl@3/include/openssl/evp.h")
  set(ARKDOCK_OPENSSL_DIR "/usr/local/opt/openssl@3")
else()
  if(ARKDOCK_STATIC_OPENSSL)
    set(OPENSSL_USE_STATIC_LIBS TRUE)
  endif()
  find_package(OpenSSL 3.0 REQUIRED)
  set(ARKDOCK_USE_FIND_OPENSSL ON)
endif()

# ============================================================================
# 2. 编译最小三方辅助库：cJSON + minizip (unzip/ioapi)
# ============================================================================

add_library(arkdock_cjson STATIC "${CJSON_DIR}/cJSON.c")
target_include_directories(arkdock_cjson PUBLIC "${CJSON_DIR}")

add_library(arkdock_minizip STATIC
  "${ZLIB_SRC_DIR}/contrib/minizip/unzip.c"
  "${ZLIB_SRC_DIR}/contrib/minizip/ioapi.c"
)
# 上游通过 #include <contrib/minizip/unzip.h> 引用，故暴露 zlib 根目录作为 include 路径
target_include_directories(arkdock_minizip PUBLIC
  "${ZLIB_SRC_DIR}"
  "${ZLIB_SRC_DIR}/contrib/minizip"
)
target_compile_definitions(arkdock_minizip PRIVATE NOUNCRYPT)
if(WIN32)
  if(TARGET zlibstatic)
    target_include_directories(arkdock_minizip PUBLIC "${zlib_dep_BINARY_DIR}")
    target_link_libraries(arkdock_minizip PUBLIC zlibstatic)
  else()
    find_package(ZLIB REQUIRED)
    target_link_libraries(arkdock_minizip PUBLIC ZLIB::ZLIB)
  endif()
else()
  target_link_libraries(arkdock_minizip PUBLIC z)
endif()

# ============================================================================
# 3. 聚合上游 hapsigntool_cpp 全量核心源码（92 个文件零改动，不含上游 main.cpp）
# ============================================================================

set(HAPSIGNER_INCLUDES
  "${CMAKE_CURRENT_SOURCE_DIR}/compat"
  "${HAPSIGNER_CPP_DIR}/api/include"
  "${HAPSIGNER_CPP_DIR}/signer/include"
  "${HAPSIGNER_CPP_DIR}/cmd/include"
  "${HAPSIGNER_CPP_DIR}/common/include"
  "${HAPSIGNER_CPP_DIR}/profile/include"
  "${HAPSIGNER_CPP_DIR}/utils/include"
  "${HAPSIGNER_CPP_DIR}/zip/include"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/include"
  "${HAPSIGNER_CPP_DIR}/codesigning/fsverity/include"
  "${HAPSIGNER_CPP_DIR}/codesigning/utils/include"
  "${HAPSIGNER_CPP_DIR}/codesigning/sign/include"
  "${HAPSIGNER_CPP_DIR}/hap/verify/include"
  "${HAPSIGNER_CPP_DIR}/hap/config/include"
  "${HAPSIGNER_CPP_DIR}/hap/entity/include"
  "${HAPSIGNER_CPP_DIR}/hap/provider/include"
  "${HAPSIGNER_CPP_DIR}/hap/sign/include"
  "${HAPSIGNER_CPP_DIR}/hap/utils/include"
  "${HAPSIGNER_CPP_DIR}/hap/ticket/include"
)

set(HAPSIGNER_SOURCES
  # api & signer
  "${HAPSIGNER_CPP_DIR}/api/src/sign_tool_service_impl.cpp"
  "${HAPSIGNER_CPP_DIR}/api/src/cert_tools.cpp"
  "${HAPSIGNER_CPP_DIR}/signer/src/signer_factory.cpp"
  "${HAPSIGNER_CPP_DIR}/signer/src/local_signer.cpp"
  # cmd
  "${HAPSIGNER_CPP_DIR}/cmd/src/cmd_util.cpp"
  "${HAPSIGNER_CPP_DIR}/cmd/src/params_run_tool.cpp"
  "${HAPSIGNER_CPP_DIR}/cmd/src/params_trust_list.cpp"
  "${HAPSIGNER_CPP_DIR}/cmd/src/params.cpp"
  # common
  "${HAPSIGNER_CPP_DIR}/common/src/byte_buffer_data_source.cpp"
  "${HAPSIGNER_CPP_DIR}/common/src/byte_buffer.cpp"
  "${HAPSIGNER_CPP_DIR}/common/src/file_data_source.cpp"
  "${HAPSIGNER_CPP_DIR}/common/src/random_access_file.cpp"
  "${HAPSIGNER_CPP_DIR}/common/src/digest_parameter.cpp"
  "${HAPSIGNER_CPP_DIR}/common/src/digest_common.cpp"
  "${HAPSIGNER_CPP_DIR}/common/src/localization_adapter.cpp"
  "${HAPSIGNER_CPP_DIR}/common/src/options.cpp"
  "${HAPSIGNER_CPP_DIR}/common/src/password_guard.cpp"
  # codesigning
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/code_sign_block.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/code_sign_block_header.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/extension.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/fs_verity_info_segment.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/hap_info_segment.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/merkle_tree_extension.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/native_lib_info_segment.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/segment_header.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/sign_info.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/signed_file_pos.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/elf_sign_block.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/datastructure/src/unzip_handle_param.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/fsverity/src/fs_verity_descriptor.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/fsverity/src/fs_verity_digest.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/fsverity/src/fs_verity_generator.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/fsverity/src/fs_verity_hash_algorithm.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/fsverity/src/merkle_tree_builder.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/fsverity/src/fs_verity_descriptor_with_sign.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/utils/src/fs_digest_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/utils/src/cms_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/sign/src/bc_signeddata_generator.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/sign/src/code_signing.cpp"
  "${HAPSIGNER_CPP_DIR}/codesigning/sign/src/verify_code_signature.cpp"
  # hap
  "${HAPSIGNER_CPP_DIR}/hap/verify/src/verify_hap.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/verify/src/verify_bin.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/verify/src/verify_elf.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/config/src/signer_config.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/content_digest_algorithm.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/param_constants.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/signature_algorithm_helper.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/block_data.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/block_head.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/sign_head.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/sign_block_info.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/sign_content_info.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/sign_block_data.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/signature_block_types.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/entity/src/signing_block.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/provider/src/local_sign_provider.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/provider/src/remote_sign_provider.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/provider/src/sign_provider.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/sign/src/sign_hap.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/sign/src/sign_bin.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/sign/src/sign_elf.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/utils/src/hap_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/utils/src/dynamic_lib_handle.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/sign/src/bc_pkcs7_generator.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/ticket/src/ticket_staple.cpp"
  "${HAPSIGNER_CPP_DIR}/hap/ticket/src/ticket_validate.cpp"
  # profile
  "${HAPSIGNER_CPP_DIR}/profile/src/profile_info.cpp"
  "${HAPSIGNER_CPP_DIR}/profile/src/profile_verify.cpp"
  "${HAPSIGNER_CPP_DIR}/profile/src/pkcs7_data.cpp"
  "${HAPSIGNER_CPP_DIR}/profile/src/profile_sign_tool.cpp"
  # utils
  "${HAPSIGNER_CPP_DIR}/utils/src/cert_dn_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/utils/src/verify_cert_openssl_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/utils/src/file_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/utils/src/key_store_helper.cpp"
  "${HAPSIGNER_CPP_DIR}/utils/src/hap_signer_block_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/utils/src/string_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/utils/src/verify_hap_openssl_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/utils/src/byte_array_utils.cpp"
  "${HAPSIGNER_CPP_DIR}/utils/src/hash_utils.cpp"
  # zip
  "${HAPSIGNER_CPP_DIR}/zip/src/central_directory.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/data_descriptor.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/endof_central_directory.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/random_access_file_input.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/random_access_file_output.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/zip64_end_of_central_directory.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/zip64_end_of_central_directory_locator.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/zip64_extended_info.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/zip_entry.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/zip_entry_data.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/zip_entry_header.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/zip_signer.cpp"
  "${HAPSIGNER_CPP_DIR}/zip/src/zip_utils.cpp"
)

# 在构建目录内生成上游源文件的最小兼容副本，不污染源码树或第三方缓存
function(arkdock_patch_upstream_replace REL_PATH OLD_TEXT NEW_TEXT)
  set(SRC_FILE "${HAPSIGNER_CPP_DIR}/${REL_PATH}")
  set(DST_FILE "${CMAKE_CURRENT_BINARY_DIR}/patched_upstream/${REL_PATH}")
  set(STAGED_VAR "ARKDOCK_STAGED_${REL_PATH}")
  string(MAKE_C_IDENTIFIER "${STAGED_VAR}" STAGED_VAR)

  if(DEFINED ${STAGED_VAR})
    set(CONTENT "${${STAGED_VAR}}")
  else()
    file(READ "${SRC_FILE}" CONTENT)
  endif()

  string(FIND "${CONTENT}" "${OLD_TEXT}" MATCH_POS)
  if(MATCH_POS EQUAL -1)
    message(FATAL_ERROR "上游兼容补丁未命中 (${REL_PATH}): ${OLD_TEXT}")
  endif()
  string(REPLACE "${OLD_TEXT}" "${NEW_TEXT}" CONTENT "${CONTENT}")
  set(${STAGED_VAR} "${CONTENT}" PARENT_SCOPE)

  get_filename_component(DST_DIR "${DST_FILE}" DIRECTORY)
  file(MAKE_DIRECTORY "${DST_DIR}")
  set(WRITE_FILE TRUE)
  if(EXISTS "${DST_FILE}")
    file(READ "${DST_FILE}" EXISTING)
    if("${EXISTING}" STREQUAL "${CONTENT}")
      set(WRITE_FILE FALSE)
    endif()
  endif()
  if(WRITE_FILE)
    file(WRITE "${DST_FILE}" "${CONTENT}")
  endif()

  set(UPDATED_SOURCES ${HAPSIGNER_SOURCES})
  list(FIND UPDATED_SOURCES "${SRC_FILE}" SRC_IDX)
  if(NOT SRC_IDX EQUAL -1)
    list(REMOVE_AT UPDATED_SOURCES ${SRC_IDX})
    list(INSERT UPDATED_SOURCES ${SRC_IDX} "${DST_FILE}")
    set(HAPSIGNER_SOURCES "${UPDATED_SOURCES}" PARENT_SCOPE)
  endif()
endfunction()

# OpenSSL 3 静态链接下无外部 legacy 模块时，RC2-40-CBC (NID_PBE_CBC) 会导致生成 .p12 失败；
# 改用 default provider 内置且与 Java/OpenHarmony 全兼容的 3DES-CBC (NID_TRIPLEDES_CBC)
arkdock_patch_upstream_replace(
  "utils/src/key_store_helper.cpp"
  [===[certNid = NID_PBE_CBC]===]
  [===[certNid = NID_TRIPLEDES_CBC]===]
)

if(WIN32)
  list(PREPEND HAPSIGNER_INCLUDES "${CMAKE_CURRENT_SOURCE_DIR}/compat/win32")
  list(APPEND HAPSIGNER_SOURCES "${CMAKE_CURRENT_SOURCE_DIR}/compat/win32_compat.cpp")

  arkdock_patch_upstream_replace(
    "codesigning/fsverity/src/fs_verity_digest.cpp"
    [===[char dataArr[size]]===]
    [===[std::vector<char> dataArr(static_cast<size_t>(size), 0)]===]
  )
  arkdock_patch_upstream_replace(
    "codesigning/fsverity/src/fs_verity_digest.cpp"
    [===[memset_s(dataArr, sizeof(dataArr), 0, sizeof(dataArr))]===]
    [===[memset_s(dataArr.data(), dataArr.size(), 0, dataArr.size())]===]
  )
  arkdock_patch_upstream_replace(
    "codesigning/fsverity/src/fs_verity_digest.cpp"
    [===[buffer->GetData(dataArr, size)]===]
    [===[buffer->GetData(dataArr.data(), size)]===]
  )
  arkdock_patch_upstream_replace(
    "codesigning/fsverity/src/fs_verity_digest.cpp"
    [===[ret = std::vector<int8_t>(dataArr, dataArr + size)]===]
    [===[ret = std::vector<int8_t>(dataArr.begin(), dataArr.end())]===]
  )
  arkdock_patch_upstream_replace(
    "utils/src/file_utils.cpp"
    [===[DelDir(p.path())]===]
    [===[DelDir(p.path().string())]===]
  )
  arkdock_patch_upstream_replace(
    "cmd/src/cmd_util.cpp"
    [===[std::string parentPath = filePath.parent_path()]===]
    [===[std::string parentPath = filePath.parent_path().string()]===]
  )
  arkdock_patch_upstream_replace(
    "cmd/src/cmd_util.cpp"
    [===[std::string fileName = filePath.filename()]===]
    [===[std::string fileName = filePath.filename().string()]===]
  )
  arkdock_patch_upstream_replace(
    "hap/provider/src/sign_provider.cpp"
    [===[std::string strDirectory = directory;]===]
    [===[std::string strDirectory = directory.string();]===]
  )
  arkdock_patch_upstream_replace(
    "hap/verify/src/verify_hap.cpp"
    [===["[^]*.hap$"]===]
    [===[".*\\.hap$"]===]
  )
  arkdock_patch_upstream_replace(
    "hap/verify/src/verify_hap.cpp"
    [===["[^]*.hqf$"]===]
    [===[".*\\.hqf$"]===]
  )
  arkdock_patch_upstream_replace(
    "hap/verify/src/verify_hap.cpp"
    [===["[^]*.hsp$"]===]
    [===[".*\\.hsp$"]===]
  )
  arkdock_patch_upstream_replace(
    "hap/verify/src/verify_hap.cpp"
    [===["[^]*.app$"]===]
    [===[".*\\.app$"]===]
  )
  arkdock_patch_upstream_replace(
    "hap/utils/src/hap_utils.cpp"
    [===[0x7d, 0x6a, 0x03, 0x93, 0x0f, 0x45, 0xe2, 0x28]===]
    [===[0x7d, 0x6a, 0x03, static_cast<int8_t>(0x93), 0x0f, 0x45, static_cast<int8_t>(0xe2), 0x28]===]
  )
endif()

add_library(hapsigner_core STATIC ${HAPSIGNER_SOURCES})
target_include_directories(hapsigner_core PUBLIC ${HAPSIGNER_INCLUDES})
if(NOT ARKDOCK_USE_FIND_OPENSSL)
  target_include_directories(hapsigner_core PUBLIC "${ARKDOCK_OPENSSL_DIR}/include")
endif()

if(MSVC)
  target_compile_options(hapsigner_core PRIVATE
    /GR-
    /W0
    /utf-8
    /FI "${CMAKE_CURRENT_SOURCE_DIR}/compat/win32_compat.h"
  )
else()
  target_compile_options(hapsigner_core PRIVATE
    -fno-rtti
    -Wno-c++11-narrowing
    -Wno-deprecated-declarations
    -Wno-c++20-extensions
    -Wno-unused-parameter
    -Wno-sign-compare
  )
  if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    target_compile_options(hapsigner_core PRIVATE
      -include "${CMAKE_CURRENT_SOURCE_DIR}/compat/linux_compat.h"
    )
  elseif(APPLE)
    target_compile_options(hapsigner_core PRIVATE
      -include "${CMAKE_CURRENT_SOURCE_DIR}/compat/darwin_compat.h"
    )
  elseif(WIN32)
    target_compile_options(hapsigner_core PRIVATE
      -include "${CMAKE_CURRENT_SOURCE_DIR}/compat/win32_compat.h"
    )
  endif()
endif()

if(ARKDOCK_USE_FIND_OPENSSL)
  target_link_libraries(hapsigner_core PUBLIC
    arkdock_cjson
    arkdock_minizip
    OpenSSL::SSL
    OpenSSL::Crypto
  )
else()
  target_link_libraries(hapsigner_core PUBLIC
    arkdock_cjson
    arkdock_minizip
    "${ARKDOCK_OPENSSL_DIR}/lib/libssl.a"
    "${ARKDOCK_OPENSSL_DIR}/lib/libcrypto.a"
  )
endif()

if(WIN32)
  target_link_libraries(hapsigner_core PUBLIC ws2_32 crypt32 shell32 psapi bcrypt advapi32 user32)
else()
  target_link_libraries(hapsigner_core PUBLIC z dl pthread)
endif()

# ============================================================================
# 4. ArkDock 业务封装库 arkdock_resigner（T2.1 重签 + T2.2 改包名 + DevEco OAuth & AGC 自动签名）
# ============================================================================

add_library(arkdock_resigner STATIC
  src/hap_bundle_rewriter.cpp
  src/cred_inspector.cpp
  src/resigner_engine.cpp
  src/http_codec.cpp
  src/http_client.cpp
  src/loopback_http_server.cpp
  src/oauth_session_store.cpp
  src/deveco_oauth.cpp
  src/agc_autosign_client.cpp
  src/debug_sign_orchestrator.cpp
)
target_include_directories(arkdock_resigner PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src")
target_link_libraries(arkdock_resigner PUBLIC hapsigner_core)
if(MSVC)
  target_compile_options(arkdock_resigner PRIVATE /GR- /utf-8 /FI "${CMAKE_CURRENT_SOURCE_DIR}/compat/win32_compat.h")
else()
  target_compile_options(arkdock_resigner PRIVATE -fno-rtti)
  if(WIN32)
    target_compile_options(arkdock_resigner PRIVATE -include "${CMAKE_CURRENT_SOURCE_DIR}/compat/win32_compat.h")
  endif()
endif()

# ============================================================================
# 5. 可执行验证工具 arkdock-hapsigner（macOS / Windows / Linux / OHOS CLI）
# ============================================================================

option(ARKDOCK_BUILD_CLI "Build standalone CLI executable" ON)
if(ARKDOCK_BUILD_CLI)
  add_executable(arkdock-hapsigner src/cli_main.cpp)
  target_link_libraries(arkdock-hapsigner PRIVATE arkdock_resigner)
  if(MSVC)
    target_compile_options(arkdock-hapsigner PRIVATE /GR- /utf-8)
  else()
    target_compile_options(arkdock-hapsigner PRIVATE -fno-rtti)
    if(APPLE AND CMAKE_BUILD_TYPE STREQUAL "Release")
      add_custom_command(TARGET arkdock-hapsigner POST_BUILD
        COMMAND strip -S "$<TARGET_FILE:arkdock-hapsigner>"
        COMMENT "Stripping local debug map paths from arkdock-hapsigner"
      )
    endif()
  endif()
endif()
