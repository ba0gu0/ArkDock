/**
 * [INPUT]: 依赖 http_client.h 与标准 C++17 (<cctype>, <cstdio>, <cstdlib>, <map>, <string>, <vector>)
 * [OUTPUT]: 实现纯离线 URL 解析、Percent 编解码、application/x-www-form-urlencoded、multipart/form-data 解析与 JSON 转义
 * [POS]: poc/poc2-hap-resigner HTTP 编解码纯函数模块，无系统网络调用，便于离线单元测试与两端复用
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "http_client.h"

#include <cctype>
#include <cstdio>
#include <cstdlib>

namespace arkdock {
namespace {

std::string TrimAscii(const std::string& s) {
    size_t b = 0;
    while (b < s.size() && (s[b] == ' ' || s[b] == '\t' || s[b] == '\r' || s[b] == '\n')) ++b;
    size_t e = s.size();
    while (e > b && (s[e - 1] == ' ' || s[e - 1] == '\t' || s[e - 1] == '\r' || s[e - 1] == '\n')) --e;
    return s.substr(b, e - b);
}

}  // namespace

// ============================================================================
// URL 与 ASCII 辅助
// ============================================================================

std::string ToLowerAscii(const std::string& s) {
    std::string out = s;
    for (char& c : out) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return out;
}

std::string StripTrailingSlash(const std::string& url) {
    std::string out = url;
    while (!out.empty() && out.back() == '/') {
        out.pop_back();
    }
    return out;
}

ParsedUrl ParseUrl(const std::string& url) {
    ParsedUrl u;
    size_t schemeEnd = url.find("://");
    if (schemeEnd == std::string::npos) {
        u.error = "URL missing scheme (http:// or https://)";
        return u;
    }
    u.scheme = ToLowerAscii(url.substr(0, schemeEnd));
    if (u.scheme != "http" && u.scheme != "https") {
        u.error = "unsupported URL scheme: " + u.scheme;
        return u;
    }

    size_t authStart = schemeEnd + 3;
    size_t pathStart = url.find_first_of("/?#", authStart);
    std::string authority = (pathStart == std::string::npos)
        ? url.substr(authStart)
        : url.substr(authStart, pathStart - authStart);

    if (authority.empty()) {
        u.error = "URL missing host";
        return u;
    }

    // 处理 IPv6 [::1]:port 或 host:port
    if (authority.front() == '[') {
        size_t closeBracket = authority.find(']');
        if (closeBracket == std::string::npos) {
            u.error = "malformed IPv6 host in URL";
            return u;
        }
        u.host = authority.substr(1, closeBracket - 1);
        if (closeBracket + 1 < authority.size() && authority[closeBracket + 1] == ':') {
            int p = std::atoi(authority.c_str() + closeBracket + 2);
            if (p <= 0 || p > 65535) {
                u.error = "invalid port in URL";
                return u;
            }
            u.port = static_cast<uint16_t>(p);
        }
    } else {
        size_t colon = authority.rfind(':');
        if (colon != std::string::npos) {
            u.host = authority.substr(0, colon);
            int p = std::atoi(authority.c_str() + colon + 1);
            if (p <= 0 || p > 65535) {
                u.error = "invalid port in URL";
                return u;
            }
            u.port = static_cast<uint16_t>(p);
        } else {
            u.host = authority;
        }
    }

    if (u.host.empty()) {
        u.error = "empty host in URL";
        return u;
    }
    if (u.port == 0) {
        u.port = (u.scheme == "https") ? 443 : 80;
    }

    if (pathStart == std::string::npos || url[pathStart] == '#') {
        u.pathWithQuery = "/";
    } else {
        size_t frag = url.find('#', pathStart);
        std::string rest = (frag == std::string::npos)
            ? url.substr(pathStart)
            : url.substr(pathStart, frag - pathStart);
        if (rest.empty()) {
            u.pathWithQuery = "/";
        } else if (rest[0] == '?') {
            u.pathWithQuery = "/" + rest;
        } else {
            u.pathWithQuery = rest;
        }
    }

    u.valid = true;
    return u;
}

// ============================================================================
// Percent / 表单 / Multipart / JSON 转义
// ============================================================================

std::string UrlEncode(const std::string& raw) {
    static const char kHex[] = "0123456789ABCDEF";
    std::string out;
    out.reserve(raw.size() + 16);
    for (unsigned char c : raw) {
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~') {
            out.push_back(static_cast<char>(c));
        } else {
            out.push_back('%');
            out.push_back(kHex[(c >> 4) & 0x0F]);
            out.push_back(kHex[c & 0x0F]);
        }
    }
    return out;
}

std::string UrlDecode(const std::string& encoded) {
    auto hexVal = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    };
    std::string out;
    out.reserve(encoded.size());
    for (size_t i = 0; i < encoded.size(); ++i) {
        if (encoded[i] == '+') {
            out.push_back(' ');
        } else if (encoded[i] == '%' && i + 2 < encoded.size()) {
            int hi = hexVal(encoded[i + 1]);
            int lo = hexVal(encoded[i + 2]);
            if (hi >= 0 && lo >= 0) {
                out.push_back(static_cast<char>((hi << 4) | lo));
                i += 2;
                continue;
            }
            out.push_back(encoded[i]);
        } else {
            out.push_back(encoded[i]);
        }
    }
    return out;
}

std::string EncodeFormUrlEncoded(const std::vector<std::pair<std::string, std::string>>& fields) {
    std::string out;
    for (size_t i = 0; i < fields.size(); ++i) {
        if (i > 0) out.push_back('&');
        out += UrlEncode(fields[i].first);
        out.push_back('=');
        out += UrlEncode(fields[i].second);
    }
    return out;
}

std::map<std::string, std::string> ParseFormUrlEncoded(const std::string& body) {
    std::map<std::string, std::string> out;
    size_t pos = 0;
    while (pos <= body.size()) {
        size_t amp = body.find('&', pos);
        std::string pair = (amp == std::string::npos) ? body.substr(pos) : body.substr(pos, amp - pos);
        if (!pair.empty()) {
            size_t eq = pair.find('=');
            if (eq == std::string::npos) {
                out[UrlDecode(pair)] = "";
            } else {
                out[UrlDecode(pair.substr(0, eq))] = UrlDecode(pair.substr(eq + 1));
            }
        }
        if (amp == std::string::npos) break;
        pos = amp + 1;
    }
    return out;
}

std::map<std::string, std::string> ParseMultipartFormFields(
    const std::string& body,
    const std::string& contentType
) {
    std::map<std::string, std::string> out;
    std::string lowerCt = ToLowerAscii(contentType);
    size_t bPos = lowerCt.find("boundary=");
    if (bPos == std::string::npos) return out;

    std::string boundary = TrimAscii(contentType.substr(bPos + 9));
    size_t semi = boundary.find(';');
    if (semi != std::string::npos) boundary = TrimAscii(boundary.substr(0, semi));
    if (boundary.size() >= 2 && boundary.front() == '"' && boundary.back() == '"') {
        boundary = boundary.substr(1, boundary.size() - 2);
    }
    if (boundary.empty()) return out;

    std::string delim = "--" + boundary;
    size_t pos = body.find(delim);
    while (pos != std::string::npos) {
        pos += delim.size();
        if (pos + 2 <= body.size() && body[pos] == '-' && body[pos + 1] == '-') {
            break;
        }
        if (pos + 2 <= body.size() && body[pos] == '\r' && body[pos + 1] == '\n') {
            pos += 2;
        }
        size_t nextPos = body.find(delim, pos);
        if (nextPos == std::string::npos) break;

        std::string part = body.substr(pos, nextPos - pos);
        size_t hdrEnd = part.find("\r\n\r\n");
        if (hdrEnd != std::string::npos) {
            std::string partHdr = part.substr(0, hdrEnd);
            std::string partVal = part.substr(hdrEnd + 4);
            if (partVal.size() >= 2 && partVal[partVal.size() - 2] == '\r' && partVal.back() == '\n') {
                partVal.resize(partVal.size() - 2);
            }
            size_t namePos = partHdr.find("name=\"");
            if (namePos != std::string::npos) {
                namePos += 6;
                size_t nameEnd = partHdr.find('"', namePos);
                if (nameEnd != std::string::npos) {
                    out[partHdr.substr(namePos, nameEnd - namePos)] = partVal;
                }
            }
        }
        pos = nextPos;
    }
    return out;
}

std::string JsonEscapeString(const std::string& raw) {
    std::string out;
    out.reserve(raw.size() + 8);
    for (unsigned char c : raw) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned int>(c));
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
                break;
        }
    }
    return out;
}

}  // namespace arkdock
