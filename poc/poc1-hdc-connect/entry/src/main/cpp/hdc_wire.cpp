/**
 * [INPUT]: 依赖 hdc_wire.h、libace_napi.z.so、libhilog_ndk.z.so 与 POSIX socket/poll/stat/read
 * [OUTPUT]: 实现 OpenHarmony HDC 3.2.0f 帧编解码、异步 TCP 连接、异步帧接收与原生流式 file send (CMD_FILE_*)
 * [POS]: poc/poc1-hdc-connect Native 协议引擎，供 ArkTS HdcClient 驱动握手认证、命令执行与 HAP 推送安装
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

#include "hdc_wire.h"
#include "wire_codec.h"
#include "hilog/log.h"

#include <arpa/inet.h>
#include <cerrno>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sstream>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD001
#define LOG_TAG "ArkDockPoC1"

namespace arkdock {
namespace {

constexpr uint8_t kProtocolVer = 0x01;
constexpr uint8_t kPayloadProtectVCode = 0x09;

constexpr uint32_t kCmdKernelHandshake = 1;
constexpr uint32_t kCmdKernelChannelClose = 2;
constexpr uint32_t kCmdKernelEcho = 9;
constexpr uint32_t kCmdKernelEchoRaw = 10;
constexpr uint32_t kCmdKernelWakeupSlaveTask = 12;

constexpr uint32_t kCmdFileCheck = 3001;
constexpr uint32_t kCmdFileBegin = 3002;
constexpr uint32_t kCmdFileData = 3003;
constexpr uint32_t kCmdFileFinish = 3004;

constexpr size_t kMaxFramePayload = 16 * 1024 * 1024;
constexpr size_t kTransferPayloadPrefix = 64;   // HdcTransferBase::payloadPrefixReserve
constexpr size_t kFileChunkBytes = 48 * 1024;   // 低于 stableBuf(60KB) 与 hugeBuf(511KB)，全模式兼容

struct __attribute__((packed)) PayloadHead {
    uint8_t flag[2];
    uint8_t reserve[2];
    uint8_t protocolVer;
    uint16_t headSize;
    uint32_t dataSize;
};

static_assert(sizeof(PayloadHead) == 11, "HDC PayloadHead must be 11 bytes");

std::string ExtractBasename(const std::string& path) {
    size_t slash = path.find_last_of("/\\");
    if (slash == std::string::npos) return path;
    if (slash + 1 < path.size()) return path.substr(slash + 1);
    return "";
}

struct ParsedProtect {
    uint32_t channelId = 0;
    uint32_t commandFlag = 0;
    uint8_t checkSum = 0;
    uint8_t vCode = 0;
};

bool ParseProtect(const uint8_t* buf, size_t len, ParsedProtect& out) {
    size_t pos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!ReadVarint(buf, len, pos, tag)) return false;
        uint32_t field = static_cast<uint32_t>(tag >> 3);
        uint32_t wire = static_cast<uint32_t>(tag & 0x07);
        uint64_t v = 0;
        if (wire == 0 && (field >= 1 && field <= 4)) {
            if (!ReadVarint(buf, len, pos, v)) return false;
            if (field == 1) out.channelId = static_cast<uint32_t>(v);
            else if (field == 2) out.commandFlag = static_cast<uint32_t>(v);
            else if (field == 3) out.checkSum = static_cast<uint8_t>(v);
            else if (field == 4) out.vCode = static_cast<uint8_t>(v);
        } else {
            if (!SkipField(buf, len, pos, wire)) return false;
        }
    }
    return true;
}

struct ParsedHandshake {
    std::string banner;
    uint32_t authType = 0;
    uint32_t sessionId = 0;
    std::string connectKey;
    std::vector<uint8_t> buf;
    std::string version;
};

bool ParseHandshake(const uint8_t* data, size_t len, ParsedHandshake& out) {
    size_t pos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!ReadVarint(data, len, pos, tag)) return false;
        uint32_t field = static_cast<uint32_t>(tag >> 3);
        uint32_t wire = static_cast<uint32_t>(tag & 0x07);
        uint64_t v = 0;
        if (wire == 0 && (field == 2 || field == 3)) {
            if (!ReadVarint(data, len, pos, v)) return false;
            if (field == 2) out.authType = static_cast<uint32_t>(v);
            else if (field == 3) out.sessionId = static_cast<uint32_t>(v);
        } else if (wire == 2 && (field == 1 || field == 4 || field == 5 || field == 6)) {
            if (!ReadVarint(data, len, pos, v) || pos + v > len) return false;
            const uint8_t* ptr = data + pos;
            size_t flen = static_cast<size_t>(v);
            pos += flen;
            if (field == 1) out.banner.assign(reinterpret_cast<const char*>(ptr), flen);
            else if (field == 4) out.connectKey.assign(reinterpret_cast<const char*>(ptr), flen);
            else if (field == 5) out.buf.assign(ptr, ptr + flen);
            else if (field == 6) out.version.assign(reinterpret_cast<const char*>(ptr), flen);
        } else {
            if (!SkipField(data, len, pos, wire)) return false;
        }
    }
    return true;
}

// ============================================================================
// Socket 全量读写与 HDC 帧收发公共原语
// ============================================================================

int WriteAll(int fd, const uint8_t* data, size_t len, int timeoutMs) {
    size_t sent = 0;
    while (sent < len) {
        struct pollfd pfd {};
        pfd.fd = fd;
        pfd.events = POLLOUT;
        int prc = poll(&pfd, 1, timeoutMs);
        if (prc == 0) return -ETIMEDOUT;
        if (prc < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        ssize_t n = send(fd, data + sent, len - sent, MSG_NOSIGNAL);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) continue;
            return -errno;
        }
        if (n == 0) return -EPIPE;
        sent += static_cast<size_t>(n);
    }
    return 0;
}

int ReadExact(int fd, uint8_t* buf, size_t len, int timeoutMs) {
    size_t got = 0;
    while (got < len) {
        struct pollfd pfd {};
        pfd.fd = fd;
        pfd.events = POLLIN;
        int prc = poll(&pfd, 1, timeoutMs);
        if (prc == 0) return -ETIMEDOUT;
        if (prc < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        ssize_t n = recv(fd, buf + got, len - got, 0);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) continue;
            return -errno;
        }
        if (n == 0) return -ECONNRESET;
        got += static_cast<size_t>(n);
    }
    return 0;
}

int SendFramedPacket(int fd, uint32_t channelId, uint32_t commandFlag, const uint8_t* payload, size_t payloadLen) {
    std::vector<uint8_t> protect;
    WriteUIntField(protect, 1, channelId);
    WriteUIntField(protect, 2, commandFlag);
    WriteUIntField(protect, 4, kPayloadProtectVCode);

    PayloadHead head {};
    head.flag[0] = 'H';
    head.flag[1] = 'W';
    head.reserve[0] = 0;
    head.reserve[1] = 0;
    head.protocolVer = kProtocolVer;
    head.headSize = htons(static_cast<uint16_t>(protect.size()));
    head.dataSize = htonl(static_cast<uint32_t>(payloadLen));

    std::vector<uint8_t> frame;
    frame.reserve(sizeof(PayloadHead) + protect.size() + payloadLen);
    const auto* hp = reinterpret_cast<const uint8_t*>(&head);
    frame.insert(frame.end(), hp, hp + sizeof(PayloadHead));
    frame.insert(frame.end(), protect.begin(), protect.end());
    if (payloadLen > 0 && payload != nullptr) {
        frame.insert(frame.end(), payload, payload + payloadLen);
    }
    return WriteAll(fd, frame.data(), frame.size(), 10000);
}

struct WireFrame {
    bool ok = false;
    int errNo = 0;
    std::string error;
    ParsedProtect protect;
    std::vector<uint8_t> payload;
};

WireFrame ReadOneFrame(int fd, int timeoutMs) {
    WireFrame frame;
    PayloadHead head {};
    int rc = ReadExact(fd, reinterpret_cast<uint8_t*>(&head), sizeof(head), timeoutMs);
    if (rc != 0) {
        frame.errNo = -rc;
        frame.error = std::strerror(-rc);
        return frame;
    }
    if (head.flag[0] != 'H' || head.flag[1] != 'W') {
        frame.errNo = EPROTO;
        frame.error = "invalid HDC flag";
        return frame;
    }
    uint16_t headSize = ntohs(head.headSize);
    uint32_t dataSize = ntohl(head.dataSize);
    if (headSize == 0 || dataSize > kMaxFramePayload) {
        frame.errNo = EMSGSIZE;
        frame.error = "invalid HDC frame size";
        return frame;
    }

    std::vector<uint8_t> protectBuf(headSize);
    rc = ReadExact(fd, protectBuf.data(), headSize, 5000);
    if (rc != 0) {
        frame.errNo = -rc;
        frame.error = std::strerror(-rc);
        return frame;
    }
    if (!ParseProtect(protectBuf.data(), protectBuf.size(), frame.protect)) {
        frame.errNo = EPROTO;
        frame.error = "parse PayloadProtect failed";
        return frame;
    }

    frame.payload.resize(dataSize);
    if (dataSize > 0) {
        rc = ReadExact(fd, frame.payload.data(), dataSize, 10000);
        if (rc != 0) {
            frame.errNo = -rc;
            frame.error = std::strerror(-rc);
            return frame;
        }
    }
    frame.ok = true;
    return frame;
}

void AppendEchoMessage(const WireFrame& frame, std::string& outMsg) {
    if (frame.protect.commandFlag == kCmdKernelEchoRaw && !frame.payload.empty()) {
        outMsg.append(reinterpret_cast<const char*>(frame.payload.data()), frame.payload.size());
    } else if (frame.protect.commandFlag == kCmdKernelEcho && frame.payload.size() > 1) {
        outMsg.append(reinterpret_cast<const char*>(frame.payload.data() + 1), frame.payload.size() - 1);
    }
}

// ============================================================================
// 异步任务 1: HdcConnectAsync（脱离主线程建立非阻塞 TCP 连接）
// ============================================================================

struct ConnectWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string host = "127.0.0.1";
    int32_t port = 0;
    int32_t timeoutMs = 2500;
    int32_t resultFd = -1;
};

void ExecuteConnect(napi_env /*env*/, void* data) {
    auto* job = static_cast<ConnectWorkData*>(data);
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        job->resultFd = -errno;
        return;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    struct sockaddr_in addr {};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(static_cast<uint16_t>(job->port));
    if (inet_pton(AF_INET, job->host.c_str(), &addr.sin_addr) != 1) {
        close(fd);
        job->resultFd = -EINVAL;
        return;
    }

    int rc = connect(fd, reinterpret_cast<struct sockaddr*>(&addr), sizeof(addr));
    if (rc == 0) {
        job->resultFd = fd;
    } else if (errno == EINPROGRESS) {
        struct pollfd pfd {};
        pfd.fd = fd;
        pfd.events = POLLOUT;
        int prc = poll(&pfd, 1, job->timeoutMs);
        if (prc > 0) {
            int soErr = 0;
            socklen_t soLen = sizeof(soErr);
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0) {
                job->resultFd = fd;
            } else {
                close(fd);
                job->resultFd = -(soErr != 0 ? soErr : ECONNREFUSED);
            }
        } else {
            close(fd);
            job->resultFd = prc == 0 ? -ETIMEDOUT : -errno;
        }
    } else {
        int err = errno;
        close(fd);
        job->resultFd = -err;
    }
    OH_LOG_INFO(LOG_APP, "hdcConnectAsync(%{public}s:%{public}d) => %{public}d",
                job->host.c_str(), job->port, job->resultFd);
}

void CompleteConnect(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<ConnectWorkData*>(data);
    napi_value res = nullptr;
    napi_create_int32(env, job->resultFd, &res);
    napi_resolve_deferred(env, job->deferred, res);
    napi_delete_async_work(env, job->work);
    delete job;
}

// ============================================================================
// 异步任务 2: HdcRecvFrameAsync（避免阻塞主线程导致系统授权弹窗卡顿）
// ============================================================================

struct RecvWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    int fd = -1;
    int timeoutMs = 15000;
    std::string resultJson;
};

void ExecuteRecvFrame(napi_env /*env*/, void* data) {
    auto* job = static_cast<RecvWorkData*>(data);
    WireFrame frame = ReadOneFrame(job->fd, job->timeoutMs);
    if (!frame.ok) {
        std::ostringstream oss;
        oss << "{\"ok\":false,\"errno\":" << frame.errNo << ",\"error\":\"" << EscapeJson(frame.error) << "\"}";
        job->resultJson = oss.str();
        return;
    }

    std::ostringstream oss;
    oss << "{\"ok\":true"
        << ",\"channelId\":" << frame.protect.channelId
        << ",\"commandFlag\":" << frame.protect.commandFlag
        << ",\"vCode\":" << static_cast<int>(frame.protect.vCode)
        << ",\"payloadSize\":" << frame.payload.size()
        << ",\"payloadBase64\":\"" << Base64Encode(frame.payload.data(), frame.payload.size()) << "\"";

    if (frame.protect.commandFlag == kCmdKernelHandshake) {
        ParsedHandshake hs {};
        if (ParseHandshake(frame.payload.data(), frame.payload.size(), hs)) {
            std::string bufAscii;
            bufAscii.reserve(hs.buf.size());
            for (uint8_t b : hs.buf) {
                bufAscii.push_back((b >= 0x20 && b <= 0x7e) ? static_cast<char>(b) : '.');
            }
            oss << ",\"handshake\":{"
                << "\"banner\":\"" << EscapeJson(hs.banner) << "\""
                << ",\"authType\":" << hs.authType
                << ",\"sessionId\":" << hs.sessionId
                << ",\"connectKey\":\"" << EscapeJson(hs.connectKey) << "\""
                << ",\"version\":\"" << EscapeJson(hs.version) << "\""
                << ",\"bufSize\":" << hs.buf.size()
                << ",\"bufBase64\":\"" << Base64Encode(hs.buf.data(), hs.buf.size()) << "\""
                << ",\"bufAscii\":\"" << EscapeJson(bufAscii) << "\""
                << "}";
        }
    }
    oss << "}";
    job->resultJson = oss.str();
}

void CompleteRecvFrame(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<RecvWorkData*>(data);
    napi_value result = nullptr;
    napi_create_string_utf8(env, job->resultJson.c_str(), job->resultJson.size(), &result);
    napi_resolve_deferred(env, job->deferred, result);
    napi_delete_async_work(env, job->work);
    delete job;
}

// ============================================================================
// 异步任务 3: HdcSendFileAsync（C++ 原生流式 CMD_FILE_CHECK -> BEGIN -> DATA -> FINISH）
// ============================================================================

struct SendFileWorkData {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    int fd = -1;
    uint32_t channelId = 2;
    std::string localPath;
    std::string remotePath;
    int timeoutMs = 30000;
    std::string resultJson;
};

void ExecuteSendFile(napi_env /*env*/, void* data) {
    auto* job = static_cast<SendFileWorkData*>(data);
    auto startTs = std::chrono::steady_clock::now();

    auto buildResult = [&](bool ok, uint64_t bytesSent, const std::string& daemonMsg, const std::string& err) {
        auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - startTs).count();
        double rateKBps = elapsedMs > 0 ? (static_cast<double>(bytesSent) / static_cast<double>(elapsedMs)) : 0.0;
        std::ostringstream oss;
        oss << "{\"ok\":" << (ok ? "true" : "false")
            << ",\"bytesSent\":" << bytesSent
            << ",\"elapsedMs\":" << elapsedMs
            << ",\"rateKBps\":" << static_cast<uint64_t>(rateKBps)
            << ",\"daemonMsg\":\"" << EscapeJson(daemonMsg) << "\""
            << ",\"error\":\"" << EscapeJson(err) << "\""
            << "}";
        job->resultJson = oss.str();
        OH_LOG_INFO(LOG_APP, "hdcSendFileAsync: %{public}s", job->resultJson.c_str());
    };

    struct stat st {};
    if (stat(job->localPath.c_str(), &st) != 0 || !S_ISREG(st.st_mode)) {
        buildResult(false, 0, "", std::string("stat local file failed: ") + std::strerror(errno));
        return;
    }
    uint64_t fileSize = static_cast<uint64_t>(st.st_size);
    std::string optName = ExtractBasename(job->remotePath);
    if (optName.empty()) {
        optName = ExtractBasename(job->localPath);
    }

    // Step 0: 先发送空载荷 CMD_KERNEL_WAKEUP_SLAVETASK (12)，让 hdcd 在该 channelId 上分配 Slave hTaskInfo
    int rc = SendFramedPacket(job->fd, job->channelId, kCmdKernelWakeupSlaveTask, nullptr, 0);
    if (rc != 0) {
        buildResult(false, 0, "", std::string("send CMD_KERNEL_WAKEUP_SLAVETASK failed: ") + std::strerror(-rc));
        return;
    }

    // Step 1: 序列化 TransferConfig 并发送 CMD_FILE_CHECK (3001)
    std::vector<uint8_t> cfg;
    WriteUIntField(cfg, 1, fileSize, true);
    WriteStringField(cfg, 5, job->remotePath);
    WriteStringField(cfg, 6, optName);
    WriteUIntField(cfg, 8, 0, true);  // COMPRESS_NONE

    rc = SendFramedPacket(job->fd, job->channelId, kCmdFileCheck, cfg.data(), cfg.size());
    if (rc != 0) {
        buildResult(false, 0, "", std::string("send CMD_FILE_CHECK failed: ") + std::strerror(-rc));
        return;
    }

    // Step 2: 等待 hdcd 回复 CMD_FILE_BEGIN (3002)
    std::string daemonMsg;
    bool gotBegin = false;
    for (int i = 0; i < 16 && !gotBegin; ++i) {
        WireFrame frame = ReadOneFrame(job->fd, job->timeoutMs);
        if (!frame.ok) {
            buildResult(false, 0, daemonMsg, std::string("wait CMD_FILE_BEGIN failed: ") + frame.error);
            return;
        }
        AppendEchoMessage(frame, daemonMsg);
        if (frame.protect.commandFlag == kCmdFileBegin && frame.protect.channelId == job->channelId) {
            gotBegin = true;
            break;
        }
        if (frame.protect.commandFlag == kCmdKernelChannelClose && frame.protect.channelId == job->channelId) {
            if (!frame.payload.empty() && frame.payload[0] > 0) {
                uint8_t ack = static_cast<uint8_t>(frame.payload[0] - 1);
                SendFramedPacket(job->fd, job->channelId, kCmdKernelChannelClose, &ack, 1);
            }
            buildResult(false, 0, daemonMsg, "daemon rejected CMD_FILE_CHECK and closed channel");
            return;
        }
    }
    if (!gotBegin) {
        buildResult(false, 0, daemonMsg, "did not receive CMD_FILE_BEGIN");
        return;
    }

    // Step 3: 流式分片发送 CMD_FILE_DATA (3003)，每片前 64 字节清零填入 TransferPayload
    int fileFd = open(job->localPath.c_str(), O_RDONLY);
    if (fileFd < 0) {
        buildResult(false, 0, daemonMsg, std::string("open local file failed: ") + std::strerror(errno));
        return;
    }

    std::vector<uint8_t> pkt(kTransferPayloadPrefix + kFileChunkBytes);
    uint64_t offset = 0;
    bool sendOk = true;
    std::string sendErr;

    if (fileSize == 0) {
        std::memset(pkt.data(), 0, kTransferPayloadPrefix);
        std::vector<uint8_t> pld;
        WriteUIntField(pld, 1, 0, true);
        WriteUIntField(pld, 2, 0, true);
        WriteUIntField(pld, 3, 0, true);
        WriteUIntField(pld, 4, 0, true);
        std::memcpy(pkt.data(), pld.data(), pld.size());
        rc = SendFramedPacket(job->fd, job->channelId, kCmdFileData, pkt.data(), kTransferPayloadPrefix);
        if (rc != 0) {
            sendOk = false;
            sendErr = std::string("send empty CMD_FILE_DATA failed: ") + std::strerror(-rc);
        }
    } else {
        while (offset < fileSize) {
            ssize_t nRead = read(fileFd, pkt.data() + kTransferPayloadPrefix, kFileChunkBytes);
            if (nRead < 0) {
                if (errno == EINTR) continue;
                sendOk = false;
                sendErr = std::string("read local file failed: ") + std::strerror(errno);
                break;
            }
            if (nRead == 0) {
                break;
            }
            std::memset(pkt.data(), 0, kTransferPayloadPrefix);
            std::vector<uint8_t> pld;
            pld.reserve(32);
            WriteUIntField(pld, 1, offset, true);
            WriteUIntField(pld, 2, 0, true);
            WriteUIntField(pld, 3, static_cast<uint64_t>(nRead), true);
            WriteUIntField(pld, 4, static_cast<uint64_t>(nRead), true);
            if (pld.size() >= kTransferPayloadPrefix) {
                sendOk = false;
                sendErr = "TransferPayload header overflow";
                break;
            }
            std::memcpy(pkt.data(), pld.data(), pld.size());

            rc = SendFramedPacket(
                job->fd,
                job->channelId,
                kCmdFileData,
                pkt.data(),
                kTransferPayloadPrefix + static_cast<size_t>(nRead)
            );
            if (rc != 0) {
                sendOk = false;
                sendErr = std::string("send CMD_FILE_DATA failed: ") + std::strerror(-rc);
                break;
            }
            offset += static_cast<uint64_t>(nRead);
        }
    }
    close(fileFd);

    if (!sendOk) {
        buildResult(false, offset, daemonMsg, sendErr);
        return;
    }

    // Step 4: 等待 hdcd 写盘 fsync 完成并回发 CMD_FILE_FINISH([1])，随后回传 [0] 并等待关闭通道
    bool gotFinish = false;
    for (int i = 0; i < 32; ++i) {
        int waitMs = gotFinish ? 2500 : job->timeoutMs;
        WireFrame frame = ReadOneFrame(job->fd, waitMs);
        if (!frame.ok) {
            if (gotFinish) {
                break;
            }
            buildResult(false, offset, daemonMsg, std::string("wait CMD_FILE_FINISH failed: ") + frame.error);
            return;
        }
        AppendEchoMessage(frame, daemonMsg);
        if (frame.protect.commandFlag == kCmdFileFinish && frame.protect.channelId == job->channelId) {
            gotFinish = true;
            if (!frame.payload.empty() && frame.payload[0] > 0) {
                uint8_t ack = static_cast<uint8_t>(frame.payload[0] - 1);
                SendFramedPacket(job->fd, job->channelId, kCmdFileFinish, &ack, 1);
            }
        } else if (frame.protect.commandFlag == kCmdKernelChannelClose && frame.protect.channelId == job->channelId) {
            if (!frame.payload.empty() && frame.payload[0] > 0) {
                uint8_t ack = static_cast<uint8_t>(frame.payload[0] - 1);
                SendFramedPacket(job->fd, job->channelId, kCmdKernelChannelClose, &ack, 1);
            }
            break;
        }
    }

    if (!gotFinish) {
        buildResult(false, offset, daemonMsg, "channel closed before CMD_FILE_FINISH");
        return;
    }
    buildResult(true, offset, daemonMsg, "");
}

void CompleteSendFile(napi_env env, napi_status /*status*/, void* data) {
    auto* job = static_cast<SendFileWorkData*>(data);
    napi_value result = nullptr;
    napi_create_string_utf8(env, job->resultJson.c_str(), job->resultJson.size(), &result);
    napi_resolve_deferred(env, job->deferred, result);
    napi_delete_async_work(env, job->work);
    delete job;
}

}  // namespace

// ============================================================================
// NAPI 导出函数实现
// ============================================================================

napi_value HdcConnectAsync(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new ConnectWorkData();
    if (argc >= 1) job->host = GetNapiString(env, args[0]);
    if (argc >= 2) napi_get_value_int32(env, args[1], &job->port);
    if (argc >= 3) napi_get_value_int32(env, args[2], &job->timeoutMs);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);

    napi_value workName = nullptr;
    napi_create_string_utf8(env, "HdcConnectAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteConnect, CompleteConnect, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value HdcSendHandshake(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value args[6] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int32_t fd = -1;
    uint32_t sessionId = 0;
    int32_t authType = 0;
    if (argc >= 1) napi_get_value_int32(env, args[0], &fd);
    if (argc >= 2) napi_get_value_uint32(env, args[1], &sessionId);
    if (argc >= 3) napi_get_value_int32(env, args[2], &authType);
    std::string connectKey = argc >= 4 ? GetNapiString(env, args[3]) : "";
    std::string bufB64 = argc >= 5 ? GetNapiString(env, args[4]) : "";
    std::string version = argc >= 6 ? GetNapiString(env, args[5]) : "Ver: 3.2.0f";

    std::vector<uint8_t> bufBytes = Base64Decode(bufB64);
    std::vector<uint8_t> hs;
    WriteStringField(hs, 1, "OHOS HDC");
    WriteUIntField(hs, 2, static_cast<uint64_t>(authType));
    WriteUIntField(hs, 3, static_cast<uint64_t>(sessionId));
    WriteStringField(hs, 4, connectKey);
    WriteBytesField(hs, 5, bufBytes.data(), bufBytes.size());
    WriteStringField(hs, 6, version);

    int rc = SendFramedPacket(fd, 0, kCmdKernelHandshake, hs.data(), hs.size());
    OH_LOG_INFO(LOG_APP, "hdcSendHandshake(fd=%{public}d, authType=%{public}d, bytes=%{public}zu) => %{public}d",
                fd, authType, hs.size(), rc);

    napi_value res = nullptr;
    napi_create_int32(env, rc, &res);
    return res;
}

napi_value HdcSendCommand(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int32_t fd = -1;
    uint32_t channelId = 0;
    uint32_t commandFlag = 0;
    if (argc >= 1) napi_get_value_int32(env, args[0], &fd);
    if (argc >= 2) napi_get_value_uint32(env, args[1], &channelId);
    if (argc >= 3) napi_get_value_uint32(env, args[2], &commandFlag);
    std::string payloadB64 = argc >= 4 ? GetNapiString(env, args[3]) : "";

    std::vector<uint8_t> payload = Base64Decode(payloadB64);
    int rc = SendFramedPacket(fd, channelId, commandFlag, payload.data(), payload.size());
    OH_LOG_INFO(LOG_APP, "hdcSendCommand(fd=%{public}d, ch=%{public}u, cmd=%{public}u, len=%{public}zu) => %{public}d",
                fd, channelId, commandFlag, payload.size(), rc);

    napi_value res = nullptr;
    napi_create_int32(env, rc, &res);
    return res;
}

napi_value HdcRecvFrameAsync(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new RecvWorkData();
    if (argc >= 1) napi_get_value_int32(env, args[0], &job->fd);
    if (argc >= 2) napi_get_value_int32(env, args[1], &job->timeoutMs);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);

    napi_value workName = nullptr;
    napi_create_string_utf8(env, "HdcRecvFrameAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteRecvFrame, CompleteRecvFrame, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value HdcSendFileAsync(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* job = new SendFileWorkData();
    if (argc >= 1) napi_get_value_int32(env, args[0], &job->fd);
    if (argc >= 2) napi_get_value_uint32(env, args[1], &job->channelId);
    if (argc >= 3) job->localPath = GetNapiString(env, args[2]);
    if (argc >= 4) job->remotePath = GetNapiString(env, args[3]);
    if (argc >= 5) napi_get_value_int32(env, args[4], &job->timeoutMs);

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);

    napi_value workName = nullptr;
    napi_create_string_utf8(env, "HdcSendFileAsync", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteSendFile, CompleteSendFile, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

napi_value HdcClose(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t fd = -1;
    if (argc >= 1) napi_get_value_int32(env, args[0], &fd);
    if (fd >= 0) {
        close(fd);
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

}  // namespace arkdock
