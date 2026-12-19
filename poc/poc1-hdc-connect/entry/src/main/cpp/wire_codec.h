/**
 * [INPUT]: 依赖 NAPI (napi/native_api.h) 与 C++17 标准库
 * [OUTPUT]: 提供 JSON 转义、Base64 编解码、NAPI 字符串转换与 Protobuf Wire 编解码公共内联原语
 * [POS]: poc/poc1-hdc-connect Native 层公共编解码基础库，被 net_probe、hdc_discover 与 hdc_wire 共同复用
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#ifndef ARKDOCK_POC1_WIRE_CODEC_H
#define ARKDOCK_POC1_WIRE_CODEC_H

#include "napi/native_api.h"

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <sstream>
#include <string>
#include <vector>

namespace arkdock {

inline std::string EscapeJson(const std::string& input) {
    std::ostringstream oss;
    for (unsigned char c : input) {
        switch (c) {
            case '"': oss << "\\\""; break;
            case '\\': oss << "\\\\"; break;
            case '\n': oss << "\\n"; break;
            case '\r': oss << "\\r"; break;
            case '\t': oss << "\\t"; break;
            default:
                if (c < 0x20 || c > 0x7e) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    oss << buf;
                } else {
                    oss << static_cast<char>(c);
                }
        }
    }
    return oss.str();
}

inline std::string GetNapiString(napi_env env, napi_value val) {
    size_t len = 0;
    napi_get_value_string_utf8(env, val, nullptr, 0, &len);
    std::string out(len, '\0');
    if (len > 0) {
        napi_get_value_string_utf8(env, val, out.data(), len + 1, &len);
    }
    return out;
}

inline napi_value CreateNapiString(napi_env env, const std::string& value) {
    napi_value result = nullptr;
    napi_create_string_utf8(env, value.c_str(), value.size(), &result);
    return result;
}

inline std::string Base64Encode(const uint8_t* data, size_t len) {
    static const char kTbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    out.reserve(((len + 2) / 3) * 4);
    for (size_t i = 0; i < len; i += 3) {
        uint32_t v = static_cast<uint32_t>(data[i]) << 16;
        if (i + 1 < len) v |= static_cast<uint32_t>(data[i + 1]) << 8;
        if (i + 2 < len) v |= static_cast<uint32_t>(data[i + 2]);
        out.push_back(kTbl[(v >> 18) & 0x3f]);
        out.push_back(kTbl[(v >> 12) & 0x3f]);
        out.push_back(i + 1 < len ? kTbl[(v >> 6) & 0x3f] : '=');
        out.push_back(i + 2 < len ? kTbl[v & 0x3f] : '=');
    }
    return out;
}

inline std::vector<uint8_t> Base64Decode(const std::string& b64) {
    static int8_t kDec[256];
    static bool inited = false;
    if (!inited) {
        std::memset(kDec, -1, sizeof(kDec));
        const char* tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        for (int i = 0; i < 64; ++i) {
            kDec[static_cast<uint8_t>(tbl[i])] = static_cast<int8_t>(i);
        }
        inited = true;
    }
    std::vector<uint8_t> out;
    out.reserve((b64.size() * 3) / 4);
    uint32_t val = 0;
    int valb = -8;
    for (unsigned char c : b64) {
        if (c == '=' || c == '\n' || c == '\r' || c == ' ') continue;
        int8_t d = kDec[c];
        if (d == -1) continue;
        val = (val << 6) | static_cast<uint32_t>(d);
        valb += 6;
        if (valb >= 0) {
            out.push_back(static_cast<uint8_t>((val >> valb) & 0xff));
            valb -= 8;
        }
    }
    return out;
}

// ============================================================================
// Protobuf Wire 编解码原语
// ============================================================================

inline void WriteVarint(std::vector<uint8_t>& out, uint64_t value) {
    while (true) {
        uint8_t b = static_cast<uint8_t>(value & 0x7f);
        value >>= 7;
        if (value != 0) {
            out.push_back(static_cast<uint8_t>(b | 0x80));
        } else {
            out.push_back(b);
            break;
        }
    }
}

inline void WriteTag(std::vector<uint8_t>& out, uint32_t fieldNum, uint32_t wireType) {
    WriteVarint(out, (static_cast<uint64_t>(fieldNum) << 3) | wireType);
}

inline void WriteUIntField(std::vector<uint8_t>& out, uint32_t fieldNum, uint64_t val, bool forceZero = false) {
    if (val == 0 && !forceZero) return;
    WriteTag(out, fieldNum, 0);
    WriteVarint(out, val);
}

inline void WriteBytesField(std::vector<uint8_t>& out, uint32_t fieldNum, const uint8_t* data, size_t len) {
    if (len == 0) return;
    WriteTag(out, fieldNum, 2);
    WriteVarint(out, len);
    out.insert(out.end(), data, data + len);
}

inline void WriteStringField(std::vector<uint8_t>& out, uint32_t fieldNum, const std::string& str) {
    WriteBytesField(out, fieldNum, reinterpret_cast<const uint8_t*>(str.data()), str.size());
}

inline bool ReadVarint(const uint8_t* buf, size_t len, size_t& pos, uint64_t& outVal) {
    outVal = 0;
    uint32_t shift = 0;
    for (int i = 0; i < 10 && pos < len; ++i) {
        uint8_t b = buf[pos++];
        outVal |= static_cast<uint64_t>(b & 0x7f) << shift;
        if ((b & 0x80) == 0) return true;
        shift += 7;
    }
    return false;
}

inline bool SkipField(const uint8_t* buf, size_t len, size_t& pos, uint32_t wireType) {
    uint64_t v = 0;
    if (wireType == 0) return ReadVarint(buf, len, pos, v);
    if (wireType == 1) { if (pos + 8 > len) return false; pos += 8; return true; }
    if (wireType == 2) {
        if (!ReadVarint(buf, len, pos, v) || pos + v > len) return false;
        pos += static_cast<size_t>(v);
        return true;
    }
    if (wireType == 5) { if (pos + 4 > len) return false; pos += 4; return true; }
    return false;
}

}  // namespace arkdock

#endif  // ARKDOCK_POC1_WIRE_CODEC_H
