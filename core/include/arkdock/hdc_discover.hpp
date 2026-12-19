#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace arkdock {

struct HdcProbeResult {
  bool found = false;
  std::string host = "127.0.0.1";
  uint16_t port = 0;
  int elapsedMs = 0;
  std::string banner;
  std::string error;
};

class HdcDiscover {
public:
  // Probe a single TCP port on host for an active OHOS HDC ("OHOS HDC") daemon.
  static HdcProbeResult probeSinglePort(const std::string& host,
                                        uint16_t port,
                                        int timeoutMs = 120);

  // Concurrent 64-way non-blocking scan over a candidate port range (e.g. 30000..49999)
  // to locate a live local wireless debugging hdcd port.
  static HdcProbeResult scanLoopbackRange(uint16_t startPort,
                                          uint16_t endPort,
                                          int batchSize = 64,
                                          int connectTimeoutMs = 40);
};

} // namespace arkdock
