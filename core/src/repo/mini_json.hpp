#pragma once

#include <cctype>
#include <cstdint>
#include <cstdlib>
#include <map>
#include <string>
#include <vector>

namespace arkdock {
namespace detail {

struct MiniJson {
  enum Kind { Null, Bool, Int, Str, Arr, Obj } kind = Null;
  bool b = false;
  int64_t n = 0;
  std::string s;
  std::vector<MiniJson> arr;
  std::map<std::string, MiniJson> obj;

  const MiniJson* get(const std::string& k) const {
    if (kind != Obj) return nullptr;
    auto it = obj.find(k);
    return it == obj.end() ? nullptr : &it->second;
  }
  std::string asStr() const { return kind == Str ? s : ""; }
  bool asBool(bool def = false) const { return kind == Bool ? b : def; }
  int64_t asInt(int64_t def = 0) const { return kind == Int ? n : def; }
};

class MiniJsonParser {
public:
  explicit MiniJsonParser(const std::string& src) : s_(src) {}
  bool parse(MiniJson& out) {
    skipWs();
    return parseVal(out, 0);
  }

private:
  const std::string& s_;
  size_t i_ = 0;

  void skipWs() {
    while (i_ < s_.size() && std::isspace(static_cast<unsigned char>(s_[i_]))) ++i_;
  }

  bool parseStr(std::string& out) {
    if (i_ >= s_.size() || s_[i_] != '"') return false;
    ++i_;
    out.clear();
    while (i_ < s_.size()) {
      char c = s_[i_++];
      if (c == '"') return true;
      if (c == '\\' && i_ < s_.size()) {
        char e = s_[i_++];
        if (e == '"' || e == '\\' || e == '/') out.push_back(e);
        else if (e == 'n') out.push_back('\n');
        else if (e == 'r') out.push_back('\r');
        else if (e == 't') out.push_back('\t');
        else if (e == 'u' && i_ + 4 <= s_.size()) {
          unsigned int cp = static_cast<unsigned int>(std::strtoul(s_.substr(i_, 4).c_str(), nullptr, 16));
          i_ += 4;
          if (cp < 0x80) out.push_back(static_cast<char>(cp));
          else if (cp < 0x800) {
            out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
          } else {
            out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
          }
        }
      } else {
        out.push_back(c);
      }
    }
    return false;
  }

  bool parseVal(MiniJson& out, int depth) {
    if (depth > 32) return false;
    skipWs();
    if (i_ >= s_.size()) return false;
    char c = s_[i_];
    if (c == '"') { out.kind = MiniJson::Str; return parseStr(out.s); }
    if (c == '{') {
      out.kind = MiniJson::Obj;
      ++i_;
      skipWs();
      if (i_ < s_.size() && s_[i_] == '}') { ++i_; return true; }
      while (i_ < s_.size()) {
        skipWs();
        std::string key;
        if (!parseStr(key)) return false;
        skipWs();
        if (i_ >= s_.size() || s_[i_] != ':') return false;
        ++i_;
        MiniJson val;
        if (!parseVal(val, depth + 1)) return false;
        out.obj[std::move(key)] = std::move(val);
        skipWs();
        if (i_ < s_.size() && s_[i_] == ',') { ++i_; continue; }
        if (i_ < s_.size() && s_[i_] == '}') { ++i_; return true; }
        return false;
      }
      return false;
    }
    if (c == '[') {
      out.kind = MiniJson::Arr;
      ++i_;
      skipWs();
      if (i_ < s_.size() && s_[i_] == ']') { ++i_; return true; }
      while (i_ < s_.size()) {
        MiniJson item;
        if (!parseVal(item, depth + 1)) return false;
        out.arr.push_back(std::move(item));
        skipWs();
        if (i_ < s_.size() && s_[i_] == ',') { ++i_; continue; }
        if (i_ < s_.size() && s_[i_] == ']') { ++i_; return true; }
        return false;
      }
      return false;
    }
    if (s_.compare(i_, 4, "true") == 0) { out.kind = MiniJson::Bool; out.b = true; i_ += 4; return true; }
    if (s_.compare(i_, 5, "false") == 0) { out.kind = MiniJson::Bool; out.b = false; i_ += 5; return true; }
    if (s_.compare(i_, 4, "null") == 0) { out.kind = MiniJson::Null; i_ += 4; return true; }
    if (c == '-' || std::isdigit(static_cast<unsigned char>(c))) {
      size_t start = i_;
      if (s_[i_] == '-') ++i_;
      while (i_ < s_.size() && (std::isdigit(static_cast<unsigned char>(s_[i_])) || s_[i_] == '.' ||
             s_[i_] == 'e' || s_[i_] == 'E' || s_[i_] == '+' || s_[i_] == '-')) ++i_;
      out.kind = MiniJson::Int;
      out.n = static_cast<int64_t>(std::strtoll(s_.substr(start, i_ - start).c_str(), nullptr, 10));
      return true;
    }
    return false;
  }
};

} // namespace detail
} // namespace arkdock
