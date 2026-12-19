/**
 * [INPUT]: 依赖 @kit.AbilityKit (common.Context)、@kit.NetworkKit (mdns)、@kit.PerformanceAnalysisKit 与 libpoc1probe.so
 * [OUTPUT]: 导出并行非阻塞 TCP 探测 (runParallelTcpProbe) 与双通道无线端口发现 (discoverHdcPort: UDP 8710 + mDNS)
 * [POS]: poc/poc1-hdc-connect 探测与端口发现模块，支撑 T1.1 零卡顿探测与 T1.3 自动发现无线调试端口
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { common } from '@kit.AbilityKit';
import { mdns } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import poc1probe from 'libpoc1probe.so';

const DOMAIN = 0xD001;
const TAG = 'ArkDockPoC1';

export interface NetIface {
  name: string;
  ip: string;
  up: boolean;
  running: boolean;
  loopback: boolean;
}

interface IfaceResponse {
  ok: boolean;
  interfaces: NetIface[];
}

export interface TcpProbeItem {
  host: string;
  port: number;
  connected: boolean;
  connectMs: number;
  errno: number;
  error: string;
  recvBytes: number;
}

export interface ParallelProbeReport {
  port: number;
  elapsedMs: number;
  ifaceRaw: string;
  results: string[];
  connectedHosts: string[];
  summaryText: string;
}

interface UdpDiscoverResponse {
  ok: boolean;
  port: number;
  bindIp: string;
  raw: string;
  elapsedMs: number;
}

interface LoopbackDiscoverResponse {
  ok: boolean;
  port: number;
  source: string;
  procNetTcpReadable: boolean;
  procErrno: number;
  scannedCount: number;
  elapsedMs: number;
  openPorts: number[];
}

export interface MdnsDiscoveredItem {
  serviceType: string;
  serviceName: string;
  host: string;
  port: number;
}

export interface PortDiscoveryReport {
  found: boolean;
  port: number;
  source: string;
  udpRaw: string;
  mdnsItems: MdnsDiscoveredItem[];
  logs: string[];
}

const MDNS_CANDIDATE_TYPES: string[] = [
  '_hdc._tcp',
  '_openharmony._tcp',
  '_ohos._tcp',
  '_adb-tls-connect._tcp',
  '_services._dns-sd._udp'
];

// ============================================================================
// T1.1 并行异步 TCP 探测（全量在 Native 工作线程并发执行，零阻塞 UI）
// ============================================================================

export async function runParallelTcpProbe(
  port: number,
  timeoutMs: number = 1500,
  peekMs: number = 120
): Promise<ParallelProbeReport> {
  const startMs = Date.now();
  const ifaceRaw = poc1probe.listInterfaces();
  const targets: string[] = ['127.0.0.1'];

  try {
    const parsed = JSON.parse(ifaceRaw) as IfaceResponse;
    if (parsed.ok && parsed.interfaces) {
      for (const item of parsed.interfaces) {
        if (item.up && item.ip && !targets.includes(item.ip)) {
          targets.push(item.ip);
        }
      }
    }
  } catch (err) {
    hilog.error(DOMAIN, TAG, 'parse interfaces failed: %{public}s', JSON.stringify(err));
  }

  const probeTasks: Promise<string>[] = targets.map((host: string) =>
    poc1probe.probeTcpAsync(host, port, timeoutMs, peekMs)
  );
  const results = await Promise.all(probeTasks);
  const elapsedMs = Date.now() - startMs;

  const connectedHosts: string[] = [];
  const lines: string[] = [
    `=== T1.1 并行异步探测 端口:${port} (总耗时 ${elapsedMs}ms，不阻塞 UI) ===`,
    `[IFACES] ${ifaceRaw}`,
    ''
  ];

  for (let i = 0; i < targets.length; i++) {
    const host = targets[i];
    const raw = results[i];
    lines.push(`[${host}:${port}] ${raw}`);
    hilog.info(DOMAIN, TAG, 'T11_PROBE=%{public}s', raw);
    try {
      const parsed = JSON.parse(raw) as TcpProbeItem;
      if (parsed.connected) {
        connectedHosts.push(host);
      }
    } catch (_) {
      // 忽略解析异常
    }
  }

  return {
    port,
    elapsedMs,
    ifaceRaw,
    results,
    connectedHosts,
    summaryText: lines.join('\n')
  };
}

// ============================================================================
// T1.3 双通道无线端口自动发现：Layer A UDP 8710 自探测 + Layer B 系统 mDNS
// ============================================================================

function scanSingleMdnsType(
  context: common.Context,
  serviceType: string,
  windowMs: number,
  logs: string[],
  collected: MdnsDiscoveredItem[]
): Promise<void> {
  return new Promise<void>((resolve) => {
    let discovery: mdns.DiscoveryService | null = null;
    try {
      discovery = mdns.createDiscoveryService(context, serviceType);
    } catch (err) {
      logs.push(`[mDNS:${serviceType}] createDiscoveryService 异常: ${JSON.stringify(err)}`);
      resolve();
      return;
    }

    const activeDiscovery = discovery;
    activeDiscovery.on('discoveryStart', (eventInfo: mdns.DiscoveryEventInfo) => {
      if (eventInfo.errorCode !== undefined) {
        logs.push(`[mDNS:${serviceType}] start 失败 errorCode=${eventInfo.errorCode}`);
      } else {
        logs.push(`[mDNS:${serviceType}] 开始监听...`);
      }
    });

    activeDiscovery.on('serviceFound', (serviceInfo: mdns.LocalServiceInfo) => {
      logs.push(`[mDNS:${serviceType}] 发现服务: name=${serviceInfo.serviceName}, port=${serviceInfo.port ?? 0}`);
      mdns.resolveLocalService(context, serviceInfo).then((resolved: mdns.LocalServiceInfo) => {
        const hostAddr = resolved.host?.address ?? '';
        const resolvedPort = resolved.port ?? 0;
        const item: MdnsDiscoveredItem = {
          serviceType: resolved.serviceType || serviceType,
          serviceName: resolved.serviceName,
          host: hostAddr,
          port: resolvedPort
        };
        collected.push(item);
        logs.push(`[mDNS:${serviceType}] 解析成功: ${item.serviceName} -> ${item.host}:${item.port}`);
      }).catch((err: Object) => {
        logs.push(`[mDNS:${serviceType}] 解析失败 (${serviceInfo.serviceName}): ${JSON.stringify(err)}`);
      });
    });

    try {
      activeDiscovery.startSearchingMDNS();
    } catch (err) {
      logs.push(`[mDNS:${serviceType}] startSearchingMDNS 异常: ${JSON.stringify(err)}`);
      resolve();
      return;
    }

    setTimeout(() => {
      try {
        activeDiscovery.stopSearchingMDNS();
        activeDiscovery.off('discoveryStart');
        activeDiscovery.off('serviceFound');
      } catch (_) {
        // 清理失败不阻断流程
      }
      resolve();
    }, windowMs);
  });
}

export async function discoverHdcPort(
  context: common.Context,
  mdnsWindowMs: number = 2200,
  onProgress?: (text: string) => void
): Promise<PortDiscoveryReport> {
  const logs: string[] = [];
  const emit = (msg: string): void => {
    logs.push(msg);
    hilog.info(DOMAIN, TAG, 'T13_DISCOVER: %{public}s', msg);
    if (onProgress) {
      onProgress(logs.join('\n'));
    }
  };

  let found = false;
  let port = 0;
  let source = 'none';

  // Layer A: 本机 127.0.0.1 零配置发现（/proc/net/tcp 优先 -> 64 路并发非阻塞扫口 + OHOS HDC 指纹识别，全网络可用）
  emit('=== T1.3 阶段 1：本机 127.0.0.1 零配置发现（/proc/net/tcp + 并发扫口 + OHOS HDC 指纹） ===');
  const loopbackRaw = await poc1probe.discoverHdcLoopbackAsync(0);
  emit(`[Loopback] ${loopbackRaw}`);
  try {
    const lbParsed = JSON.parse(loopbackRaw) as LoopbackDiscoverResponse;
    if (lbParsed.ok && lbParsed.port > 0) {
      found = true;
      port = lbParsed.port;
      source = `loopback(${lbParsed.source})`;
      emit(`🎉 本机零配置自动发现成功！实时端口 = ${port} (耗时 ${lbParsed.elapsedMs}ms，来源=${lbParsed.source})`);
    }
  } catch (_) {
    // 忽略
  }

  // Layer B: 若尚未命中再探测 UDP 8710 与系统 mDNS
  let udpRaw = '';
  const mdnsItems: MdnsDiscoveredItem[] = [];
  if (!found) {
    emit('=== T1.3 阶段 2：探测本机 hdcd UDP 8710 广播口 ===');
    udpRaw = await poc1probe.discoverHdcUdpAsync(1000);
    emit(`[UDP 8710] ${udpRaw}`);
    try {
      const udpParsed = JSON.parse(udpRaw) as UdpDiscoverResponse;
      if (udpParsed.ok && udpParsed.port > 0) {
        found = true;
        port = udpParsed.port;
        source = `udp-8710(${udpParsed.bindIp})`;
        emit(`🎉 UDP 8710 自动发现成功！实时端口 = ${port} (耗时 ${udpParsed.elapsedMs}ms)`);
      }
    } catch (_) {
      // 忽略
    }

    emit(`=== T1.3 阶段 3：并行扫描 @kit.NetworkKit mDNS (${mdnsWindowMs}ms) ===`);
    const mdnsTasks: Promise<void>[] = MDNS_CANDIDATE_TYPES.map((st: string) =>
      scanSingleMdnsType(context, st, mdnsWindowMs, logs, mdnsItems)
    );
    await Promise.all(mdnsTasks);
    if (mdnsItems.length === 0) {
      emit('[mDNS] 窗口期内未捕获到候选 mDNS 服务');
    } else {
      emit(`[mDNS] 共解析到 ${mdnsItems.length} 条服务记录`);
      if (!found) {
        for (const item of mdnsItems) {
          if (item.port > 0) {
            found = true;
            port = item.port;
            source = `mdns(${item.serviceType})`;
            break;
          }
        }
      }
    }
  }

  emit(`=== T1.3 汇总: found=${found}, port=${port}, source=${source} ===`);
  return {
    found,
    port,
    source,
    udpRaw,
    mdnsItems,
    logs
  };
}
